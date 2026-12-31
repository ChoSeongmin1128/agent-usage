//! 사용량과 시각을 글로 옮긴다. 두 앱과 명령줄이 같은 글을 쓴다.

use crate::language::Language;
use crate::reading::{Credits, ExtraUsage};
use crate::time::UnixTime;
use chrono::{DateTime, Datelike, Local, TimeZone, Timelike};
use serde::Deserialize;

const DAY: f64 = 86_400.0;
const MONTHS: [&str; 12] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

#[derive(Clone, Copy, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ResetTime {
    /// 21:21
    #[default]
    Hour24,
    /// 오후 9:21
    Hour12,
    /// 2h 40m
    Remaining,
}

/// 0과 100은 정말 다 썼거나 하나도 쓰지 않았을 때만 쓴다.
pub fn whole_percent(value: f64) -> i64 {
    match value.round() as i64 {
        0 if value > 0.0 => 1,
        100 if value < 100.0 => 99,
        rounded => rounded,
    }
}

/// 2d 14h, 2h 40m, 5m
pub fn remaining(until: UnixTime, now: UnixTime) -> String {
    let minutes = (until.since(now).max(0.0) / 60.0).ceil() as i64;
    match (minutes / 1_440, minutes / 60 % 24, minutes % 60) {
        (0, 0, minutes) => format!("{minutes}m"),
        (0, hours, minutes) => format!("{hours}h {minutes:02}m"),
        (days, 0, _) => format!("{days}d"),
        (days, hours, _) => format!("{days}d {hours}h"),
    }
}

pub fn elapsed(since: UnixTime, now: UnixTime) -> String {
    match now.since(since).max(0.0) as i64 {
        seconds if seconds < 60 => text!("방금", "just now").into(),
        seconds if seconds < 3_600 => message!("{}분 전", "{} min ago", seconds / 60),
        seconds if seconds < 86_400 => message!("{}시간 전", "{} hr ago", seconds / 3_600),
        seconds => message!("{}일 전", "{} days ago", seconds / 86_400),
    }
}

/// 초기화 시각. 하루 넘게 남았으면 날짜로 쓰고, 이미 지났으면 None이다.
pub fn reset(at: Option<UnixTime>, style: ResetTime, now: UnixTime) -> Option<String> {
    reset_in(&Local, at, style, now)
}

fn reset_in<Zone: TimeZone>(zone: &Zone, at: Option<UnixTime>, style: ResetTime, now: UnixTime) -> Option<String> {
    let at = at.filter(|at| *at > now)?;
    if style == ResetTime::Remaining {
        return Some(remaining(at, now));
    }
    let time = DateTime::from_timestamp(at.0.floor() as i64, 0)?.with_timezone(zone);
    Some(if at.since(now) > DAY {
        let weekday = time.weekday().num_days_from_monday() as usize;
        let month = time.month0() as usize;
        match Language::current() {
            Language::Korean => {
                let weekday = ["월", "화", "수", "목", "금", "토", "일"][weekday];
                format!("{}/{}({weekday})", month + 1, time.day())
            }
            Language::English => format!("{} {}", MONTHS[month], time.day()),
        }
    } else if style == ResetTime::Hour24 {
        format!("{:02}:{:02}", time.hour(), time.minute())
    } else {
        let (is_afternoon, hour) = time.hour12();
        let minute = time.minute();
        match Language::current() {
            Language::Korean => format!("{} {hour}:{minute:02}", if is_afternoon { "오후" } else { "오전" }),
            Language::English => format!("{hour}:{minute:02} {}", if is_afternoon { "PM" } else { "AM" }),
        }
    })
}

/// 2h 40m 뒤 초기화, 21:21 초기화
pub fn resets(at: Option<UnixTime>, style: ResetTime, now: UnixTime) -> Option<String> {
    reset(at, style, now).map(|time| match style {
        ResetTime::Remaining => message!("{time} 뒤 초기화", "resets in {time}"),
        _ => message!("{time} 초기화", "resets {time}"),
    })
}

/// $12.40 / $50.00
pub fn money(extra: &ExtraUsage) -> String {
    let symbol = match extra.currency.as_str() {
        "USD" => "$",
        "EUR" => "€",
        "GBP" => "£",
        "JPY" => "¥",
        "KRW" => "₩",
        other => &format!("{other} "),
    };
    let shown = extra.decimal_places.min(6) as usize;
    let text = |amount: f64| format!("{symbol}{}", number(amount / 10f64.powi(extra.decimal_places as i32), shown));
    let used = text(extra.used);
    match extra.limit {
        Some(limit) if extra.is_depleted => message!("{used} / {} 다 씀", "{used} / {} used up", text(limit)),
        Some(limit) => format!("{used} / {}", text(limit)),
        None => message!("{used}, 한도 없음", "{used}, no limit"),
    }
}

/// 서버가 `prolite`처럼 적는 요금제의 이름
pub fn plan_name(plan: &str) -> String {
    match plan.to_lowercase().as_str() {
        "prolite" => "Pro Lite".into(),
        "promax" => "Pro Max".into(),
        plan => plan.split('_').map(capitalized).collect::<Vec<_>>().join(" "),
    }
}

