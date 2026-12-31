//! 기본 로그인을 다른 폴더의 로그인과 맞바꾼다. 두 로그인의 주인을 서버에 확인한 뒤에만 바꾼다.

use crate::account::{Login, Owner, same_email};
use crate::accounts::Found;
use crate::claude_api::token_owner;
use crate::claude_lock::ClaudeLock;
use crate::codex_api;
use crate::fetch::login_key;
use crate::host::{Host, Problem, RunningPrograms};
use crate::json::{number, text, time};
use crate::ledger::{Ledger, Lock};
use crate::prompts::Prompt;
use crate::reading::Service;
use crate::swap::{Place, Store, Swap};
use crate::time::UnixTime;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::io::ErrorKind;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

/// 진행 중인 조회가 끝나기를 기다리는 시간
const LOGIN_TIMEOUT: Duration = Duration::from_secs(90);
const CLAUDE_CODE_TIMEOUT: Duration = Duration::from_secs(10);
/// 만료 직전의 토큰으로 물었다가 실패하지 않게 이만큼 일찍 만료로 본다.
const EXPIRY_MARGIN: f64 = 300.0;

/// 맞바꿀 두 로그인. 앱은 계정 목록에서 받은 것을 그대로 돌려준다.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Exchange {
    pub service: Service,
    /// 지금 기본 로그인
    pub current: Found,
    /// 새로 기본이 될 로그인
    pub chosen: Found,
}

/// Claude Code 로그인 한 벌이 있는 곳
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ClaudePlace {
    pub folder: PathBuf,
    /// `.claude.json`
    pub profile: PathBuf,
    pub credential: Store,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SwitchError {
    /// 공식 CLI나 다른 조회가 로그인을 쓰고 있거나 그사이 로그인이 바뀜
    Busy,
    /// 앞선 전환이 끝나지 않음
    Unfinished,
    Unavailable,
    /// 앱을 끝내는 중
    Cancelled,
    LoginExpired,
    ExecutableNotFound,
    OwnerUnverified,
    OwnerMismatch,
    /// 전환을 확인받은 뒤 기본 로그인을 쓰는 프로그램이 새로 실행됨
    ProgramsStarted,
    ProgramsNotEnded,
    WriteFailed,
    /// 바꾸다가 실패했는데 되돌리지도 못함
    NotRestored,
}

impl SwitchError {
    pub fn explanation(self, service: Service) -> String {
        let cli = cli(service);
        match self {
            Self::Busy => message!(
                "{cli}가 로그인을 쓰는 중입니다. 잠시 뒤 다시 시도하세요.",
                "{cli} is using the login. Try again in a moment."
            ),
            Self::Unfinished => text!(
                "앞서 바꾸던 것이 끝나지 않았습니다. 잠시 뒤 다시 시도하세요.",
                "The previous switch hasn't finished. Try again in a moment."
            )
            .into(),
            Self::Unavailable | Self::WriteFailed => text!(
                "터미널 로그인을 바꾸지 못했습니다. 로그인은 그대로입니다.",
                "Couldn't switch the terminal login. Your logins are unchanged."
            )
            .into(),
            Self::Cancelled => {
                text!("취소했습니다. 로그인은 그대로입니다.", "Canceled. Your logins are unchanged.").into()
            }
            Self::LoginExpired => message!(
                "로그인이 만료된 계정이 있어 바꾸지 않았습니다. {cli}에 다시 로그인하세요.",
                "Didn't switch because a login has expired. Sign in to {cli} again."
            ),
            Self::ExecutableNotFound => {
                message!("{cli}를 찾지 못해 바꾸지 않았습니다.", "Didn't switch because {cli} wasn't found.")
            }
            Self::OwnerUnverified => text!(
                "계정을 확인하지 못해 바꾸지 않았습니다. 네트워크 연결을 확인한 뒤 다시 시도하세요.",
                "Didn't switch because the accounts couldn't be verified. Check your network connection and try again."
            )
            .into(),
            Self::OwnerMismatch => {
                message!(
                    "로그인한 계정이 목록에 보이는 계정과 달라 바꾸지 않았습니다. {cli}에 다시 로그인하세요.",
                    "Didn't switch because the signed-in account isn't the one in the list. Sign in to {cli} again."
                )
            }
            Self::ProgramsStarted => {
                message!("그사이 {cli}가 실행됐습니다. 다시 시도하세요.", "{cli} was opened meanwhile. Try again.")
            }
            Self::ProgramsNotEnded => {
                message!(
                    "실행 중인 {cli}를 종료하지 못했습니다. 직접 종료한 뒤 다시 시도하세요.",
                    "Couldn't quit {cli}. Quit it yourself and try again."
                )
            }
            Self::NotRestored => {
                message!(
                    "바꾸다가 멈췄고 원래대로 되돌리지 못했습니다. {cli}에 로그인된 계정을 확인하세요.",
                    "The switch stopped partway and couldn't be undone. Check which account is signed in to {cli}."
                )
            }
        }
    }
}

fn cli(service: Service) -> &'static str {
    if service == Service::Claude { "Claude Code" } else { service.name() }
}

