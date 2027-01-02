//! 이 기기에서 찾은 로그인으로 계정 목록을 만든다.

use crate::account::{Account, Login, LoginKind, Owner, same_email};
use crate::host::Problem;
use crate::language::Words;
use crate::reading::Service;
use crate::switching::Exchange;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

/// 찾은 로그인 하나와 그 주인
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Found {
    pub login: Login,
    #[serde(default)]
    pub owner: Owner,
}

/// 사용자가 계정에 정한 것. 앱이 맡아 둔다.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct AccountSettings {
    pub aliases: BTreeMap<String, String>,
    /// 숨긴 계정의 식별자. 로그인이 없는 서비스를 숨기면 서비스 이름이 들어간다.
    pub hidden: BTreeSet<String>,
    /// 서비스마다 사용자가 정한 순서
    pub display_order: BTreeMap<Service, Vec<String>>,
    /// 처음 본 순서
    pub seen_order: Vec<String>,
    /// 앱이 기본 로그인으로 바꾼 계정. 나중에 다른 프로그램이 되돌리면 알린다.
    pub switched_to: BTreeMap<Service, Owner>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Entry {
    pub account: Account,
    pub is_shown: bool,
    /// 이 계정을 기본 로그인으로 바꿀 수 있으면 맞바꿀 두 로그인
    pub exchange: Option<Exchange>,
}

/// 찾은 로그인이 하나도 없는 서비스
#[derive(Debug, PartialEq, Serialize)]
pub struct Missing {
    pub service: Service,
    /// 사용자가 쓰지 않는 서비스라고 숨기지 않았는지
    pub is_shown: bool,
}

#[derive(Debug, Serialize)]
pub struct Listing {
    /// 사용자가 정한 순서. 숨긴 계정도 들어 있다.
    pub entries: Vec<Entry>,
    pub missing: Vec<Missing>,
    pub settings: AccountSettings,
    /// 주인을 모를 때의 식별자에서 지금 식별자로
    pub renamed: BTreeMap<String, String>,
    /// 앱이 바꾼 기본 로그인을 다른 프로그램이 바꿨을 때 알릴 글
    pub reverted: Vec<String>,
}

/// 계정이 확인되면 계정 기준이라 기본 로그인을 전환해도 이름, 숨김, 기록이 계정을 따라간다.
/// 확인하지 못한 계정만 찾은 자리로 가린다.
pub fn id(service: Service, owner: &Owner, login: &Login) -> String {
    let place = match login.kind {
        LoginKind::Default => "defaultLogin",
        LoginKind::Folder | LoginKind::Managed => "directory",
        LoginKind::Web => "web",
    };
    let account = owner.key().unwrap_or_else(|| format!("{place}:{}", login.reference));
    format!("{}:{account}", service.key())
}

pub const NOBODY_SHOWN: Words = Words::new(
    "보이는 계정이 없습니다. 앱에서 계정을 연결하거나 숨긴 계정을 켜세요.",
    "No accounts are shown. Connect one in the app or show a hidden one.",
);

pub fn only(service: Option<Service>, mut accounts: Vec<Account>) -> Vec<Account> {
    accounts.retain(|account| service.is_none_or(|service| account.service == service));
    accounts
}

/// 식별자, 이름, 이메일이 같은 계정. 없으면 이름이나 이메일의 일부가 맞는 하나뿐인 계정.
pub fn find(name: &str, accounts: Vec<Account>) -> Result<Account, String> {
    let wanted = name.to_lowercase();
    let email = |account: &Account| account.owner.email.clone().unwrap_or_default();
    let mut matches: Vec<_> = accounts
        .iter()
        .filter(|account| {
            account.id == name || account.name.to_lowercase() == wanted || same_email(&email(account), name)
        })
        .collect();
    if matches.is_empty() {
        matches = accounts
            .iter()
            .filter(|account| {
                account.name.to_lowercase().contains(&wanted) || email(account).to_lowercase().contains(&wanted)
            })
            .collect();
    }
    let list = |accounts: &[&Account]| {
        accounts.iter().map(|account| format!("  {} ({})", account.name, account.id)).collect::<Vec<_>>().join("\n")
    };
    match matches[..] {
        [account] => Ok(account.clone()),
        [] if accounts.is_empty() => Err(NOBODY_SHOWN.text().into()),
        [] => Err(message!(
            "계정을 찾지 못했습니다: {name}\n{}",
            "Account not found: {name}\n{}",
            list(&accounts.iter().collect::<Vec<_>>())
        )),
        _ => Err(message!(
            "여러 계정이 맞습니다. --service를 붙이거나 식별자로 고르세요: {name}\n{}",
            "More than one account matches. Add --service or use an identifier: {name}\n{}",
            list(&matches)
        )),
    }
}

