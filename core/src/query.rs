use crate::account::{Account, Login, LoginKind};
use crate::fetch::{Access, Context, Failure, Fetched, block_keys, login_key};
use crate::host::{Host, Problem};
use crate::ledger::{Contents, Ledger, Record};
use crate::reading::Service;
use crate::time::UnixTime;
use crate::wording::{remaining, whole_percent};
use crate::{antigravity_api, claude_api, codex_api, log};
use serde::{Deserialize, Serialize};
use std::sync::{Condvar, Mutex, PoisonError};
use std::time::{Duration, Instant};

/// 조금 전에 읽은 값으로 보는 시간. 서버가 시간을 알려 주지 않고 막아도 이만큼 쉰다.
const MINIMUM_INTERVAL: f64 = 120.0;
/// Claude Code 토큰은 허용되는 요청이 적어, 막히면 더 오래 쉰다.
const CLAUDE_CODE_PAUSE: f64 = 900.0;
/// 막힌 시각이 이보다 멀면 시계가 틀렸을 때 적은 것으로 본다.
pub(crate) const LONGEST_BLOCK: f64 = 86_400.0;
/// 누가 부르든 이 시간 안에는 같은 계정을 다시 묻지 않는다.
pub(crate) const QUIET_PERIOD: f64 = 10.0;
/// 앞선 조회가 이보다 오래 걸리면 기다리지 않는다.
const LOGIN_TIMEOUT: Duration = Duration::from_secs(90);

/// 이 프로세스가 한꺼번에 물을 수 있는 자리. Codex와 AGY는 물을 때마다 외부 명령을 실행한다.
pub struct Slots {
    free: Mutex<usize>,
    returned: Condvar,
}

static SLOTS: Slots = Slots::new(2);

impl Slots {
    pub const fn new(count: usize) -> Self {
        Self { free: Mutex::new(count), returned: Condvar::new() }
    }

    /// 자리가 날 때까지 기다린다. 돌려준 값을 버리면 자리를 비운다.
    fn take(&self) -> Slot<'_> {
        let free = self.free.lock().unwrap_or_else(PoisonError::into_inner);
        let mut free = self.returned.wait_while(free, |free| *free == 0).unwrap_or_else(PoisonError::into_inner);
        *free -= 1;
        Slot(self)
    }
}

struct Slot<'a>(&'a Slots);

impl Drop for Slot<'_> {
    fn drop(&mut self) {
        *self.0.free.lock().unwrap_or_else(PoisonError::into_inner) += 1;
        self.0.returned.notify_one();
    }
}

impl Access {
    /// 지금 값을 보여 줄 때. 조금 전에 읽은 값이 있으면 그대로 쓴다.
    pub const STATUS: Self = Self {
        reuses_reading_for: MINIMUM_INTERVAL,
        refreshes_managed_login: false,
        may_prompt: false,
        follows_login: false,
    };
    /// 팝오버를 열 때. `STATUS`와 같고, 만료된 앱 관리 로그인은 갱신한다.
    pub const OPEN: Self = Self { refreshes_managed_login: true, ..Self::STATUS };
    /// 새로고침을 시켰을 때와 자동으로 물을 때
    pub const REFRESH: Self = Self { reuses_reading_for: QUIET_PERIOD, ..Self::OPEN };
    /// 앱 밖에서 하던 로그인이 끝났을 때. 잘 읽히는 계정은 `OPEN`처럼 그대로 둔다.
    pub const SIGNED_IN: Self = Self { follows_login: true, ..Self::OPEN };
    /// 사용자가 로그인 읽기를 허용하려고 눌렀을 때. 운영체제가 확인 창을 띄울 수 있다.
    pub const PERMIT: Self = Self { may_prompt: true, ..Self::REFRESH };
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case", tag = "kind")]
pub enum Outcome {
    Fetched,
    /// 방금 읽은 값이 있어 묻지 않음
    Recent,
    /// 서버가 다시 묻지 말라고 한 시각 전이라 묻지 않음
    Blocked {
        until: UnixTime,
    },
    Failed {
        problem: Problem,
    },
    /// 다른 프로세스의 조회가 끝나지 않음
    Busy,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Answer {
    pub account: Account,
    pub record: Record,
    pub outcome: Outcome,
}

pub struct Query<'a> {
    pub host: &'a dyn Host,
    pub ledger: &'a Ledger,
    pub now: &'a (dyn Fn() -> UnixTime + Sync),
    pub login_timeout: Duration,
    pub slots: &'a Slots,
}

enum Step {
    Done(Box<Answer>),
    Blocked(UnixTime),
    /// 같은 계정의 다른 로그인으로 넘어갈 수 있는 실패
    TryNext(Problem),
}

impl<'a> Query<'a> {
    pub fn new(host: &'a dyn Host, ledger: &'a Ledger) -> Self {
        Self { host, ledger, now: &UnixTime::now, login_timeout: LOGIN_TIMEOUT, slots: &SLOTS }
    }

