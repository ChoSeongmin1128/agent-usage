//! Claude Code와 같은 잠금을 같은 순서로 잡는다.
//!
//! Claude Code 2.1.288은 토큰을 갱신할 때 폴더 안의 갱신 잠금과 옛 버전이 쓰던 `<폴더 실경로>.lock`을 함께 잡고, 저장할 때
//! 저장 잠금을 잡는다. `.claude.json`은 `<파일>.lock`을 잡고 다시 읽은 뒤 바꾼 값만 쓴다. 앱도 이 잠금을 잡아야 서로의 변경을
//! 덮지 않는다. 소유자 기록(`.oauth_refresh.lock.owner`)이 없는 잠금은 가로채지 않고 기다리므로 앱은 기록을 쓰지 않는다.

use std::fs::{self, File, FileTimes, OpenOptions};
use std::io::{self, ErrorKind};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{RecvTimeoutError, Sender, channel};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread::JoinHandle;
use std::time::{Duration, Instant, SystemTime};

/// Claude Code는 잠금 폴더의 수정 시각으로 살아 있는지 본다.
const RENEWAL: Duration = Duration::from_secs(5);

/// 버리면 풀리는 잠금
pub struct ClaudeLock {
    held: Arc<Mutex<Vec<PathBuf>>>,
    renewal: Option<(Sender<()>, JoinHandle<()>)>,
}

impl ClaudeLock {
    /// 시간 안에 모두 잡지 못하면 잡은 것을 놓고 `WouldBlock`을 돌려준다.
    /// `logins`는 폴더와 `.claude.json`이고, 두 프로세스가 엇갈려 잡지 않게 폴더 순서로 잡는다.
    pub fn take(mut logins: Vec<(PathBuf, PathBuf)>, timeout: Duration) -> io::Result<Self> {
        logins.sort();
        let held = Arc::new(Mutex::new(Vec::new()));
        let lock = Self { held: held.clone(), renewal: Some(renew(held)) };
        let deadline = Instant::now() + timeout;
        for (folder, profile) in logins {
            for (path, stale) in paths(&folder, &profile)? {
                wait_for(&path, stale, deadline)?;
                lock.held.lock().unwrap_or_else(PoisonError::into_inner).push(path);
            }
        }
        Ok(lock)
    }
}

impl Drop for ClaudeLock {
    fn drop(&mut self) {
        if let Some((stop, thread)) = self.renewal.take() {
            drop(stop);
            _ = thread.join();
        }
        for path in self.held.lock().unwrap_or_else(PoisonError::into_inner).iter().rev() {
            _ = fs::remove_dir(path);
        }
    }
}

/// 잠금 폴더와, 이보다 오래 그대로면 주인이 없는 것으로 보는 시간. Claude Code와 같은 기준이다.
fn paths(folder: &Path, profile: &Path) -> io::Result<[(PathBuf, Duration); 4]> {
    let (minute, seconds) = (Duration::from_secs(60), Duration::from_secs);
    Ok([
        (folder.join(".oauth_refresh.lock"), minute),
        (fs::canonicalize(folder)?.with_added_extension("lock"), minute),
        (folder.join(".storage-write.lock"), seconds(15)),
        (profile.with_added_extension("lock"), seconds(10)),
    ])
}

fn wait_for(path: &Path, stale: Duration, deadline: Instant) -> io::Result<()> {
    loop {
        match fs::create_dir(path) {
            Err(error) if error.kind() == ErrorKind::AlreadyExists => {}
            result => return result,
        }
        if Instant::now() >= deadline {
            return Err(ErrorKind::WouldBlock.into());
        }
        let modified = fs::metadata(path).and_then(|data| data.modified());
        let is_stale = modified.is_ok_and(|time| SystemTime::now().duration_since(time).is_ok_and(|age| age > stale));
        // 비어 있지 않은 폴더는 지워지지 않는다. 그때는 끝까지 기다린다.
        if !(is_stale && fs::remove_dir(path).is_ok()) {
            std::thread::sleep(Duration::from_millis(100));
        }
    }
}

