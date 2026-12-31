//! 비공개 응답을 읽는 도우미. 형식이 다른 값은 오류로 만들지 않고 없는 값으로 본다.

use crate::time::UnixTime;
use serde_json::Value;

pub fn text(value: &Value, key: &str) -> Option<String> {
    let trimmed = value.get(key)?.as_str()?.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_owned())
}

/// 숫자나 숫자로 된 글자. true와 false는 숫자로 보지 않는다.
pub fn number(value: &Value, key: &str) -> Option<f64> {
    let field = value.get(key)?;
    let number = field.as_f64().or_else(|| field.as_str()?.trim().parse().ok())?;
    number.is_finite().then_some(number)
}

pub fn flag(value: &Value, key: &str) -> Option<bool> {
    value.get(key)?.as_bool()
}

/// 없거나 null이면 None
pub fn present<'a>(value: &'a Value, key: &str) -> Option<&'a Value> {
    value.get(key).filter(|field| !field.is_null())
}

pub fn items<'a>(value: &'a Value, key: &str) -> &'a [Value] {
    value.get(key).and_then(Value::as_array).map_or(&[], Vec::as_slice)
}

/// ISO 문자열이나 유닉스 초(숫자나 글자)
pub fn time(value: &Value, key: &str) -> Option<UnixTime> {
    match number(value, key) {
        Some(seconds) => UnixTime::from_seconds(seconds),
        None => UnixTime::parse(value.get(key)?.as_str()?),
    }
}
