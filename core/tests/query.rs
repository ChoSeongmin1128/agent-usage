//! 가짜 운영체제와 서버로 조회 순서, 재요청 제한, 마지막 값 유지를 확인한다.

use agentusage_core::account::{Account, Login, LoginKind, Owner};
use agentusage_core::claude_api::token_owner;
use agentusage_core::fetch::Access;
use agentusage_core::host::*;
use agentusage_core::ledger::Ledger;
use agentusage_core::query::{Answer, Outcome, Query, Slots};
use agentusage_core::reading::Service;
use agentusage_core::schedule::{Attention, next_check};
use agentusage_core::swap::Swap;
use agentusage_core::time::UnixTime;
use agentusage_core::web_login::{Reason, Refusal, organizations};
use serde_json::{Value, json};
use std::collections::HashMap;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::time::Duration;

const START: u64 = 1_790_000_000;

#[derive(Default)]
struct Machine {
    responses: Mutex<HashMap<String, HttpResponse>>,
    requests: Mutex<Vec<String>>,
    tokens: Mutex<HashMap<String, Result<AccessToken, Problem>>>,
    /// 확인 창을 띄워야만 토큰을 읽을 수 있음
    asks_permission: bool,
    refreshed_tokens: Mutex<HashMap<String, AccessToken>>,
    refreshes: AtomicUsize,
    sessions: Mutex<HashMap<String, Vec<String>>>,
    codex: Option<Program>,
    installation: Mutex<Option<String>>,
    has_no_version: AtomicBool,
    reports: Mutex<Vec<String>>,
    unfinished_switch: Mutex<Option<String>>,
    delay: Duration,
    /// 지금 답하고 있는 요청의 수와 가장 많았던 수
    answering: AtomicUsize,
    most_at_once: AtomicUsize,
}

impl Host for Machine {
    fn accounts(&self) -> Vec<Account> {
        Vec::new()
    }
    fn http(&self, request: &HttpRequest) -> Option<HttpResponse> {
        let now = self.answering.fetch_add(1, Ordering::SeqCst) + 1;
        self.most_at_once.fetch_max(now, Ordering::SeqCst);
        std::thread::sleep(self.delay);
        self.answering.fetch_sub(1, Ordering::SeqCst);
        let path = request.url.split_once("/api/").unwrap().1.to_owned();
        self.requests.lock().unwrap().push(path.clone());
        self.responses.lock().unwrap().get(&path).cloned()
    }
    fn claude_token(&self, login: &Login, may_prompt: bool) -> Result<AccessToken, Problem> {
        if self.asks_permission && !may_prompt {
            return Err(Problem::NeedsPermission);
        }
        self.tokens.lock().unwrap().get(&login.reference).cloned().unwrap_or(Err(Problem::LoginExpired))
    }
    fn refresh_claude_login(&self, login: &Login) -> Result<(), Problem> {
        self.refreshes.fetch_add(1, Ordering::SeqCst);
        let token = self.refreshed_tokens.lock().unwrap().get(&login.reference).cloned().ok_or(Problem::Unavailable)?;
        self.tokens.lock().unwrap().insert(login.reference.clone(), Ok(token));
        Ok(())
    }
    /// 마지막 것이 남을 때까지 차례로 준다. 읽는 사이 바뀐 로그인을 흉내 낸다.
    fn claude_session(&self, login: &Login) -> Result<String, Problem> {
        let mut sessions = self.sessions.lock().unwrap();
        let queue = sessions.get_mut(&login.reference).ok_or(Problem::LoginExpired)?;
        Ok(if queue.len() > 1 { queue.remove(0) } else { queue[0].clone() })
    }
    fn claude_version(&self) -> Option<String> {
        Some("2.2.0".into())
    }
    fn codex_command(&self) -> Result<Program, Problem> {
        self.codex.clone().ok_or(Problem::ExecutableNotFound)
    }
    fn antigravity_installation(&self) -> Result<String, Problem> {
        self.installation.lock().unwrap().clone().ok_or(Problem::ExecutableNotFound)
    }
    fn run_antigravity(&self, arguments: &[String], _: Duration) -> Result<String, Problem> {
        self.requests.lock().unwrap().push(format!("agy {}", arguments[0]));
        if arguments[0] == "--version" {
            return Ok(if self.has_no_version.load(Ordering::SeqCst) { "" } else { "1.2.12" }.into());
        }
        self.reports.lock().unwrap().pop().ok_or(Problem::Unavailable)
    }
    fn switch_record(&self) -> Result<Option<String>, Problem> {
        Ok(self.unfinished_switch.lock().unwrap().clone())
    }
}

