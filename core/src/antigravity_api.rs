use crate::account::Owner;
use crate::antigravity::{self, FIRST_VERSION_WITH_REPORT, ReportError};
use crate::fetch::{Context, Failure, Fetched};
use crate::host::Problem;
use crate::ledger::{AntigravityCheck, ReportSupport};
use std::time::Duration;

const VERSION_TIMEOUT: Duration = Duration::from_secs(10);
/// 보고는 보통 5초에서 8초 걸린다.
const REPORT_TIMEOUT: Duration = Duration::from_secs(28);
/// AGY가 우리보다 먼저 스스로 끝내게 둔다.
const PRINT_TIMEOUT: &str = "26s";

pub fn fetch(context: &Context) -> Result<Fetched, Failure> {
    let installation = context.host.antigravity_installation()?;
    let known = context.ledger.contents().antigravity.filter(|check| check.installation == installation);
    let support = match known {
        Some(check) => check.support,
        None => {
            let output = context.host.run_antigravity(&["--version".into()], VERSION_TIMEOUT);
            // 판을 모르면 사용량 명령을 모델에 보낼 수 있어 묻지 않는다. 다음에 다시 확인하도록 적지도 않는다.
            let version = output.ok().and_then(|output| antigravity::version(&output)).ok_or(Problem::Unavailable)?;
            let is_supported = version >= FIRST_VERSION_WITH_REPORT;
            let support = if is_supported { ReportSupport::Supported } else { ReportSupport::TooOld };
            remember(context, &installation, support)?;
            support
        }
    };
    match support {
        ReportSupport::Supported => {}
        ReportSupport::TooOld => return Err(Problem::UnsupportedVersion.into()),
        ReportSupport::ModelAnswered => return Err(Problem::ReportDisabled.into()),
    }

    let arguments = ["-p", "/usage", "--output-format", "json", "--print-timeout", PRINT_TIMEOUT].map(str::to_owned);
    let output = context.host.run_antigravity(&arguments, REPORT_TIMEOUT)?;
    let report = serde_json::from_str(&output).map_err(|_| Problem::Unavailable)?;
    match antigravity::usage(&report, (context.now)()) {
        Ok(reading) => Ok(Fetched { owner: Owner::default(), reading }),
        Err(ReportError::ModelAnswered) => {
            remember(context, &installation, ReportSupport::ModelAnswered)?;
            Err(Problem::ReportDisabled.into())
        }
        Err(ReportError::Failed) => Err(Problem::ReportFailed.into()),
        Err(ReportError::Unreadable) => Err(Problem::Unavailable.into()),
    }
}

fn remember(context: &Context, installation: &str, support: ReportSupport) -> Result<(), Failure> {
    let check = AntigravityCheck { installation: installation.to_owned(), support };
    Ok(context.ledger.update(|contents| contents.antigravity = Some(check))?)
}
