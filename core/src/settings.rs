//! 명령으로 보고 바꾸는 설정. 앱이 설정을 담는 이름은 맥과 윈도우가 달라 여기서 옮긴다.

use crate::language::Words;
use serde::Serialize;
use serde_json::{Value, json};
use std::collections::BTreeMap;

/// 값과 화면에 쓰는 글
type Choices = &'static [(&'static str, Words)];

#[derive(Clone, Copy)]
enum Kind {
    Toggle,
    One(Choices),
    Many(Choices),
    Percent,
}

#[derive(Clone, Copy)]
enum Store {
    /// 앱의 설정에 담긴 이름. 그 앱에 없는 설정이면 빈 글자다.
    Stored { mac: &'static str, windows: &'static str },
    /// 운영체제나 업데이트 도구가 맡은 것
    System,
}

struct Setting {
    key: &'static str,
    title: Words,
    kind: Kind,
    store: Store,
}

const fn stored(key: &'static str, title: Words, kind: Kind, mac: &'static str, windows: &'static str) -> Setting {
    Setting { key, title, kind, store: Store::Stored { mac, windows } }
}

const LIMITS: Choices = &[
    ("five-hour", Words::new("5시간", "5-hour")),
    ("weekly", Words::new("주간", "Weekly")),
    ("both", Words::new("둘 다", "Both")),
];
const SHAPES: Choices = &[
    ("number", Words::new("숫자", "Number")),
    ("battery", Words::new("배터리", "Battery")),
    ("ring", Words::new("링", "Ring")),
];
const WINDOWS_SHAPES: Choices = &[
    ("ring", Words::new("링", "Ring")),
    ("battery", Words::new("배터리", "Battery")),
    ("bar", Words::new("막대", "Bar")),
    ("number", Words::new("숫자", "Number")),
];
const PRESETS: Choices = &[
    ("compact", Words::new("간소화", "Compact")),
    ("regular", Words::new("일반", "Regular")),
    ("continuous", Words::new("이어 보기", "Continuous")),
    ("table", Words::new("한 표", "Table")),
];
const WINDOWS_PRESETS: Choices = &[
    ("compact", Words::new("간소화", "Compact")),
    ("regular", Words::new("일반", "Regular")),
    ("continuous", Words::new("이어 보기", "Continuous")),
    ("table", Words::new("한 표", "Table")),
    ("ring", Words::new("링", "Ring")),
    ("strip", Words::new("한 줄 띠", "Strip")),
];
const ITEMS: Choices = &[
    ("five-hour", Words::new("5시간", "5-hour")),
    ("weekly", Words::new("주간", "Weekly")),
    ("models", Words::new("모델별", "Per model")),
    ("reset-credits", Words::new("초기화권", "Reset credits")),
];
const ALERT_ITEMS: Choices = &[
    ("five-hour", Words::new("5시간", "5-hour")),
    ("weekly", Words::new("주간", "Weekly")),
    ("models", Words::new("모델별", "Per model")),
];
const SERVICES: Choices =
    &[("claude", Words::same("Claude")), ("codex", Words::same("Codex")), ("antigravity", Words::same("Antigravity"))];
const AMOUNTS: Choices =
    &[("50", Words::same("50%")), ("20", Words::same("20%")), ("10", Words::same("10%")), ("5", Words::same("5%"))];
const MEASURES: Choices =
    &[("remaining", Words::new("남은 양", "Remaining")), ("used", Words::new("사용한 양", "Used"))];
const TIMES: Choices = &[
    ("hour24", Words::same("21:21")),
    ("hour12", Words::new("오후 9:21", "9:21 PM")),
    ("remaining", Words::same("2h 40m")),
];