impl Machine {
    fn answer(&self, path: &str, status: u16, body: Value) {
        self.answer_later(path, status, body, None);
    }
    fn answer_later(&self, path: &str, status: u16, body: Value, retry_after: Option<&str>) {
        let body = body.as_str().map_or_else(|| body.to_string(), str::to_owned);
        let response = HttpResponse { status, retry_after: retry_after.map(str::to_owned), body };
        self.responses.lock().unwrap().insert(path.into(), response);
    }
    fn take_requests(&self) -> Vec<String> {
        std::mem::take(&mut self.requests.lock().unwrap())
    }
    fn with_web(session: &str, organizations: &[&str]) -> Self {
        let machine = Self::default();
        machine.sessions.lock().unwrap().insert("web-1".into(), vec![session.to_owned()]);
        let memberships: Vec<_> =
            organizations.iter().map(|id| json!({"organization": {"uuid": id, "name": id.to_uppercase()}})).collect();
        machine.answer(
            "account",
            200,
            json!({"uuid": "user", "email_address": "a@example.com", "memberships": memberships}),
        );
        for id in organizations {
            machine.answer(&usage_path(id), 200, usage(24.0));
        }
        machine
    }
    fn with_folder(kind_is_expired: bool) -> Self {
        let machine = Self::default();
        let token = |value: &str, is_expired| AccessToken { value: value.into(), is_expired, revision: value.into() };
        machine.tokens.lock().unwrap().insert("/folder".into(), Ok(token("old", kind_is_expired)));
        machine.refreshed_tokens.lock().unwrap().insert("/folder".into(), token("new", false));
        machine.answer(
            "oauth/profile",
            200,
            json!({"account": {"uuid": "user", "email": "a@example.com"},
                   "organization": {"uuid": "org", "name": "ORG", "organization_type": "claude_max"}}),
        );
        machine.answer("oauth/usage?cedar_ember=1", 200, usage(24.0));
        machine
    }
}

fn usage(used: f64) -> Value {
    json!({"five_hour": {"utilization": used}, "seven_day": {"utilization": 50}})
}

fn usage_path(organization: &str) -> String {
    format!("organizations/{organization}/usage?cedar_ember=1")
}

fn login(kind: LoginKind, reference: &str) -> Login {
    Login { kind, reference: reference.into() }
}

fn account(service: Service, owner: Owner, logins: Vec<Login>) -> Account {
    Account {
        id: format!("{}:{}", service.key(), owner.key().unwrap_or_default()),
        service,
        name: "이름".into(),
        brief_name: None,
        owner,
        logins,
    }
}

fn owner(user: &str, organization: &str) -> Owner {
    Owner { account_id: Some(user.into()), organization_id: Some(organization.into()), ..Owner::default() }
}

struct Desk {
    _directory: tempfile::TempDir,
    ledger: Ledger,
    clock: AtomicU64,
    slots: Slots,
}

impl Desk {
    fn new() -> Self {
        let directory = tempfile::tempdir().unwrap();
        let ledger = Ledger::new(directory.path());
        Self { _directory: directory, ledger, clock: AtomicU64::new(START), slots: Slots::new(2) }
    }
    fn ask(&self, machine: &Machine, account: &Account, access: Access) -> Answer {
        let now = || UnixTime(self.clock.load(Ordering::SeqCst) as f64);
        let login_timeout = Duration::from_secs(5);
        Query { host: machine, ledger: &self.ledger, now: &now, login_timeout, slots: &self.slots }.ask(account, access)
    }
    /// 아무도 보지 않는 앱처럼 정해진 때마다 묻는다. 물은 횟수를 돌려준다.
    fn watch(&self, machine: &Machine, account: &Account, seconds: u64) -> usize {
        let (end, mut asked) = (self.clock.load(Ordering::SeqCst) + seconds, 0);
        let mut attention = Attention::default();
        loop {
            let now = UnixTime(self.clock.load(Ordering::SeqCst) as f64);
            let next = next_check(account, &self.ledger.contents(), &attention, now).at.0.ceil() as u64;
            if next > end {
                return asked;
            }
            self.clock.store(next, Ordering::SeqCst);
            attention.asked_at.insert(account.id.clone(), UnixTime(next as f64));
            self.ask(machine, account, Access::REFRESH);
            asked += 1;
        }
    }
    fn wait(&self, seconds: u64) {
        self.clock.fetch_add(seconds, Ordering::SeqCst);
    }
}

fn used(answer: &Answer) -> Option<f64> {
    answer.record.reading.as_ref()?.limits.first()?.used_percent
}

fn failed(problem: Problem) -> Outcome {
    Outcome::Failed { problem }
}

