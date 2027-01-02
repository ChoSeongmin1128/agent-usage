//! `agentusage` 명령

mod app;
mod arguments;
mod table;
mod usage;

use crate::host::Host;
use crate::language::Words;
use crate::ledger::Ledger;
use app::App;
use arguments::{Call, Command};
use std::io::Write;

const MENU_BAR: Words = Words::new("메뉴바", "menu bar");
const BAR: Words = if cfg!(windows) { Words::new("작업 표시줄", "taskbar") } else { MENU_BAR };

/// 하지 못한 까닭과 종료 코드
type Mistake = (String, i32);

pub fn run(
    arguments: &[String],
    version: &str,
    host: &dyn Host,
    ledger: &Ledger,
    out: &mut dyn Write,
    errors: &mut dyn Write,
) -> i32 {
    let call = arguments::parse(arguments).map_err(|message| (message, 2));
    let result = call.and_then(|Call { command, service, is_json }| match command {
        Command::Help => Ok((arguments::help(cfg!(windows)), 0)),
        Command::Version => Ok((format!("agentusage {version}\n"), 0)),
        Command::Usage { access, account } => usage::show(access, service, account, is_json, host, ledger),
        Command::Use { account } => usage::select(&account, service, host, ledger).map(|text| (text, 0)),
        Command::App(command) => {
            // 기다리는 동안 사용자가 할 일을 바로 보인다.
            let tell = &mut |text: &str| _ = writeln!(errors, "{text}");
            App { host, directory: ledger.directory(), service, is_json, tell }.run(command).map(|text| (text, 0))
        }
    });
    // 받는 쪽이 먼저 닫아도(예: head) 오류로 보지 않는다.
    match result {
        Ok((text, code)) => {
            _ = out.write_all(text.as_bytes()).and_then(|()| out.flush());
            code
        }
        Err((message, code)) => {
            _ = writeln!(errors, "{message}");
            code
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::account::{Account, Login, LoginKind, Owner};
    use crate::host::testing::Nobody;
    use crate::reading::Service;

    fn arguments(line: &str) -> Vec<String> {
        line.split_whitespace().map(str::to_owned).collect()
    }

    fn account(id: &str, name: &str, email: &str) -> Account {
        Account {
            id: id.into(),
            service: Service::Claude,
            name: name.into(),
            brief_name: None,
            owner: Owner { email: Some(email.into()), ..Owner::default() },
            logins: vec![Login { kind: LoginKind::Default, reference: "/".into() }],
        }
    }

    #[test]
    fn help_and_mistakes_have_their_own_codes() {
        let nobody = Nobody { accounts: vec![account("1", "Work", "me@work.example")], ..Nobody::default() };
        let directory = tempfile::tempdir().unwrap();
        let ledger = Ledger::new(directory.path());
        let call = |line: &str| {
            let (mut out, mut errors) = (Vec::new(), Vec::new());
            let code = run(&arguments(line), "1.0.0", &nobody, &ledger, &mut out, &mut errors);
            (code, String::from_utf8(out).unwrap(), String::from_utf8(errors).unwrap())
        };
        assert_eq!(call("--version"), (0, "agentusage 1.0.0\n".into(), "".into()));
        assert_eq!(call("--help").0, 0);
        let (code, out, errors) = call("nothing --json");
        assert_eq!((code, out.as_str(), errors.is_empty()), (2, "", false));
        // 로그인이 만료됐고 읽은 값도 없는 계정은 메뉴바에 보이지 않는다.
        let (code, table, _) = call("status");
        assert_eq!((code, table.starts_with('*')), (1, false));
        // 볼 계정이 없는 것은 지금 값을 읽은 것이 아니다.
        assert_eq!(call("status --service codex").0, 1);
        assert_eq!(call("use work").0, 0);
        assert_eq!(ledger.contents().menu_bar.get(&Service::Claude).map(String::as_str), Some("1"));
        assert_eq!(call("use other").0, 2);
        // 로그는 앱이 꺼져 있어도 켜고 읽는다.
        assert_eq!(call("log"), (0, "로그가 없습니다.\n".into(), "".into()));
        assert_eq!(call("log on --for 90m").1, "자세한 로그를 켬. 1h 30m 뒤 자동으로 꺼짐\n");
        assert!(call("status").1.contains("자세한 로그: 1h 30m 뒤 꺼짐"));
        assert_eq!(call("log off").0, 0);
        assert!(!call("status").1.contains("자세한 로그"));
    }
}
