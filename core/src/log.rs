//! 문제를 찾을 때 보는 로그. 짧은 로그는 늘 남기고, 자세한 로그는 켠 동안만 남긴다.
//! 메일, 토큰, 폴더는 적지 않고 계정은 짧은 번호로 적는다. 모두 합쳐 10MB를 넘지 않는다.

use crate::account::Account;
use crate::files::{patiently, private_folder, replace};
use crate::time::UnixTime;
use chrono::{Local, TimeZone};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::{PoisonError, RwLock};

const FILES: usize = 5;
const FILE_LIMIT: u64 = 2 * 1024 * 1024;
/// 에이전트가 켜고 잊어도 저절로 꺼진다.
pub const DEFAULT_DURATION: f64 = 2.0 * 3_600.0;
pub const LONGEST_DURATION: f64 = 24.0 * 3_600.0;

/// 앱이나 명령이 쓰는 폴더. 정하지 않으면(시험) 적지 않는다.
static DIRECTORY: RwLock<Option<PathBuf>> = RwLock::new(None);

pub fn write_to(directory: &Path) {
    let folder = directory.join("log");
    if DIRECTORY.read().unwrap_or_else(PoisonError::into_inner).as_ref() != Some(&folder) {
        *DIRECTORY.write().unwrap_or_else(PoisonError::into_inner) = Some(folder);
    }
}

fn current() -> Option<Log> {
    DIRECTORY.read().unwrap_or_else(PoisonError::into_inner).clone().map(|folder| Log { folder })
}

/// 늘 남긴다. `kind`는 조회, 로그인처럼 무슨 일인지다.
pub fn note(kind: &str, text: &str) {
    if let Some(log) = current() {
        log.add(kind, text, "", UnixTime::now());
    }
}

/// 되풀이된 줄을 가릴 때 보지 않을 `aside`(걸린 시간)를 뒤에 붙인다.
pub fn note_with(kind: &str, text: &str, aside: &str) {
    if let Some(log) = current() {
        log.add(kind, text, aside, UnixTime::now());
    }
}

/// 자세한 로그를 켠 동안만 남긴다.
pub fn detail(kind: &str, text: impl FnOnce() -> String) {
    if let Some(log) = current()
        && log.detailed_until(UnixTime::now()).is_some()
    {
        log.add(kind, &text(), "", UnixTime::now());
    }
}

/// 계정을 가리되 같은 계정인지는 알 수 있는 번호
pub fn number(account: &Account) -> String {
    let digest = Sha256::digest(account.id.as_bytes());
    message!("{} 계정 {:02x}{:02x}", "{} account {:02x}{:02x}", account.service.key(), digest[0], digest[1])
}

pub struct Log {
    folder: PathBuf,
}

/// 마지막 줄과 그 줄이 이어진 횟수
#[derive(Default, Serialize, Deserialize)]
struct Last {
    text: String,
    repeats: u32,
    at: f64,
}

impl Log {
    pub fn of(directory: &Path) -> Self {
        Self { folder: directory.join("log") }
    }

    fn file(&self, index: usize) -> PathBuf {
        self.folder.join(if index == 0 { "agentusage.log".into() } else { format!("agentusage.{index}.log") })
    }

    /// 자세한 로그가 꺼질 시각. 꺼져 있으면 None이다.
    pub fn detailed_until(&self, now: UnixTime) -> Option<UnixTime> {
        let text = fs::read_to_string(self.folder.join("detailed-until")).ok()?;
        let until = UnixTime(text.trim().parse().ok()?);
        // 시계가 뒤로 가도 정한 것보다 오래 켜 두지 않는다.
        (until > now && until.since(now) <= LONGEST_DURATION).then_some(until)
    }

    /// None이면 끈다.
    pub fn set_detailed(&self, seconds: Option<f64>, now: UnixTime) -> std::io::Result<()> {
        private_folder(&self.folder)?;
        let until = seconds.map_or(0.0, |seconds| now.plus(seconds.clamp(60.0, LONGEST_DURATION)).0);
        replace(&self.folder.join("detailed-until"), until.to_string().as_bytes())
    }

