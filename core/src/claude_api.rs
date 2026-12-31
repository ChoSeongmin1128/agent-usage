use crate::account::{Account, Login, LoginKind, Owner};
use crate::claude;
use crate::fetch::{Context, Failure, Fetched, Refusal, body, get, is_browser_check, login_key, owner_key};
use crate::host::{AccessToken, Host, HttpResponse, Problem};
use crate::json::{present, text};
use crate::ledger::claim;
use crate::reading::{Reading, ResetCredits, Service::Claude};
use crate::swap::Swap;
use serde_json::Value;

const WEB: &str = "https://claude.ai";
const OAUTH: &str = "https://api.anthropic.com/api/oauth";
/// 맥에서는 Cloudflare가 앱 이름을 봇으로 가리는 일이 있어 Safari 이름을 쓴다.
#[cfg(not(windows))]
const WEB_AGENT: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15";
/// 윈도우에서 맥의 Safari라고 하면 막히는 일이 있다.
#[cfg(windows)]
const WEB_AGENT: &str = "AgentUsage";
const OAUTH_AGENT: &str = "claude-code/2.1.5";
/// 이 값을 붙여야 초기화권이 함께 온다.
const RESET_CREDITS: &str = "cedar_ember=1";

/// Claude Code에 토큰 갱신을 다시 맡기기까지의 초
pub(crate) const LOGIN_REFRESH_INTERVAL: f64 = 600.0;
const RESET_CREDITS_INTERVAL: f64 = 3_600.0;

pub fn fetch(context: &Context, account: &Account, login: &Login) -> Result<Fetched, Failure> {
    match login.kind {
        LoginKind::Web => web_usage(context, account, login),
        _ => folder_usage(context, account, login),
    }
}

// MARK: Claude Code 로그인

fn folder_usage(context: &Context, account: &Account, login: &Login) -> Result<Fetched, Failure> {
    let is_managed = login.kind == LoginKind::Managed;
    let may_refresh = !is_managed || context.access.refreshes_managed_login;
    let mut token = context.host.claude_token(login, context.access.may_prompt)?;
    let mut was_refreshed = false;
    if token.is_expired {
        if !may_refresh {
            return Err(Problem::RefreshRequired.into());
        }
        token = refreshed_token(context, login)?;
        was_refreshed = true;
    }
    let result = match oauth_usage(context, account, login, &token) {
        // 앱이 관리하는 로그인은 토큰이 거부돼도 갱신해 보기 전에는 만료됐다고 하지 않는다.
        Err(Failure::Problem(Problem::LoginExpired)) if is_managed && !was_refreshed => {
            if !may_refresh {
                return Err(Problem::RefreshRequired.into());
            }
            let replacement = refreshed_token(context, login)?;
            if replacement.value == token.value {
                return Err(Problem::RefreshRequired.into());
            }
            token = replacement;
            oauth_usage(context, account, login, &token)
        }
        result => result,
    }?;
    // 읽는 사이 로그인이 바뀌었으면 누구의 값인지 말할 수 없다.
    match context.host.claude_token(login, false) {
        Ok(current) if current.revision != token.revision => Err(Problem::AccountChanged.into()),
        // 이번에만 허용했으면 다시 읽지 못한다. 확인하려고 창을 한 번 더 띄우지 않는다.
        Err(Problem::NeedsPermission) if context.access.may_prompt => Ok(result),
        Err(problem) => Err(problem.into()),
        Ok(_) => Ok(result),
    }
}