#[test]
fn a_web_login_reads_the_organization_of_the_account() {
    let (desk, machine) = (Desk::new(), Machine::with_web("s", &["org"]));
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Web, "web-1")]);
    let answer = desk.ask(&machine, &account, Access::STATUS);
    assert_eq!((answer.outcome, used(&answer)), (Outcome::Fetched, Some(24.0)));
    assert_eq!(answer.account.owner.email.as_deref(), Some("a@example.com"));
    assert_eq!(machine.take_requests(), ["account", &usage_path("org")]);
}

#[test]
fn a_web_login_without_an_account_id_is_trusted_by_the_same_email() {
    let (desk, machine) = (Desk::new(), Machine::with_web("s", &["org"]));
    machine.answer("account", 200, json!({"email_address": "A@example.com"}));
    let of = |email: &str| {
        let owner = Owner { email: Some(email.into()), ..owner("user", "org") };
        account(Service::Claude, owner, vec![login(LoginKind::Web, "web-1")])
    };
    assert_eq!(desk.ask(&machine, &of("b@example.com"), Access::REFRESH).outcome, failed(Problem::AccountChanged));
    desk.wait(20);
    assert_eq!(desk.ask(&machine, &of("a@example.com"), Access::REFRESH).outcome, Outcome::Fetched);
}

#[test]
fn a_refresh_asks_again_only_after_the_quiet_period() {
    let (desk, machine) = (Desk::new(), Machine::with_web("s", &["org"]));
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Web, "web-1")]);
    desk.ask(&machine, &account, Access::REFRESH);
    desk.wait(9);
    assert_eq!(desk.ask(&machine, &account, Access::REFRESH).outcome, Outcome::Recent);
    desk.wait(1);
    machine.answer(&usage_path("org"), 200, usage(30.0));
    assert_eq!(used(&desk.ask(&machine, &account, Access::REFRESH)), Some(30.0));
    desk.wait(119);
    assert_eq!(desk.ask(&machine, &account, Access::STATUS).outcome, Outcome::Recent);
    desk.wait(1);
    assert_eq!(desk.ask(&machine, &account, Access::STATUS).outcome, Outcome::Fetched);
}

#[test]
fn a_login_made_elsewhere_is_read_without_waiting() {
    let (desk, machine) = (Desk::new(), Machine::default());
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Web, "web-1")]);
    assert_eq!(desk.ask(&machine, &account, Access::OPEN).outcome, failed(Problem::LoginExpired));
    let machine = Machine::with_web("s", &["org"]);
    desk.wait(1);
    assert_eq!(desk.ask(&machine, &account, Access::REFRESH).outcome, Outcome::Recent);
    assert_eq!(desk.ask(&machine, &account, Access::SIGNED_IN).outcome, Outcome::Fetched);
    desk.wait(60);
    assert_eq!(desk.ask(&machine, &account, Access::SIGNED_IN).outcome, Outcome::Recent, "잘 읽히는 계정");
}

#[test]
fn a_reading_from_before_a_reset_is_asked_again() {
    let (desk, machine) = (Desk::new(), Machine::with_web("s", &["org"]));
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Web, "web-1")]);
    machine.answer(&usage_path("org"), 200, json!({"five_hour": {"utilization": 100, "resets_at": START + 20}}));
    desk.ask(&machine, &account, Access::STATUS);
    desk.wait(24);
    assert_eq!(desk.ask(&machine, &account, Access::STATUS).outcome, Outcome::Recent);
    desk.wait(1);
    machine.answer(&usage_path("org"), 200, usage(0.0));
    assert_eq!(used(&desk.ask(&machine, &account, Access::STATUS)), Some(0.0));
}

#[test]
fn a_block_is_kept_for_everyone_and_the_last_reading_stays() {
    let (desk, machine) = (Desk::new(), Machine::with_web("s", &["org"]));
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Web, "web-1")]);
    desk.ask(&machine, &account, Access::REFRESH);
    desk.wait(20);
    machine.answer_later(&usage_path("org"), 429, json!({}), Some("300"));
    let until = UnixTime((START + 320) as f64);
    let answer = desk.ask(&machine, &account, Access::REFRESH);
    assert_eq!((answer.outcome, used(&answer)), (Outcome::Blocked { until }, Some(24.0)));
    // 방금 막힌 것을 다른 조회가 끝나지 않은 것으로 말하지 않는다.
    desk.wait(1);
    assert_eq!(desk.ask(&machine, &account, Access::REFRESH).outcome, Outcome::Blocked { until });

    machine.take_requests();
    desk.wait(298);
    assert_eq!(desk.ask(&machine, &account, Access::REFRESH).outcome, Outcome::Blocked { until });
    assert_eq!(machine.take_requests(), Vec::<String>::new());
    desk.wait(1);
    machine.answer(&usage_path("org"), 200, usage(1.0));
    assert_eq!(used(&desk.ask(&machine, &account, Access::REFRESH)), Some(1.0));
}

