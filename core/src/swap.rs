//! 로그인 두 벌의 자리를 맞바꾼다. 바꾸기 전에 원래 값을 기록에 남기고, 하다가 끊기면 그 기록으로 되돌린다.
//! 복사하지 않고 맞바꾸므로 끝난 뒤에는 같은 갱신 토큰이 두 곳에 남지 않는다.

use crate::account::Login;
use crate::files;
use crate::host::Host;
use crate::reading::Service;
use crate::switching::SwitchError;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::fs;
use std::io::ErrorKind;
use std::path::PathBuf;

const VERSION: u32 = 3;
/// Claude Code 로그인에서 계정에 딸린 값. 그 밖에 MCP 서버의 로그인 등이 함께 들어 있다.
const CLAUDE_LOGIN: &str = "claudeAiOauth";
/// `.claude.json`에서 로그인한 계정이 적힌 자리
const CLAUDE_ACCOUNT: &str = "oauthAccount";

/// 글이 저장된 곳
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case", tag = "kind")]
pub enum Store {
    File {
        path: PathBuf,
    },
    /// 맥 키체인의 항목
    Secret {
        service: String,
        account: String,
    },
}

impl Store {
    /// 사용자가 링크로 옮겨 둔 파일이면 링크를 지키고 실제 파일을 바꾼다.
    fn resolved(self) -> std::io::Result<Self> {
        Ok(match self {
            Self::File { path } => Self::File { path: fs::canonicalize(path)? },
            secret => secret,
        })
    }

    /// 없으면 None이다.
    fn read(&self, host: &dyn Host) -> Result<Option<String>, SwitchError> {
        match self {
            Self::File { path } => match files::patiently(|| fs::read_to_string(path)) {
                Ok(text) => Ok(Some(text.trim_end().to_owned())),
                Err(error) if error.kind() == ErrorKind::NotFound => Ok(None),
                Err(_) => Err(SwitchError::Unavailable),
            },
            Self::Secret { service, account } => {
                host.read_secret(service, account).map_err(|_| SwitchError::Unavailable)
            }
        }
    }

    fn write(&self, text: &str, host: &dyn Host) -> Result<(), SwitchError> {
        match self {
            Self::File { path } => files::replace(path, text.as_bytes()).map_err(|_| SwitchError::WriteFailed),
            Self::Secret { service, account } => {
                host.write_secret(service, account, text).map_err(|_| SwitchError::WriteFailed)
            }
        }
    }
}

/// 로그인을 이루는 값 하나의 자리
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Place {
    store: Store,
    /// 이 이름의 값만 맞바꾸고 나머지는 그 폴더에 둔다. 없으면 통째로 맞바꾼다.
    section: Option<String>,
}

impl Place {
    /// Codex의 `auth.json`
    pub fn codex_login(path: PathBuf) -> std::io::Result<Self> {
        Ok(Self { store: Store::File { path }.resolved()?, section: None })
    }

    pub fn claude_login(store: Store) -> std::io::Result<Self> {
        Ok(Self { store: store.resolved()?, section: Some(CLAUDE_LOGIN.into()) })
    }

    /// `.claude.json`의 계정 정보
    pub fn claude_account(path: PathBuf) -> std::io::Result<Self> {
        Ok(Self { store: Store::File { path }.resolved()?, section: Some(CLAUDE_ACCOUNT.into()) })
    }

    /// 없으면 None이다.
    pub fn read(&self, host: &dyn Host) -> Result<Option<String>, SwitchError> {
        let text = self.store.read(host)?;
        match (&self.section, text) {
            (Some(section), Some(text)) => Ok(root(&text)?.get(section).map(Value::to_string)),
            (_, text) => Ok(text),
        }
    }

