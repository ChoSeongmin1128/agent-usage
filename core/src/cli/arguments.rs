//! 명령줄에 쓴 말을 읽는다. 명령, 함께 쓸 수 있는 선택, 도움말이 모두 여기에 있다.

use super::app::Command as AppCommand;
use super::{BAR, MENU_BAR};
use crate::fetch::Access;
use crate::language::Words;
use crate::log::{DEFAULT_DURATION, LONGEST_DURATION};
use crate::reading::Service;

const DEFAULT_LINES: usize = 200;

const HELP: Words = Words::new(
    "\
agentusage: Claude, Codex, Antigravity 계정의 남은 사용량을 보고, 앱의 설정과 계정을 바꿉니다.

사용량
  agentusage [status]        보이는 계정의 사용량. 2분 안에 읽은 값이 있으면 그대로 씀
  agentusage refresh         지금 다시 조회. 10초 안에는 같은 계정을 다시 묻지 않음
  agentusage use <계정>      메뉴바에 보일 계정을 바꿈. 로그인은 바꾸지 않음

설정
  agentusage settings        모든 설정과 고를 수 있는 값
  agentusage set <설정> <값>  예: agentusage set menu-bar.shape ring

계정
  agentusage accounts                       숨긴 계정까지 모든 계정
  agentusage login <서비스나 계정>           로그인하거나 다시 로그인. 프로그램이 없으면 설치하고, 사용자가 브라우저에서 마침
  agentusage account rename <계정> <이름>
  agentusage account show|hide <계정>
  agentusage account move <계정> <자리>      맨 앞이 1
  agentusage account terminal <계정>        터미널에서 쓰는 로그인을 바꿈. 앱이 사용자에게 물음
  agentusage account remove <계정>          앱이 사용자에게 물음

로그
  agentusage log             최근 로그. 이메일, 토큰, 폴더는 적혀 있지 않음
  agentusage log on          자세한 로그를 켬. 2시간 뒤 자동으로 꺼짐(--for 30m, 최대 24h)
  agentusage log off

앱
  agentusage update          새 버전을 확인
  agentusage import          ClaudeUsage에서 가져옴. 앱이 사용자에게 물음
  agentusage reset           설정과 연결한 로그인을 모두 지움. 앱이 사용자에게 물음

고르기
  --service <이름>           claude, codex, antigravity(agy) 가운데 하나(status, refresh, use, login, account)
  --account <계정>           이름, 이메일, 식별자 가운데 하나(status, refresh)
  --json                     JSON으로 출력(status, refresh, settings, accounts)
  --lines <줄 수>            보일 로그의 줄 수. 기본은 200(log)

그 밖
  --help, --version

종료 코드
  0  모두 지금 값이거나 시킨 일을 마침
  1  지금 값을 읽지 못한 계정이 있거나 보이는 계정이 없음. 시킨 일을 하지 못했거나 사용자가 취소함
  2  명령을 잘못 씀. 이유는 표준 오류로 나옴
",
    "\
agentusage: Shows remaining usage for your Claude, Codex, and Antigravity accounts, and changes the app's settings and accounts.

Usage
  agentusage [status]        Usage of the shown accounts. Reuses values read within 2 minutes
  agentusage refresh         Check now. The same account isn't checked twice within 10 seconds
  agentusage use <account>   Choose the account shown in the menu bar. Doesn't change logins

Settings
  agentusage settings        All settings and their possible values
  agentusage set <setting> <value>  Example: agentusage set menu-bar.shape ring

Accounts
  agentusage accounts                       All accounts, including hidden ones
  agentusage login <service or account>     Sign in, or sign in again. Installs the program if needed; the user finishes in the browser
  agentusage account rename <account> <name>
  agentusage account show|hide <account>
  agentusage account move <account> <place>  1 is first
  agentusage account terminal <account>     Switch the login used in the terminal. The app asks the user
  agentusage account remove <account>       The app asks the user

Log
  agentusage log             Recent log. Has no emails, tokens, or folders
  agentusage log on          Turn on the detailed log. Turns off after 2 hours (--for 30m, up to 24h)
  agentusage log off

App
  agentusage update          Check for updates
  agentusage import          Import from ClaudeUsage. The app asks the user
  agentusage reset           Erase all settings and logins. The app asks the user

Options
  --service <name>           claude, codex, or antigravity (agy) (status, refresh, use, login, account)
  --account <account>        A name, email, or identifier (status, refresh)
  --json                     Print JSON (status, refresh, settings, accounts)
  --lines <count>            Number of log lines to show. The default is 200 (log)

Other
  --help, --version

Exit status
  0  Every value is current, or the request is done
  1  An account couldn't be read or none is shown, or the request failed or the user canceled it
  2  Wrong usage. The reason is printed to standard error
",
);