const SETTINGS: &[Setting] = &[
    stored("menu-bar.visible", Words::new("작업 표시줄에 보이기", "Show in taskbar"), Kind::Toggle, "", "shows_bar"),
    stored(
        "menu-bar.shape",
        Words::new("모양", "Style"),
        Kind::One(if cfg!(windows) { WINDOWS_SHAPES } else { SHAPES }),
        "menuBarShape",
        "bar_shape",
    ),
    stored("menu-bar.limits", Words::new("한도", "Limits"), Kind::One(LIMITS), "menuBarLimits", "bar_limits"),
    stored(
        "menu-bar.service-icons",
        Words::new("서비스 아이콘 보이기", "Show service icons"),
        Kind::Toggle,
        "showsServiceIconsInMenuBar",
        "shows_service_icons_in_bar",
    ),
    stored(
        "menu-bar.reset-time",
        Words::new("초기화 시각 보이기", "Show reset time"),
        Kind::Toggle,
        "showsResetInMenuBar",
        "shows_reset_in_bar",
    ),
    stored(
        "menu-bar.reset-credits",
        Words::new("초기화권 수 보이기", "Show reset credits"),
        Kind::Toggle,
        "showsResetCreditsInMenuBar",
        "shows_reset_credits_in_bar",
    ),
    stored(
        "menu-bar.other-accounts",
        Words::new("다른 계정을 작은 막대로 보이기", "Show other accounts as small bars"),
        Kind::Toggle,
        "showsOtherAccountsInMenuBar",
        "shows_other_accounts_in_bar",
    ),
    stored(
        "popover.preset",
        Words::new("팝오버 모양", "Popover style"),
        Kind::One(if cfg!(windows) { WINDOWS_PRESETS } else { PRESETS }),
        "popoverPreset",
        "popover_preset",
    ),
    stored(
        "popover.items",
        Words::new("팝오버에 보이는 항목", "Shown in popover"),
        Kind::Many(ITEMS),
        "popoverItems",
        "popover_items",
    ),
    stored(
        "popover.opacity",
        Words::new("떼어 낸 창의 불투명도(%)", "Detached window opacity (%)"),
        Kind::Percent,
        "",
        "pinned_opacity",
    ),
    stored("values.measure", Words::new("보이는 값", "Value"), Kind::One(MEASURES), "value", "measure"),
    stored("values.reset-time", Words::new("초기화 시각", "Reset time"), Kind::One(TIMES), "resetTime", "reset_time"),
    stored(
        "alerts.at-remaining",
        Words::new("남은 양이 줄면 알림(%)", "Alert when remaining falls to (%)"),
        Kind::Many(AMOUNTS),
        "alertsAtRemaining",
        "alerts_at_remaining",
    ),
    stored(
        "alerts.on-reset",
        Words::new("초기화되면 알림", "Alert on reset"),
        Kind::Toggle,
        "alertsOnReset",
        "alerts_on_reset",
    ),
    stored(
        "alerts.services",
        Words::new("알릴 서비스", "Services to alert"),
        Kind::Many(SERVICES),
        "alertServices",
        "alert_services",
    ),
    stored(
        "alerts.items",
        Words::new("알릴 한도", "Limits to alert"),
        Kind::Many(ALERT_ITEMS),
        "alertItems",
        "alert_items",
    ),
    Setting {
        key: "app.open-at-login",
        title: if cfg!(windows) {
            Words::new("Windows에 로그인하면 자동 시작", "Open when you sign in to Windows")
        } else {
            Words::new("Mac에 로그인하면 자동 시작", "Open at login")
        },
        kind: Kind::Toggle,
        store: Store::System,
    },
    Setting {
        key: "app.auto-update",
        title: Words::new("자동 업데이트", "Update automatically"),
        kind: Kind::Toggle,
        store: Store::System,
    },
];

