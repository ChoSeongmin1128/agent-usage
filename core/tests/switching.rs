//! 가짜 로그인 두 벌로 맞바꾸기, 끊긴 전환 되돌리기, 바꾸면 안 되는 때를 확인한다.

use agentusage_core::account::{Account, Login, LoginKind, Owner};
use agentusage_core::accounts::Found;
use agentusage_core::fetch::Access;
use agentusage_core::host::*;
use agentusage_core::ledger::Ledger;
use agentusage_core::prompts::Prompt;
use agentusage_core::query::{Outcome, Query};
use agentusage_core::reading::Service;
use agentusage_core::swap::Store;
use agentusage_core::switching::{ClaudePlace, Exchange, Recovery, SwitchError, Switcher, plan};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::time::Duration;

type Event = Box<dyn Fn(usize) + Send + Sync>;

/// 로그인 두 벌이 있는 기기. `main`이 기본 로그인이고 `other`가 다른 폴더의 로그인이다.
struct Machine {
    directory: tempfile::TempDir,
    service: Service,
    /// 토큰마다 서버가 알려 줄 주인
    owners: Mutex<BTreeMap<String, Owner>>,
    renewed: Mutex<BTreeMap<String, Value>>,
    /// 키체인에 든 로그인. 여기에 없는 로그인은 파일에 있다.
    secrets: Mutex<BTreeMap<String, String>>,
    /// 이 글이 든 값은 키체인에 쓰지 못한다.
    refused: Mutex<Option<String>>,
    record: Mutex<Option<String>>,
    /// 기록할 때마다의 기록과 그때의 로그인
    history: Mutex<Vec<(Option<String>, Value)>>,
    programs: Mutex<RunningPrograms>,
    /// 기록을 처음 쓴 뒤에 일어나는 일
    after_first_save: Mutex<Option<Box<dyn FnOnce() + Send>>>,
    can_end_programs: bool,
    is_closing: AtomicBool,
    asked: AtomicUsize,
    /// 서버에 주인을 묻는 사이에 일어나는 일
    while_asking: Option<Event>,
}

