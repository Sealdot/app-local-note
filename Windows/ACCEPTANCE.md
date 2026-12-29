# Windows engineering verification · 0.1.0-preview.1.local.1

[Build commands](README.md) · [Installation and shortcuts](INSTALL.md)

## 本机结果

Windows 11 x64（10.0.26300），PowerShell 7.6.9，.NET SDK 10.0.405，运行时 10.0.16。离线、单节点 Release 构建。核心、文件及私有桌面 WPF 回归通过 **191 项断言**，其中含 132 项核心和文件断言。此本机试用版未做 Authenticode 签名。

自包含 ZIP（274 个文件）和依赖桌面运行时的小包（7 个文件）分别解压，逐一核对大小和 SHA-256。两包各通过 **211 项断言**，包含上述 191 项和 20 项解压运行检查。

| 范围 | 已验证 |
| --- | --- |
| 兼容性 | Swift 核心生成的 9 份虚构日文件和预期结果。逐个对比完整 JSON 结构、字段、时间、UUID、顺序、Markdown 和计数。2026-12-25 勾选「确认场地」后父项联动，完成数从 1/4 变为 3/4，再次勾选回到 1/4。 |
| Markdown 文件 | 8 个非空样本逐字节匹配预期。另测中文和空格路径、组合字符、表情、混合换行、空行、尾随空格、多层编号、项目符号和转义。文件为无 BOM 的 UTF-8。覆盖已存在的副本、目标被占用、无效 Unicode、误选 JSON、备份或数据流均有回归。 |
| 导出入口 | WPF 从月历选日后点击「导出」，核对日期文件名和覆盖确认选项。对部分选区导出整天内容，比对勾选联动后的预期值。核对选区、撤销重做和内存复制的 CRLF。月历隐藏入口，空白日期和读取失败时禁用，输入法组词中不导出。 |
| 草稿 | 用私有桌面上的模态窗口模拟失焦，等待超过自动保存间隔。核对导出时不会收起、切日或提前写入，随后恢复原本的自动保存。模拟外部改写和保存失败，覆盖取消、错误路径和成功导出，确认冲突原件和备份未动。仍阻止切日与正常退出，恢复测试文件后可重试保存。 |
| 编辑 | 拆行、子树后插入、子树缩进、编号层级、退格、删除线、跨行部分端点删除、保留未选后代、继续输入、撤销重做、结构化数据及尾随换行。 |
| 日历 | 周一开始的 42 格网格、跨月和闰年、六档完成色阶、非空复选框计数、前后日、今天、切月和选日。 |
| 文件 | 中文和空格路径、备份和替换、日期错配、损坏、重复 ID、未知字段、外部改写、失败阻止切日、损坏日期不能编辑且可查看其他日期。 |
| 原生界面 | 在独立 Win32 桌面创建 WPF 窗口，调用原生控件自动化接口、路由键盘事件、内存数据对象和输入法组合事件。长于保存间隔的组词不触发误拆或预提交。渲染大纲、月历和保护状态截图供本机复核。 |
| 解压复验 | 启动解压后的 EXE，检查无面板的首启、二次启动唤起单实例。用 Windows UI Automation 确认导出按钮可用，读取虚构文本并勾选，等待保存后强制终止该测试进程，重启确认父项和月历 3/4。 |

## 仍需人工验证

文件选择步骤使用测试回调，实际文件写入、按钮事件和界面状态使用生产代码。未实点系统「另存为」及覆盖确认框、Explorer 托盘菜单，未使用物理鼠标拖选、真实系统输入法候选框、跨程序系统剪贴板或混合 DPI 显示器。未做大规模性能、断电或系统关机实验，也没有测试 macOS、Notion 或线上发布。测试没有读取真实工作日志。

## English summary

Each unsigned win-x64 Release ZIP passed 211 assertions on Windows 11, including 132 core and file assertions. The nine fictional Swift days round-trip through Windows JSON and match the expected Markdown and calendar levels. The native WPF tests run on a separate desktop. UI Automation checks the export button in the extracted process. Tests terminate the child process after a confirmed save and relaunch it to verify linked completion and calendar counts. The test suite never switches the user's active desktop.

The WPF export test substitutes a destination picker and uses a private modal window to exercise deactivation. It writes real Markdown files, checks byte contents against the Swift fixtures, and verifies recovery after a failed save. The shell picker and its overwrite prompt still need hands-on checks, as do physical tray interaction, drag gestures, a live IME candidate window, the shared clipboard and mixed-DPI monitors. These tests do not establish sudden power-loss durability, performance at scale, macOS compatibility beyond the supplied fixtures, or release publication.

### Fixture origin

`Tests/Fixtures` holds artificial inputs and expected values from the Swift core at the v0.2.1 baseline. The original JSON mapping was 9,773 bytes with SHA-256 `65a6232b2e3ebb03b5b1f0e1f6e0229baafdd4fc6407e8e27ad6419512e6f864` before extraction into files. Do not add personal records to these fixtures.
