use crate::account::{Account, Login, Owner, same_email};
use crate::codex;
use crate::fetch::{Context, Failure, Fetched, login_key};
use crate::host::{Host, Problem};
use crate::json::text;
use crate::process::{LineProcess, ProcessError};
use crate::reading::Service;
use crate::swap::Swap;
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::path::Path;
use std::time::{Duration, Instant};

const TIMEOUT: Duration = Duration::from_secs(20);
const TICK: Duration = Duration::from_millis(100);

pub fn fetch(context: &Context, account: &Account, login: &Login) -> Result<Fetched, Failure> {
    // app-server가 토큰을 갱신하면 끊긴 전환을 되돌릴 수 없다. 되돌린 뒤에 묻는다.
    if Swap::left(context.host).ok().flatten().is_some_and(|swap| swap.logins.contains(login)) {
        return Err(Problem::Unavailable.into());
    }
    let (observed, limits) = read(context.host, login)?;
    let owner = known_owner(&account.owner, observed).ok_or(Problem::AccountChanged)?;
    let reading = codex::usage(&limits, (context.now)()).map_err(|_| Problem::Unavailable)?;
    Ok(Fetched { owner, reading })
}

/// 로그인을 바꾸기 전에 확인하는 주인
pub fn owner(host: &dyn Host, login: &Login) -> Result<Owner, Problem> {
    read(host, login).map(|(owner, _)| owner).map_err(|failure| match failure {
        Failure::Problem(problem) => problem,
        Failure::Limited { .. } | Failure::StillBlocked(_) => Problem::Unavailable,
    })
}

/// 이 폴더의 로그인을 가진 공식 app-server에 주인과 한도를 묻는다. 토큰 갱신도 app-server가 한다.
fn read(host: &dyn Host, login: &Login) -> Result<(Owner, Value), Failure> {
    let command = host.codex_command()?;
    let mut environment = command.environment;
    environment.insert("CODEX_HOME".into(), login.reference.clone());
    let key = login_key(Service::Codex, login);
    let mut server = Server::start(&command.path, &environment, TIMEOUT, key, &|| false)?;
    let email = server.email()?;
    let limits = server.request("account/rateLimits/read", json!({}), &|| false)?;
    if !same_email(&email, &server.email()?) {
        return Err(Problem::AccountChanged.into());
    }
    let owner = Owner {
        account_id: Some(email.clone()),
        // 워크스페이스는 이 응답에만 있다.
        organization_id: text(&limits, "accountId"),
        email: Some(email),
        organization_name: None,
    };
    Ok((owner, limits))
}

/// app-server가 기다리고 있는 로그인. 버리면 로그인을 그만둔다.
pub struct PendingLogin(Server);

/// 브라우저에서 열 링크를 함께 준다. 로그인은 `CODEX_HOME`에 저장된다.
pub fn start_login(
    path: &Path,
    environment: &BTreeMap<String, String>,
    timeout: Duration,
    is_cancelled: &dyn Fn() -> bool,
) -> Result<(PendingLogin, String), Failure> {
    let started = Instant::now();
    // 사람을 기다리는 것은 링크를 받은 뒤부터다. 그 전에 답이 없으면 고장이다.
    let gives_up = || is_cancelled() || started.elapsed() > TIMEOUT;
    let mut server = Server::start(path, environment, timeout, String::new(), &gives_up)?;
    let started = server.request("account/login/start", json!({"type": "chatgpt"}), &gives_up)?;
    Ok((PendingLogin(server), text(&started, "authUrl").ok_or(Problem::Unavailable)?))
}

impl PendingLogin {
    /// 로그인했는지. 이 시간 안에 끝나지 않으면 None이다.
    pub fn finished(&mut self, patience: Duration) -> Result<Option<bool>, ProcessError> {
        let Some(line) = self.0.process.read_line_within(patience)? else { return Ok(None) };
        let message: Value = serde_json::from_slice(&line).unwrap_or_default();
        let is_completed = message.get("method").is_some_and(|method| method == "account/login/completed");
        Ok(is_completed.then(|| message.pointer("/params/success") == Some(&Value::Bool(true))))
    }
}

