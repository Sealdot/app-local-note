# Using Local Note

The app labels are primarily Chinese. This guide uses the same workday as the
README: prepare a weekly meeting, follow up on feedback, and write a reflection.
The README screenshot contains fictional demonstration data, not real work records.

For download requirements and opening the app for the first time, see
[Installation](installation.md#installation) / [安装](installation.md#安装).

## 使用说明

以下说明适用于 v0.3.0。[v0.4.0 开发版新增功能与升级说明](v0.4.0/guide.zh-CN.md)。

- 首次主动打开会展开清单。关闭后点菜单栏里的清单图标即可再次打开。应用运行时也可以在访达中再次双击。登录项、服务和带 `--background` 的启动保持安静。
- 点“添加第一项”，回车新增同级，Tab 缩进，Shift-Tab 减少层级。用左右箭头切日，点“回到今天”返回。同一天重开会保留回看的日期，隔天重开会在保存成功后返回今天。正在编辑时不会自动跳日。
- 初次使用显示“本机模式”，成功写入后显示“已保存在本机”。打开齿轮，选择“在访达中显示数据文件夹”“复制当天为 Markdown”或“导出当天为 .md 文件…”。导出只含选中日期的大纲。完整备份请正常退出后复制整个 LocalNote 文件夹。
- 若记录无法读取，应用暂停该日的编辑和同步。保留原件，从备份恢复后点“重新读取”。写入失败时先复制或导出草稿，检查磁盘空间和权限，再点“重试保存”。未保存的草稿会阻止切换日期和正常退出。
- 从旧备份恢复前，先点“停用同步”，另存 Notion 页面当前内容。核对两边的记录后再启用同步，避免把旧备份当成新修改覆盖远端。
- 在齿轮 → “Notion 同步 · 实验功能”中填写专用测试页面和 Token。“仅保存设置”不会启用同步。旧版保存的配置显示“同步已暂停”，需主动点击“启用同步”。修改已启用的目标后，点“应用并同步”才会使用新值。点“停用同步”可停止后续请求，已发送的写入无法撤回。
- 远端缺失当天小节时，应用会先提示冲突，保留已有的本地内容。打开时发现本地文件缺失，会尝试从已启用的同步页面恢复当天记录。若在恢复前先写入了新内容，双方内容不同时会要求选择保留哪一版。主动清空并保存的日期仍按正常编辑处理。
- 远端写入会替换整页 Markdown。若有冲突，核对日期、保留方向和覆盖提示，可取消或确认。确认时先在 `backups/conflicts/` 下保存双方当天的副本。备份失败将停止覆盖。这些副本没有加密，只有选择冲突处理时才会生成，不能代替常规备份。

## Getting started

The first interactive launch opens the popover. Login, service and
`--background` launches stay quiet. Use **回到今天** to leave a past day.
Reopening on a new day returns to today after a successful save. An unreadable
day stays protected until you repair the file and retry. A failed save keeps
the draft in memory and prevents switching days or quitting normally.

Before restoring an older backup, choose **停用同步** and keep a separate
copy of the current Notion page. Compare both versions before re-enabling
sync. Otherwise an older copy of the same file may overwrite newer content
on Notion.

Settings now starts with the data folder, Markdown copy and .md export for
the selected day. Notion settings are separate. **仅保存设置** stores credentials
locally. Use **启用同步** to start syncing, including after upgrading from a
build that stored credentials without explicit consent. **停用同步** stops
future requests. Already dispatched writes cannot be recalled. A missing remote
section cannot silently erase local notes. A missing local file can be recovered
from the enabled page. An intentionally emptied day still syncs as an edit. On conflict,
confirm which version to keep. The app saves both day versions locally under
`backups/conflicts/` before replacing either one. These copies are unencrypted.

## Capture and complete

Open `LocalNote.app`. Use the menu bar checklist to reopen the outline.
Choose **添加第一项** or **+** and enter `准备周会`. Return adds a peer at the end
of a row or splits the text at the caret. Click the checkbox when complete.
Changes save automatically. Closing the popover keeps the day’s notes.

To break down the task, press Return at the end of a top-level checkbox, then
Tab on the empty row. It becomes a numbered child. Add `整理上周进展`, press
Return, and add `列出本周优先事项`. Shift-Tab moves back out of the hierarchy.
For the remaining tasks, add `跟进反馈` and `写下今天的复盘` as top-level rows.

## Review the day

Use the header's arrows for adjacent days, or the calendar button for a month
overview. Selecting a date returns to its outline; the header's date button
returns to today. Calendar colors reflect **absolute completed checkbox
counts**, including nested checkboxes. Numbered notes do not count as to-dos.
It is not a completion percentage or a measure of work quality.

## Keyboard and row controls

- Up / Down: move between items. Long text wraps and grows while editing.
- Return: split at the caret, or add a peer after the current subtree at line end.
- Tab / Shift-Tab: indent / outdent. Type `1. ` at the start of an empty row to
  create a numbered row. Return continues the sequence.
- Numbered depth-one children use `1.`, `2.`; depth-two children use `a.`, `b.`.
- Backspace on an empty alphabetic child returns to the next parent-level
  number; on an empty numbered child it returns to a parent-level checkbox.
- Shift-Up / Shift-Down / Shift-click: select consecutive rows. Drag to select
  part or all of multiple lines.
- Command-C / Command-V: copy / paste; app-to-app outline copies retain row
  types, nesting, completion, and strikethrough. Plain text from other apps
  depends on the supported Markdown/list syntax.
- Command-Shift-S: toggle strikethrough for the active or selected items.
- Backspace: normal text editing; an empty row is removed and focus moves back.
- Command-Z / Command-Shift-Z: undo / redo text and structure changes.
- Right-click: completion, hierarchy, row type, strikethrough, and delete.

## Appearance

Open the gear button → **外观**. Choose **跟随系统 / 浅色 / 深色** (System /
Light / Dark), then System Native, Paper, Graphite, or Midnight and one of six
accent colors. **恢复默认** resets the appearance. These choices apply
immediately, persist locally, and are not sent to Notion.

## Optional Notion sync

This is an implemented, experimental integration. The local workday above does
not need it. Start with a dedicated test page and keep an independent backup.

1. Use your own Notion integration token and grant it access only to a dedicated
   test page. Keep a separate backup of any page you care about.
2. Open the gear menu and choose **Notion 同步 · 实验功能**. Enter a page ID
   or URL and the token. **仅保存设置** saves without connecting. Choose
   **启用同步** to start or **应用并同步** to change the active target.
3. Local Note reads the page and updates the selected day's date section. Other
   page content is retained by the day-section replacement logic, but the API
   write replaces the full page Markdown. Concurrent edits outside the selected
   day between read and write are not protected by a transactional merge.

The token is stored in Keychain. Day records and base-Markdown sync snapshots
are unencrypted local JSON; page IDs and appearance preferences use local
preferences. Enabling sync transmits page content to Notion.

Opening the popover, manual refresh, a debounced local edit, and network
restoration can trigger sync. There is no background polling: a change made
in Notion while the popover is open needs refresh or reopening. Requests have
a 15-second timeout; network/service errors remain visible.

When both sides changed, choose **保留 Notion** to replace the local day or
**保留本地** to replace that remote day. Check the date and direction before
confirming. Backup failure or a truncated remote response stops replacement.
There is no automatic merge or full-fidelity attachment round trip. See the
[architecture](architecture.md) and [security policy](../SECURITY.md).

## Local files and backup

`~/Library/Application Support/LocalNote/days/YYYY-MM-DD.json` stores each day;
`LocalNote/sync/` under the same Application Support folder stores sync
snapshots. The `backups/conflicts/` subfolder holds only confirmed conflict
copies. Quit the app before copying this folder for backup. There is no
built-in backup/restore UI or app-level encryption. Do not commit these files
or private screenshots to the repository.
