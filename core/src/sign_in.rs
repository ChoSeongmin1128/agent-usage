//! 공식 CLI로 하는 로그인. 앱은 단계를 보이고 링크를 열며, 로그인은 CLI가 제 폴더에 저장한다. 토큰은 여기로 오지 않는다.

use crate::codex_api;
use crate::host::{Host, Problem};
use crate::log;
use crate::process::{LineProcess, ProcessError};
use crate::reading::Service;
use serde::Serialize;
use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, LazyLock, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

const TIMEOUT: Duration = Duration::from_secs(600);
const INSTALL_TIMEOUT: Duration = Duration::from_secs(300);
/// 코드가 틀리면 CLI가 끝나지 않고 다시 묻는다.
const CODE_TIMEOUT: Duration = Duration::from_secs(30);
/// CLI는 링크를 찍은 뒤에 브라우저를 연다.
const BROWSER_GRACE: Duration = Duration::from_secs(1);
const TICK: Duration = Duration::from_millis(100);

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "snake_case", tag = "kind")]
pub enum Stage {
    Starting,
    Installing,
    /// 사용자가 브라우저에서 로그인하기를 기다린다.
    Waiting {
        link: String,
        /// CLI가 브라우저를 이미 열었는지. 아니면 앱이 연다.
        is_open: bool,
        /// 링크의 페이지가 코드를 보여 주는지. 그 코드를 앱에 붙여 넣어야 끝난다.
        shows_code: bool,
    },
    Checking,
}

#[derive(Debug, PartialEq, Serialize)]
#[serde(rename_all = "snake_case", tag = "kind")]
pub enum Outcome {
    Finished,
    Cancelled,
    Failed { message: String },
}

enum Stop {
    Cancelled,
    Failed(String),
}

impl From<ProcessError> for Stop {
    fn from(error: ProcessError) -> Self {
        Self::Failed(match error {
            ProcessError::TimedOut => text!(
                "10분 동안 로그인하지 않아 취소했습니다.",
                "Canceled because you didn't sign in within 10 minutes."
            )
            .into(),
            ProcessError::LaunchFailed | ProcessError::Closed => {
                text!("로그인을 마치지 못했습니다.", "Couldn't finish signing in.").into()
            }
        })
    }
}

/// 로그인하는 동안 앱의 다른 호출과 주고받는 것
#[derive(Default)]
struct Progress {
    state: Mutex<State>,
    changed: Condvar,
}

#[derive(Default)]
struct State {
    /// 단계가 바뀔 때마다 는다.
    number: u64,
    stage: Option<Stage>,
    code: Option<String>,
    is_cancelled: bool,
}

static RUNNING: LazyLock<Mutex<HashMap<String, Arc<Progress>>>> = LazyLock::new(Mutex::default);

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

fn progress(id: &str) -> Arc<Progress> {
    lock(&RUNNING).entry(id.into()).or_default().clone()
}

impl Progress {
    fn set(&self, stage: Stage) {
        let mut state = lock(&self.state);
        if state.stage.as_ref() != Some(&stage) {
            log::detail(text!("로그인", "Sign In"), || {
                let name = match stage {
                    Stage::Starting => text!("시작", "start"),
                    Stage::Installing => text!("설치", "install"),
                    Stage::Waiting { .. } => text!("브라우저를 기다림", "waiting for the browser"),
                    Stage::Checking => text!("코드 확인", "checking the code"),
                };
                message!("단계 {name}", "step {name}")
            });
            (state.number, state.stage) = (state.number + 1, Some(stage));
            self.changed.notify_all();
        }
    }

    fn is_waiting(&self) -> bool {
        !matches!(lock(&self.state).stage, None | Some(Stage::Starting | Stage::Installing))
    }

    fn check(&self) -> Result<(), Stop> {
        if lock(&self.state).is_cancelled { Err(Stop::Cancelled) } else { Ok(()) }
    }
}

