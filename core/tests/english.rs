//! 영어로 정한 앱에 한국어가 섞이지 않는지 본다. 언어는 프로세스에 하나라 이 시험만 따로 돈다.

use agentusage_core::account::{Account, Login, LoginKind, Owner};
use agentusage_core::host::Problem;
use agentusage_core::language::Language;
use agentusage_core::ledger::Record;
use agentusage_core::prompts::{Removal, reset, reset_anyway};
use agentusage_core::reading::{
    CreditKind, CreditScope, Credits, ExtraUsage, Reading, ResetCredits, Service, period_title,
};
use agentusage_core::screen::{Item, Situation, Style, rows};
use agentusage_core::switching::SwitchError;
use agentusage_core::time::UnixTime;
use agentusage_core::wording::{ResetTime, elapsed, reset as reset_time, resets, restriction};
use agentusage_core::{claude, settings};
use serde_json::json;
use std::path::Path;

const SERVICES: [Service; 3] = [Service::Claude, Service::Codex, Service::Antigravity];
const NOW: UnixTime = UnixTime(1_800_000_000.0);

fn is_korean(text: &str) -> bool {
    text.chars().any(|one| ('\u{1100}'..='\u{11ff}').contains(&one) || ('\u{ac00}'..='\u{d7a3}').contains(&one))
}

#[track_caller]
fn check(text: impl AsRef<str>) {
    let text = text.as_ref();
    assert!(!text.is_empty() && !is_korean(text), "{text}");
}

#[test]
fn everything_the_user_reads_is_english() {
    Language::English.choose();
    every_row_is_english();
    every_prompt_is_english();
    times_are_written_in_english();
    settings_are_listed_in_english();
}

fn every_row_is_english() {
    let response = json!({
        "five_hour": {"utilization": 32.0, "resets_at": "2027-01-15T09:00:00Z"},
        "seven_day": {"utilization": 58.0, "resets_at": "2027-01-18T09:00:00Z"},
        "seven_day_opus": {"utilization": 12.0, "resets_at": "2027-01-18T09:00:00Z"},
    });
    let mut reading: Reading = claude::usage(&response, NOW).unwrap();
    let kinds = [CreditScope::All, CreditScope::FiveHour, CreditScope::Weekly, CreditScope::Unknown];
    let kinds = kinds.map(|scope| CreditKind { scope, count: 1, expires_at: Some(NOW.plus(90_000.0)) });
    reading.reset_credits = Some(ResetCredits::new(4, kinds, NOW));
    reading.credits = Some(Credits { has_credits: true, is_unlimited: false, balance: Some(12.0) });
    reading.extra_usage = Some(ExtraUsage {
        is_enabled: true,
        used: 100.0,
        limit: None,
        is_depleted: false,
        currency: "USD".into(),
        decimal_places: 2,
    });
    reading.restriction = Some("workspace_owner_credits_depleted".into());
    let owner = Owner { email: Some("me@example.com".into()), ..Owner::default() };
    let login = Login { kind: LoginKind::Default, reference: "/folder".into() };
    let problems = [
        None,
        Some(Problem::LoginExpired),
        Some(Problem::RefreshRequired),
        Some(Problem::NeedsPermission),
        Some(Problem::ExecutableNotFound),
        Some(Problem::ExecutableRejected),
        Some(Problem::UnsupportedVersion),
        Some(Problem::ReportDisabled),
        Some(Problem::ReportFailed),
        Some(Problem::AccountChanged),
        Some(Problem::Unavailable),
    ];
    let items = [Item::FiveHour, Item::Weekly, Item::Models, Item::ResetCredits];
    for service in SERVICES {
        for (problem, has_reading) in problems.iter().flat_map(|problem| [(*problem, true), (*problem, false)]) {
            for reset_time in [ResetTime::Hour12, ResetTime::Hour24, ResetTime::Remaining] {
                let account = Account {
                    id: "a".into(),
                    service,
                    name: "Work".into(),
                    brief_name: None,
                    owner: owner.clone(),
                    logins: vec![login.clone()],
                };
                let reading = has_reading.then(|| reading.clone());
                let record = Record { reading, attempted_at: Some(NOW), problem, failures: 3 };
                let situation = Situation {
                    accounts: vec![account],
                    records: [("a".into(), record)].into(),
                    ..Situation::default()
                };
                let style = Style { reset_time, items: items.into(), bar_credits: true, ..Style::default() };
                for later in [0.0, 7_200.0] {
                    let row = &rows(&situation, &style, NOW.plus(later))[0];
                    check(serde_json::to_string(row).unwrap());
                }
            }
        }
    }
}

