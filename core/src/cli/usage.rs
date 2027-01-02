//! 사용량을 직접 묻고, 메뉴바에 보일 계정을 고른다.

use super::table::{columns, padded};
use super::{BAR, Mistake};
use crate::account::Account;
use crate::accounts::{NOBODY_SHOWN, find, only};
use crate::fetch::Access;
use crate::host::{Host, Problem};
use crate::ledger::Ledger;
use crate::log::Log;
use crate::query::{Answer, Outcome, Query};
use crate::reading::{Limit, Reading, Service};
use crate::screen::{Item, in_menu_bar};
use crate::time::UnixTime;
use crate::wording::{credits, elapsed, remaining, restriction, whole_percent};
use serde_json::{Value, json};

/// 보일 글과 종료 코드
pub fn show(
    access: Access,
    service: Option<Service>,
    account: Option<String>,
    is_json: bool,
    host: &dyn Host,
    ledger: &Ledger,
) -> Result<(String, i32), Mistake> {
    let all = host.accounts();
    let mut accounts = only(service, all.clone());
    if let Some(name) = account {
        accounts = vec![find(&name, accounts).map_err(|message| (message, 2))?];
    }
    let mut answers = ask_all(&accounts, access, host, ledger);
    let now = UnixTime::now();
    let contents = ledger.contents();
    let is_shown = |account: &Account| {
        in_menu_bar(&all, &contents.records, &contents.menu_bar, account.service)
            .is_some_and(|shown| shown.id == account.id)
    };
    let is_complete = !answers.is_empty() && answers.iter().all(|answer| is_current(answer, now));
    let code = if is_complete { 0 } else { 1 };
    for answer in &mut answers {
        answer.record = std::mem::take(&mut answer.record).without_ended(now);
    }
    let log = Log::of(ledger.directory()).detailed_until(now);
    if is_json {
        return Ok((as_json(&answers, now, log, is_shown, |account| contents.blocked(account, now)), code));
    }
    let note = log
        .map(|until| message!("자세한 로그: {} 뒤 꺼짐\n", "Detailed log: turns off in {}\n", remaining(until, now)))
        .unwrap_or_default();
    Ok((as_table(&answers, now, is_shown) + &note, code))
}

pub fn select(name: &str, service: Option<Service>, host: &dyn Host, ledger: &Ledger) -> Result<String, Mistake> {
    let all = host.accounts();
    let account = find(name, only(service, all.clone())).map_err(|message| (message, 2))?;
    let contents = ledger.update(|contents| {
        contents.menu_bar.insert(account.service, account.id.clone());
        contents.clone()
    });
    let contents = contents
        .map_err(|_| (message!("{} 계정을 저장하지 못했습니다.", "Couldn't save the {} account.", BAR.text()), 1))?;
    let shown = in_menu_bar(&all, &contents.records, &contents.menu_bar, account.service);
    let waits = shown.is_none_or(|shown| shown.id != account.id);
    let note = if waits { text!(" (로그인한 뒤에 보입니다)", " (shown after you sign in)") } else { "" };
    let (service, bar, name) = (account.service.name(), BAR.text(), &account.name);
    Ok(message!("{service} {bar} 계정: {name}{note}\n", "{service} account in the {bar}: {name}{note}\n"))
}

fn ask_all(accounts: &[Account], access: Access, host: &dyn Host, ledger: &Ledger) -> Vec<Answer> {
    std::thread::scope(|scope| {
        let asked: Vec<_> =
            accounts.iter().map(|account| scope.spawn(|| Query::new(host, ledger).ask(account, access))).collect();
        asked.into_iter().filter_map(|answer| answer.join().ok()).collect()
    })
}

fn is_current(answer: &Answer, now: UnixTime) -> bool {
    matches!(answer.outcome, Outcome::Fetched | Outcome::Recent)
        && answer.record.problem.is_none()
        && answer.record.reading.as_ref().is_some_and(|reading| !reading.has_ended_limits(now))
}

fn problem(answer: &Answer) -> Option<Problem> {
    match answer.outcome {
        Outcome::Failed { problem } => Some(problem),
        Outcome::Recent => answer.record.problem,
        _ => None,
    }
}

