//! 공식 CLI와 한 줄씩 주고받는 자식 프로세스

use std::collections::BTreeMap;
use std::io::{Read, Write};
use std::path::Path;
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::mpsc::{Receiver, RecvTimeoutError, sync_channel};
use std::time::{Duration, Instant};

const MAXIMUM_OUTPUT: usize = 1_048_576;
const TERMINATION_GRACE: Duration = Duration::from_millis(200);

pub struct LineProcess {
    child: Child,
    family: Family,
    input: Option<ChildStdin>,
    output: Receiver<Vec<u8>>,
    buffer: Vec<u8>,
    received: usize,
    deadline: Instant,
}

#[derive(Debug, PartialEq, Eq)]
pub enum ProcessError {
    LaunchFailed,
    TimedOut,
    /// 답하기 전에 끝났거나 너무 많이 출력함
    Closed,
}

impl LineProcess {
    pub fn start(
        program: &Path,
        arguments: &[&str],
        environment: &BTreeMap<String, String>,
        directory: &Path,
        timeout: Duration,
    ) -> Result<Self, ProcessError> {
        let mut command = Command::new(program);
        command
            .args(arguments)
            .env_clear()
            .envs(environment)
            .current_dir(directory)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        Family::prepare(&mut command);
        let mut child = command.spawn().map_err(|_| ProcessError::LaunchFailed)?;
        let Some(family) = Family::of(&child) else {
            _ = child.kill();
            _ = child.wait();
            return Err(ProcessError::LaunchFailed);
        };
        let mut stdout = child.stdout.take().ok_or(ProcessError::LaunchFailed)?;
        let (sender, output) = sync_channel(16);
        std::thread::spawn(move || {
            let mut chunk = [0; 16_384];
            while let Ok(count @ 1..) = stdout.read(&mut chunk) {
                if sender.send(chunk[..count].to_vec()).is_err() {
                    break;
                }
            }
        });
        let input = child.stdin.take();
        // 먼저 끝난 자식에 쓰다가 앱이 신호로 종료되지 않게 한다.
        #[cfg(target_os = "macos")]
        if let Some(input) = &input {
            // SAFETY: 방금 연 파이프의 설정만 바꾼다.
            unsafe { libc::fcntl(std::os::fd::AsRawFd::as_raw_fd(input), libc::F_SETNOSIGPIPE, 1) };
        }
        Ok(Self { child, family, input, output, buffer: Vec::new(), received: 0, deadline: Instant::now() + timeout })
    }

    pub fn write_line(&mut self, line: &str) -> Result<(), ProcessError> {
        let input = self.input.as_mut().ok_or(ProcessError::Closed)?;
        input.write_all(format!("{line}\n").as_bytes()).map_err(|_| ProcessError::Closed)
    }

    /// 한 줄이 이 시간 안에 오지 않으면 None이다.
    pub fn read_line_within(&mut self, patience: Duration) -> Result<Option<Vec<u8>>, ProcessError> {
        let started = Instant::now();
        loop {
            if let Some(end) = self.buffer.iter().position(|byte| *byte == b'\n') {
                let mut line: Vec<u8> = self.buffer.drain(..=end).collect();
                line.pop();
                return Ok(Some(line));
            }
            let remaining = self.deadline.saturating_duration_since(Instant::now());
            let chunk = match self.output.recv_timeout(remaining.min(patience.saturating_sub(started.elapsed()))) {
                Ok(chunk) => chunk,
                Err(RecvTimeoutError::Disconnected) => return Err(ProcessError::Closed),
                Err(RecvTimeoutError::Timeout) if Instant::now() >= self.deadline => {
                    return Err(ProcessError::TimedOut);
                }
                Err(RecvTimeoutError::Timeout) => return Ok(None),
            };
            self.received += chunk.len();
            if self.received > MAXIMUM_OUTPUT {
                return Err(ProcessError::Closed);
            }
            self.buffer.extend(chunk);
        }
    }
}