/// 끊긴 전환을 되돌려 본 결과
#[derive(Debug, PartialEq, Serialize)]
#[serde(rename_all = "snake_case", tag = "kind")]
pub enum Recovery {
    /// 남은 전환이 없음
    Settled,
    /// 다른 프로그램이 로그인을 쓰고 있어 나중에 다시 해야 함
    Waiting,
    /// 되돌리지 못해 사용자에게 물어야 함
    Stuck { prompt: Prompt },
}

/// 전환하기 전에 무엇이 바뀌는지 알린다. `name`은 새로 기본이 될 계정이다.
/// 화면과 명령에서는 CLI가 기본으로 쓰는 로그인을 「터미널 로그인」이라 부른다.
pub fn plan(host: &dyn Host, service: Service, name: &str) -> Prompt {
    let programs = programs(host, service);
    // ChatGPT 앱도 같은 로그인을 쓴다.
    let users = if service == Service::Codex {
        text!("터미널의 Codex와 ChatGPT 앱이", "Codex in the terminal and the ChatGPT app")
    } else {
        text!("터미널의 Claude Code가", "Claude Code in the terminal")
    };
    let ending = if programs.ids.is_empty() {
        String::new()
    } else {
        message!(
            " 실행 중인 프로그램({})은 종료합니다.",
            " Running programs ({}) will quit.",
            programs.names.join(", ")
        )
    };
    Prompt {
        title: message!(
            "터미널에서 쓰는 {} 로그인을 바꿀까요?",
            "Switch the {} login used in the terminal?",
            service.name()
        ),
        message: message!(
            "{users} {name} 계정을 씁니다. 지금 쓰는 로그인은 지우지 않고 목록에 그대로 둡니다.{ending}",
            "{users} will use {name}. Your current login isn't deleted and stays in the list.{ending}"
        ),
        confirm: if programs.ids.is_empty() {
            text!("바꾸기", "Switch")
        } else {
            text!("종료하고 바꾸기", "Quit and Switch")
        }
        .into(),
        programs: programs.ids,
    }
}

/// Codex는 실행 중에 바뀐 로그인을 다시 읽지 않고 옛 로그인을 덮어쓸 수 있다. Claude Code는 잠금을 지키고 다시 읽는다.
fn programs(host: &dyn Host, service: Service) -> RunningPrograms {
    if service == Service::Codex { host.codex_programs() } else { RunningPrograms::default() }
}

pub struct Switcher<'a> {
    pub host: &'a dyn Host,
    pub ledger: &'a Ledger,
    /// 앱을 끝내는 중이면 새로 바꾸기 시작하지 않는다.
    pub is_closing: &'a AtomicBool,
    pub timeout: Duration,
}

struct Slot {
    login: Login,
    credential: Place,
    profile: Option<Place>,
    /// Claude Code가 잠그는 폴더와 `.claude.json`. 링크여도 링크의 자리를 잠근다.
    lock: Option<(PathBuf, PathBuf)>,
}

/// 서버가 주인을 확인한 로그인
#[derive(PartialEq)]
struct Verified {
    credential: String,
    owner: Owner,
}

impl<'a> Switcher<'a> {
    pub fn new(host: &'a dyn Host, ledger: &'a Ledger, is_closing: &'a AtomicBool) -> Self {
        Self { host, ledger, is_closing, timeout: LOGIN_TIMEOUT }
    }