pub fn list(found: BTreeMap<Service, Vec<Found>>, mut settings: AccountSettings) -> Listing {
    let mut entries = Vec::new();
    let mut renamed = BTreeMap::new();
    let mut reverted = Vec::new();
    let missing = found.iter().filter(|(_, found)| found.is_empty());
    let missing =
        missing.map(|(service, _)| Missing { service: *service, is_shown: !settings.hidden.contains(service.key()) });
    let missing = missing.collect();
    for (service, found) in found {
        let mut accounts = merge(service, found);
        for account in accounts.iter().filter(|account| account.owner.key().is_some()) {
            for login in &account.logins {
                let old = id(service, &Owner::default(), login);
                settings.rename(&old, &account.id);
                renamed.insert(old, account.id.clone());
            }
        }
        for account in &accounts {
            if !settings.seen_order.contains(&account.id) {
                settings.seen_order.push(account.id.clone());
            }
        }
        let is_default = |account: &&Account| account.logins.iter().any(|login| login.kind == LoginKind::Default);
        if let Some(current) = accounts.iter().find(is_default)
            && let Some(expected) = settings.switched_to.get(&service)
            && expected.is_known_different(&current.owner)
        {
            let name = |owner: &Owner| owner.email.clone().unwrap_or_else(|| text!("다른", "another").into());
            let (service, before, after) = (service.name(), name(expected), name(&current.owner));
            reverted.push(message!(
                "{service} 터미널 로그인이 {before} 계정에서 {after} 계정으로 바뀌었습니다.",
                "The {service} terminal login changed from {before} to {after}."
            ));
            settings.switched_to.remove(&current.service);
        }
        let rank = |order: Option<&Vec<String>>, account: &Account| {
            order.and_then(|order| order.iter().position(|id| *id == account.id)).unwrap_or(usize::MAX)
        };
        accounts.sort_by_key(|account| {
            (rank(settings.display_order.get(&service), account), rank(Some(&settings.seen_order), account))
        });
        let names: Vec<_> = accounts.iter().map(|account| name(account, &accounts, &settings)).collect();
        for (account, name) in accounts.iter_mut().zip(names) {
            account.name = name;
        }
        let brief_names: Vec<_> = accounts.iter().map(|account| brief_name(account, &accounts, &settings)).collect();
        let exchanges: Vec<_> = accounts.iter().map(|account| exchange(account, &accounts)).collect();
        let named = accounts.into_iter().zip(brief_names);
        entries.extend(named.zip(exchanges).map(|((account, brief_name), exchange)| Entry {
            is_shown: !settings.hidden.contains(&account.id),
            account: Account { brief_name, ..account },
            exchange,
        }));
    }
    Listing { entries, missing, settings, renamed, reverted }
}

/// 같은 계정의 로그인이 여럿이면 하나로 합친다.
fn merge(service: Service, found: Vec<Found>) -> Vec<Account> {
    let mut accounts: Vec<Account> = Vec::new();
    for Found { login, owner } in found {
        let id = id(service, &owner, &login);
        match accounts.iter_mut().find(|account| account.id == id) {
            Some(same) => {
                same.logins.push(login);
                same.owner.email = same.owner.email.take().or(owner.email);
                same.owner.organization_name = same.owner.organization_name.take().or(owner.organization_name);
            }
            None => {
                let (name, brief_name) = (String::new(), None);
                accounts.push(Account { id, service, name, brief_name, owner, logins: vec![login] });
            }
        }
    }
    accounts
}

