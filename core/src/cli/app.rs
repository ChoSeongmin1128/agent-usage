//! 앱의 설정과 계정을 명령으로 보고 바꾼다. 바꾸는 일은 켜져 있는 앱이 한다.

use super::Mistake;
use super::arguments::service;
use super::table::columns;
use crate::account::{Account, Owner};
use crate::accounts::{find, only};
use crate::host::Host;
use crate::log::Log;
use crate::reading::Service;
use crate::requests::{self, Mailbox, Refusal, Step, Undone};
use crate::settings;
use crate::time::UnixTime;
use crate::wording::remaining;
use serde::Deserialize;
use serde_json::{Value, json};
use std::path::Path;

#[derive(Debug, PartialEq)]
pub enum Command {
    Settings,
    Set {
        key: String,
        value: String,
    },
    Accounts,
    Rename {
        account: String,
        name: String,
    },
    Show {
        account: String,
        is_shown: bool,
    },
    Move {
        account: String,
        place: usize,
    },
    /// 앱이 사용자에게 묻고 한다.
    Terminal {
        account: String,
    },
    Remove {
        account: String,
    },
    Reset,
    /// 서비스 이름이나 다시 로그인할 계정
    SignIn {
        target: String,
    },
    Import,
    Update,
    Log {
        lines: usize,
    },
    LogOn {
        seconds: f64,
    },
    LogOff,
}

impl Command {
    /// 이름이나 이메일로 계정을 찾는 명령인지
    pub fn finds_account(&self) -> bool {
        match self {
            Self::SignIn { target } => service(target).is_none(),
            Self::Rename { .. }
            | Self::Show { .. }
            | Self::Move { .. }
            | Self::Terminal { .. }
            | Self::Remove { .. } => true,
            _ => false,
        }
    }
}

/// 앱이 알려 준 계정. 숨긴 계정도 들어 있다.
#[derive(Clone, Debug, Deserialize)]
struct Known {
    id: String,
    service: Service,
    name: String,
    #[serde(default)]
    email: Option<String>,
    #[serde(default)]
    detail: String,
    is_shown: bool,
    is_in_menu_bar: bool,
    /// current, available, none
    terminal: String,
    #[serde(default)]
    status: String,
}

pub struct App<'a> {
    pub host: &'a dyn Host,
    /// 앱과 함께 쓰는 폴더
    pub directory: &'a Path,
    /// 이 서비스의 계정에서만 찾는다.
    pub service: Option<Service>,
    pub is_json: bool,
    /// 사용자가 할 일을 알린다.
    pub tell: &'a mut dyn FnMut(&str),
}

