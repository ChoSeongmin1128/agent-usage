use crate::json::{flag, items, number, present, text, time};
use crate::reading::*;
use crate::time::UnixTime;
use serde_json::Value;
use std::collections::HashMap;
use unicode_normalization::UnicodeNormalization;

struct Window {
    used: Option<f64>,
    resets_at: Option<UnixTime>,
}

/// claude.ai와 OAuth 사용량 응답. 두 곳의 모양이 같다.
pub fn usage(response: &Value, fetched_at: UnixTime) -> Result<Reading, Unreadable> {
    // 한도가 없는 요금제도 칸은 비워서 온다. 아는 칸이 하나도 없으면 사용량이 아닌 응답이다.
    const KNOWN: [&str; 6] = ["five_hour", "seven_day", "seven_day_sonnet", "seven_day_opus", "limits", "extra_usage"];
    if !KNOWN.iter().any(|key| response.get(key).is_some()) {
        return Err(Unreadable);
    }
    let scoped = items(response, "limits");
    let session = base_window(response, "five_hour", "session", scoped);
    let weekly = base_window(response, "seven_day", "weekly_all", scoped);
    let models = model_limits(response, scoped);
    let is_malformed = ["five_hour", "seven_day", "seven_day_sonnet", "seven_day_opus"]
        .iter()
        .any(|key| present(response, key).is_some_and(|window| usage_percent(window, "utilization").is_none()));
    let is_readable = |window: &Option<Window>| window.as_ref().is_some_and(|window| window.used.is_some());
    if is_malformed && !is_readable(&session) && !is_readable(&weekly) && models.is_empty() && scoped.is_empty() {
        return Err(Unreadable);
    }

    let mut limits = Vec::new();
    for (window, scope, period, title) in [
        (session, "five_hour", FIVE_HOURS, text!("5시간", "5-hour")),
        (weekly, "seven_day", WEEK, text!("주간", "Weekly")),
    ] {
        let Some(window) = window else { continue };
        limits.push(
            LimitParts {
                service: Service::Claude,
                scope,
                period: Some(period),
                unknown_period: "unknown",
                title: title.into(),
                short_title: None,
                used: window.used,
                resets_at: window.resets_at,
                is_base: true,
                is_identifiable: true,
            }
            .build(),
        );
    }
    limits.extend(models);

    let mut reading = Reading::new(limits, fetched_at);
    reading.extra_usage = extra_usage(response.get("extra_usage"));
    reading.reset_credits = response.get("cedar_ember").and_then(|grants| reset_credits(grants, fetched_at));
    Ok(reading)
}

/// 전용 필드가 없으면 서버가 그리라고 주는 목록에서 같은 창을 찾는다. 왔지만 읽지 못한 창은 값이 빈 한도로 남긴다.
fn base_window(response: &Value, key: &str, kind: &str, scoped: &[Value]) -> Option<Window> {
    let own = present(response, key);
    if let Some(window) = own
        && let Some(used) = usage_percent(window, "utilization")
    {
        return Some(Window { used: Some(used), resets_at: time(window, "resets_at") });
    }
    let listed = scoped
        .iter()
        .find(|limit| text(limit, "kind").as_deref() == Some(kind) && scope_name(limit).is_none())
        .and_then(|limit| {
            Some(Window { used: Some(usage_percent(limit, "percent")?), resets_at: time(limit, "resets_at") })
        });
    listed.or_else(|| own.map(|window| Window { used: None, resets_at: time(window, "resets_at") }))
}

fn usage_percent(value: &Value, key: &str) -> Option<f64> {
    number(value, key).filter(|used| *used >= 0.0)
}

struct ModelWindow {
    name: String,
    /// 서버가 준 모델 식별자. 없을 때가 있다.
    source: Option<String>,
    used: f64,
    resets_at: Option<UnixTime>,
}

/// 한도가 걸린 모델이나 사용처. (식별자, 이름)
fn scope_name(limit: &Value) -> Option<(Option<String>, Option<String>)> {
    let scope = present(limit, "scope")?;
    let read = |key| present(scope, key).map(|value| (text(value, "id"), text(value, "display_name")));
    let named = |value: &(Option<String>, Option<String>)| value.0.is_some() || value.1.is_some();
    let model = read("model").filter(named);
    let surface = read("surface").filter(named);
    match (model, surface) {
        (Some((id, Some(name))), _) => Some((id, Some(name))),
        // 모델 식별자와 겹치지 않게 사용처를 구분한다.
        (_, Some((id, name))) => Some((id.map(|id| format!("surface:{id}")), name)),
        (model, None) => model,
    }
}

