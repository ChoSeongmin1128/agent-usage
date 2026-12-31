//! 서비스 회사의 상태 페이지에서 알릴 장애를 고른다.

use crate::host::{Host, HttpRequest};
use crate::json::{items, text, time};
use crate::reading::Service;
use serde::Serialize;
use serde_json::Value;
use std::collections::BTreeMap;

const TIMEOUT_SECONDS: f64 = 10.0;

/// 서비스 회사가 알린 장애
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Issue {
    pub summary: String,
    /// 회사가 어디까지 했는지. 장애 글 없이 구성 요소만 나쁘면 None이다.
    pub stage: Option<String>,
    /// 자세한 내용이 있는 페이지
    pub page: String,
}

/// 상태 페이지 전체에서 앱이 보여 주는 제품의 장애를 고르는 기준.
/// 낱말 단위로 맞춰 「not working」의 work나 「client」의 cli 같은 일부는 고르지 않는다.
struct Products {
    page: &'static str,
    components: &'static [&'static str],
    component_prefixes: &'static [&'static str],
    component_words: &'static [&'static str],
    title_words: &'static [&'static str],
}

const CLAUDE: Products = Products {
    page: "https://status.claude.com",
    components: &["claude.ai", "Claude Code"],
    component_prefixes: &["Claude API"],
    component_words: &[],
    title_words: &["claude.ai", "Claude Code", "Claude API"],
};

/// OpenAI 장애에는 구성 요소 정보가 비어 있는 일이 많아 제목으로도 고른다.
const CODEX: Products = Products {
    page: "https://status.openai.com",
    components: &["ChatGPT Work"],
    component_prefixes: &[],
    component_words: &["Codex"],
    title_words: &["Codex", "Work mode", "ChatGPT Work"],
};

/// 확인하지 못한 서비스는 뺀다. 장애가 없으면 None이다.
pub fn check(host: &dyn Host) -> BTreeMap<Service, Option<Issue>> {
    let ask = |products: &Products| {
        let url = format!("{}/api/v2/summary.json", products.page);
        let response = host.http(&HttpRequest { url, headers: vec![], timeout_seconds: TIMEOUT_SECONDS })?;
        let page = (200..300).contains(&response.status).then(|| serde_json::from_str(&response.body).ok())??;
        issue(&page, products)
    };
    std::thread::scope(|scope| {
        let services = [(Service::Claude, &CLAUDE), (Service::Codex, &CODEX)];
        let asked = services.map(|(service, products)| (service, scope.spawn(move || ask(products))));
        asked.into_iter().filter_map(|(service, asked)| Some((service, asked.join().ok()??))).collect()
    })
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum Severity {
    Normal,
    Minor,
    Major,
    Critical,
}

impl Severity {
    fn text(self) -> &'static str {
        match self {
            Self::Normal => text!("정상 운영 중", "Operational"),
            Self::Minor => text!("일부 성능 저하", "Degraded performance"),
            Self::Major => text!("서비스 장애", "Partial outage"),
            Self::Critical => text!("심각한 장애", "Major outage"),
        }
    }

    fn of_component(status: &str) -> Self {
        match status {
            "operational" => Self::Normal,
            "partial_outage" => Self::Major,
            "major_outage" => Self::Critical,
            // 처음 보는 값도 정상은 아니다.
            _ => Self::Minor,
        }
    }

    fn of_impact(impact: &str) -> Self {
        match impact {
            "minor" | "maintenance" => Self::Minor,
            "major" => Self::Major,
            "critical" => Self::Critical,
            _ => Self::Normal,
        }
    }
}

struct Incident {
    name: String,
    stage: Option<&'static str>,
    severity: Severity,
    is_ours: bool,
    updated_at: f64,
}

/// 상태 페이지로 읽을 수 없으면 None, 장애가 없으면 Some(None)이다.
fn issue(page: &Value, products: &Products) -> Option<Option<Issue>> {
    let indicator = page.pointer("/status/indicator")?.as_str()?;
    let incidents = incidents(page, products);
    let mut degraded: Vec<(String, Severity)> = Vec::new();
    for component in items(page, "components") {
        let severity = Severity::of_component(component["status"].as_str().unwrap_or_default());
        let Some(name) = text(component, "name").filter(|_| severity != Severity::Normal) else { continue };
        // 같은 이름이 두 번 오는 페이지가 있다(OpenAI의 Login).
        match degraded.iter_mut().find(|(known, _)| *known == name) {
            Some((_, known)) => *known = severity.max(*known),
            None => degraded.push((name, severity)),
        }
    }
    // 확인 단계인 장애의 영향으로 페이지보다 높이지 않는다. 페이지의 값을 모를 때만 가장 나쁜 것을 쓴다.
    let severity = match indicator {
        "none" => Severity::Normal,
        "minor" => Severity::Minor,
        "major" => Severity::Major,
        "critical" => Severity::Critical,
        _ => {
            let parts = degraded.iter().map(|(_, severity)| *severity).chain(incidents.iter().map(|one| one.severity));
            parts.max().unwrap_or(Severity::Normal)
        }
    };
    if severity == Severity::Normal && incidents.is_empty() && degraded.is_empty() {
        return Some(None);
    }
    let state = severity.max(Severity::Minor).text();
    let names: Vec<_> = degraded.iter().take(2).map(|(name, _)| name.as_str()).collect();
    let summary = match (incidents.first(), names.is_empty()) {
        (Some(incident), _) => incident.name.clone(),
        (None, false) => format!("{} {state}", names.join(", ")),
        (None, true) => state.into(),
    };
    let stage = incidents.first().and_then(|incident| incident.stage).map(str::to_owned);
    Some(Some(Issue { summary, stage, page: products.page.into() }))
}

