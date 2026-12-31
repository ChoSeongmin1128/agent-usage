use crate::account::Account;
use crate::fetch::block_keys;
use crate::files::{patiently, private, private_folder, replace};
use crate::host::Problem;
use crate::query::is_block;
use crate::reading::{Reading, Service};
use crate::time::UnixTime;
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::{Value, from_value};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::fs::{self, File, TryLockError};
use std::io::ErrorKind;
use std::path::PathBuf;
use std::time::{Duration, Instant};

/// 계정 하나의 마지막 조회. 실패해도 마지막으로 읽은 값은 지우지 않는다.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Record {
    pub reading: Option<Reading>,
    pub attempted_at: Option<UnixTime>,
    pub failures: u32,
    pub problem: Option<Problem>,
}

impl Record {
    /// 지금 보여도 되는 값만 남긴 기록
    pub fn without_ended(mut self, now: UnixTime) -> Self {
        self.reading = self.reading.map(|reading| reading.without_ended(now));
        self
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ReportSupport {
    Supported,
    TooOld,
    /// 보고 대신 모델이 답한 적이 있음
    ModelAnswered,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct AntigravityCheck {
    pub installation: String,
    pub support: ReportSupport,
}

/// 앱과 명령줄이 함께 쓰는 기록. 토큰, 쿠키, 원본 응답은 적지 않는다.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Contents {
    pub records: BTreeMap<String, Record>,
    /// 서버가 다시 묻지 말라고 한 시각
    pub blocked_until: BTreeMap<String, UnixTime>,
    /// 토큰 갱신을 Claude Code에 맡긴 시각
    pub login_refreshed_at: BTreeMap<String, UnixTime>,
    pub reset_credits_asked_at: BTreeMap<String, UnixTime>,
    pub antigravity: Option<AntigravityCheck>,
    /// 서비스마다 메뉴바에 보일 계정
    pub menu_bar: BTreeMap<Service, String>,
}

/// 읽지 못하는 항목만 버린다. 다른 판이 적은 값 하나 때문에 막힌 시각이나 고른 계정까지 잃지 않는다.
impl From<Value> for Contents {
    fn from(mut value: Value) -> Self {
        fn all<K: Ord + DeserializeOwned, T: DeserializeOwned>(value: Value) -> BTreeMap<K, T> {
            let Value::Object(items) = value else { return BTreeMap::new() };
            let read = |(key, item)| Some((from_value(Value::String(key)).ok()?, from_value(item).ok()?));
            items.into_iter().filter_map(read).collect()
        }
        let mut take = |name: &str| value.get_mut(name).map(Value::take).unwrap_or_default();
        Self {
            records: all(take("records")),
            blocked_until: all(take("blocked_until")),
            login_refreshed_at: all(take("login_refreshed_at")),
            reset_credits_asked_at: all(take("reset_credits_asked_at")),
            antigravity: from_value(take("antigravity")).unwrap_or_default(),
            menu_bar: all(take("menu_bar")),
        }
    }
}

impl Contents {
    /// 계정의 모든 로그인이 막혔으면 가장 먼저 풀리는 시각. 막히지 않은 로그인이 하나라도 있으면 그것으로 묻는다.
    pub fn blocked(&self, account: &Account, now: UnixTime) -> Option<UnixTime> {
        let ends: Option<Vec<_>> =
            account.logins.iter().map(|login| self.block(&block_keys(account, login), now)).collect();
        ends?.into_iter().reduce(UnixTime::earlier)
    }

    pub fn block(&self, keys: &[String], now: UnixTime) -> Option<UnixTime> {
        keys.iter()
            .filter_map(|key| self.blocked_until.get(key).copied())
            .filter(|until| is_block(*until, now))
            .reduce(UnixTime::later)
    }
}

/// 기록을 쓰지 못하면 재요청 제한을 지킬 수 없으므로 조회도 하지 않는다.
#[derive(Debug)]
pub struct LedgerError;

impl From<std::io::Error> for LedgerError {
    fn from(_: std::io::Error) -> Self {
        Self
    }
}

/// 버리면 풀리는 잠금
pub struct Lock(File);

impl Drop for Lock {
    /// 파일을 닫기만 하면 그때 만들어지던 자식 프로세스가 잠금을 이어 가질 수 있어 직접 푼다.
    fn drop(&mut self) {
        _ = self.0.unlock();
    }
}

pub struct Ledger {
    directory: PathBuf,
}

const UPDATE_TIMEOUT: Duration = Duration::from_secs(2);

impl Ledger {
    pub fn directory(&self) -> &std::path::Path {
        &self.directory
    }

    pub fn new(directory: impl Into<PathBuf>) -> Self {
        Self { directory: directory.into() }
    }

    /// 파일을 통째로 바꿔 쓰므로 잠그지 않아도 한 시점의 값이다.
    pub fn contents(&self) -> Contents {
        self.read().unwrap_or_default()
    }

    /// 아직 없거나 깨진 파일은 빈 기록이다. 읽지 못한 파일을 빈 기록으로 덮어쓰지 않게 가린다.
    fn read(&self) -> std::io::Result<Contents> {
        match patiently(|| fs::read(self.file())) {
            Ok(data) => Ok(serde_json::from_slice::<Value>(&data).unwrap_or_default().into()),
            Err(error) if error.kind() == ErrorKind::NotFound => Ok(Contents::default()),
            Err(error) => Err(error),
        }
    }

    pub fn update<T>(&self, change: impl FnOnce(&mut Contents) -> T) -> Result<T, LedgerError> {
        let _lock = self.lock("ledger", UPDATE_TIMEOUT)?.ok_or(LedgerError)?;
        let previous = self.read()?;
        let mut next = previous.clone();
        let value = change(&mut next);
        if next != previous {
            replace(&self.file(), &serde_json::to_vec(&next).map_err(|_| LedgerError)?)?;
        }
        Ok(value)
    }

    /// 로그인 하나를 두 프로세스가 동시에 조회하지 않게 한다. 앞선 조회가 끝나지 않으면 None이다.
    pub fn lock_login(&self, key: &str, timeout: Duration) -> Result<Option<Lock>, LedgerError> {
        self.lock(&format!("login-{}", digest(key)), timeout)
    }

    /// 프로세스가 비정상으로 끝나도 운영체제가 잠금을 푼다.
    fn lock(&self, name: &str, timeout: Duration) -> Result<Option<Lock>, LedgerError> {
        self.prepare()?;
        let file = private(&self.directory.join(format!("{name}.lock")), false)?;
        let started = Instant::now();
        loop {
            match file.try_lock() {
                Ok(()) => return Ok(Some(Lock(file))),
                Err(TryLockError::WouldBlock) if started.elapsed() < timeout => {
                    std::thread::sleep(Duration::from_millis(10));
                }
                Err(TryLockError::WouldBlock) => return Ok(None),
                Err(TryLockError::Error(_)) => return Err(LedgerError),
            }
        }
    }

    fn file(&self) -> PathBuf {
        self.directory.join("ledger.json")
    }

    fn prepare(&self) -> Result<(), LedgerError> {
        Ok(private_folder(&self.directory)?)
    }
}

/// 마지막으로 한 뒤 `interval`초가 지났으면 지금 했다고 적고 `true`를 돌려준다. 시계가 뒤로 갔으면 지난 것으로 본다.
pub(crate) fn claim(done_at: &mut BTreeMap<String, UnixTime>, key: &str, interval: f64, now: UnixTime) -> bool {
    let is_due = !done_at.get(key).is_some_and(|last| (0.0..interval).contains(&now.since(*last)));
    if is_due {
        done_at.insert(key.to_owned(), now);
    }
    is_due
}

pub(crate) fn digest(value: &str) -> String {
    Sha256::digest(value).iter().take(16).map(|byte| format!("{byte:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ledger() -> (tempfile::TempDir, Ledger) {
        let directory = tempfile::tempdir().unwrap();
        let ledger = Ledger::new(directory.path().join("usage"));
        (directory, ledger)
    }

    #[test]
    fn changes_from_two_ledgers_are_both_kept() {
        let (directory, _) = ledger();
        let path = directory.path().join("shared");
        std::thread::scope(|scope| {
            for writer in 0..4 {
                let path = path.clone();
                scope.spawn(move || {
                    let ledger = Ledger::new(path);
                    for index in 0..25 {
                        ledger
                            .update(|contents| {
                                contents.blocked_until.insert(format!("{writer}-{index}"), UnixTime(1.5));
                            })
                            .unwrap();
                    }
                });
            }
        });
        assert_eq!(Ledger::new(path).contents().blocked_until.len(), 100);
    }

    #[test]
    fn a_login_is_locked_until_the_first_reader_lets_go() {
        let (_directory, ledger) = ledger();
        let first = ledger.lock_login("a", Duration::ZERO).unwrap();
        assert!(first.is_some());
        assert!(ledger.lock_login("a", Duration::ZERO).unwrap().is_none());
        assert!(ledger.lock_login("b", Duration::ZERO).unwrap().is_some());
        drop(first);
        assert!(ledger.lock_login("a", Duration::ZERO).unwrap().is_some());
    }

    #[test]
    fn a_damaged_file_reads_as_empty_and_can_be_written_again() {
        let (_directory, ledger) = ledger();
        ledger.update(|contents| contents.blocked_until.insert("a".into(), UnixTime(1.0))).unwrap();
        fs::write(ledger.file(), "{").unwrap();
        assert_eq!(ledger.contents(), Contents::default());
        ledger.update(|contents| contents.blocked_until.insert("b".into(), UnixTime(2.0))).unwrap();
        assert_eq!(ledger.contents().blocked_until.len(), 1);
    }

    #[test]
    fn a_value_this_version_does_not_know_costs_only_itself() {
        let (_directory, ledger) = ledger();
        ledger.update(|_| ()).unwrap();
        let text = r#"{"records": {"a": {"problem": "from_the_future"}, "b": {"failures": 2}},
                       "blocked_until": {"x": 5.0}, "menu_bar": {"claude": "a", "other": "z"}, "antigravity": {"support": 1}}"#;
        fs::write(ledger.file(), text).unwrap();
        let contents = ledger.contents();
        assert_eq!(contents.records.keys().collect::<Vec<_>>(), ["b"]);
        assert_eq!(contents.blocked_until["x"], UnixTime(5.0));
        assert_eq!((contents.menu_bar.len(), contents.antigravity), (1, None));
    }

    #[cfg(unix)]
    #[test]
    fn a_file_that_cannot_be_read_is_not_replaced() {
        use std::os::unix::fs::PermissionsExt;
        let (_directory, ledger) = ledger();
        ledger.update(|contents| contents.records.insert("a".into(), Record::default())).unwrap();
        fs::set_permissions(ledger.file(), fs::Permissions::from_mode(0o000)).unwrap();
        assert!(ledger.update(|contents| contents.records.clear()).is_err());
        fs::set_permissions(ledger.file(), fs::Permissions::from_mode(0o600)).unwrap();
        assert!(ledger.contents().records.contains_key("a"));
    }

    #[test]
    fn a_place_that_cannot_be_written_is_an_error() {
        let directory = tempfile::tempdir().unwrap();
        let blocker = directory.path().join("file");
        fs::write(&blocker, "").unwrap();
        assert!(Ledger::new(blocker.join("usage")).update(|_| ()).is_err());
    }

    #[cfg(unix)]
    #[test]
    fn only_the_user_can_read_the_record() {
        use std::os::unix::fs::PermissionsExt;
        let (_directory, ledger) = ledger();
        ledger.update(|contents| contents.blocked_until.insert("a".into(), UnixTime(1.0))).unwrap();
        assert_eq!(fs::metadata(ledger.file()).unwrap().permissions().mode() & 0o777, 0o600);
        assert_eq!(fs::metadata(&ledger.directory).unwrap().permissions().mode() & 0o777, 0o700);
    }
}