#[derive(Debug, PartialEq)]
pub enum Command {
    Usage {
        access: Access,
        account: Option<String>,
    },
    /// 메뉴바에 보일 계정을 고른다.
    Use {
        account: String,
    },
    App(AppCommand),
    Help,
    Version,
}

#[derive(Debug, PartialEq)]
pub struct Call {
    pub command: Command,
    /// 이 서비스의 계정에서만 찾는다.
    pub service: Option<Service>,
    pub is_json: bool,
}

/// 명령에 붙인 선택
#[derive(Default)]
struct Options {
    service: Option<Service>,
    account: Option<String>,
    lines: Option<String>,
    duration: Option<String>,
    is_json: bool,
}

impl Options {
    /// 붙인 선택의 이름
    fn given(&self) -> impl Iterator<Item = &'static str> {
        let all = [
            ("--service", self.service.is_some()),
            ("--account", self.account.is_some()),
            ("--lines", self.lines.is_some()),
            ("--for", self.duration.is_some()),
            ("--json", self.is_json),
        ];
        all.into_iter().filter(|(_, is_given)| *is_given).map(|(name, _)| name)
    }
}

/// ClaudeUsage는 맥에만 있어 윈도우에서는 가져오기를 권하지 않는다.
pub fn help(is_windows: bool) -> String {
    let lines = HELP.text().lines().filter(|line| !is_windows || !line.trim_start().starts_with("agentusage import"));
    lines.map(|line| line.replace(MENU_BAR.text(), BAR.text()) + "\n").collect()
}

pub fn parse(arguments: &[String]) -> Result<Call, String> {
    let mut words = Vec::new();
    let mut options = Options::default();
    let mut rest = arguments.iter();
    while let Some(argument) = rest.next() {
        let (name, inline) = match argument.split_once('=') {
            Some((name, value)) if name.starts_with("--") => (name, Some(value.to_owned())),
            _ => (argument.as_str(), None),
        };
        let mut value = || {
            inline
                .clone()
                .or_else(|| rest.next().cloned())
                .filter(|value| !value.is_empty())
                .ok_or_else(|| message!("{name} 뒤에 값이 필요합니다.", "{name} needs a value."))
        };
        match name {
            "help" if !words.is_empty() => words.push(argument.as_str()),
            "-h" | "--help" | "help" => return Ok(Call { command: Command::Help, service: None, is_json: false }),
            "-V" | "--version" => return Ok(Call { command: Command::Version, service: None, is_json: false }),
            "--json" if inline.is_none() => options.is_json = true,
            "--service" => {
                let value = value()?;
                let unknown = || {
                    message!(
                        "모르는 서비스입니다: {value}. claude, codex, antigravity 가운데 하나를 쓰세요.",
                        "Unknown service: {value}. Use claude, codex, or antigravity."
                    )
                };
                options.service = Some(service(&value).ok_or_else(unknown)?);
            }
            "--account" => options.account = Some(value()?),
            "--lines" => options.lines = Some(value()?),
            "--for" => options.duration = Some(value()?),
            _ if name.starts_with('-') => {
                return Err(message!(
                    "모르는 선택입니다: {argument}. agentusage --help를 보세요.",
                    "Unknown option: {argument}. See agentusage --help."
                ));
            }
            _ => words.push(argument.as_str()),
        }
    }
    let command = command(&words, &options)?;
    if let Some(wrong) = options.given().find(|given| !accepted(&command).contains(given)) {
        let name = words.first().unwrap_or(&"status");
        return Err(message!(
            "{name}에 쓸 수 없는 선택입니다: {wrong}. agentusage --help를 보세요.",
            "{wrong} can't be used with {name}. See agentusage --help."
        ));
    }
    Ok(Call { command, service: options.service, is_json: options.is_json })
}