/// 명령이 보여 주는 설정 하나
#[derive(Debug, PartialEq, Serialize)]
pub struct Shown {
    pub key: &'static str,
    pub title: &'static str,
    /// 켜고 끄는 것은 참과 거짓, 하나를 고르는 것은 글자, 여럿을 고르는 것은 목록이다.
    pub value: Value,
    /// 고를 수 있는 값. 켜고 끄는 것은 on, off다.
    pub choices: Vec<String>,
    pub allows_many: bool,
}

/// 바꾼 결과. 앱은 바뀐 쪽만 옮긴다.
#[derive(Debug, PartialEq, Serialize)]
pub struct Change {
    pub preferences: Option<Value>,
    pub system: Option<(String, bool)>,
    /// 메뉴바 모양: 배터리 -> 링
    pub text: String,
}

/// 앱의 설정. `system`은 운영체제가 맡은 설정의 지금 값이고, 그 앱에 없으면 빠져 있다.
pub struct Current<'a> {
    pub preferences: &'a Value,
    pub system: &'a BTreeMap<String, bool>,
}

/// 앱에 맡기기 전에 이름과 값의 모양을 본다. 고칠 방법이 담긴 글을 준다.
pub fn check(key: &str, text: &str) -> Result<(), String> {
    let setting = find(key)?;
    setting.read(text).map(|_| ())
}

fn find(key: &str) -> Result<&'static Setting, String> {
    let unknown = || {
        message!(
            "모르는 설정입니다: {key}. agentusage settings로 볼 수 있습니다.",
            "Unknown setting: {key}. See agentusage settings."
        )
    };
    SETTINGS.iter().find(|setting| setting.key == key).ok_or_else(unknown)
}

impl Setting {
    fn read(&self, text: &str) -> Result<Value, String> {
        self.kind
            .read(text)
            .map_err(|choices| message!("{}에 쓸 수 있는 값: {choices}", "Values for {}: {choices}", self.key))
    }
}

impl Current<'_> {
    pub fn list(&self) -> Vec<Shown> {
        SETTINGS
            .iter()
            .filter_map(|setting| {
                let value = self.value(setting)?;
                let (choices, allows_many) = match setting.kind {
                    Kind::Toggle => (vec!["on".into(), "off".into()], false),
                    Kind::One(choices) => (names(choices), false),
                    Kind::Many(choices) => (names(choices), true),
                    Kind::Percent => (vec!["0-100".into()], false),
                };
                Some(Shown { key: setting.key, title: setting.title.text(), value, choices, allows_many })
            })
            .collect()
    }

    /// 이 앱에 없는 설정이면 None이다.
    fn value(&self, setting: &Setting) -> Option<Value> {
        let name = match setting.store {
            Store::System => return self.system.get(setting.key).map(|is_on| json!(is_on)),
            Store::Stored { mac, windows } => {
                if cfg!(windows) {
                    windows
                } else {
                    mac
                }
            }
        };
        let stored = self.preferences.get(name)?;
        Some(match (setting.kind, stored) {
            (Kind::Many(choices), Value::Array(all)) => {
                let all: Vec<_> = all.iter().map(shown).collect();
                json!(
                    choices
                        .iter()
                        .filter(|(value, _)| all.iter().any(|one| one == value))
                        .map(|(value, _)| value)
                        .collect::<Vec<_>>()
                )
            }
            (Kind::One(_), stored) => json!(shown(stored)),
            (_, stored) => stored.clone(),
        })
    }

    /// 하지 못하면 고칠 방법이 담긴 글을 준다.
    pub fn set(&self, key: &str, text: &str) -> Result<Change, String> {
        let setting = find(key)?;
        let before = self
            .value(setting)
            .ok_or_else(|| message!("이 앱에 없는 설정입니다: {key}", "This app doesn't have the setting: {key}"))?;
        let after = setting.read(text)?;
        let title = format!("{}: {} -> {}", setting.title.text(), setting.kind.say(&before), setting.kind.say(&after));
        Ok(match setting.store {
            Store::System => {
                Change { preferences: None, system: Some((key.into(), after == json!(true))), text: title }
            }
            Store::Stored { mac, windows } => {
                let mut preferences = self.preferences.clone();
                preferences[if cfg!(windows) { windows } else { mac }] = stored_as(setting.kind, &after);
                Change { preferences: Some(preferences), system: None, text: title }
            }
        })
    }
}

