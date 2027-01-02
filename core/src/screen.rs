//! 화면에 그대로 옮길 글과 비율. 맥과 윈도우는 모양과 색만 정한다.

use crate::account::{Account, LoginKind};
use crate::accounts::organization;
use crate::host::Problem;
use crate::ledger::Record;
use crate::reading::{CreditKind, CreditScope, FIVE_HOURS, Limit, Reading, Service, WEEK};
use crate::schedule::{LONGEST_INTERVAL, NextCheck};
use crate::time::UnixTime;
use crate::wording::{
    ResetTime, credits, elapsed, money, plan_name, remaining, reset, resets, restriction, whole_percent,
};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

/// 이보다 적게 남은 초기화권은 곧 만료되는 것으로 알린다.
const EXPIRING_SOON: f64 = 2.0 * 86_400.0;

#[derive(Clone, Copy, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Measure {
    #[default]
    Remaining,
    Used,
}

/// 메뉴바나 작업 표시줄에 보일 기본 한도
#[derive(Clone, Copy, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BarLimits {
    #[default]
    FiveHour,
    Weekly,
    Both,
}

/// 한도와 그 밖에 보이는 것의 종류. 무엇을 보일지와 알릴지를 이것으로 고른다.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Item {
    FiveHour,
    Weekly,
    Models,
    ResetCredits,
}

impl Item {
    /// 기본 한도인데 기간을 모르거나 5시간도 주간도 아니면 None이다.
    pub fn of(limit: &Limit) -> Option<Self> {
        match (limit.is_base, limit.period_seconds) {
            (false, _) => Some(Self::Models),
            (true, Some(FIVE_HOURS)) => Some(Self::FiveHour),
            (true, Some(WEEK)) => Some(Self::Weekly),
            (true, _) => None,
        }
    }

    /// 종류를 모르는 기본 한도는 따로 고를 수 없어, 5시간이나 주간을 골랐으면 함께 고른 것으로 본다.
    pub fn is_chosen(item: Option<Self>, chosen: &BTreeSet<Self>) -> bool {
        item.map_or(chosen.contains(&Self::FiveHour) || chosen.contains(&Self::Weekly), |item| chosen.contains(&item))
    }
}

/// 사용자가 고른 표시 방식
#[derive(Clone, Debug, Default, Deserialize)]
pub struct Style {
    pub measure: Measure,
    pub reset_time: ResetTime,
    pub bar_limits: BarLimits,
    /// 메뉴바나 작업 표시줄에 초기화권 수를 보인다.
    #[serde(default)]
    pub bar_credits: bool,
    pub items: BTreeSet<Item>,
}

/// 앱이 지금 아는 것
#[derive(Clone, Debug, Default, Deserialize)]
pub struct Situation {
    /// 보이는 계정. 사용자가 정한 순서다.
    pub accounts: Vec<Account>,
    pub records: BTreeMap<String, Record>,
    /// 서비스마다 메뉴바에 고른 계정
    pub menu_bar: BTreeMap<Service, String>,
    pub next_checks: BTreeMap<String, NextCheck>,
    /// 묻고 있는 계정
    pub checking: BTreeSet<String>,
}

/// 사용한 양으로 나눈 색 단계
#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Level {
    Unknown,
    Plenty,
    Caution,
    Warning,
    Critical,
    Exhausted,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Gauge {
    pub id: String,
    pub title: String,
    pub short_title: String,
    /// 68. 모르면 -
    pub number: String,
    /// 68%. 모르면 -
    pub percent: String,
    pub level: Level,
    /// 막대를 채울 비율. 모르면 None이다.
    pub fill: Option<f64>,
    /// 한도 기간이 지난 만큼의 자리. 막대와 같은 기준이다.
    pub pace: Option<f64>,
    /// 고른 모양의 초기화 시각. 새 값을 기다리면 「확인 중」이다.
    pub reset: Option<String>,
    /// `reset`이 없는 까닭
    pub reason: Option<String>,
    /// 2h 16m
    pub remaining: Option<String>,
}

/// 한도 아래에 한 줄씩 붙는 것. 있는 계정에만 나온다.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Extra {
    pub title: String,
    pub detail: Option<String>,
    pub value: String,
}