    /// 어느 계정이든 같은 순서로 묻는다: 로그인 잠금, 기록 확인, 조회, 기록.
    /// 묻고 있는 계정을 다시 물으면 앞선 조회를 기다렸다가 그 결과로 모자랄 때만 묻는다. 여러 계정을 한꺼번에 불러도 된다.
    pub fn ask(&self, account: &Account, access: Access) -> Answer {
        let started = Instant::now();
        let answer = self.try_logins(account, access);
        self.write_log(&answer, started.elapsed());
        answer
    }

    fn write_log(&self, answer: &Answer, took: Duration) {
        let number = log::number(&answer.account);
        match answer.outcome {
            Outcome::Fetched => {
                let limits = answer.record.reading.iter().flat_map(|reading| &reading.limits);
                let left = limits.filter_map(|limit| {
                    let used = limit.used_percent?;
                    Some(format!("{} {}%", limit.title, whole_percent(100.0 - used)))
                });
                let left: Vec<_> = left.collect();
                log::note_with(
                    text!("조회", "check"),
                    &message!("{number}  {} 남음", "{number}  {} left", left.join(", ")),
                    &format!("{}ms", took.as_millis()),
                );
            }
            Outcome::Failed { problem } => {
                let name = serde_json::json!(problem);
                let text = message!(
                    "{number}  실패 {}, {}번째",
                    "{number}  failed {}, attempt {}",
                    name.as_str().unwrap_or_default(),
                    answer.record.failures
                );
                log::note_with(text!("조회", "check"), &text, &format!("{}ms", took.as_millis()));
            }
            Outcome::Blocked { until } => {
                log::note(
                    text!("조회", "check"),
                    &message!(
                        "{number}  서버가 막음, {} 뒤 풀림",
                        "{number}  rate limited, clears in {}",
                        remaining(until, (self.now)())
                    ),
                );
            }
            Outcome::Recent => log::detail(text!("조회", "check"), || {
                message!("{number}  방금 읽은 값을 씀", "{number}  used the recent value")
            }),
            Outcome::Busy => log::detail(text!("조회", "check"), || {
                message!("{number}  다른 조회가 끝나지 않음", "{number}  another check is still running")
            }),
        }
    }

    fn try_logins(&self, account: &Account, access: Access) -> Answer {
        let mut first_problem = None;
        let mut blocked_until: Option<UnixTime> = None;
        let mut started_at = None;
        for login in account.logins_to_try() {
            match self.ask_with(account, login, access, &mut started_at) {
                Step::Done(answer) => return *answer,
                Step::Blocked(until) => {
                    blocked_until = Some(blocked_until.map_or(until, |known| known.earlier(until)));
                }
                Step::TryNext(problem) => _ = first_problem.get_or_insert(problem),
            }
        }
        match (blocked_until, first_problem) {
            (Some(until), None) => self.answer(account, Outcome::Blocked { until }),
            // 막히지 않은 로그인으로도 읽지 못했다. 막힌 쪽이 풀리면 읽을 수 있어 그 로그인의 문제로 알리지 않는다.
            (Some(until), Some(_)) => {
                Answer { outcome: Outcome::Blocked { until }, ..self.fail(account, Problem::Unavailable) }
            }
            (None, problem) => self.fail(account, problem.unwrap_or(Problem::Unavailable)),
        }
    }

    /// `started_at`은 이번 요청이 묻기 시작한 시각이다.
    fn ask_with(&self, account: &Account, login: &Login, access: Access, started_at: &mut Option<UnixTime>) -> Step {
        let unavailable =
            || Step::Done(Box::new(self.answer(account, Outcome::Failed { problem: Problem::Unavailable })));
        let _lock = match self.ledger.lock_login(&login_key(account.service, login), self.login_timeout) {
            Ok(Some(lock)) => lock,
            Ok(None) => return Step::Done(Box::new(self.answer(account, Outcome::Busy))),
            Err(_) => return unavailable(),
        };
        // 잠금을 기다리는 동안 다른 프로세스가 읽었을 수 있어 잠근 뒤에 본다.
        let contents = self.ledger.contents();
        // 다른 로그인으로 넘어온 것이면 이번 요청이 적은 시각이다.
        let earlier = contents
            .records
            .get(&account.id)
            .filter(|record| started_at.is_none() || record.attempted_at != *started_at);
        let block = contents.block(&block_keys(account, login), (self.now)());
        match (earlier.and_then(|record| self.recent(record, access)), block) {
            // 방금 막혀서 새 값이 없는 것을 다른 조회 탓으로 돌리지 않는다.
            (None | Some(Outcome::Busy), Some(until)) => return Step::Blocked(until),
            (Some(outcome), _) => return Step::Done(Box::new(self.answer(account, outcome))),
            (None, None) => {}
        }

        let _slot = self.slots.take();
        // 묻기 전에 적는다. 적지 못하면 다시 묻지 않을 때를 정할 수 없어 묻지 않는다.
        let now = (self.now)();
        let start =
            |contents: &mut Contents| contents.records.entry(account.id.clone()).or_default().attempted_at = Some(now);
        if self.ledger.update(start).is_err() {
            return unavailable();
        }
        *started_at = Some(now);

        let context = Context { host: self.host, ledger: self.ledger, access, now: self.now };
        let result = match account.service {
            Service::Claude => claude_api::fetch(&context, account, login),
            Service::Codex => codex_api::fetch(&context, account, login),
            Service::Antigravity => antigravity_api::fetch(&context),
        };
        match result.and_then(|fetched| Ok(self.record(account, fetched)?)) {
            Ok(answer) => Step::Done(Box::new(answer)),
            Err(Failure::Limited { key, retry_after }) => {
                let is_claude_code = account.service == Service::Claude && login.kind != LoginKind::Web;
                let pause = if is_claude_code { CLAUDE_CODE_PAUSE } else { MINIMUM_INTERVAL };
                Step::Blocked(self.block(&key, retry_after.unwrap_or(pause)))
            }
            Err(Failure::StillBlocked(until)) => Step::Blocked(until),
            Err(Failure::Problem(problem)) if problem.may_be_solved_by_another_login() => Step::TryNext(problem),
            Err(Failure::Problem(problem)) => Step::Done(Box::new(self.fail(account, problem))),
        }
    }