    /// 한 값만 바꿀 때는 지금 글을 다시 읽는다. 그사이 Claude Code가 바꾼 다른 값을 지킨다.
    fn write(&self, value: Option<&str>, host: &dyn Host) -> Result<(), SwitchError> {
        let Some(section) = &self.section else {
            return self.store.write(value.ok_or(SwitchError::WriteFailed)?, host);
        };
        let failed = |_| SwitchError::WriteFailed;
        let text = self.store.read(host)?.ok_or(SwitchError::WriteFailed)?;
        let mut root = root(&text)?;
        match value {
            Some(value) => _ = root.insert(section.clone(), serde_json::from_str(value).map_err(failed)?),
            None => _ = root.shift_remove(section),
        }
        let is_indented = text.contains('\n');
        let text = if is_indented { serde_json::to_string_pretty(&root) } else { serde_json::to_string(&root) };
        self.store.write(&text.map_err(failed)?, host)
    }

    fn discard_copy(&self) {
        if let Store::File { path } = &self.store {
            files::discard_copy(path);
        }
    }

    fn is_claude_account(&self) -> bool {
        self.section.as_deref() == Some(CLAUDE_ACCOUNT)
    }

    /// 같은 로그인의 값인지. 계정 정보는 Claude Code가 이름 같은 것을 새로 적기도 해 주인만 견준다.
    fn is_same(&self, first: &Option<String>, second: &Option<String>) -> bool {
        let owner = |account: &Option<String>| {
            let account: Value = serde_json::from_str(account.as_ref()?).ok()?;
            Some(["accountUuid", "organizationUuid", "emailAddress"].map(|key| account.get(key).cloned()))
        };
        first == second || self.is_claude_account() && owner(first).is_some_and(|first| Some(first) == owner(second))
    }
}

fn root(text: &str) -> Result<Map<String, Value>, SwitchError> {
    serde_json::from_str(text).map_err(|_| SwitchError::Unavailable)
}

/// 자리 하나에 지금 어느 쪽 값이 있는지
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Side {
    Before,
    /// 쓰기 시작했고, 끝났는지는 자리를 봐야 안다.
    Writing,
    After,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Part {
    place: Place,
    original: Option<String>,
    proposed: Option<String>,
    side: Side,
}

/// 전환 하나의 기록. 토큰이 들어 있어 앱이 키체인이나 이 사용자만 풀 수 있는 파일에 둔다.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Swap {
    version: u32,
    pub service: Service,
    pub logins: Vec<Login>,
    /// 쓰는 동안 Claude Code의 잠금을 잡을 폴더와 `.claude.json`
    pub locks: Vec<(PathBuf, PathBuf)>,
    parts: Vec<Part>,
}

impl Swap {
    pub fn new(service: Service, logins: Vec<Login>, locks: Vec<(PathBuf, PathBuf)>) -> Self {
        Self { version: VERSION, service, logins, locks, parts: Vec::new() }
    }

    /// 두 자리의 값을 맞바꾸기로 한다.
    pub fn exchange(&mut self, first: (Place, Option<String>), second: (Place, Option<String>)) {
        let part = |place, original, proposed| Part { place, original, proposed, side: Side::Before };
        self.parts.push(part(first.0, first.1.clone(), second.1.clone()));
        self.parts.push(part(second.0, second.1, first.1));
    }

    /// 끊긴 전환의 기록. 읽지 못하는 기록도 원래 로그인일 수 있어 없는 것으로 보지 않는다.
    pub fn left(host: &dyn Host) -> Result<Option<Self>, SwitchError> {
        let record = host.switch_record().map_err(|_| SwitchError::Unavailable)?;
        record.map_or(Ok(None), |text| {
            let swap: Self = serde_json::from_str(&text).map_err(|_| SwitchError::Unavailable)?;
            if swap.version == VERSION { Ok(Some(swap)) } else { Err(SwitchError::Unavailable) }
        })
    }

    /// 끊긴 전환이 이 로그인을 쓰고 있었는지. 그사이 토큰이 갱신되면 적어 둔 값으로 되돌릴 수 없다.
    pub fn holds(host: &dyn Host, login: &Login) -> bool {
        Self::left(host).map_or(true, |swap| swap.is_some_and(|swap| swap.logins.contains(login)))
    }