fn model_limits(response: &Value, scoped: &[Value]) -> Vec<Limit> {
    let mut windows: Vec<ModelWindow> = scoped
        .iter()
        .filter(|limit| text(limit, "kind").as_deref() == Some("weekly_scoped"))
        .filter(|limit| text(limit, "group").is_none_or(|group| group == "weekly"))
        .filter_map(|limit| {
            let (source, name) = scope_name(limit)?;
            let name = name?;
            let covers_all = |value: &str| {
                let slug = slug(value);
                slug == "all-models" || slug.ends_with("-all-models")
            };
            if slug(&name) == "all-models" || source.as_deref().is_some_and(covers_all) {
                return None;
            }
            Some(ModelWindow { name, source, used: number(limit, "percent")?, resets_at: time(limit, "resets_at") })
        })
        .collect();

    let covered = windows
        .iter()
        .map(|window| format!("{} {}", window.source.as_deref().unwrap_or_default(), window.name).to_lowercase())
        .collect::<Vec<_>>()
        .join(" ");
    for (key, name, source) in
        [("seven_day_sonnet", "Sonnet", "legacy-seven-day-sonnet"), ("seven_day_opus", "Opus", "legacy-seven-day-opus")]
    {
        let Some(window) = present(response, key) else { continue };
        let Some(used) = usage_percent(window, "utilization") else { continue };
        if !covered.contains(&name.to_lowercase()) {
            windows.push(ModelWindow {
                name: name.into(),
                source: Some(source.into()),
                used,
                resets_at: time(window, "resets_at"),
            });
        }
    }

    let mut names: HashMap<String, usize> = HashMap::new();
    for window in &windows {
        *names.entry(canonical_name(&window.name)).or_default() += 1;
    }
    windows
        .into_iter()
        .map(|window| {
            let name = canonical_name(&window.name);
            let scope = window.source.as_ref().map_or(format!("model-name:{name}"), |id| format!("model:{id}"));
            LimitParts {
                service: Service::Claude,
                scope: &scope,
                period: Some(WEEK),
                unknown_period: "unknown",
                title: message!("{} 주간", "{} weekly", window.name),
                short_title: Some(window.name),
                used: Some(window.used),
                resets_at: window.resets_at,
                is_base: false,
                is_identifiable: window.source.is_some() || names[&name] == 1,
            }
            .build()
        })
        .collect()
}

fn canonical_name(name: &str) -> String {
    name.trim().nfc().collect::<String>().to_lowercase()
}

fn slug(value: &str) -> String {
    value
        .to_lowercase()
        .split(|character: char| !character.is_alphanumeric())
        .filter(|part| !part.is_empty())
        .collect::<Vec<_>>()
        .join("-")
}

/// 항목이 왔지만 읽지 못하면 None이다. 꺼짐으로 보지 않는다.
fn extra_usage(value: Option<&Value>) -> Option<ExtraUsage> {
    let value = value?;
    if value.is_null() {
        return None;
    }
    let disabled = ExtraUsage {
        is_enabled: false,
        used: 0.0,
        limit: None,
        is_depleted: false,
        currency: "USD".into(),
        decimal_places: 2,
    };
    if !flag(value, "is_enabled")? {
        return Some(disabled);
    }
    let amount = |key| number(value, key).filter(|amount| *amount >= 0.0);
    let limit = match value.get("monthly_limit")? {
        Value::Null => None,
        _ => Some(amount("monthly_limit")?),
    };
    let decimal_places = match present(value, "decimal_places") {
        Some(places) => u32::try_from(places.as_i64()?).ok().filter(|places| *places <= 308)?,
        None => 2,
    };
    Some(ExtraUsage {
        is_enabled: true,
        used: amount("used_credits")?,
        limit,
        is_depleted: flag(value, "spend_limit_reached").unwrap_or(false),
        currency: text(value, "currency").unwrap_or(disabled.currency),
        decimal_places,
    })
}

