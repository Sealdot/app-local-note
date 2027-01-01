# Local Note

简体中文 · [English](README.md)

**Local Note 是一款本地优先的工作日志。从 macOS 菜单栏或 Windows 11 托盘打开，记录当天待办、勾选完成，按日期回看工作。**

## 下载与项目状态

### Windows 11 x64 · 0.4.0-preview.1

[下载自包含 ZIP](https://github.com/Sealdot/app-local-note/releases/download/windows-v0.4.0-preview.1/LocalNote-Windows-0.4.0-preview.1-win-x64.zip)（推荐，内含 .NET） · [下载小包](https://github.com/Sealdot/app-local-note/releases/download/windows-v0.4.0-preview.1/LocalNote-Windows-0.4.0-preview.1-win-x64-framework.zip)（需 .NET 10 桌面运行时 x64） · [发行说明与 SHA-256](https://github.com/Sealdot/app-local-note/releases/tag/windows-v0.4.0-preview.1)

Windows 版完全离线，支持全局快记、跨日搜索、周回顾与周报、选择性续做、长清单整理、Markdown 导出和备份恢复。它没有 Notion 同步。此简体中文预览版未签名，Windows 可能显示安全提示，请先核对校验值。[安装与快捷键](Windows/INSTALL.md) · [构建](Windows/README.md) · [验收范围](Windows/ACCEPTANCE.md)

### macOS · v0.4.0 候选版（构建 5，仅源码）

[从本分支构建](docs/development.md#build-and-run)可试用周回顾、⌘F 跨日搜索、选择性续做、全局快记、整组移动和折叠、批量 Markdown 导出与备份恢复。快记默认不绑定快捷键。[使用指南](docs/v0.4.0/guide.zh-CN.md) · [离线备份示例](docs/v0.4.0/backup.zh-CN.md)

Mac 正式版仍为 v0.3.0。搜索结果的旁白朗读、关闭菜单栏清单后直接快记的焦点归还仍待验证。试用前请先备份，回退到旧版后重新保存可能丢失续做关联。

### macOS · v0.3.0

下载 [v0.3.0 macOS ZIP](https://github.com/Sealdot/app-local-note/releases/download/v0.3.0/LocalNote-macOS.zip)。[版本说明与 SHA-256 校验文件](https://github.com/Sealdot/app-local-note/releases/tag/v0.3.0)。

> **早期 MVP · 中文界面为主 · 临时签名，未经 Apple 公证。** macOS 可能阻止首次打开。请先阅读[安装要求与首次打开说明](docs/installation.md#安装)。

**升级到 [v0.3.0](docs/releases/v0.3.0.md)** 会保留已有记录和配置。旧版的 Notion 同步会暂停，请先在设置中核对目标页面，再点“启用同步”。

## 看一个工作日

<a href="docs/assets/readme/workday-light.png"><img src="docs/assets/readme/workday-light.png" alt="Local Note 当天大纲：已完成的周会任务、编号步骤和两项未完成待办；内容均为虚构示例" width="47%"></a>
<a href="docs/assets/readme/windows-outline.png"><img src="docs/assets/readme/windows-outline.png" alt="Windows 版当天大纲，读书会下有两项子任务，四项待办已完成一项" width="49%"></a>

*左侧为 macOS，右侧为 Windows。两张原生界面均使用虚构记录，点击可放大。[Windows 月历](docs/assets/readme/windows-calendar.png) · [截图来源](docs/readme-media.md)*

## 三个核心收益

- **随手记下，不打断工作。** 从菜单栏或系统托盘打开当天清单，离线也能编辑。
- **把待办拆成可执行步骤。** 勾选任务、添加编号子项；复制粘贴多行大纲时保留层级和完成状态。
- **回看自己做过什么。** 在月历选择日期，回到那天的记录。颜色反映已完成复选框的数量，不代表生产力评分。

## Windows 第一次使用

完整解压 Windows ZIP，运行 `LocalNote.exe`，点击通知区域图标或再次启动。点击「写下第一项」，按 Enter 续写或拆行，右键更换行类型。按 **Ctrl+F** 查找其他日期的记录。打开「…」（更多）可回顾一周，选入周报不会勾选原任务。

日文件以明文保存在 `%LOCALAPPDATA%\LocalNote\days`。升级前请从托盘退出旧版，另存数据副本，再将新版完整解压到新目录。分享前请核对周报草稿，整日 Markdown 和备份都可能包含私人备注。

## macOS 第一次使用

1. 打开 `LocalNote.app`，首次启动会展开清单。关闭后，点 **macOS 菜单栏**的清单图标即可再次打开。
2. 空白日期点“添加第一项”，已有记录时点 **+**。输入“准备周会”，按回车添加下一项，按 Tab 缩进为子项。
3. 勾选第一项，等底栏显示“已保存在本机”。关闭再打开弹窗，确认文字和勾选状态都在。

看完历史日期，点“回到今天”即可返回。点齿轮可以打开数据文件夹、复制当天 Markdown 或导出 `.md` 文件。[查看使用说明](docs/user-guide.md#使用说明)。

**本地数据与隐私**

记录、同步快照和冲突备份保存在 `~/Library/Application Support/LocalNote/`，未加密。完整备份时请先退出应用，再复制整个目录。外观设置只留在本机。应用没有统计或遥测客户端。[安全政策](SECURITY.md)。

## macOS 可选 Notion 同步

Notion 同步是**可选的实验性功能**。请先使用专门的测试页面，并为重要内容保留独立备份。在设置中填写自己的页面 ID/URL 和集成 Token；Token 存入 macOS 钥匙串，启用同步后会向 Notion 传输页面内容。

“仅保存设置”不会联网。主动启用后，可手动刷新或重新打开弹窗获取远端修改。冲突时需确认保留哪一方，覆盖前会在本机备份双方当天的内容。同步写入会替换整页 Markdown，同步期间对其他日期的修改仍可能被覆盖。[配置与风险说明](docs/user-guide.md#optional-notion-sync)。

Local Note 是独立开源项目，与 Notion Labs, Inc. 无关联，也未获得其认可。

## macOS 开发文档

从[构建与验证指南](docs/development.md)和[贡献约定](CONTRIBUTING.md)开始。可复现的问题和功能讨论请提交到 [Issues](https://github.com/Sealdot/app-local-note/issues)；凭据泄露或数据丢失漏洞请按 [SECURITY.md](SECURITY.md) 私下报告。

[架构](docs/architecture.md) · [测试计划](docs/test-plan.md) · [历史性能测量](docs/performance.md) · [里程碑与延后项](docs/implementation-plan.md) · [MIT 许可证](LICENSE)

公共 OAuth、Webhook 更新、协作合并、附件与富文本行内内容、Apple 公证分发仍在延后清单中，没有承诺交付日期。