/// 해결되지 않은 장애. 앱이 보여 주는 제품의 장애가 먼저고, 그다음은 최근에 고친 순서다.
fn incidents(page: &Value, products: &Products) -> Vec<Incident> {
    let mut incidents: Vec<_> = items(page, "incidents")
        .iter()
        // 해결된 장애가 남아 있어도 진행 중으로 세지 않는다.
        .filter(|incident| {
            !["resolved", "postmortem", "completed"].contains(&incident["status"].as_str().unwrap_or(""))
        })
        .filter_map(|incident| {
            let name = text(incident, "name")?;
            let updates = items(incident, "incident_updates");
            // 갱신에는 그때 바뀐 구성 요소만 오고, components가 빈 장애도 있어 둘을 함께 본다.
            let affected = updates.iter().flat_map(|update| items(update, "affected_components"));
            let components = items(incident, "components").iter().chain(affected).filter_map(|one| text(one, "name"));
            let latest = updates.iter().filter_map(|update| time(update, "display_at")).map(|time| time.0);
            Some(Incident {
                stage: match incident["status"].as_str() {
                    Some("investigating") => Some(text!("조사 중", "Investigating")),
                    Some("identified") => Some(text!("원인을 찾음", "Identified")),
                    Some("monitoring") => Some(text!("고친 뒤 지켜보는 중", "Monitoring")),
                    _ => None,
                },
                is_ours: products.include(&name, components),
                severity: Severity::of_impact(incident["impact"].as_str().unwrap_or_default()),
                updated_at: latest
                    .reduce(f64::max)
                    .or(time(incident, "updated_at").map(|time| time.0))
                    .unwrap_or(f64::NEG_INFINITY),
                name,
            })
        })
        .collect();
    incidents.sort_by(|first, second| {
        second.is_ours.cmp(&first.is_ours).then(second.updated_at.total_cmp(&first.updated_at))
    });
    incidents
}

impl Products {
    fn include(&self, title: &str, components: impl IntoIterator<Item = String>) -> bool {
        self.title_words.iter().any(|word| has_word(title, word))
            || components.into_iter().any(|name| {
                self.components.contains(&name.as_str())
                    || self.component_prefixes.iter().any(|prefix| name.starts_with(prefix))
                    || self.component_words.iter().any(|word| has_word(&name, word))
            })
    }
}

