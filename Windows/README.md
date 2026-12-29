# Local Note for Windows

[安装和使用 / Installation](INSTALL.md) · [验证范围 / Verification](ACCEPTANCE.md)

**0.4.0-preview.1** targets Windows 11 x64. The tray host uses Windows Forms NotifyIcon and the 440 × 560 DIP editor uses WPF. The UI is Simplified Chinese. This Windows build works entirely offline, without Notion, sync, account credentials or telemetry. The Mac version has its own build and distribution.

## Work with more than one day

- Open **更多** for review, search, quick capture, carry-over, Markdown, backup and restore. Right-click the calendar button for review or search. The tray also offers capture, review and search.
- **Ctrl+F** searches literal text in the last 90 local dates including today. All dates also includes future entries. The query runs on demand, has no disk index, and discards stale results. Use the arrow keys and Enter to reveal a match without selecting its text. A temporary return button takes you back to results.
- **周回顾与周报** shows Monday through Sunday. Select report entries separately from checking off tasks. Review the editable report before copying it. Turning off parent titles can keep private context out of a shared report.
- **从历史日续做** previews the selected unfinished tasks before appending to today. Stable references are deduplicated by their root. Legacy rows and disconnected references require explicit independent copying.
- **快速记录** appends one row to today. An optional global shortcut uses RegisterHotKey only after configuration. No global keyboard hook or polling is installed. A date change requires a second, distinct confirmation.
- Use **Ctrl+.** to fold an eligible completed group and **Alt+Up/Down** to move a whole branch among siblings. Folding is transient. Markdown includes every hidden descendant.
- **批量导出、备份与恢复** exports an inclusive Markdown date range, makes verified portable v1 backups, and previews restores with per-day replacement choices. Recovery runs before profile access. A blocked rollback keeps writes disabled until a successful retry.

**外观** offers four themes, six accents and system, light or dark mode. Markdown and plain-text report drafts preserve manual edits separately for the session.

## Export one day

Choose a day on the calendar or with the arrows. **更多 → 导出当天为 Markdown** saves the entire selected outline, including pending edits. **导出草稿为 Markdown** remains available after a save failure. Empty and unreadable days have no export, and the calendar hides the action. See [使用说明](INSTALL.md#导出一天的大纲).

As in [Mac v0.3.0](https://github.com/Sealdot/app-local-note/tree/v0.3.0/Sources), the suggested file name is `yyyy-MM-dd.md`. The body is exactly `Markdown.Encode` in UTF-8 without a BOM, date heading or extra trailing newline. Row separators are LF. Embedded line breaks, tabs, spaces, escapes, checkbox states and strike markers keep the existing codec's representation. Copying an outline selection still uses CRLF and a structured in-memory format.

The editor captures the current document before opening its owned save dialog. The panel stays open through deactivation, pausing any pending save timer until the dialog closes. Export writes a temporary sibling file, flushes it and renames it into place. It never calls the day store or clears a failed save. The save dialog requests overwrite confirmation. Keep the JSON directory for full backups.

## Reproduce the Windows build

From the repository root, use PowerShell 7.4+ on Windows x64 with **.NET SDK 10.0.405**. The SDK is pinned under Windows only. The self-contained runtime packs are 10.0.16. No external test framework or application package is required. Use a fresh output path for each run.

```powershell
# Release build and native tests
pwsh -NoProfile -File ./Windows/build.ps1

# Both archives, clean extraction, manifest comparison and native tests
pwsh -NoProfile -File ./Windows/build.ps1 -Package -AlsoFrameworkDependent
```

By default each run creates a unique folder under `Windows/artifacts`. Use `-Output` for a new absolute destination. For an offline build pass `-OfflineFeed` with an absolute path containing the 10.0.16 win-x64 runtime nupkgs for Microsoft.NETCore.App, Microsoft.WindowsDesktop.App and Microsoft.AspNetCore.App. The SDK and PowerShell must be installed separately. Framework-dependent testing uses the SDK's desktop runtime.

The script builds with one MSBuild node and shared compilation disabled. It packages the 32–256 px PNGs already present in the original ICNS file as an ICO. It publishes the Release project for win-x64, without trimming or a single-file bootstrapper. Keep the whole extracted folder. Only distribute the ZIP, its SHA-256 and the file inventory. Test data and native window captures are separate from the ZIP.

The file inventory is UTF-8 without BOM, LF including a final newline. Each line holds lowercase SHA-256 of file bytes, two spaces, decimal byte count, two spaces and the relative path with forward slashes. The order is .NET ordinal by relative path. Hash the inventory as raw bytes. ZIP entries follow the same order and have a fixed date (2000-01-01). Use the same SDK, PowerShell and compression runtime when comparing ZIP bytes across hosts. Review the individual file hashes separately.

## Implementation

- `Core` contains the immutable row snapshots, selection and history logic, calendar, Markdown and file store. UUID, hierarchy, manual strike, ISO timestamps and unknown JSON fields survive a load/save. Dates are local keys, edited timestamps are UTC. A malformed or mismatched document stays protected. A changed byte sequence since opening blocks replacement. Keep a separate backup and avoid concurrent external writers.
- `Desktop` owns the WPF panel, IME and clipboard events, calendar, tray and per-profile activation. There is no automatic migration. The optional `--data-dir` argument requires an absolute path and uses its `days` subfolder.
- `Tests` includes nine artificial Swift-generated documents and an expected-results file. The launcher creates a private Win32 desktop and checks its name before opening any controls. It does not switch the active desktop. A Windows session that permits private desktops and UI Automation is required. The release check opens only its own child application processes with synthetic profiles.
- `Tests/Fixtures/ArchiveV1` includes an additional seven Swift day files with the original portable manifest. Preserve the file bytes. `Day.Decode(byte[], DateOnly)`, `Day.Json` and `Day.Check` keep date keys, UUIDs, lineage and unknown JSON fields compatible. Generated legacy row IDs are marked as inferred. Merely viewing a day never writes it.
- Use the optional `timings` input or `$env:LOCALNOTE_TIMINGS = "1"` with packaging for WPF control timings. It uses 90 synthetic days of 40 rows, three warm-ups and 30 samples per action on the private desktop. Search includes debounce, review displays 280 rows, and capture starts at the app command. It measures dispatcher completion without exercising a real global shortcut or physical display.
- Set `$env:LOCALNOTE_IDLE_CHECK = "1"` in a temporary PowerShell session or enable the Windows workflow’s optional `idle` input for an additional 600-second test of the self-contained package. It opens the current day in a profile with 90 synthetic days of 40 rows each, samples process I/O and CPU, monitors profile changes and adds four assertions. Standard tests leave it disabled.

## 中文构建说明

在 Windows 11 x64 上安装 .NET SDK 10.0.405 和 PowerShell 7.4 或更新版。从仓库根目录执行上面的命令。第一条编译并执行原生测试，第二条顺序生成自包含 ZIP 和依赖 .NET 10 桌面运行时的小包，并重新解压验证。输出目录必须是新目录。可用 `-OfflineFeed` 指向三个 10.0.16 运行时包所在的离线目录。

构建会复用仓库中 Mac 图标的 PNG 图层，不修改 Mac 文件。脚本生成 ZIP、同名校验文件与逐文件清单。逐文件清单按正斜杠相对路径进行 Ordinal 排序，每行依次为小写 SHA-256、十进制字节数和路径，字段之间为两个空格。文件编码为 UTF-8 无 BOM，使用 LF 换行并保留末尾换行。验收截图和测试数据不进安装包。