    /// `approved`는 사용자가 끝내도 된다고 확인한 프로그램이다. 그 뒤에 켠 것은 끝내지 않는다.
    pub fn switch(&self, exchange: &Exchange, approved: &[String]) -> Result<(), SwitchError> {
        let service = exchange.service;
        let found = [&exchange.current, &exchange.chosen];
        let logins = found.map(|found| found.login.clone()).to_vec();
        let _asking = self.hold(service, &logins)?;
        // 앞선 전환이 끊겨 있으면 그것부터 끝내야 한다.
        if Swap::left(self.host)?.is_some() {
            return Err(SwitchError::Unfinished);
        }
        let slots = [self.slot(service, &logins[0])?, self.slot(service, &logins[1])?];
        if slots[0].credential == slots[1].credential {
            return Err(SwitchError::Unavailable);
        }
        // 전환하지 못할 로그인이면 쓰던 프로그램을 끝내지 않는다.
        let mut verified = self.verify_both(service, &slots, found)?;
        let running = programs(self.host, service).ids;
        if !running.is_empty() {
            if running.iter().any(|program| !approved.contains(program)) {
                return Err(SwitchError::ProgramsStarted);
            }
            if !self.host.end_codex_programs(&running) {
                return Err(SwitchError::ProgramsNotEnded);
            }
            verified = self.verify_both(service, &slots, found)?;
            if !programs(self.host, service).ids.is_empty() {
                return Err(SwitchError::ProgramsStarted);
            }
        }
        if verified[0].credential == verified[1].credential {
            return Err(SwitchError::Unavailable);
        }

        let locks: Vec<_> = slots.iter().filter_map(|slot| slot.lock.clone()).collect();
        let mut swap = Swap::new(service, logins, locks.clone());
        let _lock = lock(locks)?;
        // 확인한 뒤에 갱신된 토큰은 주인을 모르고, 그사이 다시 로그인했으면 폴더에 적힌 계정이 다르다.
        for (slot, verified) in slots.iter().zip(&verified) {
            if !slot.still_holds(verified, self.host)? {
                return Err(SwitchError::Busy);
            }
        }
        let [current, chosen] = verified.map(|verified| verified.credential);
        let [first, second] = slots;
        let profiles = match (first.profile, second.profile) {
            (Some(first), Some(second)) => {
                let values = (first.read(self.host)?, second.read(self.host)?);
                Some(((first, values.0), (second, values.1)))
            }
            _ => None,
        };
        swap.exchange((first.credential, Some(current)), (second.credential, Some(chosen)));
        if let Some((first, second)) = profiles {
            swap.exchange(first, second);
        }
        self.keep_going()?;
        // 되돌릴 때까지 잠금을 놓지 않아야 그사이 토큰이 갱신되지 않는다.
        match swap.run(self.host) {
            Ok(()) => Ok(()),
            Err(error) => match swap.undo(self.host) {
                Ok(true) => Ok(()),
                Ok(false) => Err(error),
                Err(_) => Err(SwitchError::NotRestored),
            },
        }
    }

    /// 지난번에 끊긴 전환을 되돌린다.
    pub fn recover(&self) -> Recovery {
        let service = match Swap::left(self.host) {
            Ok(None) => return Recovery::Settled,
            Ok(Some(swap)) => match self.restore(&swap) {
                Ok(()) => return Recovery::Settled,
                Err(SwitchError::Busy) => return Recovery::Waiting,
                Err(_) => Some(swap.service),
            },
            Err(_) => None,
        };
        let (title, place) = match service {
            Some(service) => (message!("{} 터미널 로그인", "{} terminal login", service.name()), cli(service)),
            None => {
                (text!("터미널 로그인", "Terminal login").into(), text!("Claude Code와 Codex", "Claude Code and Codex"))
            }
        };
        let prompt = Prompt {
            title: message!("{title}을 바꾸다가 멈췄습니다", "Switching the {title} was interrupted"),
            message: message!(
                "원래대로 되돌리지 못했습니다. {place}에 로그인된 계정이 맞는지 확인하세요.\n\n기록을 지우면 다시 바꿀 수 있습니다. 되돌리려고 보관하던 이전 로그인도 함께 지워집니다.",
                "It couldn't be undone. Check that the right account is signed in to {place}.\n\nYou can switch again after you delete the record. This also deletes the previous login kept for undoing it."
            ),
            confirm: text!("기록 지우기", "Delete Record").into(),
            programs: Vec::new(),
        };
        Recovery::Stuck { prompt }
    }