impl Host for Machine {
    fn accounts(&self) -> Vec<Account> {
        unreachable!()
    }
    fn http(&self, request: &HttpRequest) -> Option<HttpResponse> {
        let count = self.asked.fetch_add(1, Ordering::SeqCst) + 1;
        if let Some(event) = &self.while_asking {
            event(count);
        }
        assert!(request.url.ends_with("/oauth/profile"));
        let token = request.headers.iter().find(|(name, _)| name == "Authorization")?.1.strip_prefix("Bearer ")?;
        let owner = self.owners.lock().unwrap().get(token)?.clone();
        let body = json!({"account": {"uuid": owner.account_id, "email": owner.email},
                          "organization": {"uuid": owner.organization_id}});
        Some(HttpResponse { status: 200, retry_after: None, body: body.to_string() })
    }
    fn claude_token(&self, _: &Login, _: bool) -> Result<AccessToken, Problem> {
        unreachable!()
    }
    fn refresh_claude_login(&self, login: &Login) -> Result<(), Problem> {
        let name = Path::new(&login.reference).file_name().unwrap().to_str().unwrap();
        let renewed = self.renewed.lock().unwrap().remove(name).ok_or(Problem::LoginExpired)?;
        fs::write(self.credential(name), renewed.to_string()).unwrap();
        Ok(())
    }
    fn claude_session(&self, _: &Login) -> Result<String, Problem> {
        unreachable!()
    }
    fn claude_version(&self) -> Option<String> {
        unreachable!()
    }
    fn codex_command(&self) -> Result<Program, Problem> {
        let tests = std::env::current_exe().unwrap();
        let path = tests.ancestors().nth(2).unwrap().join("examples").join("stand_in");
        let path = path.with_extension(std::env::consts::EXE_EXTENSION);
        Ok(Program { path, environment: BTreeMap::new() })
    }
    fn antigravity_installation(&self) -> Result<String, Problem> {
        unreachable!()
    }
    fn run_antigravity(&self, _: &[String], _: Duration) -> Result<String, Problem> {
        unreachable!()
    }
    fn switch_record(&self) -> Result<Option<String>, Problem> {
        Ok(self.record.lock().unwrap().clone())
    }
    fn save_switch_record(&self, text: Option<&str>) -> Result<(), Problem> {
        if self.service == Service::Claude && text.is_some() {
            let is_locked = |name: &&str| self.profile(name).with_added_extension("lock").is_dir();
            assert!(NAMES.iter().all(is_locked), "Claude Code의 잠금을 잡고 쓴다");
        }
        let text = text.map(str::to_owned);
        self.history.lock().unwrap().push((text.clone(), self.everything()));
        *self.record.lock().unwrap() = text;
        if let Some(event) = self.after_first_save.lock().unwrap().take() {
            event();
        }
        Ok(())
    }
    fn claude_place(&self, login: &Login) -> Result<ClaudePlace, Problem> {
        let folder = PathBuf::from(&login.reference);
        let name = folder.file_name().unwrap().to_str().unwrap().to_owned();
        let credential = if self.secrets.lock().unwrap().contains_key(&name) {
            Store::Secret { service: name.clone(), account: "me".into() }
        } else {
            Store::File { path: self.credential(&name) }
        };
        Ok(ClaudePlace { folder, profile: self.profile(&name), credential })
    }
    fn read_secret(&self, service: &str, account: &str) -> Result<Option<String>, Problem> {
        assert_eq!(account, "me");
        Ok(self.secrets.lock().unwrap().get(service).cloned())
    }
    fn write_secret(&self, service: &str, _: &str, value: &str) -> Result<(), Problem> {
        if self.refused.lock().unwrap().as_ref().is_some_and(|refused| value.contains(refused)) {
            return Err(Problem::Unavailable);
        }
        self.secrets.lock().unwrap().insert(service.into(), value.into());
        Ok(())
    }
    fn codex_programs(&self) -> RunningPrograms {
        self.programs.lock().unwrap().clone()
    }
    fn end_codex_programs(&self, ids: &[String]) -> bool {
        if self.can_end_programs {
            self.programs.lock().unwrap().ids.retain(|id| !ids.contains(id));
        }
        self.can_end_programs
    }
}

const NAMES: [&str; 2] = ["main", "other"];

impl Machine {
    fn empty(service: Service) -> Self {
        let directory = tempfile::tempdir().unwrap();
        for name in NAMES {
            fs::create_dir(directory.path().join(name)).unwrap();
        }
        Self {
            directory,
            service,
            owners: Mutex::default(),
            renewed: Mutex::default(),
            secrets: Mutex::default(),
            refused: Mutex::default(),
            record: Mutex::default(),
            history: Mutex::default(),
            programs: Mutex::default(),
            after_first_save: Mutex::default(),
            can_end_programs: false,
            is_closing: AtomicBool::new(false),
            asked: AtomicUsize::new(0),
            while_asking: None,
        }
    }

    fn claude() -> Self {
        let machine = Self::empty(Service::Claude);
        for name in NAMES {
            let mut login = claude_login(name);
            login["mcpOAuth"] = mcp_logins(name);
            fs::write(machine.credential(name), login.to_string()).unwrap();
            let profile = json!({"theme": "dark", "oauthAccount": account(name), "numStartups": 3, "big": 1e300});
            fs::write(machine.profile(name), profile.to_string()).unwrap();
            machine.owners.lock().unwrap().insert(format!("token-{name}"), owner(name));
        }
        machine
    }

    fn codex() -> Self {
        let machine = Self::empty(Service::Codex);
        for name in NAMES {
            fs::write(machine.credential(name), codex_login(name, "first").to_string()).unwrap();
        }
        machine
    }

    fn folder(&self, name: &str) -> PathBuf {
        self.directory.path().join(name)
    }
    fn credential(&self, name: &str) -> PathBuf {
        self.folder(name).join(if self.service == Service::Claude { ".credentials.json" } else { "auth.json" })
    }
    /// 기본 로그인만 계정 정보를 폴더 밖에 둔다.
    fn profile(&self, name: &str) -> PathBuf {
        if name == "main" { self.folder(".claude.json") } else { self.folder(name).join(".claude.json") }
    }