fn renew(held: Arc<Mutex<Vec<PathBuf>>>) -> (Sender<()>, JoinHandle<()>) {
    let (stop, stopped) = channel();
    let thread = std::thread::spawn(move || {
        while stopped.recv_timeout(RENEWAL) == Err(RecvTimeoutError::Timeout) {
            for path in held.lock().unwrap_or_else(PoisonError::into_inner).iter() {
                _ = open_folder(path)
                    .and_then(|folder| folder.set_times(FileTimes::new().set_modified(SystemTime::now())));
            }
        }
    });
    (stop, thread)
}

fn open_folder(path: &Path) -> io::Result<File> {
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        use windows_sys::Win32::Storage::FileSystem::{FILE_FLAG_BACKUP_SEMANTICS, FILE_WRITE_ATTRIBUTES};
        options.access_mode(FILE_WRITE_ATTRIBUTES).custom_flags(FILE_FLAG_BACKUP_SEMANTICS);
    }
    options.open(path)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn login() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let directory = tempfile::tempdir().unwrap();
        let folder = directory.path().join("claude");
        fs::create_dir(&folder).unwrap();
        let profile = folder.join(".claude.json");
        (directory, folder, profile)
    }

    fn take(folder: &Path, profile: &Path) -> io::Result<ClaudeLock> {
        ClaudeLock::take(vec![(folder.into(), profile.into())], Duration::from_millis(250))
    }

    fn age(path: &Path, seconds: u64) {
        let time = SystemTime::now() - Duration::from_secs(seconds);
        open_folder(path).unwrap().set_times(FileTimes::new().set_modified(time)).unwrap();
    }

    #[test]
    fn everything_claude_code_locks_is_held_and_let_go() {
        let (_directory, folder, profile) = login();
        let paths = paths(&folder, &profile).unwrap().map(|(path, _)| path);
        assert_eq!(paths[1].file_name().unwrap(), "claude.lock");
        let lock = take(&folder, &profile).unwrap();
        assert!(paths.iter().all(|path| path.is_dir()));
        assert_eq!(take(&folder, &profile).err().unwrap().kind(), ErrorKind::WouldBlock);
        drop(lock);
        assert!(paths.iter().all(|path| !path.exists()));
    }

    #[test]
    fn a_lock_held_by_claude_code_is_waited_for_and_an_abandoned_one_is_cleared() {
        for index in 0..4 {
            let (_directory, folder, profile) = login();
            let paths = paths(&folder, &profile).unwrap();
            let (held, stale) = &paths[index];
            fs::create_dir(held).unwrap();
            age(held, stale.as_secs() - 5);
            assert_eq!(take(&folder, &profile).err().unwrap().kind(), ErrorKind::WouldBlock, "{held:?}");
            let left: Vec<_> = paths.iter().filter(|(path, _)| path.exists()).collect();
            assert_eq!(left.len(), 1, "먼저 잡은 잠금도 놓아야 한다: {left:?}");
            age(held, stale.as_secs() + 5);
            assert!(take(&folder, &profile).is_ok(), "{held:?}");
        }
    }

    #[test]
    fn a_lock_with_something_inside_is_never_removed() {
        let (_directory, folder, profile) = login();
        let held = &paths(&folder, &profile).unwrap()[1].0;
        fs::create_dir(held).unwrap();
        fs::write(held.join("owner"), "held").unwrap();
        age(held, 120);
        assert_eq!(take(&folder, &profile).err().unwrap().kind(), ErrorKind::WouldBlock);
        assert!(held.join("owner").exists());
    }

    #[test]
    fn a_missing_folder_is_not_a_busy_one() {
        let (_directory, folder, profile) = login();
        fs::remove_dir(&folder).unwrap();
        assert_ne!(take(&folder, &profile).err().unwrap().kind(), ErrorKind::WouldBlock);
    }
}
