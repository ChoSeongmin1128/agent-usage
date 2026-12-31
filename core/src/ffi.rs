//! 앱이 부르는 C 함수. 값은 모두 JSON 글자로 주고받는다. 선언은 `include/agentusage_core.h`에 있다.

use crate::account::{Account, Login, Owner};
use crate::accounts::{self, AccountSettings, Found, NewLogin};
use crate::alerts::{Choice, Memory};
use crate::antigravity::SIGN_IN_PROMPT;
use crate::claude_api;
use crate::cli;
use crate::fetch::Access;
use crate::host::*;
use crate::language::Language;
use crate::ledger::Ledger;
use crate::log::{self, DEFAULT_DURATION, Log};
use crate::prompts::{self, Removal, SignInLine};
use crate::query::Query;
use crate::reading::{Limit, Service};
use crate::requests::{Mailbox, Reply};
use crate::schedule::{Attention, plan};
use crate::screen::{Situation, Style, rows};
use crate::settings::Current;
use crate::sign_in;
use crate::status;
use crate::switching::{self, ClaudePlace, Exchange, Switcher};
use crate::time::UnixTime;
use crate::web_login;
use crate::wording::remaining;
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

/// 앱이 맡는 일. 여러 스레드에서 한꺼번에 불릴 수 있다.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct HostCallbacks {
    context: *mut c_void,
    /// 요청 JSON을 받아 답 JSON을 준다.
    call: extern "C" fn(*mut c_void, *const c_char) -> *mut c_char,
    /// `call`이 준 글자를 돌려준다.
    release: extern "C" fn(*mut c_void, *mut c_char),
}

// SAFETY: 앱은 어느 스레드에서 불러도 되는 함수와 문맥을 넘기기로 약속한다.
unsafe impl Send for HostCallbacks {}
unsafe impl Sync for HostCallbacks {}

#[derive(Serialize)]
#[serde(rename_all = "snake_case", tag = "kind")]
enum HostRequest<'a> {
    Accounts,
    Http {
        request: &'a HttpRequest,
    },
    ClaudeToken {
        login: &'a Login,
        may_prompt: bool,
    },
    RefreshClaudeLogin {
        login: &'a Login,
    },
    ClaudeSession {
        login: &'a Login,
    },
    ClaudeVersion,
    CodexCommand,
    /// 로그인할 공식 프로그램
    SignInProgram {
        service: Service,
    },
    OpenApp,
    AntigravityInstallation,
    /// 표준 오류에 `stops_at`이 나오면 바로 끝내고 `login_expired`로 답한다.
    RunAntigravity {
        arguments: &'a [String],
        timeout_seconds: f64,
        stops_at: &'a str,
    },
    SwitchRecord,
    /// `text`가 없으면 지운다.
    SaveSwitchRecord {
        text: Option<&'a str>,
    },
    ClaudePlace {
        login: &'a Login,
    },
    ReadSecret {
        service: &'a str,
        account: &'a str,
    },
    WriteSecret {
        service: &'a str,
        account: &'a str,
        value: &'a str,
    },
    CodexPrograms,
    EndCodexPrograms {
        ids: &'a [String],
    },
}

#[derive(Deserialize)]
struct HostReply {
    #[serde(default)]
    value: Value,
    #[serde(default)]
    problem: Option<Problem>,
}

impl HostCallbacks {
    fn ask<T: DeserializeOwned>(&self, request: HostRequest) -> Result<T, Problem> {
        let request = serde_json::to_string(&request).ok().and_then(|text| CString::new(text).ok());
        let reply = (self.call)(self.context, request.ok_or(Problem::Unavailable)?.as_ptr());
        if reply.is_null() {
            return Err(Problem::Unavailable);
        }
        // SAFETY: 앱은 0으로 끝나는 글자를 주고, 우리가 release를 부를 때까지 지우지 않는다.
        let parsed = serde_json::from_slice::<HostReply>(unsafe { CStr::from_ptr(reply) }.to_bytes());
        (self.release)(self.context, reply);
        let reply = parsed.map_err(|_| Problem::Unavailable)?;
        match reply.problem {
            Some(problem) => Err(problem),
            None => serde_json::from_value(reply.value).map_err(|_| Problem::Unavailable),
        }
    }
}

