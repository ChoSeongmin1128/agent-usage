use crate::json::{present, text};
use crate::reading::*;
use crate::time::UnixTime;
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use unicode_normalization::{UnicodeNormalization, char::is_combining_mark};

/// 로그인되어 있지 않은 AGY가 표준 오류에 쓰는 글. 이 뒤로는 로그인할 때까지 기다리기만 한다(1.2.12에서 확인).
pub const SIGN_IN_PROMPT: &str = "Authentication required";
/// 이보다 앞선 AGY는 `-p "/usage"`를 모델에 보내 한도를 쓴다.
pub const FIRST_VERSION_WITH_REPORT: (u32, u32, u32) = (1, 1, 11);

pub fn version(output: &str) -> Option<(u32, u32, u32)> {
    output.split(|character: char| !(character.is_ascii_digit() || character == '.')).find_map(|token| {
        let mut parts = token.split('.').map(|part| part.parse().ok());
        Some((parts.next()??, parts.next()??, parts.next()??))
    })
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReportError {
    /// 보고 대신 모델이 답했다. 한도를 썼을 수 있어 다시 부르면 안 된다.
    ModelAnswered,
    /// AGY가 스스로 실패를 알림
    Failed,
    Unreadable,
}

/// `agy -p /usage --output-format json`의 출력. 문서로 정해진 형식이 아니라 사용량 명령의 답인지 먼저 확인한다.
pub fn usage(report: &Value, fetched_at: UnixTime) -> Result<Reading, ReportError> {
    let is_positive = |value: Option<&Value>| value.and_then(Value::as_f64).is_some_and(|count| count > 0.0);
    if is_positive(report.get("num_turns")) || is_positive(report.pointer("/usage/total_tokens")) {
        return Err(ReportError::ModelAnswered);
    }
    let status = report.get("status").and_then(Value::as_str).ok_or(ReportError::Unreadable)?;
    if status != "SUCCESS" {
        return Err(ReportError::Failed);
    }
    if report.pointer("/command/name").and_then(Value::as_str) != Some("usage") {
        return Err(ReportError::Unreadable);
    }
    let groups = report.pointer("/command/data/groups").and_then(Value::as_array).ok_or(ReportError::Unreadable)?;
    let limits = limits(groups);
    if limits.is_empty() { Err(ReportError::Unreadable) } else { Ok(Reading::new(limits, fetched_at)) }
}

#[derive(Clone, Debug, PartialEq)]
enum Scope {
    Gemini,
    ThirdParty,
    Unknown(String),
}

#[derive(Clone, Debug, PartialEq)]
enum Cadence {
    FiveHour,
    Weekly,
    Unknown(String),
}

impl Cadence {
    fn is_known(&self) -> bool {
        !matches!(self, Self::Unknown(_))
    }
}

struct Lane {
    /// 같은 뜻의 한도면 이름이 바뀌어도 같은 값
    id: String,
    /// 서버가 준 묶음과 한도 식별자
    source: String,
    bucket_id: String,
    scope: Scope,
    cadence: Cadence,
    used: Option<f64>,
    resets_at: Option<UnixTime>,
    order: usize,
}

fn limits(groups: &[Value]) -> Vec<Limit> {
    let mut lanes: BTreeMap<String, Lane> = BTreeMap::new();
    let mut order = 0;
    for group in groups {
        let group_id = first_text(group, &["groupId", "groupID", "id"]);
        let group_name = first_text(group, &["displayName", "name", "label"]);
        for bucket in group.get("buckets").and_then(Value::as_array).into_iter().flatten() {
            let Some(bucket_id) = first_text(bucket, &["bucketId", "bucketID", "id"]) else { continue };
            let lane = lane(group_id.as_deref(), group_name.as_deref(), bucket_id, bucket, order);
            order += 1;
            // 같은 식별자로 두 번 오면 순서와 관계없이 같은 것을 고른다.
            match lanes.get(&lane.source) {
                Some(known) if signature(known) <= signature(&lane) => {}
                _ => _ = lanes.insert(lane.source.clone(), lane),
            }
        }
    }

    let mut by_id: BTreeMap<String, Vec<Lane>> = BTreeMap::new();
    for lane in lanes.into_values() {
        by_id.entry(lane.id.clone()).or_default().push(lane);
    }
    let mut result: Vec<Lane> = Vec::new();
    for (id, mut group) in by_id {
        group.sort_by_key(|lane| (usual_bucket(&id) != Some(&lane.bucket_id.to_lowercase()), lane.source.clone()));
        for (index, mut lane) in group.into_iter().enumerate() {
            if index > 0 {
                lane.id = format!("{id}.collision.{}", digest(&lane.source));
            }
            result.push(lane);
        }
    }
    result.sort_by_key(|lane| lane.order);
    result.into_iter().map(Lane::into_limit).collect()
}

fn lane(group_id: Option<&str>, group_name: Option<&str>, bucket_id: String, bucket: &Value, order: usize) -> Lane {
    let bucket_name = first_text(bucket, &["displayName", "name", "label"]);
    let scope = scope(group_id, group_name, &bucket_id, bucket_name.as_deref());
    let cadence = cadence(bucket, &bucket_id, bucket_name.as_deref());
    let group = match (group_id, group_name) {
        (Some(id), _) => format!("id:{id}"),
        (None, Some(name)) => format!("label:{name}"),
        (None, None) => "ungrouped".into(),
    };
    let source = format!("{group}\u{1f}{bucket_id}");
    let id = match (&scope, &cadence) {
        (Scope::Gemini, Cadence::FiveHour) => "gemini.fiveHour".into(),
        (Scope::Gemini, Cadence::Weekly) => "gemini.weekly".into(),
        (Scope::ThirdParty, Cadence::FiveHour) => "thirdParty.fiveHour".into(),
        (Scope::ThirdParty, Cadence::Weekly) => "thirdParty.weekly".into(),
        _ => format!("unknown.{}", digest(&source)),
    };
    Lane { id, source, bucket_id, scope, cadence, used: used_percent(bucket), resets_at: resets_at(bucket), order }
}

impl Lane {
    fn into_limit(self) -> Limit {
        let group = match &self.scope {
            Scope::Gemini => "Gemini",
            Scope::ThirdParty => text!("Claude와 GPT", "Claude and GPT"),
            Scope::Unknown(name) => name.as_str(),
        };
        let (period, name) = match &self.cadence {
            Cadence::FiveHour => (Some(FIVE_HOURS), text!("5시간", "5-hour")),
            Cadence::Weekly => (Some(WEEK), text!("주간", "Weekly")),
            Cadence::Unknown(name) => (None, name.as_str()),
        };
        LimitParts {
            service: Service::Antigravity,
            scope: &self.id,
            period,
            unknown_period: "unknown",
            title: format!("{group} {name}"),
            short_title: None,
            used: self.used,
            resets_at: self.resets_at,
            is_base: self.scope == Scope::Gemini && self.cadence.is_known(),
            is_identifiable: true,
        }
        .build()
    }
}

fn scope(group_id: Option<&str>, group_name: Option<&str>, bucket_id: &str, bucket_name: Option<&str>) -> Scope {
    const SHARED: [&str; 11] =
        ["gemini", "models", "model", "quota", "quotas", "3p", "third", "party", "claude", "gpt", "and"];
    let is_grouped = group_id.is_some() || group_name.is_some();
    let words = words(if is_grouped { [group_id, group_name] } else { [Some(bucket_id), bucket_name] });
    let has = |word: &str| words.iter().any(|known| known == word);
    let is_third_party =
        has("3p") || has("claude") || has("gpt") || words.windows(2).any(|pair| pair == ["third", "party"]);
    // 모델 하나만 가리키는 묶음을 전체 묶음으로 잘못 합치지 않는다.
    if !is_grouped || words.iter().all(|word| SHARED.contains(&word.as_str())) {
        if has("gemini") {
            return Scope::Gemini;
        }
        if is_third_party {
            return Scope::ThirdParty;
        }
    }
    Scope::Unknown(group_name.or(group_id).unwrap_or(text!("한도", "Limit")).to_owned())
}

fn cadence(bucket: &Value, bucket_id: &str, bucket_name: Option<&str>) -> Cadence {
    if present(bucket, "window").is_some() {
        let window = text(bucket, "window").unwrap_or_else(|| text!("주기 모름", "unknown period").into());
        return known_cadence(&window).unwrap_or(Cadence::Unknown(window));
    }
    known_cadence(bucket_id)
        .or_else(|| bucket_name.and_then(known_cadence))
        .unwrap_or_else(|| Cadence::Unknown(bucket_name.unwrap_or(bucket_id).to_owned()))
}

fn known_cadence(value: &str) -> Option<Cadence> {
    let words = words([Some(value), None]);
    let has = |word: &str| words.iter().any(|known| known == word);
    if has("weekly") || has("week") || has("7d") {
        return Some(Cadence::Weekly);
    }
    let is_five_hours = words.windows(2).any(|pair| pair == ["5", "hour"] || pair == ["five", "hour"]);
    let is_session = words
        .iter()
        .position(|word| word == "session")
        .is_some_and(|index| words[index + 1..].iter().all(|word| word == "limit" || word == "quota"));
    (has("5h") || is_five_hours || is_session).then_some(Cadence::FiveHour)
}

/// 0부터 1까지의 남은 비율만 믿는다. 꺼진 한도와 읽지 못한 한도는 값을 비운다.
fn used_percent(bucket: &Value) -> Option<f64> {
    match present(bucket, "disabled") {
        Some(Value::Bool(false)) | None => {}
        Some(_) => return None,
    }
    let direct = present(bucket, "remainingFraction").or_else(|| present(bucket, "remaining_fraction"));
    let fraction = direct.or_else(|| {
        let remaining = present(bucket, "remaining")?;
        present(remaining, "remainingFraction").or_else(|| {
            (text(remaining, "case").as_deref() == Some("remainingFraction")).then(|| remaining.get("value"))?
        })
    })?;
    fraction.as_f64().filter(|fraction| (0.0..=1.0).contains(fraction)).map(|fraction| (1.0 - fraction) * 100.0)
}

fn resets_at(bucket: &Value) -> Option<UnixTime> {
    let value = present(bucket, "resetTime").or_else(|| present(bucket, "reset_time"))?;
    match value.as_str() {
        Some(text) => {
            UnixTime::parse(text).or_else(|| text.trim().parse().ok().and_then(UnixTime::from_seconds_or_millis))
        }
        None => value.as_f64().and_then(UnixTime::from_seconds_or_millis),
    }
}

fn usual_bucket(id: &str) -> Option<&'static str> {
    match id {
        "gemini.fiveHour" => Some("gemini-5h"),
        "gemini.weekly" => Some("gemini-weekly"),
        "thirdParty.fiveHour" => Some("3p-5h"),
        "thirdParty.weekly" => Some("3p-weekly"),
        _ => None,
    }
}