/// 맞바꾸는 것이라 지금 기본 로그인도 있어야 하고, 주인을 확인할 수 있어야 한다.
/// 앱이 관리하는 Claude 로그인은 앱이 갱신하고 로그아웃하므로 다른 로그인을 넣지 않는다.
fn exchange(account: &Account, accounts: &[Account]) -> Option<Exchange> {
    let of_kind = |account: &Account, kinds: &[LoginKind]| {
        let login = kinds.iter().find_map(|kind| account.logins.iter().find(|login| login.kind == *kind));
        login.map(|login| Found { login: login.clone(), owner: account.owner.clone() })
    };
    let (folders, needs_workspace): (&[_], _) = match account.service {
        Service::Claude => (&[LoginKind::Folder], false),
        Service::Codex => (&[LoginKind::Folder, LoginKind::Managed], true),
        Service::Antigravity => return None,
    };
    let is_known = account.owner.email.is_some() && (!needs_workspace || account.owner.organization_id.is_some());
    if !is_known || of_kind(account, &[LoginKind::Default]).is_some() {
        return None;
    }
    let current = accounts.iter().find_map(|account| of_kind(account, &[LoginKind::Default]))?;
    Some(Exchange { service: account.service, current, chosen: of_kind(account, folders)? })
}

/// 사용자가 붙인 이름, 없으면 이메일. 같은 이메일이 여럿이면 조직을 함께 쓴다.
fn name(account: &Account, accounts: &[Account], settings: &AccountSettings) -> String {
    if let Some(alias) = settings.aliases.get(&account.id).filter(|alias| !alias.is_empty()) {
        return alias.clone();
    }
    let Some(email) = &account.owner.email else {
        return if accounts.len() == 1 {
            account.service.name()
        } else {
            text!("이름 없는 계정", "Unnamed account")
        }
        .into();
    };
    let siblings: Vec<_> = accounts.iter().filter(|other| is_sibling(account, other)).collect();
    if siblings.is_empty() {
        return email.clone();
    }
    let organization = organization(account.service, &account.owner);
    let is_shared = organization.is_none()
        || siblings.iter().any(|other| self::organization(account.service, &other.owner) == organization);
    let parts = [organization, id_ending(account).filter(|_| is_shared)];
    format!("{email} ({})", parts.into_iter().flatten().collect::<Vec<_>>().join(" "))
}

/// 이름까지 같은 조직을 구별하는 글자
fn id_ending(account: &Account) -> Option<String> {
    let id = account.owner.organization_id.as_ref().filter(|id| !id.is_empty())?;
    let start = id.char_indices().rev().nth(5).map_or(0, |(start, _)| start);
    Some(id[start..].into())
}

/// 이메일이 같은 다른 계정인지
fn is_sibling(account: &Account, other: &Account) -> bool {
    let emails = account.owner.email.as_ref().zip(other.owner.email.as_ref());
    other.id != account.id && emails.is_some_and(|(email, other)| same_email(email, other))
}

/// 좁은 곳에 쓸 이름. 함께 보이는 계정과 이메일이 같으면 되풀이되는 이메일을 빼고 조직만 쓴다.
/// 조직만으로 구별되지 않으면 이메일도 쓰되, 뒤가 잘려도 알 수 있게 서로 다른 것을 앞에 둔다.
/// 사용자가 붙인 이름은 줄이지 않는다.
fn brief_name(account: &Account, accounts: &[Account], settings: &AccountSettings) -> Option<String> {
    let has_alias = |account: &Account| settings.aliases.get(&account.id).is_some_and(|alias| !alias.is_empty());
    let email = account.owner.email.as_ref().filter(|_| !has_alias(account))?;
    let organization = brief_organization(account.service, &account.owner)?;
    let others: Vec<_> = accounts.iter().filter(|other| other.id != account.id).collect();
    if !others.iter().any(|other| is_sibling(account, other)) {
        return None;
    }
    let same = |name: &str| name.trim().to_lowercase() == organization.to_lowercase();
    let has_same = |other: &Account| {
        let brief = brief_organization(other.service, &other.owner).filter(|_| !has_alias(other));
        same(&other.name) || brief.is_some_and(|brief| same(&brief))
    };
    let mut shown = others.iter().filter(|other| !settings.hidden.contains(&other.id));
    let is_repeated = shown.clone().any(|other| is_sibling(account, other));
    let twin = others.iter().any(|other| is_sibling(account, other) && has_same(other));
    let brief = match id_ending(account).filter(|_| twin) {
        Some(ending) => format!("{organization} {ending} ({email})"),
        None if is_repeated && !shown.any(|other| has_same(other)) => organization,
        None => format!("{email} ({organization})"),
    };
    Some(brief).filter(|brief| *brief != account.name)
}