impl App<'_> {
    pub fn run(&mut self, command: Command) -> Result<String, Mistake> {
        match command {
            Command::Settings => {
                let settings = self.ask(json!({"kind": "settings"}))?;
                Ok(if self.is_json { pretty(&settings) } else { table_of_settings(&settings) })
            }
            Command::Set { key, value } => {
                // 잘못 쓴 것은 꺼진 앱을 켜지 않고 알린다.
                settings::check(&key, &value).map_err(|message| (message, 2))?;
                let done = self.ask(json!({"kind": "set", "key": key, "value": value}))?;
                Ok(line(done["text"].as_str().unwrap_or(text!("바꿈", "Changed"))))
            }
            Command::Accounts => {
                let accounts = self.ask(json!({"kind": "accounts"}))?;
                Ok(if self.is_json { pretty(&accounts) } else { table_of_accounts(&known(accounts)) })
            }
            Command::Rename { account, name } => {
                let account = self.find(&account)?;
                self.ask(json!({"kind": "rename", "account": account.id, "value": name}))?;
                Ok(line(&message!("이름: {} -> {name}", "Name: {} -> {name}", account.name)))
            }
            Command::Show { account, is_shown } => {
                let account = self.find(&account)?;
                self.ask(json!({"kind": if is_shown { "show" } else { "hide" }, "account": account.id}))?;
                Ok(line(&format!(
                    "{}: {}",
                    if is_shown { text!("보임", "Shown") } else { text!("숨김", "Hidden") },
                    account.name
                )))
            }
            Command::Move { account, place } => {
                let (account, count) = self.find_among(&account)?;
                if place > count {
                    let service = account.service.name();
                    return Err((
                        message!(
                            "{service} 계정은 {count}개입니다. 1부터 {count}까지 가운데 하나를 쓰세요.",
                            "There are {count} {service} accounts. Use a number from 1 to {count}."
                        ),
                        2,
                    ));
                }
                self.ask(json!({"kind": "move", "account": account.id, "place": place - 1}))?;
                Ok(line(&message!(
                    "{} 순서: {} {place}번째",
                    "{} order: {} is number {place}",
                    account.service.name(),
                    account.name
                )))
            }
            Command::Terminal { account } => {
                let account = self.find(&account)?;
                match account.terminal.as_str() {
                    "current" => {
                        return Ok(line(&message!(
                            "이미 터미널에서 쓰는 로그인입니다: {}",
                            "Already the terminal login: {}",
                            account.name
                        )));
                    }
                    "available" => {}
                    _ => {
                        return Err((
                            message!(
                                "터미널에서 쓸 수 없는 로그인입니다: {}",
                                "This login can't be used in the terminal: {}",
                                account.name
                            ),
                            1,
                        ));
                    }
                }
                self.ask(json!({"kind": "terminal", "account": account.id}))?;
                Ok(line(&message!("터미널 로그인: {}", "Terminal login: {}", account.name)))
            }
            Command::Remove { account } => {
                let account = self.find(&account)?;
                self.ask(json!({"kind": "remove", "account": account.id}))?;
                Ok(line(&message!("지움: {}", "Removed: {}", account.name)))
            }
            Command::SignIn { target } => {
                let service = service(&target);
                let request = match service {
                    Some(service) => json!({"kind": "login", "service": service}),
                    None => {
                        let account = self.find(&target)?;
                        json!({"kind": "login", "service": account.service, "account": account.id})
                    }
                };
                let done = self.ask(request)?;
                Ok(line(&message!("로그인함: {}", "Signed in: {}", done["name"].as_str().unwrap_or(&target))))
            }
            Command::Reset => self
                .ask(json!({"kind": requests::RESET}))
                .map(|_| line(text!("모두 지우고 앱을 끝냈습니다.", "Erased everything and quit the app."))),
            Command::Import => self
                .ask(json!({"kind": "import"}))
                .map(|_| line(text!("ClaudeUsage에서 가져왔습니다.", "Imported from ClaudeUsage."))),
            Command::Update => self.ask(json!({"kind": "update"})).map(|_| {
                line(text!(
                    "새 버전을 확인합니다. 결과는 앱에 나옵니다.",
                    "Checking for updates. The app shows the result."
                ))
            }),
            Command::Log { lines } => {
                let lines = Log::of(self.directory).lines(lines);
                Ok(if lines.is_empty() {
                    line(text!("로그가 없습니다.", "The log is empty."))
                } else {
                    lines.join("\n") + "\n"
                })
            }
            Command::LogOn { seconds } => {
                self.set_log(Some(seconds))?;
                Ok(line(&message!(
                    "자세한 로그를 켬. {} 뒤 자동으로 꺼짐",
                    "Detailed log on. Turns off in {}",
                    remaining(UnixTime(seconds), UnixTime(0.0))
                )))
            }
            Command::LogOff => {
                self.set_log(None)?;
                Ok(line(text!("자세한 로그를 끔", "Detailed log off")))
            }
        }
    }

    fn set_log(&self, seconds: Option<f64>) -> Result<(), Mistake> {
        let result = Log::of(self.directory).set_detailed(seconds, UnixTime::now());
        result.map_err(|_| (text!("로그 설정을 저장하지 못했습니다.", "Couldn't save the log setting.").into(), 1))
    }

    fn ask(&mut self, request: Value) -> Result<Value, Mistake> {
        let service = Service::deserialize(&request["service"]).ok();
        let mut tell = |step| _ = waiting(step, service).map(|text| (self.tell)(&text));
        Mailbox::of(self.directory).ask(self.host, &request, &mut tell).map_err(|undone| match undone {
            Undone::Refused(refusal) => (explanation(refusal).into(), 1),
            Undone::Failed(message) => (message, 1),
        })
    }

    fn find(&mut self, name: &str) -> Result<Known, Mistake> {
        self.find_among(name).map(|(account, _)| account)
    }

    /// 계정과, 그 서비스의 계정이 모두 몇인지
    fn find_among(&mut self, name: &str) -> Result<(Known, usize), Mistake> {
        let all = known(self.ask(json!({"kind": "accounts"}))?);
        let accounts = all.iter().map(|known| Account {
            id: known.id.clone(),
            service: known.service,
            name: known.name.clone(),
            brief_name: None,
            owner: Owner { email: known.email.clone(), ..Owner::default() },
            logins: vec![],
        });
        let found = find(name, only(self.service, accounts.collect())).map_err(|message| (message, 2))?;
        let count = all.iter().filter(|known| known.service == found.service).count();
        let account = all.into_iter().find(|known| known.id == found.id);
        account
            .map(|account| (account, count))
            .ok_or_else(|| (text!("계정을 찾지 못했습니다.", "Account not found.").into(), 1))
    }
}