fn has_word(text: &str, word: &str) -> bool {
    let (text, word) = (text.to_lowercase(), word.to_lowercase());
    text.match_indices(&word).any(|(start, found)| {
        let is_letter = |character: Option<char>| character.is_some_and(char::is_alphanumeric);
        !is_letter(text[..start].chars().next_back()) && !is_letter(text[start + found.len()..].chars().next())
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn fixture(name: &str) -> Value {
        let path = format!("{}/../AgentUsageTests/Fixtures/StatusPage/{name}", env!("CARGO_MANIFEST_DIR"));
        serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
    }

    fn page(indicator: &str, components: &[(&str, &str)], incidents: Vec<Value>) -> Value {
        let components: Vec<_> =
            components.iter().map(|(name, status)| json!({"name": name, "status": status})).collect();
        json!({"status": {"indicator": indicator}, "components": components, "incidents": incidents})
    }

    fn incident(name: &str, components: &[&str], updated_at: &str) -> Value {
        let components: Vec<_> = components.iter().map(|name| json!({"name": name})).collect();
        json!({"name": name, "status": "investigating", "impact": "major", "updated_at": updated_at,
               "components": components, "incident_updates": null})
    }

    fn summary(page: &Value) -> Option<String> {
        issue(page, &CLAUDE).unwrap().map(|issue| issue.summary)
    }

    #[test]
    fn real_pages_name_their_incident() {
        let claude = issue(&fixture("claude-summary.json"), &CLAUDE).unwrap().unwrap();
        assert_eq!(claude.summary, "Elevated errors on platform.claude.com");
        assert_eq!(claude.page, "https://status.claude.com");
        let codex = issue(&fixture("openai-summary.json"), &CODEX).unwrap().unwrap();
        assert_eq!(codex.summary, "Delayed Costs data in the Compliance API");
    }

    /// 지난 장애를 모두 진행 중으로 바꿔 실제 제목과 구성 요소로 기준을 본다.
    #[test]
    fn incidents_of_our_products_come_first() {
        let active = |name: &str, products: &Products| {
            let mut page = fixture(name);
            for incident in page["incidents"].as_array_mut().unwrap() {
                incident["status"] = json!("investigating");
            }
            let found = incidents(&page, products);
            let ours = found.iter().take_while(|incident| incident.is_ours).count();
            assert!(found[ours..].iter().all(|incident| !incident.is_ours));
            for group in [&found[..ours], &found[ours..]] {
                assert!(group.is_sorted_by(|first, second| first.updated_at >= second.updated_at));
            }
            found.into_iter().map(|incident| (incident.is_ours, incident.name)).collect::<Vec<_>>()
        };
        let claude = active("claude-incidents.json", &CLAUDE);
        assert_eq!(claude.len(), 50);
        let others: Vec<_> = claude.iter().filter(|(is_ours, _)| !is_ours).map(|(_, name)| name.as_str()).collect();
        assert_eq!(
            others,
            [
                "Elevated errors on platform.claude.com",
                "Issue with spend limits",
                "Elevated errors loading usage data on platform.claude.com",
                "Issues with Google Play subscriptions",
                "Degraded functionality for Claude Cowork on Windows",
                "Delays in credit purchases",
                "Issues reaching status.claude.com",
            ]
        );
        let codex = active("openai-incidents.json", &CODEX);
        assert_eq!((codex.len(), codex.iter().filter(|(is_ours, _)| *is_ours).count()), (25, 7));
        assert_eq!(codex[0].1, "Some APAC users are seeing errors in ChatGPT Work, conversations, and GPTs.");
    }

    #[test]
    fn words_inside_other_words_do_not_count() {
        for title in ["Login not working", "Desktop client fails", "Errors in ChatGPT Workspace settings", "CLI tools"]
        {
            assert!(!CODEX.include(title, []), "{title}");
        }
        assert!(!CODEX.include("Errors", ["ChatGPT Workspace".into(), "CLI".into()]));
        assert!(CODEX.include("codex cli login errors", []));
        assert!(CODEX.include("Elevated WORK MODE errors", []));
        assert!(CODEX.include("Errors", ["Codex in ChatGPT Desktop".into()]));
        assert!(CLAUDE.include("Errors", ["Claude API (api.anthropic.com)".into()]));
        assert!(!CLAUDE.include("Errors", ["Claude Console (platform.claude.com)".into(), "Claude Cowork".into()]));
    }

    #[test]
    fn our_older_incident_is_told_before_a_newer_one_of_another_product() {
        let ours = incident("Claude Code errors", &[], "2026-10-11T01:00:00Z");
        let other = incident("Console is slow", &["Console"], "2026-10-11T03:00:00Z");
        assert_eq!(summary(&page("minor", &[], vec![other, ours])).as_deref(), Some("Claude Code errors"));
    }

    #[test]
    fn degraded_components_are_told_when_there_is_no_incident() {
        let components = [
            ("Login", "degraded_performance"),
            ("Images", "operational"),
            ("Login", "major_outage"),
            ("Codex", "partial_outage"),
            ("Batch", "under_maintenance"),
        ];
        assert_eq!(summary(&page("minor", &components, vec![])).as_deref(), Some("Login, Codex 일부 성능 저하"));
        assert_eq!(summary(&page("new", &components, vec![])).as_deref(), Some("Login, Codex 심각한 장애"));
        assert_eq!(summary(&page("none", &components[..1], vec![])).as_deref(), Some("Login 일부 성능 저하"));
        assert_eq!(summary(&page("major", &[], vec![])).as_deref(), Some("서비스 장애"));
    }

    #[test]
    fn an_incident_says_how_far_the_company_got() {
        let stage = |status: &str| {
            let mut one = incident("Errors", &[], "2026-10-11T00:00:00Z");
            one["status"] = json!(status);
            issue(&page("minor", &[], vec![one]), &CLAUDE).unwrap().unwrap().stage
        };
        assert_eq!(
            ["investigating", "identified", "new"].map(stage),
            [Some("조사 중".into()), Some("원인을 찾음".into()), None]
        );
        assert_eq!(issue(&page("major", &[], vec![]), &CLAUDE).unwrap().unwrap().stage, None);
    }

    #[test]
    fn a_finished_incident_is_not_an_issue() {
        let mut old = incident("Old outage", &[], "2026-10-11T00:00:00Z");
        old["status"] = json!("resolved");
        assert_eq!(summary(&page("none", &[], vec![old])), None);
        assert_eq!(issue(&json!({"status": {"indicator": "none"}}), &CLAUDE), Some(None));
        assert_eq!(issue(&json!({"error": "maintenance"}), &CLAUDE), None, "상태 페이지가 아님");
    }
}