/// `after` 다음 단계와 그 번호. 잠시 기다려도 없으면 None이다.
pub fn next_stage(id: &str, after: u64) -> Option<(u64, Stage)> {
    let known = lock(&RUNNING).get(id).cloned();
    let Some(progress) = known else {
        std::thread::sleep(TICK);
        return None;
    };
    let is_old = |state: &mut State| state.number <= after;
    let waited = progress.changed.wait_timeout_while(lock(&progress.state), Duration::from_secs(1), is_old);
    let (state, _) = waited.unwrap_or_else(PoisonError::into_inner);
    (state.number > after).then(|| state.stage.clone().map(|stage| (state.number, stage))).flatten()
}

pub fn send_code(id: &str, code: String) {
    lock(&progress(id).state).code = Some(code);
}

/// 시작하기 전에 불러도 된다. 끝난 뒤에는 부르지 않는다.
pub fn cancel(id: &str) {
    lock(&progress(id).state).is_cancelled = true;
}

/// 끝날 때까지 돌아오지 않는다. 프로그램이 없으면 공식 설치 프로그램으로 먼저 설치한다.
/// `folder`는 로그인을 둘 폴더다. 없으면 CLI의 기본 자리에 로그인한다.
pub fn sign_in(host: &dyn Host, id: &str, service: Service, folder: Option<&str>) -> Outcome {
    let progress = progress(id);
    let result = run(host, service, folder, &progress);
    lock(&RUNNING).remove(id);
    let outcome = match result {
        Ok(()) => Outcome::Finished,
        Err(Stop::Cancelled) => Outcome::Cancelled,
        // 그만둔 뒤에 나온 오류는 그만두어서 난 것이다.
        Err(Stop::Failed(_)) if lock(&progress.state).is_cancelled => Outcome::Cancelled,
        Err(Stop::Failed(message)) => Outcome::Failed { message },
    };
    let text = match &outcome {
        Outcome::Finished => text!("마침", "done"),
        Outcome::Cancelled => text!("그만둠", "canceled"),
        Outcome::Failed { message } => message,
    };
    log::note(text!("로그인", "Sign In"), &format!("{} {text}", service.key()));
    outcome
}

fn run(host: &dyn Host, service: Service, folder: Option<&str>, progress: &Progress) -> Result<(), Stop> {
    progress.check()?;
    progress.set(Stage::Starting);
    let program = match (host.sign_in_program(service), Installer::of(service)) {
        (Err(Problem::ExecutableNotFound), Some(installer)) => {
            progress.set(Stage::Installing);
            installer.run(progress).map_err(|stop| match stop {
                Stop::Cancelled => stop,
                Stop::Failed(_) => Stop::Failed(message!(
                    "{}를 설치하지 못했습니다. 인터넷 연결을 확인하세요.",
                    "Couldn't install {}. Check your internet connection.",
                    program_name(service)
                )),
            })?;
            progress.set(Stage::Starting);
            host.sign_in_program(service)
        }
        (program, _) => program,
    };
    let program = program.map_err(|problem| {
        let name = program_name(service);
        Stop::Failed(match problem {
            Problem::ExecutableNotFound => message!("{name}를 찾지 못했습니다.", "Couldn't find {name}."),
            _ => message!("{name}를 실행하지 못했습니다.", "Couldn't run {name}."),
        })
    })?;
    let mut environment = program.environment;
    let variable = match service {
        Service::Claude => "CLAUDE_CONFIG_DIR",
        Service::Codex => "CODEX_HOME",
        Service::Antigravity => "",
    };
    if let Some(folder) = folder.filter(|_| !variable.is_empty()) {
        environment.insert(variable.into(), folder.into());
    }
    match service {
        Service::Codex => with_codex(&program.path, &environment, progress),
        Service::Claude => with_command(service, &program.path, &["auth", "login"], environment, progress),
        Service::Antigravity => with_command(service, &program.path, &["login"], environment, progress),
    }
}

fn program_name(service: Service) -> &'static str {
    match service {
        Service::Claude => "Claude Code",
        Service::Codex => "Codex",
        Service::Antigravity => "Antigravity CLI",
    }
}