impl Kind {
    /// 고를 수 없는 값이면 고를 수 있는 것을 준다.
    fn read(self, text: &str) -> Result<Value, String> {
        let text = text.trim().to_lowercase();
        match self {
            Self::Toggle => match text.as_str() {
                "on" | "true" | "yes" => Ok(json!(true)),
                "off" | "false" | "no" => Ok(json!(false)),
                _ => Err("on, off".into()),
            },
            Self::One(choices) => choices
                .iter()
                .find(|(value, _)| *value == text)
                .map(|(value, _)| json!(value))
                .ok_or(names(choices).join(", ")),
            Self::Many(choices) => {
                let chosen: Vec<_> =
                    text.split(',').map(|one| one.trim().trim_end_matches('%')).filter(|one| !one.is_empty()).collect();
                let is_known = |one: &&str| choices.iter().any(|(value, _)| value == one);
                if chosen != ["none"] && !chosen.iter().all(is_known) || chosen.is_empty() {
                    return Err(message!(
                        "{}. 여럿이면 쉼표로 잇고, 모두 끄려면 none",
                        "{}. Separate several with commas, or use none to turn all off",
                        names(choices).join(", ")
                    ));
                }
                Ok(json!(
                    choices.iter().map(|(value, _)| value).filter(|value| chosen.contains(value)).collect::<Vec<_>>()
                ))
            }
            Self::Percent => {
                let number = text.trim_end_matches('%').parse::<i64>().ok().filter(|number| (0..=100).contains(number));
                number.map(|number| json!(number)).ok_or(text!("0부터 100까지", "0 to 100").into())
            }
        }
    }

    fn say(self, value: &Value) -> String {
        let title = |choices: Choices, value: &Value| {
            let known = choices.iter().find(|(name, _)| value == name);
            known.map_or_else(|| shown(value), |(_, title)| title.text().to_owned())
        };
        match (self, value) {
            (Self::Toggle, value) => if value == &json!(true) { text!("켬", "on") } else { text!("끔", "off") }.into(),
            (Self::One(choices), value) => title(choices, value),
            (Self::Many(_), Value::Array(all)) if all.is_empty() => text!("없음", "none").into(),
            (Self::Many(choices), Value::Array(all)) => {
                all.iter().map(|one| title(choices, one)).collect::<Vec<_>>().join(", ")
            }
            (_, value) => value.to_string(),
        }
    }
}

fn names(choices: Choices) -> Vec<String> {
    choices.iter().map(|(value, _)| (*value).to_owned()).collect()
}

/// 앱이 담은 `fiveHour`나 `five_hour`를 `five-hour`로 옮긴다.
fn shown(stored: &Value) -> String {
    let text = stored.as_str().map_or_else(|| stored.to_string(), str::to_owned);
    text.chars().fold(String::new(), |mut text, one| {
        match one {
            '_' => text.push('-'),
            one if one.is_uppercase() => text.extend(['-', one.to_ascii_lowercase()]),
            one => text.push(one),
        }
        text
    })
}