#[test]
fn a_block_without_a_time_lasts_longer_for_claude_code() {
    let blocked = |seconds| Outcome::Blocked { until: UnixTime((START + seconds) as f64) };
    let page = json!("<title>Just a moment...</title>");
    let (desk, machine) = (Desk::new(), Machine::with_folder(false));
    let folder = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Default, "/folder")]);
    machine.answer("oauth/usage?cedar_ember=1", 403, page.clone());
    assert_eq!(desk.ask(&machine, &folder, Access::REFRESH).outcome, blocked(900));

    let (desk, machine) = (Desk::new(), Machine::with_web("s", &["org"]));
    let web = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Web, "web-1")]);
    machine.answer(&usage_path("org"), 403, page);
    assert_eq!(desk.ask(&machine, &web, Access::REFRESH).outcome, blocked(120));
}

/// 한 로그인은 막히고 다른 로그인은 만료되면 10초마다 다시 묻던 적이 있다.
#[test]
fn a_blocked_login_beside_a_failing_one_is_not_asked_over_and_over() {
    for has_reading in [false, true] {
        let (desk, machine) = (Desk::new(), Machine::with_web("s", &["org"]));
        let logins = vec![login(LoginKind::Web, "web-1"), login(LoginKind::Default, "/gone")];
        let both = account(Service::Claude, owner("user", "org"), logins);
        if has_reading {
            desk.ask(&machine, &both, Access::REFRESH);
            desk.wait(1_800);
        }
        machine.answer_later(&usage_path("org"), 429, json!({}), Some("3600"));
        machine.take_requests();
        let asked = desk.watch(&machine, &both, 3_500);
        assert!(asked <= 6, "{asked}");
        assert!(machine.take_requests().len() <= 2);
    }
}

#[cfg(unix)]
#[test]
fn nothing_is_asked_when_the_record_cannot_be_written() {
    use std::os::unix::fs::PermissionsExt;
    let (desk, machine) = (Desk::new(), Machine::with_web("s", &["org"]));
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Web, "web-1")]);
    desk.ask(&machine, &account, Access::REFRESH);
    machine.take_requests();
    desk.wait(600);
    let folder = desk._directory.path();
    std::fs::set_permissions(folder, std::fs::Permissions::from_mode(0o500)).unwrap();
    assert_eq!(desk.ask(&machine, &account, Access::REFRESH).outcome, failed(Problem::Unavailable));
    std::fs::set_permissions(folder, std::fs::Permissions::from_mode(0o700)).unwrap();
    assert_eq!(machine.take_requests(), Vec::<String>::new());
}

#[test]
fn a_block_from_a_wrong_clock_does_not_last() {
    let (desk, machine) = (Desk::new(), Machine::with_web("s", &["org"]));
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Web, "web-1")]);
    desk.wait(31_536_000);
    machine.answer_later(&usage_path("org"), 429, json!({}), Some("60"));
    desk.ask(&machine, &account, Access::REFRESH);
    desk.clock.store(START, Ordering::SeqCst);
    machine.answer(&usage_path("org"), 200, usage(1.0));
    assert_eq!(desk.ask(&machine, &account, Access::REFRESH).outcome, Outcome::Fetched);
}

/// 허용은 확인 창을 띄운 앱에 주어지므로 창 없이는 다시 읽지 못할 수 있다.
#[test]
fn a_permitted_login_gives_its_usage() {
    let (desk, mut machine) = (Desk::new(), Machine::with_folder(false));
    machine.asks_permission = true;
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Default, "/folder")]);
    assert_eq!(desk.ask(&machine, &account, Access::REFRESH).outcome, failed(Problem::NeedsPermission));
    assert_eq!(used(&desk.ask(&machine, &account, Access::PERMIT)), Some(24.0));
}

/// 앱의 갱신을 명령줄의 `status`가 뒤로 미루던 적이 있다.
#[test]
fn asking_for_the_status_does_not_postpone_the_refresh_of_a_managed_login() {
    let (desk, machine) = (Desk::new(), Machine::with_folder(true));
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Managed, "/folder")]);
    desk.ask(&machine, &account, Access::STATUS);
    assert_eq!(desk.watch(&machine, &account, 20), 1);
    assert_eq!(machine.refreshes.load(Ordering::SeqCst), 1);
}

