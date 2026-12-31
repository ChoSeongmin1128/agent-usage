use crate::json::{flag, items, number, present, text, time};
use crate::reading::*;
use crate::time::UnixTime;
use serde_json::Value;

/// 개인 요금제에는 좌석 월 한도가 없다.
const PERSONAL_PLANS: [&str; 7] = ["guest", "free", "go", "plus", "pro", "prolite", "promax"];
pub(crate) const SEAT_LIMIT_REACHED: &str = "seat_limit_reached";

/// 공식 app-server의 `account/rateLimits/read` 응답
pub fn usage(response: &Value, fetched_at: UnixTime) -> Result<Reading, Unreadable> {
    // 한도가 없는 요금제도 칸은 온다. 하나도 없으면 사용량이 아닌 응답이다.
    if !["rateLimits", "rateLimitsByLimitId"].iter().any(|key| response.get(key).is_some()) {
        return Err(Unreadable);
    }
    let buckets = response.get("rateLimitsByLimitId").and_then(Value::as_object);
    let empty = Value::Null;
    let base =
        buckets.and_then(|buckets| buckets.get("codex")).or_else(|| present(response, "rateLimits")).unwrap_or(&empty);

    let mut limits = Vec::new();
    let mut is_malformed = false;
    push_windows(&mut limits, &mut is_malformed, base, "general", None, true);
    let has_base = !limits.is_empty();
    let base_id = text(base, "limitId");
    for (id, bucket) in buckets.into_iter().flatten() {
        if id == "codex" || Some(id) == base_id.as_ref() || !bucket.is_object() {
            continue;
        }
        let name = text(bucket, "limitName").unwrap_or_else(|| id.clone());
        push_windows(&mut limits, &mut false, bucket, &format!("model:{id}"), Some(&name), !id.trim().is_empty());
    }

    let plan = text(base, "planType");
    let is_personal = plan.as_ref().is_some_and(|plan| PERSONAL_PLANS.contains(&plan.to_lowercase().as_str()));
    let seat = seat_limit(base).filter(|_| !is_personal);
    let has_seat = seat.is_some();
    limits.extend(seat);

    let mut reading = Reading::new(limits, fetched_at);
    reading.plan = plan;
    reading.credits = present(base, "credits").filter(|credits| credits.is_object()).map(|credits| Credits {
        has_credits: flag(credits, "hasCredits").unwrap_or(false),
        is_unlimited: flag(credits, "unlimited").unwrap_or(false),
        balance: number(credits, "balance"),
    });
    reading.restriction = text(base, "rateLimitReachedType").or_else(|| {
        let is_reached = flag(base, "spendControlReached") == Some(true) && has_seat;
        is_reached.then(|| SEAT_LIMIT_REACHED.into())
    });
    reading.reset_credits =
        present(response, "rateLimitResetCredits").and_then(|credits| reset_credits(credits, fetched_at));

    if is_malformed && !has_base && reading.limits.is_empty() && reading.credits.is_none() {
        return Err(Unreadable);
    }
    Ok(reading)
}

fn push_windows(
    limits: &mut Vec<Limit>,
    is_malformed: &mut bool,
    bucket: &Value,
    scope: &str,
    name: Option<&str>,
    is_identifiable: bool,
) {
    for (slot, untimed_title) in [
        ("primary", text!("기본 (주기 모름)", "Primary (unknown period)")),
        ("secondary", text!("보조 (주기 모름)", "Secondary (unknown period)")),
    ] {
        let Some(window) = present(bucket, slot) else { continue };
        let used = number(window, "usedPercent").filter(|used| *used >= 0.0);
        // 길이가 왔지만 읽지 못하면 어떤 한도인지 몰라 그 창만 버린다.
        let period = match present(window, "windowDurationMins") {
            Some(_) => number(window, "windowDurationMins").and_then(whole_seconds).map(Some),
            None => Some(None),
        };
        let (Some(used), Some(period)) = (used, period) else {
            *is_malformed = true;
            continue;
        };
        let period_name = period.map_or(untimed_title.into(), period_title);
        let title = name.map_or(period_name.clone(), |name| format!("{name} {period_name}"));
        limits.push(
            LimitParts {
                service: Service::Codex,
                scope,
                period,
                unknown_period: slot,
                title,
                short_title: None,
                used: Some(used),
                resets_at: time(window, "resetsAt"),
                is_base: name.is_none(),
                is_identifiable,
            }
            .build(),
        );
    }
}

fn whole_seconds(minutes: f64) -> Option<i64> {
    let seconds = minutes * 60.0;
    (seconds >= 1.0 && seconds.fract() == 0.0 && seconds < 1e12).then_some(seconds as i64)
}

/// 워크스페이스가 좌석마다 정한 월 한도
fn seat_limit(base: &Value) -> Option<Limit> {
    let seat = present(base, "individualLimit")?;
    let remaining = number(seat, "remainingPercent").filter(|remaining| (0.0..=100.0).contains(remaining))?;
    let limit = LimitParts {
        service: Service::Codex,
        scope: "seat",
        period: None,
        unknown_period: "month",
        title: text!("월 한도", "Monthly").into(),
        short_title: None,
        used: Some(100.0 - remaining),
        resets_at: time(seat, "resetsAt"),
        is_base: false,
        is_identifiable: true,
    };
    Some(limit.build())
}