    fn login_in(&self, name: &str) -> Value {
        let secret = self.secrets.lock().unwrap().get(name).cloned();
        let text = secret.unwrap_or_else(|| fs::read_to_string(self.credential(name)).unwrap());
        serde_json::from_str(&text).unwrap()
    }
    fn profile_of(&self, name: &str) -> Value {
        serde_json::from_str(&fs::read_to_string(self.profile(name)).unwrap()).unwrap()
    }
    fn everything(&self) -> Value {
        let is_claude = self.service == Service::Claude;
        let state = |name| json!([self.login_in(name), if is_claude { self.profile_of(name) } else { Value::Null }]);
        json!({"main": state("main"), "other": state("other")})
    }
    /// 그때의 로그인으로 되돌려 놓는다. 전환하다가 전원이 꺼진 것을 흉내 낸다.
    fn restore(&self, record: Option<String>, state: &Value) {
        for name in NAMES {
            if self.secrets.lock().unwrap().contains_key(name) {
                self.secrets.lock().unwrap().insert(name.into(), state[name][0].to_string());
            } else {
                fs::write(self.credential(name), state[name][0].to_string()).unwrap();
            }
            if self.service == Service::Claude {
                fs::write(self.profile(name), state[name][1].to_string()).unwrap();
            }
        }
        *self.record.lock().unwrap() = record;
    }

    fn exchange(&self) -> Exchange {
        let found = |name: &str, kind| Found {
            login: Login { kind, reference: self.folder(name).to_str().unwrap().into() },
            owner: owner(name),
        };
        let (current, chosen) = (found("main", LoginKind::Default), found("other", LoginKind::Folder));
        Exchange { service: self.service, current, chosen }
    }
    fn ledger(&self) -> Ledger {
        Ledger::new(self.directory.path().join("usage"))
    }
    fn with<T>(&self, work: impl FnOnce(Switcher) -> T) -> T {
        let (ledger, timeout) = (self.ledger(), Duration::from_millis(200));
        work(Switcher { host: self, ledger: &ledger, is_closing: &self.is_closing, timeout })
    }
    fn switch(&self) -> Result<(), SwitchError> {
        self.switch_ending(&[])
    }
    fn switch_ending(&self, programs: &[&str]) -> Result<(), SwitchError> {
        let programs: Vec<_> = programs.iter().map(|id| id.to_string()).collect();
        self.with(|switcher| switcher.switch(&self.exchange(), &programs))
    }
    fn recovers(&self) -> bool {
        self.with(|switcher| switcher.recover()) == Recovery::Settled && self.record.lock().unwrap().is_none()
    }
    #[track_caller]
    fn prompt(&self) -> Prompt {
        match self.with(|switcher| switcher.recover()) {
            Recovery::Stuck { prompt } => prompt,
            other => panic!("{other:?}"),
        }
    }
    fn discards(&self) -> bool {
        self.with(|switcher| switcher.discard())
    }
    #[track_caller]
    fn check_refusal(&self, error: SwitchError) {
        let before = self.everything();
        assert_eq!(self.switch(), Err(error));
        assert_eq!(self.everything(), before);
        assert_eq!(*self.record.lock().unwrap(), None);
    }
    #[track_caller]
    fn check_switched(&self, before: &Value) {
        let after = self.everything();
        if self.service == Service::Codex {
            assert_eq!((&after["main"][0], &after["other"][0]), (&before["other"][0], &before["main"][0]));
        } else {
            let login = |state: &Value, name: &str| state[name][0]["claudeAiOauth"].clone();
            assert_eq!(login(&after, "main"), login(before, "other"));
            assert_eq!(login(&after, "other"), login(before, "main"));
            for name in NAMES {
                assert_eq!(after[name][0]["mcpOAuth"], before[name][0]["mcpOAuth"], "MCP 로그인은 그 폴더에 둔다");
            }
            assert_eq!(after["main"][1]["oauthAccount"], before["other"][1]["oauthAccount"]);
            assert_eq!(after["other"][1]["oauthAccount"], before["main"][1]["oauthAccount"]);
        }
        assert_eq!(*self.record.lock().unwrap(), None);
    }
}