    /// 방금 물어서 다시 묻지 않을 때의 결과
    fn recent(&self, record: &Record, access: Access) -> Option<Outcome> {
        let now = (self.now)();
        let is_within =
            |time: Option<UnixTime>, seconds: f64| time.is_some_and(|time| (0.0..seconds).contains(&now.since(time)));
        let is_usable = record.reading.as_ref().is_some_and(|reading| {
            is_within(Some(reading.fetched_at), access.reuses_reading_for) && !reading.was_reset_before(now)
        });
        if record.problem.is_none() && is_usable {
            return Some(Outcome::Recent);
        }
        // 이번 요청으로 풀 수 있는 실패는 바로 다시 시도한다.
        match record.problem {
            Some(Problem::RefreshRequired) if access.refreshes_managed_login => return None,
            Some(Problem::NeedsPermission) if access.may_prompt => return None,
            Some(_) if access.follows_login => return None,
            _ => {}
        }
        // 로그인을 고쳐도 풀리지 않는 실패는 화면을 열 때마다 다시 묻지 않는다. AGY는 물을 때마다 CLI를 실행한다.
        let waits_as_long = record.problem.is_some_and(|problem| !problem.may_be_solved_by_another_login());
        is_within(record.attempted_at, if waits_as_long { access.reuses_reading_for } else { QUIET_PERIOD })
            // 까닭 없이 새 값도 없으면 다른 곳에서 묻고 있거나 묻다가 끊긴 것이다.
            .then_some(if record.problem.is_none() { Outcome::Busy } else { Outcome::Recent })
    }

    fn record(&self, account: &Account, fetched: Fetched) -> Result<Answer, crate::ledger::LedgerError> {
        let Fetched { owner, mut reading } = fetched;
        self.ledger.update(|contents| {
            // 초기화권은 가끔만 오므로 마지막으로 확인한 것을 남긴다. 확인한 시각이 함께 있다.
            if reading.reset_credits.is_none() {
                let previous = contents.records.get(&account.id).and_then(|record| record.reading.as_ref());
                reading.reset_credits = previous.and_then(|reading| reading.reset_credits.clone());
            }
            let record = Record { reading: Some(reading), attempted_at: Some((self.now)()), ..Record::default() };
            contents.records.insert(account.id.clone(), record);
        })?;
        Ok(self.answer(&Account { owner, ..account.clone() }, Outcome::Fetched))
    }

    fn fail(&self, account: &Account, problem: Problem) -> Answer {
        let now = (self.now)();
        _ = self.ledger.update(|contents| {
            let record = contents.records.entry(account.id.clone()).or_default();
            record.attempted_at = Some(now);
            record.failures += 1;
            record.problem = Some(problem);
        });
        self.answer(account, Outcome::Failed { problem })
    }

    fn block(&self, key: &str, seconds: f64) -> UnixTime {
        let now = (self.now)();
        let until = now.plus(seconds.min(LONGEST_BLOCK));
        let saved = self.ledger.update(|contents| {
            contents.blocked_until.retain(|_, until| is_block(*until, now));
            let entry = contents.blocked_until.entry(key.to_owned()).or_insert(until);
            *entry = entry.later(until);
            *entry
        });
        saved.unwrap_or(until)
    }

    fn answer(&self, account: &Account, outcome: Outcome) -> Answer {
        let record = self.ledger.contents().records.remove(&account.id).unwrap_or_default();
        Answer { account: account.clone(), record, outcome }
    }
}

/// 지금 지켜야 하는 막힘인지
pub(crate) fn is_block(until: UnixTime, now: UnixTime) -> bool {
    until > now && until.since(now) <= LONGEST_BLOCK
}

impl Problem {
    fn may_be_solved_by_another_login(self) -> bool {
        match self {
            Self::LoginExpired
            | Self::RefreshRequired
            | Self::NeedsPermission
            | Self::ExecutableNotFound
            | Self::ExecutableRejected
            | Self::AccountChanged => true,
            Self::UnsupportedVersion | Self::ReportDisabled | Self::ReportFailed | Self::Unavailable => false,
        }
    }
}
