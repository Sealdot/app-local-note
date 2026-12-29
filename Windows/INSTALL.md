# Local Note · Windows 11 x64 · 0.4.0-preview.1

这是未签名的离线预览版。首次试用可用 `LocalNote.exe --data-dir "<独立目录的绝对路径>"` 指定空目录。每次启动或再次唤起都要使用相同参数。直接双击 EXE 会使用默认记录目录。请先备份，避免新旧程序同时访问同一目录。

## 安装和使用

1. 选用 win-x64 自包含 ZIP，无需安装 .NET。文件名以 `-framework.zip` 结尾的小包需要 Microsoft .NET 10 Desktop Runtime x64。
2. 用 PowerShell 的 `Get-FileHash -Algorithm SHA256 -LiteralPath '下载的文件名.zip'` 对照同名 `.sha256`。这是未签名的预览版，Windows 可能显示安全警告。请仅运行已核验来源和哈希的文件。
3. 将 ZIP 完整解压到一个新文件夹，双击 `LocalNote.exe`。首次运行只显示通知区域图标，可能收在任务栏的隐藏图标菜单中。单击图标或再次启动打开大纲。Esc、失去焦点或右上角关闭会收起窗口，右键托盘图标可打开今天或退出。
4. 点击「写下第一项」或「添加一项」开始输入。单击日历按钮按月回看，格内显示完成数和非空待办总数。箭头切换日或月。点日期标题回到今天。

| 操作 | 快捷键 |
| --- | --- |
| 行中拆分，行尾在子树后添加同级项 | Enter |
| 增加、减少缩进 | Tab、Shift+Tab |
| 新顶层待办，切换完成，切换删除线 | Ctrl+N、Ctrl+Enter、Ctrl+Shift+S |
| 跨行选取、全选行 | Shift+↑/↓、Shift+单击、鼠标拖选、Ctrl+Shift+A |
| 剪切、复制、粘贴 | Ctrl+X、Ctrl+C、Ctrl+V |
| 删除选区，撤销，重做 | Backspace 或 Delete、Ctrl+Z、Ctrl+Y 或 Ctrl+Shift+Z |
| 搜索、手动折叠或展开、整组上下移动 | Ctrl+F、Ctrl+.、Alt+↑/↓ |

右键文字可改为待办、编号、项目符号或正文。空待办按 Tab 变为编号子项，也可以输入 `1.` 后接空格。空编号按 Backspace 退一级。修改子项完成或划线状态后，全部后代都已勾选或划线时父待办自动完成。单独勾选父项不会改写子项。

## 用好「更多」菜单

点标题栏右侧的「…」打开「更多」。在「外观」里，可选系统原生、纸张、石墨或午夜主题，选择跟随系统、浅色或深色，并单独设置 6 种强调色之一。外观偏好留在当前数据目录。

**搜索记录**　用 Ctrl+F 输入关键词。默认查今天及前 89 天，选择「全部日期」可查看更早记录和未来安排。同一行只显示一次，按 ↓ 或 ↑ 选取结果，按回车定位原行。折叠的内容会展开，光标停在行尾。Esc 先清空查询，再退出。编辑后点「返回搜索记录」。遇到读取失败或身份变化，请先核对日期，刷新再定位。

**周回顾与周报**　从选中日进入周一至周日的回顾。翻周不切换原日。勾选「选入周报」只影响周稿，筛选「已选」可核对范围。「待跟进」按本周同一来源最近一条待办判断，未来安排只在「全部」中浏览，可明确选入周报，稿中会标注「安排」。同组共用的父标题只列一次。可去掉「带父标题」，再点「整理周报」。Markdown 和纯文本各自保留改动。重新整理会在确认后替换两份草稿。复制前请检查当前文本和可能包含的私密标题。周报在本次会话中暂存，退出前请复制留存。

**快速记录**　右键托盘选择「快速记录」，或从「更多」设置全局快捷键。默认不注册，清除即停用。选择待办、正文、项目符号或编号。多行会合成一行，请核对预览。回车写入本机今天，跨午夜需再次确认。Esc 或失焦暂存到本次会话，再次唤起可继续。「取消」清空草稿。保存失败时可选中文字复制，排除问题后重试。

**从历史日续做**　默认在过去 14 天内查找最近有内容的一天，可指定更早的日期再点「读取」。历史日右键一条未完成待办可预选该行。选中要续做的任务，按需展开说明并逐条选入，可在预览前改写。未选的父项只带文字标题。核对后确认追加到今天。已关联的同一来源在今天只追加一次。来源缺少稳定标识或关联断开时，需明确允许独立复制，此时不能自动去重。普通粘贴也不会建立续做关联。

**折叠与移动**　父项和下级待办全部勾选、非待办子项都已划线且没有空白行时，右键父行或按 Ctrl+. 可折叠。方向键跳过隐藏行。跨选或删除遇到隐藏行会先展开，请核对后重试。Alt+↑/↓ 只在同一父项内交换整组。选中了部分文字或多行时不能移动。折叠不会写入日文件。

## 导出一天的大纲