/// 서버가 준 조직 이름. Claude의 개인 조직은 이름에서 이메일을 뺀 "Organization"이다.
fn brief_organization(service: Service, owner: &Owner) -> Option<String> {
    let name = owner.organization_name.as_ref().map(|name| name.trim()).filter(|name| !name.is_empty())?;
    let brief = if is_personal(service, owner) { name.rsplit(' ').next()? } else { name };
    Some(brief.into())
}

/// 화면에 쓸 조직 이름. Claude의 개인 조직은 "이메일's Organization"이라는 이름으로 온다.
pub(crate) fn organization(service: Service, owner: &Owner) -> Option<String> {
    let name = owner.organization_name.as_ref().map(|name| name.trim()).filter(|name| !name.is_empty())?;
    Some(if is_personal(service, owner) { text!("개인 조직", "Personal").into() } else { name.into() })
}

fn is_personal(service: Service, owner: &Owner) -> bool {
    let Some((name, email)) = owner.organization_name.as_ref().zip(owner.email.as_ref()) else { return false };
    let (name, email) = (name.trim(), email.trim());
    service == Service::Claude
        && !email.is_empty()
        && ["'s", "’s"].iter().any(|suffix| same_email(name, &format!("{email}{suffix} Organization")))
}

/// 방금 한 로그인
#[derive(Debug, Default, Deserialize)]
pub struct NewLogin {
    /// 이 로그인으로 볼 수 있는 주인. 웹 로그인이면 조직마다 하나다.
    pub owners: Vec<Owner>,
    /// 다시 로그인하는 계정. 새 계정이면 없다.
    pub expected: Option<Account>,
    /// 또 더하지 않을 보이는 계정. 웹 로그인은 다른 로그인이 있는 계정에도 더하므로 비운다.
    pub shown: Vec<Account>,
    /// `shown`에서 마지막 조회가 실패한 계정의 문제
    pub problems: BTreeMap<String, Problem>,
}

/// 로그인을 받아들이면 쓸 주인, 아니면 보여 줄 글
#[derive(Debug, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Acceptance {
    Owner(Owner),
    Refusal(String),
}

impl NewLogin {
    pub fn accept(self) -> Acceptance {
        let expected = self.expected.as_ref();
        let key = expected.and_then(|account| account.owner.key());
        // 다시 로그인할 때는 보던 조직을 그대로 이어 본다.
        let same = self.owners.iter().find(|owner| key.is_some() && owner.key() == key);
        let Some(owner) = same.or(self.owners.first()) else {
            return Acceptance::Refusal(
                text!("로그인한 계정을 확인하지 못했습니다.", "Couldn't verify the account you signed in to.").into(),
            );
        };
        let refusal = match expected {
            Some(account) => different(account, owner),
            None => self.existing(owner),
        };
        refusal.map_or_else(|| Acceptance::Owner(owner.clone()), Acceptance::Refusal)
    }

    /// 로그인이 풀린 계정에 새로 로그인하는 것은 고치는 것으로 본다.
    fn existing(&self, owner: &Owner) -> Option<String> {
        let key = owner.key()?;
        let is_same = |account: &&Account| account.owner.key().as_ref() == Some(&key);
        let account = self.shown.iter().find(is_same)?;
        (self.problems.get(&account.id) != Some(&Problem::LoginExpired)).then(|| {
            message!(
                "이미 있는 계정입니다: {}. 브라우저에서 다른 계정으로 바꾼 뒤 다시 시도하세요.",
                "Already added: {}. Switch accounts in the browser and try again.",
                account.name
            )
        })
    }
}

/// 다시 로그인한 계정이 원래 계정과 다르면 보여 줄 글. 한쪽을 확인하지 못했으면 다르다고 보지 않는다.
fn different(expected: &Account, owner: &Owner) -> Option<String> {
    if !expected.owner.is_known_different(owner) {
        return None;
    }
    let emails = expected.owner.email.as_deref().zip(owner.email.as_deref());
    let (what, name) = match emails {
        Some((email, other)) if same_email(email, other) => {
            (text!("조직", "organization"), organization(expected.service, owner))
        }
        _ => (text!("계정", "account"), owner.email.clone()),
    };
    let name = name.map(|name| format!(": {name}")).unwrap_or_default();
    let wanted = &expected.name;
    Some(message!(
        "다른 {what}으로 로그인했습니다{name}. 브라우저에서 {wanted} 계정으로 바꾼 뒤 다시 시도하세요.",
        "You signed in to a different {what}{name}. Switch to {wanted} in the browser and try again."
    ))
}