fn with_codex(path: &Path, environment: &BTreeMap<String, String>, progress: &Progress) -> Result<(), Stop> {
    let started = codex_api::start_login(path, environment, TIMEOUT, &|| progress.check().is_err());
    let (mut login, link) = started.map_err(|_| {
        Stop::Failed(text!("Codex 로그인을 시작하지 못했습니다.", "Couldn't start signing in to Codex.").into())
    })?;
    if !is_sign_in_link(Service::Codex, &link) {
        return Err(Stop::Failed(
            text!("Codex 로그인을 시작하지 못했습니다.", "Couldn't start signing in to Codex.").into(),
        ));
    }
    progress.set(Stage::Waiting { link, is_open: false, shows_code: false });
    loop {
        progress.check()?;
        match login.finished(TICK)? {
            Some(true) => return Ok(()),
            Some(false) => return Err(ProcessError::Closed.into()),
            None => {}
        }
    }
}

fn with_command(
    service: Service,
    path: &Path,
    arguments: &[&str],
    mut environment: BTreeMap<String, String>,
    progress: &Progress,
) -> Result<(), Stop> {
    let browser = BrowserStandIn::new(service);
    if let Some(browser) = &browser {
        environment.insert("BROWSER".into(), browser.program().display().to_string());
        // AGY는 `BROWSER`를 보지 않고 PATH에서 `open`을 찾는다.
        let path = environment.get("PATH").cloned().unwrap_or_default();
        environment.insert("PATH".into(), format!("{}:{path}", browser.folder.display()));
    }
    let mut process = LineProcess::start(path, arguments, &environment, &std::env::temp_dir(), TIMEOUT)?;
    let mut printed: Option<(String, Instant)> = None;
    let mut code_sent_at: Option<Instant> = None;
    loop {
        progress.check()?;
        if !progress.is_waiting() {
            if let Some(link) = browser.as_ref().and_then(BrowserStandIn::link) {
                progress.set(Stage::Waiting { link, is_open: false, shows_code: false });
            } else if let Some((link, printed_at)) = &printed
                && (browser.is_none() || printed_at.elapsed() >= BROWSER_GRACE)
            {
                // Claude Code가 찍는 링크는 브라우저로 여는 것과 달라 코드를 보여 준다.
                let (is_open, shows_code) = (browser.is_none(), service == Service::Claude);
                progress.set(Stage::Waiting { link: link.clone(), is_open, shows_code });
            }
        }
        let code = lock(&progress.state).code.take();
        if let Some(code) = code {
            process.write_line(code.trim())?;
            code_sent_at = Some(Instant::now());
            progress.set(Stage::Checking);
        }
        if code_sent_at.is_some_and(|sent_at| sent_at.elapsed() >= CODE_TIMEOUT) {
            return Err(Stop::Failed(text!("코드가 맞지 않습니다.", "The code is incorrect.").into()));
        }
        match process.read_line_within(TICK) {
            Ok(Some(line)) if printed.is_none() => {
                let link = link_in(service, &String::from_utf8_lossy(&line));
                printed = link.map(|link| (link, Instant::now()));
            }
            Ok(_) => {}
            Err(ProcessError::Closed) if process.succeeded() => return Ok(()),
            Err(error) => return Err(error.into()),
        }
    }
}

fn link_in(service: Service, line: &str) -> Option<String> {
    let link = &line[line.find("https://")?..];
    let end = link.find(|character: char| character.is_whitespace() || character.is_control()).unwrap_or(link.len());
    Some(link[..end].to_owned()).filter(|link| is_sign_in_link(service, link))
}

/// 회사의 로그인 페이지만 연다.
fn is_sign_in_link(service: Service, link: &str) -> bool {
    let sites: &[&str] = match service {
        Service::Claude => &["claude.ai", "claude.com", "anthropic.com"],
        Service::Codex => &["openai.com", "chatgpt.com"],
        Service::Antigravity => &["accounts.google.com"],
    };
    let Some(rest) = link.strip_prefix("https://") else { return false };
    let host = rest.split(['/', '?', '#']).next().unwrap_or_default().to_lowercase();
    let is_plain = !link.contains(|character: char| character.is_whitespace() || character.is_control());
    is_plain && sites.iter().any(|site| host == *site || host.ends_with(&format!(".{site}")))
}