fn stored_as(kind: Kind, value: &Value) -> Value {
    let word = |value: &Value| {
        let Some(text) = value.as_str() else { return value.clone() };
        if let Ok(number) = text.parse::<i64>() {
            return json!(number);
        }
        if cfg!(windows) {
            return json!(text.replace('-', "_"));
        }
        let mut words = text.split('-');
        let first = words.next().unwrap_or_default().to_owned();
        json!(words.fold(first, |text, word| text + &word[..1].to_uppercase() + &word[1..]))
    };
    match (kind, value) {
        (Kind::Many(_), Value::Array(all)) => all.iter().map(word).collect(),
        (_, value) => word(value),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn preferences() -> Value {
        if cfg!(windows) {
            json!({"shows_bar": true, "bar_shape": "battery", "bar_limits": "five_hour", "popover_items": ["weekly", "reset_credits"],
                   "alerts_at_remaining": [20, 10], "alerts_on_reset": false, "pinned_opacity": 100, "reset_time": "hour24"})
        } else {
            json!({"menuBarShape": "battery", "menuBarLimits": "fiveHour", "popoverItems": ["resetCredits", "weekly"],
                   "alertsAtRemaining": [10, 20], "alertsOnReset": false, "resetTime": "hour24"})
        }
    }

    fn field(change: &Change, mac: &str, windows: &str) -> Value {
        change.preferences.as_ref().unwrap()[if cfg!(windows) { windows } else { mac }].clone()
    }

    #[test]
    fn an_agent_sees_every_value_and_what_it_can_be() {
        let (preferences, system) = (preferences(), [("app.open-at-login".into(), true)].into());
        let all = Current { preferences: &preferences, system: &system }.list();
        let value = |key: &str| all.iter().find(|one| one.key == key).map(|one| one.value.clone());
        assert_eq!(value("menu-bar.limits"), Some(json!("five-hour")));
        assert_eq!(value("popover.items"), Some(json!(["weekly", "reset-credits"])));
        assert_eq!(value("alerts.at-remaining"), Some(json!(["20", "10"])));
        assert_eq!(value("app.open-at-login"), Some(json!(true)));
        assert_eq!(value("app.auto-update"), None, "이 앱에 없는 설정은 나오지 않음");
        assert_eq!(value("popover.opacity").is_some(), cfg!(windows));
        let shape = all.iter().find(|one| one.key == "menu-bar.shape").unwrap();
        assert!(shape.choices.contains(&"ring".to_owned()) && !shape.allows_many);
    }

    #[test]
    fn a_change_is_written_the_way_the_app_keeps_it() {
        let (preferences, system) = (preferences(), [("app.open-at-login".into(), true)].into());
        let current = Current { preferences: &preferences, system: &system };
        let change = current.set("menu-bar.shape", "Ring").unwrap();
        assert_eq!(
            (field(&change, "menuBarShape", "bar_shape"), change.text.as_str()),
            (json!("ring"), "모양: 배터리 -> 링")
        );
        let change = current.set("popover.items", "models, reset-credits").unwrap();
        let credits = if cfg!(windows) { "reset_credits" } else { "resetCredits" };
        assert_eq!(field(&change, "popoverItems", "popover_items"), json!(["models", credits]));
        let change = current.set("alerts.at-remaining", "50%,5").unwrap();
        assert_eq!(field(&change, "alertsAtRemaining", "alerts_at_remaining"), json!([50, 5]));
        let change = current.set("alerts.at-remaining", "none").unwrap();
        assert_eq!(
            (field(&change, "alertsAtRemaining", "alerts_at_remaining"), change.text.ends_with("-> 없음")),
            (json!([]), true)
        );
        let change = current.set("app.open-at-login", "off").unwrap();
        assert_eq!((change.preferences, change.system), (None, Some(("app.open-at-login".into(), false))));
    }

    #[test]
    fn a_wrong_value_says_what_can_be_used() {
        let (preferences, system) = (preferences(), BTreeMap::new());
        let current = Current { preferences: &preferences, system: &system };
        assert!(current.set("menu-bar.shape", "star").unwrap_err().contains("battery"));
        for (key, value) in [
            ("alerts.on-reset", "maybe"),
            ("popover.items", "weekly,star"),
            ("popover.items", ""),
            ("app.auto-update", "on"),
            ("nothing", "on"),
        ] {
            assert!(current.set(key, value).is_err(), "{key} {value}");
        }
    }
}
