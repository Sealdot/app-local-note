# Local Note

简体中文 · [English](README.md)

**Local Note 是一款本地优先的 macOS 菜单栏工作日志，用来记录当天待办、勾选完成，并按日期回看工作。**

## 下载与项目状态

下载 [v0.3.0 macOS ZIP](https://github.com/Sealdot/app-local-note/releases/download/v0.3.0/LocalNote-macOS.zip)。[版本说明与 SHA-256 校验文件](https://github.com/Sealdot/app-local-note/releases/tag/v0.3.0)。

> **早期 MVP · 中文界面为主 · 临时签名，未经 Apple 公证。** macOS 可能阻止首次打开。请先阅读[安装要求与首次打开说明](docs/installation.md#安装)。

**升级到 [v0.3.0](docs/releases/v0.3.0.md)** 会保留已有记录和配置。旧版的 Notion 同步会暂停，请先在设置中核对目标页面，再点“启用同步”。

## 看一个工作日

<a href="docs/assets/readme/workday-light.png"><img src="docs/assets/readme/workday-light.png" alt="Local Note 当天大纲：已完成的周会任务、编号步骤和两项未完成待办；内容均为虚构示例" width="440"></a>

*真实应用视图，内容为虚构示例。点击图片查看原图。[截图来源](docs/readme-media.md)。*

## 三个核心收益

- **随手记下，不打断工作。** 从菜单栏打开当天清单，离线也能编辑。
- **把待办拆成可执行步骤。** 勾选任务、添加编号子项；复制粘贴多行大纲时保留层级和完成状态。
- **回看自己做过什么。** 在月历选择日期，回到那天的记录。颜色反映已完成复选框的数量，不代表生产力评分。

## 第一次使用

1. 打开 `LocalNote.app`，首次启动会展开清单。关闭后，点 **macOS 菜单栏**的清单图标即可再次打开。
2. 空白日期点“添加第一项”，已有记录时点 **+**。输入“准备周会”，按回车添加下一项，按 Tab 缩进为子项。
3. 勾选第一项，等底栏显示“已保存在本机”。关闭再打开弹窗，确认文字和勾选状态都在。

看完历史日期，点“回到今天”即可返回。点齿轮可以打开数据文件夹、复制当天 Markdown 或导出 `.md` 文件。[查看使用说明](docs/user-guide.md#使用说明)。

**本地数据与隐私**

记录、同步快照和冲突备份保存在 `~/Library/Application Support/LocalNote/`，未加密。完整备份时请先退出应用，再复制整个目录。外观设置只留在本机。应用没有统计或遥测客户端。[安全政策](SECURITY.md)。

## 可选 Notion 同步

Notion 同步是**可选的实验性功能**。请先使用专门的测试页面，并为重要内容保留独立备份。在设置中填写自己的页面 ID/URL 和集成 Token；Token 存入 macOS 钥匙串，启用同步后会向 Notion 传输页面内容。

“仅保存设置”不会联网。主动启用后，可手动刷新或重新打开弹窗获取远端修改。冲突时需确认保留哪一方，覆盖前会在本机备份双方当天的内容。同步写入会替换整页 Markdown，同步期间对其他日期的修改仍可能被覆盖。[配置与风险说明](docs/user-guide.md#optional-notion-sync)。

Local Note 是独立开源项目，与 Notion Labs, Inc. 无关联，也未获得其认可。

## 开发文档

从[构建与验证指南](docs/development.md)和[贡献约定](CONTRIBUTING.md)开始。可复现的问题和功能讨论请提交到 [Issues](https://github.com/Sealdot/app-local-note/issues)；凭据泄露或数据丢失漏洞请按 [SECURITY.md](SECURITY.md) 私下报告。

[架构](docs/architecture.md) · [测试计划](docs/test-plan.md) · [历史性能测量](docs/performance.md) · [里程碑与延后项](docs/implementation-plan.md) · [MIT 许可证](LICENSE)

公共 OAuth、Webhook 更新、协作合并、附件与富文本行内内容、Apple 公证分发仍在延后清单中，没有承诺交付日期。