    /// 로그를 쓰지 못해도 하던 일은 이어 간다.
    fn add(&self, kind: &str, text: &str, aside: &str, now: UnixTime) {
        _ = self.try_add(&format!("{kind}  {}", redacted(text)), aside, now);
    }

    fn try_add(&self, text: &str, aside: &str, now: UnixTime) -> std::io::Result<()> {
        private_folder(&self.folder)?;
        let mut options = OpenOptions::new();
        options.create(true).truncate(false).read(true).write(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        // 앱과 명령이 함께 쓰므로 차례로 쓴다.
        let mut state = options.open(self.folder.join("last"))?;
        state.lock()?;
        let result = self.append(&mut state, text, aside, now);
        _ = state.unlock();
        result
    }

    fn append(&self, state: &mut File, text: &str, aside: &str, now: UnixTime) -> std::io::Result<()> {
        let mut stored = String::new();
        _ = state.read_to_string(&mut stored);
        let last: Last = serde_json::from_str(&stored).unwrap_or_default();
        let is_same = last.text == text;
        let next = Last { text: text.into(), repeats: if is_same { last.repeats + 1 } else { 0 }, at: now.0 };
        if !is_same {
            let mut lines = repeats(&last).unwrap_or_default();
            lines += &format!("{} {text}{}{aside}\n", clock(now), if aside.is_empty() { "" } else { "  " });
            let current = self.file(0);
            if fs::metadata(&current).is_ok_and(|file| file.len() + lines.len() as u64 > FILE_LIMIT) {
                self.rotate()?;
            }
            let mut options = OpenOptions::new();
            options.create(true).append(true);
            #[cfg(unix)]
            std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
            options.open(current)?.write_all(lines.as_bytes())?;
        }
        state.set_len(0)?;
        state.seek(SeekFrom::Start(0))?;
        state.write_all(serde_json::to_string(&next)?.as_bytes())
    }

    /// 가장 오래된 파일을 버리고 하나씩 뒤로 민다.
    fn rotate(&self) -> std::io::Result<()> {
        _ = patiently(|| fs::remove_file(self.file(FILES - 1)));
        for index in (0..FILES - 1).rev() {
            if self.file(index).exists() {
                patiently(|| fs::rename(self.file(index), self.file(index + 1)))?;
            }
        }
        Ok(())
    }

    /// 마지막 `count`줄. 오래된 것이 먼저다.
    pub fn lines(&self, count: usize) -> Vec<String> {
        let state = fs::read_to_string(self.folder.join("last")).unwrap_or_default();
        let last: Last = serde_json::from_str(&state).unwrap_or_default();
        let mut lines: Vec<String> = repeats(&last).iter().map(|line| line.trim_end().to_owned()).collect();
        for index in 0..FILES {
            let Ok(data) = fs::read(self.file(index)) else { break };
            let text = String::from_utf8_lossy(&data);
            lines.splice(0..0, text.lines().map(str::to_owned));
            if lines.len() >= count {
                break;
            }
        }
        lines.split_off(lines.len().saturating_sub(count))
    }
}

fn repeats(last: &Last) -> Option<String> {
    (last.repeats > 0).then(|| {
        message!(
            "{} 앞의 줄이 {}번 더 있었음\n",
            "{} previous line repeated {} more times\n",
            clock(UnixTime(last.at)),
            last.repeats
        )
    })
}

fn clock(time: UnixTime) -> String {
    let local = Local.timestamp_opt(time.0 as i64, 0).single().unwrap_or_default();
    local.format("%Y-%m-%d %H:%M:%S").to_string()
}

/// 실수로 들어온 메일, 폴더, 키를 가린다.
fn redacted(text: &str) -> String {
    let mask = |word: &str| {
        let is_edge = |character: char| "\"'()[]{}<>,;:".contains(character);
        let bare = word.trim_matches(is_edge);
        let drive = bare.as_bytes().get(1..3).is_some_and(|rest| rest == b":\\" || rest == b":/");
        let is_key = bare.len() >= 24 && bare.chars().all(|one| one.is_ascii_alphanumeric() || "-_.=+/%".contains(one));
        let mark = if bare.contains('@') {
            text!("<메일>", "<email>")
        } else if bare.starts_with(['/', '~', '\\']) && bare.len() > 1 || drive || bare.starts_with("file:") {
            text!("<폴더>", "<folder>")
        } else if is_key || bare.starts_with("sk-") {
            text!("<키>", "<key>")
        } else {
            return word.to_owned();
        };
        word.replace(bare, mark)
    };
    let lines = text.split(['\n', '\r']).map(|line| line.split(' ').map(mask).collect::<Vec<_>>().join(" "));
    let text = lines.filter(|line| !line.is_empty()).collect::<Vec<_>>().join(" / ");
    text.chars().take(500).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: UnixTime = UnixTime(1_790_000_000.0);

    fn log() -> (tempfile::TempDir, Log) {
        let folder = tempfile::tempdir().unwrap();
        let log = Log::of(folder.path());
        (folder, log)
    }

    fn texts(log: &Log, count: usize) -> Vec<String> {
        log.lines(count).iter().map(|line| line[20..].to_owned()).collect()
    }

    #[test]
    fn a_repeated_line_is_counted_instead_of_written_again() {
        let (_folder, log) = log();
        for (text, aside) in [("성공", "812ms"), ("실패", "3ms"), ("실패", "9ms"), ("실패", "4ms")] {
            log.add("조회", text, aside, NOW);
        }
        assert_eq!(texts(&log, 9), ["조회  성공  812ms", "조회  실패  3ms", "앞의 줄이 2번 더 있었음"]);
        log.add("앱", "끝남", "", NOW);
        assert_eq!(texts(&log, 9)[2..], ["앞의 줄이 2번 더 있었음", "앱  끝남"]);
        assert_eq!(texts(&log, 1), ["앱  끝남"]);
        assert_eq!(fs::read_to_string(log.file(0)).unwrap().lines().count(), 4);
    }

    #[test]
    fn old_files_are_thrown_away() {
        let (_folder, log) = log();
        private_folder(&log.folder).unwrap();
        let full = vec![b'x'; FILE_LIMIT as usize - 10];
        for turn in 0..7 {
            fs::write(log.file(0), &full).unwrap();
            log.add("앱", &format!("{turn}번째"), "", NOW);
        }
        let size: u64 = fs::read_dir(&log.folder).unwrap().map(|file| file.unwrap().metadata().unwrap().len()).sum();
        assert!(size <= FILES as u64 * FILE_LIMIT, "{size}");
        assert!(log.file(FILES - 1).exists() && !log.file(FILES).exists());
        assert_eq!(texts(&log, 1), ["앱  6번째"]);
    }

    #[test]
    fn the_detailed_log_turns_itself_off() {
        let (_folder, log) = log();
        assert_eq!(log.detailed_until(NOW), None);
        log.set_detailed(Some(DEFAULT_DURATION), NOW).unwrap();
        assert_eq!(log.detailed_until(NOW), Some(NOW.plus(7_200.0)));
        assert_eq!(log.detailed_until(NOW.plus(7_201.0)), None);
        log.set_detailed(Some(1e9), NOW).unwrap();
        assert_eq!(log.detailed_until(NOW), Some(NOW.plus(LONGEST_DURATION)), "하루를 넘기지 않음");
        assert_eq!(log.detailed_until(NOW.plus(-3_600.0)), None, "시계가 뒤로 가면 끔");
        log.set_detailed(None, NOW).unwrap();
        assert_eq!(log.detailed_until(NOW), None);
    }

    #[test]
    fn private_words_are_hidden() {
        for (text, expected) in [
            ("me@example.com 만료", "<메일> 만료"),
            ("옮기지 못함: /Users/me/.claude-work", "옮기지 못함: <폴더>"),
            (r#"없음 "C:\Users\me\x""#, r#"없음 "<폴더>""#),
            ("키 sk-ant-1 버림", "키 <키> 버림"),
            ("조직 01234567-89ab-cdef-0123-456789abcdef 429", "조직 <키> 429"),
            ("claude 계정 a81f 5시간 68 주간 43", "claude 계정 a81f 5시간 68 주간 43"),
            ("한 줄\n두 줄", "한 줄 / 두 줄"),
        ] {
            assert_eq!(redacted(text), expected);
        }
        assert_eq!(redacted(&"가 ".repeat(9_999)).chars().count(), 500);
    }
}