fn refreshed_token(context: &Context, login: &Login) -> Result<AccessToken, Failure> {
    let unavailable = if login.kind == LoginKind::Managed { Problem::RefreshRequired } else { Problem::Unavailable };
    if Swap::holds(context.host, login) {
        return Err(unavailable.into());
    }
    let key = login_key(Claude, login);
    let now = (context.now)();
    let is_allowed =
        context.ledger.update(|contents| claim(&mut contents.login_refreshed_at, &key, LOGIN_REFRESH_INTERVAL, now))?;
    if !is_allowed {
        return Err(unavailable.into());
    }
    if let Err(problem) = context.host.refresh_claude_login(login) {
        // 갱신을 시작하지도 못했으면 다음 시도를 막지 않는다.
        if matches!(problem, Problem::LoginExpired | Problem::ExecutableNotFound) {
            context.ledger.update(|contents| contents.login_refreshed_at.remove(&key))?;
            return Err(problem.into());
        }
        return Err(unavailable.into());
    }
    let token = context.host.claude_token(login, false)?;
    if token.is_expired { Err(unavailable.into()) } else { Ok(token) }
}

fn oauth_usage(context: &Context, account: &Account, login: &Login, token: &AccessToken) -> Result<Fetched, Failure> {
    let key = account.owner.key().map_or_else(|| login_key(Claude, login), |owner| owner_key(Claude, login, &owner));
    let profile = context.body(&oauth_get(context.host, "profile", &token.value, OAUTH_AGENT)?, &key)?;
    let owner = profile_owner(&profile).ok_or(Problem::Unavailable)?;
    if !account.owner.accepts(&owner) {
        return Err(Problem::AccountChanged.into());
    }

    let mut response = oauth_get(context.host, &format!("usage?{RESET_CREDITS}"), &token.value, OAUTH_AGENT)?;
    // 초기화권 값만 거부한 것이면 그 값 없이 한 번 더 묻는다.
    let rejects_credits = response.status == 400 || (response.status == 403 && !is_browser_check(&response.body));
    if rejects_credits {
        response = oauth_get(context.host, "usage", &token.value, OAUTH_AGENT)?;
    }
    let mut reading = read(&context.body(&response, &key)?, context)?;
    let organization = present(&profile, "organization");
    let plan = |key| organization.and_then(|organization| text(organization, key));
    reading.plan = plan("organization_type").or_else(|| plan("rate_limit_tier"));
    if reading.reset_credits.is_none() && !rejects_credits {
        reading.reset_credits = reset_credits(context, &owner, token)?;
    }
    Ok(Fetched { owner, reading })
}

/// 토큰의 주인. 로그인을 연결하거나 바꿀 때만 확인한다. 서버가 계정과 조직을 모두 주지 않으면 확인하지 못한 것이다.
pub fn token_owner(host: &dyn Host, token: &str) -> Result<Owner, Problem> {
    let response = oauth_get(host, "profile", token, OAUTH_AGENT)?;
    match body(&response) {
        Ok(profile) => profile_owner(&profile).ok_or(Problem::Unavailable),
        Err(Refusal::LoginExpired) => Err(Problem::LoginExpired),
        Err(_) => Err(Problem::Unavailable),
    }
}

fn profile_owner(profile: &Value) -> Option<Owner> {
    let (user, organization) = (present(profile, "account")?, present(profile, "organization")?);
    Some(Owner {
        account_id: Some(text(user, "uuid")?),
        organization_id: Some(text(organization, "uuid")?),
        email: text(user, "email"),
        organization_name: text(organization, "name"),
    })
}

fn oauth_get(host: &dyn Host, path: &str, token: &str, agent: &str) -> Result<HttpResponse, Problem> {
    let headers = [
        ("Authorization", format!("Bearer {token}")),
        ("Accept", "application/json".into()),
        ("Content-Type", "application/json".into()),
        ("User-Agent", agent.into()),
        ("anthropic-beta", "oauth-2025-04-20".into()),
    ];
    get(host, format!("{OAUTH}/{path}"), headers.map(|(name, value)| (name.to_owned(), value)).into())
}