impl LineProcess {
    /// 출력을 닫은 자식이 잘 끝났는지. 출력만 닫고 끝나지 않으면 실패로 본다.
    pub fn succeeded(&mut self) -> bool {
        let deadline = Instant::now() + Duration::from_secs(5);
        while Instant::now() < deadline {
            match Family::has_succeeded(&mut self.child) {
                Some(has_succeeded) => return has_succeeded,
                None => std::thread::sleep(Duration::from_millis(20)),
            }
        }
        false
    }
}

impl Drop for LineProcess {
    /// 자식이 띄운 프로세스까지 끝낸다.
    fn drop(&mut self) {
        self.input = None;
        self.family.end(&self.output);
        _ = self.child.kill();
        _ = self.child.wait();
    }
}

/// 자식과 자식이 띄운 프로세스. 회수하기 전에 신호를 다 보내야 번호가 다른 프로세스에 다시 쓰이지 않는다.
#[cfg(unix)]
struct Family(i32);

#[cfg(unix)]
impl Family {
    fn prepare(command: &mut Command) {
        std::os::unix::process::CommandExt::process_group(command, 0);
    }

    fn of(child: &Child) -> Option<Self> {
        Some(Self(-(child.id() as i32)))
    }

    /// 끝난 상태만 보고 회수하지 않는다.
    fn has_succeeded(child: &mut Child) -> Option<bool> {
        // SAFETY: 우리 자식의 상태를 빈 구조체에 받는다.
        let (result, information) = unsafe {
            let mut information: libc::siginfo_t = std::mem::zeroed();
            let options = libc::WEXITED | libc::WNOHANG | libc::WNOWAIT;
            (libc::waitid(libc::P_PID, child.id(), &mut information, options), information)
        };
        // SAFETY: waitid가 채운 값이다.
        let (pid, status) = unsafe { (information.si_pid(), information.si_status()) };
        if result == 0 && pid == 0 {
            return None;
        }
        Some(result == 0 && information.si_code == libc::CLD_EXITED && status == 0)
    }

    fn end(&self, output: &Receiver<Vec<u8>>) {
        // SAFETY: 아직 회수하지 않은 자식의 프로세스 그룹에 신호만 보낸다.
        unsafe { libc::kill(self.0, libc::SIGTERM) };
        wait_for_end(output);
        unsafe { libc::kill(self.0, libc::SIGKILL) };
    }
}

/// 자식을 담은 작업 개체. npm으로 설치한 Codex는 `cmd`, `node`, `codex`로 이어져 맨 위만 끝내면 나머지가 남는다.
#[cfg(windows)]
struct Family(std::os::windows::io::OwnedHandle);

#[cfg(windows)]
impl Family {
    fn prepare(command: &mut Command) {
        // 조회할 때마다 콘솔 창이 번쩍이지 않게 한다.
        std::os::windows::process::CommandExt::creation_flags(
            command,
            windows_sys::Win32::System::Threading::CREATE_NO_WINDOW,
        );
    }

    fn has_succeeded(child: &mut Child) -> Option<bool> {
        child.try_wait().map_or(Some(false), |status| status.map(|status| status.success()))
    }

    /// 앱이 갑자기 끝나도 운영체제가 작업 개체를 닫으며 자식을 끝낸다.
    fn of(child: &Child) -> Option<Self> {
        use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
        use windows_sys::Win32::System::JobObjects::*;
        // SAFETY: 구조체와 크기가 맞고, 핸들은 만든 직후 한 번만 넘겨받는다.
        unsafe {
            let job = CreateJobObjectW(std::ptr::null(), std::ptr::null());
            if job.is_null() {
                return None;
            }
            let family = Self(OwnedHandle::from_raw_handle(job));
            let mut limits: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
            limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            let is_ready = SetInformationJobObject(
                job,
                JobObjectExtendedLimitInformation,
                (&raw const limits).cast(),
                size_of_val(&limits) as u32,
            ) != 0
                && AssignProcessToJobObject(job, child.as_raw_handle()) != 0;
            is_ready.then_some(family)
        }
    }