/// 브라우저 대신 실행돼 CLI가 열려던 링크를 받아 적는 스크립트
struct BrowserStandIn {
    service: Service,
    folder: PathBuf,
}

impl BrowserStandIn {
    /// 윈도우에는 대신 세울 스크립트가 없어 CLI가 브라우저를 연다.
    #[cfg(not(unix))]
    fn new(_: Service) -> Option<Self> {
        None
    }

    #[cfg(unix)]
    fn new(service: Service) -> Option<Self> {
        use std::io::Write;
        use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
        use std::sync::atomic::{AtomicUsize, Ordering};
        const SCRIPT: &str =
            "#!/bin/sh\nd=\"${0%/*}\"\nprintf '%s\\n' \"$1\" > \"$d/part\" && /bin/mv \"$d/part\" \"$d/link\"\n";
        static COUNT: AtomicUsize = AtomicUsize::new(0);
        // 맥의 시계는 마이크로초까지만 달라, 함께 시작한 로그인은 시각이 같을 수 있다.
        let count = COUNT.fetch_add(1, Ordering::Relaxed);
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).ok()?.as_nanos();
        let folder = std::env::temp_dir().join(format!("agentusage-login-{}-{now}-{count}", std::process::id()));
        std::fs::DirBuilder::new().mode(0o700).create(&folder).ok()?;
        let stand_in = Self { service, folder };
        let mut options = std::fs::OpenOptions::new();
        let mut file = options.write(true).create_new(true).mode(0o700).open(stand_in.program()).ok()?;
        file.write_all(SCRIPT.as_bytes()).ok()?;
        Some(stand_in)
    }

    fn program(&self) -> PathBuf {
        self.folder.join("open")
    }

    fn link(&self) -> Option<String> {
        let text = std::fs::read_to_string(self.folder.join("link")).ok()?;
        Some(text.trim().to_owned()).filter(|link| is_sign_in_link(self.service, link))
    }
}

impl Drop for BrowserStandIn {
    fn drop(&mut self) {
        _ = std::fs::remove_dir_all(&self.folder);
    }
}

/// 회사가 내놓은 설치 프로그램
struct Installer {
    program: PathBuf,
    arguments: Vec<String>,
}

impl Installer {
    /// Claude는 Claude Code가 없어도 웹 로그인으로 볼 수 있어 설치하지 않는다.
    fn of(service: Service) -> Option<Self> {
        let page = match service {
            Service::Claude => return None,
            Service::Codex => "https://chatgpt.com/codex/install",
            Service::Antigravity => "https://antigravity.google/cli/install",
        };
        let program = |path: &str, arguments: &[&str]| Self {
            program: path.into(),
            arguments: arguments.iter().map(|argument| (*argument).to_owned()).collect(),
        };
        // 받다가 끊긴 것을 실행하지 않게 다 받은 뒤에 실행한다.
        Some(if cfg!(windows) {
            let script = format!(
                "$ErrorActionPreference = 'Stop'; $script = Invoke-RestMethod '{page}.ps1'; Invoke-Expression $script"
            );
            let powershell = r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe";
            program(powershell, &["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", &script])
        } else {
            program(
                "/bin/bash",
                &["-c", &format!("script=$(curl -fsSL '{page}.sh') && printf '%s\\n' \"$script\" | /bin/bash")],
            )
        })
    }

