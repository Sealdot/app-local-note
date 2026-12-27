# Windows engineering verification · 0.1.0-preview.1

[Build commands](README.md) · [Installation and shortcuts](INSTALL.md)

## 本机结果

Windows 11 x64（10.0.26300），PowerShell 7.6.9，.NET SDK 10.0.405，运行时 10.0.16。Release 单节点构建，自包含版和依赖桌面运行时的小包分别在独立目录解压并验证。两个版本各通过 **161 项断言**，其中包括相同的 116 项核心和存储断言。未做 Authenticode 签名。

| 范围 | 已验证 |
| --- | --- |
| 兼容性 | Swift 核心生成的 9 份虚构日文件和预期结果。逐个对比完整 JSON 结构、字段、时间、UUID、顺序、Markdown 和计数。2026-12-25 勾选「确认场地」后父项联动，完成数从 1/4 变为 3/4，再次勾选回到 1/4。 |
| 编辑 | 拆行、子树后插入、子树缩进、编号层级、退格、删除线、跨行部分端点删除、保留未选后代、继续输入、撤销重做、结构化数据及尾随换行。 |
| 日历 | 周一开始的 42 格网格、跨月和闰年、六档完成色阶、非空复选框计数、前后日、今天、切月和选日。 |
| 文件 | 中文和空格路径、备份和替换、日期错配、损坏、重复 ID、未知字段、外部改写、失败阻止切日、损坏日期不能编辑且可查看其他日期。 |
| 原生界面 | 在独立 Win32 桌面创建 WPF 窗口，调用原生控件自动化接口、路由键盘事件、内存数据对象和输入法组合事件。长于保存间隔的组词不触发误拆或预提交。渲染大纲、月历和保护状态截图供本机复核。 |
| 解压复验 | 重新计算每个解压文件的大小和 SHA-256。启动解压后的 EXE，检查无面板的首启、二次启动唤起单实例。用 Windows UI Automation 读取虚构文本并勾选，等待保存后强制终止该测试进程，重启确认父项和月历 3/4。 |

## 仍需人工验证

未在用户工作桌面实点 Explorer 托盘菜单、物理鼠标拖选、真实系统输入法候选框、跨程序系统剪贴板或多显示器 DPI。输入法组合、拖选范围和粘贴使用受控测试，不代表这些设备级操作已经验证。未做大规模性能测试、实际断电或系统关机实验，也没有测试 macOS、Notion 或线上发布。测试没有读取真实工作日志。

## English summary

Both unsigned win-x64 Release ZIPs passed 161 assertions each on Windows 11, including 116 shared core and storage assertions. The nine fictional Swift days round-trip through Windows JSON and match the expected Markdown and calendar levels. The native WPF tests run on a separate desktop. The extracted process is exercised through UI Automation, terminated after a confirmed save, and relaunched to verify linked completion and calendar counts. The test suite never switches the user's active desktop.

Physical tray interaction, drag gestures, a live IME candidate window, the shared clipboard and mixed-DPI monitors still need hands-on checks. The tests use selection ranges, WPF composition events and memory data objects. They do not establish sudden power-loss durability, performance at scale, macOS compatibility beyond the supplied fixtures, or release publication.

### Fixture origin

`Tests/Fixtures` holds artificial inputs and expected values from the Swift core at the v0.2.1 baseline. The original JSON mapping was 9,773 bytes with SHA-256 `65a6232b2e3ebb03b5b1f0e1f6e0229baafdd4fc6407e8e27ad6419512e6f864` before extraction into files. Do not add personal records to these fixtures.
