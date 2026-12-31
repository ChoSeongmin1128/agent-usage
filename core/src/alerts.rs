use crate::reading::{Limit, Service};
use crate::schedule::LONGEST_INTERVAL;
use crate::screen::{Item, Measure};
use crate::time::UnixTime;
use crate::wording::{ResetTime, resets, whole_percent};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

/// 서버가 같은 기간의 초기화 시각을 몇 초씩 다르게 줄 수 있어 이보다 많이 뒤로 갔을 때만 새 기간으로 본다.
const SAME_PERIOD: f64 = 60.0;
/// 초기화 시각이 되기 전에 이만큼 줄면 초기화권을 쓴 것으로 본다.
const EARLY_RESET_DROP: f64 = 5.0;

/// 계정 하나의 한도마다 어디까지 알렸는지
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(transparent)]
pub struct Memory(BTreeMap<String, Seen>);

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
struct Seen {
    used_percent: f64,
    resets_at: Option<UnixTime>,
    /// 마지막으로 알린 남은 양. 초기화되면 None이다.
    alerted_at: Option<i64>,
    title: Option<String>,
    #[serde(default)]
    item: Option<Item>,
}

/// 사용자가 받겠다고 고른 알림
#[derive(Clone, Debug, Deserialize)]
pub struct Choice {
    /// 남은 양이 이만큼이 되면 알린다.
    pub at_remaining: Vec<i64>,
    pub on_reset: bool,
    #[serde(default)]
    pub reset_time: ResetTime,
    #[serde(default)]
    pub measure: Measure,
    /// 고르지 않았으면 모두 알린다.
    #[serde(default)]
    pub services: Option<BTreeSet<Service>>,
    #[serde(default)]
    pub items: Option<BTreeSet<Item>>,
}

impl Choice {
    /// 알리지 않는 한도도 어디까지 왔는지는 기억한다. 나중에 켜도 이미 지난 선을 한꺼번에 알리지 않는다.
    fn wants(&self, service: Service, item: Option<Item>) -> bool {
        self.services.as_ref().is_none_or(|chosen| chosen.contains(&service))
            && self.items.as_ref().is_none_or(|chosen| Item::is_chosen(item, chosen))
    }
}

impl Seen {
    fn was_reset(&self, next: &Self, service: Service, now: UnixTime) -> bool {
        let Some(end) = self.resets_at else { return false };
        let drop = self.used_percent - next.used_percent;
        let Some(next_end) = next.resets_at else { return end <= now && (drop > 0.0 || next.used_percent == 0.0) };
        // AGY에는 초기화권이 없다. 시각 전에 크게 줄면 다른 계정으로 바꾼 것이다.
        let may_be_early = service != Service::Antigravity;
        next_end > end.plus(SAME_PERIOD) && (end <= now || may_be_early && drop >= EARLY_RESET_DROP)
    }
}

/// 주간 15% 남음, 1/18(월) 초기화
fn low(limit: &Limit, used_percent: f64, choice: &Choice, now: UnixTime) -> String {
    let left = match choice.measure {
        Measure::Remaining => message!("{} {}% 남음", "{} {}% left", limit.title, whole_percent(100.0 - used_percent)),
        Measure::Used => message!("{} {}% 사용", "{} {}% used", limit.title, whole_percent(used_percent)),
    };
    [Some(left), resets(limit.resets_at, choice.reset_time, now)].into_iter().flatten().collect::<Vec<_>>().join(", ")
}

