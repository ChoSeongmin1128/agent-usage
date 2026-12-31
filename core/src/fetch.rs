//! 서비스 하나를 한 번 조회하는 데 함께 쓰는 것

use crate::account::{Account, Login, LoginKind, Owner};
use crate::host::{Host, HttpRequest, HttpResponse, Problem};
use crate::ledger::{Ledger, LedgerError};
use crate::reading::{Reading, Service};
use crate::time::UnixTime;
use chrono::DateTime;
use serde_json::Value;

const HTTP_TIMEOUT_SECONDS: f64 = 20.0;

/// 조회할 때 무엇까지 해도 되는지
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Access {
    /// 이 시간(초) 안에 읽은 값이 있으면 묻지 않는다.
    pub reuses_reading_for: f64,
    /// 만료된 앱 관리 로그인을 Claude Code에 맡겨 갱신한다.
    pub refreshes_managed_login: bool,
    /// 운영체제의 확인 창을 띄울 수 있다.
    pub may_prompt: bool,
    /// 사용자가 방금 로그인을 고쳤다. 그 전의 실패는 믿지 않고 바로 다시 묻는다.
    pub follows_login: bool,
}

pub struct Fetched {
    pub owner: Owner,
    pub reading: Reading,
}

#[derive(Debug, PartialEq)]
pub enum Failure {
    Problem(Problem),
    /// 서버가 잠시 막음. `retry_after`는 서버가 알려 준 초다.
    Limited {
        key: String,
        retry_after: Option<f64>,
    },
    /// 이미 막힌 조직이라 묻지 않음
    StillBlocked(UnixTime),
}

impl From<Problem> for Failure {
    fn from(problem: Problem) -> Self {
        Self::Problem(problem)
    }
}

impl From<LedgerError> for Failure {
    fn from(_: LedgerError) -> Self {
        Self::Problem(Problem::Unavailable)
    }
}

pub struct Context<'a> {
    pub host: &'a dyn Host,
    pub ledger: &'a Ledger,
    pub access: Access,
    pub now: &'a (dyn Fn() -> UnixTime + Sync),
}

impl Context<'_> {
    pub fn get(&self, url: String, headers: Vec<(String, String)>) -> Result<HttpResponse, Problem> {
        get(self.host, url, headers)
    }

    /// 응답 본문. `key`는 막혔을 때 쉬게 할 대상이다.
    pub fn body(&self, response: &HttpResponse, key: &str) -> Result<Value, Failure> {
        body(response).map_err(|refusal| match refusal {
            Refusal::Limited => {
                let retry_after = response.retry_after.as_deref().and_then(|value| retry_seconds(value, (self.now)()));
                Failure::Limited { key: key.to_owned(), retry_after }
            }
            Refusal::LoginExpired => Problem::LoginExpired.into(),
            Refusal::Forbidden | Refusal::Other => Problem::Unavailable.into(),
        })
    }
}

/// 서버가 답을 주지 않은 까닭
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Refusal {
    /// 잠시 막힘
    Limited,
    LoginExpired,
    /// 로그인은 맞지만 볼 수 없음
    Forbidden,
    Other,
}

/// 응답 본문. 막힘과 로그인 거부를 다른 오류와 가린다.
pub fn body(response: &HttpResponse) -> Result<Value, Refusal> {
    match response.status {
        200..=299 => serde_json::from_str(&response.body).map_err(|_| Refusal::Other),
        429 => Err(Refusal::Limited),
        403 if is_browser_check(&response.body) => Err(Refusal::Limited),
        401 => Err(Refusal::LoginExpired),
        403 if rejects_login(&response.body) => Err(Refusal::LoginExpired),
        403 => Err(Refusal::Forbidden),
        _ => Err(Refusal::Other),
    }
}

pub fn get(host: &dyn Host, url: String, headers: Vec<(String, String)>) -> Result<HttpResponse, Problem> {
    host.http(&HttpRequest { url, headers, timeout_seconds: HTTP_TIMEOUT_SECONDS }).ok_or(Problem::Unavailable)
}

/// 같은 로그인으로 보낸 요청을 한데 묶는 값
pub fn login_key(service: Service, login: &Login) -> String {
    let kind = if login.kind == LoginKind::Web { "web" } else { "folder" };
    format!("{}|{kind}|{}", service.key(), login.reference)
}

/// 조직이나 계정마다 따로 걸린 제한
pub fn owner_key(service: Service, login: &Login, owner: &str) -> String {
    format!("{}|{owner}", login_key(service, login))
}

pub fn block_keys(account: &Account, login: &Login) -> Vec<String> {
    let owner = match login.kind {
        LoginKind::Web => account.owner.organization_id.clone(),
        _ => account.owner.key(),
    };
    let mut keys = vec![login_key(account.service, login)];
    keys.extend(owner.map(|owner| owner_key(account.service, login, &owner)));
    keys
}

/// Cloudflare 확인 페이지는 로그인 만료가 아니라 잠시 막힌 상태다.
pub fn is_browser_check(body: &str) -> bool {
    let body = body.to_lowercase();
    ["just a moment", "cloudflare", "cf-ray", "attention required"].iter().any(|sign| body.contains(sign))
}

fn rejects_login(body: &str) -> bool {
    let message = serde_json::from_str::<Value>(body)
        .ok()
        .and_then(|value| Some(value.pointer("/error/message")?.as_str()?.trim().to_lowercase()));
    message.as_deref() == Some("invalid authorization")
}

/// 초나 HTTP 날짜. 지난 시각이나 읽지 못한 값은 None이다.
fn retry_seconds(value: &str, now: UnixTime) -> Option<f64> {
    let value = value.trim();
    let seconds = match value.parse::<f64>() {
        Ok(seconds) => seconds,
        Err(_) => DateTime::parse_from_rfc2822(value).ok()?.timestamp() as f64 - now.0,
    };
    (seconds.is_finite() && seconds > 0.0).then(|| seconds.ceil())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn retry_after_accepts_seconds_and_dates() {
        let now = UnixTime(1_790_000_000.0);
        assert_eq!(retry_seconds("120", now), Some(120.0));
        assert_eq!(retry_seconds("Mon, 21 Sep 2026 14:14:20 GMT", now), Some(60.0));
        for value in ["0", "-3", "soon", "Mon, 21 Sep 2020 14:14:20 GMT"] {
            assert_eq!(retry_seconds(value, now), None, "{value}");
        }
    }
}
