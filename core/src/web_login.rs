//! claude.ai 로그인 하나의 주인과 그 로그인으로 볼 수 있는 조직

use crate::account::Owner;
use crate::claude_api::web_get;
use crate::fetch::{self, body};
use crate::host::Host;
use crate::json::text;
use serde::Serialize;
use serde_json::Value;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Reason {
    Expired,
    AccountChanged,
    Limited,
    Forbidden,
    Offline,
    Unreadable,
}

/// 조직을 확인하지 못한 까닭과 화면에 보일 글
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Refusal {
    pub reason: Reason,
    pub message: &'static str,
}

impl From<Reason> for Refusal {
    fn from(reason: Reason) -> Self {
        let message = match reason {
            Reason::Expired => text!(
                "로그인이 만료됐거나 올바르지 않습니다. 다시 로그인하세요.",
                "This login has expired or isn't valid. Sign in again."
            ),
            Reason::AccountChanged => text!(
                "다른 계정의 로그인으로 바뀌었습니다. 다시 로그인하세요.",
                "This login now belongs to another account. Sign in again."
            ),
            Reason::Limited => text!(
                "claude.ai가 요청을 잠시 막았습니다. 잠시 뒤 다시 시도하세요.",
                "claude.ai is limiting requests. Try again in a moment."
            ),
            Reason::Forbidden => {
                text!(
                    "claude.ai가 이 로그인의 접근을 거부했습니다. 브라우저에서 조직의 접근 권한을 확인하세요.",
                    "claude.ai denied access for this login. Check your organization access in the browser."
                )
            }
            Reason::Offline => text!(
                "claude.ai에 연결하지 못했습니다. 인터넷 연결을 확인한 뒤 다시 시도하세요.",
                "Couldn't connect to claude.ai. Check your internet connection and try again."
            ),
            Reason::Unreadable => text!(
                "claude.ai의 응답에서 계정을 확인하지 못했습니다. 잠시 뒤 다시 시도하세요.",
                "Couldn't identify the account from claude.ai's response. Try again in a moment."
            ),
        };
        Self { reason, message }
    }
}

/// 조직마다의 주인. 사용량을 볼 가능성이 큰 조직이 먼저다.
/// `known`은 이 로그인을 앞서 확인했을 때의 주인이다.
pub fn organizations(host: &dyn Host, session: &str, known: Option<&Owner>) -> Result<Vec<Owner>, Refusal> {
    let profile = get(host, "account", session)?;
    let email = text(&profile, "email_address");
    let account_id = match text(&profile, "uuid") {
        Some(id) if known.and_then(|known| known.account_id.as_ref()).is_some_and(|known| *known != id) => {
            return Err(Reason::AccountChanged.into());
        }
        Some(id) => id,
        None => known.and_then(|known| known.account_id_if_same(email.as_deref())).ok_or(Reason::Unreadable)?,
    };
    let memberships = profile.get("memberships").and_then(Value::as_array);
    let listed = memberships.map(|all| all.iter().filter_map(|one| Organization::read(one.get("organization")?)));
    let mut found: Vec<Organization> = listed.into_iter().flatten().collect();
    // 계정 응답에 조직이 빠져 있을 때가 있다.
    if found.is_empty() || memberships.is_some_and(|all| all.len() != found.len()) {
        let all = get(host, "organizations", session)?;
        found = all.as_array().ok_or(Reason::Unreadable)?.iter().filter_map(Organization::read).collect();
    }
    if found.is_empty() {
        return Err(Reason::Unreadable.into());
    }
    found.sort_by_key(|organization| organization.rank);
    let mut owners: Vec<Owner> = Vec::new();
    for Organization { id, name, .. } in found {
        if owners.iter().all(|owner| owner.organization_id.as_ref() != Some(&id)) {
            let (account_id, email) = (Some(account_id.clone()), email.clone());
            owners.push(Owner { account_id, organization_id: Some(id), email, organization_name: name });
        }
    }
    Ok(owners)
}

fn get(host: &dyn Host, path: &str, session: &str) -> Result<Value, Refusal> {
    let response = web_get(host, path, session).map_err(|_| Reason::Offline)?;
    body(&response).map_err(|refusal| {
        let reason = match refusal {
            fetch::Refusal::Limited => Reason::Limited,
            fetch::Refusal::LoginExpired => Reason::Expired,
            fetch::Refusal::Forbidden => Reason::Forbidden,
            fetch::Refusal::Other => Reason::Unreadable,
        };
        reason.into()
    })
}

struct Organization {
    id: String,
    name: Option<String>,
    /// 작을수록 먼저. 팀 요금제가 있는 조직, 나머지, 개인 조직 순서다.
    rank: u8,
}

impl Organization {
    /// `/api/organizations`의 항목과 `/api/account`에 든 조직이 같은 모양이다.
    fn read(value: &Value) -> Option<Self> {
        let first = |names: &[&str]| names.iter().find_map(|name| text(value, name));
        let id = text(value, "uuid")?;
        let name = first(&["name", "display_name", "company_name"]);
        let lowered = |names: &[&str]| first(names).map(|value| value.to_lowercase()).unwrap_or_default();
        let plan = lowered(&["plan", "plan_label", "planLabel", "subscription_type", "subscriptionType"]);
        let tier = lowered(&["rate_limit_tier", "rateLimitTier"]);
        let billing = lowered(&["billing_type", "billingType"]);
        // 정해진 값만 본다. 부분 일치는 흔한 글자라 개인 요금제를 팀으로 잘못 본다.
        let is_team =
            value.get("capabilities").and_then(Value::as_array).is_some_and(|all| all.iter().any(|one| one == "raven"))
                || ["team", "enterprise", "claude_team", "claude_enterprise"].contains(&plan.as_str())
                || ["default_raven", "team_", "enterprise_"].iter().any(|start| tier.starts_with(start));
        // 개인 조직은 「이메일's Organization」으로 온다.
        let label = name.as_deref().unwrap_or_default().to_lowercase();
        let is_personal = label.contains('@')
            && (label.contains("'s organization") || label.contains("’s organization"))
            || [&plan, &tier, &billing]
                .iter()
                .any(|value| ["personal", "individual", "consumer"].iter().any(|word| value.contains(word)));
        let rank = if is_team { 0 } else { 2 } + u8::from(is_personal);
        Some(Self { id, name, rank })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn rank(value: Value) -> u8 {
        let mut organization = json!({"uuid": "o"});
        organization.as_object_mut().unwrap().extend(value.as_object().unwrap().clone());
        Organization::read(&organization).unwrap().rank
    }

    #[test]
    fn a_team_comes_before_a_personal_organization() {
        // 실제 응답의 값에서 이름만 바꿨다(2026-10-02).
        let team = json!({"name": "회사", "billing_type": "stripe_subscription", "rate_limit_tier": "default_raven",
            "capabilities": ["chat", "raven", "customer_terms:standard"]});
        let personal = json!({"name": "me@example.com's Organization", "plan": "pro",
            "billing_type": "stripe_subscription", "rate_limit_tier": "default_claude_max_5x", "capabilities": ["chat"]});
        assert_eq!((rank(team), rank(personal)), (0, 3));
        assert_eq!(rank(json!({"plan": " Claude_Enterprise "})), 0);
        assert_eq!(rank(json!({"plan": "teamwork_trial", "rate_limit_tier": "default_claude_ai"})), 2);
        assert_eq!(rank(json!({})), 2);
    }
}