impl Host for HostCallbacks {
    fn accounts(&self) -> Vec<Account> {
        self.ask(HostRequest::Accounts).unwrap_or_default()
    }
    fn http(&self, request: &HttpRequest) -> Option<HttpResponse> {
        let started = Instant::now();
        let response: Option<HttpResponse> = self.ask(HostRequest::Http { request }).ok();
        log::detail(text!("요청", "request"), || {
            // 주소에는 조직의 식별자가 들어 있어 사이트와 마지막 이름만 적는다.
            let address = request.url.split('?').next().unwrap_or_default();
            let site = address.split('/').nth(2).unwrap_or_default();
            let status = response
                .as_ref()
                .map_or(text!("답 없음", "no response").into(), |response| response.status.to_string());
            format!(
                "{site} {} {status}  {}ms",
                address.rsplit('/').next().unwrap_or_default(),
                started.elapsed().as_millis()
            )
        });
        response
    }
    fn claude_token(&self, login: &Login, may_prompt: bool) -> Result<AccessToken, Problem> {
        self.ask(HostRequest::ClaudeToken { login, may_prompt })
    }
    fn refresh_claude_login(&self, login: &Login) -> Result<(), Problem> {
        self.ask(HostRequest::RefreshClaudeLogin { login })
    }
    fn claude_session(&self, login: &Login) -> Result<String, Problem> {
        self.ask(HostRequest::ClaudeSession { login })
    }
    fn claude_version(&self) -> Option<String> {
        self.ask(HostRequest::ClaudeVersion).ok()
    }
    fn codex_command(&self) -> Result<Program, Problem> {
        self.ask(HostRequest::CodexCommand)
    }
    fn open_app(&self) {
        _ = self.ask::<Value>(HostRequest::OpenApp);
    }
    fn sign_in_program(&self, service: Service) -> Result<Program, Problem> {
        self.ask(HostRequest::SignInProgram { service })
    }
    fn antigravity_installation(&self) -> Result<String, Problem> {
        self.ask(HostRequest::AntigravityInstallation)
    }
    fn run_antigravity(&self, arguments: &[String], timeout: Duration) -> Result<String, Problem> {
        let (timeout_seconds, stops_at) = (timeout.as_secs_f64(), SIGN_IN_PROMPT);
        self.ask(HostRequest::RunAntigravity { arguments, timeout_seconds, stops_at })
    }
    fn switch_record(&self) -> Result<Option<String>, Problem> {
        self.ask(HostRequest::SwitchRecord)
    }
    fn save_switch_record(&self, text: Option<&str>) -> Result<(), Problem> {
        self.ask(HostRequest::SaveSwitchRecord { text })
    }
    fn claude_place(&self, login: &Login) -> Result<ClaudePlace, Problem> {
        self.ask(HostRequest::ClaudePlace { login })
    }
    fn read_secret(&self, service: &str, account: &str) -> Result<Option<String>, Problem> {
        self.ask(HostRequest::ReadSecret { service, account })
    }
    fn write_secret(&self, service: &str, account: &str, value: &str) -> Result<(), Problem> {
        self.ask(HostRequest::WriteSecret { service, account, value })
    }
    fn codex_programs(&self) -> RunningPrograms {
        self.ask(HostRequest::CodexPrograms).unwrap_or_default()
    }
    fn end_codex_programs(&self, ids: &[String]) -> bool {
        self.ask(HostRequest::EndCodexPrograms { ids }).unwrap_or(false)
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case", tag = "kind")]
enum Call {
    /// 계정 하나를 묻는다. 끝날 때까지 돌아오지 않는다.
    Ask {
        account: Account,
        access: AccessName,
    },
    /// 함께 쓰는 기록 전체
    Contents,
    /// 계정마다 자동으로 다시 물을 시각과 앱이 깨어날 시각
    NextChecks {
        accounts: Vec<Account>,
        attention: Attention,
    },
    SelectMenuBarAccount {
        service: Service,
        account_id: String,
    },
    /// 서비스 회사가 알린 장애
    ServiceIssues,
    /// Claude Code 토큰의 주인
    ClaudeOwner {
        token: String,
    },
    /// claude.ai 세션 키의 주인과 볼 수 있는 조직. `known`은 앞서 확인한 주인이다.
    WebOrganizations {
        session: String,
        known: Option<Owner>,
    },
    /// 공식 CLI로 로그인한다. 끝날 때까지 돌아오지 않고, 그동안 `SignInStage`로 단계를 본다. `id`는 앱이 정한다.
    SignIn {
        id: String,
        service: Service,
        folder: Option<String>,
    },
    /// `after` 다음 단계. 잠시 기다려도 없으면 null이다.
    SignInStage {
        id: String,
        after: u64,
    },
    /// 로그인 페이지가 보여 준 코드를 넘긴다.
    SignInCode {
        id: String,
        code: String,
    },
    CancelSignIn {
        id: String,
    },
    /// 앱에서 있었던 일을 로그에 남긴다.
    Log {
        /// 화면, 업데이트처럼 무슨 일인지
        topic: String,
        text: String,
        is_detailed: bool,
    },
    /// 자세한 로그가 꺼질 시각. 꺼져 있으면 null이다.
    DetailedLogUntil,
    /// 켜 두면 스스로 꺼진다.
    SetDetailedLog {
        is_on: bool,
    },
    LogLines {
        count: usize,
    },
    /// 명령이 맡긴 일. 한 번만 나온다.
    TakeRequests,
    AnswerRequest {
        id: String,
        reply: Reply,
    },
    /// 사용자가 지운 계정의 기록을 남기지 않는다.
    Forget {
        account_id: String,
    },
    /// 기본 로그인을 전환하기 전에 보여 줄 글. `name`은 새로 기본이 될 계정이다.
    PlanSwitch {
        service: Service,
        name: String,
    },
    /// 기본 로그인을 맞바꾼다. 하지 못하면 보여 줄 글을 준다.
    Switch {
        exchange: Exchange,
        /// 끝내도 된다고 확인받은 프로그램
        programs: Vec<String>,
    },
    /// 지난번에 끊긴 전환을 되돌린다.
    RecoverSwitch,
    /// 되돌리려고 보관하던 로그인을 버린다.
    DiscardSwitch,
    /// 앱을 끝낸다. 바꾸기 시작하지 않은 전환을 그만둔다.
    StopSwitching,
}

/// 앱을 끝내는 중인지. 한 번 끝내기 시작하면 되돌리지 않는다.
static IS_CLOSING: AtomicBool = AtomicBool::new(false);

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum AccessName {
    Open,
    Refresh,
    SignedIn,
    Permit,
}

fn answer(call: Call, host: &HostCallbacks, ledger: &Ledger) -> Value {
    match call {
        Call::Ask { account, access } => {
            let access = match access {
                AccessName::Open => Access::OPEN,
                AccessName::Refresh => Access::REFRESH,
                AccessName::SignedIn => Access::SIGNED_IN,
                AccessName::Permit => Access::PERMIT,
            };
            json!(Query::new(host, ledger).ask(&account, access))
        }
        Call::Contents => json!(ledger.contents()),
        Call::NextChecks { accounts, attention } => {
            json!(plan(&accounts, &ledger.contents(), &attention, UnixTime::now()))
        }
        Call::SelectMenuBarAccount { service, account_id } => {
            json!(ledger.update(|contents| _ = contents.menu_bar.insert(service, account_id)).is_ok())
        }
        Call::ServiceIssues => json!(status::check(host)),
        Call::ClaudeOwner { token } => match claude_api::token_owner(host, &token) {
            Ok(owner) => json!({"owner": owner}),
            Err(problem) => json!({"problem": problem}),
        },
        Call::WebOrganizations { session, known } => match web_login::organizations(host, &session, known.as_ref()) {
            Ok(organizations) => json!({"organizations": organizations}),
            Err(refusal) => json!({"organizations": [], "refusal": refusal}),
        },
        Call::SignIn { id, service, folder } => json!(sign_in::sign_in(host, &id, service, folder.as_deref())),
        Call::SignInStage { id, after } => {
            json!(sign_in::next_stage(&id, after).map(|(number, stage)| json!({"number": number, "stage": stage})))
        }
        Call::SignInCode { id, code } => {
            sign_in::send_code(&id, code);
            json!(true)
        }
        Call::CancelSignIn { id } => {
            sign_in::cancel(&id);
            json!(true)
        }
        Call::Log { topic, text, is_detailed } => {
            if is_detailed {
                log::detail(&topic, || text)
            } else {
                log::note(&topic, &text)
            }
            json!(true)
        }
        Call::DetailedLogUntil => {
            let now = UnixTime::now();
            let until = Log::of(ledger.directory()).detailed_until(now);
            json!(until.map(|until| json!({"until": until, "remaining": remaining(until, now)})))
        }
        Call::SetDetailedLog { is_on } => {
            let seconds = is_on.then_some(DEFAULT_DURATION);
            json!(Log::of(ledger.directory()).set_detailed(seconds, UnixTime::now()).is_ok())
        }
        Call::LogLines { count } => json!(Log::of(ledger.directory()).lines(count)),
        Call::TakeRequests => json!(Mailbox::of(ledger.directory()).take()),
        Call::AnswerRequest { id, reply } => json!(Mailbox::of(ledger.directory()).answer(&id, &reply)),
        Call::Forget { account_id } => {
            json!(ledger.update(|contents| _ = contents.records.remove(&account_id)).is_ok())
        }
        Call::PlanSwitch { service, name } => json!(switching::plan(host, service, &name)),
        Call::Switch { exchange, programs } => {
            let result = Switcher::new(host, ledger, &IS_CLOSING).switch(&exchange, &programs);
            let problem = result.err().map(|error| error.explanation(exchange.service));
            log::note(
                text!("전환", "switch"),
                &format!("{} {}", exchange.service.key(), problem.as_deref().unwrap_or(text!("마침", "done"))),
            );
            json!({"problem": problem})
        }
        Call::RecoverSwitch => json!(Switcher::new(host, ledger, &IS_CLOSING).recover()),
        Call::DiscardSwitch => json!(Switcher::new(host, ledger, &IS_CLOSING).discard()),
        Call::StopSwitching => {
            IS_CLOSING.store(true, Ordering::SeqCst);
            json!(true)
        }
    }
}

/// 파일도 서버도 쓰지 않는 계산. 화면 스레드에서 바로 불러도 된다.
#[derive(Deserialize)]
#[serde(rename_all = "snake_case", tag = "kind")]
enum Question {
    /// 찾은 로그인으로 만든 계정 목록
    Accounts {
        found: BTreeMap<Service, Vec<Found>>,
        settings: AccountSettings,
    },
    /// 사용자가 바꾼 순서를 담은 설정
    Arrange {
        settings: AccountSettings,
        service: Service,
        ids: Vec<String>,
    },
    AcceptLogin {
        login: NewLogin,
    },
    /// 계정 표의 로그인 줄에 보일 글
    SignInText {
        line: SignInLine,
    },
    /// 로그인을 지우기 전에 물을 글
    RemovalPrompt {
        removal: Removal,
    },
    ResetPrompt {
        codex: Vec<String>,
    },
    ResetAnywayPrompt {
        signed_in: Vec<String>,
    },
    /// 명령이 보여 줄 설정과 고를 수 있는 값
    Settings {
        preferences: Value,
        system: BTreeMap<String, bool>,
    },
    SetSetting {
        preferences: Value,
        system: BTreeMap<String, bool>,
        key: String,
        value: String,
    },
    /// 화면에 그대로 옮길 값
    Screen {
        situation: Situation,
        style: Style,
        now: UnixTime,
    },
    /// 새로 읽은 값에서 알릴 글. 기억은 앱이 맡아 두었다가 다음에 다시 넘긴다.
    Alerts {
        service: Service,
        limits: Vec<Limit>,
        fetched_at: UnixTime,
        memory: Memory,
        choice: Choice,
    },
}

fn compute(question: Question) -> Value {
    match question {
        Question::Accounts { found, settings } => json!(accounts::list(found, settings)),
        Question::Arrange { mut settings, service, ids } => {
            settings.arrange(service, ids);
            json!(settings)
        }
        Question::AcceptLogin { login } => json!(login.accept()),
        Question::SignInText { line } => json!(line.text()),
        Question::RemovalPrompt { removal } => json!(removal.prompt()),
        Question::ResetPrompt { codex } => json!(prompts::reset(&codex)),
        Question::ResetAnywayPrompt { signed_in } => json!(prompts::reset_anyway(&signed_in)),
        Question::Settings { preferences, system } => {
            json!(Current { preferences: &preferences, system: &system }.list())
        }
        Question::SetSetting { preferences, system, key, value } => {
            match (Current { preferences: &preferences, system: &system }).set(&key, &value) {
                Ok(change) => json!(change),
                Err(problem) => json!({"text": problem, "is_refused": true}),
            }
        }
        Question::Screen { situation, style, now } => json!(rows(&situation, &style, now)),
        Question::Alerts { service, limits, fetched_at, mut memory, choice } => {
            let lines = memory.alerts(service, &limits, fetched_at, &choice, UnixTime::now());
            json!({"lines": lines, "memory": memory})
        }
    }
}

/// # Safety
/// `text`는 0으로 끝나는 글자이거나 null이어야 한다.
unsafe fn read<T: DeserializeOwned>(text: *const c_char) -> Option<T> {
    if text.is_null() {
        return None;
    }
    serde_json::from_slice(unsafe { CStr::from_ptr(text) }.to_bytes()).ok()
}

/// 글을 쓸 언어를 정한다. 다른 함수를 부르기 전에 한 번 부른다. 모르는 언어면 바꾸지 않는다.
///
/// # Safety
/// `language`는 0으로 끝나는 JSON 글자(`"ko"`나 `"en"`)여야 한다.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn agentusage_choose_language(language: *const c_char) {
    if let Some(language) = unsafe { read::<Language>(language) } {
        language.choose();
    }
}

/// 답은 `agentusage_release`로 돌려준다. 요청을 읽지 못하면 null이다.
///
/// # Safety
/// `directory`와 `call`은 0으로 끝나는 JSON 글자여야 하고, `host`는 이 함수가 끝날 때까지 쓸 수 있어야 한다.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn agentusage_call(
    directory: *const c_char,
    host: HostCallbacks,
    call: *const c_char,
) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let directory: String = unsafe { read(directory) }?;
        let call: Call = unsafe { read(call) }?;
        log::write_to(Path::new(&directory));
        CString::new(answer(call, &host, &Ledger::new(directory)).to_string()).ok()
    }));
    result.ok().flatten().map_or(std::ptr::null_mut(), CString::into_raw)
}