/// 앱이 기다리는 동안 사용자가 할 일
fn waiting(step: Step, service: Option<Service>) -> Option<String> {
    Some(match step {
        Step::Confirm => {
            text!("앱에서 사용자의 확인을 기다리는 중", "Waiting for the user to confirm in the app").into()
        }
        Step::Browser => {
            text!("브라우저에서 로그인을 마치세요. 기다리는 중", "Finish signing in in the browser. Waiting").into()
        }
        Step::Code => text!(
            "브라우저에 나온 코드를 앱의 계정 화면에 붙여 넣으세요. 기다리는 중",
            "Paste the code from the browser into Accounts in the app. Waiting"
        )
        .into(),
        Step::Install => message!("{} 설치 중", "Installing {}", service?.name()),
        Step::Unknown => return None,
    })
}

fn explanation(refusal: Refusal) -> &'static str {
    match refusal {
        Refusal::Declined => text!("사용자가 취소했습니다.", "The user canceled."),
        Refusal::AccountNotFound => text!("계정을 찾지 못했습니다.", "Account not found."),
        Refusal::NotForTerminal => {
            text!("터미널에서 쓸 수 없는 로그인입니다.", "This login can't be used in the terminal.")
        }
        Refusal::WebLogin => text!(
            "웹 로그인이라 앱의 창에서 로그인해야 합니다. 창을 열어 두었습니다.",
            "This is a web login, so sign in from the app. Its window is open."
        ),
        Refusal::ChooseInApp => text!(
            "Claude Code가 없어 앱에서 로그인해야 합니다. 계정 화면을 열어 두었습니다.",
            "Claude Code isn't installed, so sign in from the app. Accounts is open."
        ),
        Refusal::LoginCancelled => text!("로그인을 취소했습니다.", "Sign-in canceled."),
        Refusal::SettingNotSaved => text!("설정을 바꾸지 못했습니다.", "Couldn't change the setting."),
        Refusal::NoUpdates => text!("이 앱은 새 버전을 확인하지 않습니다.", "This app doesn't check for updates."),
        Refusal::NoImport => text!("ClaudeUsage는 맥에만 있습니다.", "ClaudeUsage is only available on Mac."),
        Refusal::CannotWrite => text!("파일을 쓰지 못했습니다.", "Couldn't write the file."),
        Refusal::Unknown => text!(
            "이 앱이 모르는 일입니다. 앱을 최신 버전으로 업데이트하세요.",
            "This app doesn't support that. Update it to the latest version."
        ),
    }
}

fn known(accounts: Value) -> Vec<Known> {
    serde_json::from_value(accounts).unwrap_or_default()
}

fn line(text: &str) -> String {
    format!("{text}\n")
}

fn pretty(value: &Value) -> String {
    serde_json::to_string_pretty(value).unwrap_or_default() + "\n"
}

fn table_of_settings(settings: &Value) -> String {
    let word = |value: &Value| match value {
        Value::Bool(true) => "on".into(),
        Value::Bool(false) => "off".into(),
        Value::String(text) => text.clone(),
        Value::Array(all) if all.is_empty() => "none".into(),
        Value::Array(all) => all.iter().filter_map(Value::as_str).collect::<Vec<_>>().join(","),
        value => value.to_string(),
    };
    let rows = settings.as_array().into_iter().flatten().map(|one| {
        let choices: Vec<_> = one["choices"].as_array().into_iter().flatten().filter_map(Value::as_str).collect();
        vec![word(&one["key"]), word(&one["value"]), choices.join(" "), word(&one["title"])]
    });
    columns(rows.collect())
}