#[test]
fn a_blocked_organization_does_not_stop_another_in_the_same_login() {
    let (desk, machine) = (Desk::new(), Machine::with_web("s", &["one", "two"]));
    let of = |organization: &str| {
        account(Service::Claude, owner("user", organization), vec![login(LoginKind::Web, "web-1")])
    };
    machine.answer_later(&usage_path("one"), 429, json!({}), Some("60"));
    assert!(matches!(desk.ask(&machine, &of("one"), Access::REFRESH).outcome, Outcome::Blocked { .. }));
    assert_eq!(desk.ask(&machine, &of("two"), Access::REFRESH).outcome, Outcome::Fetched);
}

#[test]
fn a_managed_login_is_refreshed_only_when_asked_and_not_too_often() {
    let (desk, machine) = (Desk::new(), Machine::with_folder(true));
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Managed, "/folder")]);
    assert_eq!(desk.ask(&machine, &account, Access::STATUS).outcome, failed(Problem::RefreshRequired));
    assert_eq!(machine.refreshes.load(Ordering::SeqCst), 0);
    let answer = desk.ask(&machine, &account, Access::REFRESH);
    assert_eq!((answer.outcome, answer.record.problem), (Outcome::Fetched, None));
    assert_eq!(answer.record.reading.unwrap().plan.as_deref(), Some("claude_max"));

    let expired = AccessToken { value: "x".into(), is_expired: true, revision: "x".into() };
    machine.tokens.lock().unwrap().insert("/folder".into(), Ok(expired));
    desk.wait(599);
    assert_eq!(desk.ask(&machine, &account, Access::REFRESH).outcome, failed(Problem::RefreshRequired));
    assert_eq!(machine.refreshes.load(Ordering::SeqCst), 1);
    desk.wait(1);
    assert_eq!(desk.ask(&machine, &account, Access::REFRESH).outcome, Outcome::Fetched);
}

/// 끊긴 전환을 되돌리기 전에 토큰이 갱신되면 적어 둔 값으로 되돌릴 수 없다.
#[test]
fn a_login_of_an_unfinished_switch_is_not_refreshed() {
    let (desk, machine) = (Desk::new(), Machine::with_folder(true));
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Folder, "/folder")]);
    let record = |reference: &str| {
        let logins = vec![login(LoginKind::Folder, reference)];
        serde_json::to_string(&Swap::new(Service::Claude, logins, Vec::new())).unwrap()
    };
    for (unfinished, refreshes) in [(record("/folder"), 0), ("?".into(), 0), (record("/other"), 1)] {
        *machine.unfinished_switch.lock().unwrap() = Some(unfinished);
        desk.wait(600);
        desk.ask(&machine, &account, Access::REFRESH);
        assert_eq!(machine.refreshes.load(Ordering::SeqCst), refreshes);
    }
}

#[test]
fn an_expired_web_login_falls_back_to_the_other_login_of_the_account() {
    let (desk, machine) = (Desk::new(), Machine::with_folder(false));
    machine.sessions.lock().unwrap().insert("web-1".into(), vec!["s".to_owned()]);
    machine.answer("account", 401, json!({}));
    let logins = vec![login(LoginKind::Default, "/folder"), login(LoginKind::Web, "web-1")];
    let both = account(Service::Claude, owner("user", "org"), logins);
    assert_eq!(desk.ask(&machine, &both, Access::REFRESH).outcome, Outcome::Fetched);
    assert_eq!(machine.take_requests()[..2], ["account", "account"]);

    desk.wait(20);
    let web_only = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Web, "web-1")]);
    let answer = desk.ask(&machine, &web_only, Access::REFRESH);
    assert_eq!((answer.outcome, used(&answer)), (failed(Problem::LoginExpired), Some(24.0)));
}

#[test]
fn a_refused_usage_request_does_not_end_a_living_session() {
    let (desk, machine) = (Desk::new(), Machine::with_web("s", &["org"]));
    machine.answer(&usage_path("org"), 401, json!({}));
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Web, "web-1")]);
    assert_eq!(desk.ask(&machine, &account, Access::REFRESH).outcome, failed(Problem::Unavailable));
}

#[test]
fn another_owner_never_fills_this_account() {
    let (desk, machine) = (Desk::new(), Machine::with_folder(false));
    let other = account(Service::Claude, owner("someone", "org"), vec![login(LoginKind::Default, "/folder")]);
    let answer = desk.ask(&machine, &other, Access::REFRESH);
    assert_eq!((answer.outcome, used(&answer)), (failed(Problem::AccountChanged), None));
    assert_eq!(machine.take_requests(), ["oauth/profile"]);
}

#[test]
fn a_login_replaced_while_reading_is_not_recorded() {
    let (desk, machine) = (Desk::new(), Machine::with_web("s", &["org"]));
    machine.sessions.lock().unwrap().insert("web-1".into(), vec!["s".to_owned(), "other".to_owned()]);
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Web, "web-1")]);
    let answer = desk.ask(&machine, &account, Access::REFRESH);
    assert_eq!((answer.outcome, used(&answer)), (failed(Problem::AccountChanged), None));
}