/// Codex는 이메일을 계정 식별자로 쓴다. 대소문자만 다르면 알고 있던 표기를 지켜 같은 계정으로 남긴다.
fn known_owner(known: &Owner, observed: Owner) -> Option<Owner> {
    let is_same_email = match (known.account_id.as_ref().or(known.email.as_ref()), &observed.email) {
        (Some(known), Some(observed)) => same_email(known, observed),
        _ => true,
    };
    let is_same_workspace = known.organization_id.is_none() || known.organization_id == observed.organization_id;
    if !is_same_email || !is_same_workspace {
        return None;
    }
    Some(if known.key().is_some() { known.clone() } else { observed })
}

struct Server {
    process: LineProcess,
    next_id: u64,
    /// 막혔을 때 쉬게 할 대상
    key: String,
}

impl Server {
    fn start(
        path: &Path,
        environment: &BTreeMap<String, String>,
        timeout: Duration,
        key: String,
        gives_up: &dyn Fn() -> bool,
    ) -> Result<Self, Failure> {
        let process = LineProcess::start(path, &["app-server"], environment, Path::new("/"), timeout)?;
        let mut server = Self { process, next_id: 1, key };
        server.request(
            "initialize",
            json!({"clientInfo": {"name": "agentusage", "version": "1"}, "capabilities": {"experimentalApi": false}}),
            gives_up,
        )?;
        server.process.write_line(&json!({"method": "initialized"}).to_string())?;
        Ok(server)
    }

    fn email(&mut self) -> Result<String, Failure> {
        let result = self.request("account/read", json!({"refreshToken": false}), &|| false)?;
        if result.pointer("/account/type").and_then(Value::as_str) != Some("chatgpt") {
            return Err(Problem::LoginExpired.into());
        }
        Ok(text(&result["account"], "email").ok_or(Problem::Unavailable)?)
    }

    /// `gives_up`이 참이 되면 답을 기다리지 않는다.
    fn request(&mut self, method: &str, parameters: Value, gives_up: &dyn Fn() -> bool) -> Result<Value, Failure> {
        let id = self.next_id;
        self.next_id += 1;
        self.process.write_line(&json!({"id": id, "method": method, "params": parameters}).to_string())?;
        loop {
            let Some(line) = self.process.read_line_within(TICK)? else {
                if gives_up() {
                    return Err(Problem::Unavailable.into());
                }
                continue;
            };
            let message: Value = serde_json::from_slice(&line).map_err(|_| Problem::Unavailable)?;
            if message.get("id").and_then(Value::as_u64) != Some(id) {
                continue;
            }
            if let Some(error) = message.get("error") {
                return Err(self.failure(error));
            }
            let result = message.get("result").filter(|result| result.is_object()).cloned();
            return Ok(result.ok_or(Problem::Unavailable)?);
        }
    }
}

impl Server {
    fn failure(&self, error: &Value) -> Failure {
        let message = text(error, "message").unwrap_or_default().to_lowercase();
        // 서버의 응답 상태가 오류 글에 그대로 들어온다. 다시 물을 시각은 알려 주지 않는다.
        if message.contains("429 too many requests") {
            return Failure::Limited { key: self.key.clone(), retry_after: None };
        }
        if is_login_failure(&message) { Problem::LoginExpired.into() } else { Problem::Unavailable.into() }
    }
}

fn is_login_failure(message: &str) -> bool {
    const SIGNS: [&str; 8] = [
        "unauthorized",
        "not logged",
        "login required",
        "authentication required",
        "credentials are required",
        "refresh_token_reused",
        "refresh_token_expired",
        "refresh_token_invalidated",
    ];
    SIGNS.iter().any(|sign| message.contains(sign))
}

impl From<ProcessError> for Problem {
    fn from(_: ProcessError) -> Self {
        Self::Unavailable
    }
}

impl From<ProcessError> for Failure {
    fn from(error: ProcessError) -> Self {
        Self::Problem(error.into())
    }
}
