<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/banner-ko-dark.png">
    <img src="docs/images/banner-ko-light.png" alt="AgentUsage. 한도에 걸리기 전에 남은 양을 확인" width="100%">
  </picture>
</p>

<p align="center">Claude, Codex, Antigravity의 남은 사용량을 Mac 메뉴바와 Windows 작업 표시줄에서 봅니다.</p>

<p align="center">
  <a href="https://github.com/ChoSeongmin1128/agent-usage/releases/latest"><img src="https://img.shields.io/github/v/release/ChoSeongmin1128/agent-usage?label=release&color=1e7b34" alt="최신 버전"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-4b5563" alt="macOS 26 이상">
  <img src="https://img.shields.io/badge/Windows-11-4b5563" alt="Windows 11">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-4b5563" alt="MIT 라이선스"></a>
</p>

<p align="center"><a href="README.md">English</a> | 한국어</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/popover-styles-ko-dark.gif">
    <img src="docs/images/popover-styles-ko-light.gif" alt="메뉴바의 숫자를 누르면 열리는 팝오버의 네 가지 모양" width="720">
  </picture>
</p>

## 설치

> 아직 출시 전입니다. 아래 설치 방법은 1.0.0이 나온 뒤에 쓸 수 있습니다.

**Mac** (Apple Silicon, macOS 26 이상)

```bash
brew install --cask choseongmin1128/tap/agent-usage
```

[최신 버전](https://github.com/ChoSeongmin1128/agent-usage/releases/latest)의 DMG를 열어 앱을 응용 프로그램 폴더로 옮겨도 됩니다. 어느 쪽이든 앱이 스스로 업데이트합니다.

**Windows 11** (64비트 Intel 또는 AMD)

[Microsoft Store](https://apps.microsoft.com/detail/9MZ69PCD9XT5)에서 받습니다.

## 기능

- 계정이 하나든 여럿이든 5시간과 주간 한도를 한꺼번에 보여 줍니다.
- 이 컴퓨터의 Claude Code, Codex, Antigravity CLI 로그인을 자동으로 찾습니다. 다른 계정은 앱에서 추가합니다.
- 메뉴바는 숫자, 배터리, 링 가운데, 팝오버는 네 가지 모양 가운데 고릅니다. Windows에서는 팝오버를 작은 창으로 떼어 화면에 띄워 둘 수 있습니다.
- 남은 양이 줄거나 한도가 초기화되면 알리고, Claude와 OpenAI의 장애 소식도 보여 줍니다.
- 터미널의 Claude Code나 Codex가 쓰는 로그인을 다른 계정으로 바꿉니다.
- 스크립트와 AI 에이전트가 `agentusage` 명령을 쓸 수 있습니다.
- 한국어와 영어를 지원하고 시스템 언어를 따릅니다.

막대의 세로 선은 한도 기간이 얼마나 지났는지 보여 줍니다. 막대가 선보다 짧으면 기간이 지나는 것보다 빨리 쓰고 있다는 뜻입니다.

## 계정

| 서비스 | 추가할 수 있는 로그인 |
|---|---|
| Claude | Claude Code로 새로 로그인, claude.ai 로그인, `CLAUDE_CONFIG_DIR` 폴더 |
| Codex | 새로 로그인, `CODEX_HOME` 폴더 |
| Antigravity | Antigravity CLI(`agy` 1.1.11 이상)에 로그인한 계정 |

Codex나 Antigravity CLI가 없으면 로그인할 때 공식 설치 프로그램으로 설치합니다.

## 터미널

```bash
agentusage                          # 보이는 계정의 사용량
agentusage refresh --service codex  # 지금 다시 조회
agentusage status --json            # 스크립트와 에이전트용
agentusage use work@example.com     # 메뉴바나 작업 표시줄에 보일 계정
agentusage set menu-bar.shape ring  # 설정 바꾸기
```

앱을 켜지 않아도 됩니다. 앱과 마지막 값과 재요청 제한을 함께 쓰므로 자주 불러도 서버에 더 묻지 않습니다. 계정 지우기, 터미널 로그인 바꾸기, 모두 지우기는 앱에서 확인을 받은 뒤에 합니다. 나머지 명령은 `agentusage --help`에 있습니다.

## 개인정보

사용량은 각 서비스나 공식 CLI에 직접 묻고 다른 곳으로 보내지 않습니다. 자세한 내용은 [개인정보 처리방침](PRIVACY.ko.md)과 [사용량을 읽는 방법](docs/usage-sources.ko.md)에 있습니다.

## ClaudeUsage에서 옮기기

AgentUsage는 ClaudeUsage를 잇는 새 앱입니다. 계정 화면의 「ClaudeUsage에서 가져오기」로 설정, 계정 이름, 웹 로그인을 가져온 뒤 ClaudeUsage를 종료하세요. Intel Mac이나 macOS 14, 15에서는 [ClaudeUsage](https://github.com/ChoSeongmin1128/claude-usage) 2.12.3을 계속 씁니다.

## 개발

Xcode 27과 [Rust](https://rustup.rs)가 필요하고, Windows 앱에는 .NET 10 SDK도 필요합니다. `core/`는 두 앱과 명령줄이 함께 쓰는 Rust 라이브러리입니다.

```bash
xcodebuild -project AgentUsage.xcodeproj -scheme AgentUsage -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
cargo test --manifest-path core/Cargo.toml
dotnet build windows/AgentUsage.slnx   # Windows에서
```

화면의 글은 한국어와 영어를 나란히 적습니다. Windows와 `core/`는 소스에, Mac은 `AgentUsage/Localizable.xcstrings`에 있습니다. 번역을 고치는 PR을 환영합니다.

## 라이선스

[MIT License](LICENSE)입니다. 함께 넣은 구성 요소와 서비스 로고의 권리는 [Third-party notices](THIRD_PARTY_NOTICES.md)를 보세요. Anthropic, OpenAI, Google과 관계없는 독립 프로젝트입니다.