#[test]
fn reset_credits_are_asked_once_an_hour_and_then_remembered() {
    let (desk, machine) = (Desk::new(), Machine::with_folder(false));
    let credits = "oauth/usage?cedar_ember=1&skip_spend=1";
    machine.answer(credits, 200, json!({"cedar_ember": {"eligible": true, "grants": [{"id": "a", "resets_left": 2}]}}));
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Default, "/folder")]);
    let count = |answer: Answer| answer.record.reading.unwrap().reset_credits.map(|credits| credits.count);
    assert_eq!(count(desk.ask(&machine, &account, Access::REFRESH)), Some(2));
    desk.wait(3_599);
    machine.take_requests();
    assert_eq!(count(desk.ask(&machine, &account, Access::REFRESH)), Some(2));
    assert!(!machine.take_requests().contains(&credits.to_owned()));
    desk.wait(1);
    desk.wait(10);
    desk.ask(&machine, &account, Access::REFRESH);
    assert!(machine.take_requests().contains(&credits.to_owned()));
}

#[test]
fn usage_is_read_without_the_optional_query_when_it_is_refused() {
    let (desk, machine) = (Desk::new(), Machine::with_folder(false));
    machine.answer("oauth/usage?cedar_ember=1", 400, json!({}));
    machine.answer("oauth/usage", 200, usage(12.0));
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Default, "/folder")]);
    assert_eq!(used(&desk.ask(&machine, &account, Access::REFRESH)), Some(12.0));
    assert_eq!(machine.take_requests().len(), 3);
}

#[test]
fn two_readers_of_one_login_send_one_request() {
    let (desk, mut machine) = (Desk::new(), Machine::with_web("s", &["org"]));
    machine.delay = Duration::from_millis(100);
    let account = account(Service::Claude, owner("user", "org"), vec![login(LoginKind::Web, "web-1")]);
    let mut outcomes: Vec<String> = std::thread::scope(|scope| {
        let threads: Vec<_> = (0..3)
            .map(|_| scope.spawn(|| format!("{:?}", desk.ask(&machine, &account, Access::REFRESH).outcome)))
            .collect();
        threads.into_iter().map(|thread| thread.join().unwrap()).collect()
    });
    outcomes.sort();
    assert_eq!(outcomes, ["Fetched", "Recent", "Recent"]);
    assert_eq!(machine.take_requests().len(), 2);
}

#[test]
fn many_accounts_are_asked_two_at_a_time() {
    let (desk, mut machine) = (Desk::new(), Machine::with_web("s", &["org"]));
    machine.delay = Duration::from_millis(20);
    for number in 0..5 {
        machine.sessions.lock().unwrap().insert(format!("many-{number}"), vec!["s".into()]);
    }
    let answers: Vec<Outcome> = std::thread::scope(|scope| {
        let threads: Vec<_> = (0..5)
            .map(|number| {
                let (desk, machine) = (&desk, &machine);
                scope.spawn(move || {
                    let logins = vec![login(LoginKind::Web, &format!("many-{number}"))];
                    let account =
                        Account { id: number.to_string(), ..account(Service::Claude, owner("user", "org"), logins) };
                    desk.ask(machine, &account, Access::REFRESH).outcome
                })
            })
            .collect();
        threads.into_iter().map(|thread| thread.join().unwrap()).collect()
    });
    assert_eq!(answers, [Outcome::Fetched; 5]);
    assert_eq!(machine.most_at_once.load(Ordering::SeqCst), 2);
}

#[test]
fn a_token_tells_its_owner() {
    let machine = Machine::default();
    assert_eq!(token_owner(&machine, "t"), Err(Problem::Unavailable), "인터넷이 끊김");
    let profile =
        json!({"account": {"uuid": "user", "email": "a@example.com"}, "organization": {"uuid": "org", "name": "ORG"}});
    for (status, body, expected) in [
        (401, json!({}), Err(Problem::LoginExpired)),
        (403, json!({"error": {"message": "Invalid authorization"}}), Err(Problem::LoginExpired)),
        (403, json!({}), Err(Problem::Unavailable)),
        (200, json!({"account": {"uuid": "user"}}), Err(Problem::Unavailable)),
        (
            200,
            profile,
            Ok(Owner {
                email: Some("a@example.com".into()),
                organization_name: Some("ORG".into()),
                ..owner("user", "org")
            }),
        ),
    ] {
        machine.answer("oauth/profile", status, body);
        assert_eq!(token_owner(&machine, "t"), expected, "{status}");
    }
}

fn antigravity() -> Account {
    account(Service::Antigravity, Owner::default(), vec![login(LoginKind::Default, "agy")])
}

