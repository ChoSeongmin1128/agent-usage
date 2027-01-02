use crate::account::{Account, LoginKind};
use crate::claude_api::LOGIN_REFRESH_INTERVAL;
use crate::fetch::login_key;
use crate::host::Problem;
use crate::ledger::{Contents, Record};
use crate::query::QUIET_PERIOD;
use crate::reading::Service;
use crate::time::UnixTime;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

/// 초기화가 서버에 반영되기를 기다리는 초
pub const RESET_GRACE: f64 = 5.0;

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct NextCheck {
    /// 이미 지났으면 `now`다.
    pub at: UnixTime,
    /// 서버가 이 계정을 묻지 말라고 한 시각
    pub blocked_until: Option<UnixTime>,
}

/// 앱이 아는, 사용자가 쓰는 모습
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default)]
pub struct Attention {
    pub is_popover_open: bool,
    pub popover_opened_at: Option<UnixTime>,
    /// 서비스의 세션 파일이 마지막으로 바뀐 시각
    pub active_at: BTreeMap<Service, UnixTime>,
    /// 이 앱이 계정마다 마지막으로 물은 시각
    pub asked_at: BTreeMap<String, UnixTime>,
    /// 지금 묻고 있거나 잠시 묻지 않기로 한 계정. 이 계정 때문에 깨어나지 않는다.
    pub busy: BTreeSet<String>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Plan {
    pub checks: BTreeMap<String, NextCheck>,
    /// 앱이 다음에 깨어나 물을 시각. 모두 묻고 있으면 None이다.
    pub wake_at: Option<UnixTime>,
}

const SHORTEST_INTERVAL: f64 = 120.0;
pub(crate) const LONGEST_INTERVAL: f64 = 1_800.0;
/// 남은 양이 이 이하인 한도가 있으면 가장 자주 묻는다.
const LOW_REMAINING_PERCENT: f64 = 10.0;
/// 세션 파일이 이 시간 안에 바뀌었으면 쓰는 중으로 본다.
const ACTIVITY_WINDOW: f64 = 300.0;
/// Claude Code 토큰은 허용되는 요청이 적어 자동으로는 이보다 자주 묻지 않는다.
const CLAUDE_CODE_INTERVAL: f64 = 300.0;
/// 읽지 못했을 때 처음 다시 물을 때까지의 초. 실패가 이어지면 두 배씩 늘려 원래 주기까지 간다.
const FIRST_RETRY: f64 = 120.0;
/// 계정이 없어도 그사이 생긴 로그인을 찾는 주기
const SEARCH_INTERVAL: f64 = 120.0;

/// 보고 있거나 쓰고 있거나 한도가 임박하면 2분, 오래 안 보면 30분까지 늘린다.
fn wanted_interval(service: Service, record: &Record, attention: &Attention, now: UnixTime) -> f64 {
    let since = |time: Option<&UnixTime>| time.map_or(f64::INFINITY, |time| now.since(*time));
    // 다 쓴 한도는 초기화 전까지 값이 바뀌지 않고 초기화 직후 조회가 따로 있어 뺀다.
    let mut remaining =
        record.reading.iter().flat_map(|reading| &reading.limits).filter_map(|limit| Some(100.0 - limit.used_percent?));
    if attention.is_popover_open
        || since(attention.active_at.get(&service)) <= ACTIVITY_WINDOW
        || remaining.any(|percent| percent > 0.0 && percent <= LOW_REMAINING_PERCENT)
    {
        return SHORTEST_INTERVAL;
    }
    match since(attention.popover_opened_at.as_ref()) {
        ..=300.0 => SHORTEST_INTERVAL,
        ..=3_600.0 => 300.0,
        ..=14_400.0 => 900.0,
        _ => LONGEST_INTERVAL,
    }
}

fn interval(account: &Account, record: &Record, attention: &Attention, now: UnixTime) -> f64 {
    let interval = wanted_interval(account.service, record, attention, now);
    let is_claude_code = account.service == Service::Claude
        && account.logins_to_try().first().is_some_and(|login| login.kind != LoginKind::Web);
    let shortest = if is_claude_code { CLAUDE_CODE_INTERVAL } else { SHORTEST_INTERVAL };
    let interval = interval.max(shortest);
    let is_active = attention.active_at.get(&account.service).is_some_and(|time| now.since(*time) <= ACTIVITY_WINDOW);
    match record.problem {
        // 다시 물어도 같은 답이다. 화면을 열거나 새로고침하면 그때 묻고, 그 서비스를 다시 쓰기 시작했으면 고친 것으로 본다.
        Some(problem) if problem.needs_user() && !is_active => LONGEST_INTERVAL,
        // 인터넷이 돌아오거나 맥이 깨어난 직후의 실패로 한 주기를 다 기다리지 않는다.
        Some(Problem::Unavailable | Problem::ReportFailed) => {
            let retry = FIRST_RETRY * 2f64.powi(record.failures.saturating_sub(1).min(16) as i32);
            retry.clamp(shortest, interval)
        }
        _ => interval,
    }
}

/// 앱이 관리하는 로그인을 갱신할 수 있는 시각. 갱신하지 않는 `status`의 실패가 앱의 갱신을 미루지 않게 한다.
fn refresh_due(account: &Account, contents: &Contents) -> Option<UnixTime> {
    let refreshed =
        account.logins.iter().filter_map(|login| contents.login_refreshed_at.get(&login_key(account.service, login)));
    refreshed.map(|time| time.plus(LOGIN_REFRESH_INTERVAL)).reduce(UnixTime::earlier)
}

/// 계정마다 다시 물을 시각과 앱이 깨어날 시각
pub fn plan(accounts: &[Account], contents: &Contents, attention: &Attention, now: UnixTime) -> Plan {
    let checks: BTreeMap<_, _> =
        accounts.iter().map(|account| (account.id.clone(), next_check(account, contents, attention, now))).collect();
    let first = checks.iter().filter(|(id, _)| !attention.busy.contains(*id)).map(|(_, check)| check.at);
    let wake_at = first.reduce(UnixTime::earlier);
    Plan { wake_at: wake_at.or_else(|| accounts.is_empty().then(|| now.plus(SEARCH_INTERVAL))), checks }
}

/// 이 계정을 자동으로 다시 물을 시각
pub fn next_check(account: &Account, contents: &Contents, attention: &Attention, now: UnixTime) -> NextCheck {
    let mut due = now;
    let record = contents.records.get(&account.id);
    if let Some(record) = record
        && let Some(last) = record.attempted_at.filter(|last| *last <= now)
    {
        due = match record.problem {
            Some(Problem::RefreshRequired) => refresh_due(account, contents).unwrap_or(now),
            _ => last.plus(interval(account, record, attention, now)),
        };
        // 한도가 초기화되면 주기를 기다리지 않고 한 번 묻는다.
        let resets = record.reading.iter().flat_map(|reading| &reading.limits).filter_map(|limit| limit.resets_at);
        for reset in resets.map(|reset| reset.plus(RESET_GRACE)).filter(|reset| *reset > last) {
            due = due.earlier(reset);
        }
        due = due.later(now);
    }
    if let Some(asked) = attention.asked_at.get(&account.id).filter(|asked| **asked <= now) {
        // 초기화 직후처럼 이미 지난 시각이 나와도 쉬지 않고 다시 묻지 않는다.
        // 물은 시각이 기록에 없으면 기록을 쓰지 못하는 것이라 더 오래 쉰다.
        let is_recorded = record.and_then(|record| record.attempted_at).is_some_and(|last| last > asked.plus(-15.0));
        due = due.later(asked.plus(if is_recorded { QUIET_PERIOD } else { SHORTEST_INTERVAL }));
    }
    let blocked_until = contents.blocked(account, now);
    NextCheck { at: blocked_until.map_or(due, |until| due.later(until)), blocked_until }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::account::{Login, Owner};
    use serde_json::json;

    const NOW: UnixTime = UnixTime(1_790_000_000.0);

    fn account(logins: &[&str]) -> Account {
        Account {
            id: "a".into(),
            service: Service::Claude,
            name: "a".into(),
            brief_name: None,
            owner: Owner::default(),
            logins: logins.iter().map(|path| Login { kind: LoginKind::Web, reference: (*path).into() }).collect(),
        }
    }

    fn contents(asked: f64, reset: Option<f64>) -> Contents {
        let response = json!({"five_hour": {"utilization": 10, "resets_at": reset.map(|reset| NOW.0 + reset)}});
        let reading = crate::claude::usage(&response, NOW.plus(asked)).unwrap();
        let record = Record { reading: Some(reading), attempted_at: Some(NOW.plus(asked)), ..Record::default() };
        Contents { records: [("a".to_owned(), record)].into(), ..Contents::default() }
    }

    /// 팝오버를 이만큼 전에 연 모습
    fn opened(ago: f64) -> Attention {
        Attention { popover_opened_at: Some(NOW.plus(-ago)), ..Attention::default() }
    }

    /// 주기가 5분일 때 기다릴 초
    fn wait(contents: &Contents, logins: &[&str]) -> f64 {
        next_check(&account(logins), contents, &opened(1_800.0), NOW).at.since(NOW)
    }

    #[test]
    fn asks_less_often_the_longer_nobody_looks() {
        let at = |attention: Attention, used: f64| {
            let mut contents = contents(0.0, None);
            contents.records.get_mut("a").unwrap().reading.as_mut().unwrap().limits[0].used_percent = Some(used);
            next_check(&account(&["x"]), &contents, &attention, NOW).at.since(NOW)
        };
        let open = Attention { is_popover_open: true, ..opened(18_000.0) };
        assert_eq!(at(open, 50.0), 120.0);
        let waits = [240.0, 1_800.0, 10_800.0, 18_000.0].map(|ago| at(opened(ago), 50.0));
        assert_eq!(waits, [120.0, 300.0, 900.0, 1_800.0]);
        assert_eq!(at(Attention::default(), 50.0), 1_800.0);
        let active =
            |service, ago: f64| Attention { active_at: [(service, NOW.plus(-ago))].into(), ..opened(18_000.0) };
        assert_eq!(at(active(Service::Claude, 60.0), 50.0), 120.0);
        assert_eq!(at(active(Service::Claude, 600.0), 50.0), 1_800.0);
        assert_eq!(at(active(Service::Codex, 60.0), 50.0), 1_800.0, "다른 서비스를 쓰는 것");
        assert_eq!([89.0, 90.0, 99.0, 100.0].map(|used| at(opened(18_000.0), used)), [1_800.0, 120.0, 120.0, 1_800.0]);
    }

    #[test]
    fn rests_after_asking_even_when_the_time_has_passed() {
        let asked = |ago: f64| Attention { asked_at: [("a".to_owned(), NOW.plus(-ago))].into(), ..opened(1_800.0) };
        let at = |contents: &Contents, ago| next_check(&account(&["x"]), contents, &asked(ago), NOW).at.since(NOW);
        assert_eq!(at(&contents(-3.0, Some(-6.0)), 4.0), 6.0, "초기화 직후");
        assert_eq!(at(&Contents::default(), 4.0), 116.0, "기록을 쓰지 못함");
        assert_eq!(at(&contents(-900.0, None), 4.0), 116.0, "이번 것만 쓰지 못함");
        assert_eq!(at(&contents(-100.0, None), 100.0), 200.0);
        assert_eq!(at(&Contents::default(), -3_600.0), 0.0, "시계가 뒤로 감");
    }

    #[test]
    fn asks_a_new_account_now_and_others_after_the_interval() {
        assert_eq!(wait(&Contents::default(), &["x"]), 0.0);
        assert_eq!(wait(&contents(-100.0, None), &["x"]), 200.0);
        assert_eq!(wait(&contents(-400.0, None), &["x"]), 0.0);
        assert_eq!(wait(&contents(50.0, None), &["x"]), 0.0);
    }

    #[test]
    fn wakes_for_the_first_account_that_is_not_being_asked() {
        let second = Account { id: "b".into(), ..account(&["y"]) };
        let accounts = [account(&["x"]), second];
        let wake = |accounts: &[Account], busy: &[&str]| {
            let attention = Attention { busy: busy.iter().map(|id| (*id).to_owned()).collect(), ..opened(1_800.0) };
            plan(accounts, &contents(-100.0, None), &attention, NOW).wake_at.map(|at| at.since(NOW))
        };
        assert_eq!(wake(&accounts, &[]), Some(0.0));
        assert_eq!(wake(&accounts, &["b"]), Some(200.0));
        assert_eq!(wake(&accounts, &["a", "b"]), None);
        assert_eq!(wake(&[], &[]), Some(120.0), "그사이 생긴 로그인을 찾음");
    }

    #[test]
    fn asks_once_right_after_a_reset() {
        assert_eq!(wait(&contents(-100.0, Some(60.0)), &["x"]), 65.0);
        assert_eq!(wait(&contents(-10.0, Some(-20.0)), &["x"]), 290.0);
        assert_eq!(wait(&contents(-100.0, Some(900.0)), &["x"]), 200.0);
    }

    #[test]
    fn asks_claude_code_logins_less_often() {
        let mut folder = account(&["x"]);
        folder.logins[0].kind = LoginKind::Folder;
        let at = |ago| next_check(&folder, &contents(-100.0, None), &opened(ago), NOW).at.since(NOW);
        assert_eq!((at(60.0), at(10_800.0)), (200.0, 800.0));
    }

    #[test]
    fn a_failure_is_asked_again_soon_and_then_less_often() {
        let mut contents = contents(-100.0, None);
        let mut waits = Vec::new();
        for failures in 1..=4 {
            let record = contents.records.get_mut("a").unwrap();
            (record.problem, record.failures) = (Some(Problem::Unavailable), failures);
            waits.push(next_check(&account(&["x"]), &contents, &opened(10_800.0), NOW).at.since(NOW));
        }
        assert_eq!(waits, [20.0, 140.0, 380.0, 800.0]);
    }

    #[test]
    fn what_only_the_user_can_solve_is_not_asked_over_and_over() {
        let mut contents = contents(-100.0, None);
        contents.records.get_mut("a").unwrap().problem = Some(Problem::LoginExpired);
        let open = Attention { is_popover_open: true, ..opened(10.0) };
        assert_eq!(next_check(&account(&["x"]), &contents, &open, NOW).at.since(NOW), 1_700.0);
        let using = Attention { active_at: [(Service::Claude, NOW.plus(-5.0))].into(), ..open };
        assert_eq!(next_check(&account(&["x"]), &contents, &using, NOW).at.since(NOW), 20.0, "다시 쓰기 시작함");
    }

    #[test]
    fn a_login_waiting_for_a_refresh_does_not_wait_for_the_interval() {
        let mut contents = contents(-1.0, None);
        contents.records.get_mut("a").unwrap().problem = Some(Problem::RefreshRequired);
        assert_eq!(wait(&contents, &["x"]), 0.0);
        contents.login_refreshed_at.insert("claude|web|x".into(), NOW.plus(-10.0));
        assert_eq!(wait(&contents, &["x"]), 590.0);
    }

    #[test]
    fn waits_for_a_block_unless_another_login_is_open() {
        let mut contents = contents(-400.0, None);
        contents.blocked_until.insert("claude|web|x".into(), NOW.plus(90.0));
        assert_eq!(wait(&contents, &["x"]), 90.0);
        assert_eq!(next_check(&account(&["x"]), &contents, &opened(1_800.0), NOW).blocked_until, Some(NOW.plus(90.0)));
        assert_eq!(wait(&contents, &["x", "y"]), 0.0);
        contents.blocked_until.insert("claude|web|y".into(), NOW.plus(40.0));
        assert_eq!(wait(&contents, &["x", "y"]), 40.0);
    }
}