    /// 잠금을 기다리는 동안 그 전환이 끝났을 수 있어, 잡은 뒤에 다시 읽은 기록으로만 되돌린다.
    fn restore(&self, seen: &Swap) -> Result<(), SwitchError> {
        let _asking = self.hold(seen.service, &seen.logins)?;
        let Some(mut swap) = Swap::left(self.host)? else { return Ok(()) };
        if swap.logins != seen.logins {
            return Err(SwitchError::Busy);
        }
        let _lock = lock(swap.locks.clone())?;
        swap.undo(self.host).map(|_| ())
    }

    /// 되돌리려고 보관하던 로그인을 버리고 다시 전환할 수 있게 한다. 다른 전환이 쓰고 있는 기록은 버리지 않는다.
    pub fn discard(&self) -> bool {
        let _asking = match Swap::left(self.host) {
            Ok(Some(swap)) => {
                let Ok(asking) = self.hold(swap.service, &swap.logins) else { return false };
                swap.finish(self.host);
                asking
            }
            _ => Vec::new(),
        };
        self.host.save_switch_record(None).is_ok()
    }

    /// 앱과 명령줄이 두 로그인으로 조회하지 못하게 한다. 조회가 토큰을 갱신하면 다른 계정의 자리에 쓸 수 있다.
    fn hold(&self, service: Service, logins: &[Login]) -> Result<Vec<Lock>, SwitchError> {
        let mut keys: Vec<_> = logins.iter().map(|login| login_key(service, login)).collect();
        keys.sort();
        // 같은 잠금을 두 번 잡으면 스스로를 기다린다.
        keys.dedup();
        let lock = |key: String| match self.ledger.lock_login(&key, self.timeout) {
            Ok(lock) => lock.ok_or(SwitchError::Busy),
            Err(_) => Err(SwitchError::Unavailable),
        };
        keys.into_iter().map(lock).collect()
    }

    fn keep_going(&self) -> Result<(), SwitchError> {
        if self.is_closing.load(Ordering::SeqCst) { Err(SwitchError::Cancelled) } else { Ok(()) }
    }

    fn slot(&self, service: Service, login: &Login) -> Result<Slot, SwitchError> {
        let found = |place: std::io::Result<Place>| place.map_err(|_| SwitchError::Unavailable);
        if service == Service::Claude {
            let place = self.host.claude_place(login).map_err(|_| SwitchError::Unavailable)?;
            return Ok(Slot {
                login: login.clone(),
                credential: found(Place::claude_login(place.credential))?,
                profile: Some(found(Place::claude_account(place.profile.clone()))?),
                lock: Some((place.folder, place.profile)),
            });
        }
        let credential = found(Place::codex_login(PathBuf::from(&login.reference).join("auth.json")))?;
        Ok(Slot { login: login.clone(), credential, profile: None, lock: None })
    }

    /// 두 로그인의 값. 서버가 알려 준 주인이 목록의 계정과 같을 때만 돌려준다.
    fn verify_both(
        &self,
        service: Service,
        slots: &[Slot; 2],
        found: [&Found; 2],
    ) -> Result<[Verified; 2], SwitchError> {
        let verify = |index: usize| {
            self.keep_going()?;
            match service {
                Service::Claude => self.verify_claude(&slots[index], &found[index].owner),
                _ => self.verify_codex(&slots[index], &found[index].owner),
            }
        };
        Ok([verify(0)?, verify(1)?])
    }