/// 메뉴바나 작업 표시줄에 보일 것
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Bar {
    pub gauges: Vec<Gauge>,
    /// 다 쓴 한도가 있으면 언제 풀리는지, 없으면 첫 한도의 초기화 시각. 막혔는데 언제 풀리는지 모르면 None이다.
    pub reset: Option<String>,
    /// 보이는 한도가 남아 있어도 다른 기본 한도를 다 썼거나 서버가 계정 전체를 막아서 쓸 수 없음
    pub is_blocked: bool,
    /// 고르지 않은 계정을 작은 막대 하나로 보일 때 쓰는, 가장 먼저 막힐 한도
    pub tightest: Option<Gauge>,
    /// 보이기로 했고 하나라도 있을 때만 있다.
    pub credits: Option<BarCredits>,
    /// 화면을 보지 않고도 알 수 있게 읽어 주는 글
    pub spoken: String,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct BarCredits {
    /// ↺3
    pub text: String,
    pub expires_soon: bool,
}

/// 요약에서 이름 아래에 쓰는 한 줄
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct SummaryNote {
    pub text: String,
    /// 읽지 못했거나 쓸 수 없는 까닭
    pub is_warning: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Remedy {
    SignIn,
    /// 운영체제에 로그인을 읽게 해 달라고 묻는다.
    Permit,
}

/// 사용자가 단추를 눌러 풀 수 있는 문제
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Fix {
    pub remedy: Remedy,
    /// 단추에 쓰는 글
    pub title: String,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Row {
    pub account: Account,
    pub is_in_menu_bar: bool,
    /// 계정 목록에서 이름 아래에 쓰는 메일, 조직, 요금제. 모두 이름에 있으면 어디서 찾은 로그인인지다.
    pub detail: String,
    /// 이름 옆에 붙이는 상태. 지금 값이면 None이다.
    pub note: Option<String>,
    /// 계정 목록에 쓰는 상태. 지금 값이면 다음 조회까지 남은 시간이다.
    pub status: String,
    pub has_problem: bool,
    pub fix: Option<Fix>,
    /// 풀기 전에는 보일 값이 없는 계정. 메뉴바와 사용량 목록에는 넣지 않고 연결할 것으로 보인다.
    pub needs_connecting: bool,
    /// 메뉴바의 값이 지금 값이 아닌 까닭. 잠깐 막힌 것이나 조회 중인 것은 메뉴바가 깜박이지 않게 뺀다.
    pub stale_reason: Option<String>,
    /// 사용자가 보이기로 한 한도
    pub gauges: Vec<Gauge>,
    pub extras: Vec<Extra>,
    /// 표의 칸. 보이지 않기로 한 칸도 들어 있다.
    pub five_hour: Option<Gauge>,
    pub weekly: Option<Gauge>,
    pub summary_note: Option<SummaryNote>,
    /// 표에서 이름 아래에 쓰는 상태나 모델별 한도와 초기화권
    pub table_note: Option<String>,
    /// 모델별 한도까지 쓸 자리가 없는 모양에서 이름 옆에 쓰는 상태나 초기화권
    pub brief_note: Option<String>,
    /// 표의 한 줄을 읽어 주는 글. 칸 이름은 제목 줄에만 있어 소리로 들으면 숫자만 남는다.
    pub table_spoken: String,
    pub bar: Bar,
}

pub fn rows(situation: &Situation, style: &Style, now: UnixTime) -> Vec<Row> {
    let view = |account| View {
        account,
        record: situation.records.get(&account.id).cloned().unwrap_or_default().without_ended(now),
        blocked_until: situation.next_checks.get(&account.id).and_then(|next| next.blocked_until),
        is_checking: situation.checking.contains(&account.id),
        style,
        now,
    };
    let views: Vec<_> = situation.accounts.iter().map(view).collect();
    let row = |view: &View| {
        let shown = in_menu_bar(&situation.accounts, &situation.records, &situation.menu_bar, view.account.service);
        let is_in_menu_bar = shown.is_some_and(|shown| shown.id == view.account.id);
        view.row(is_in_menu_bar, situation.next_checks.get(&view.account.id))
    };
    views.iter().map(row).collect()
}

/// 메뉴바에 보이는 계정. 고른 적이 없거나 고른 계정이 사라졌거나 먼저 연결해야 하면 보일 수 있는 첫 계정이다.
pub fn in_menu_bar<'a>(
    accounts: &'a [Account],
    records: &BTreeMap<String, Record>,
    chosen: &BTreeMap<Service, String>,
    service: Service,
) -> Option<&'a Account> {
    let is_ready = |account: &&Account| {
        account.service == service && !records.get(&account.id).is_some_and(|record| needs_connecting(service, record))
    };
    let mut candidates = accounts.iter().filter(is_ready);
    let chosen = chosen.get(&service);
    candidates.clone().find(|account| Some(&account.id) == chosen).or_else(|| candidates.next())
}

/// 풀기 전에는 보일 값이 없는 계정인지
fn needs_connecting(service: Service, record: &Record) -> bool {
    record.reading.is_none() && remedy(service, record).is_some()
}

/// 사용자가 단추를 눌러 풀 수 있는 문제면 그 방법과 단추의 글
fn remedy(service: Service, record: &Record) -> Option<(Remedy, &'static str)> {
    match (record.problem?, service) {
        (Problem::NeedsPermission, _) => Some((Remedy::Permit, text!("허용", "Allow"))),
        // 로그아웃한 AGY는 보고를 끝내지 못한 것으로 보이기도 한다.
        (Problem::LoginExpired | Problem::ReportFailed, Service::Antigravity) => {
            Some((Remedy::SignIn, text!("로그인", "Sign In")))
        }
        // Claude는 웹 로그인처럼 Claude Code가 없어도 되는 방법을 고를 수 있다. 나머지는 로그인하면서 설치한다.
        (Problem::LoginExpired, _) | (Problem::ExecutableNotFound, Service::Claude) => {
            Some((Remedy::SignIn, text!("다시 로그인", "Sign In Again")))
        }
        (Problem::ExecutableNotFound, _) => Some((Remedy::SignIn, text!("설치하고 로그인", "Install and Sign In"))),
        _ => None,
    }
}

struct View<'a> {
    account: &'a Account,
    record: Record,
    blocked_until: Option<UnixTime>,
    is_checking: bool,
    style: &'a Style,
    now: UnixTime,
}