/// 사용량과 따로 묻는 초기화권. 한 시간에 한 번만 묻고, 실패해도 사용량은 그대로 쓴다.
fn reset_credits(context: &Context, owner: &Owner, token: &AccessToken) -> Result<Option<ResetCredits>, Failure> {
    let Some(key) = owner.key() else { return Ok(None) };
    let Some(version) = context.host.claude_version() else { return Ok(None) };
    let now = (context.now)();
    let is_due = context
        .ledger
        .update(|contents| claim(&mut contents.reset_credits_asked_at, &key, RESET_CREDITS_INTERVAL, now))?;
    if !is_due {
        return Ok(None);
    }
    let agent = format!("claude-cli/{version} (external, cli)");
    let response = oauth_get(context.host, &format!("usage?{RESET_CREDITS}&skip_spend=1"), &token.value, &agent);
    let grants = response
        .ok()
        .filter(|response| (200..300).contains(&response.status))
        .and_then(|response| serde_json::from_str::<Value>(&response.body).ok())
        .and_then(|body| claude::reset_credits(body.get("cedar_ember")?, (context.now)()));
    Ok(grants)
}

fn read(response: &Value, context: &Context) -> Result<Reading, Failure> {
    claude::usage(response, (context.now)()).map_err(|_| Problem::Unavailable.into())
}

// MARK: 웹 로그인

fn web_usage(context: &Context, account: &Account, login: &Login) -> Result<Fetched, Failure> {
    let session = context.host.claude_session(login)?;
    let result = web_usage_of(context, account, login, &session);
    let is_rejected = matches!(result, Err(Failure::Problem(Problem::LoginExpired)));
    if (is_rejected || result.is_ok()) && context.host.claude_session(login)? != session {
        return Err(Problem::AccountChanged.into());
    }
    result
}

fn web_usage_of(context: &Context, account: &Account, login: &Login, session: &str) -> Result<Fetched, Failure> {
    let key = login_key(Claude, login);
    let profile = context
        .body(&web_get(context.host, "account", session)?, &key)
        .map_err(|failure| confirmed(context, session, &key, failure))?;
    let email = text(&profile, "email_address");
    // 웹 로그인은 저장할 때 조직까지 확인한다.
    let organization_id = account.owner.organization_id.clone().ok_or(Problem::AccountChanged)?;
    let owner = Owner {
        account_id: text(&profile, "uuid").or_else(|| account.owner.account_id_if_same(email.as_deref())),
        email,
        organization_id: Some(organization_id.clone()),
        organization_name: account.owner.organization_name.clone(),
    };
    if !account.owner.accepts(&owner) {
        return Err(Problem::AccountChanged.into());
    }

    let organization_key = owner_key(Claude, login, &organization_id);
    let now = (context.now)();
    if let Some(until) = context.ledger.contents().block(std::slice::from_ref(&organization_key), now) {
        return Err(Failure::StillBlocked(until));
    }
    let path = format!("organizations/{organization_id}/usage?{RESET_CREDITS}");
    let body = context
        .body(&web_get(context.host, &path, session)?, &organization_key)
        .map_err(|failure| confirmed(context, session, &key, failure))?;
    Ok(Fetched { owner, reading: read(&body, context)? })
}

pub(crate) fn web_get(host: &dyn Host, path: &str, session: &str) -> Result<HttpResponse, Problem> {
    let headers = [
        ("Cookie", format!("sessionKey={session}")),
        ("Accept", "application/json".into()),
        ("User-Agent", WEB_AGENT.into()),
        ("Referer", WEB.into()),
        ("Origin", WEB.into()),
    ];
    get(host, format!("{WEB}/api/{path}"), headers.map(|(name, value)| (name.to_owned(), value)).into())
}

/// 로그인이 살아 있어도 조직이나 사용량만 거부할 때가 있어, 계정 정보로 한 번 더 확인한 뒤에만 만료로 본다.
fn confirmed(context: &Context, session: &str, key: &str, failure: Failure) -> Failure {
    if failure != Failure::Problem(Problem::LoginExpired) {
        return failure;
    }
    match web_get(context.host, "account", session)
        .map_err(Failure::from)
        .and_then(|response| context.body(&response, key))
    {
        Ok(_) => Problem::Unavailable.into(),
        Err(failure) => failure,
    }
}