fn owner(name: &str) -> Owner {
    let some = |text: String| Some(text);
    let email = some(format!("{name}@example.com"));
    let account_id = some(format!("user-{name}"));
    Owner { account_id, organization_id: some(format!("org-{name}")), email, organization_name: None }
}

fn account(name: &str) -> Value {
    json!({"accountUuid": format!("user-{name}"), "organizationUuid": format!("org-{name}"),
           "emailAddress": format!("{name}@example.com"), "displayName": name})
}

fn claude_login(name: &str) -> Value {
    json!({"claudeAiOauth": {"accessToken": format!("token-{name}"), "refreshToken": format!("refresh-{name}"),
                             "expiresAt": 4_102_444_800_000_i64}})
}

/// 그 폴더에서 쓰는 MCP 서버의 로그인
fn mcp_logins(folder: &str) -> Value {
    json!({"tracker": {"accessToken": format!("tracker-{folder}")}})
}

fn codex_login(name: &str, token: &str) -> Value {
    json!({"email": format!("{name}@example.com"), "workspace": format!("org-{name}"), "token": token})
}

#[test]
fn the_two_claude_logins_change_places_and_other_settings_stay() {
    let machine = Machine::claude();
    let before = machine.everything();
    assert_eq!(machine.switch(), Ok(()));
    machine.check_switched(&before);
    assert_eq!(machine.asked.load(Ordering::SeqCst), 2);

    let text = fs::read_to_string(machine.profile("main")).unwrap();
    let keys: Vec<_> = serde_json::from_str::<serde_json::Map<String, Value>>(&text).unwrap().into_iter().collect();
    let names: Vec<_> = keys.iter().map(|(name, _)| name.as_str()).collect();
    assert_eq!(names, ["theme", "oauthAccount", "numStartups", "big"], "Claude Code가 적은 순서를 지킨다");
    let left: Vec<_> = [machine.directory.path().to_owned(), machine.folder("main"), machine.folder("other")]
        .iter()
        .flat_map(|folder| fs::read_dir(folder).unwrap())
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .filter(|name| name.contains("lock") || name.contains("agentusage"))
        .collect();
    assert_eq!(left, Vec::<String>::new());
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        for path in NAMES.iter().flat_map(|name| [machine.credential(name), machine.profile(name)]) {
            assert_eq!(fs::metadata(path).unwrap().permissions().mode() & 0o777, 0o600);
        }
    }

    // 다시 바꾸면 처음과 같다.
    let mut back = machine.exchange();
    (back.current.owner, back.chosen.owner) = (owner("other"), owner("main"));
    assert_eq!(machine.with(|switcher| switcher.switch(&back, &[])), Ok(()));
    assert_eq!(machine.everything(), before);
}

#[cfg(unix)]
#[test]
fn linked_files_stay_linked() {
    let machine = Machine::claude();
    let before = machine.everything();
    let links = [machine.credential("main"), machine.profile("main")];
    let targets = ["credentials.json", "claude.json"].map(|name| machine.directory.path().join(name));
    for (link, target) in links.iter().zip(&targets) {
        fs::rename(link, target).unwrap();
        std::os::unix::fs::symlink(target, link).unwrap();
    }
    assert_eq!(machine.switch(), Ok(()));
    machine.check_switched(&before);
    for (link, target) in links.iter().zip(&targets) {
        assert_eq!(&fs::read_link(link).unwrap(), target);
    }
}

#[test]
fn a_keychain_login_stays_in_the_keychain() {
    let machine = Machine::claude();
    let login = machine.login_in("main").to_string();
    machine.secrets.lock().unwrap().insert("main".into(), login);
    fs::write(machine.credential("main"), "old").unwrap();
    let before = machine.everything();
    assert_eq!(machine.switch(), Ok(()));
    machine.check_switched(&before);
    assert_eq!(fs::read_to_string(machine.credential("main")).unwrap(), "old");
    assert_eq!(machine.secrets.lock().unwrap().len(), 1);
}