impl View<'_> {
    fn row(&self, is_in_menu_bar: bool, next: Option<&NextCheck>) -> Row {
        let of = |item| self.limits().iter().find(|limit| Item::of(limit) == Some(item));
        let (five_hour, weekly) = (of(Item::FiveHour), of(Item::Weekly));
        let next = next.map(|next| match next.at > self.now {
            true => message!("{} 뒤 조회", "Next check in {}", remaining(next.at, self.now)),
            false => text!("곧 조회", "Checking soon").into(),
        });
        Row {
            account: self.account.clone(),
            is_in_menu_bar,
            detail: self.detail(),
            status: self.state().or(next).unwrap_or_default(),
            note: self.note(),
            has_problem: self.shows_problem(),
            fix: self.fix(),
            needs_connecting: needs_connecting(self.account.service, &self.record),
            stale_reason: self.stale_reason(),
            gauges: self
                .limits()
                .iter()
                .filter(|limit| self.shows_limit(limit))
                .map(|limit| self.gauge(limit))
                .collect(),
            extras: self.extras(),
            five_hour: five_hour.map(|limit| self.gauge(limit)),
            weekly: weekly.map(|limit| self.gauge(limit)),
            summary_note: self.summary_note(),
            table_note: self.table_note(),
            brief_note: self.note().or_else(|| self.credits_mark()),
            table_spoken: self.table_spoken(five_hour, weekly),
            bar: self.bar(five_hour, weekly),
        }
    }

    fn detail(&self) -> String {
        let (name, owner) = (&self.account.name, &self.account.owner);
        let plan = self.record.reading.as_ref().and_then(|reading| reading.plan.as_deref()).map(plan_name);
        let parts = [owner.email.clone(), organization(self.account.service, owner), plan];
        let new = parts.into_iter().flatten().filter(|part| !name.contains(part.as_str()));
        let place = match self.account.logins.first().map(|login| login.kind) {
            Some(LoginKind::Web) => text!("웹 로그인", "Web login"),
            Some(LoginKind::Managed) => text!("이 앱에서 만든 로그인", "Created in this app"),
            Some(LoginKind::Folder) => text!("다른 폴더의 로그인", "Login in another folder"),
            Some(LoginKind::Default) | None => text!("터미널 로그인", "Terminal login"),
        };
        joined(new).unwrap_or_else(|| place.into())
    }

    fn shows(&self, item: Item) -> bool {
        self.style.items.contains(&item)
    }

    fn shows_limit(&self, limit: &Limit) -> bool {
        Item::is_chosen(Item::of(limit), &self.style.items)
    }

    /// 5시간과 주간이 남아 있어도 계정 전체를 쓸 수 없는 까닭
    fn restriction(&self) -> Option<&'static str> {
        self.record.reading.as_ref()?.restriction.as_deref().map(restriction)
    }

    fn limits(&self) -> &[Limit] {
        self.record.reading.as_ref().map_or(&[], |reading| &reading.limits)
    }

    fn measured(&self, used: f64) -> f64 {
        if self.style.measure == Measure::Used { used } else { 100.0 - used }
    }

    fn unit(&self) -> &'static str {
        if self.style.measure == Measure::Used { text!("사용", "used") } else { text!("남음", "left") }
    }

    fn gauge(&self, limit: &Limit) -> Gauge {
        let fraction = |used: f64| (self.measured(used) / 100.0).clamp(0.0, 1.0);
        let number = limit.used_percent.map(|used| whole_percent(self.measured(used)).to_string());
        let has_ended = limit.resets_at.is_some_and(|reset| reset <= self.now);
        let reset = match has_ended {
            true => Some(text!("확인 중", "Checking").into()),
            false => reset(limit.resets_at, self.style.reset_time, self.now),
        };
        Gauge {
            id: limit.id.clone(),
            title: limit.title.clone(),
            short_title: limit.short_title.clone(),
            percent: number.as_ref().map_or("-".into(), |number| format!("{number}%")),
            number: number.unwrap_or("-".into()),
            level: level(limit.used_percent),
            fill: limit.used_percent.map(fraction),
            pace: self.elapsed(limit).map(|elapsed| fraction(elapsed * 100.0)),
            reason: match (&reset, limit.used_percent) {
                (Some(_), _) => None,
                (None, None) => Some(text!("값을 읽지 못함", "Couldn't read").into()),
                (None, Some(_)) => Some(text!("시작 전", "Not started").into()),
            },
            reset,
            remaining: limit.resets_at.filter(|reset| *reset > self.now).map(|reset| remaining(reset, self.now)),
        }
    }

    /// 한도 기간에서 지난 비율. 시작하지 않았거나 이미 끝난 한도는 None이다.
    fn elapsed(&self, limit: &Limit) -> Option<f64> {
        let period = limit.period_seconds.filter(|period| *period > 0)? as f64;
        let elapsed = 1.0 - limit.resets_at?.since(self.now) / period;
        (0.0..=1.0).contains(&elapsed).then_some(elapsed)
    }

    fn extras(&self) -> Vec<Extra> {
        let Some(reading) = &self.record.reading else { return Vec::new() };
        let mut extras = Vec::new();
        if let Some(count) = self.reset_credits(reading) {
            let credits = reading.reset_credits.iter();
            // 이 판보다 먼저 적힌 기록에는 종류가 없다.
            let known: Vec<_> = credits.clone().flat_map(|credits| &credits.kinds).cloned().collect();
            let whole = credits.map(|credits| CreditKind {
                scope: CreditScope::Unknown,
                count,
                expires_at: credits.expires_at,
            });
            let kinds = if known.is_empty() { whole.collect() } else { known };
            extras.extend(kinds.iter().map(|kind| self.credit(kind)));
        }
        let mut add = |title: &str, value| extras.push(Extra { title: title.into(), detail: None, value });
        if let Some(extra) = reading.extra_usage.as_ref().filter(|extra| extra.is_enabled) {
            add(text!("추가 사용", "Extra usage"), money(extra));
        }
        if let Some(text) = reading.credits.as_ref().and_then(credits) {
            add(text!("크레딧", "Credits"), text);
        }
        extras
    }

    fn credit(&self, kind: &CreditKind) -> Extra {
        let scope = match kind.scope {
            CreditScope::All => Some(text!("전체 한도", "all limits")),
            CreditScope::FiveHour => Some(text!("5시간만", "5-hour only")),
            CreditScope::Weekly => Some(text!("주간만", "weekly only")),
            CreditScope::Unknown => None,
        };
        let is_countdown = self.style.reset_time == ResetTime::Remaining;
        let expiry = reset(kind.expires_at, self.style.reset_time, self.now).map(|expiry| {
            if is_countdown {
                message!("{expiry} 뒤 만료", "expires in {expiry}")
            } else {
                message!("{expiry}까지", "until {expiry}")
            }
        });
        Extra {
            title: text!("초기화권", "Reset credits").into(),
            detail: joined(scope.map(str::to_owned).into_iter().chain(expiry)),
            value: message!("{}개", "{}", kind.count),
        }
    }

    fn bar_credits(&self) -> Option<BarCredits> {
        let credits = self.record.reading.as_ref()?.reset_credits.as_ref()?;
        let left = credits.expires_at.map(|end| end.since(self.now));
        (self.style.bar_credits && credits.count > 0).then(|| BarCredits {
            text: format!("↺{}", credits.count),
            expires_soon: left.is_some_and(|left| (0.0..=EXPIRING_SOON).contains(&left)),
        })
    }

    fn reset_credits(&self, reading: &Reading) -> Option<u32> {
        let count = reading.reset_credits.as_ref()?.count;
        (count > 0 && self.shows(Item::ResetCredits)).then_some(count)
    }

    /// 5시간과 주간 칸에 들어가지 않는 한도
    fn other_limits(&self) -> Vec<String> {
        let has_column = |limit: &Limit| matches!(Item::of(limit), Some(Item::FiveHour | Item::Weekly));
        let others = self.limits().iter().filter(|limit| !has_column(limit) && self.shows_limit(limit));
        others.map(|limit| format!("{} {}", limit.short_title, self.gauge(limit).percent)).collect()
    }

    fn reset_credit_count(&self) -> Option<u32> {
        self.record.reading.as_ref().and_then(|reading| self.reset_credits(reading))
    }

    /// 칸에 들어가지 않는 한도와 초기화권
    fn footnote(&self) -> Option<String> {
        let credits = self.reset_credit_count().map(|count| message!("초기화권 {count}개", "Reset credits: {count}"));
        joined(self.other_limits().into_iter().chain(credits))
    }

    fn summary_note(&self) -> Option<SummaryNote> {
        let warning = self.stale_reason().or_else(|| self.restriction().map(str::to_owned));
        let is_warning = warning.is_some();
        let has_base = self.limits().iter().any(|limit| limit.is_base);
        let text = warning.or_else(|| self.note().filter(|_| !has_base)).or_else(|| self.footnote())?;
        Some(SummaryNote { text, is_warning })
    }

    /// 칸이 좁아 초기화권을 기호로 쓴다.
    fn table_note(&self) -> Option<String> {
        self.note().or_else(|| joined(self.credits_mark().into_iter().chain(self.other_limits())))
    }

    fn credits_mark(&self) -> Option<String> {
        self.reset_credit_count().map(|count| format!("↺ {count}"))
    }

    fn table_spoken(&self, five_hour: Option<&Limit>, weekly: Option<&Limit>) -> String {
        let columns = [five_hour, weekly].into_iter().flatten().filter(|limit| self.shows_limit(limit));
        let cells = columns.map(|limit| {
            let gauge = self.gauge(limit);
            let reset = resets(limit.resets_at, self.style.reset_time, self.now).or(gauge.reset).or(gauge.reason);
            format!("{} {} {}, {}", gauge.title, gauge.percent, self.unit(), reset.unwrap_or_default())
        });
        let names = [self.account.service.name().to_owned(), self.account.name.clone()];
        joined(names.into_iter().chain(cells).chain(self.note().or_else(|| self.footnote()))).unwrap_or_default()
    }

    fn bar(&self, five_hour: Option<&Limit>, weekly: Option<&Limit>) -> Bar {
        let base = || self.limits().iter().filter(|limit| limit.is_base);
        // 5시간이 없는 요금제는 주간을, 주간이 없으면 5시간을 보인다. 둘 다 없으면 있는 기본 한도를 보인다.
        let chosen = match self.style.bar_limits {
            BarLimits::FiveHour => [five_hour.or(weekly), None],
            BarLimits::Weekly => [weekly.or(five_hour), None],
            BarLimits::Both => [five_hour, weekly],
        };
        let mut limits: Vec<_> = chosen.into_iter().flatten().collect();
        if limits.is_empty() {
            limits.extend(base().next());
        }
        // 둘 다 다 썼으면 늦게 풀리는 쪽까지 쓸 수 없다.
        let end = |limit: &Limit| limit.resets_at.map_or(f64::INFINITY, |reset| reset.0);
        let blocking = base()
            .filter(|limit| level(limit.used_percent) == Level::Exhausted)
            .max_by(|first, second| end(first).total_cmp(&end(second)));
        let used = |limit: &Limit| limit.used_percent.unwrap_or(-1.0);
        let tightest = base()
            .filter(|limit| limit.used_percent.is_some())
            .max_by(|first, second| used(first).total_cmp(&used(second)));
        // 계정 전체가 막힌 것은 5시간이 초기화되어도 풀리지 않는다.
        let next = blocking.or_else(|| limits.first().copied().filter(|_| self.restriction().is_none()));
        Bar {
            reset: reset(next.and_then(|limit| limit.resets_at), self.style.reset_time, self.now),
            is_blocked: blocking.is_some() || self.restriction().is_some(),
            tightest: tightest.map(|limit| self.gauge(limit)),
            credits: self.bar_credits(),
            spoken: self.spoken(&limits, blocking),
            gauges: limits.into_iter().map(|limit| self.gauge(limit)).collect(),
        }
    }

    fn spoken(&self, limits: &[&Limit], blocking: Option<&Limit>) -> String {
        // 보이지 않는 한도가 막고 있으면 그것도 알린다.
        let hidden = blocking.filter(|blocking| limits.iter().all(|limit| limit.id != blocking.id));
        let values = limits.iter().copied().chain(hidden).map(|limit| {
            let value = format!("{} {} {}", limit.title, self.gauge(limit).percent, self.unit());
            let is_blocking = blocking.is_some_and(|blocking| blocking.id == limit.id);
            let reset = resets(limit.resets_at.filter(|_| is_blocking), self.style.reset_time, self.now);
            reset.map_or(value.clone(), |reset| format!("{value}({reset})"))
        });
        let values = values.collect::<Vec<_>>().join(", ");
        let name = format!("{} {}", self.account.service.name(), self.account.name);
        let restriction = self.restriction().unwrap_or_default().to_owned();
        let parts = [name, values, restriction, self.stale_reason().unwrap_or_default()];
        parts.into_iter().filter(|part| !part.is_empty()).collect::<Vec<_>>().join(" ")
    }

    /// 읽지 못한 까닭에는 지금 보이는 값이 얼마나 지난 것인지 붙인다.
    fn note(&self) -> Option<String> {
        let state = self.state()?;
        Some(if self.shows_problem() { self.with_age(state) } else { state })
    }

    /// 상태에 쓴 글이 읽지 못한 까닭인지. 다시 묻는 중이거나 잠깐 실패한 것은 문제로 보이지 않는다.
    fn shows_problem(&self) -> bool {
        self.state().is_some_and(|state| self.problem() == Some(state))
    }

    fn with_age(&self, reason: String) -> String {
        let read_at = self.record.reading.as_ref().map(|reading| reading.fetched_at);
        match read_at.filter(|read_at| self.now.since(*read_at) >= 60.0) {
            Some(read_at) => message!("{reason}, {} 값", "{reason}, as of {}", elapsed(read_at, self.now)),
            None => reason,
        }
    }

    fn state(&self) -> Option<String> {
        // 로그인이나 설치가 필요하면 묻는 동안에도 그것을 보인다. 물어도 같은 답이라 「조회 중」이 까닭만 가린다.
        if self.is_checking && !self.record.problem.is_some_and(Problem::needs_user) {
            return Some(text!("조회 중", "Checking").into());
        }
        if let Some(text) = self.retry().or_else(|| self.problem()) {
            return Some(text);
        }
        match &self.record.reading {
            None => self.record.problem.is_none().then(|| text!("확인 중", "Checking").into()),
            Some(_) => self.restriction().map(str::to_owned).or(self.aged()),
        }
    }

    /// 실패를 적지도 못하면 문제가 없는 옛 기록만 남는다. 가장 긴 주기를 한 번 넘게 놓쳤으면 지난 값이라고 알린다.
    fn aged(&self) -> Option<String> {
        let read_at = self.record.reading.as_ref()?.fetched_at;
        let is_old = !self.is_checking && self.now.since(read_at) > 2.0 * LONGEST_INTERVAL;
        is_old.then(|| message!("{} 값", "As of {}", elapsed(read_at, self.now)))
    }

    fn stale_reason(&self) -> Option<String> {
        self.problem().map(|reason| self.with_age(reason)).or_else(|| {
            let reading = self.record.reading.as_ref()?;
            (self.now.since(reading.fetched_at) > LONGEST_INTERVAL).then(|| self.retry()).flatten().or(self.aged())
        })
    }

    fn retry(&self) -> Option<String> {
        let until = self.blocked_until.filter(|until| *until > self.now)?;
        Some(message!("{} 뒤 다시 조회", "Retrying in {}", remaining(until, self.now)))
    }

    fn fix(&self) -> Option<Fix> {
        let (remedy, title) = remedy(self.account.service, &self.record)?;
        self.problem().map(|_| Fix { remedy, title: title.into() })
    }

    /// 잠깐의 실패 한 번으로 화면을 바꾸지 않는다.
    fn problem(&self) -> Option<String> {
        let problem = self.record.problem?;
        let is_passing = matches!(problem, Problem::Unavailable | Problem::ReportFailed) && self.record.failures < 2;
        if is_passing && self.record.reading.is_some() {
            return None;
        }
        let text = match (problem, self.account.service) {
            (Problem::LoginExpired, Service::Antigravity) => text!("로그인 안 됨", "Not signed in"),
            (Problem::LoginExpired, _) => text!("로그인 만료", "Login expired"),
            (Problem::RefreshRequired, _) => text!("새로고침 필요", "Refresh needed"),
            (Problem::NeedsPermission, _) => text!("허용 필요", "Permission needed"),
            (Problem::ExecutableNotFound, Service::Claude) => {
                text!("Claude Code가 설치되지 않음", "Claude Code isn't installed")
            }
            (Problem::ExecutableNotFound, Service::Codex) => text!("Codex가 설치되지 않음", "Codex isn't installed"),
            (Problem::ExecutableNotFound, Service::Antigravity) => {
                text!("Antigravity CLI가 설치되지 않음", "Antigravity CLI isn't installed")
            }
            (Problem::ExecutableRejected, _) => {
                text!("Antigravity CLI의 서명을 확인하지 못함", "Couldn't verify Antigravity CLI's signature")
            }
            (Problem::UnsupportedVersion | Problem::ReportDisabled, _) => {
                text!("Antigravity CLI 업데이트 필요", "Antigravity CLI needs an update")
            }
            (Problem::ReportFailed, _) => text!("Antigravity CLI가 답하지 않음", "Antigravity CLI didn't respond"),
            (Problem::AccountChanged, _) => text!("로그인이 바뀜", "Login changed"),
            (Problem::Unavailable, _) => text!("조회 실패", "Couldn't check"),
        };
        Some(text.into())
    }
}