impl AccountSettings {
    /// 식별자가 바뀐 계정에 정한 것을 옮긴다. 새 식별자에 이미 정한 것이 있으면 그대로 둔다.
    fn rename(&mut self, old: &str, new: &str) {
        if let Some(alias) = self.aliases.remove(old) {
            self.aliases.entry(new.into()).or_insert(alias);
        }
        if self.hidden.remove(old) {
            self.hidden.insert(new.into());
        }
        for order in self.display_order.values_mut().chain([&mut self.seen_order]) {
            if order.iter().any(|id| id == new) {
                order.retain(|id| id != old);
            } else if let Some(id) = order.iter_mut().find(|id| *id == old) {
                *id = new.into();
            }
        }
    }

    /// 보이는 계정의 순서를 바꾼다. 지금 찾지 못한 계정은 자리를 지켜 다시 로그인하면 그 자리에 나온다.
    pub fn arrange(&mut self, service: Service, ids: Vec<String>) {
        let prefix = format!("{}:", service.key());
        let saved = self.display_order.remove(&service).unwrap_or_default();
        let seen = self.seen_order.iter().filter(|id| id.starts_with(&prefix) && !saved.contains(id));
        let known: Vec<_> = saved.iter().chain(seen).cloned().collect();
        let moved: BTreeSet<_> = ids.iter().cloned().collect();
        let mut rest = ids.into_iter();
        let kept = known.into_iter().filter_map(|id| if moved.contains(&id) { rest.next() } else { Some(id) });
        let mut order: Vec<_> = kept.collect();
        order.extend(rest);
        self.display_order.insert(service, order);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use Acceptance::Refusal;

    fn owner(user: &str, organization: &str, name: Option<&str>) -> Owner {
        Owner {
            account_id: Some(user.into()),
            organization_id: Some(organization.into()),
            email: Some(format!("{user}@example.com")),
            organization_name: name.map(str::to_owned),
        }
    }

    fn found(kind: LoginKind, reference: &str, owner: Owner) -> Found {
        Found { login: Login { kind, reference: reference.into() }, owner }
    }

    fn names(listing: &Listing) -> Vec<&str> {
        listing.entries.iter().map(|entry| entry.account.name.as_str()).collect()
    }

    fn ids(listing: &Listing) -> Vec<&str> {
        listing.entries.iter().map(|entry| entry.account.id.as_str()).collect()
    }

    fn strings(values: &[&str]) -> Vec<String> {
        values.iter().map(|value| (*value).to_owned()).collect()
    }

    #[test]
    fn logins_of_one_account_become_one_line() {
        let nameless = Owner { email: None, ..owner("a", "team", None) };
        let unknown = Owner { email: Some("a@example.com".into()), ..Owner::default() };
        let listing = list(
            [(
                Service::Claude,
                vec![
                    found(LoginKind::Web, "web-1", nameless),
                    found(LoginKind::Default, "/home/.claude", owner("a", "team", Some("Acme"))),
                    found(LoginKind::Web, "web-2", owner("a", "personal", None)),
                    found(LoginKind::Web, "web-3", unknown),
                ],
            )]
            .into(),
            AccountSettings::default(),
        );
        assert_eq!(ids(&listing), ["claude:a|team", "claude:a|personal", "claude:web:web-3"]);
        let first = &listing.entries[0].account;
        assert_eq!(
            first.logins.iter().map(|login| login.reference.as_str()).collect::<Vec<_>>(),
            ["web-1", "/home/.claude"]
        );
        assert_eq!(first.owner.email.as_deref(), Some("a@example.com"), "모르던 값은 다른 로그인에서 채움");
        assert_eq!(first.owner.organization_name.as_deref(), Some("Acme"));
    }

    #[test]
    fn only_a_login_that_can_be_confirmed_and_exchanged_becomes_the_default() {
        let offered = |service, logins: Vec<Found>| {
            let listing = list([(service, logins)].into(), AccountSettings::default());
            let exchanges = listing.entries.into_iter().filter_map(|entry| entry.exchange);
            exchanges
                .map(|exchange| (exchange.current.login.reference, exchange.chosen.login.reference))
                .collect::<Vec<_>>()
        };
        let main = || found(LoginKind::Default, "main", owner("a", "team", None));
        let other = |kind| found(kind, "other", owner("b", "team", None));
        let pair: Vec<_> = vec![("main".to_owned(), "other".to_owned())];
        for (service, kind, expected) in [
            (Service::Claude, LoginKind::Folder, pair.clone()),
            (Service::Claude, LoginKind::Managed, vec![]),
            (Service::Claude, LoginKind::Web, vec![]),
            (Service::Codex, LoginKind::Folder, pair.clone()),
            (Service::Codex, LoginKind::Managed, pair.clone()),
        ] {
            assert_eq!(offered(service, vec![main(), other(kind)]), expected, "{service:?} {kind:?}");
            assert_eq!(offered(service, vec![other(kind)]), [], "기본 로그인이 없으면 맞바꿀 수 없다");
        }
        let nameless = found(LoginKind::Folder, "other", Owner { email: None, ..owner("b", "team", None) });
        assert_eq!(offered(Service::Claude, vec![main(), nameless]), []);
        let copy = found(LoginKind::Folder, "other", owner("a", "team", None));
        assert_eq!(offered(Service::Claude, vec![main(), copy]), [], "이미 기본 로그인인 계정이다");
    }

    #[test]
    fn a_default_login_changed_by_another_program_is_told_once() {
        let mut settings = AccountSettings::default();
        settings.switched_to.insert(Service::Codex, owner("a", "team", None));
        let mut tell = |user: &str| {
            let logins = vec![found(LoginKind::Default, "main", owner(user, "team", None))];
            let listing = list([(Service::Codex, logins)].into(), settings.clone());
            settings = listing.settings;
            listing.reverted
        };
        assert_eq!(tell("a"), [""; 0]);
        let told = "Codex 터미널 로그인이 a@example.com 계정에서 b@example.com 계정으로 바뀌었습니다.";
        assert_eq!(tell("b"), [told]);
        assert_eq!(tell("b"), [""; 0]);
    }

    #[test]
    fn offers_a_service_without_a_login_until_the_user_hides_it() {
        let login = found(LoginKind::Default, "main", owner("a", "team", None));
        let found =
            || [(Service::Claude, vec![login.clone()]), (Service::Codex, vec![]), (Service::Antigravity, vec![])];
        let missing = |settings| {
            let missing = list(found().into(), settings).missing;
            missing.into_iter().map(|missing| (missing.service, missing.is_shown)).collect::<Vec<_>>()
        };
        assert_eq!(missing(AccountSettings::default()), [(Service::Codex, true), (Service::Antigravity, true)]);
        let hidden = AccountSettings { hidden: ["codex".into()].into(), ..AccountSettings::default() };
        assert_eq!(missing(hidden), [(Service::Codex, false), (Service::Antigravity, true)]);
    }

    #[test]
    fn follows_the_order_and_names_the_user_chose() {
        let logins = ["a", "b", "c"].map(|user| found(LoginKind::Folder, user, owner(user, "team", None)));
        let agy = found(LoginKind::Default, "agy", Owner::default());
        let settings = AccountSettings {
            aliases: [("codex:c|team".into(), "백엔드".into())].into(),
            hidden: ["codex:b|team".into()].into(),
            display_order: [(Service::Codex, strings(&["codex:c|team", "codex:a|team"]))].into(),
            ..AccountSettings::default()
        };
        let listing = list([(Service::Antigravity, vec![agy]), (Service::Codex, logins.into())].into(), settings);
        assert_eq!(names(&listing), ["백엔드", "a@example.com", "b@example.com", "Antigravity"]);
        assert_eq!(listing.entries.iter().map(|entry| entry.is_shown).collect::<Vec<_>>(), [true, true, false, true]);
        let seen = ["codex:a|team", "codex:b|team", "codex:c|team", "antigravity:defaultLogin:agy"];
        assert_eq!(listing.settings.seen_order, seen);
    }

    #[test]
    fn accounts_with_the_same_email_are_told_apart_by_organization() {
        let names_of = |organizations: &[(&str, Option<&str>)]| {
            let logins = organizations.iter().map(|(id, name)| found(LoginKind::Web, id, owner("a", id, *name)));
            let listing = list([(Service::Claude, logins.collect())].into(), AccountSettings::default());
            listing.entries.into_iter().map(|entry| entry.account.name).collect::<Vec<_>>()
        };
        let personal = ("id-000001", Some("a@example.com's Organization"));
        let (acme, other_acme) = (("id-000002", Some("Acme")), ("id-000003", Some("Acme")));
        assert_eq!(names_of(&[personal]), ["a@example.com"]);
        assert_eq!(names_of(&[personal, acme]), ["a@example.com (개인 조직)", "a@example.com (Acme)"]);
        assert_eq!(names_of(&[acme, other_acme]), ["a@example.com (Acme 000002)", "a@example.com (Acme 000003)"]);
        assert_eq!(names_of(&[personal, ("id-000004", None)])[1], "a@example.com (000004)");
    }

    #[test]
    fn a_repeated_email_is_left_out_of_brief_names() {
        type Login<'a> = (&'a str, &'a str, Option<&'a str>);
        let briefs = |logins: &[Login], settings: AccountSettings| {
            let found = logins.iter().map(|(user, id, name)| found(LoginKind::Web, id, owner(user, id, *name)));
            let listing = list([(Service::Claude, found.collect())].into(), settings);
            let accounts = listing.entries.into_iter().map(|entry| entry.account);
            accounts.map(|account| account.brief_name.unwrap_or(account.name)).collect::<Vec<_>>()
        };
        let usual = |logins: &[Login]| briefs(logins, AccountSettings::default());
        let named = |id: &str, alias: &str| AccountSettings {
            aliases: [(id.to_owned(), alias.to_owned())].into(),
            ..AccountSettings::default()
        };
        let personal = ("a", "id-000001", Some("a@example.com's Organization"));
        let acme = ("a", "id-000002", Some("Acme"));
        assert_eq!(usual(&[personal]), ["a@example.com"], "되풀이되지 않는 이메일은 그대로 쓴다");
        assert_eq!(usual(&[personal, acme]), ["Organization", "Acme"]);
        assert_eq!(usual(&[("a", "id-000001", Some("A@Example.com’s Organization")), acme])[0], "Organization");
        assert_eq!(usual(&[personal, ("a", "id-000004", None)]), ["Organization", "a@example.com (000004)"]);

        let other = ("b", "id-000003", Some("b@example.com's Organization"));
        assert_eq!(
            usual(&[personal, acme, other, ("b", "id-000005", Some("Beta"))]),
            ["a@example.com (Organization)", "Acme", "b@example.com (Organization)", "Beta"],
            "이름이 겹치면 이메일로 구별한다"
        );
        let same = ("a", "id-000006", Some("acme"));
        assert_eq!(usual(&[acme, same]), ["Acme 000002 (a@example.com)", "acme 000006 (a@example.com)"]);
        let twin = ("a", "id-000007", Some("Acme"));
        assert_eq!(usual(&[acme, twin]), ["Acme 000002 (a@example.com)", "Acme 000007 (a@example.com)"]);

        let id = "claude:a|id-000001";
        assert_eq!(briefs(&[personal, acme], named(id, "집")), ["집", "Acme"]);
        assert_eq!(
            briefs(&[personal, acme], named(id, "a@example.com (개인 조직)"))[0],
            "a@example.com (개인 조직)",
            "사용자가 붙인 이름은 줄이지 않는다"
        );
        assert_eq!(briefs(&[personal, acme], named(id, "ACME")), ["ACME", "Acme 000002 (a@example.com)"]);
        let hidden = AccountSettings { hidden: [id.to_owned()].into(), ..AccountSettings::default() };
        assert_eq!(briefs(&[personal, acme], hidden)[1], "a@example.com (Acme)", "함께 보이는 계정만 본다");
    }

