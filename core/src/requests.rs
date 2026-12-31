//! 명령이 켜져 있는 앱에 일을 맡기는 통로. 설정과 계정은 앱만 바꾸고, 되돌리기 어려운 일은 앱이 사용자에게 묻는다.
//! 폴더 하나에 부탁과 답을 파일로 주고받는다. 이 사용자만 읽고 쓸 수 있다.

use crate::files::{patiently, private_folder, replace};
use crate::host::Host;
use crate::process::is_running;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime};

const TICK: Duration = Duration::from_millis(100);
/// 켜져 있는 앱은 이보다 빨리 답한다. 넘으면 앱을 켠다.
const PATIENCE: Duration = Duration::from_millis(1_500);
const LAUNCH_TIMEOUT: Duration = Duration::from_secs(20);
/// 로그인과 확인 창은 사람을 기다린다.
const TIMEOUT: Duration = Duration::from_secs(900);
/// 모두 지우기. 앱은 끝나면서 이 폴더까지 지우고 답하지 않는다.
pub const RESET: &str = "reset";
/// 명령은 이보다 오래 기다리지 않는다. 넘은 부탁은 끊긴 명령이 남긴 것이다.
const STALE: Duration = Duration::from_secs(60);

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case", tag = "state")]
pub enum Reply {
    /// 앱이 받아서 하고 있다.
    Waiting {
        #[serde(default)]
        step: Option<Step>,
    },
    Done {
        #[serde(default)]
        data: Value,
    },
    Refused {
        reason: Refusal,
    },
    /// 하다가 실패했다. 까닭은 그 일을 한 곳의 글이다.
    Failed {
        message: String,
    },
}

/// 앱이 기다리는 것. 글은 명령이 정한다.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Step {
    /// 확인 창의 답
    Confirm,
    /// 브라우저에서 하는 로그인
    Browser,
    /// 브라우저에 나온 코드
    Code,
    /// CLI 설치
    Install,
    #[serde(other)]
    Unknown,
}

/// 앱이 하지 않은 까닭. 글은 명령이 정한다.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Refusal {
    Declined,
    AccountNotFound,
    NotForTerminal,
    /// 웹 로그인이라 앱의 창을 열었다.
    WebLogin,
    /// 로그인할 방법을 앱에서 골라야 해 계정 화면을 열었다.
    ChooseInApp,
    LoginCancelled,
    SettingNotSaved,
    NoUpdates,
    NoImport,
    CannotWrite,
    /// 명령과 앱의 판이 달라 서로 모르는 일
    #[serde(other)]
    Unknown,
}

/// 부탁한 일을 하지 못했을 때
#[derive(Debug, PartialEq)]
pub enum Undone {
    Refused(Refusal),
    Failed(String),
}

impl From<&str> for Undone {
    fn from(message: &str) -> Self {
        Self::Failed(message.into())
    }
}

/// 앱이 받은 부탁 하나
#[derive(Debug, PartialEq, Serialize)]
pub struct Request {
    pub id: String,
    pub request: Value,
}

pub struct Mailbox {
    folder: PathBuf,
}

impl Mailbox {
    pub fn of(directory: &Path) -> Self {
        Self { folder: directory.join("requests") }
    }

    fn request(&self, id: &str) -> PathBuf {
        self.folder.join(format!("{id}.json"))
    }

    /// 앱이 받은 부탁. 이름을 바꾸는 데 성공한 쪽만 맡으므로 두 번 하지 않는다.
    fn taken(&self, id: &str) -> PathBuf {
        self.folder.join(format!("{id}.taken"))
    }

    fn reply(&self, id: &str) -> PathBuf {
        self.folder.join(format!("{id}.reply"))
    }

    // 명령

    /// 앱이 끝낼 때까지 기다린다. 앱이 꺼져 있으면 켠다. `tell`은 사용자가 할 일을 알린다.
    pub fn ask(&self, host: &dyn Host, request: &Value, tell: &mut dyn FnMut(Step)) -> Result<Value, Undone> {
        self.ask_within(host, request, tell, PATIENCE, LAUNCH_TIMEOUT)
    }