/// 한도 초기화권. 하나라도 확실하지 않으면 개수를 말하지 않는다.
pub fn reset_credits(grants: &Value, now: UnixTime) -> Option<ResetCredits> {
    if !flag(grants, "eligible")? {
        return None;
    }
    let is_malformed = |key| present(grants, key).is_some_and(|value| !value.is_array());
    if is_malformed("grants") || is_malformed("exhausted") {
        return None;
    }
    let entries = items(grants, "grants");
    let exhausted = items(grants, "exhausted");
    if (entries.is_empty() && exhausted.is_empty()) || !exhausted.iter().all(Value::is_object) {
        return None;
    }

    let mut seen: HashMap<String, &Value> = HashMap::new();
    let mut count: u32 = 0;
    let mut kinds = Vec::new();
    for grant in entries {
        let id = text(grant, "id")?;
        if let Some(previous) = seen.insert(id, grant) {
            if previous != grant {
                return None;
            }
            continue;
        }
        let date = |key| match present(grant, key) {
            Some(value) => UnixTime::parse(value.as_str()?).map(Some),
            None => Some(None),
        };
        let (starts_at, ends_at) = (date("starts_at")?, date("ends_at")?);
        let is_paused = match present(grant, "paused") {
            Some(value) => value.as_bool()?,
            None => false,
        };
        if is_paused || starts_at.is_some_and(|start| start > now) || ends_at.is_some_and(|end| end <= now) {
            continue;
        }
        let left = u32::try_from(grant.get("resets_left")?.as_i64()?).ok()?;
        count = count.checked_add(left)?;
        kinds.push(CreditKind { scope: scope(grant), count: left, expires_at: ends_at });
    }
    Some(ResetCredits::new(count, kinds, now))
}