/// 함께 쓸 수 있는 선택
fn accepted(command: &Command) -> &'static [&'static str] {
    match command {
        Command::Usage { .. } => &["--service", "--account", "--json"],
        Command::Use { .. } => &["--service"],
        Command::App(AppCommand::Settings | AppCommand::Accounts) => &["--json"],
        Command::App(AppCommand::Log { .. }) => &["--lines"],
        Command::App(AppCommand::LogOn { .. }) => &["--for"],
        Command::App(command) if command.finds_account() => &["--service"],
        Command::App(_) | Command::Help | Command::Version => &[],
    }
}

fn command(words: &[&str], options: &Options) -> Result<Command, String> {
    let example = |text: &str| Err(message!("이렇게 쓰세요: agentusage {text}", "Usage: agentusage {text}"));
    let owned = |text: &str| text.to_owned();
    let usage = |access| Command::Usage { access, account: options.account.clone() };
    Ok(match words {
        [] | ["status"] => usage(Access::STATUS),
        ["refresh"] => usage(Access::REFRESH),
        ["use", account] if !account.trim().is_empty() => Command::Use { account: owned(account) },
        ["use"] | ["use", _] => {
            return Err(message!(
                "{}에 보일 계정을 적으세요. 예: agentusage use 개인",
                "Name the account to show in the {}. Example: agentusage use Personal",
                BAR.text()
            ));
        }
        ["settings"] => Command::App(AppCommand::Settings),
        ["set", key, value @ ..] if !value.is_empty() => {
            Command::App(AppCommand::Set { key: (*key).into(), value: value.join(" ") })
        }
        ["set", ..] => return example("set menu-bar.shape ring"),
        ["accounts"] => Command::App(AppCommand::Accounts),
        ["account", "rename", name, new @ ..] if !new.is_empty() => {
            Command::App(AppCommand::Rename { account: owned(name), name: new.join(" ") })
        }
        ["account", "show", name] => Command::App(AppCommand::Show { account: owned(name), is_shown: true }),
        ["account", "hide", name] => Command::App(AppCommand::Show { account: owned(name), is_shown: false }),
        ["account", "move", name, place] => match place.parse() {
            Ok(place @ 1..) => Command::App(AppCommand::Move { account: owned(name), place }),
            _ => return example(text!("account move 개인 1(맨 앞이 1)", "account move Personal 1 (1 is first)")),
        },
        ["account", "terminal", name] => Command::App(AppCommand::Terminal { account: owned(name) }),
        ["account", "remove", name] => Command::App(AppCommand::Remove { account: owned(name) }),
        ["account", ..] => {
            return example(text!(
                "account rename|show|hide|move|terminal|remove <계정>",
                "account rename|show|hide|move|terminal|remove <account>"
            ));
        }
        ["login", target] => Command::App(AppCommand::SignIn { target: owned(target) }),
        ["login", ..] => return example("login codex"),
        ["import"] => Command::App(AppCommand::Import),
        ["update"] => Command::App(AppCommand::Update),
        ["reset"] => Command::App(AppCommand::Reset),
        ["log"] => match options.lines.as_deref().map_or(Ok(DEFAULT_LINES), str::parse) {
            Ok(lines @ 1..) => Command::App(AppCommand::Log { lines }),
            _ => return example("log --lines 50"),
        },
        ["log", "on"] => {
            let seconds = options.duration.as_deref().map_or(Ok(DEFAULT_DURATION), duration)?;
            Command::App(AppCommand::LogOn { seconds })
        }
        ["log", "off"] => Command::App(AppCommand::LogOff),
        ["log", ..] => return example("log on --for 30m"),
        _ => {
            return Err(message!(
                "모르는 명령입니다: {}. agentusage --help를 보세요.",
                "Unknown command: {}. See agentusage --help.",
                words.join(" ")
            ));
        }
    })
}