    fn ask_within(
        &self,
        host: &dyn Host,
        request: &Value,
        tell: &mut dyn FnMut(Step),
        patience: Duration,
        launch_timeout: Duration,
    ) -> Result<Value, Undone> {
        let now = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).unwrap_or_default().as_nanos();
        let id = format!("{now}-{}", std::process::id());
        let sent =
            private_folder(&self.folder).and_then(|()| replace(&self.request(&id), request.to_string().as_bytes()));
        sent.map_err(|_| text!("앱에 일을 맡기지 못했습니다.", "Couldn't send the request to the app."))?;
        let result =
            self.wait(host, &id, tell, patience, launch_timeout).unwrap_or_else(|| match request["kind"].as_str() {
                Some(RESET) => Ok(Value::Null),
                _ => Err(text!(
                    "그사이 앱의 설정과 기록을 모두 지워 마치지 못했습니다.",
                    "The app's settings and history were erased meanwhile, so this didn't finish."
                )
                .into()),
            });
        for file in [self.request(&id), self.taken(&id), self.reply(&id)] {
            _ = patiently(|| fs::remove_file(&file));
        }
        result
    }

    /// 앱의 답. 모두 지우기는 답을 주고받는 폴더까지 지우므로 답이 없다. 지우지 못했으면 폴더가 남아 까닭이 온다.
    fn wait(
        &self,
        host: &dyn Host,
        id: &str,
        tell: &mut dyn FnMut(Step),
        patience: Duration,
        launch_timeout: Duration,
    ) -> Option<Result<Value, Undone>> {
        let started = Instant::now();
        let (mut is_launched, mut is_taken, mut told) = (false, false, None);
        loop {
            let reply = fs::read(self.reply(id)).ok().and_then(|data| serde_json::from_slice(&data).ok());
            is_taken = is_taken || reply.is_some();
            match reply {
                Some(Reply::Done { data }) => return Some(Ok(data)),
                Some(Reply::Refused { reason }) => return Some(Err(Undone::Refused(reason))),
                Some(Reply::Failed { message }) => return Some(Err(Undone::Failed(message))),
                Some(Reply::Waiting { step }) => {
                    if let Some(step) = step
                        && told != Some(step)
                    {
                        tell(step);
                        told = Some(step);
                    }
                    if started.elapsed() > TIMEOUT {
                        return Some(Err(text!("앱이 끝내지 못했습니다.", "The app couldn't finish.").into()));
                    }
                }
                None if !self.folder.exists() => return None,
                None if !is_taken && !is_launched && started.elapsed() > patience => {
                    host.open_app();
                    is_launched = true;
                }
                None if !is_taken && started.elapsed() > launch_timeout => {
                    return Some(Err(text!(
                        "앱이 답하지 않습니다. AgentUsage를 켠 뒤 다시 하세요.",
                        "The app isn't responding. Open AgentUsage and try again."
                    )
                    .into()));
                }
                None => {}
            }
            std::thread::sleep(TICK);
        }
    }

    // 앱

    /// 아직 받지 않은 부탁. 여러 곳에서 함께 불러도 하나는 한 번만 나온다.
    pub fn take(&self) -> Vec<Request> {
        if private_folder(&self.folder).is_err() {
            return vec![];
        }
        let files = fs::read_dir(&self.folder).into_iter().flatten().flatten();
        let age = |path: &Path| fs::metadata(path).and_then(|file| file.modified()).ok()?.elapsed().ok();
        let mut taken = Vec::new();
        for path in files.map(|file| file.path()) {
            let id = path.file_stem().unwrap_or_default().to_string_lossy().into_owned();
            let is_request = path.extension().is_some_and(|extension| extension == "json");
            if age(&path).is_some_and(|age| age > TIMEOUT) {
                _ = fs::remove_file(&path);
                continue;
            }
            if !is_request {
                continue;
            }
            if age(&path).is_some_and(|age| age > STALE) || !sender(&id).is_some_and(is_running) {
                _ = fs::remove_file(&path);
                continue;
            }
            let taken_path = self.taken(&id);
            if fs::rename(&path, &taken_path).is_err() {
                continue;
            }
            let request = patiently(|| fs::read(&taken_path)).ok().and_then(|data| serde_json::from_slice(&data).ok());
            if let Some(request) = request
                && self.answer(&id, &Reply::Waiting { step: None })
            {
                taken.push(Request { id, request });
            }
        }
        taken.sort_by(|one, other| one.id.cmp(&other.id));
        taken
    }

    /// 명령이 이미 끊겼으면 답을 남기지 않는다.
    pub fn answer(&self, id: &str, reply: &Reply) -> bool {
        let is_plain = !id.is_empty() && id.bytes().all(|byte| byte.is_ascii_digit() || byte == b'-');
        let Ok(text) = serde_json::to_vec(reply) else { return false };
        is_plain && self.taken(id).exists() && replace(&self.reply(id), &text).is_ok()
    }
}

