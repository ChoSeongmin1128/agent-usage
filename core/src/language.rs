//! 화면과 명령에 쓰는 언어. 앱이 시스템의 언어를 알려 주고, 두 언어의 글은 쓰는 자리에 나란히 적는다.

use serde::Deserialize;
use std::sync::atomic::{AtomicBool, Ordering};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
pub enum Language {
    #[serde(rename = "ko")]
    Korean,
    #[serde(rename = "en")]
    English,
}

static IS_ENGLISH: AtomicBool = AtomicBool::new(false);

impl Language {
    pub fn current() -> Self {
        if IS_ENGLISH.load(Ordering::Relaxed) { Self::English } else { Self::Korean }
    }

    /// 다른 함수를 부르기 전에 한 번 정한다.
    pub fn choose(self) {
        IS_ENGLISH.store(self == Self::English, Ordering::Relaxed);
    }
}

/// 상수에 담아 두는 글
#[derive(Clone, Copy, Debug)]
pub struct Words {
    pub korean: &'static str,
    pub english: &'static str,
}

impl Words {
    pub const fn new(korean: &'static str, english: &'static str) -> Self {
        Self { korean, english }
    }

    /// 언어가 달라도 같은 글
    pub const fn same(text: &'static str) -> Self {
        Self::new(text, text)
    }

    pub fn text(self) -> &'static str {
        match Language::current() {
            Language::Korean => self.korean,
            Language::English => self.english,
        }
    }
}

/// 한국어와 영어로 적은 글 하나
macro_rules! text {
    ($korean:expr, $english:expr $(,)?) => {
        $crate::language::Words::new($korean, $english).text()
    };
}

/// 값을 끼워 넣는 글. 두 언어가 같은 값을 받는다.
macro_rules! message {
    ($korean:literal, $english:literal $(, $value:expr)* $(,)?) => {
        match $crate::language::Language::current() {
            $crate::language::Language::Korean => format!($korean $(, $value)*),
            $crate::language::Language::English => format!($english $(, $value)*),
        }
    };
}
