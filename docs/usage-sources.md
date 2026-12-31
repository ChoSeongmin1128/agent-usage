English | [한국어](usage-sources.ko.md)

# How usage is read

The app and the `agentusage` command share the same code (`core/`) and the same record. The record is in `~/Library/Application Support/AgentUsage/usage` on a Mac and in the app's data folder on Windows. It holds account identifiers, the last usage, when it was checked, and when it may be checked again. It never holds tokens or cookies.

## When it checks

- The app checks every 2 minutes while you're using a service or when 10% or less is left, and up to every 30 minutes when you aren't. Claude Code logins allow few requests, so they aren't checked automatically more than once every 5 minutes. When a limit resets, it's checked right after.
- `agentusage status` reuses a value read within 2 minutes, and `refresh` doesn't check the same account twice within 10 seconds.
- When a server asks to wait, both the app and the command do. If it doesn't say how long, they wait 2 minutes, or 15 minutes for Claude Code logins. If the record can't be written, nothing is checked.
- When a check fails, the last value stays with its time and the reason. A value that couldn't be read is never shown as 0% or 100%, and a limit whose period has ended is hidden until it's read again. Failed accounts are retried after 2 minutes, then less and less often.

## Keeping accounts apart

Accounts are told apart by the account and organization (workspace for Codex) identifiers from the server. Logins that only share an email aren't merged. If the login changes during a check, or the response is for another account, the response is dropped.

## Signing in

Signing in in the app runs the official CLI (`claude auth login`, the Codex app-server, or `agy login`) and opens its link in your browser. The CLI saves the login, and the app doesn't receive the token. New accounts sign in to a folder of their own, so your current login doesn't change. Signing in again to an existing CLI login replaces that login.

## Claude

- On a Mac, Claude Code logins are read with the tool Claude Code itself uses (`/usr/bin/security`). Usage comes from Anthropic's usage API. The app doesn't renew expired tokens; it runs Claude Code once, without calling a model, so that it renews its own.
- Web logins use claude.ai's usage API. Only the Claude session cookie is taken from a browser.
  - Chrome, Brave, Edge, Whale, Vivaldi, Chromium, Aside, and the Claude app: macOS asks for keychain access the first time.
  - Firefox: nothing is asked.
  - Safari: needs Full Disk Access. If you'd rather not allow it, sign in in the app.
- Reset credits are checked separately, at most once an hour for each Claude Code login. The app only shows them and never uses them.

## Codex

- `auth.json` is only read. When a token needs renewing, that's left to the app-server in the official Codex CLI. The app writes this file only when you switch the terminal login.
- Reset credits come with the usage response.

## Antigravity

- Each check runs the official CLI's usage report once (`agy -p /usage --output-format json`). It doesn't call a model or use up your limits.
- The program is run only after checking that Google signed it, and only processes started by the app are ended. Your own `agy` sessions and the Antigravity app aren't touched.
- If the CLI was installed with Homebrew, the installed program is run directly instead of its shell script.
- Versions before 1.1.11 send this request to a model, so they aren't run.
- The report has no account information, so it's taken as the account currently signed in to the CLI.

## Switching the terminal login

The login Claude Code or Codex uses by default trades places with a login in another folder. Before switching, the app confirms the owners of both logins with the server and keeps the original values in the keychain on a Mac, or in a file only your user account can open on Windows. If it's interrupted, the next launch compares the actual logins and either undoes or finishes the switch. Only the account information in `.claude.json` changes. MCP server logins saved alongside stay in their folder. A login changed by another program in the meantime is never overwritten; if the switch can't be undone, the app tells you and asks whether to delete the record.
