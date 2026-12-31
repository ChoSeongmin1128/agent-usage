//! 계정을 다루는 화면에서 두 앱이 똑같이 쓰는 글. 버튼과 창은 앱이 맡는다.

use crate::account::LoginKind;
use crate::reading::Service;
use serde::{Deserialize, Serialize};

/// 사용자에게 물어볼 글
#[derive(Debug, PartialEq, Serialize)]
pub struct Prompt {
    pub title: String,
    pub message: String,
    pub confirm: String,
    /// 확인하면 끝낼 프로그램. 앱은 확인받은 그대로 돌려준다.
    pub programs: Vec<String>,
}

impl Prompt {
    fn new(title: impl Into<String>, message: String, confirm: &str) -> Self {
        Self { title: title.into(), message, confirm: confirm.into(), programs: vec![] }
    }
}

/// 앱에서 지울 로그인
#[derive(Debug, Deserialize)]
pub struct Removal {
    pub service: Service,
    /// 계정의 이름
    pub name: String,
    pub logins: Vec<LoginKind>,
    /// 같은 웹 로그인으로 보던 다른 계정의 이름
    pub sharing: Vec<String>,
}

impl Removal {
    pub fn prompt(&self) -> Prompt {
        let mut effects: Vec<_> = self.logins.iter().map(|login| self.effect(*login)).collect();
        effects.dedup();
        let mut message = effects.join("\n");
        if !self.sharing.is_empty() {
            message += &message!(
                "\n\n같은 로그인으로 보던 {}도 함께 사라집니다. 이 조직만 빼려면 「보임」을 끄세요.",
                "\n\n{} uses the same login and will go too. To remove only this organization, turn off Show instead.",
                self.sharing.join(", ")
            );
        }
        Prompt::new(
            message!("{} 로그인을 지울까요?", "Remove the login for {}?", self.name),
            message,
            text!("지우기", "Remove"),
        )
    }

    fn effect(&self, login: LoginKind) -> &'static str {
        match login {
            LoginKind::Web => text!(
                "이 앱에 저장한 로그인만 지웁니다. 브라우저와 Claude 앱의 로그인은 그대로입니다.",
                "This removes only the login saved in this app. You stay signed in in your browser and the Claude app."
            ),
            LoginKind::Managed if self.service == Service::Claude => {
                text!(
                    "이 앱에서 만든 Claude Code 로그인을 로그아웃하고 지웁니다.",
                    "This signs out and removes the Claude Code login created in this app."
                )
            }
            LoginKind::Managed => text!(
                "이 앱의 폴더에 있는 Codex 로그인을 휴지통으로 옮깁니다.",
                if cfg!(windows) {
                    "This moves the Codex login in this app's folder to the Recycle Bin."
                } else {
                    "This moves the Codex login in this app's folder to the Trash."
                }
            ),
            LoginKind::Folder | LoginKind::Default => text!(
                "목록에서만 뺍니다. 폴더와 그 안의 로그인은 그대로입니다.",
                "This only removes it from the list. The folder and its login stay as they are."
            ),
        }
    }
}

/// `codex`는 이 앱의 폴더에 로그인이 있는 Codex 계정의 이름이다.
/// 터미널 계정을 바꿨으면 원래 쓰던 로그인이 거기에 들어와 있다.
pub fn reset(codex: &[String]) -> Prompt {
    let mut message = text!(
        "AgentUsage가 저장한 설정, 기록, 로그인을 지우고 앱을 끝냅니다. 이 앱의 폴더 밖에 있는 Claude Code, Codex, 브라우저의 로그인은 그대로입니다.",
        "This erases AgentUsage's settings, history, and logins, then quits the app. Claude Code, Codex, and browser logins outside this app's folder stay as they are."
    )
    .to_owned();
    if !codex.is_empty() {
        message += &message!(
            "\n\n이 앱의 폴더에 있는 Codex 로그인({})은 휴지통으로 옮깁니다.",
            "\n\nThe Codex logins in this app's folder ({}) will be moved to",
            codex.join(", ")
        );
        message += text!("", if cfg!(windows) { " the Recycle Bin." } else { " the Trash." });
    }
    Prompt::new(
        text!("설정과 연결한 로그인을 모두 지울까요?", "Erase all settings and logins?"),
        message,
        text!("모두 지우기", "Erase All"),
    )
}

/// 모두 지우다가 로그아웃하지 못한 Claude 계정이 있을 때
pub fn reset_anyway(signed_in: &[String]) -> Prompt {
    let rest = if cfg!(windows) {
        text!("이 로그인이 휴지통에 남습니다.", "this login stays in the Recycle Bin.")
    } else {
        text!("Claude Code의 토큰이 키체인에 남습니다.", "the Claude Code token stays in your keychain.")
    };
    let message = message!(
        "{}에서 로그아웃하지 못했습니다. 그대로 지우면 {rest}",
        "Couldn't sign out of {}. If you erase anyway, {rest}",
        signed_in.join(", ")
    );
    Prompt::new(
        text!("로그아웃하지 못한 로그인이 있습니다", "Some logins couldn't be signed out"),
        message,
        text!("그대로 지우기", "Erase Anyway"),
    )
}