#[test]
fn nothing_changes_unless_the_server_confirms_both_owners() {
    for name in NAMES {
        let machine = Machine::claude();
        let token = format!("token-{name}");
        machine.owners.lock().unwrap().insert(token.clone(), Owner { account_id: Some("x".into()), ..owner(name) });
        machine.check_refusal(SwitchError::OwnerMismatch);
        machine.owners.lock().unwrap().remove(&token);
        machine.check_refusal(SwitchError::OwnerUnverified);

        // 토큰은 맞는데 폴더에 적힌 계정이 다르다.
        let machine = Machine::claude();
        fs::write(machine.profile(name), json!({"oauthAccount": account("someone")}).to_string()).unwrap();
        machine.check_refusal(SwitchError::OwnerMismatch);
        fs::write(machine.profile(name), "{}").unwrap();
        machine.check_refusal(SwitchError::OwnerUnverified);
        fs::remove_file(machine.profile(name)).unwrap();
        assert_eq!(machine.switch(), Err(SwitchError::Unavailable));
        assert_eq!(machine.login_in(name)["claudeAiOauth"], claude_login(name)["claudeAiOauth"]);
    }
}

#[test]
fn an_expired_login_is_renewed_by_claude_code_first() {
    let machine = Machine::claude();
    let mut expired = claude_login("other");
    expired["claudeAiOauth"]["expiresAt"] = json!(1_000_000_000_000_i64);
    fs::write(machine.credential("other"), expired.to_string()).unwrap();
    machine.check_refusal(SwitchError::LoginExpired);
    machine.renewed.lock().unwrap().insert("other".into(), claude_login("other"));
    assert_eq!(machine.switch(), Ok(()));
    assert_eq!(machine.login_in("main")["claudeAiOauth"], claude_login("other")["claudeAiOauth"]);
}

#[test]
fn a_token_renewed_while_it_is_checked_stops_the_switch() {
    for name in NAMES {
        let mut machine = Machine::claude();
        let file = machine.credential(name);
        machine.while_asking = Some(Box::new(move |count| {
            if count == 2 {
                fs::write(&file, claude_login("renewed").to_string()).unwrap();
            }
        }));
        assert_eq!(machine.switch(), Err(SwitchError::Busy), "{name}");
        assert_eq!(machine.login_in(name), claude_login("renewed"));
        assert_eq!(machine.profile_of(name)["oauthAccount"], account(name));
        assert_eq!(*machine.record.lock().unwrap(), None);
    }
}

/// Claude Code는 로그인과 상관없는 설정을 `.claude.json`에 수시로 쓴다. 그 때문에 되돌리지 못하던 적이 있다.
#[test]
fn settings_written_during_the_switch_are_kept() {
    let mut machine = Machine::claude();
    let file = machine.profile("main");
    machine.while_asking = Some(Box::new(move |_| {
        let mut profile: Value = serde_json::from_str(&fs::read_to_string(&file).unwrap()).unwrap();
        profile["numStartups"] = json!(7);
        profile["oauthAccount"]["displayName"] = json!("new name");
        fs::write(&file, profile.to_string()).unwrap();
    }));
    assert_eq!(machine.switch(), Ok(()));
    assert_eq!(machine.profile_of("main")["numStartups"], json!(7));
    assert_eq!(machine.profile_of("other")["oauthAccount"]["displayName"], json!("new name"));
}

#[test]
fn a_switch_cut_off_at_any_moment_is_undone() {
    for machine in [Machine::claude(), Machine::codex()] {
        let before = machine.everything();
        assert_eq!(machine.switch(), Ok(()));
        let after = machine.everything();
        let history = std::mem::take(&mut *machine.history.lock().unwrap());
        let parts = if machine.service == Service::Claude { 4 } else { 2 };
        assert_eq!(history.len(), 1 + parts * 2 + 1);
        for (index, (record, state)) in history.iter().enumerate().take(history.len() - 1) {
            // 기록한 뒤 쓰지 못하고 끊긴 때와, 쓰고 나서 다음 기록 전에 끊긴 때
            for state in [state, &history[index + 1].1] {
                machine.restore(record.clone(), state);
                assert!(machine.recovers(), "{index}");
                let is_done = index == history.len() - 2;
                assert_eq!(machine.everything(), if is_done { after.clone() } else { before.clone() }, "{index}");
            }
        }
        assert!(machine.recovers(), "남은 기록이 없으면 할 일도 없다");
    }
}