    #[test]
    fn choices_follow_an_account_whose_owner_becomes_known() {
        let settings = AccountSettings {
            aliases: [("codex:directory:/a".into(), "회사".into())].into(),
            hidden: ["codex:directory:/a".into()].into(),
            display_order: [(Service::Codex, strings(&["codex:directory:/a", "codex:gone"]))].into(),
            seen_order: strings(&["codex:directory:/a"]),
            ..AccountSettings::default()
        };
        let logins = vec![found(LoginKind::Folder, "/a", owner("a", "team", None))];
        let listing = list([(Service::Codex, logins)].into(), settings);
        assert_eq!(names(&listing), ["회사"]);
        assert!(!listing.entries[0].is_shown);
        assert_eq!(listing.settings.display_order[&Service::Codex], ["codex:a|team", "codex:gone"]);
        assert_eq!(listing.settings.seen_order, ["codex:a|team"]);
        assert_eq!(listing.renamed["codex:directory:/a"], "codex:a|team");
    }

    #[test]
    fn reordering_keeps_the_place_of_an_account_that_is_not_found_now() {
        let mut settings = AccountSettings {
            display_order: [(Service::Claude, strings(&["claude:gone", "claude:a", "claude:b"]))].into(),
            seen_order: strings(&["codex:gone", "codex:a", "claude:a"]),
            ..AccountSettings::default()
        };
        settings.arrange(Service::Claude, strings(&["claude:b", "claude:a"]));
        assert_eq!(settings.display_order[&Service::Claude], ["claude:gone", "claude:b", "claude:a"]);
        settings.arrange(Service::Codex, strings(&["codex:b", "codex:a"]));
        assert_eq!(settings.display_order[&Service::Codex], ["codex:gone", "codex:b", "codex:a"]);
    }