/// 지금 값이 아닌 까닭과 할 일
fn explanation(answer: &Answer, now: UnixTime) -> Option<String> {
    if let Some(problem) = problem(answer) {
        let service = answer.account.service;
        let text = match problem {
            Problem::LoginExpired if service == Service::Antigravity => {
                text!(
                    "로그인되어 있지 않음. agentusage login antigravity로 로그인하세요",
                    "Not signed in. Sign in with agentusage login antigravity"
                )
            }
            Problem::LoginExpired => {
                text!("로그인이 만료됨. 앱에서 다시 로그인하세요", "Login expired. Sign in again in the app")
            }
            Problem::RefreshRequired => text!(
                "로그인 갱신이 필요함. agentusage refresh를 실행하세요",
                "Login needs a refresh. Run agentusage refresh"
            ),
            Problem::NeedsPermission => text!(
                "저장된 로그인을 읽을 권한이 없음. 앱에서 허용하세요",
                "No permission to read the saved login. Allow it in the app"
            ),
            Problem::ExecutableNotFound if service == Service::Antigravity => {
                text!("Antigravity CLI가 설치되지 않음", "Antigravity CLI isn't installed")
            }
            Problem::ExecutableNotFound if service == Service::Codex => {
                text!("Codex가 설치되지 않음", "Codex isn't installed")
            }
            Problem::ExecutableNotFound => text!("Claude Code가 설치되지 않음", "Claude Code isn't installed"),
            Problem::ExecutableRejected => text!(
                "Antigravity CLI의 공식 서명을 확인하지 못해 실행하지 않음. 다시 설치하세요",
                "Couldn't verify the official signature of Antigravity CLI, so it wasn't run. Reinstall it"
            ),
            Problem::UnsupportedVersion => {
                text!("Antigravity CLI를 1.1.11 이상으로 업데이트하세요", "Update Antigravity CLI to 1.1.11 or later")
            }
            Problem::ReportDisabled => {
                text!(
                    "사용량 대신 모델이 답해 조회를 멈춤. Antigravity CLI를 업데이트하면 다시 조회함",
                    "A model replied instead of the usage report, so checking stopped. It resumes after you update Antigravity CLI"
                )
            }
            Problem::AccountChanged => {
                text!("로그인된 계정이 바뀜. 다시 실행하세요", "The signed-in account changed. Run it again")
            }
            Problem::ReportFailed => text!(
                "Antigravity CLI가 답하지 않음. 터미널에서 agy에 로그인되어 있는지 확인하세요",
                "Antigravity CLI didn't respond. Check in a terminal that agy is signed in"
            ),
            Problem::Unavailable => text!("조회하지 못함", "Couldn't check"),
        };
        return Some(text.into());
    }
    match answer.outcome {
        Outcome::Blocked { until } => Some(message!(
            "서버가 잠시 막음. {} 뒤 다시 조회 가능",
            "Rate limited by the server. Try again in {}",
            remaining(until, now)
        )),
        Outcome::Busy => Some(text!("다른 조회가 끝나지 않음", "Another check is still running").into()),
        _ => None,
    }
}

fn as_json(
    answers: &[Answer],
    now: UnixTime,
    log: Option<UnixTime>,
    is_shown: impl Fn(&Account) -> bool,
    blocked_until: impl Fn(&Account) -> Option<UnixTime>,
) -> String {
    let iso = |time: Option<UnixTime>| time.and_then(UnixTime::iso);
    let limit = |limit: &Limit| {
        json!({
            "id": limit.id, "title": limit.title, "is_base": limit.is_base, "period_seconds": limit.period_seconds,
            "used_percent": limit.used_percent, "remaining_percent": limit.used_percent.map(|used| 100.0 - used),
            "resets_at": iso(limit.resets_at),
        })
    };
    let accounts: Vec<Value> = answers
        .iter()
        .map(|answer| {
            let Answer { account, record, outcome } = answer;
            let reading = record.reading.as_ref();
            json!({
                "id": account.id, "service": account.service, "name": account.name,
                "email": account.owner.email, "organization": account.owner.organization_name,
                "is_in_menu_bar": is_shown(account),
                "is_current": is_current(answer, now),
                "problem": problem(answer), "message": explanation(answer, now),
                "retry_at": match outcome {
                    Outcome::Blocked { until } => until.iso(),
                    // 방금 읽은 값이라도 그 뒤에 막혔으면 언제 다시 물을 수 있는지 알린다.
                    _ => iso(blocked_until(account)),
                },
                "fetched_at": iso(reading.map(|reading| reading.fetched_at)),
                "plan": reading.and_then(|reading| reading.plan.as_ref()),
                "limits": reading.map_or(vec![], |reading| reading.limits.iter().map(limit).collect::<Vec<_>>()),
                "reset_credits": reading.and_then(|reading| reading.reset_credits.as_ref()).map(|credits| json!({
                    "count": credits.count, "expires_at": iso(credits.expires_at),
                    "observed_at": credits.observed_at.iso(),
                })),
                "credits": reading.and_then(|reading| reading.credits.as_ref()),
                "restriction": reading.and_then(|reading| reading.restriction.as_ref()),
            })
        })
        .collect();
    let report = json!({"version": 1, "generated_at": now.iso(), "detailed_log_until": iso(log), "accounts": accounts});
    serde_json::to_string_pretty(&report).unwrap_or_default() + "\n"
}