fn joined(parts: impl Iterator<Item = String>) -> Option<String> {
    let parts: Vec<_> = parts.collect();
    (!parts.is_empty()).then(|| parts.join(", "))
}

fn level(used: Option<f64>) -> Level {
    match used {
        None => Level::Unknown,
        Some(used) if used >= 100.0 => Level::Exhausted,
        Some(used) if used >= 90.0 => Level::Critical,
        Some(used) if used >= 75.0 => Level::Warning,
        Some(used) if used >= 50.0 => Level::Caution,
        Some(_) => Level::Plenty,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::account::{Login, Owner};
    use crate::reading::ResetCredits;

    const NOW: UnixTime = UnixTime(1_800_000_000.0);

    fn style() -> Style {
        let items = [Item::FiveHour, Item::Weekly, Item::Models, Item::ResetCredits].into();
        Style { reset_time: ResetTime::Remaining, items, ..Style::default() }
    }

    fn limit(title: &str, period: i64, used: Option<f64>, resets_in: Option<f64>) -> Limit {
        Limit {
            id: title.into(),
            title: title.into(),
            short_title: title.into(),
            is_base: ["5시간", "주간"].contains(&title),
            period_seconds: Some(period),
            used_percent: used,
            resets_at: resets_in.map(|seconds| NOW.plus(seconds)),
            is_identifiable: true,
        }
    }

    fn five(used: f64) -> Limit {
        limit("5시간", 18_000, Some(used), Some(3_600.0))
    }

    fn week(used: f64) -> Limit {
        limit("주간", 604_800, Some(used), Some(200_000.0))
    }

    fn credits(kinds: &[(CreditScope, u32, f64)]) -> ResetCredits {
        let listed = kinds.iter().map(|(scope, count, left)| CreditKind {
            scope: *scope,
            count: *count,
            expires_at: Some(NOW.plus(*left)),
        });
        ResetCredits::new(kinds.iter().map(|kind| kind.1).sum(), listed, NOW)
    }

    fn record(limits: Vec<Limit>) -> Record {
        Record { reading: Some(Reading::new(limits, NOW)), attempted_at: Some(NOW), ..Record::default() }
    }

    fn account(id: &str, service: Service) -> Account {
        Account { id: id.into(), service, name: id.into(), brief_name: None, owner: Owner::default(), logins: vec![] }
    }

    fn situation(record: Record) -> Situation {
        Situation {
            accounts: vec![account("a", Service::Claude)],
            records: [("a".into(), record)].into(),
            ..Situation::default()
        }
    }

    fn row(record: Record) -> Row {
        rows(&situation(record), &style(), NOW).remove(0)
    }

    #[test]
    fn a_gauge_carries_everything_the_screen_draws() {
        let row = row(record(vec![five(32.0), week(58.0), limit("Fable", 604_800, Some(0.0), None)]));
        let five = row.five_hour.unwrap();
        assert_eq!((five.number.as_str(), five.percent.as_str(), five.level), ("68", "68%", Level::Plenty));
        assert_eq!((five.fill, five.pace), (Some(0.68), Some(0.2)), "5시간 가운데 4시간이 지남");
        assert_eq!((five.reset.as_deref(), five.remaining.as_deref()), (Some("1h 00m"), Some("1h 00m")));
        assert_eq!(row.weekly.unwrap().level, Level::Caution);
        assert_eq!(row.gauges.iter().map(|gauge| gauge.title.as_str()).collect::<Vec<_>>(), ["5시간", "주간", "Fable"]);
        assert_eq!((row.gauges[2].reset.clone(), row.gauges[2].reason.as_deref()), (None, Some("시작 전")));
        assert_eq!(row.summary_note, Some(SummaryNote { text: "Fable 100%".into(), is_warning: false }));
    }

    #[test]
    fn a_problem_the_user_can_solve_comes_with_its_button() {
        let failed = |service, problem, reading: Option<Reading>, failures| {
            let record = Record { reading, attempted_at: Some(NOW), problem: Some(problem), failures };
            let situation = Situation { accounts: vec![account("a", service)], ..situation(record) };
            let row = rows(&situation, &style(), NOW).remove(0);
            (row.fix.map(|fix| (fix.remedy, fix.title)), row.needs_connecting, row.is_in_menu_bar)
        };
        let read = || Some(Reading::new(vec![five(32.0)], NOW));
        let sign_in = |title: &str| Some((Remedy::SignIn, title.to_owned()));
        for (service, problem, reading, failures, expected) in [
            (Service::Codex, Problem::LoginExpired, None, 1, (sign_in("다시 로그인"), true, false)),
            (Service::Codex, Problem::LoginExpired, read(), 1, (sign_in("다시 로그인"), false, true)),
            (Service::Antigravity, Problem::LoginExpired, None, 1, (sign_in("로그인"), true, false)),
            (Service::Antigravity, Problem::ReportFailed, read(), 1, (None, false, true)),
            (Service::Claude, Problem::NeedsPermission, None, 1, (Some((Remedy::Permit, "허용".into())), true, false)),
            (Service::Claude, Problem::Unavailable, None, 3, (None, false, true)),
            (Service::Claude, Problem::ExecutableNotFound, read(), 1, (sign_in("다시 로그인"), false, true)),
            (Service::Codex, Problem::ExecutableNotFound, None, 1, (sign_in("설치하고 로그인"), true, false)),
        ] {
            assert_eq!(failed(service, problem, reading, failures), expected, "{service:?} {problem:?} {failures}");
        }
    }

    #[test]
    fn an_account_to_connect_gives_its_place_in_the_menu_bar_to_the_next_one() {
        let expired = Record { problem: Some(Problem::LoginExpired), attempted_at: Some(NOW), ..Record::default() };
        let situation = Situation {
            accounts: vec![account("a", Service::Claude), account("b", Service::Claude)],
            records: [("a".into(), expired), ("b".into(), record(vec![five(32.0)]))].into(),
            menu_bar: [(Service::Claude, "a".into())].into(),
            ..Situation::default()
        };
        let shown: Vec<_> = rows(&situation, &style(), NOW).iter().map(|row| row.is_in_menu_bar).collect();
        assert_eq!(shown, [false, true]);
    }

    #[test]
    fn colors_follow_how_much_is_used() {
        let levels = [None, Some(49.9), Some(50.0), Some(75.0), Some(90.0), Some(99.9), Some(100.0)].map(level);
        use Level::*;
        assert_eq!(levels, [Unknown, Plenty, Caution, Warning, Critical, Critical, Exhausted]);
    }

    #[test]
    fn only_the_chosen_items_and_measure_appear() {
        let mut record = record(vec![five(32.0), week(58.0), limit("Fable", 604_800, Some(10.0), None)]);
        record.reading.as_mut().unwrap().reset_credits = Some(credits(&[(CreditScope::Unknown, 2, 7_200.0)]));
        let shown = rows(&situation(record.clone()), &style(), NOW).remove(0);
        let credit =
            Extra { title: "초기화권".into(), detail: Some("2h 00m 뒤 만료".into()), value: "2개".into() };
        assert_eq!(shown.extras, [credit]);
        assert_eq!(shown.summary_note.unwrap().text, "Fable 90%, 초기화권 2개");
        assert_eq!(shown.table_note.as_deref(), Some("↺ 2, Fable 90%"));
        assert_eq!(shown.brief_note.as_deref(), Some("↺ 2"));
        let spoken =
            "Claude, a, 5시간 68% 남음, 1h 00m 뒤 초기화, 주간 42% 남음, 2d 7h 뒤 초기화, Fable 90%, 초기화권 2개";
        assert_eq!(shown.table_spoken, spoken);

        let style = Style { measure: Measure::Used, items: [Item::Weekly].into(), ..style() };
        let row = rows(&situation(record), &style, NOW).remove(0);
        assert_eq!(row.gauges.iter().map(|gauge| gauge.percent.as_str()).collect::<Vec<_>>(), ["58%"]);
        assert_eq!((row.extras.len(), row.summary_note), (0, None));
        assert_eq!(row.five_hour.unwrap().pace, Some(0.8));
        assert_eq!(row.bar.spoken, "Claude a 5시간 32% 사용");
    }

    #[test]
    fn reset_credits_say_what_they_fill_and_when_they_expire() {
        let mut record = record(vec![five(32.0)]);
        let reading = record.reading.as_mut().unwrap();
        let kinds = [(CreditScope::All, 2, 250_000.0), (CreditScope::FiveHour, 1, 600_000.0)];
        reading.reset_credits = Some(credits(&kinds));
        let lines = |record: &Record| {
            let extras = rows(&situation(record.clone()), &style(), NOW).remove(0).extras;
            extras.into_iter().map(|extra| (extra.detail.unwrap_or_default(), extra.value)).collect::<Vec<_>>()
        };
        let line = |detail: &str, value: &str| (detail.to_owned(), value.to_owned());
        assert_eq!(lines(&record), [line("전체 한도, 2d 21h 뒤 만료", "2개"), line("5시간만, 6d 22h 뒤 만료", "1개")]);
        record.reading.as_mut().unwrap().reset_credits.as_mut().unwrap().kinds.clear();
        assert_eq!(lines(&record), [line("2d 21h 뒤 만료", "3개")], "종류를 적지 않던 때의 기록");
    }

    #[test]
    fn the_bar_counts_reset_credits_when_asked() {
        let bar = |bar_credits, count, left| {
            let mut record = record(vec![five(32.0)]);
            record.reading.as_mut().unwrap().reset_credits = Some(credits(&[(CreditScope::All, count, left)]));
            let style = Style { bar_credits, items: BTreeSet::new(), ..style() };
            rows(&situation(record), &style, NOW).remove(0).bar.credits
        };
        let shown = |expires_soon| Some(BarCredits { text: "↺3".into(), expires_soon });
        assert_eq!(bar(true, 3, 200_000.0), shown(false));
        assert_eq!(bar(true, 3, 100_000.0), shown(true));
        assert_eq!((bar(false, 3, 100_000.0), bar(true, 0, 100_000.0)), (None, None));
    }

    #[test]
    fn an_ended_limit_waits_for_a_new_value() {
        let row = row(record(vec![limit("5시간", 18_000, Some(100.0), Some(-60.0)), week(40.0)]));
        let five = row.five_hour.unwrap();
        assert_eq!((five.percent.as_str(), five.fill, five.level), ("-", None, Level::Unknown));
        assert_eq!((five.reset.as_deref(), five.pace), (Some("확인 중"), None));
        assert!(!row.bar.is_blocked);
        assert_eq!(row.bar.tightest.unwrap().title, "주간");
    }

    #[test]
    fn the_bar_tells_what_its_number_does_not_show() {
        assert_eq!(row(record(vec![five(40.0)])).bar.spoken, "Claude a 5시간 60% 남음");
        let bar = row(record(vec![five(0.0), week(100.0)])).bar;
        assert_eq!(bar.gauges.len(), 1);
        assert!(bar.is_blocked);
        assert_eq!(bar.reset.as_deref(), Some("2d 7h"), "주간이 풀리는 때");
        assert_eq!(bar.spoken, "Claude a 5시간 100% 남음, 주간 0% 남음(2d 7h 뒤 초기화)");
        let with = |failures, problem| Record { failures, problem: Some(problem), ..record(vec![five(40.0)]) };
        assert_eq!(row(with(1, Problem::LoginExpired)).bar.spoken, "Claude a 5시간 60% 남음 로그인 만료");
        assert_eq!(row(with(1, Problem::Unavailable)).bar.spoken, "Claude a 5시간 60% 남음");
    }

    #[test]
    fn the_bar_shows_the_limits_the_user_chose() {
        let titles = |limits: Vec<Limit>, bar_limits| {
            let bar = rows(&situation(record(limits)), &Style { bar_limits, ..style() }, NOW).remove(0).bar;
            bar.gauges.into_iter().map(|gauge| gauge.title).collect::<Vec<_>>()
        };
        assert_eq!(titles(vec![five(1.0), week(1.0)], BarLimits::FiveHour), ["5시간"]);
        assert_eq!(titles(vec![five(1.0), week(1.0)], BarLimits::Both), ["5시간", "주간"]);
        assert_eq!(titles(vec![week(1.0)], BarLimits::FiveHour), ["주간"], "5시간이 없는 요금제");
        assert_eq!(titles(vec![five(1.0)], BarLimits::Weekly), ["5시간"]);
        assert_eq!(titles(vec![], BarLimits::Both), Vec::<String>::new());
    }

    #[test]
    fn a_note_appears_only_when_the_value_is_not_current() {
        let note = |record| row(record).note;
        assert_eq!(note(Record::default()).as_deref(), Some("확인 중"));
        assert_eq!(note(record(vec![])), None);
        let failed = |failures, problem| Record { failures, problem: Some(problem), ..record(vec![]) };
        assert_eq!(note(failed(1, Problem::Unavailable)), None, "한 번 실패는 알리지 않음");
        assert_eq!(note(failed(2, Problem::Unavailable)).as_deref(), Some("조회 실패"));
        assert_eq!(note(failed(1, Problem::LoginExpired)).as_deref(), Some("로그인 만료"));

        let mut blocked = situation(record(vec![]));
        let next = NextCheck { at: NOW.plus(120.0), blocked_until: Some(NOW.plus(120.0)) };
        blocked.next_checks.insert("a".into(), next);
        let blocked_row = rows(&blocked, &style(), NOW).remove(0);
        assert_eq!((blocked_row.note.as_deref(), blocked_row.stale_reason), (Some("2m 뒤 다시 조회"), None));
        let late = rows(&blocked, &style(), NOW.plus(1_900.0)).remove(0);
        assert_eq!(late.stale_reason, None, "막힌 시각이 지나면 다시 물음");
        blocked.next_checks.get_mut("a").unwrap().blocked_until = Some(NOW.plus(2_020.0));
        let late = rows(&blocked, &style(), NOW.plus(1_900.0)).remove(0);
        assert_eq!(late.stale_reason.as_deref(), Some("2m 뒤 다시 조회"));
        blocked.checking.insert("a".into());
        assert_eq!(rows(&blocked, &style(), NOW).remove(0).note.as_deref(), Some("조회 중"));
        let record = blocked.records.get_mut("a").unwrap();
        (record.problem, record.failures) = (Some(Problem::Unavailable), 3);
        assert_eq!(rows(&blocked, &style(), NOW).remove(0).note.as_deref(), Some("조회 중"));
        blocked.records.get_mut("a").unwrap().problem = Some(Problem::ExecutableNotFound);
        blocked.next_checks.clear();
        let note = rows(&blocked, &style(), NOW).remove(0).note;
        assert_eq!(note.as_deref(), Some("Claude Code가 설치되지 않음"), "묻는 동안에도 할 일을 가리지 않음");
    }

    #[test]
    fn the_line_under_the_name_adds_what_the_name_does_not_say() {
        let detail = |name: &str, kind: LoginKind, organization: Option<&str>, plan: Option<&str>| {
            let mut situation = situation(record(vec![five(1.0)]));
            let account = &mut situation.accounts[0];
            (account.name, account.logins) = (name.into(), vec![Login { kind, reference: "/a".into() }]);
            account.owner.email = Some("a@example.com".into());
            account.owner.organization_name = organization.map(str::to_owned);
            let id = account.id.clone();
            situation.records.get_mut(&id).unwrap().reading.as_mut().unwrap().plan = plan.map(str::to_owned);
            rows(&situation, &Style::default(), NOW)[0].detail.clone()
        };
        let folder = LoginKind::Folder;
        assert_eq!(detail("개인", folder, Some("Acme"), Some("prolite")), "a@example.com, Acme, Pro Lite");
        assert_eq!(detail("a@example.com (Acme)", folder, Some("Acme"), None), "다른 폴더의 로그인");
        assert_eq!(detail("a@example.com", LoginKind::Web, None, None), "웹 로그인");
        assert_eq!(detail("a@example.com", folder, None, Some("plus")), "Plus");
    }

    #[test]
    fn an_old_value_says_how_old_it_is() {
        let read_at = |ago: f64| {
            let mut record = Record { failures: 2, problem: Some(Problem::Unavailable), ..record(vec![five(40.0)]) };
            record.reading.as_mut().unwrap().fetched_at = NOW.plus(-ago);
            row(record)
        };
        let old = read_at(1_500.0);
        assert_eq!(old.note.as_deref(), Some("조회 실패, 25분 전 값"));
        assert_eq!(old.stale_reason.as_deref(), Some("조회 실패, 25분 전 값"));
        assert_eq!(old.status, "조회 실패", "계정 목록에는 값이 없음");
        assert_eq!(read_at(30.0).note.as_deref(), Some("조회 실패"));
    }

    #[test]
    fn an_account_blocked_as_a_whole_does_not_look_usable() {
        let blocked = |limits: Vec<Limit>| {
            let mut record = record(limits);
            record.reading.as_mut().unwrap().restriction = Some("workspace_member_credits_depleted".into());
            row(record)
        };
        let row = blocked(vec![five(40.0), week(10.0)]);
        assert!(row.bar.is_blocked);
        assert_eq!(row.bar.reset, None, "5시간이 초기화되어도 풀리지 않음");
        assert_eq!(row.bar.spoken, "Claude a 5시간 60% 남음 팀 크레딧을 다 씀");
        assert_eq!(row.summary_note, Some(SummaryNote { text: "팀 크레딧을 다 씀".into(), is_warning: true }));
        let used_up = blocked(vec![five(40.0), week(100.0)]);
        assert_eq!(used_up.bar.reset.as_deref(), Some("2d 7h"), "다 쓴 한도가 초기화되면 풀림");
    }

    #[test]
    fn a_base_limit_of_another_length_keeps_its_own_name() {
        let other =
            Limit { is_base: true, period_seconds: None, ..limit("기본 (주기 모름)", 1, Some(7.0), None) };
        let monthly = Limit { is_base: true, ..limit("30일", 2_592_000, Some(20.0), None) };
        for (limit, note) in [(other, "기본 (주기 모름) 93%"), (monthly, "30일 80%")] {
            let title = limit.title.clone();
            let row = row(record(vec![limit]));
            assert_eq!((row.five_hour, row.weekly), (None, None));
            assert_eq!((row.table_note.as_deref(), row.summary_note.unwrap().text.as_str()), (Some(note), note));
            assert_eq!((row.gauges.len(), &row.bar.gauges[0].title), (1, &title));
        }
    }

    #[test]
    fn a_workspace_block_says_why() {
        let note = |reason: &str| {
            let mut record = record(vec![five(40.0)]);
            record.reading.as_mut().unwrap().restriction = Some(reason.into());
            row(record).note.unwrap()
        };
        assert_eq!(note("workspace_member_credits_depleted"), "팀 크레딧을 다 씀");
        assert_eq!(note(crate::codex::SEAT_LIMIT_REACHED), "월 한도에 걸림");
        assert_eq!(note("something_new"), "한도에 걸림");
    }

    #[test]
    fn the_status_says_when_the_next_check_is() {
        let mut situation = situation(record(vec![five(1.0)]));
        let status = |situation: &Situation| rows(situation, &style(), NOW).remove(0).status;
        assert_eq!(status(&situation), "");
        situation.next_checks.insert("a".into(), NextCheck { at: NOW.plus(300.0), blocked_until: None });
        assert_eq!(status(&situation), "5m 뒤 조회");
        situation.next_checks.insert("a".into(), NextCheck { at: NOW, blocked_until: None });
        assert_eq!(status(&situation), "곧 조회");
    }

    #[test]
    fn the_chosen_account_or_the_first_one_is_in_the_menu_bar() {
        let accounts = vec![account("a", Service::Claude), account("b", Service::Claude), account("c", Service::Codex)];
        let mut situation = Situation { accounts, ..Situation::default() };
        let shown = |situation: &Situation| {
            rows(situation, &style(), NOW).iter().map(|row| row.is_in_menu_bar).collect::<Vec<_>>()
        };
        assert_eq!(shown(&situation), [true, false, true]);
        situation.menu_bar.insert(Service::Claude, "b".into());
        assert_eq!(shown(&situation), [false, true, true]);
        situation.accounts.remove(1);
        assert_eq!(shown(&situation), [true, true], "고른 계정이 사라짐");
    }
}