    fn verify_claude(&self, slot: &Slot, expected: &Owner) -> Result<Verified, SwitchError> {
        let mut credential = slot.read(self.host)?;
        let mut token = Token::read(&credential)?;
        if token.is_expired {
            self.host.refresh_claude_login(&slot.login).map_err(SwitchError::from)?;
            credential = slot.read(self.host)?;
            token = Token::read(&credential)?;
        }
        if token.is_expired {
            return Err(SwitchError::OwnerUnverified);
        }
        let owner = token_owner(self.host, &token.value).map_err(SwitchError::from)?;
        if !expected.accepts(&owner) || !slot.profile_owner(self.host)?.accepts(&owner) {
            return Err(SwitchError::OwnerMismatch);
        }
        let verified = Verified { credential, owner };
        if slot.still_holds(&verified, self.host)? { Ok(verified) } else { Err(SwitchError::Busy) }
    }

    /// Codex는 물을 때 만료된 토큰을 스스로 갱신해 적는다. 그때는 새 값으로 한 번 더 확인한다.
    fn verify_codex(&self, slot: &Slot, expected: &Owner) -> Result<Verified, SwitchError> {
        let (Some(email), Some(workspace)) = (&expected.email, &expected.organization_id) else {
            return Err(SwitchError::OwnerUnverified);
        };
        for _ in 0..2 {
            let credential = slot.read(self.host)?;
            let owner = codex_api::owner(self.host, &slot.login).map_err(SwitchError::from)?;
            let is_same_email = owner.email.as_ref().is_some_and(|observed| same_email(email, observed));
            if !is_same_email || owner.organization_id.as_ref() != Some(workspace) {
                return Err(SwitchError::OwnerMismatch);
            }
            if slot.read(self.host)? == credential {
                return Ok(Verified { credential, owner });
            }
        }
        Err(SwitchError::Busy)
    }
}

impl Slot {
    fn read(&self, host: &dyn Host) -> Result<String, SwitchError> {
        self.credential.read(host)?.filter(|value| !value.is_empty()).ok_or(SwitchError::LoginExpired)
    }

    /// 확인했을 때의 로그인이 그대로 있는지
    fn still_holds(&self, verified: &Verified, host: &dyn Host) -> Result<bool, SwitchError> {
        let is_same_owner = self.profile.is_none() || self.profile_owner(host)?.accepts(&verified.owner);
        Ok(is_same_owner && self.read(host)? == verified.credential)
    }

    /// Claude Code가 `.claude.json`에 적어 둔 주인
    fn profile_owner(&self, host: &dyn Host) -> Result<Owner, SwitchError> {
        let account = self.profile.as_ref().map_or(Ok(None), |profile| profile.read(host))?;
        let account: Value = account.and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default();
        let owner = Owner {
            account_id: text(&account, "accountUuid"),
            organization_id: text(&account, "organizationUuid"),
            email: text(&account, "emailAddress"),
            organization_name: None,
        };
        let is_known = owner.account_id.is_some() || owner.email.is_some();
        if is_known { Ok(owner) } else { Err(SwitchError::OwnerUnverified) }
    }
}

fn lock(folders: Vec<(PathBuf, PathBuf)>) -> Result<ClaudeLock, SwitchError> {
    ClaudeLock::take(folders, CLAUDE_CODE_TIMEOUT).map_err(|error| {
        if error.kind() == ErrorKind::WouldBlock { SwitchError::Busy } else { SwitchError::Unavailable }
    })
}

/// Claude Code 로그인(`claudeAiOauth`)의 접근 토큰
struct Token {
    value: String,
    is_expired: bool,
}

impl Token {
    fn read(credential: &str) -> Result<Self, SwitchError> {
        let login: Value = serde_json::from_str(credential).map_err(|_| SwitchError::Unavailable)?;
        let value = text(&login, "accessToken").ok_or(SwitchError::LoginExpired)?;
        let expires_at = match number(&login, "expiresAt") {
            Some(value) => UnixTime::from_seconds_or_millis(value),
            None => time(&login, "expiresAt"),
        };
        let is_expired = expires_at.is_some_and(|time| time.since(UnixTime::now()) <= EXPIRY_MARGIN);
        Ok(Self { value, is_expired })
    }
}

impl From<Problem> for SwitchError {
    /// 로그인의 주인을 묻다가 생긴 문제
    fn from(problem: Problem) -> Self {
        match problem {
            Problem::LoginExpired => Self::LoginExpired,
            Problem::ExecutableNotFound => Self::ExecutableNotFound,
            Problem::AccountChanged => Self::OwnerMismatch,
            _ => Self::OwnerUnverified,
        }
    }
}