fn as_table(answers: &[Answer], now: UnixTime, is_shown: impl Fn(&Account) -> bool) -> String {
    if answers.is_empty() {
        return format!("{}\n", NOBODY_SHOWN.text());
    }
    let rows: Vec<Vec<String>> = answers
        .iter()
        .map(|answer| {
            let mark = if is_shown(&answer.account) { "*" } else { " " };
            let mut notes: Vec<String> =
                answer.record.reading.iter().flat_map(|reading| extras(reading, now)).collect();
            if let Some(text) = explanation(answer, now) {
                let read_at = answer.record.reading.as_ref().map(|reading| elapsed(reading.fetched_at, now));
                notes.push(
                    read_at.map_or(text.clone(), |read_at| message!("{read_at} 값. {text}", "As of {read_at}. {text}")),
                );
            }
            // 5시간 한도가 없는 요금제도 주간 값이 같은 칸에 오게 한다.
            let column = |item: Item| {
                let mut limits = answer.record.reading.iter().flat_map(|reading| &reading.limits);
                limits.find(|limit| Item::of(limit) == Some(item)).map(|limit| cell(limit, now)).unwrap_or_default()
            };
            vec![
                format!("{mark} {}  {}", padded(answer.account.service.name(), 11), answer.account.name),
                column(Item::FiveHour),
                column(Item::Weekly),
                notes.join(", "),
            ]
        })
        .collect();
    columns(rows)
}

fn extras(reading: &Reading, now: UnixTime) -> Vec<String> {
    let has_column = |limit: &Limit| matches!(Item::of(limit), Some(Item::FiveHour | Item::Weekly));
    let mut extras: Vec<_> =
        reading.limits.iter().filter(|limit| !has_column(limit)).map(|limit| cell(limit, now)).collect();
    if let Some(resets) = reading.reset_credits.as_ref().filter(|resets| resets.count > 0) {
        extras.push(message!("초기화권 {}개", "Reset credits: {}", resets.count));
    }
    // 5시간과 주간이 남아 있어도 계정 전체를 쓸 수 없을 수 있다.
    extras.extend(reading.restriction.as_deref().map(|reason| restriction(reason).to_owned()));
    extras.extend(
        reading.credits.as_ref().and_then(credits).map(|credits| message!("크레딧 {credits}", "Credits: {credits}")),
    );
    extras
}

