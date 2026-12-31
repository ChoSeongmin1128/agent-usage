<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/banner-en-dark.png">
    <img src="docs/images/banner-en-light.png" alt="AgentUsage. Know what’s left before you hit the limit." width="100%">
  </picture>
</p>

<p align="center">See how much of your Claude, Codex, and Antigravity limits is left, right in the Mac menu bar or the Windows taskbar.</p>

<p align="center">
  <a href="https://github.com/ChoSeongmin1128/agent-usage/releases/latest"><img src="https://img.shields.io/github/v/release/ChoSeongmin1128/agent-usage?label=release&color=1e7b34" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-4b5563" alt="macOS 26 or later">
  <img src="https://img.shields.io/badge/Windows-11-4b5563" alt="Windows 11">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-4b5563" alt="MIT license"></a>
</p>

<p align="center">English | <a href="README.ko.md">한국어</a></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/popover-styles-en-dark.gif">
    <img src="docs/images/popover-styles-en-light.gif" alt="Clicking the numbers in the menu bar opens the popover, shown in its four styles" width="720">
  </picture>
</p>

## Install

> AgentUsage isn’t released yet. The links below will work once version 1.0.0 is out.

**Mac** (Apple Silicon, macOS 26 or later)

```bash
brew install --cask choseongmin1128/tap/agent-usage
```

Or open the DMG from the [latest release](https://github.com/ChoSeongmin1128/agent-usage/releases/latest) and move AgentUsage to Applications. Either way, the app updates itself.

**Windows 11** (64-bit Intel or AMD)

Get it from the [Microsoft Store](https://apps.microsoft.com/detail/9MZ69PCD9XT5).

## Features

- Shows the 5-hour and weekly limits of one account or many at once.
- Finds the Claude Code, Codex, and Antigravity CLI logins already on your computer. You can add more accounts in the app.
- Lets you choose the look: a number, battery, or ring in the menu bar, and four popover styles. On Windows, you can keep the popover on screen as a small window.
- Alerts you when a limit runs low or resets, and shows incidents reported by Claude and OpenAI.
- Switches the login that Claude Code or Codex uses in the terminal.
- Gives scripts and AI agents the `agentusage` command.
- Available in English and Korean. The app follows your system language.

The line across each bar shows how much of the period has passed. If the bar ends before the line, you're using it up faster than the period is passing.

## Accounts

| Service | Logins you can add |
|---|---|
| Claude | A new Claude Code login, your claude.ai login, or a `CLAUDE_CONFIG_DIR` folder |
| Codex | A new login or a `CODEX_HOME` folder |
| Antigravity | The account signed in to Antigravity CLI (`agy` 1.1.11 or later) |

If the Codex or Antigravity CLI isn't installed, the app installs it with the official installer when you sign in.

## Command line

```bash
agentusage                          # usage of the shown accounts
agentusage refresh --service codex  # check now
agentusage status --json            # for scripts and agents
agentusage use work@example.com     # account shown in the menu bar or taskbar
agentusage set menu-bar.shape ring  # change a setting
```

It works even when the app is closed, and shares its last values and rate limits with the app, so calling it often doesn't send more requests. Removing an account, switching the terminal login, and erasing everything need your confirmation in the app. See `agentusage --help` for everything else.

## Privacy

The app asks each service or its official CLI directly and sends your data nowhere else. Details are in the [privacy policy](PRIVACY.md) and [how usage is read](docs/usage-sources.md).

## Moving from ClaudeUsage

AgentUsage replaces ClaudeUsage. Choose **Import from ClaudeUsage** in Accounts to bring over your settings, account names, and web logins, then quit ClaudeUsage. On an Intel Mac or macOS 14 or 15, keep using [ClaudeUsage](https://github.com/ChoSeongmin1128/claude-usage) 2.12.3.

## Development

You need Xcode 27 and [Rust](https://rustup.rs). The Windows app also needs the .NET 10 SDK. `core/` is the Rust library shared by both apps and the command line.

```bash
xcodebuild -project AgentUsage.xcodeproj -scheme AgentUsage -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
cargo test --manifest-path core/Cargo.toml
dotnet build windows/AgentUsage.slnx   # on Windows
```

Every text is written in Korean and English side by side: in the source for Windows and `core/`, and in `AgentUsage/Localizable.xcstrings` for the Mac. Corrections are welcome.

## License

[MIT](LICENSE). See [third-party notices](THIRD_PARTY_NOTICES.md) for bundled components and service logos. AgentUsage is an independent project, not affiliated with Anthropic, OpenAI, or Google.