fn scope(grant: &Value) -> CreditScope {
    // 주간을 다시 채우지 않고 쓴 만큼만 돌려주는 것이 있다.
    if flag(grant, "gives_back_weekly") == Some(true) {
        return CreditScope::Unknown;
    }
    let clears = |key: &str| items(grant, "clears").iter().any(|name| name.as_str() == Some(key));
    match (clears("five_hour"), clears("seven_day")) {
        (true, true) => CreditScope::All,
        (true, false) => CreditScope::FiveHour,
        (false, true) => CreditScope::Weekly,
        (false, false) => CreditScope::Unknown,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const NOW: UnixTime = UnixTime(1_790_000_000.0);

    fn rows(response: Value) -> Vec<String> {
        let reading = usage(&response, NOW).unwrap();
        reading.limits.iter().map(|limit| format!("{}={:?}", limit.title, limit.used_percent)).collect()
    }

    #[test]
    fn an_unreadable_session_window_stays_empty_instead_of_showing_the_weekly_value() {
        assert_eq!(
            rows(json!({"five_hour": {"utilization": "many"}, "seven_day": {"utilization": 41}})),
            ["5시간=None", "주간=Some(41.0)"]
        );
    }

    #[test]
    fn negative_usage_is_not_read_as_zero() {
        assert_eq!(usage(&json!({"five_hour": {"utilization": -1}}), NOW), Err(Unreadable));
    }

    #[test]
    fn an_answer_that_is_not_usage_is_not_read_as_an_empty_plan() {
        for response in [json!({"error": "temporary"}), json!({}), json!([]), json!("ok")] {
            assert_eq!(usage(&response, NOW), Err(Unreadable));
        }
    }

    #[test]
    fn a_plan_without_windows_is_readable() {
        assert_eq!(rows(json!({"five_hour": null, "seven_day": null})), Vec::<String>::new());
    }

    #[test]
    fn numeric_text_and_unix_reset_times_are_read() {
        let reading = usage(&json!({"five_hour": {"utilization": "24.5", "resets_at": 1_790_003_600}}), NOW).unwrap();
        assert_eq!(reading.limits[0].used_percent, Some(24.5));
        assert_eq!(reading.limits[0].resets_at, Some(UnixTime(1_790_003_600.0)));
    }

    fn scoped(id: Value, name: &str, percent: f64) -> Value {
        json!({"kind": "weekly_scoped", "group": "weekly", "percent": percent,
               "scope": {"model": {"id": id, "display_name": name}}})
    }

    #[test]
    fn legacy_model_fields_fill_in_only_models_the_list_does_not_cover() {
        assert_eq!(
            rows(json!({
                "limits": [scoped(json!("claude-sonnet-5"), "Sonnet", 10.0)],
                "seven_day_sonnet": {"utilization": 90}, "seven_day_opus": {"utilization": 20}
            })),
            ["Sonnet 주간=Some(10.0)", "Opus 주간=Some(20.0)"]
        );
    }

    #[test]
    fn model_identity_survives_a_new_label() {
        let id = |name| usage(&json!({"limits": [scoped(json!("m1"), name, 1.0)]}), NOW).unwrap().limits[0].id.clone();
        assert_eq!(id("Fable"), id("Fable 2"));
    }

    #[test]
    fn a_name_identifies_a_model_only_when_it_is_unique() {
        let limits = |values: Vec<Value>| usage(&json!({"limits": values}), NOW).unwrap().limits;
        let unique = limits(vec![scoped(Value::Null, "Fable", 7.0)]);
        assert!(unique[0].is_identifiable);
        let ambiguous = limits(vec![scoped(Value::Null, "Fable", 7.0), scoped(Value::Null, " fable ", 9.0)]);
        assert_eq!(ambiguous.len(), 1);
        assert!(!ambiguous[0].is_identifiable);
        assert_eq!(ambiguous[0].used_percent, None);
    }

    #[test]
    fn all_models_is_not_listed_as_a_model() {
        assert_eq!(rows(json!({"limits": [scoped(json!("all_models"), "All models", 3.0)]})), Vec::<String>::new());
    }

    #[test]
    fn extra_usage_that_cannot_be_read_is_unknown_not_off() {
        let read = |value: Value| extra_usage(Some(&value));
        assert_eq!(read(json!({"is_enabled": true, "used_credits": 120})), None);
        assert!(!read(json!({"is_enabled": false})).unwrap().is_enabled);
        let usage = read(json!({"is_enabled": true, "used_credits": "120", "monthly_limit": null})).unwrap();
        assert_eq!((usage.used, usage.limit, usage.decimal_places), (120.0, None, 2));
    }

    fn grant(id: &str, left: i64, ends_at: &str) -> Value {
        json!({"id": id, "resets_left": left, "ends_at": ends_at})
    }

    #[test]
    fn reset_credits_count_active_grants_and_the_first_expiry() {
        let grants = json!({"eligible": true, "grants": [
            grant("a", 2, "2026-12-01T00:00:00Z"), grant("b", 1, "2026-10-01T00:00:00Z"),
            grant("old", 5, "2026-01-01T00:00:00Z"), grant("b", 1, "2026-10-01T00:00:00Z"),
        ]});
        let credits = reset_credits(&grants, NOW).unwrap();
        assert_eq!(credits.count, 3);
        assert_eq!(credits.expires_at, UnixTime::parse("2026-10-01T00:00:00Z"));
        assert_eq!(
            credits.kinds.iter().map(|kind| (kind.scope, kind.count)).collect::<Vec<_>>(),
            [(CreditScope::Unknown, 3)]
        );
    }

    #[test]
    fn reset_credits_are_grouped_by_what_they_fill() {
        let grant = |id: &str, left: i64, ends_at: &str, more: Value| {
            let mut grant = grant(id, left, ends_at);
            grant.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
            grant
        };
        let both = json!({"clears": ["five_hour", "seven_day"]});
        let grants = json!({"eligible": true, "grants": [
            grant("a", 1, "2026-12-01T00:00:00Z", both.clone()), grant("b", 1, "2026-11-01T00:00:00Z", both.clone()),
            grant("c", 2, "2026-10-01T00:00:00Z", json!({"clears": ["five_hour"]})),
            grant("d", 0, "2026-09-30T00:00:00Z", json!({"clears": ["seven_day"]})),
            grant("e", 1, "2026-12-05T00:00:00Z", json!({"clears": ["seven_day"], "gives_back_weekly": true})),
        ]});
        let credits = reset_credits(&grants, NOW).unwrap();
        let kinds: Vec<_> = credits.kinds.iter().map(|kind| (kind.scope, kind.count, kind.expires_at)).collect();
        let at = UnixTime::parse;
        assert_eq!(
            kinds,
            [
                (CreditScope::FiveHour, 2, at("2026-10-01T00:00:00Z")),
                (CreditScope::All, 2, at("2026-11-01T00:00:00Z")),
                (CreditScope::Unknown, 1, at("2026-12-05T00:00:00Z")),
            ]
        );
        assert_eq!((credits.count, credits.expires_at), (5, at("2026-10-01T00:00:00Z")));
    }

    #[test]
    fn an_uncertain_grant_list_gives_no_count() {
        for grants in [
            json!({"eligible": false, "grants": [grant("a", 1, "2026-12-01T00:00:00Z")]}),
            json!({"eligible": true}),
            json!({"eligible": true, "grants": {}}),
            json!({"eligible": true, "grants": [{"id": ""}]}),
            json!({"eligible": true, "grants": [{"id": "a"}]}),
            json!({"eligible": true, "grants": [
                grant("a", 1, "2026-12-01T00:00:00Z"), grant("a", 2, "2026-12-01T00:00:00Z")]}),
        ] {
            assert_eq!(reset_credits(&grants, NOW), None, "{grants}");
        }
        assert_eq!(reset_credits(&json!({"eligible": true, "exhausted": [{}]}), NOW).unwrap().count, 0);
    }
}