    fn run(&self, progress: &Progress) -> Result<(), Stop> {
        let mut environment: BTreeMap<String, String> = std::env::vars().collect();
        environment.insert("CODEX_NON_INTERACTIVE".into(), "1".into());
        if cfg!(unix) {
            // 설치할 자리가 PATH에 있으면 설치 프로그램이 셸 설정을 고치지 않는다.
            let home = environment.get("HOME").cloned().unwrap_or_default();
            environment.insert("PATH".into(), format!("{home}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"));
        }
        let arguments: Vec<&str> = self.arguments.iter().map(String::as_str).collect();
        let folder = std::env::temp_dir();
        let mut process = LineProcess::start(&self.program, &arguments, &environment, &folder, INSTALL_TIMEOUT)?;
        loop {
            progress.check()?;
            match process.read_line_within(TICK) {
                Ok(_) => {}
                Err(ProcessError::Closed) if process.succeeded() => return Ok(()),
                Err(error) => return Err(error.into()),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::Program;
    use crate::host::testing::Nobody;
    use serde_json::json;

    /// `examples/stand_in.rs`를 공식 CLI 대신 실행한다. `ends`는 로그인이 어떻게 끝날지다.
    fn sign_in_with(ends: &str, id: &str, service: Service, folder: Option<&str>) -> Outcome {
        let program = || {
            if ends == "missing" {
                return Err(Problem::ExecutableNotFound);
            }
            let tests = std::env::current_exe().unwrap();
            let path = tests.ancestors().nth(2).unwrap().join("examples").join("stand_in");
            let environment = [("ENDS".into(), ends.into())].into();
            Ok(Program { path: path.with_extension(std::env::consts::EXE_EXTENSION), environment })
        };
        sign_in(&Nobody { sign_in: Some(&program), ..Nobody::default() }, id, service, folder)
    }

    /// 로그인하면서 나온 단계와 끝. `act`는 단계가 바뀔 때마다 부른다.
    fn watch(service: Service, ends: &'static str, act: impl Fn(&str, &Stage)) -> (Vec<Stage>, Outcome) {
        let id = format!("{service:?}-{ends}");
        std::thread::scope(|scope| {
            let signing_in = scope.spawn(|| sign_in_with(ends, &id, service, Some("/folder")));
            let (mut number, mut stages) = (0, vec![]);
            while !signing_in.is_finished() {
                if let Some((next, stage)) = next_stage(&id, number) {
                    act(&id, &stage);
                    number = next;
                    stages.push(stage);
                }
            }
            (stages, signing_in.join().unwrap())
        })
    }

    fn waiting(link: &str, is_open: bool, shows_code: bool) -> Stage {
        Stage::Waiting { link: link.into(), is_open, shows_code }
    }

    #[test]
    fn codex_waits_for_the_browser_and_says_when_it_ended() {
        let link = waiting("https://auth.openai.com/oauth/authorize?folder=/folder", false, false);
        let (stages, outcome) = watch(Service::Codex, "well", |_, _| {});
        assert_eq!((stages.last(), outcome), (Some(&link), Outcome::Finished));
        let (_, outcome) = watch(Service::Codex, "badly", |_, _| {});
        assert_eq!(outcome, Outcome::Failed { message: "로그인을 마치지 못했습니다.".into() });
    }

    #[test]
    fn a_login_can_be_given_up() {
        let started = Instant::now();
        for service in [Service::Codex, Service::Claude, Service::Antigravity] {
            let (_, outcome) = watch(service, "never", |id, stage| {
                if matches!(stage, Stage::Waiting { .. }) {
                    cancel(id);
                }
            });
            assert_eq!(outcome, Outcome::Cancelled, "{service:?}");
        }
        // 링크를 받기 전에도 그만둘 수 있다.
        std::thread::scope(|scope| {
            let signing_in = scope.spawn(|| sign_in_with("silent", "silent", Service::Codex, None));
            std::thread::sleep(Duration::from_millis(500));
            cancel("silent");
            let cancelled = Instant::now();
            assert_eq!(signing_in.join().unwrap(), Outcome::Cancelled);
            assert!(cancelled.elapsed() < Duration::from_secs(5));
        });
        assert!(started.elapsed() < Duration::from_secs(30));
        cancel("early");
        assert_eq!(sign_in_with("never", "early", Service::Codex, None), Outcome::Cancelled);
        assert!(lock(&RUNNING).get("early").is_none(), "끝난 로그인은 남지 않음");
    }

    /// 브라우저로 여는 링크는 저절로 끝나고, 찍은 링크는 코드를 넣어야 끝난다.
    #[test]
    #[cfg(unix)]
    fn claude_gives_the_link_it_would_have_opened() {
        let (stages, outcome) = watch(Service::Claude, "well", |_, _| {});
        let link = waiting("https://claude.com/cai/oauth/authorize?folder=/folder&a=b", false, false);
        assert_eq!((stages.last(), outcome), (Some(&link), Outcome::Finished));
    }

    #[test]
    fn claude_takes_the_code_of_the_printed_link() {
        let (stages, outcome) = watch(Service::Claude, "code", |id, stage| {
            if matches!(stage, Stage::Waiting { .. }) {
                send_code(id, " 1234 ".into());
            }
        });
        let link = waiting("https://claude.ai/oauth/authorize?short", cfg!(windows), true);
        assert_eq!(stages[stages.len() - 2..], [link, Stage::Checking]);
        assert_eq!(outcome, Outcome::Finished);
    }

    #[test]
    fn antigravity_gives_its_link_too() {
        let (stages, outcome) = watch(Service::Antigravity, "well", |_, _| {});
        let link = waiting("https://accounts.google.com/o/oauth2/auth?a=b", cfg!(windows), false);
        assert_eq!((stages.last(), outcome), (Some(&link), Outcome::Finished));
    }

    #[test]
    fn claude_code_is_not_installed_for_the_user() {
        let outcome = sign_in_with("missing", "missing", Service::Claude, None);
        assert_eq!(outcome, Outcome::Failed { message: "Claude Code를 찾지 못했습니다.".into() });
    }

    #[test]
    fn only_pages_of_the_company_are_opened() {
        for (link, is_allowed) in [
            ("https://claude.ai/oauth", true),
            ("https://platform.claude.com/oauth?x=1", true),
            ("https://CLAUDE.AI/oauth", true),
            ("http://claude.ai/oauth", false),
            ("https://claude.ai.example.com/", false),
            ("https://notclaude.ai/", false),
            ("https://claude.ai@example.com/", false),
            ("https://example.com/?https://claude.ai/", false),
        ] {
            assert_eq!(is_sign_in_link(Service::Claude, link), is_allowed, "{link}");
        }
        let printed = link_in(Service::Codex, "열기: https://auth.openai.com/a?b=c 를 여세요");
        assert_eq!(printed.as_deref(), Some("https://auth.openai.com/a?b=c"));
    }

    #[test]
    #[cfg(unix)]
    fn an_installer_must_end_well() {
        let install = |script: &str| {
            let installer = Installer { program: "/bin/bash".into(), arguments: vec!["-c".into(), script.into()] };
            installer.run(&Progress::default())
        };
        let checks = "echo 받는 중; case \"$PATH\" in \"$HOME/.local/bin:\"*) test \"$CODEX_NON_INTERACTIVE\" = 1;; *) exit 1;; esac";
        assert!(install(checks).is_ok());
        assert!(matches!(install("exit 3"), Err(Stop::Failed(_))));
        // 받지 못했으면 빈 스크립트를 잘 끝난 것으로 보지 않는다.
        let command = Installer::of(Service::Codex).unwrap().arguments[1].replace("curl -fsSL", "false");
        assert!(matches!(install(&command), Err(Stop::Failed(_))));
    }

    #[test]
    fn stages_and_outcomes_have_the_shape_the_apps_read() {
        assert_eq!(
            json!(waiting("https://claude.ai/", true, false)),
            json!({"kind": "waiting", "link": "https://claude.ai/", "is_open": true, "shows_code": false})
        );
        assert_eq!(json!(Outcome::Finished), json!({"kind": "finished"}));
        assert_eq!(json!(Outcome::Failed { message: "x".into() }), json!({"kind": "failed", "message": "x"}));
    }
}