/// 답은 `agentusage_release`로 돌려준다. 요청을 읽지 못하면 null이다.
///
/// # Safety
/// `question`은 0으로 끝나는 JSON 글자여야 한다.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn agentusage_compute(question: *const c_char) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| CString::new(compute(unsafe { read(question) }?).to_string()).ok()));
    result.ok().flatten().map_or(std::ptr::null_mut(), CString::into_raw)
}

/// 명령줄로 실행한다. 결과를 표준 출력에 쓰고 끝난 상태를 돌려준다.
///
/// # Safety
/// `directory`, `version`, `arguments`는 0으로 끝나는 JSON 글자여야 하고, `host`는 이 함수가 끝날 때까지 쓸 수 있어야 한다.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn agentusage_command(
    directory: *const c_char,
    version: *const c_char,
    host: HostCallbacks,
    arguments: *const c_char,
) -> c_int {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let directory: String = unsafe { read(directory) }?;
        let version: String = unsafe { read(version) }?;
        let arguments: Vec<String> = unsafe { read(arguments) }?;
        log::write_to(Path::new(&directory));
        let (out, errors) = (&mut std::io::stdout().lock(), &mut std::io::stderr().lock());
        Some(cli::run(&arguments, &version, &host, &Ledger::new(directory), out, errors))
    }));
    result.ok().flatten().unwrap_or(1)
}