fn table_of_accounts(accounts: &[Known]) -> String {
    if accounts.is_empty() {
        return line(text!(
            "계정이 없습니다. agentusage login claude로 로그인하세요.",
            "No accounts. Sign in with agentusage login claude."
        ));
    }
    let rows = accounts.iter().map(|account| {
        let marks = [
            (account.terminal == "current").then_some(text!("터미널", "Terminal")),
            (!account.is_shown).then_some(text!("숨김", "Hidden")),
            Some(account.status.as_str()).filter(|status| account.is_shown && !status.is_empty()),
        ];
        let mark = if account.is_in_menu_bar { "*" } else { " " };
        vec![
            format!("{mark} {}", account.service.name()),
            account.name.clone(),
            account.detail.clone(),
            marks.into_iter().flatten().collect::<Vec<_>>().join(", "),
        ]
    });
    columns(rows.collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::testing::Nobody;
    use crate::requests::Reply;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::time::Duration;

    /// 켜져 있는 앱 대신 답하며 명령을 하나 돌린다. 앱이 받은 부탁 가운데 계정을 물은 것은 뺀다.
    fn run(command: Command, service: Option<Service>) -> (Result<String, Mistake>, Vec<Value>) {
        let account = |id: &str, service: Service, name: &str| {
            json!({"id": id, "service": service, "name": name, "email": "me@example.com",
                "is_shown": true, "is_in_menu_bar": false, "terminal": "none"})
        };
        let accounts = json!([
            account("claude:1", Service::Claude, "회사"),
            account("claude:2", Service::Claude, "개인"),
            account("codex:1", Service::Codex, "회사 Codex"),
        ]);
        let folder = tempfile::tempdir().unwrap();
        let (mailbox, is_over) = (Mailbox::of(folder.path()), AtomicBool::new(false));
        std::thread::scope(|scope| {
            let app = scope.spawn(|| {
                let mut asked = vec![];
                while !is_over.load(Ordering::SeqCst) {
                    for request in mailbox.take() {
                        let is_list = request.request["kind"] == "accounts";
                        let data = if is_list { accounts.clone() } else { Value::Null };
                        mailbox.answer(&request.id, &Reply::Done { data });
                        asked.extend((!is_list).then_some(request.request));
                    }
                    std::thread::sleep(Duration::from_millis(5));
                }
                asked
            });
            let (host, mut tell) = (Nobody::default(), |_: &str| {});
            let result =
                App { host: &host, directory: folder.path(), service, is_json: false, tell: &mut tell }.run(command);
            is_over.store(true, Ordering::SeqCst);
            (result, app.join().unwrap())
        })
    }

    #[test]
    fn an_account_of_many_services_is_found_by_its_service() {
        let hide = || Command::Show { account: "me@example.com".into(), is_shown: false };
        let (result, asked) = run(hide(), None);
        let (message, code) = result.unwrap_err();
        assert!(message.contains("--service") && message.contains("codex:1"), "{message}");
        assert_eq!((code, asked), (2, vec![]));
        let (result, asked) = run(hide(), Some(Service::Codex));
        assert_eq!(result.unwrap(), "숨김: 회사 Codex\n");
        assert_eq!(asked, [json!({"kind": "hide", "account": "codex:1"})]);
    }

    #[test]
    fn an_account_moves_only_among_its_service() {
        let move_to = |place| Command::Move { account: "개인".into(), place };
        let (result, asked) = run(move_to(3), None);
        assert_eq!((result.unwrap_err().1, asked), (2, vec![]));
        let (_, asked) = run(move_to(2), None);
        assert_eq!(asked, [json!({"kind": "move", "account": "claude:2", "place": 1})]);
    }

    #[test]
    fn a_wrong_setting_is_told_without_the_app() {
        for (key, value) in [("menu-bar.shape", "star"), ("nothing", "on")] {
            let (result, asked) = run(Command::Set { key: key.into(), value: value.into() }, None);
            assert_eq!((result.unwrap_err().1, asked), (2, vec![]), "{key}");
        }
    }
}
