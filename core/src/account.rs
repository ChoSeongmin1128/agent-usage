use crate::reading::Service;
use serde::{Deserialize, Serialize};

/// 서버가 확인해 준 계정 주인
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Owner {
    pub account_id: Option<String>,
    pub organization_id: Option<String>,
    pub email: Option<String>,
    pub organization_name: Option<String>,
}

impl Owner {
    /// 계정과 조직을 모두 확인해야 같은 계정이라고 말할 수 있다.
    pub fn key(&self) -> Option<String> {
        let filled = |value: &Option<String>| value.clone().filter(|value| !value.is_empty());
        Some(format!("{}|{}", filled(&self.account_id)?, filled(&self.organization_id)?))
    }

    /// 서버가 계정 식별자를 주지 않았을 때 쓸 식별자. 이메일이 같을 때만 알던 주인으로 본다.
    pub fn account_id_if_same(&self, email: Option<&str>) -> Option<String> {
        let is_same = email.zip(self.email.as_deref()).is_some_and(|(email, known)| same_email(email, known));
        self.account_id.clone().filter(|_| is_same)
    }

    /// 확인한 값으로 다르다고 말할 수 있을 때만 참이다.
    pub fn is_known_different(&self, other: &Owner) -> bool {
        match (self.key(), other.key(), &self.email, &other.email) {
            (Some(key), Some(other), ..) => key != other,
            (_, _, Some(email), Some(other)) => !same_email(email, other),
            _ => false,
        }
    }

    /// 알고 있던 값과 어긋나지 않는지. 모르는 값은 묻지 않는다.
    pub fn accepts(&self, observed: &Owner) -> bool {
        if self.organization_id.is_some() && self.organization_id != observed.organization_id {
            return false;
        }
        if self.account_id.is_some() {
            return self.account_id == observed.account_id;
        }
        self.email.as_ref().is_none_or(|email| observed.email.as_ref().is_some_and(|other| same_email(email, other)))
    }
}

pub fn same_email(first: &str, second: &str) -> bool {
    first.to_lowercase() == second.to_lowercase()
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum LoginKind {
    /// 공식 CLI의 기본 로그인
    Default,
    /// 사용자가 따로 둔 CLI 폴더
    Folder,
    /// 앱이 만들어 관리하는 CLI 폴더
    Managed,
    /// 앱에 저장한 웹 로그인
    Web,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Login {
    pub kind: LoginKind,
    /// 폴더 경로나 웹 로그인 식별자
    pub reference: String,
}

/// 같은 계정을 가리키는 로그인을 한데 모은 것
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Account {
    pub id: String,
    pub service: Service,
    pub name: String,
    /// 윈도우 팝오버처럼 좁은 곳에 쓸 이름. `name`과 같으면 없다.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub brief_name: Option<String>,
    #[serde(default)]
    pub owner: Owner,
    pub logins: Vec<Login>,
}

impl Account {
    /// 조회할 때 먼저 써 볼 순서
    pub fn logins_to_try(&self) -> Vec<&Login> {
        let order = [LoginKind::Managed, LoginKind::Web, LoginKind::Folder, LoginKind::Default];
        let mut logins: Vec<_> = self.logins.iter().collect();
        match self.service {
            Service::Codex => logins.sort_by_key(|login| login.kind != LoginKind::Default),
            _ => logins.sort_by_key(|login| order.iter().position(|kind| *kind == login.kind)),
        }
        logins
    }
}