    /// 차례로 바꾸고 기록을 지운다. 하다가 실패하면 `undo`로 되돌려야 한다.
    pub fn run(&mut self, host: &dyn Host) -> Result<(), SwitchError> {
        self.save(host)?;
        for index in 0..self.parts.len() {
            self.put(index, Side::After, host)?;
        }
        self.finish(host);
        Ok(())
    }

    /// 원래대로 되돌리고 기록을 지운다. 모두 바뀐 뒤에 끊겼으면 바뀐 채로 끝내고 참을 돌려준다.
    /// 어느 쪽인지 알 수 없는 값이 있으면 아무것도 쓰지 않고 기록을 남긴다.
    pub fn undo(&mut self, host: &dyn Host) -> Result<bool, SwitchError> {
        let changed: Vec<_> = (0..self.parts.len()).filter(|index| self.parts[*index].changes()).collect();
        let is_done = changed.iter().all(|index| self.parts[*index].side == Side::After);
        if !is_done {
            let found = changed.iter().map(|index| self.parts[*index].find(host)).collect::<Result<Vec<_>, _>>()?;
            // 갱신된 토큰만 살아 있다. 두 로그인이 온전히 한쪽에 있을 때만 그대로 끝낼 수 있다.
            if found.iter().any(|(_, is_renewed)| *is_renewed) {
                let is_after = found[0].0 == Side::After;
                if found.iter().any(|(side, _)| *side != found[0].0) {
                    return Err(SwitchError::Unavailable);
                }
                self.finish(host);
                return Ok(is_after);
            }
            for (index, (side, _)) in changed.into_iter().zip(found) {
                if side == Side::After {
                    self.put(index, Side::Before, host)?;
                }
            }
        }
        self.finish(host);
        Ok(is_done)
    }

    fn put(&mut self, index: usize, side: Side, host: &dyn Host) -> Result<(), SwitchError> {
        if !self.parts[index].changes() {
            return Ok(());
        }
        self.parts[index].side = Side::Writing;
        let is_saved = self.save(host);
        // 되돌릴 때는 기록하지 못해도 쓴다. 다음에 자리를 보고 어디까지 했는지 안다.
        if side == Side::After {
            is_saved?;
        }
        let Part { place, original, proposed, .. } = &self.parts[index];
        let (expected, value) = if side == Side::After { (original, proposed) } else { (proposed, original) };
        if !place.is_same(&place.read(host)?, expected) {
            return Err(SwitchError::Busy);
        }
        place.write(value.as_deref(), host)?;
        if !place.is_same(&place.read(host)?, value) {
            return Err(SwitchError::WriteFailed);
        }
        self.parts[index].side = side;
        let is_saved = self.save(host);
        if side == Side::After { is_saved } else { Ok(()) }
    }

    fn save(&self, host: &dyn Host) -> Result<(), SwitchError> {
        let text = serde_json::to_string(self).map_err(|_| SwitchError::WriteFailed)?;
        host.save_switch_record(Some(&text)).map_err(|_| SwitchError::WriteFailed)
    }

    /// 기록을 지우지 못해도 자리에는 문제가 없다. 다음에 켤 때 같은 결론으로 지운다.
    pub fn finish(&self, host: &dyn Host) {
        self.parts.iter().for_each(|part| part.place.discard_copy());
        _ = host.save_switch_record(None);
    }
}

impl Part {
    fn changes(&self) -> bool {
        !self.place.is_same(&self.original, &self.proposed)
    }

    /// 어느 쪽 값이 있는지와, 적어 둔 값에서 토큰만 갱신된 것인지
    fn find(&self, host: &dyn Host) -> Result<(Side, bool), SwitchError> {
        let value = self.place.read(host)?;
        if self.place.is_same(&value, &self.original) {
            return Ok((Side::Before, false));
        }
        if self.place.is_same(&value, &self.proposed) {
            return Ok((Side::After, false));
        }
        // 계정 정보가 제삼의 계정이면 사용자가 새로 로그인한 것이다.
        let is_token = !self.place.is_claude_account() && value.is_some();
        if is_token && self.side != Side::Writing { Ok((self.side, true)) } else { Err(SwitchError::Unavailable) }
    }
}