fn report(fraction: f64) -> String {
    json!({"status": "SUCCESS", "command": {"name": "usage", "data": {"groups": [
        {"name": "Gemini", "buckets": [{"id": "w", "window": "weekly", "remaining_fraction": fraction}]}]}}})
    .to_string()
}

#[test]
fn a_failed_antigravity_report_keeps_the_last_reading() {
    let (desk, machine) = (Desk::new(), Machine::default());
    assert_eq!(desk.ask(&machine, &antigravity(), Access::STATUS).outcome, failed(Problem::ExecutableNotFound));
    desk.wait(20);
    *machine.installation.lock().unwrap() = Some("v1".into());
    machine.reports.lock().unwrap().push(report(0.75));
    assert_eq!(used(&desk.ask(&machine, &antigravity(), Access::REFRESH)), Some(25.0));

    desk.wait(20);
    machine.reports.lock().unwrap().push(json!({"status": "ERROR"}).to_string());
    let answer = desk.ask(&machine, &antigravity(), Access::REFRESH);
    assert_eq!((answer.outcome, used(&answer)), (failed(Problem::ReportFailed), Some(25.0)));
    assert_eq!(answer.record.failures, 1);
    assert_eq!(machine.take_requests(), ["agy --version", "agy -p", "agy -p"]);
}

#[test]
fn an_antigravity_that_did_not_say_its_version_is_asked_again() {
    let (desk, machine) = (Desk::new(), Machine::default());
    *machine.installation.lock().unwrap() = Some("v1".into());
    machine.reports.lock().unwrap().push(report(0.75));
    machine.has_no_version.store(true, Ordering::SeqCst);
    assert_eq!(desk.ask(&machine, &antigravity(), Access::REFRESH).outcome, failed(Problem::Unavailable));
    assert_eq!(machine.take_requests(), ["agy --version"]);
    desk.wait(20);
    machine.has_no_version.store(false, Ordering::SeqCst);
    assert_eq!(used(&desk.ask(&machine, &antigravity(), Access::REFRESH)), Some(25.0));
}

#[test]
fn an_antigravity_that_ran_the_model_is_not_called_until_it_is_replaced() {
    let (desk, machine) = (Desk::new(), Machine::default());
    *machine.installation.lock().unwrap() = Some("v1".into());
    machine.reports.lock().unwrap().push(json!({"status": "SUCCESS", "num_turns": 1}).to_string());
    assert_eq!(desk.ask(&machine, &antigravity(), Access::REFRESH).outcome, failed(Problem::ReportDisabled));
    machine.take_requests();
    desk.wait(3_600);
    assert_eq!(desk.ask(&machine, &antigravity(), Access::REFRESH).outcome, failed(Problem::ReportDisabled));
    assert_eq!(machine.take_requests(), Vec::<String>::new());

    desk.wait(20);
    *machine.installation.lock().unwrap() = Some("v2".into());
    machine.reports.lock().unwrap().push(report(1.0));
    assert_eq!(used(&desk.ask(&machine, &antigravity(), Access::REFRESH)), Some(0.0));
}

mod codex {
    use super::*;

    /// 준비한 답을 차례로 돌려주는 app-server
    fn server(answers: &[Value]) -> Machine {
        let tests = std::env::current_exe().unwrap();
        let path = tests.ancestors().nth(2).unwrap().join("examples").join("stand_in");
        let command = Program {
            path: path.with_extension(std::env::consts::EXE_EXTENSION),
            environment: [("ANSWERS".into(), json!(answers).to_string())].into(),
        };
        Machine { codex: Some(command), ..Machine::default() }
    }

    fn email(email: &str) -> Value {
        json!({"result": {"account": {"type": "chatgpt", "email": email}}})
    }

    fn limits() -> Value {
        json!({"result": {"accountId": "team", "rateLimits": {
            "planType": "plus", "primary": {"usedPercent": 42, "windowDurationMins": 300}}}})
    }

    fn codex_account() -> Account {
        account(Service::Codex, owner("a@example.com", "team"), vec![login(LoginKind::Default, "/codex")])
    }

    fn ask(answers: &[Value]) -> Answer {
        Desk::new().ask(&server(answers), &codex_account(), Access::REFRESH)
    }

    #[test]
    fn usage_comes_from_the_official_server() {
        let answer = ask(&[email("A@example.com"), limits(), email("a@example.com")]);
        assert_eq!((answer.outcome, used(&answer)), (Outcome::Fetched, Some(42.0)));
        assert_eq!(answer.account.id, "codex:a@example.com|team");
        assert_eq!(answer.record.reading.unwrap().plan.as_deref(), Some("plus"));
    }