fn every_prompt_is_english() {
    let removal =
        |service, login| Removal { service, name: "Work".into(), logins: vec![login], sharing: vec!["b".into()] };
    let kinds = [LoginKind::Default, LoginKind::Folder, LoginKind::Managed, LoginKind::Web];
    let removals = SERVICES.iter().flat_map(|service| kinds.map(|kind| removal(*service, kind).prompt()));
    for prompt in removals.chain([reset(&[]), reset(&["a".into()]), reset_anyway(&["a".into()])]) {
        [prompt.title, prompt.message, prompt.confirm].iter().for_each(check);
    }
    use SwitchError::*;
    for error in [
        Busy,
        Unfinished,
        Unavailable,
        Cancelled,
        LoginExpired,
        ExecutableNotFound,
        OwnerUnverified,
        OwnerMismatch,
        ProgramsStarted,
        ProgramsNotEnded,
        WriteFailed,
        NotRestored,
    ] {
        check(error.explanation(Service::Claude));
    }
}

fn times_are_written_in_english() {
    let after = |seconds: f64, style| resets(Some(NOW.plus(seconds)), style, NOW).unwrap();
    assert_eq!(after(9_600.0, ResetTime::Remaining), "resets in 2h 40m");
    let date = reset_time(Some(NOW.plus(259_200.0)), ResetTime::Hour24, NOW).unwrap();
    assert!(date.starts_with("Jan 1"), "{date}");
    let time = reset_time(Some(NOW.plus(3_600.0)), ResetTime::Hour12, NOW).unwrap();
    assert!(time.ends_with("AM") || time.ends_with("PM"), "{time}");
    [5.0, 300.0, 7_300.0, 200_000.0].iter().for_each(|ago| check(elapsed(NOW.plus(-ago), NOW)));
    [604_800, 86_400, 18_000, 1_800, 7].into_iter().for_each(|seconds| check(period_title(seconds)));
    assert_eq!(period_title(18_000), "5-hour");
    check(restriction("anything"));
}

fn settings_are_listed_in_english() {
    let system = [("app.open-at-login".to_owned(), true), ("app.auto-update".to_owned(), true)].into();
    let preferences =
        json!({"popoverPreset": "compact", "popover_preset": "compact", "alertItems": [], "alert_items": []});
    let current = settings::Current { preferences: &preferences, system: &system };
    let shown = current.list();
    assert!(shown.len() > 3);
    check(serde_json::to_string(&shown).unwrap());
    check(serde_json::to_string(&current.set("popover.preset", "table").unwrap()).unwrap());
    check(settings::check("popover.preset", "star").unwrap_err());
}

/// 한국어로 적은 글에는 바로 뒤에 영어가 있어야 한다.
#[test]
fn no_text_is_written_only_in_korean() {
    fn files(folder: &Path, found: &mut Vec<std::path::PathBuf>) {
        for entry in std::fs::read_dir(folder).unwrap().map(|entry| entry.unwrap().path()) {
            if entry.is_dir() { files(&entry, found) } else { found.push(entry) }
        }
    }
    let mut sources = Vec::new();
    files(&Path::new(env!("CARGO_MANIFEST_DIR")).join("src"), &mut sources);
    let mut alone = Vec::new();
    for path in sources {
        let source = std::fs::read_to_string(&path).unwrap().replace("\r\n", "\n");
        let source = source.split("#[cfg(test)]\nmod tests").next().unwrap();
        // 언어마다 갈라 쓴 자리와 개발자만 보는 오류
        let is_split = |line: &str| {
            line.contains("Language::Korean =>") || line.contains("let weekday = [") || line.contains("Error::custom")
        };
        let kept: Vec<_> =
            source.lines().filter(|line| !line.trim_start().starts_with("//") && !is_split(line)).collect();
        let source = kept.join("\n");
        let mut rest = source.as_str();
        while let Some(start) = rest.find('"') {
            let text = &rest[start + 1..];
            let mut is_escaped = false;
            let end = text.find(|one| {
                let is_end = one == '"' && !is_escaped;
                is_escaped = one == '\\' && !is_escaped;
                is_end
            });
            let Some(end) = end else { break };
            rest = &text[end + 1..];
            let next = rest.trim_start().strip_prefix(',').map(str::trim_start);
            let has_english =
                next.is_some_and(|next| next.starts_with('"') || next.starts_with("if cfg!") || next.starts_with('{'));
            if is_korean(&text[..end]) && !has_english {
                alone.push(format!("{}: {}", path.display(), &text[..end]));
            }
        }
    }
    assert_eq!(alone, Vec::<String>::new());
}
