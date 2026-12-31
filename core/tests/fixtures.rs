//! 요금제별 견본과 AGY 견본을 읽어 지금까지 앱이 보여 준 한도와 같은지 본다.

use agentusage_core::reading::{Reading, Unreadable};
use agentusage_core::time::UnixTime;
use agentusage_core::{antigravity, claude, codex};
use serde_json::{Value, json};
use std::fs;
use std::path::PathBuf;

const NOW: UnixTime = UnixTime(1_790_000_000.0);

fn directory(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../AgentUsageTests/Fixtures").join(name)
}

fn load(path: PathBuf) -> Value {
    serde_json::from_str(&fs::read_to_string(&path).unwrap()).unwrap()
}

fn rows(reading: &Reading) -> Vec<String> {
    let used = |used: Option<f64>| used.map_or("nil".into(), |used| (used.round() as i64).to_string());
    reading.limits.iter().map(|limit| format!("{}={}", limit.title, used(limit.used_percent))).collect()
}

fn check_plans(service: &str, read: impl Fn(&Value) -> Result<Reading, Unreadable>) {
    let mut count = 0;
    for entry in fs::read_dir(directory("Plans").join(service)).unwrap() {
        let path = entry.unwrap().path();
        let fixture = load(path.clone());
        let expected = &fixture["expected"];
        let actual = read(&fixture["response"]);
        if expected["decodeError"] == json!(true) {
            assert_eq!(actual, Err(Unreadable), "{path:?}");
        } else {
            let expected: Vec<String> = expected["rows"]
                .as_array()
                .unwrap()
                .iter()
                .map(|row| row.as_str().unwrap().replace(" · ", " "))
                .collect();
            assert_eq!(rows(&actual.unwrap()), expected, "{path:?}");
        }
        count += 1;
    }
    assert!(count >= 7);
}

#[test]
fn claude_plans() {
    check_plans("claude", |response| claude::usage(response, NOW));
}

#[test]
fn codex_plans() {
    check_plans("codex", |response| codex::usage(&as_app_server(response), NOW));
}

/// 견본은 ChatGPT 서버의 응답이고 앱은 같은 값을 app-server의 이름으로 받는다.
fn as_app_server(response: &Value) -> Value {
    let window = |window: &Value| {
        let Some(fields) = window.as_object() else { return window.clone() };
        let minutes = fields.get("limit_window_seconds").and_then(Value::as_f64).map(|seconds| seconds / 60.0);
        json!({"usedPercent": fields.get("used_percent"), "windowDurationMins": minutes, "resetsAt": fields.get("reset_at")})
    };
    let windows = |limit: &Value| match limit.as_object() {
        Some(_) => {
            json!({"primary": window(&limit["primary_window"]), "secondary": window(&limit["secondary_window"])})
        }
        None => json!({"primary": limit}),
    };
    let mut base = windows(&response["rate_limit"]);
    base["planType"] = response["plan_type"].clone();
    if let Some(credits) = response["credits"].as_object() {
        base["credits"] = json!({
            "hasCredits": credits.get("has_credits"), "unlimited": credits.get("unlimited"),
            "balance": credits.get("balance")});
    }
    let mut buckets = json!({"codex": base});
    for limit in response["additional_rate_limits"].as_array().into_iter().flatten() {
        let mut bucket = windows(&limit["rate_limit"]);
        bucket["limitName"] = limit["limit_name"].clone();
        buckets[limit["metered_feature"].as_str().unwrap()] = bucket;
    }
    json!({"rateLimitsByLimitId": buckets})
}

#[test]
fn antigravity_reports() {
    for (name, expected) in [
        ("agy-1.2.12-print-usage-weekly-only.json", vec!["Gemini 주간", "Claude와 GPT 주간"]),
        ("agy-1.5.22-gemini-only.json", vec!["Gemini 주간"]),
        (
            "agy-1.2.12-print-usage-five-hour-and-weekly.json",
            vec!["Gemini 주간", "Gemini 5시간", "Claude와 GPT 주간", "Claude와 GPT 5시간"],
        ),
    ] {
        let reading = antigravity::usage(&load(directory("Antigravity").join(name)), NOW).unwrap();
        assert_eq!(reading.limits.iter().map(|limit| limit.title.as_str()).collect::<Vec<_>>(), expected, "{name}");
        assert!(reading.limits.iter().all(|limit| limit.used_percent.is_some()), "{name}");
    }
}