#[test]
fn a_login_made_before_anything_moved_is_kept() {
    let machine = Machine::codex();
    assert_eq!(machine.switch(), Ok(()));
    let (record, before) = machine.history.lock().unwrap()[0].clone();
    machine.restore(record, &before);
    fs::write(machine.credential("main"), codex_login("new", "x").to_string()).unwrap();
    assert!(machine.recovers());
    assert_eq!(machine.login_in("main"), codex_login("new", "x"));
    assert_eq!(machine.login_in("other"), before["other"][0]);
}

#[test]
fn a_switch_that_cannot_be_undone_waits_for_the_user() {
    let machine = Machine::claude();
    let before = machine.everything();
    assert_eq!(machine.switch(), Ok(()));
    // 기본 로그인의 토큰만 바뀐 채로 끊겼고, 그 토큰이 갱신됐다.
    let (record, state) = machine.history.lock().unwrap()[2].clone();
    machine.restore(record.clone(), &state);
    fs::write(machine.credential("main"), claude_login("renewed").to_string()).unwrap();
    let stuck = machine.everything();
    let prompt = machine.prompt();
    assert_eq!(prompt.title, "Claude 터미널 로그인을 바꾸다가 멈췄습니다");
    assert_eq!((machine.everything(), machine.record.lock().unwrap().clone()), (stuck, record));
    assert_eq!(machine.switch(), Err(SwitchError::Unfinished), "되돌릴 로그인을 새 기록으로 덮지 않는다");

    assert!(machine.discards());
    machine.restore(None, &before);
    assert_eq!(machine.switch(), Ok(()));
}

#[test]
fn a_record_this_version_cannot_read_is_not_thrown_away() {
    let machine = Machine::claude();
    for text in ["?", r#"{"schemaVersion":1}"#] {
        *machine.record.lock().unwrap() = Some(text.into());
        let prompt = machine.prompt();
        assert_eq!(prompt.title, "터미널 로그인을 바꾸다가 멈췄습니다");
        assert_eq!(machine.switch(), Err(SwitchError::Unavailable));
        assert_eq!(machine.record.lock().unwrap().as_deref(), Some(text));
    }
    assert!(machine.discards() && machine.recovers());
}

#[test]
fn a_failed_write_is_undone_and_a_failed_undo_is_finished_later() {
    let machine = Machine::claude();
    machine.secrets.lock().unwrap().insert("other".into(), claude_login("other").to_string());
    let before = machine.everything();
    *machine.refused.lock().unwrap() = Some("token-main".into());
    machine.check_refusal(SwitchError::WriteFailed);

    // 다른 폴더의 계정 정보를 쓰지 못하고, 키체인에 넣은 로그인도 되돌리지 못한다.
    *machine.refused.lock().unwrap() = Some("token-other".into());
    let blocker = machine.folder("other").join(".claude.json.agentusage-new");
    fs::create_dir(&blocker).unwrap();
    assert_eq!(machine.switch(), Err(SwitchError::NotRestored));
    assert!(machine.record.lock().unwrap().is_some());
    fs::remove_dir(&blocker).unwrap();
    *machine.refused.lock().unwrap() = None;
    assert!(machine.recovers());
    assert_eq!(machine.everything(), before);
}

#[test]
fn logins_in_use_are_left_alone() {
    let machine = Machine::claude();
    let ledger = machine.ledger();
    let key = format!("claude|folder|{}", machine.folder("other").display());
    let asking = ledger.lock_login(&key, Duration::ZERO).unwrap();
    machine.check_refusal(SwitchError::Busy);
    drop(asking);
    machine.is_closing.store(true, Ordering::SeqCst);
    machine.check_refusal(SwitchError::Cancelled);
}