/// 부탁한 명령의 프로세스
fn sender(id: &str) -> Option<u32> {
    id.rsplit_once('-')?.1.parse().ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::testing::Nobody;
    use serde_json::json;
    use std::sync::atomic::{AtomicUsize, Ordering};

    const SHORT: Duration = Duration::from_millis(300);

    #[test]
    fn a_request_is_done_by_the_app_and_leaves_nothing() {
        let folder = tempfile::tempdir().unwrap();
        let mailbox = Mailbox::of(folder.path());
        std::thread::scope(|scope| {
            let app = scope.spawn(|| {
                loop {
                    if let [request] = &mailbox.take()[..] {
                        assert_eq!(request.request, json!({"kind": "login"}));
                        assert!(mailbox.take().is_empty(), "한 번만 받음");
                        mailbox.answer(&request.id, &Reply::Waiting { step: Some(Step::Browser) });
                        std::thread::sleep(SHORT);
                        return mailbox.answer(&request.id, &Reply::Done { data: json!({"name": "a"}) });
                    }
                    std::thread::sleep(Duration::from_millis(10));
                }
            });
            let mut told = vec![];
            let done = mailbox.ask(&Nobody::default(), &json!({"kind": "login"}), &mut |step| told.push(step));
            assert_eq!((done, told), (Ok(json!({"name": "a"})), vec![Step::Browser]));
            assert!(app.join().unwrap());
        });
        assert_eq!(fs::read_dir(folder.path().join("requests")).unwrap().count(), 0);
    }

    fn leave(mailbox: &Mailbox, id: &str) {
        private_folder(&mailbox.folder).unwrap();
        fs::write(mailbox.request(id), r#"{"kind":"set"}"#).unwrap();
    }

    /// 두 앱 모두 켤 때와 새 파일을 볼 때마다 따로 받으러 온다.
    #[test]
    fn a_request_seen_by_many_is_taken_by_one() {
        let folder = tempfile::tempdir().unwrap();
        let mailbox = Mailbox::of(folder.path());
        for round in 0..50 {
            leave(&mailbox, &format!("{round}-{}", std::process::id()));
            let taken: usize = std::thread::scope(|scope| {
                let takers: Vec<_> = (0..4).map(|_| scope.spawn(|| mailbox.take().len())).collect();
                takers.into_iter().map(|taker| taker.join().unwrap()).sum()
            });
            assert_eq!(taken, 1);
        }
    }

    #[test]
    fn a_request_whose_command_was_cut_off_is_not_done() {
        let folder = tempfile::tempdir().unwrap();
        let mailbox = Mailbox::of(folder.path());
        let command = std::process::Command::new(std::env::current_exe().unwrap())
            .arg("--help")
            .stdout(std::process::Stdio::null())
            .spawn();
        let mut command = command.unwrap();
        let id = format!("1-{}", command.id());
        command.wait().unwrap();
        leave(&mailbox, &id);
        assert!(mailbox.take().is_empty());
        assert!(!mailbox.request(&id).exists());
    }

    /// 모두 지우기는 답을 주고받는 폴더까지 지운다.
    #[test]
    fn a_reset_is_done_when_the_folder_is_gone_and_not_before() {
        for (kind, is_deleted) in [("reset", true), ("reset", false), ("import", true)] {
            let folder = tempfile::tempdir().unwrap();
            let mailbox = Mailbox::of(folder.path());
            std::thread::scope(|scope| {
                scope.spawn(|| {
                    let request = loop {
                        if let Some(request) = mailbox.take().pop() {
                            break request;
                        }
                        std::thread::sleep(Duration::from_millis(10));
                    };
                    if is_deleted {
                        fs::remove_dir_all(&mailbox.folder).unwrap();
                    } else {
                        assert!(mailbox.answer(&request.id, &Reply::Failed { message: "못 지움".into() }));
                    }
                });
                let done = mailbox.ask(&Nobody::default(), &json!({"kind": kind}), &mut |_| {});
                assert_eq!(done.is_ok(), kind == "reset" && is_deleted, "{done:?}");
            });
        }
    }

    /// 판이 다른 앱이 모르는 답을 해도 앱이 답하지 않은 것으로 보지 않는다.
    #[test]
    fn a_word_of_another_version_is_still_an_answer() {
        let read = |text: &str| serde_json::from_str::<Reply>(text).unwrap();
        assert_eq!(read(r#"{"state":"refused","reason":"new"}"#), Reply::Refused { reason: Refusal::Unknown });
        assert_eq!(read(r#"{"state":"waiting","step":"new"}"#), Reply::Waiting { step: Some(Step::Unknown) });
    }

    #[test]
    fn an_app_that_is_off_is_opened_once() {
        let folder = tempfile::tempdir().unwrap();
        let mailbox = Mailbox::of(folder.path());
        let opened = AtomicUsize::new(0);
        let on_open = || _ = opened.fetch_add(1, Ordering::SeqCst);
        let host = Nobody { on_open: Some(&on_open), ..Nobody::default() };
        let result = mailbox.ask_within(&host, &json!({}), &mut |_| {}, SHORT, SHORT * 3);
        assert_eq!(result, Err("앱이 답하지 않습니다. AgentUsage를 켠 뒤 다시 하세요.".into()));
        assert_eq!(opened.load(Ordering::SeqCst), 1);
        assert!(mailbox.take().is_empty(), "포기한 부탁은 남지 않음");
        assert!(!mailbox.answer("1-1", &Reply::Done { data: Value::Null }));
        assert!(!mailbox.answer("../1", &Reply::Done { data: Value::Null }));
    }
}