fn capitalized(word: &str) -> String {
    let mut characters = word.chars();
    characters.next().map_or_else(String::new, |first| first.to_uppercase().chain(characters).collect())
}

/// 서버가 알려 준 계정 전체의 제한 이유
pub fn restriction(reason: &str) -> &'static str {
    match reason {
        "workspace_owner_credits_depleted" | "workspace_member_credits_depleted" => {
            text!("팀 크레딧을 다 씀", "Team credits used up")
        }
        "workspace_owner_usage_limit_reached" | "workspace_member_usage_limit_reached" => {
            text!("팀 한도에 걸림", "Team limit reached")
        }
        crate::codex::SEAT_LIMIT_REACHED => text!("월 한도에 걸림", "Monthly limit reached"),
        _ => text!("한도에 걸림", "Limit reached"),
    }
}

/// 쓸 수 있는 크레딧이 없으면 None이다.
pub fn credits(credits: &Credits) -> Option<String> {
    if credits.is_unlimited {
        return Some(text!("무제한", "Unlimited").into());
    }
    let balance = credits.balance.filter(|_| credits.has_credits)?;
    let text = number(balance, 2);
    let text = text.trim_end_matches('0').trim_end_matches('.');
    Some(message!("{text} 남음", "{text} left"))
}

/// 62,495.73
fn number(value: f64, places: usize) -> String {
    let text = format!("{:.places$}", value.abs());
    let (whole, fraction) = text.split_once('.').map_or((text.as_str(), None), |(whole, rest)| (whole, Some(rest)));
    let mut grouped = String::new();
    for (index, digit) in whole.chars().enumerate() {
        if index > 0 && (whole.len() - index).is_multiple_of(3) {
            grouped.push(',');
        }
        grouped.push(digit);
    }
    let sign = if value < 0.0 { "-" } else { "" };
    fraction.map_or(format!("{sign}{grouped}"), |fraction| format!("{sign}{grouped}.{fraction}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::FixedOffset;

    const NOW: UnixTime = UnixTime(1_800_000_000.0);

    #[test]
    fn a_percent_says_all_or_nothing_only_when_it_is() {
        assert_eq!([0.0, 0.3, 49.5, 99.6, 100.0].map(whole_percent), [0, 1, 50, 99, 100]);
    }

    #[test]
    fn remaining_time_uses_two_units() {
        let cases =
            [(30.0, "1m"), (300.0, "5m"), (9_600.0, "2h 40m"), (7_200.0, "2h 00m"), (144_000.0, "1d 16h"), (DAY, "1d")];
        for (seconds, text) in cases {
            assert_eq!(remaining(NOW.plus(seconds), NOW), text);
        }
        assert_eq!(
            [5.0, 300.0, 7_300.0, 200_000.0].map(|ago| elapsed(NOW.plus(-ago), NOW)),
            ["방금", "5분 전", "2시간 전", "2일 전"]
        );
    }

    #[test]
    fn reset_time_follows_the_chosen_style() {
        let seoul = FixedOffset::east_opt(9 * 3_600).unwrap();
        let text = |after: f64, style| reset_in(&seoul, Some(NOW.plus(after)), style, NOW);
        assert_eq!(text(3_600.0, ResetTime::Hour24).as_deref(), Some("18:00"));
        assert_eq!(text(3_600.0, ResetTime::Hour12).as_deref(), Some("오후 6:00"));
        assert_eq!(text(57_600.0, ResetTime::Hour12).as_deref(), Some("오전 9:00"));
        assert_eq!(text(3_600.0, ResetTime::Remaining).as_deref(), Some("1h 00m"));
        assert_eq!(text(200_000.0, ResetTime::Hour24).as_deref(), Some("1/18(월)"));
        assert_eq!(text(-1.0, ResetTime::Hour24), None);
        assert_eq!(reset_in(&seoul, None, ResetTime::Hour24, NOW), None);
    }

    #[test]
    fn money_uses_the_currency_decimals() {
        let extra = |currency: &str, decimal_places, limit| ExtraUsage {
            is_enabled: true,
            used: 124_000.0,
            limit,
            is_depleted: false,
            currency: currency.into(),
            decimal_places,
        };
        assert_eq!(money(&extra("USD", 2, Some(500_000.0))), "$1,240.00 / $5,000.00");
        assert_eq!(money(&extra("KRW", 0, None)), "₩124,000, 한도 없음");
        assert_eq!(money(&extra("CHF", 2, None)), "CHF 1,240.00, 한도 없음");
        let depleted = ExtraUsage { is_depleted: true, ..extra("USD", 2, Some(124_000.0)) };
        assert_eq!(money(&depleted), "$1,240.00 / $1,240.00 다 씀");
    }

    #[test]
    fn credits_appear_only_when_they_can_be_used() {
        let text = |has_credits, is_unlimited, balance| credits(&Credits { has_credits, is_unlimited, balance });
        assert_eq!(text(true, false, Some(62_495.73)).as_deref(), Some("62,495.73 남음"));
        assert_eq!(text(true, false, Some(100.0)).as_deref(), Some("100 남음"));
        assert_eq!(text(true, false, Some(0.5)).as_deref(), Some("0.5 남음"));
        assert_eq!(text(false, true, None).as_deref(), Some("무제한"));
        assert_eq!(text(false, false, Some(0.0)), None);
    }
}