#[test]
fn the_same_login_in_both_places_is_not_switched() {
    let machine = Machine::codex();
    fs::write(machine.credential("other"), codex_login("main", "first").to_string()).unwrap();
    let mut exchange = machine.exchange();
    exchange.chosen.owner = owner("main");
    assert_eq!(machine.with(|switcher| switcher.switch(&exchange, &[])), Err(SwitchError::Unavailable));
    exchange.chosen.login.reference = exchange.current.login.reference.clone();
    assert_eq!(machine.with(|switcher| switcher.switch(&exchange, &[])), Err(SwitchError::Unavailable));
}

#[test]
fn codex_logins_change_places_after_the_app_server_confirms_them() {
    let machine = Machine::codex();
    let before = machine.everything();
    assert_eq!(machine.switch(), Ok(()));
    machine.check_switched(&before);

    let machine = Machine::codex();
    fs::write(machine.credential("other"), codex_login("someone", "first").to_string()).unwrap();
    machine.check_refusal(SwitchError::OwnerMismatch);
    fs::remove_file(machine.credential("main")).unwrap();
    assert_eq!(machine.switch(), Err(SwitchError::Unavailable));
}

#[test]
fn a_codex_token_renewed_by_the_check_is_the_one_that_moves() {
    let machine = Machine::codex();
    let mut expired = codex_login("other", "old");
    expired["renewed"] = codex_login("other", "new");
    fs::write(machine.credential("other"), expired.to_string()).unwrap();
    assert_eq!(machine.switch(), Ok(()));
    assert_eq!(machine.login_in("main"), codex_login("other", "new"));
}

#[test]
fn programs_using_the_codex_login_end_only_with_permission_and_only_if_the_switch_can_work() {
    let mut machine = Machine::codex();
    let texts = |texts: &[&str]| texts.iter().map(|text| text.to_string()).collect::<Vec<_>>();
    let programs =
        RunningPrograms { names: texts(&["ChatGPT 앱", "터미널의 codex 2개"]), ids: texts(&["app", "1", "2"]) };
    let prompt = plan(&machine, Service::Codex, "새 계정");
    assert_eq!((prompt.confirm.as_str(), prompt.programs), ("바꾸기", vec![]));
    *machine.programs.lock().unwrap() = programs.clone();
    let prompt = plan(&machine, Service::Codex, "새 계정");
    assert_eq!((prompt.confirm.as_str(), &prompt.programs), ("종료하고 바꾸기", &programs.ids));
    assert!(prompt.message.ends_with(" 실행 중인 프로그램(ChatGPT 앱, 터미널의 codex 2개)은 종료합니다."));
    assert_eq!(plan(&machine, Service::Claude, "새 계정").programs, Vec::<String>::new());

    machine.check_refusal(SwitchError::ProgramsStarted);
    let switch = |machine: &Machine| machine.switch_ending(&["app", "1", "2"]);
    assert_eq!(switch(&machine), Err(SwitchError::ProgramsNotEnded));
    machine.can_end_programs = true;
    let login = fs::read_to_string(machine.credential("other")).unwrap();
    fs::write(machine.credential("other"), codex_login("someone", "first").to_string()).unwrap();
    assert_eq!(switch(&machine), Err(SwitchError::OwnerMismatch));
    assert_eq!(*machine.programs.lock().unwrap(), programs);
    fs::write(machine.credential("other"), login).unwrap();

    // 확인받은 뒤에 켠 것이 있으면 아무것도 끝내지 않는다.
    assert_eq!(machine.switch_ending(&["app", "1"]), Err(SwitchError::ProgramsStarted));
    assert_eq!(*machine.programs.lock().unwrap(), programs);
    assert_eq!(switch(&machine), Ok(()));
    assert!(machine.programs.lock().unwrap().ids.is_empty());
}