fn signature(lane: &Lane) -> String {
    format!("{:?}\u{1f}{:?}", lane.used, lane.resets_at)
}

fn first_text(value: &Value, keys: &[&str]) -> Option<String> {
    keys.iter().find_map(|key| text(value, key))
}

fn words(values: [Option<&str>; 2]) -> Vec<String> {
    let folded = |value: &str| -> String {
        value.nfd().filter(|character| !is_combining_mark(*character)).collect::<String>().to_lowercase()
    };
    values
        .into_iter()
        .flatten()
        .flat_map(|value| {
            folded(value)
                .split(|character: char| !character.is_alphanumeric())
                .filter(|word| !word.is_empty())
                .map(str::to_owned)
                .collect::<Vec<_>>()
        })
        .collect()
}

fn digest(value: &str) -> String {
    Sha256::digest(value).iter().map(|byte| format!("{byte:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const NOW: UnixTime = UnixTime(1_790_000_000.0);

    fn read(groups: Value) -> Result<Reading, ReportError> {
        let report = json!({"status": "SUCCESS", "command": {"name": "usage", "data": {"groups": groups}}});
        usage(&report, NOW)
    }

    fn rows(groups: Value) -> Vec<String> {
        let limits = read(groups).unwrap().limits;
        limits.iter().map(|limit| format!("{}={:?}", limit.title, limit.used_percent)).collect()
    }

    fn bucket(id: &str, window: &str, fraction: f64) -> Value {
        json!({"id": id, "window": window, "remaining_fraction": fraction})
    }

    #[test]
    fn a_model_answer_is_never_taken_for_a_report() {
        for report in
            [json!({"status": "SUCCESS", "num_turns": 1}), json!({"status": "SUCCESS", "usage": {"total_tokens": 12}})]
        {
            assert_eq!(usage(&report, NOW), Err(ReportError::ModelAnswered));
        }
        assert_eq!(usage(&json!({"status": "SUCCESS", "num_turns": true}), NOW), Err(ReportError::Unreadable));
    }

    #[test]
    fn failures_and_other_answers_are_told_apart() {
        assert_eq!(usage(&json!({"status": "ERROR"}), NOW), Err(ReportError::Failed));
        let other = json!({"status": "SUCCESS", "command": {"name": "help", "data": {"groups": []}}});
        assert_eq!(usage(&other, NOW), Err(ReportError::Unreadable));
        assert_eq!(read(json!([])), Err(ReportError::Unreadable));
        assert_eq!(read(json!([{"name": "Gemini"}])), Err(ReportError::Unreadable));
    }

    #[test]
    fn the_window_field_wins_over_names() {
        assert_eq!(
            rows(json!([{"name": "Gemini Models", "buckets": [bucket("gemini-5h", "weekly", 0.25)]}])),
            ["Gemini 주간=Some(75.0)"]
        );
        assert_eq!(
            rows(json!([{"buckets": [{"id": "3p-session-limit", "remaining_fraction": 1}]}])),
            ["Claude와 GPT 5시간=Some(0.0)"]
        );
    }

    #[test]
    fn a_single_model_group_is_not_merged_into_the_shared_group() {
        let limits = read(json!([
            {"name": "Gemini 3 Ultra", "buckets": [bucket("a", "weekly", 0.5)]},
            {"name": "Gemini Models", "buckets": [bucket("b", "weekly", 0.5)]},
        ]))
        .unwrap()
        .limits;
        assert_eq!(limits[0].title, "Gemini 3 Ultra 주간");
        assert_ne!(limits[0].id, limits[1].id);
    }

    #[test]
    fn values_outside_the_range_are_empty_not_zero() {
        for value in [json!(1.2), json!(-0.1), json!("0.5"), json!(true)] {
            let groups =
                json!([{"name": "Gemini", "buckets": [{"id": "x", "window": "weekly", "remaining_fraction": value}]}]);
            assert_eq!(rows(groups), ["Gemini 주간=None"]);
        }
        let disabled = json!([{"name": "Gemini", "buckets": [
            {"id": "x", "window": "weekly", "remaining_fraction": 0.5, "disabled": true}]}]);
        assert_eq!(rows(disabled), ["Gemini 주간=None"]);
    }

    #[test]
    fn nested_remaining_values_are_read() {
        for remaining in [json!({"remainingFraction": 0.5}), json!({"case": "remainingFraction", "value": 0.5})] {
            let groups = json!([{"name": "Gemini", "buckets": [{"id": "x", "window": "5h", "remaining": remaining}]}]);
            assert_eq!(rows(groups), ["Gemini 5시간=Some(50.0)"]);
        }
    }

    #[test]
    fn reset_times_accept_text_seconds_and_millis() {
        for value in
            [json!("2026-09-21T14:13:20Z"), json!(1_790_000_000), json!(1_790_000_000_000_i64), json!("1790000000")]
        {
            let groups = json!([{"name": "Gemini", "buckets": [
                {"id": "x", "window": "weekly", "remaining_fraction": 1, "reset_time": value}]}]);
            assert_eq!(read(groups).unwrap().limits[0].resets_at, Some(NOW), "{value}");
        }
    }

    #[test]
    fn colliding_limits_keep_the_usual_bucket_whatever_the_order() {
        let ids = |buckets: Vec<Value>| {
            let mut ids: Vec<_> = read(json!([{"name": "Gemini", "buckets": buckets}]))
                .unwrap()
                .limits
                .into_iter()
                .map(|limit| (limit.used_percent.map(|used| used as i64), limit.id))
                .collect();
            ids.sort();
            ids
        };
        let (usual, extra) = (bucket("gemini-weekly", "weekly", 0.9), bucket("another", "weekly", 0.1));
        let forward = ids(vec![usual.clone(), extra.clone()]);
        assert_eq!(forward, ids(vec![extra, usual]));
        assert_eq!(forward[0].1, "quota%2Dv1/antigravity/gemini%2Eweekly/604800");
        assert!(forward[1].1.contains("collision"));
    }

    #[test]
    fn only_known_gemini_periods_fill_the_main_columns() {
        let groups = json!([
            {"name": "Gemini", "buckets": [bucket("gemini-5h", "5h", 0.5), bucket("gemini-month", "monthly", 0.5)]},
            {"name": "3p", "buckets": [bucket("3p-5h", "5h", 0.5)]},
        ]);
        let base: Vec<_> = read(groups).unwrap().limits.into_iter().map(|limit| (limit.title, limit.is_base)).collect();
        assert_eq!(
            base.iter().filter(|(_, is_base)| *is_base).map(|(title, _)| title).collect::<Vec<_>>(),
            ["Gemini 5시간"]
        );
        assert_eq!(base.len(), 3);
    }

    #[test]
    fn reads_versions_and_compares_them_as_numbers() {
        assert_eq!(version("agy version 1.2.12 (abc)\n"), Some((1, 2, 12)));
        assert_eq!(version("dev"), None);
        assert!(version("1.1.9").unwrap() < FIRST_VERSION_WITH_REPORT);
        assert!(version("1.1.11").unwrap() >= FIRST_VERSION_WITH_REPORT);
    }
}