    #[test]
    fn another_login_is_never_mixed_in() {
        for answers in [
            [email("a@example.com"), limits(), email("b@example.com")],
            [email("b@example.com"), limits(), email("b@example.com")],
        ] {
            assert_eq!(ask(&answers).outcome, failed(Problem::AccountChanged));
        }
    }

    #[test]
    fn a_signed_out_server_is_told_apart_from_other_failures() {
        let signed_out = json!({"error": {"message": "Not logged in"}});
        assert_eq!(ask(&[signed_out]).outcome, failed(Problem::LoginExpired));
        assert_eq!(ask(&[json!({"error": {"message": "busy"}})]).outcome, failed(Problem::Unavailable));
        let limited = "failed to fetch codex rate limits: GET https://example.com failed: 429 Too Many Requests; body=";
        let outcome = ask(&[email("a@example.com"), json!({"error": {"message": limited}})]).outcome;
        assert_eq!(outcome, Outcome::Blocked { until: UnixTime((START + 120) as f64) });
        assert_eq!(ask(&[]).outcome, failed(Problem::Unavailable));
    }
}

/// AGY는 물을 때마다 CLI를 실행하므로 화면을 여닫는 것만으로 되풀이하지 않는다.
#[test]
fn opening_the_screen_does_not_repeat_a_failure_that_login_cannot_solve() {
    let (desk, machine) = (Desk::new(), Machine::default());
    *machine.installation.lock().unwrap() = Some("agy-1".into());
    assert_eq!(desk.ask(&machine, &antigravity(), Access::STATUS).outcome, failed(Problem::Unavailable));
    machine.take_requests();
    desk.wait(60);
    assert_eq!(desk.ask(&machine, &antigravity(), Access::STATUS).outcome, Outcome::Recent);
    assert!(machine.take_requests().is_empty());

    assert_eq!(desk.ask(&machine, &antigravity(), Access::REFRESH).outcome, failed(Problem::Unavailable));
    desk.wait(121);
    assert_eq!(desk.ask(&machine, &antigravity(), Access::STATUS).outcome, failed(Problem::Unavailable));
}

fn organization_ids(result: Result<Vec<Owner>, Refusal>) -> Vec<String> {
    result.unwrap().into_iter().filter_map(|owner| owner.organization_id).collect()
}

#[test]
fn a_web_session_tells_its_owner_and_organizations() {
    let machine = Machine::with_web("s", &["personal", "team"]);
    assert_eq!(organizations(&machine, "s", None).unwrap()[0].key(), owner("user", "personal").key());
    machine.answer(
        "account",
        200,
        json!({"uuid": "user", "email_address": "a@example.com", "memberships": [
            {"organization": {"uuid": "personal", "name": "a@example.com's Organization"}},
            {"organization": {"uuid": "team", "name": "TEAM", "capabilities": ["raven"]}},
            {"organization": {"uuid": "team", "name": "TEAM", "capabilities": ["raven"]}}]}),
    );
    assert_eq!(organization_ids(organizations(&machine, "s", None)), ["team", "personal"]);
}

#[test]
fn missing_organizations_are_asked_separately() {
    let machine = Machine::default();
    machine.answer("account", 200, json!({"email_address": "A@example.com", "memberships": [{"organization": {}}]}));
    machine.answer("organizations", 200, json!([{"uuid": "org", "name": "ORG"}]));
    let known = Owner { email: Some("a@example.com".into()), ..owner("user", "org") };
    assert_eq!(organizations(&machine, "s", Some(&known)).unwrap()[0].key(), known.key());
    let refused = |known: Option<&Owner>| organizations(&machine, "s", known).unwrap_err().reason;
    assert_eq!(refused(None), Reason::Unreadable, "주인을 모르는 세션은 연결하지 않음");
    machine.answer("account", 200, json!({"uuid": "other", "email_address": "b@example.com"}));
    assert_eq!(refused(Some(&known)), Reason::AccountChanged);
}

#[test]
fn a_refused_web_session_says_what_to_do() {
    let machine = Machine::default();
    let refused = || organizations(&machine, "s", None).unwrap_err().reason;
    assert_eq!(refused(), Reason::Offline);
    for (status, body, reason) in [
        (401, json!({}), Reason::Expired),
        (403, json!({"error": {"message": "Invalid authorization"}}), Reason::Expired),
        (403, json!("<title>Just a moment...</title>"), Reason::Limited),
        (403, json!({}), Reason::Forbidden),
        (429, json!({}), Reason::Limited),
        (500, json!({}), Reason::Unreadable),
        (200, json!("<html>"), Reason::Unreadable),
    ] {
        machine.answer("account", status, body);
        assert_eq!(refused(), reason, "{status}");
    }
}