/// 두 번째 전환이 거절되면 앱은 끊긴 전환이 있는지 본다. 그때 첫 전환이 기록을 쓰는 중일 수 있다.
#[test]
fn a_switch_that_finishes_while_recovery_waits_is_kept() {
    let machine = std::sync::Arc::new(Machine::claude());
    let before = machine.everything();
    let (started, starts) = std::sync::mpsc::channel();
    let recovering = std::thread::spawn({
        let machine = machine.clone();
        move || {
            starts.recv().unwrap();
            let ledger = machine.ledger();
            let timeout = Duration::from_secs(10);
            Switcher { host: &*machine, ledger: &ledger, is_closing: &machine.is_closing, timeout }.recover()
        }
    });
    *machine.after_first_save.lock().unwrap() = Some(Box::new(move || {
        started.send(()).unwrap();
        // 되돌리려는 쪽이 쓰다 만 기록을 읽고 잠금을 기다리게 한다.
        std::thread::sleep(Duration::from_millis(300));
    }));
    assert_eq!(machine.switch(), Ok(()));
    assert_eq!(recovering.join().unwrap(), Recovery::Settled);
    machine.check_switched(&before);
}

#[test]
fn an_account_changed_in_the_profile_after_the_check_stops_the_switch() {
    let mut machine = Machine::claude();
    let file = machine.profile("main");
    machine.while_asking = Some(Box::new(move |count| {
        if count == 2 {
            let mut profile: Value = serde_json::from_str(&fs::read_to_string(&file).unwrap()).unwrap();
            profile["oauthAccount"]["organizationUuid"] = json!("org-new");
            fs::write(&file, profile.to_string()).unwrap();
        }
    }));
    assert_eq!(machine.switch(), Err(SwitchError::Busy));
    assert_eq!(machine.profile_of("main")["oauthAccount"]["organizationUuid"], json!("org-new"));
    assert_eq!(machine.profile_of("other")["oauthAccount"], account("other"));
    assert_eq!(*machine.record.lock().unwrap(), None);
}

/// 강제로 끝난 앱은 잠금을 남긴다. 주인이 없다고 볼 수 있을 때까지는 되돌린 것도 물어볼 것도 아니다.
#[test]
fn a_lock_left_by_the_app_that_was_cut_off_is_waited_for() {
    let machine = Machine::claude();
    let before = machine.everything();
    assert_eq!(machine.switch(), Ok(()));
    let (record, state) = machine.history.lock().unwrap()[2].clone();
    machine.restore(record, &state);
    let left = machine.folder("main").join(".oauth_refresh.lock");
    fs::create_dir(&left).unwrap();
    assert_eq!(machine.with(|switcher| switcher.recover()), Recovery::Waiting);
    assert_eq!(machine.everything(), state);
    fs::remove_dir(&left).unwrap();
    assert!(machine.recovers());
    assert_eq!(machine.everything(), before);
}

/// app-server는 물을 때 토큰을 갱신할 수 있다. 반만 바뀐 로그인을 갱신하면 되돌릴 수 없다.
#[test]
fn codex_is_not_asked_while_its_switch_is_unfinished() {
    let machine = Machine::codex();
    let before = machine.everything();
    assert_eq!(machine.switch(), Ok(()));
    let (record, state) = machine.history.lock().unwrap()[2].clone();
    machine.restore(record, &state);
    // 물으면 갱신할 토큰이 든 채로 끊겼다.
    let mut renewable = machine.login_in("main");
    renewable["renewed"] = codex_login("other", "new");
    fs::write(machine.credential("main"), renewable.to_string()).unwrap();
    let exchange = machine.exchange();
    let ledger = machine.ledger();
    let logins = vec![exchange.current.login];
    let owner = Owner::default();
    let (id, name) = ("codex:x".into(), "x".into());
    let account = Account { id, service: Service::Codex, name, brief_name: None, owner, logins };
    let answer = Query::new(&machine, &ledger).ask(&account, Access::REFRESH);
    assert_eq!(answer.outcome, Outcome::Failed { problem: Problem::Unavailable });
    assert_eq!(machine.login_in("main"), renewable);

    fs::write(machine.credential("main"), state["main"][0].to_string()).unwrap();
    assert!(machine.recovers());
    assert_eq!(machine.everything(), before);
}
