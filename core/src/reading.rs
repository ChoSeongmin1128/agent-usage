use crate::schedule::RESET_GRACE;
use crate::time::UnixTime;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

pub const FIVE_HOURS: i64 = 18_000;
pub const WEEK: i64 = 604_800;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Service {
    Claude,
    Codex,
    Antigravity,
}

impl Service {
    pub fn name(self) -> &'static str {
        match self {
            Self::Claude => "Claude",
            Self::Codex => "Codex",
            Self::Antigravity => "Antigravity",
        }
    }

    pub fn key(self) -> &'static str {
        match self {
            Self::Claude => "claude",
            Self::Codex => "codex",
            Self::Antigravity => "antigravity",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Limit {
    /// 순서나 이름이 바뀌어도 같은 한도를 가리키는 값
    pub id: String,
    pub title: String,
    pub short_title: String,
    /// 화면의 5시간, 주간 칸에 나올 한도. AGY는 Gemini 묶음이다.
    pub is_base: bool,
    pub period_seconds: Option<i64>,
    /// 읽지 못했으면 None
    pub used_percent: Option<f64>,
    pub resets_at: Option<UnixTime>,
    /// 서버가 준 식별자가 분명해 알림을 걸 수 있는지
    pub is_identifiable: bool,
}

impl Limit {
    fn has_ended(&self, now: UnixTime) -> bool {
        self.resets_at.is_some_and(|reset| reset <= now)
    }
}

/// 추가 사용 금액. 단위는 통화의 가장 작은 단위다.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct ExtraUsage {
    pub is_enabled: bool,
    pub used: f64,
    /// None이면 한도 없음
    pub limit: Option<f64>,
    pub is_depleted: bool,
    pub currency: String,
    pub decimal_places: u32,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Credits {
    pub has_credits: bool,
    pub is_unlimited: bool,
    pub balance: Option<f64>,
}

/// 초기화권 하나로 다시 차는 한도
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CreditScope {
    All,
    FiveHour,
    Weekly,
    #[default]
    Unknown,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct CreditKind {
    pub scope: CreditScope,
    pub count: u32,
    pub expires_at: Option<UnixTime>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct ResetCredits {
    pub count: u32,
    /// 가장 먼저 만료되는 시각
    pub expires_at: Option<UnixTime>,
    pub observed_at: UnixTime,
    /// 다시 채우는 한도마다 하나씩. 먼저 만료되는 것이 앞이다.
    #[serde(default)]
    pub kinds: Vec<CreditKind>,
}

impl ResetCredits {
    /// 서버가 개수만 알려 준 나머지는 무엇을 채우는지 모르는 것으로 센다.
    pub fn new(count: u32, listed: impl IntoIterator<Item = CreditKind>, observed_at: UnixTime) -> Self {
        let mut kinds: Vec<CreditKind> = Vec::new();
        let mut add = |new: CreditKind| match kinds.iter_mut().find(|kind| kind.scope == new.scope) {
            // 다 쓴 것의 만료 시각이 남은 것의 만료로 보이지 않게 한다.
            _ if new.count == 0 => {}
            Some(kind) => {
                kind.count += new.count;
                kind.expires_at = earliest(kind.expires_at, new.expires_at);
            }
            None => kinds.push(new),
        };
        let mut left = count;
        for kind in listed {
            let count = kind.count.min(left);
            left -= count;
            add(CreditKind { count, ..kind });
        }
        add(CreditKind { scope: CreditScope::Unknown, count: left, expires_at: None });
        let order = |kind: &CreditKind| kind.expires_at.map_or(f64::INFINITY, |end| end.0);
        kinds.sort_by(|first, second| order(first).total_cmp(&order(second)));
        let expires_at = kinds.first().and_then(|kind| kind.expires_at);
        Self { count, expires_at, observed_at, kinds }
    }

    /// 만료된 것이 섞인 묶음은 몇 개가 남았는지 알 수 없어 뺀다. 남는 것이 없으면 None이다.
    fn without_ended(self, now: UnixTime) -> Option<Self> {
        let is_left = |end: Option<UnixTime>| end.is_none_or(|end| end > now);
        // 이 판보다 먼저 적힌 기록에는 종류가 없다.
        if self.kinds.is_empty() || is_left(self.expires_at) {
            return is_left(self.expires_at).then_some(self);
        }
        let left: Vec<_> = self.kinds.into_iter().filter(|kind| is_left(kind.expires_at)).collect();
        let count = left.iter().map(|kind| kind.count).sum();
        (count > 0).then(|| Self::new(count, left, self.observed_at))
    }
}

fn earliest(first: Option<UnixTime>, second: Option<UnixTime>) -> Option<UnixTime> {
    first.into_iter().chain(second).reduce(UnixTime::earlier)
}

/// 계정 하나에서 한 번 읽은 사용량
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Reading {
    pub limits: Vec<Limit>,
    pub plan: Option<String>,
    pub reset_credits: Option<ResetCredits>,
    pub extra_usage: Option<ExtraUsage>,
    pub credits: Option<Credits>,
    /// 서버가 알려 준 계정 전체 제한 이유
    pub restriction: Option<String>,
    pub fetched_at: UnixTime,
}

impl Reading {
    /// 읽은 뒤에 초기화된 한도가 있으면 지금 값이 아니다.
    pub fn was_reset_before(&self, now: UnixTime) -> bool {
        self.limits
            .iter()
            .filter_map(|limit| limit.resets_at)
            .any(|reset| reset > self.fetched_at && now.since(reset) >= RESET_GRACE)
    }

    /// 기간이 끝난 한도가 있어 값의 일부가 지난 기간의 것인지
    pub fn has_ended_limits(&self, now: UnixTime) -> bool {
        self.limits.iter().any(|limit| limit.has_ended(now))
    }

    /// 지금 보여도 되는 값만 남긴다. 기간이 끝난 한도와 만료된 초기화권은 다시 물을 때까지 모르는 것이다.
    pub fn without_ended(mut self, now: UnixTime) -> Self {
        for limit in self.limits.iter_mut().filter(|limit| limit.has_ended(now)) {
            limit.used_percent = None;
        }
        self.reset_credits = self.reset_credits.and_then(|credits| credits.without_ended(now));
        self
    }

    pub fn new(limits: Vec<Limit>, fetched_at: UnixTime) -> Self {
        Self {
            limits: without_conflicts(limits),
            plan: None,
            reset_credits: None,
            extra_usage: None,
            credits: None,
            restriction: None,
            fetched_at,
        }
    }
}

/// 응답은 왔지만 사용량을 하나도 읽지 못함
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Unreadable;

pub(crate) struct LimitParts<'a> {
    pub service: Service,
    pub scope: &'a str,
    pub period: Option<i64>,
    pub unknown_period: &'a str,
    pub title: String,
    pub short_title: Option<String>,
    pub used: Option<f64>,
    pub resets_at: Option<UnixTime>,
    pub is_base: bool,
    pub is_identifiable: bool,
}

impl LimitParts<'_> {
    pub fn build(self) -> Limit {
        let period = self.period.map_or(self.unknown_period.to_owned(), |seconds| seconds.to_string());
        let id = ["quota-v1", self.service.key(), self.scope, &period].map(percent_encoded).join("/");
        Limit {
            id,
            short_title: self.short_title.unwrap_or_else(|| self.title.clone()),
            title: self.title,
            is_base: self.is_base,
            period_seconds: self.period,
            used_percent: self.used.filter(|used| used.is_finite() && *used >= 0.0).map(|used| used.min(100.0)),
            resets_at: self.resets_at,
            is_identifiable: self.is_identifiable,
        }
    }
}

/// 이름과 길이로 부르는 한도 주기
pub fn period_title(seconds: i64) -> String {
    match seconds {
        WEEK => text!("주간", "Weekly").into(),
        _ if seconds % 86_400 == 0 => message!("{}일", "{}-day", seconds / 86_400),
        _ if seconds % 3_600 == 0 => message!("{}시간", "{}-hour", seconds / 3_600),
        _ if seconds % 60 == 0 => message!("{}분", "{}-minute", seconds / 60),
        _ => message!("{seconds}초", "{seconds}-second"),
    }
}

fn percent_encoded(value: &str) -> String {
    value.bytes().fold(String::new(), |mut result, byte| {
        if byte.is_ascii_alphanumeric() {
            result.push(byte as char);
        } else {
            result.push_str(&format!("%{byte:02X}"));
        }
        result
    })
}

/// 서버가 같은 식별자로 서로 다른 한도를 보내면 어느 값인지 알 수 없어 값을 비운다.
fn without_conflicts(limits: Vec<Limit>) -> Vec<Limit> {
    let mut counts: HashMap<String, usize> = HashMap::new();
    for limit in &limits {
        *counts.entry(limit.id.clone()).or_default() += 1;
    }
    let mut result: Vec<Limit> = Vec::new();
    for limit in limits {
        if result.iter().any(|known| known.id == limit.id) {
            continue;
        }
        result.push(if counts[&limit.id] == 1 {
            limit
        } else {
            Limit { used_percent: None, resets_at: None, is_identifiable: false, ..limit }
        });
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_periods_by_their_length() {
        for (seconds, title) in [(18_000, "5시간"), (604_800, "주간"), (2_592_000, "30일"), (900, "15분"), (61, "61초")]
        {
            assert_eq!(period_title(seconds), title);
        }
    }

    #[test]
    fn what_ended_is_unknown_until_it_is_read_again() {
        let (past, now, later) = (UnixTime(1_000.0), UnixTime(2_000.0), UnixTime(3_000.0));
        let limit = |id: &str, resets_at| Limit {
            id: id.into(),
            title: "".into(),
            short_title: "".into(),
            is_base: true,
            period_seconds: None,
            used_percent: Some(100.0),
            resets_at,
            is_identifiable: true,
        };
        let kind = |scope, count, expires_at| CreditKind { scope, count, expires_at };
        let read = |kinds: Vec<CreditKind>| {
            let mut reading = Reading::new(vec![], past);
            reading.limits = vec![limit("ended", Some(past)), limit("going", Some(later)), limit("endless", None)];
            let count = kinds.iter().map(|kind| kind.count).sum();
            reading.reset_credits = Some(ResetCredits::new(count, kinds, past));
            assert!(reading.has_ended_limits(now) && !reading.has_ended_limits(UnixTime(500.0)));
            reading.without_ended(now)
        };
        let reading = read(vec![kind(CreditScope::All, 2, Some(past)), kind(CreditScope::FiveHour, 1, Some(later))]);
        let used: Vec<_> = reading.limits.iter().map(|limit| limit.used_percent).collect();
        assert_eq!(used, [None, Some(100.0), Some(100.0)]);
        let credits = reading.reset_credits.unwrap();
        assert_eq!((credits.count, credits.expires_at, credits.kinds.len()), (1, Some(later), 1));
        assert_eq!(read(vec![kind(CreditScope::All, 2, Some(past))]).reset_credits, None);
        assert_eq!(read(vec![kind(CreditScope::All, 2, None)]).reset_credits.unwrap().count, 2);
    }
}