/// # Safety
/// `agentusage_call`이나 `agentusage_compute`가 준 글자를 한 번만 넘긴다.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn agentusage_release(text: *mut c_char) {
    if !text.is_null() {
        drop(unsafe { CString::from_raw(text) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    extern "C" fn call(_: *mut c_void, request: *const c_char) -> *mut c_char {
        let request: Value = unsafe { read(request) }.unwrap();
        let reply = match request["kind"].as_str().unwrap() {
            "antigravity_installation" => json!({"value": "v1"}),
            "run_antigravity" if request["arguments"][0] == "--version" => json!({"value": "1.2.12"}),
            "run_antigravity" => {
                assert_eq!(request["stops_at"], json!(SIGN_IN_PROMPT));
                json!({"problem": "needs_permission"})
            }
            kind => panic!("{kind}"),
        };
        CString::new(reply.to_string()).unwrap().into_raw()
    }

    extern "C" fn release(_: *mut c_void, text: *mut c_char) {
        unsafe { agentusage_release(text) };
    }

    fn send(directory: &str, request: Value) -> Option<Value> {
        let host = HostCallbacks { context: std::ptr::null_mut(), call, release };
        let directory = CString::new(json!(directory).to_string()).unwrap();
        let request = CString::new(request.to_string()).unwrap();
        let reply = unsafe { agentusage_call(directory.as_ptr(), host, request.as_ptr()) };
        let value = unsafe { read(reply) };
        unsafe { agentusage_release(reply) };
        value
    }

    #[test]
    fn calls_and_replies_cross_the_border_as_json() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().to_str().unwrap();
        let account = json!({"id": "antigravity:defaultLogin:agy", "service": "antigravity", "name": "AGY",
                             "logins": [{"kind": "default", "reference": "agy"}]});
        let account_again = account.clone();
        let answer = send(path, json!({"kind": "ask", "account": account, "access": "refresh"})).unwrap();
        assert_eq!(answer["outcome"], json!({"kind": "failed", "problem": "needs_permission"}));
        let select = json!({"kind": "select_menu_bar_account", "service": "claude", "account_id": "x"});
        assert_eq!(send(path, select), Some(json!(true)));
        let contents = send(path, json!({"kind": "contents"})).unwrap();
        assert_eq!(contents["menu_bar"]["claude"], json!("x"));
        assert_eq!(contents["records"]["antigravity:defaultLogin:agy"]["failures"], json!(1));
        let checks =
            json!({"kind": "next_checks", "accounts": [account_again], "attention": {"is_popover_open": false}});
        let due = send(path, checks).unwrap();
        assert!(due["checks"]["antigravity:defaultLogin:agy"]["at"].as_f64().unwrap() > UnixTime::now().0 + 200.0);
        assert_eq!(due["wake_at"], due["checks"]["antigravity:defaultLogin:agy"]["at"]);
        let id = "antigravity:defaultLogin:agy";
        assert_eq!(send(path, json!({"kind": "forget", "account_id": id})), Some(json!(true)));
        assert_eq!(send(path, json!({"kind": "contents"})).unwrap()["records"], json!({}));
        assert_eq!(send(path, json!({"kind": "unknown"})), None);
    }

    fn work_out(question: Value) -> Option<Value> {
        let question = CString::new(question.to_string()).unwrap();
        let reply = unsafe { agentusage_compute(question.as_ptr()) };
        let value = unsafe { read(reply) };
        unsafe { agentusage_release(reply) };
        value
    }

    /// 앱은 모르는 값을 아예 적지 않는다.
    #[test]
    fn calculations_need_neither_a_folder_nor_an_app() {
        let limit = json!({"id": "x", "title": "주간", "short_title": "주간", "is_base": true, "used_percent": 85,
                           "period_seconds": 604_800, "is_identifiable": true});
        let told = work_out(json!({
            "kind": "alerts", "service": "antigravity", "limits": [limit], "fetched_at": UnixTime::now(),
            "memory": {"x": {"used_percent": 50, "title": "주간"}},
            "choice": {"at_remaining": [20], "on_reset": false, "reset_time": "hour24"}}));
        let told = told.unwrap();
        assert_eq!((&told["lines"], &told["memory"]["x"]["alerted_at"]), (&json!(["주간 15% 남음"]), &json!(20)));

        let found =
            json!({"claude": [{"login": {"kind": "folder", "reference": "/a"}, "owner": {"email": "a@example.com"}}]});
        let listing = work_out(json!({"kind": "accounts", "found": found, "settings": {}})).unwrap();
        let account = &listing["entries"][0]["account"];
        assert_eq!(account["name"], json!("a@example.com"));

        let style = json!({"measure": "used", "reset_time": "hour24", "bar_limits": "both", "items": ["weekly"]});
        let situation = json!({"accounts": [account], "records": {account["id"].as_str().unwrap(): {"reading": {
            "limits": [limit], "fetched_at": 100}}}, "menu_bar": {}, "next_checks": {}, "checking": []});
        let rows = work_out(json!({"kind": "screen", "situation": situation, "style": style, "now": 200})).unwrap();
        assert_eq!(rows[0]["gauges"][0]["percent"], json!("85%"));
        assert_eq!(work_out(json!({"kind": "unknown"})), None);
    }
}
