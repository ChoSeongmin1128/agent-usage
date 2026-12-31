//! 다른 사용자가 읽지 못하는 파일을 쓰다가 끊겨도 앞의 내용이 남게 바꾼다.

use std::fs::{self, File, OpenOptions};
use std::io::{ErrorKind, Result, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

/// 새 파일을 다 쓴 뒤에 이름을 바꾼다.
pub fn replace(path: &Path, data: &[u8]) -> Result<()> {
    discard_copy(path);
    let mut file = private(&copy(path), true)?;
    file.write_all(data)?;
    file.sync_all()?;
    drop(file);
    patiently(|| fs::rename(copy(path), path)).inspect_err(|_| discard_copy(path))
}

/// 쓰다가 끊긴 새 파일이 있으면 지운다.
pub fn discard_copy(path: &Path) {
    _ = fs::remove_file(copy(path));
}

fn copy(path: &Path) -> PathBuf {
    path.with_added_extension("agentusage-new")
}

/// 다른 사용자가 들여다보지 못하는 폴더. 있으면 그대로 둔다.
pub fn private_folder(path: &Path) -> Result<()> {
    let mut builder = fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
    builder.create(path)
}

pub fn private(path: &Path, truncate: bool) -> Result<File> {
    let mut options = OpenOptions::new();
    options.create(true).write(true).truncate(truncate);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    options.open(path)
}

/// 윈도우에서는 백신이나 다른 프로세스가 파일을 잠깐 잡고 있으면 읽기와 바꿔 쓰기가 거절된다.
pub fn patiently<T>(work: impl Fn() -> Result<T>) -> Result<T> {
    for _ in 0..20 {
        match work() {
            Err(error) if cfg!(windows) && error.kind() != ErrorKind::NotFound => {
                std::thread::sleep(Duration::from_millis(10));
            }
            result => return result,
        }
    }
    work()
}