    fn end(&self, output: &Receiver<Vec<u8>>) {
        // 입력이 닫힌 것을 보고 스스로 끝날 틈을 준다.
        wait_for_end(output);
        // SAFETY: 이 구조체가 가진 핸들이다.
        unsafe {
            windows_sys::Win32::System::JobObjects::TerminateJobObject(
                std::os::windows::io::AsRawHandle::as_raw_handle(&self.0),
                1,
            )
        };
    }
}

/// 출력이 닫히거나 정해진 시간이 지날 때까지 기다린다.
fn wait_for_end(output: &Receiver<Vec<u8>>) {
    let deadline = Instant::now() + TERMINATION_GRACE;
    while Instant::now() < deadline && output.recv_timeout(deadline.saturating_duration_since(Instant::now())).is_ok() {
    }
}

/// 이 번호의 프로세스가 돌고 있는지
pub fn is_running(id: u32) -> bool {
    #[cfg(unix)]
    {
        // SAFETY: 신호 0은 보내지 않고 있는지만 본다.
        let is_there = unsafe { libc::kill(id as libc::pid_t, 0) } == 0;
        is_there || std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM)
    }
    #[cfg(windows)]
    {
        use windows_sys::Win32::Foundation::{CloseHandle, WAIT_TIMEOUT};
        use windows_sys::Win32::System::Threading::{OpenProcess, PROCESS_SYNCHRONIZE, WaitForSingleObject};
        // SAFETY: 연 손잡이를 이 안에서 닫는다.
        unsafe {
            let process = OpenProcess(PROCESS_SYNCHRONIZE, 0, id);
            if process.is_null() {
                return false;
            }
            let is_running = WaitForSingleObject(process, 0) == WAIT_TIMEOUT;
            CloseHandle(process);
            is_running
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs::File;

    /// `examples/stand_in.rs`를 실행한다.
    fn stand_in(arguments: &[&str], timeout: Duration) -> LineProcess {
        let tests = std::env::current_exe().unwrap();
        let program = tests.ancestors().nth(2).unwrap().join("examples").join("stand_in");
        let program = program.with_extension(std::env::consts::EXE_EXTENSION);
        LineProcess::start(&program, arguments, &BTreeMap::new(), Path::new("/"), timeout).unwrap()
    }

    fn read_line(process: &mut LineProcess) -> Result<Vec<u8>, ProcessError> {
        loop {
            if let Some(line) = process.read_line_within(Duration::MAX)? {
                return Ok(line);
            }
        }
    }

    #[test]
    fn exchanges_lines_and_sees_the_end() {
        let mut process = stand_in(&["greet"], Duration::from_secs(10));
        process.write_line("hello").unwrap();
        assert_eq!(read_line(&mut process).unwrap(), b"got hello");
        assert_eq!(read_line(&mut process), Err(ProcessError::Closed));
    }

    #[test]
    fn a_silent_child_times_out_and_is_ended_with_its_children() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("held");
        let is_held = || File::open(&path).is_ok_and(|file| file.try_lock().is_err());
        let wait = |held: bool| {
            let deadline = Instant::now() + Duration::from_secs(10);
            while is_held() != held {
                assert!(Instant::now() < deadline, "자식의 자식: {}", if held { "뜨지 않음" } else { "남음" });
                std::thread::sleep(Duration::from_millis(20));
            }
        };
        let mut process = stand_in(&["family", path.to_str().unwrap()], Duration::from_millis(500));
        assert_eq!(read_line(&mut process), Err(ProcessError::TimedOut));
        wait(true);
        drop(process);
        wait(false);
    }

    #[test]
    fn endless_output_is_cut() {
        let mut process = stand_in(&["endless"], Duration::from_secs(30));
        assert_eq!(read_line(&mut process), Err(ProcessError::Closed));
    }

    #[test]
    fn a_missing_program_is_a_launch_failure() {
        let (missing, seconds) = (Path::new("/nonexistent"), Duration::from_secs(1));
        let started = LineProcess::start(missing, &[], &BTreeMap::new(), Path::new("/"), seconds);
        assert_eq!(started.err(), Some(ProcessError::LaunchFailed));
    }
}