fn reset_credits(value: &Value, now: UnixTime) -> Option<ResetCredits> {
    let count = u32::try_from(value.get("availableCount")?.as_i64()?).ok()?;
    let kinds = items(value, "credits")
        .iter()
        .filter(|credit| text(credit, "id").is_some() && text(credit, "status").as_deref() == Some("available"))
        .map(|credit| CreditKind {
            scope: match text(credit, "resetType").as_deref() {
                Some("codexRateLimits" | "codex_rate_limits") => CreditScope::All,
                _ => CreditScope::Unknown,
            },
            count: 1,
            expires_at: match number(credit, "expiresAt") {
                Some(value) => UnixTime::from_seconds_or_millis(value),
                None => time(credit, "expiresAt"),
            },
        })
        .filter(|kind| kind.expires_at.is_none_or(|expiry| expiry > now));
    Some(ResetCredits::new(count, kinds, now))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const NOW: UnixTime = UnixTime(1_790_000_000.0);

    fn read(limits: Value) -> Reading {
        usage(&json!({"rateLimits": limits}), NOW).unwrap()
    }

    fn window(used: f64, minutes: i64) -> Value {
        json!({"usedPercent": used, "windowDurationMins": minutes, "resetsAt": 1_790_010_000})
    }

    #[test]
    fn a_window_is_named_by_its_length_not_its_place() {
        let reading = read(json!({"primary": window(12.0, 10_080)}));
        assert_eq!(reading.limits[0].title, "주간");
        let swapped = read(json!({"primary": window(1.0, 10_080), "secondary": window(2.0, 300)}));
        let usual = read(json!({"primary": window(2.0, 300), "secondary": window(1.0, 10_080)}));
        assert_eq!(swapped.limits[0].id, usual.limits[1].id);
    }

    #[test]
    fn a_window_without_a_length_is_not_guessed() {
        let reading = read(json!({"primary": {"usedPercent": 7, "windowDurationMins": null}}));
        assert_eq!((reading.limits[0].title.as_str(), reading.limits[0].period_seconds), ("기본 (주기 모름)", None));
    }

    #[test]
    fn an_unreadable_window_does_not_hide_the_other() {
        for broken in [json!({"usedPercent": -3}), json!({"usedPercent": 3, "windowDurationMins": 0}), json!("x")] {
            let reading = read(json!({"primary": broken, "secondary": window(5.0, 10_080)}));
            assert_eq!(reading.limits.len(), 1);
            assert_eq!(usage(&json!({"rateLimits": {"primary": broken}}), NOW), Err(Unreadable));
            assert!(usage(&json!({"rateLimits": {"primary": broken, "credits": {"balance": "3"}}}), NOW).is_ok());
        }
    }

    #[test]
    fn a_plan_without_limits_is_readable() {
        assert!(usage(&json!({"rateLimits": {"planType": "edu"}}), NOW).unwrap().limits.is_empty());
        assert_eq!(usage(&json!({"accountId": "a"}), NOW), Err(Unreadable), "한도 칸이 없으면 사용량이 아니다");
    }

    #[test]
    fn more_than_all_used_is_shown_as_all_used() {
        assert_eq!(read(json!({"primary": window(130.0, 300)})).limits[0].used_percent, Some(100.0));
    }

    #[test]
    fn the_codex_bucket_wins_and_others_are_model_limits() {
        let response = json!({
            "rateLimits": {"primary": window(99.0, 300)},
            "rateLimitsByLimitId": {
                "codex": {"primary": window(10.0, 300), "limitId": "codex"},
                "spark": {"limitName": "Spark", "primary": window(5.0, 10_080)}
            }
        });
        let limits = usage(&response, NOW).unwrap().limits;
        assert_eq!(limits.iter().map(|limit| limit.title.as_str()).collect::<Vec<_>>(), ["5시간", "Spark 주간"]);
        assert_eq!(limits[0].used_percent, Some(10.0));
        assert_eq!((limits[0].is_base, limits[1].is_base), (true, false));
    }

    #[test]
    fn seat_limits_belong_to_workspace_plans() {
        let limits = |plan: &str| {
            read(json!({"planType": plan, "spendControlReached": true,
                        "individualLimit": {"limit": "50", "used": "20", "remainingPercent": 0}}))
        };
        let workspace = limits("business");
        assert_eq!((workspace.limits[0].title.as_str(), workspace.limits[0].used_percent), ("월 한도", Some(100.0)));
        assert_eq!(workspace.restriction.as_deref(), Some(SEAT_LIMIT_REACHED));
        assert_eq!((limits("Plus").limits, limits("Plus").restriction), (vec![], None));
    }

    #[test]
    fn reset_credits_use_the_server_count_and_the_first_open_expiry() {
        let response = json!({"rateLimits": {}, "rateLimitResetCredits": {"availableCount": 4, "credits": [
            {"id": "late", "status": "available", "expiresAt": 1_795_000_000_000_i64},
            {"id": "soon", "status": "available", "expiresAt": 1_792_000_000, "resetType": "codexRateLimits"},
            {"id": "past", "status": "available", "expiresAt": 1_700_000_000},
            {"id": "used", "status": "redeemed", "expiresAt": 1_791_000_000},
            {"id": "never", "status": "available", "expiresAt": null},
        ]}});
        let credits = usage(&response, NOW).unwrap().reset_credits.unwrap();
        assert_eq!((credits.count, credits.expires_at), (4, Some(UnixTime(1_792_000_000.0))));
        let kinds: Vec<_> = credits.kinds.iter().map(|kind| (kind.scope, kind.count)).collect();
        assert_eq!(kinds, [(CreditScope::All, 1), (CreditScope::Unknown, 3)], "목록에 없는 하나도 셈");
        assert_eq!(
            usage(&json!({"rateLimits": {}, "rateLimitResetCredits": {"availableCount": -1}}), NOW)
                .unwrap()
                .reset_credits,
            None
        );
    }
}