impl Memory {
    /// 알릴 글을 한 줄씩 돌려준다. 처음 본 한도는 이미 줄어 있어도 알리지 않는다. 그다음부터 새로 넘은 선만 알린다.
    pub fn alerts(
        &mut self,
        service: Service,
        limits: &[Limit],
        fetched_at: UnixTime,
        choice: &Choice,
        now: UnixTime,
    ) -> Vec<String> {
        // 앱이 꺼져 있던 동안의 옛 값으로 알리지 않는다.
        if limits.is_empty() || now.since(fetched_at) >= LONGEST_INTERVAL {
            return Vec::new();
        }
        let mut alerts = Vec::new();
        let mut previous = std::mem::take(&mut self.0);
        for limit in limits {
            let before = previous.remove(&limit.id);
            if !limit.is_identifiable {
                continue;
            }
            let Some(used_percent) = limit.used_percent else {
                self.0.extend(before.map(|seen| (limit.id.clone(), seen)));
                continue;
            };
            let crossed = choice.at_remaining.iter().copied().filter(|line| 100.0 - used_percent <= *line as f64).min();
            let mut seen = Seen {
                used_percent,
                resets_at: limit.resets_at,
                alerted_at: crossed,
                title: Some(limit.title.clone()),
                item: Item::of(limit),
            };
            let is_wanted = choice.wants(service, seen.item);
            if let Some(before) = before {
                let was_reset = before.was_reset(&seen, service, fetched_at);
                if is_wanted && was_reset && choice.on_reset && before.used_percent > 0.0 {
                    alerts.push(message!("{} 초기화됨", "{} limit reset", limit.title));
                }
                let alerted = before.alerted_at.filter(|_| !was_reset);
                if is_wanted && crossed.is_some_and(|line| alerted.is_none_or(|alerted| line < alerted)) {
                    alerts.push(low(limit, used_percent, choice, fetched_at));
                }
                // 값이 조금 되돌아가도 같은 선을 다시 알리지 않는다.
                seen.alerted_at = crossed.into_iter().chain(alerted).min();
            }
            self.0.insert(limit.id.clone(), seen);
        }
        // Claude는 5시간이 끝나고 다시 쓰기 전까지 그 한도를 보내지 않는다.
        for (id, before) in previous {
            if before.resets_at.is_none_or(|end| end > fetched_at) {
                self.0.insert(id, before);
                continue;
            }
            if choice.on_reset
                && choice.wants(service, before.item)
                && before.used_percent > 0.0
                && let Some(title) = before.title.clone()
            {
                alerts.push(message!("{title} 초기화됨", "{title} limit reset"));
            }
            // 지우면 다음에 이미 줄어든 값으로 다시 나타났을 때 처음 본 한도가 되어 알리지 않는다.
            self.0.insert(id, Seen { title: before.title, item: before.item, ..Seen::default() });
        }
        alerts
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const START: UnixTime = UnixTime(1_800_000_000.0);

    fn limit(id: &str, used: f64, resets_in: Option<f64>) -> Limit {
        Limit {
            id: id.into(),
            title: id.into(),
            short_title: id.into(),
            is_base: true,
            period_seconds: None,
            used_percent: Some(used),
            resets_at: resets_in.map(|seconds| START.plus(seconds)),
            is_identifiable: true,
        }
    }

    fn choice(at_remaining: Vec<i64>, reset_time: ResetTime) -> Choice {
        Choice { at_remaining, on_reset: true, reset_time, measure: Measure::Remaining, services: None, items: None }
    }

    struct Account(Memory, Service);

    impl Account {
        fn new(service: Service) -> Self {
            Self(Memory::default(), service)
        }

        fn read(&mut self, after: f64, limits: &[Limit]) -> Vec<String> {
            let choice = choice(vec![20, 10], ResetTime::Hour24);
            let at = START.plus(after);
            let lines = self.0.alerts(self.1, limits, at, &choice, at);
            lines.iter().map(|line| line.split(',').next().unwrap().to_owned()).collect()
        }

        fn read_five(&mut self, after: f64, used: f64, resets_in: Option<f64>) -> Vec<String> {
            self.read(after, &[limit("five", used, resets_in)])
        }
    }

    const NOTHING: [&str; 0] = [];
    const RESET: [&str; 1] = ["five 초기화됨"];

    #[test]
    fn alerts_each_line_once() {
        let mut account = Account::new(Service::Claude);
        let mut read = |used| account.read_five(0.0, used, Some(1_000.0));
        assert_eq!(read(50.0), NOTHING);
        assert_eq!(read(81.0), ["five 19% 남음"]);
        assert_eq!(read(79.0), NOTHING);
        assert_eq!(read(82.0), NOTHING, "값이 조금 흔들려도 다시 알리지 않음");
        assert_eq!(read(95.0), ["five 5% 남음"]);
        assert_eq!(read(100.0), NOTHING);
    }

    #[test]
    fn says_when_the_limit_comes_back() {
        let text = |style| low(&limit("주간", 85.4, Some(9_600.0)), 85.4, &choice(vec![], style), START);
        assert_eq!(text(ResetTime::Remaining), "주간 15% 남음, 2h 40m 뒤 초기화");
        assert!(text(ResetTime::Hour24).ends_with(" 초기화"));
        let used = Choice { measure: Measure::Used, ..choice(vec![], ResetTime::Hour24) };
        assert_eq!(low(&limit("주간", 85.0, None), 85.0, &used, START), "주간 85% 사용");
    }

    #[test]
    fn only_the_chosen_services_and_limits_are_told() {
        let five = |used, end| Limit { period_seconds: Some(18_000), ..limit("5시간", used, Some(end)) };
        let model = |used, end| Limit { is_base: false, ..limit("Fable", used, Some(end)) };
        let told = |choice: &Choice| {
            let mut memory = Memory::default();
            let mut read = |after: f64, limits: &[Limit]| {
                let at = START.plus(after);
                memory.alerts(Service::Claude, limits, at, choice, at).len()
            };
            read(0.0, &[five(50.0, 1_000.0), model(50.0, 1_000.0)]);
            let low = read(10.0, &[five(85.0, 1_000.0), model(85.0, 1_000.0)]);
            // Fable은 초기화되고 5시간은 끝난 뒤 목록에서 빠진다.
            (low, read(1_100.0, &[model(1.0, 9_000.0)]))
        };
        let all = choice(vec![20], ResetTime::Hour24);
        assert_eq!(told(&all), (2, 2));
        assert_eq!(told(&Choice { items: Some([Item::FiveHour].into()), ..all.clone() }), (1, 1));
        assert_eq!(told(&Choice { items: Some([Item::Models].into()), ..all.clone() }), (1, 1));
        assert_eq!(told(&Choice { items: Some(BTreeSet::new()), ..all.clone() }), (0, 0));
        assert_eq!(told(&Choice { services: Some([Service::Codex].into()), ..all.clone() }), (0, 0));
        assert_eq!(told(&Choice { services: Some([Service::Claude].into()), ..all }), (2, 2));
    }

    #[test]
    fn turning_a_limit_on_later_does_not_tell_old_news() {
        let mut memory = Memory::default();
        let all = choice(vec![20, 10], ResetTime::Hour24);
        let none = Choice { items: Some(BTreeSet::new()), ..all.clone() };
        let mut read = |used, choice: &Choice| {
            memory.alerts(Service::Claude, &[limit("week", used, Some(9_000.0))], START, choice, START).len()
        };
        assert_eq!((read(50.0, &none), read(85.0, &none)), (0, 0));
        assert_eq!((read(86.0, &all), read(92.0, &all)), (0, 1));
    }

    #[test]
    fn is_quiet_about_a_limit_seen_for_the_first_time() {
        assert_eq!(Account::new(Service::Claude).read_five(0.0, 95.0, Some(1_000.0)), NOTHING);
    }

    #[test]
    fn alerts_again_in_a_new_period() {
        let mut account = Account::new(Service::Claude);
        account.read_five(0.0, 95.0, Some(1_000.0));
        assert_eq!(account.read_five(1_100.0, 2.0, Some(19_000.0)), RESET);
        assert_eq!(account.read_five(2_000.0, 85.0, Some(19_000.0)), ["five 15% 남음"]);
    }

    #[test]
    fn a_new_period_that_is_already_low_says_both() {
        let mut account = Account::new(Service::Claude);
        account.read_five(0.0, 95.0, Some(1_000.0));
        assert_eq!(account.read_five(1_100.0, 92.0, Some(19_000.0)), ["five 초기화됨", "five 8% 남음"]);
        assert_eq!(account.read_five(1_200.0, 92.0, Some(19_000.0)), NOTHING);
    }

    #[test]
    fn notices_a_reset_by_a_credit_before_the_time() {
        let mut account = Account::new(Service::Codex);
        account.read_five(0.0, 100.0, Some(1_000.0));
        assert_eq!(account.read_five(100.0, 0.0, Some(18_000.0)), RESET);
    }

    #[test]
    fn a_period_that_has_not_started_counts_as_a_reset() {
        let mut account = Account::new(Service::Claude);
        account.read_five(0.0, 40.0, Some(1_000.0));
        assert_eq!(account.read_five(1_100.0, 0.0, None), RESET);
        assert_eq!(account.read_five(1_200.0, 0.0, None), NOTHING);
    }

    #[test]
    fn a_limit_that_disappears_after_its_end_counts_as_a_reset_once() {
        let weekly = [limit("week", 10.0, Some(500_000.0))];
        let mut account = Account::new(Service::Claude);
        account.read_five(0.0, 95.0, Some(1_000.0));
        assert_eq!(account.read(500.0, &weekly), NOTHING, "끝나기 전에 빠진 것은 초기화가 아님");
        assert_eq!(account.read_five(600.0, 96.0, Some(1_000.0)), NOTHING, "같은 선을 다시 알리지 않음");
        assert_eq!(account.read(1_100.0, &[]), NOTHING, "아무것도 읽지 못함");
        assert_eq!(account.read(1_100.0, &weekly), RESET);
        assert_eq!(account.read(1_200.0, &weekly), NOTHING);
        assert_eq!(account.read_five(2_000.0, 3.0, Some(20_000.0)), NOTHING);
    }

    #[test]
    fn a_limit_that_comes_back_already_low_is_alerted() {
        let mut account = Account::new(Service::Claude);
        account.read_five(0.0, 50.0, Some(1_000.0));
        assert_eq!(account.read(1_100.0, &[limit("week", 10.0, Some(500_000.0))]), RESET);
        assert_eq!(account.read_five(2_000.0, 85.0, Some(20_000.0)), ["five 15% 남음"]);
    }

    #[test]
    fn another_account_in_antigravity_is_not_a_reset() {
        let mut account = Account::new(Service::Antigravity);
        account.read_five(0.0, 90.0, Some(1_000.0));
        assert_eq!(account.read_five(100.0, 10.0, Some(9_000.0)), NOTHING);
        assert_eq!(account.read_five(9_100.0, 0.0, Some(30_000.0)), RESET);
    }

    #[test]
    fn a_moving_reset_time_alone_is_not_a_reset() {
        let mut account = Account::new(Service::Claude);
        account.read_five(0.0, 85.0, Some(1_000.0));
        assert_eq!(account.read_five(0.0, 85.0, Some(1_200.0)), NOTHING);
    }

    #[test]
    fn a_value_that_could_not_be_read_is_not_a_change() {
        let mut account = Account::new(Service::Claude);
        account.read_five(0.0, 85.0, Some(1_000.0));
        let unknown = Limit { used_percent: None, ..limit("five", 0.0, Some(1_000.0)) };
        assert_eq!(account.read(10.0, &[unknown]), NOTHING);
        assert_eq!(account.read_five(20.0, 86.0, Some(1_000.0)), NOTHING);
    }

    #[test]
    fn an_old_reading_neither_alerts_nor_is_remembered() {
        let (mut memory, choice) = (Memory::default(), choice(vec![20], ResetTime::Remaining));
        memory.alerts(Service::Claude, &[limit("five", 50.0, None)], START, &choice, START);
        let before = memory.clone();
        let low = [limit("five", 90.0, None)];
        assert_eq!(memory.alerts(Service::Claude, &low, START, &choice, START.plus(1_800.0)), NOTHING);
        assert_eq!(memory, before);
    }
}
