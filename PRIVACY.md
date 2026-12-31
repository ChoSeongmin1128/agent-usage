English | [한국어](PRIVACY.ko.md)

# AgentUsage Privacy Policy

Effective: December 31, 2026

AgentUsage is a macOS and Windows app that shows the remaining usage of your Claude, Codex, and Antigravity accounts. The developer collects no information through this app, and the app has no feature that sends information to the developer.

## What the app reads on your computer

- The email, organization name, and login token of accounts signed in to the official CLIs (Claude Code, Codex, and Antigravity CLI)
- The claude.ai web login you connect in the app

They're used only to check usage and tell accounts apart.

## What the app stores on your computer

- App settings, the last usage it read, and the email and organization name of your accounts
- Logins you add in the app. claude.ai web logins are kept in your keychain on a Mac, and encrypted for your user account on Windows. CLI logins are saved by each CLI in the app's folder.
- A log for finding problems. It leaves out emails, tokens, and folder names, and is never sent anywhere.

## What the app sends

- To check usage, it makes requests with your login to the service itself (Anthropic, OpenAI, or Google) or its official CLI, and to no one else.
- To check for incidents, it reads the status pages of Anthropic and OpenAI without any account information.
- If you sign in and the Codex or Antigravity CLI isn't installed, it downloads and runs that company's official installer.
- On a Mac, it checks GitHub for new versions and downloads them.
- If you install from the Microsoft Store, Microsoft may give the developer install counts and crash statistics.

## Deleting your data

**Erase All** in the app's settings deletes the settings, history, and logins saved by the app. CLI logins outside the app's folder and browser logins aren't deleted.

Changes to this policy are posted on this page.
