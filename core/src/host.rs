//! 운영체제마다 다른 일. 맥은 Swift가, Windows는 Windows용 코드가 맡는다.

use crate::account::{Account, Login};
use crate::reading::Service;
use crate::switching::ClaudePlace;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::PathBuf;
use std::time::Duration;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Problem {
    LoginExpired,
    /// 앱이 관리하는 로그인이 만료됨. 새로고침하면 풀린다.
    RefreshRequired,
    NeedsPermission,
    ExecutableNotFound,
    /// AGY가 공식 서명을 가진 파일이 아니라 실행하지 않음
    ExecutableRejected,
    UnsupportedVersion,
    /// AGY가 보고 대신 모델을 불러 더 부르지 않음
    ReportDisabled,
    /// AGY가 보고를 끝내지 못함. 로그아웃한 AGY도 로그인을 기다리다 이렇게 끝난다.
    ReportFailed,
    AccountChanged,
    Unavailable,
}

impl Problem {
    /// 사용자가 로그인하거나 설치해야 풀리는지. 다시 물어도 같은 답이라 되풀이해 묻지 않고, 묻는 동안에도 까닭을 보인다.
    pub fn needs_user(self) -> bool {
        match self {
            Self::LoginExpired
            | Self::NeedsPermission
            | Self::ExecutableNotFound
            | Self::ExecutableRejected
            | Self::UnsupportedVersion
            | Self::ReportDisabled => true,
            Self::RefreshRequired | Self::ReportFailed | Self::AccountChanged | Self::Unavailable => false,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct HttpRequest {
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub timeout_seconds: f64,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct HttpResponse {
    pub status: u16,
    #[serde(default)]
    pub retry_after: Option<String>,
    pub body: String,
}

/// Claude Code 로그인의 접근 토큰
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct AccessToken {
    pub value: String,
    pub is_expired: bool,
    /// 같은 로그인인지 견주는 값
    pub revision: String,
}

/// 실행할 공식 프로그램
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Program {
    pub path: PathBuf,
    /// 자식에게 넘길 환경 변수 전부. 운영체제마다 없으면 돌지 못하는 것이 달라 앱이 정한다.
    pub environment: BTreeMap<String, String>,
}

/// 기본 로그인을 쓰고 있는 프로그램
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct RunningPrograms {
    /// 사용자에게 보일 이름. 여럿을 한 이름으로 묶기도 한다.
    pub names: Vec<String>,
    /// 하나하나를 가리키는 값. 프로세스 번호가 다시 쓰여도 구분한다.
    pub ids: Vec<String>,
}

pub trait Host: Sync {
    /// 사용자가 켠 서비스의 계정. 숨긴 계정은 빼고 사용자가 정한 순서로 준다.
    fn accounts(&self) -> Vec<Account>;
    /// 응답을 받지 못하면 None
    fn http(&self, request: &HttpRequest) -> Option<HttpResponse>;
    fn claude_token(&self, login: &Login, may_prompt: bool) -> Result<AccessToken, Problem>;
    /// 토큰 갱신을 Claude Code에 맡긴다.
    fn refresh_claude_login(&self, login: &Login) -> Result<(), Problem>;
    /// 앱에 저장한 claude.ai 세션 키
    fn claude_session(&self, login: &Login) -> Result<String, Problem>;
    fn claude_version(&self) -> Option<String>;
    fn codex_command(&self) -> Result<Program, Problem>;
    /// 실행할 AGY 파일을 가리키는 값. 바뀌면 다시 확인한다.
    fn antigravity_installation(&self) -> Result<String, Problem>;
    /// 서명을 확인한 AGY를 실행해 출력을 받는다. 시간 안에 끝나지 않으면 `ReportFailed`다.
    /// 표준 오류에 `antigravity::SIGN_IN_PROMPT`가 나오면 바로 끝내고 `LoginExpired`를 준다.
    fn run_antigravity(&self, arguments: &[String], timeout: Duration) -> Result<String, Problem>;

    /// 로그인할 공식 프로그램. 없으면 `ExecutableNotFound`를 주고, 그러면 설치한 뒤 다시 묻는다.
    fn sign_in_program(&self, _service: Service) -> Result<Program, Problem> {
        Err(Problem::Unavailable)
    }

    /// 앱을 화면 뒤에서 켠다. 명령이 앱에 일을 맡길 때 쓴다.
    fn open_app(&self) {}

    // 기본 로그인 전환. 로그인을 바꾸지 않는 시험은 맡지 않아도 된다.

    /// 끝나지 않은 전환의 기록. 토큰이 들어 있어 이 사용자만 읽을 수 있는 곳에 둔다.
    fn switch_record(&self) -> Result<Option<String>, Problem> {
        Ok(None)
    }
    /// None이면 지운다. 다시 읽어 확인한 뒤에 돌아온다.
    fn save_switch_record(&self, _text: Option<&str>) -> Result<(), Problem> {
        Err(Problem::Unavailable)
    }
    fn claude_place(&self, _login: &Login) -> Result<ClaudePlace, Problem> {
        Err(Problem::Unavailable)
    }
    /// 맥 키체인의 Claude Code 항목
    fn read_secret(&self, _service: &str, _account: &str) -> Result<Option<String>, Problem> {
        Err(Problem::Unavailable)
    }
    fn write_secret(&self, _service: &str, _account: &str, _value: &str) -> Result<(), Problem> {
        Err(Problem::Unavailable)
    }
    /// Codex 기본 로그인을 쓰고 있는 프로그램. 이 앱이 조회하려고 띄운 것은 뺀다.
    fn codex_programs(&self) -> RunningPrograms {
        RunningPrograms::default()
    }
    /// 이 프로그램만 끝낸다. 모두 끝났으면 참이다.
    fn end_codex_programs(&self, _ids: &[String]) -> bool {
        false
    }
}

#[cfg(test)]
pub mod testing {
    use super::*;

    /// 아무것도 없는 기기
    #[derive(Default)]
    pub struct Nobody<'a> {
        pub accounts: Vec<Account>,
        pub on_open: Option<&'a (dyn Fn() + Sync)>,
        pub sign_in: Option<&'a (dyn Fn() -> Result<Program, Problem> + Sync)>,
    }

    impl Host for Nobody<'_> {
        fn accounts(&self) -> Vec<Account> {
            self.accounts.clone()
        }
        fn http(&self, _: &HttpRequest) -> Option<HttpResponse> {
            None
        }
        fn claude_token(&self, _: &Login, _: bool) -> Result<AccessToken, Problem> {
            Err(Problem::LoginExpired)
        }
        fn refresh_claude_login(&self, _: &Login) -> Result<(), Problem> {
            Err(Problem::Unavailable)
        }
        fn claude_session(&self, _: &Login) -> Result<String, Problem> {
            Err(Problem::LoginExpired)
        }
        fn claude_version(&self) -> Option<String> {
            None
        }
        fn codex_command(&self) -> Result<Program, Problem> {
            Err(Problem::ExecutableNotFound)
        }
        fn antigravity_installation(&self) -> Result<String, Problem> {
            Err(Problem::ExecutableNotFound)
        }
        fn run_antigravity(&self, _: &[String], _: Duration) -> Result<String, Problem> {
            Err(Problem::Unavailable)
        }
        fn sign_in_program(&self, _: Service) -> Result<Program, Problem> {
            self.sign_in.map_or(Err(Problem::Unavailable), |program| program())
        }
        fn open_app(&self) {
            if let Some(on_open) = self.on_open {
                on_open()
            }
        }
    }
}
