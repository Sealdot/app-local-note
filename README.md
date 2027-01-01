# Local Note

[简体中文](README.zh-CN.md) · English

**Local Note is an offline-first daily work log for the macOS menu bar and Windows 11 system tray. Capture tasks, check them off and revisit past days.**

## Download and status

### Windows 11 x64 · 0.4.0-preview.1

[Download the self-contained ZIP](https://github.com/Sealdot/app-local-note/releases/download/windows-v0.4.0-preview.1/LocalNote-Windows-0.4.0-preview.1-win-x64.zip) (recommended, includes .NET) · [Smaller ZIP](https://github.com/Sealdot/app-local-note/releases/download/windows-v0.4.0-preview.1/LocalNote-Windows-0.4.0-preview.1-win-x64-framework.zip) (requires .NET 10 Desktop Runtime x64) · [Release notes and SHA-256](https://github.com/Sealdot/app-local-note/releases/tag/windows-v0.4.0-preview.1)

Windows runs entirely offline. Use quick capture, search across days, draft weekly reports, carry selected tasks forward, organize long outlines, export Markdown and restore backups. Notion sync is available on macOS only. This Simplified Chinese preview is unsigned. Verify the checksum before launch. Windows may show a security warning. [Installation](Windows/INSTALL.md#english) · [Build](Windows/README.md) · [Test coverage](Windows/ACCEPTANCE.md#english-summary)

### macOS · v0.4.0 candidate (build 5, source only)

[Build this branch](docs/development.md#build-and-run) to try weekly review, cross-day search (⌘F), selective carry-forward, optional global quick capture, outline folding and reordering, Markdown range export and restorable backups. Quick capture starts without a shortcut. See the [usage guide](docs/v0.4.0/guide.zh-CN.md) and [offline backup examples](docs/v0.4.0/backup.zh-CN.md) in Chinese.

The Mac release remains v0.3.0. VoiceOver announcements for search results and focus after closing the menu bar popover still need verification. Back up your data before testing. Saving changes in an older build can discard carry-forward links.

### macOS · v0.3.0

Download the [v0.3.0 macOS ZIP](https://github.com/Sealdot/app-local-note/releases/download/v0.3.0/LocalNote-macOS.zip). [Release notes and SHA-256 checksum](https://github.com/Sealdot/app-local-note/releases/tag/v0.3.0).

> **Early MVP · primarily Chinese UI · ad-hoc signed, not Apple notarized.** macOS may block the first launch. See [installation requirements and first launch](docs/installation.md#installation).

**Upgrading to [v0.3.0](docs/releases/v0.3.0.md)?** Existing notes and settings stay in place. Notion sync pauses on upgrade from older builds. Check the page in Settings and choose **启用同步** to resume.

## See a workday

<a href="docs/assets/readme/workday-light.png"><img src="docs/assets/readme/workday-light.png" alt="Local Note daily outline: a completed weekly-meeting task, numbered steps, and two remaining tasks; fictional sample data" width="47%"></a>
<a href="docs/assets/readme/windows-outline.png"><img src="docs/assets/readme/windows-outline.png" alt="Windows daily outline with nested book club tasks and one of four checkboxes completed" width="49%"></a>

*macOS on the left and Windows on the right. Both native views use fictional tasks. Click to enlarge. [Windows calendar](docs/assets/readme/windows-calendar.png) · [Screenshot sources](docs/readme-media.md)*

## Three ways it helps

- **Capture without leaving your work.** Open today’s outline from the menu bar or system tray and write offline.
- **Turn a task into steps.** Use checkboxes and numbered children. Copy and paste rows with their hierarchy and completion state intact.
- **Return to what you did.** Pick a date from the month calendar to reopen its record. Day colors reflect completed checkbox counts, not a productivity score.

## First use on Windows

Extract the entire Windows ZIP, launch `LocalNote.exe`, then click its notification icon or launch again. Click **写下第一项** and type. Enter adds or splits a row. Right-click for row types. Press **Ctrl+F** to search across days. Open **…** (更多) to review a week and select rows for a report without changing their completion state.

Before upgrading, quit from the tray, back up `%LOCALAPPDATA%\LocalNote\days` (unencrypted) and extract the new ZIP into a fresh folder. Check the report draft before sharing. Full-day exports and backups can include private notes.

## First use on macOS

1. Open `LocalNote.app`. The first launch shows the outline. Use the checklist in the **macOS menu bar** to reopen it.
2. Choose **添加第一项** on an empty day or **+** to add `准备周会` (prepare the weekly meeting). Return adds another task. Tab makes it a subtask.
3. Check the task. When the footer shows **已保存在本机**, close and reopen the popover. Your work and its completion state should still be there.

Use **回到今天** to return from another date. The gear menu opens the data folder, copies the selected day as Markdown or exports it as a `.md` file. [Keyboard controls, calendar and appearance](docs/user-guide.md).

**Local data and privacy**

Records, sync snapshots and conflict backups are unencrypted under `~/Library/Application Support/LocalNote/`. Quit and copy this folder for a full backup. Appearance settings stay on this Mac. The app includes no analytics or telemetry client. [Security policy](SECURITY.md).

## Optional Notion sync on macOS

Notion sync is an **optional, experimental integration**. Try it on a dedicated test page and keep a separate backup of any content you care about. Enter your own page ID/URL and integration token in Settings; the token is stored in macOS Keychain, and enabling sync sends page content to Notion.

Use **仅保存设置** to store a configuration without connecting. Choose **启用同步** to start. Refresh or reopen the popover to fetch remote edits. On conflict, confirm which version to keep. The app first saves both versions of that day locally. Writes replace the page’s Markdown, so simultaneous edits elsewhere on the page can still be overwritten. [Setup and safeguards](docs/user-guide.md#optional-notion-sync).

Local Note is an independent open-source project, unaffiliated with Notion Labs, Inc.

## macOS development docs

Start with the [build and verification guide](docs/development.md) and [contribution rules](CONTRIBUTING.md). Use [Issues](https://github.com/Sealdot/app-local-note/issues) for reproducible bugs and feature discussion; report credential exposure or data-loss vulnerabilities through [SECURITY.md](SECURITY.md).

[Architecture](docs/architecture.md) · [Test plan](docs/test-plan.md) · [Historical performance measurements](docs/performance.md) · [Milestones and deferred work](docs/implementation-plan.md) · [MIT license](LICENSE)

Public OAuth, webhook updates, collaborative merging, attachments/rich inline content, and notarized distribution remain deferred, with no promised release date.
