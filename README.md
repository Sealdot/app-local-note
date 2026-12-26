# Local Note

[简体中文](README.zh-CN.md) · English

**Local Note is an offline-first macOS menu bar work log. Capture daily tasks, check them off, and revisit past days.**

## Download and status

Download the [v0.3.0 macOS ZIP](https://github.com/Sealdot/app-local-note/releases/download/v0.3.0/LocalNote-macOS.zip). [Release notes and SHA-256 checksum](https://github.com/Sealdot/app-local-note/releases/tag/v0.3.0).

> **Early MVP · primarily Chinese UI · ad-hoc signed, not Apple notarized.** macOS may block the first launch. See [installation requirements and first launch](docs/installation.md#installation).

**Upgrading to [v0.3.0](docs/releases/v0.3.0.md)?** Existing notes and settings stay in place. Notion sync pauses on upgrade from older builds. Check the page in Settings and choose **启用同步** to resume.

## See a workday

<a href="docs/assets/readme/workday-light.png"><img src="docs/assets/readme/workday-light.png" alt="Local Note daily outline: a completed weekly-meeting task, numbered steps, and two remaining tasks; fictional sample data" width="440"></a>

*Native app view with fictional tasks. Click for full size. [Screenshot source](docs/readme-media.md).*

## Three ways it helps

- **Capture without leaving your work.** Open the menu bar popover and write in today's outline, including when offline.
- **Turn a task into steps.** Use checkboxes and numbered children; copy and paste outline rows with their hierarchy and completion state intact.
- **Return to what you did.** Pick a date from the month calendar to reopen its record. Day colors reflect completed checkbox counts, not a productivity score.

## First use

1. Open `LocalNote.app`. The first launch shows the outline. Use the checklist in the **macOS menu bar** to reopen it.
2. Choose **添加第一项** on an empty day or **+** to add `准备周会` (prepare the weekly meeting). Return adds another task. Tab makes it a subtask.
3. Check the task. When the footer shows **已保存在本机**, close and reopen the popover. Your work and its completion state should still be there.

Use **回到今天** to return from another date. The gear menu opens the data folder, copies the selected day as Markdown or exports it as a `.md` file. [Keyboard controls, calendar and appearance](docs/user-guide.md).

**Local data and privacy**

Records, sync snapshots and conflict backups are unencrypted under `~/Library/Application Support/LocalNote/`. Quit and copy this folder for a full backup. Appearance settings stay on this Mac. The app includes no analytics or telemetry client. [Security policy](SECURITY.md).

## Optional Notion sync

Notion sync is an **optional, experimental integration**. Try it on a dedicated test page and keep a separate backup of any content you care about. Enter your own page ID/URL and integration token in Settings; the token is stored in macOS Keychain, and enabling sync sends page content to Notion.

Use **仅保存设置** to store a configuration without connecting. Choose **启用同步** to start. Refresh or reopen the popover to fetch remote edits. On conflict, confirm which version to keep. The app first saves both versions of that day locally. Writes replace the page’s Markdown, so simultaneous edits elsewhere on the page can still be overwritten. [Setup and safeguards](docs/user-guide.md#optional-notion-sync).

Local Note is an independent open-source project, unaffiliated with Notion Labs, Inc.

## Development docs

Start with the [build and verification guide](docs/development.md) and [contribution rules](CONTRIBUTING.md). Use [Issues](https://github.com/Sealdot/app-local-note/issues) for reproducible bugs and feature discussion; report credential exposure or data-loss vulnerabilities through [SECURITY.md](SECURITY.md).

[Architecture](docs/architecture.md) · [Test plan](docs/test-plan.md) · [Historical performance measurements](docs/performance.md) · [Milestones and deferred work](docs/implementation-plan.md) · [MIT license](LICENSE)

Public OAuth, webhook updates, collaborative merging, attachments/rich inline content, and notarized distribution remain deferred, with no promised release date.
