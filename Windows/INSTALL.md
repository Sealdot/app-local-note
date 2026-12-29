# Local Note · Windows 11 x64 · 0.1.0-preview.1.local.1

此包为本机试用构建，未签名。GitHub 上的 0.1.0-preview.1 不含文件导出。试用时可用 `LocalNote.exe --data-dir "<独立目录的绝对路径>"` 指定空目录。每次启动或再次唤起都要使用相同参数。直接双击 EXE 会使用默认记录目录。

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

右键文字可改为待办、编号、项目符号或正文。空待办按 Tab 变为编号子项，也可以输入 `1.` 后接空格。空编号按 Backspace 退一级。修改子项完成或划线状态后，全部后代都已勾选或划线时父待办自动完成。单独勾选父项不会改写子项。

## 导出一天的大纲

1. 用箭头切日，或打开月历点选日期。核对顶栏日期，点击「导出」。
2. 选择保存位置。建议文件名为 `年-月-日.md`，例如 `2026-12-25.md`。可以改名，请保留 `.md` 后缀。已有文件需确认覆盖。取消后保留原文件。
3. 文件包含所选日期的整份大纲，即使只选中了几行。保留待办勾选、缩进、编号、项目符号、删除线和行内换行。导出不会改变选区或剪贴板。空日期和无法读取的日期不可导出。

若出现「保存失败，编辑已保留」，点击顶栏的「导出草稿」，把当前内容另存到可写的位置。导出成功后仍需排查保存问题并点「重试保存」。请先保留外部修改的文件。保存成功前不能切日或正常退出。

Markdown 文件是未加密的文本副本，只含大纲内容。请选择合适的保存位置。要保留记录编号、时间等信息，请按下节备份原始数据。

## 数据和备份

Windows 版只在本机保存。没有 Notion、同步、遥测、开机启动或 Mac 外观设置。数据未加密。完全退出后，备份整个 `%LOCALAPPDATA%\LocalNote\days` 文件夹。升级前先备份并退出，再将新包解压到新目录。

按本机日期保存 `yyyy-MM-dd.json`，时间字段为 ISO 8601。输入后约 260 毫秒自动保存，收起、切日和正常退出前也会保存。突然断电可能丢失最后一次成功写入之后的输入。已有文件成功替换时保留一份 `.json.bak`。读取失败会保护原文件。保存失败时先导出草稿或复制未保存内容，再检查磁盘、权限或外部修改。请勿让其他程序同时写入同一天。

如需恢复，退出后先复制整个目录，再在副本中保留损坏文件、确认备份内容，复制对应的 `.json.bak` 并将复制件命名为原日期的 `.json`。可用 `LocalNote.exe --data-dir "<独立目录的绝对路径>"` 在单独目录试读，日文件放在其 `days` 子目录中。迁移 Mac 文件也只复制日文件到空目录，勿覆盖同日内容。没有双向合并。

## English

This unsigned preview is a Simplified Chinese, offline Windows 11 x64 tray app. Check the ZIP against its SHA-256 companion. Extract the entire archive to a new folder and run **LocalNote.exe**. The standard build includes .NET. The smaller framework-dependent build requires the x64 .NET 10 Desktop Runtime. Click the notification icon or launch again to open the journal. Right-click the tray icon to quit.

Click **添加一项** to add a task, Enter for a peer or split, Tab / Shift+Tab for nesting, Ctrl+Z / Ctrl+Y for history. Right-click a row for types and strikethrough. Use the calendar for daily counts. Only nonblank checkboxes count. Child edits update checkbox ancestors.

Select a day, then click **导出** to save the full outline as UTF-8 Markdown. The suggested name is `yyyy-MM-dd.md`. If local saving fails, use **导出草稿** to rescue the current draft. The original save still needs a successful **重试保存** before navigation or normal exit. The file contains plain text and leaves out JSON metadata. For an isolated trial, use the same `--data-dir` absolute path on every launch.

Quit and back up **%LOCALAPPDATA%\LocalNote\days** before replacing files. Each local date uses an unencrypted JSON file and up to one previous revision (.bak). The Windows preview does not implement Notion, sync or Mac appearance settings. Copy individual Mac day files into an empty test profile for compatibility checks. No automatic merge or migration.