/// 계정 표의 줄 안에서 하는 로그인
#[derive(Debug, Deserialize)]
pub struct SignInLine {
    pub service: Service,
    /// 다시 로그인하는 계정의 이름. 새 계정이면 없다.
    pub name: Option<String>,
    pub step: SignInStep,
    /// 실패했을 때 보일 까닭
    #[serde(default)]
    pub problem: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SignInStep {
    Choosing,
    Starting,
    Installing,
    /// 브라우저를 아직 열지 않음
    Ready,
    Browser,
    /// 브라우저에 나온 코드를 기다림
    Code,
    Checking,
    Failed,
}

#[derive(Debug, PartialEq, Serialize)]
pub struct SignInText {
    pub title: String,
    pub detail: String,
}

impl SignInLine {
    pub fn text(self) -> SignInText {
        let service = self.service.name();
        let detail = match self.step {
            SignInStep::Choosing => text!("로그인할 방법을 고르세요.", "Choose how to sign in."),
            SignInStep::Starting => text!("로그인 준비 중", "Getting ready"),
            SignInStep::Installing => text!("처음 한 번만 설치합니다.", "This is only needed once."),
            SignInStep::Ready if self.name.is_none() => {
                text!("추가할 계정으로 로그인하세요.", "Sign in to the account you want to add.")
            }
            SignInStep::Ready => text!("이 계정으로 로그인하세요.", "Sign in to this account."),
            SignInStep::Browser => text!("브라우저에서 로그인을 마치세요.", "Finish signing in in the browser."),
            SignInStep::Code => text!("페이지에 나온 코드를 붙여 넣으세요.", "Paste the code shown on the page."),
            SignInStep::Checking => text!("확인 중", "Checking"),
            SignInStep::Failed => self.problem.as_deref().unwrap_or_default(),
        };
        let detail = detail.to_owned();
        let title = match self.step {
            SignInStep::Installing => message!("{service} 설치 중", "Installing {service}"),
            _ => self.name.unwrap_or_else(|| message!("{service} 계정", "{service} account")),
        };
        SignInText { title, detail }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn removing_says_what_stays_and_what_goes_with_it() {
        let removal = |service, logins: &[LoginKind], sharing: &[&str]| {
            let sharing = sharing.iter().map(|name| (*name).to_owned()).collect();
            Removal { service, name: "회사".into(), logins: logins.to_vec(), sharing }.prompt()
        };
        let web = removal(Service::Claude, &[LoginKind::Web], &["a", "b"]);
        assert_eq!((web.title.as_str(), web.confirm.as_str()), ("회사 로그인을 지울까요?", "지우기"));
        assert!(web.message.contains("그대로입니다.\n\n같은 로그인으로 보던 a, b도"), "{}", web.message);
        let managed = [LoginKind::Managed, LoginKind::Managed];
        assert!(removal(Service::Claude, &managed, &[]).message.ends_with("로그아웃하고 지웁니다."));
        let folders = removal(Service::Codex, &[LoginKind::Managed, LoginKind::Folder], &[]).message;
        assert_eq!(folders.lines().count(), 2, "{folders}");
        assert!(!reset(&[]).message.contains("휴지통"));
        assert!(reset(&["a".into()]).message.contains("Codex 로그인(a)은 휴지통으로"));
        assert!(reset_anyway(&["a".into(), "b".into()]).message.starts_with("a, b에서 로그아웃하지"));
    }

    #[test]
    fn a_line_names_the_account_and_the_next_thing_to_do() {
        let text = |name: Option<&str>, step| {
            let line = SignInLine {
                service: Service::Codex,
                name: name.map(str::to_owned),
                step,
                problem: Some("까닭".into()),
            };
            let SignInText { title, detail } = line.text();
            (title, detail)
        };
        let words = |title: &str, detail: &str| (title.to_owned(), detail.to_owned());
        assert_eq!(text(None, SignInStep::Ready), words("Codex 계정", "추가할 계정으로 로그인하세요."));
        assert_eq!(text(Some("회사"), SignInStep::Ready), words("회사", "이 계정으로 로그인하세요."));
        assert_eq!(text(Some("회사"), SignInStep::Installing), words("Codex 설치 중", "처음 한 번만 설치합니다."));
        assert_eq!(text(Some("회사"), SignInStep::Failed), words("회사", "까닭"));
    }
}