fn cell(limit: &Limit, now: UnixTime) -> String {
    let left = limit.used_percent.map_or(text!("모름", "unknown").into(), |used| {
        message!("{}% 남음", "{}% left", whole_percent(100.0 - used))
    });
    let reset = limit.resets_at.filter(|reset| *reset > now).map(|reset| format!(" ({})", remaining(reset, now)));
    format!("{} {left}{}", limit.title, reset.unwrap_or_default())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::account::{Login, LoginKind, Owner};
    use crate::cli::table::width;
    use crate::ledger::Record;
    use crate::reading::ResetCredits;

    const NOW: UnixTime = UnixTime(1_790_000_000.0);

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

    fn answer(name: &str, outcome: Outcome, used: Option<f64>) -> Answer {
        let response = json!({
            "five_hour": {"utilization": used, "resets_at": NOW.0 + 9_600.0},
            "seven_day": {"utilization": 58, "resets_at": NOW.0 + 144_000.0}
        });
        let reading = used.map(|_| {
            let mut reading = crate::claude::usage(&response, NOW.plus(-300.0)).unwrap();
            reading.reset_credits = Some(ResetCredits::new(2, [], NOW));
            reading
        });
        Answer {
            account: account(name, name, "a@example.com"),
            record: Record { reading, ..Record::default() },
            outcome,
        }
    }

    #[test]
    fn a_percent_says_all_or_nothing_only_when_it_is() {
        assert_eq!([0.0, 0.3, 49.5, 99.6, 100.0].map(whole_percent), [0, 1, 50, 99, 100]);
    }

    #[test]
    fn the_table_lines_up_wide_letters() {
        let blocked = Outcome::Blocked { until: NOW.plus(90.0) };
        let table = as_table(
            &[
                answer("회사 팀", Outcome::Fetched, Some(32.0)),
                answer("me", blocked, Some(100.0)),
                answer("새 계정", Outcome::Failed { problem: Problem::LoginExpired }, None),
            ],
            NOW,
            |account| account.name == "me",
        );
        let lines: Vec<_> = table.lines().collect();
        assert_eq!(lines[0], "  Claude       회사 팀  5시간 68% 남음 (2h 40m)  주간 42% 남음 (1d 16h)  초기화권 2개");
        assert_eq!(
            lines[1],
            "* Claude       me       5시간 0% 남음 (2h 40m)   주간 42% 남음 (1d 16h)  초기화권 2개, 5분 전 값. 서버가 잠시 막음. 2m 뒤 다시 조회 가능"
        );
        assert!(lines[2].ends_with("로그인이 만료됨. 앱에서 다시 로그인하세요"));
    }

    #[test]
    fn a_weekly_only_plan_keeps_the_weekly_column() {
        let mut weekly = answer("me", Outcome::Fetched, Some(32.0));
        weekly.record.reading.as_mut().unwrap().limits.remove(0);
        let table = as_table(&[answer("me", Outcome::Fetched, Some(32.0)), weekly], NOW, |_| false);
        let places: Vec<_> = table.lines().map(|line| width(&line[..line.find("주간").unwrap()])).collect();
        assert_eq!(places[0], places[1]);
    }

    #[test]
    fn a_limit_of_the_whole_account_is_told_beside_the_others() {
        let mut limited = answer("me", Outcome::Fetched, Some(32.0));
        limited.record.reading.as_mut().unwrap().restriction = Some("workspace_owner_credits_depleted".into());
        let table = as_table(&[limited], NOW, |_| false);
        assert!(table.contains("68% 남음") && table.contains("팀 크레딧을 다 씀"), "{table}");
    }

    #[test]
    fn a_limit_of_unknown_length_is_not_put_in_the_five_hour_column() {
        let mut unknown = answer("me", Outcome::Fetched, Some(32.0));
        let limits = &mut unknown.record.reading.as_mut().unwrap().limits;
        limits.truncate(1);
        (limits[0].title, limits[0].period_seconds) = ("기본 (주기 모름)".into(), None);
        let table = as_table(&[answer("me", Outcome::Fetched, Some(32.0)), unknown], NOW, |_| false);
        let place = |line: &str, title: &str| width(&line[..line.find(title).unwrap()]);
        let lines: Vec<_> = table.lines().collect();
        assert!(place(lines[1], "기본") > place(lines[0], "주간"), "{table}");
    }

    #[test]
    fn json_says_whether_a_value_is_current() {
        let text = as_json(
            &[answer("a", Outcome::Recent, Some(32.0)), answer("b", Outcome::Busy, Some(1.0))],
            NOW,
            None,
            |account| account.name == "a",
            |account| (account.name == "a").then(|| NOW.plus(60.0)),
        );
        let report: Value = serde_json::from_str(&text).unwrap();
        let first = &report["accounts"][0];
        assert_eq!((&first["is_current"], &first["is_in_menu_bar"]), (&json!(true), &json!(true)));
        assert_eq!(first["limits"][0]["remaining_percent"], json!(68.0));
        assert_eq!(first["limits"][0]["resets_at"], json!("2026-09-21T16:53:20Z"));
        assert_eq!(report["accounts"][1]["is_current"], json!(false));
        assert_eq!(first["retry_at"], json!("2026-09-21T14:14:20Z"), "읽은 뒤에 막힌 계정");
    }

    #[test]
    fn a_value_from_before_a_reset_is_not_current() {
        let answer = answer("a", Outcome::Recent, Some(32.0));
        assert!(is_current(&answer, NOW));
        assert!(!is_current(&answer, NOW.plus(9_700.0)));
    }
}
