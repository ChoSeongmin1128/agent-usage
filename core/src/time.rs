use chrono::{DateTime, SecondsFormat};
use serde::{Deserialize, Deserializer, Serialize, de::Error};

/// 1970년부터 센 초. 서버가 주는 소수 초를 버리지 않는다.
#[derive(Clone, Copy, Debug, PartialEq, PartialOrd, Serialize)]
#[serde(transparent)]
pub struct UnixTime(pub f64);

// 0001-01-01부터 4001-01-01까지. 화면의 날짜 형식이 다룰 수 있는 범위다.
const EARLIEST: f64 = -62_135_769_600.0;
const LATEST: f64 = 64_092_211_200.0;

impl UnixTime {
    pub fn now() -> Self {
        let elapsed = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default();
        Self(elapsed.as_secs_f64())
    }

    pub fn from_seconds(seconds: f64) -> Option<Self> {
        (EARLIEST..=LATEST).contains(&seconds).then_some(Self(seconds))
    }

    /// 1e10을 넘으면 밀리초로 본다.
    pub fn from_seconds_or_millis(value: f64) -> Option<Self> {
        Self::from_seconds(if value > 1e10 { value / 1000.0 } else { value })
    }

    pub fn parse(text: &str) -> Option<Self> {
        let text = text.trim();
        let date = DateTime::parse_from_rfc3339(text)
            .or_else(|_| DateTime::parse_from_str(text, "%Y-%m-%dT%H:%M:%S%.f%z"))
            .ok()?;
        Self::from_seconds(date.timestamp_micros() as f64 / 1e6)
    }

    pub fn earlier(self, other: Self) -> Self {
        if other < self { other } else { self }
    }

    pub fn later(self, other: Self) -> Self {
        if other > self { other } else { self }
    }

    pub fn plus(self, seconds: f64) -> Self {
        Self(self.0 + seconds)
    }

    /// `earlier`부터 지난 초. 시계가 뒤로 갔으면 음수다.
    pub fn since(self, earlier: Self) -> f64 {
        self.0 - earlier.0
    }

    pub fn iso(self) -> Option<String> {
        DateTime::from_timestamp(self.0.floor() as i64, 0).map(|date| date.to_rfc3339_opts(SecondsFormat::Secs, true))
    }
}

/// 다른 판이 적은 값도 화면이 다룰 수 있는 시각만 받는다.
impl<'de> Deserialize<'de> for UnixTime {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        Self::from_seconds(f64::deserialize(deserializer)?).ok_or_else(|| D::Error::custom("다룰 수 없는 시각"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_the_timestamp_shapes_servers_send() {
        let expected = 1_770_803_999.0;
        for text in [
            "2026-02-11T09:59:59Z",
            "2026-02-11T09:59:59+00:00",
            "2026-02-11T18:59:59+09:00",
            "2026-02-11T09:59:59+0000",
        ] {
            assert_eq!(UnixTime::parse(text), Some(UnixTime(expected)), "{text}");
        }
        let fraction = UnixTime::parse("2026-02-11T09:59:59.892268+00:00").unwrap();
        assert!((fraction.0 - expected - 0.892268).abs() < 1e-5);
        assert_eq!(UnixTime::parse("tomorrow"), None);
    }

    #[test]
    fn rejects_dates_the_screen_cannot_show() {
        assert_eq!(UnixTime::from_seconds(f64::NAN), None);
        assert_eq!(UnixTime::from_seconds(1e18), None);
        assert_eq!(UnixTime::from_seconds_or_millis(1.77e12), Some(UnixTime(1.77e9)));
        assert!(serde_json::from_str::<UnixTime>("1790000000000").is_err(), "밀리초로 적힌 기록");
    }

    /// 기록에 적은 시각과 읽은 시각을 견준다. 윈도우의 시계는 100나노초 단위다.
    #[test]
    fn a_written_time_is_read_back_exactly() {
        for step in 0..20_000 {
            let time = UnixTime(1_790_000_000.0 + f64::from(step) * 0.123_456_7);
            assert_eq!(serde_json::from_str::<UnixTime>(&serde_json::to_string(&time).unwrap()).unwrap(), time);
        }
    }
}