1. 用箭头切日，或打开月历点选日期。核对日期，点「更多 → 导出当天为 Markdown」。也可选择「复制当天 Markdown」。
2. 选择保存位置。建议文件名为 `年-月-日.md`，例如 `2026-12-25.md`。可以改名，请保留 `.md` 后缀。已有文件需确认覆盖。取消后保留原文件。
3. 文件包含所选日期的整份大纲，即使只选中了几行。保留待办勾选、缩进、编号、项目符号、删除线和行内换行。导出不会改变选区或剪贴板。空日期和无法读取的日期不可导出。

若出现「保存失败，编辑已保留」，点「更多 → 导出草稿为 Markdown」，把当前内容另存到可写的位置。导出成功后仍需排查保存问题并点「重试保存」。请先保留外部修改的文件。保存成功前不能切日或正常退出。

Markdown 文件是未加密的文本副本，只含大纲内容。请选择合适的保存位置。要保留记录编号、时间等信息，请按下节备份原始数据。

## 数据和备份

从「更多 → 批量导出、备份与恢复」选择操作。请先处理未保存编辑，操作进行时暂停其他写入。

1. **批量导出**　默认显示所选日所在周，可选本周、上周、全部日期，也可手选起止日期。点「预览导出范围」核对数量和未保存草稿，保存后再导出。新建文件夹内按日生成 Markdown，跳过缺失和无正文的日期。请核对失败、跳过及取消后未处理的数量。
2. **备份全部日文件**　选择存放位置，保留生成目录内的 `manifest.json` 和整个 `days`。这是未加密的可携带备份，包含有效空日、时间和来源信息。快捷键、草稿和本机安全副本不在其中。不要使用未完成的 `.partial` 目录。
3. **选择备份并预演**　选择完整备份目录。核对本机与备份内容。默认只补入缺失日期。差异或损坏日期需逐个选「替换为备份」，确认前再次核对日期。Markdown 不能用作恢复输入。仅本机有的日期将保留。
4. **恢复后**　请检查安全副本路径。成功恢复会清空原有撤销和选择，周稿保留供核对。若中途退出，应用会在下次启动时尝试回滚。遇到阻断请保留提示中的安全副本和恢复记录，解决权限、空间或外部修改问题后点击「重试回滚」。

Windows 版只在本机保存。没有 Notion、网络同步、遥测或开机启动。数据未加密。完全退出后，备份整个 `%LOCALAPPDATA%\LocalNote\days` 文件夹。升级前先退出、备份，再将新包解压到新目录。若返回老版本，请先另存新版日文件，老版本可能不保留续做关联。

按本机日期保存 `yyyy-MM-dd.json`，时间字段为 ISO 8601。输入后约 260 毫秒自动保存，收起、切日和正常退出前也会保存。突然断电可能丢失最后一次成功写入之后的输入。已有文件成功替换时保留一份 `.json.bak`。读取失败会保护原文件。保存失败时先导出草稿或复制未保存内容，再检查磁盘、权限或外部修改。请勿让其他程序同时写入同一天。

如需恢复，退出后先复制整个目录，再在副本中保留损坏文件、确认备份内容，复制对应的 `.json.bak` 并将复制件命名为原日期的 `.json`。可用 `LocalNote.exe --data-dir "<独立目录的绝对路径>"` 在单独目录试读，日文件放在其 `days` 子目录中。迁移 Mac 文件也只复制日文件到空目录，勿覆盖同日内容。没有双向合并。

## English

This unsigned preview is a Simplified Chinese, offline Windows 11 x64 tray app. Check the ZIP against its SHA-256 companion. Extract the entire archive to a new folder and run **LocalNote.exe**. The standard build includes .NET. The smaller framework-dependent build requires the x64 .NET 10 Desktop Runtime. Click the notification icon or launch again to open the journal. Right-click the tray icon to quit.

Click **添加一项** to add a task, Enter for a peer or split, Tab / Shift+Tab for nesting, Ctrl+Z / Ctrl+Y for history. Right-click a row for types and strikethrough. Use the calendar for daily counts. Only nonblank checkboxes count. Child edits update checkbox ancestors.

Select a day, then click **更多 → 导出当天为 Markdown** to save the full outline as UTF-8 Markdown. The suggested name is `yyyy-MM-dd.md`. If local saving fails, use **导出草稿为 Markdown** to rescue the current draft. The original save still needs a successful **重试保存** before navigation or normal exit. The file contains plain text and leaves out JSON metadata. For an isolated trial, use the same `--data-dir` absolute path on every launch.

Open **…** (更多) for weekly review and reports, search (Ctrl+F), selective carry-over, quick capture and its optional shortcut. Ctrl+. folds completed groups. Alt+Up/Down moves a branch between siblings. **批量导出、备份与恢复** exports ranges and verifies portable raw-day backups. Preview adds missing days by default. Check every replacement before confirming. Keep the local safety folder and retry any blocked rollback before editing. Save temporary reports and capture drafts before quitting.

Quit and back up **%LOCALAPPDATA%\LocalNote\days** before replacing files. Each local date uses an unencrypted JSON file and up to one previous revision (.bak). The Windows preview has no sync or telemetry. Select **外观** for four themes, six accents and light, dark or system modes. Markdown and plain-text report drafts keep edits separately until you quit. Copy individual Mac day files into an empty test profile for compatibility checks. No automatic merge or migration.