    #[test]
    fn finds_one_account_or_says_which_ones_match() {
        let account = |id: &str, name: &str, email: &str| Account {
            id: id.into(),
            service: Service::Claude,
            name: name.into(),
            brief_name: None,
            owner: Owner { email: Some(email.into()), ..Owner::default() },
            logins: vec![],
        };
        let accounts = vec![account("1", "Work", "me@work.example"), account("2", "Work 2", "me@home.example")];
        assert_eq!(find("work", accounts.clone()).unwrap().id, "1");
        assert_eq!(find("ME@home.example", accounts.clone()).unwrap().id, "2");
        assert_eq!(find("home", accounts.clone()).unwrap().id, "2");
        assert!(find("me@", accounts.clone()).unwrap_err().contains("여러 계정"));
        assert!(find("nobody", accounts).unwrap_err().contains("Work 2 (2)"));
    }

    #[test]
    fn a_login_is_accepted_unless_it_is_known_to_be_the_wrong_account() {
        let account = |owner: Owner| Account {
            id: "a".into(),
            service: Service::Codex,
            name: "회사".into(),
            brief_name: None,
            owner,
            logins: vec![],
        };
        let (mine, other) = (owner("a", "team", Some("Team")), owner("b", "team", None));
        let again = |expected: &Owner, owners: &[&Owner]| {
            let owners = owners.iter().map(|owner| (*owner).clone()).collect();
            NewLogin { owners, expected: Some(account(expected.clone())), ..NewLogin::default() }.accept()
        };
        let home = owner("a", "home", Some("Home"));
        let retry = "브라우저에서 회사 계정으로 바꾼 뒤 다시 시도하세요.";
        assert_eq!(again(&mine, &[&home, &mine]), Acceptance::Owner(mine.clone()), "보던 조직을 이어 봄");
        assert_eq!(again(&Owner::default(), &[&mine]), Acceptance::Owner(mine.clone()), "주인을 모르던 계정");
        assert_eq!(again(&mine, &[&home]), Refusal(format!("다른 조직으로 로그인했습니다: Home. {retry}")));
        assert_eq!(again(&mine, &[&other]), Refusal(format!("다른 계정으로 로그인했습니다: b@example.com. {retry}")));
        assert_eq!(again(&mine, &[]), Refusal("로그인한 계정을 확인하지 못했습니다.".into()));

        let new = |problem: Option<Problem>| {
            let problems = problem.map(|problem| ("a".to_owned(), problem)).into_iter().collect();
            let shown = vec![account(mine.clone())];
            NewLogin { owners: vec![mine.clone()], expected: None, shown, problems }.accept()
        };
        let existing = "이미 있는 계정입니다: 회사. 브라우저에서 다른 계정으로 바꾼 뒤 다시 시도하세요.";
        assert_eq!(new(None), Refusal(existing.into()));
        assert_eq!(new(Some(Problem::Unavailable)), Refusal(existing.into()));
        assert_eq!(new(Some(Problem::LoginExpired)), Acceptance::Owner(mine.clone()), "로그인을 고침");
    }
}