/// 30m, 2h, 90m
fn duration(text: &str) -> Result<f64, String> {
    let wrong = || {
        text!(
            "--for에는 30m이나 2h처럼 쓰세요. 1분부터 24시간까지입니다.",
            "Use --for with a time like 30m or 2h, from 1 minute to 24 hours."
        )
        .to_owned()
    };
    let unit = match text.chars().last() {
        Some('m') => 60.0,
        Some('h') => 3_600.0,
        _ => return Err(wrong()),
    };
    let seconds = text[..text.len() - 1].parse::<u32>().map_err(|_| wrong())? as f64 * unit;
    if (60.0..=LONGEST_DURATION).contains(&seconds) { Ok(seconds) } else { Err(wrong()) }
}

pub fn service(text: &str) -> Option<Service> {
    match text.to_lowercase().as_str() {
        "claude" => Some(Service::Claude),
        "codex" => Some(Service::Codex),
        "antigravity" | "agy" => Some(Service::Antigravity),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn arguments(line: &str) -> Vec<String> {
        line.split_whitespace().map(str::to_owned).collect()
    }

    #[test]
    fn reads_commands_and_choices() {
        let show = |access, service, account: Option<&str>, is_json| {
            Ok(Call { command: Command::Usage { access, account: account.map(str::to_owned) }, service, is_json })
        };
        assert_eq!(parse(&[]), show(Access::STATUS, None, None, false));
        assert_eq!(
            parse(&arguments("refresh --json --service agy --account=me")),
            show(Access::REFRESH, Some(Service::Antigravity), Some("me"), true)
        );
        let choose = |account: &str, service| {
            Ok(Call { command: Command::Use { account: account.into() }, service, is_json: false })
        };
        assert_eq!(parse(&arguments("use me")), choose("me", None));
        assert_eq!(parse(&arguments("use help --service codex")), choose("help", Some(Service::Codex)));
        for wrong in
            ["use", "use me --json", "remove", "--service", "--service gemini", "--fast", "--json=no", "status now"]
        {
            assert!(parse(&arguments(wrong)).is_err(), "{wrong}");
        }
        for wrong in [
            "set",
            "set menu-bar.shape",
            "account",
            "account move me 0",
            "account rename me",
            "login",
            "log on --for 2d",
            "log on --for 48h",
            "log --for 2h",
            "log --lines 0",
            "settings --service codex",
            "set a b --json",
            "status --lines 3",
            "accounts --account me",
            "reset --service codex",
            "login codex --service codex",
        ] {
            assert!(parse(&arguments(wrong)).is_err(), "{wrong}");
        }
        let app = |line: &str| match parse(&arguments(line)) {
            Ok(Call { command: Command::App(command), .. }) => command,
            other => panic!("{line}: {other:?}"),
        };
        assert_eq!(
            app("set popover.items weekly, models"),
            AppCommand::Set { key: "popover.items".into(), value: "weekly, models".into() }
        );
        assert_eq!(
            app("account rename me 새 이름"),
            AppCommand::Rename { account: "me".into(), name: "새 이름".into() }
        );
        assert_eq!(app("log on"), AppCommand::LogOn { seconds: 7_200.0 });
        assert_eq!(app("log --lines=5"), AppCommand::Log { lines: 5 });
        assert!(parse(&["use".into(), "".into()]).is_err());
    }

    #[test]
    fn help_leaves_out_what_only_the_mac_app_does() {
        let has_import = |is_windows| help(is_windows).contains("agentusage import");
        assert_eq!((has_import(false), has_import(true)), (true, false));
        assert_eq!(help(true).lines().count() + 1, HELP.text().lines().count());
    }
}
