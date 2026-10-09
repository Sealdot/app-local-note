# Test plan

## v0.2.1 / build 3 修复发布（2026-10-09）

- 本人明确确认核心验收“都正常”，沿用下方既有记录，并授权提交、推送、发布到 `Sealdot/app-local-note`。此授权覆盖此前“未提交、未推送、未自动发布”的阶段状态；不扩功能。
- 发布范围：单行粘贴末尾换行、跨行 Delete 两个修复，以及对应回归、版本、文档和隔离启动测试脚本。未修改数据格式、同步行为或本人数据。
- 从最新远端 main 建立发布分支，目标版本 0.2.1/build 3；更新中英文 README 和安装页下载入口，保留旧版及临时签名／未经 Apple 公证说明。
- 本轮完整回归：85/85，通过耗时 12.072 秒；`archive-release.sh` 完整通过，含 plist、签名、资源、凭据扫描、arm64 + x86_64、ZIP 完整性及 SHA-256。发布验证环境为 Apple Silicon、macOS 27.0.1（26A434）、Swift 5.4 Command Line Tools，与先前本人验收环境分开记录。
- 隔离方案已验证：`CFFIXED_USER_HOME` 的 Foundation home/applicationSupport 路径及 TMPDIR 均落入临时目录；原生沙箱禁止网络、真实 LocalNote 数据／偏好文件、真实钥匙串文件及 Security/security/secd 服务。只查询不存在的测试账号的探针返回 -50，确认钥匙串调用被阻断；不读取本人 Notion 令牌。
- 现有性能脚本的按名称查找／退出进程改为隔离启动并只采样、退出其自有 PID，保持 8 次／24 秒、RSS 128 MB 和增长 16 MB 阈值。先行隔离启动通过：RSS 72,448 KB、增长 0 KB、末次 CPU 0.0%。
- 完整性能回归通过：2/2 性能用例，耗时 0.780 秒；正式空闲采样 RSS 72,384 KB、增长 0 KB、末次 CPU 0.0%，均满足原有阈值。
- 最终提交 CI 成功后发布 ZIP、SHA-256 与修复说明；发布后重新下载资产，按[发布验证说明](releases/v0.2.1.md)执行隔离核验，实际结果与提交／CI 链接记录在 GitHub Release。真实数据及偏好哈希核对证据保存在忽略的 `build/release-validation/`，不提交本人内容。

## v0.2.0 本人验收记录（2026-10-09）

- 范围：首次打开 → 写 5 条任务 → 勾选和缩进 → 复制粘贴 → 日期回看 → 退出重开 → 备份恢复。每次只提供一步操作、预期结果、回报字段，收到本人反馈后继续。
- 约束：复用现有记录，只修复确认的真实问题，不扩功能、不自动发布；已有数据时，先退出 App，再备份实际数据目录；恢复测试使用隔离副本。
- 环境：Apple Silicon（arm64），macOS 14.2.1（23C71）。
- 安装核对：直接读取 `/Applications/LocalNote.app/Contents/Info.plist`，实际安装版本为 **0.1.0，build 1**；仓库 `Resources/Info.plist` 为 0.2.0，build 2，不能替代安装版本证据。目标版本首次打开尚未验收。
- 数据现状：`/Users/bozhang/Library/Application Support/LocalNote/` 已存在，包含 `days/`、`sync/`、`backups/`，当日文件 `days/2026-10-09.json` 已存在。仅核对目录及文件名，尚未备份或更改数据。
- 本人反馈：退出结果＝成功；图标＝消失；异常提示＝无。
- 退出后备份：完整复制实际数据目录至 `LocalData/acceptance-v0.2.0-20261009/backup-20261009-141127/LocalNote/`，共 75 个文件（39 个日记录、34 个同步快照、2 个既有备份文件）。逐文件 SHA-256 与源目录一致，复制前后源目录一致；同级 `manifest.json` 保存核验清单。该目录由现有 `.gitignore` 排除，不将本人内容提交至仓库。恢复测试尚未执行，后续只使用隔离副本。
- 待安装包：使用 GitHub Release 的 `v0.2.0` 资产，保存于 `LocalData/acceptance-v0.2.0-20261009/release/`；官方 SHA-256 校验与 ZIP 完整性检查通过。ZIP SHA-256：`7153d3296c1eac65e10295a6c1f85af4546fd5e84e43580f3bc138b51b7559a5`。解压后的 `LocalNote.app` 已核对版本 0.2.0、build 2、arm64 + x86_64，`codesign --verify --deep --strict` 通过；尚未安装或启动。
- 本人安装反馈：安装结果＝成功；是否选择替换＝是；异常提示＝无。
- 安装复核：`/Applications/LocalNote.app` 的实际版本为 **0.2.0，build 2**；安装后的 Info.plist 与可执行文件 SHA-256 均与已核验的发布包一致；安装后签名验证通过。Finder 移动 App 后原解压路径不存在，已从同一已校验 ZIP 重新解压至 `release/verified-reference/` 用于比对。
- 本地流程启动条件：只检查偏好文件中是否配置 Notion 页面 ID，结果为已配置，未读取钥匙串或输出页面 ID。应用在启动联网及打开浮层时会自动尝试同步，因此本轮通过 `open -a /Applications/LocalNote.app --args -notionPageID ""` 临时覆盖本次进程的页面 ID，使其本地运行；不保存设置，不更改持久配置。后续本地退出重开也使用同一命令。
- 本人启动反馈：启动结果＝成功；菜单栏图标＝出现；异常提示＝无。启动成功已通过；无 Dock 图标及无自动主窗口尚未取得本人明确反馈。
- 首屏基线：只读取当日备份的行数，`items` 共 6 行，未输出任务正文；启动反馈后当日实际文件 SHA-256 仍与备份一致。
- 本人首屏反馈：浮层＝正常；原有 6 行＝完整；异常提示＝无。这三项通过。日期回报为“实际显示值”、底部状态回报为“原文”，均为占位文字，实际日期及本地运行状态仍待核实。
- 本人补充反馈：日期＝`20261009`；底部状态＝“未配置 Notion”。当日日期及本地运行状态通过；首次打开浮层验收通过，采用已有数据首屏。
- 写 5 条任务暂未通过：本人改为复制第一条任务后，报告光标落到下一空行，提供截图。本人补充确认只粘贴第一条。
- 已确认问题：当日实际文件现有 7 行，新增验收任务的文字为 `验收01 准备周会\n`，末尾换行被存入同一条任务；原有 6 行与退出后备份逐项完全一致。普通文本粘贴走 AppKit 原生粘贴，没有处理复制单行文字附带的末尾换行。记录不含原有任务正文。
- 修复范围：`OutlineTextField.pasteLocalNote` 对只含一行正文的外部文本粘贴去掉末尾换行；保留正文及空格，维持原有多行和结构化粘贴路径。不迁移或直接改写已有日记录。
- 回归证据：新增真实 SwiftUI/AppKit 粘贴用例，覆盖无末尾换行、LF、CRLF，断言存储文字、单条任务、编辑焦点、光标 UTF-16 位置。修复前的原生完整测试为 80/81，新增用例在 LF 末尾复现失败；修复后的完整回归为 81/81，通过耗时 8.310 秒。测试使用临时数据、测试偏好域及测试钥匙串服务，保存并恢复用户剪贴板。沙箱内剪贴板/钥匙串不可用的失败不作为产品回归证据，已在正常原生访问条件下验证。
- 修复包：`./scripts/verify.sh` 完整通过，已本地打包并核验 plist、临时签名、arm64 + x86_64 架构及图标。另存至 `LocalData/acceptance-v0.2.0-20261009/fix-plain-paste/LocalNote.app`，同级 `manifest.json` 与 `repair.patch` 保存可追溯证据。该包为本地修复版，版本字段仍为 0.2.0/build 2，未发布；未替换已安装 App。测试及打包后再次确认原有 6 行与初始备份完全一致。
- 本人换修复包前退出反馈：退出结果＝成功；图标＝消失；异常提示＝无。
- 换包前备份：完整备份当前实际数据目录至 `LocalData/acceptance-v0.2.0-20261009/backup-before-paste-fix-20261009-144627/LocalNote/`，75 个文件逐一 SHA-256 核对通过，复制前后源目录一致；同级 `manifest.json` 保存清单。当天现有 7 行，原有 6 行与初始备份完全一致。重新核验待安装修复包可执行文件与修复清单哈希一致，签名验证通过。
- 本人修复包安装反馈：安装结果＝成功；是否选择替换＝是；异常提示＝无。
- 修复版安装核验：`/Applications/LocalNote.app` 的版本仍为 0.2.0/build 2，已安装可执行文件 SHA-256 为 `fafc0a5dae60fbccb83cb5835a381d6182e4103a4d7e73e2806996d5ad0ef114`，与本地修复包清单完全一致；签名验证通过。以可执行文件哈希区分官方原包和本地修复版，不能仅凭相同版本号确认修复已安装。
- 本人修复版启动反馈：启动结果＝成功；菜单栏图标＝出现；异常提示＝无。
- 本人复验中反馈：截图显示第一条验收任务下方有较大空白，询问行间距原因，尚未回报光标位置。
- 间距核对：实际当日数据现有 9 行；第 7 行仍是旧测试文字 `验收01 准备周会\n`，第 8 行为新增的 `验收01 准备周会`（无末尾换行），第 9 行为空任务。原有 6 行仍与初始备份完全一致。旧条目未被替换；原生文本框按内容自动计算高度，旧条目中的末尾换行撑出额外一行。新粘贴条目未保存末尾换行，存储层结果符合修复预期；本人光标复验仍待确认。
- 本人删除入口反馈：报告没有“删除”选项；截图为原生文字编辑上下文菜单，包含剪切、拷贝等文字命令。此前右键入口指导未能完成删除，未据此推断任务已被删除，也未将文字菜单缺少任务命令直接认定为新产品缺陷。
- 本人旧测试行清理反馈：间距＝正常；原有 6 行＝完整；异常提示＝无。本人条数回报仍为占位文字“数字”，已通过实际日文件独立核验“验收01”只有 1 条、无末尾换行；原有 6 行与初始备份完全一致。当天共 8 行，包括末尾 1 条空任务。旧换行条目清理及间距恢复通过，未改动布局源码；本人尚未明确回报新粘贴瞬间的光标位置。
- 本人剩余任务录入反馈：条数＝4；文字及顺序＝正确；中文输入＝正常；原有 6 行＝完整；异常提示＝无。
- 录入核验：本人条数回报为 4，实际日文件核对已有“验收01”至“验收05”共 5 条，均为顶层未勾选 checkbox、无末尾换行，文字和顺序均符合预期；当天共 11 行，原有 6 行与初始备份逐项一致。剩余 4 条已录入，写 5 条任务通过，未再要求本人重复回报可直接核验的总数。
- 本人勾选反馈：“都对”，确认“验收01”勾选和文字划线出现，另 4 条仍未勾选，无异常。实际日文件核对“验收01”为 checked=true，其他 4 条为 false，均为顶层 checkbox；原有 6 行与初始备份一致。勾选通过。
- 验收节奏更新：本人要求“一次性把所有待验收的发给我”，覆盖此前逐步回报的节奏，改为按顺序执行剩余清单并集中回报。发清单前实际文件仍为 11 行，5 条验收任务均处于顶层，“验收01”已勾选，缩进尚未发生。
- 剩余清单 1／缩进：点击“验收02”文字并 Tab 一次。预期右移一层，成为“验收01”的未完成子任务；“验收01”自动取消勾选及完成划线，其他文字和数量不变。
- 剩余清单 2／复制粘贴：点击原“验收01”的文字，Shift-Down 一次选择原“验收01”和“验收02”，Command-C；点击底部 **+** 新增空任务，Command-V 粘贴。预期末尾新增 2 条副本，文字、复选框及父子层级保留，光标在副本“验收02”的文字末尾，无额外换行；当天共 13 行，验收任务含副本共 7 条，原有 6 行不变。
- 剩余清单 3／日期回看：顶部左箭头切换到 `20261008`，再右箭头回到 `20261009`。预期日期正确、历史日期加载无错误，返回今天后原记录、5 条验收任务及 2 条副本的文字、勾选和层级保持不变。
- 剩余清单 4／退出重开：正常退出并确认图标消失；通过 `open -a /Applications/LocalNote.app --args -notionPageID ""` 重开并查看当天浮层。预期日期、内容、勾选、缩进及行间距与退出前一致，原有 6 行不变。
- 剩余清单 5／备份恢复准备：完成重开检查后再次正常退出，确认菜单栏图标消失并保持关闭，集中回报清单结果。收到退出反馈后，由 Codex 完整备份当前实际数据目录，在隔离副本中执行恢复，核验文件哈希及文字、勾选、层级等数据，不覆盖实际数据目录。恢复测试尚未执行，不能把退出或既有备份校验算作恢复通过。
- 本人集中反馈：“都正常”，记录本人对剩余批量清单的正常反馈。随后本人新增跨行 Delete 问题，不能据集中反馈将整体验收关闭。
- 最新退出反馈后备份：`LocalData/acceptance-v0.2.0-20261009/restore-check-20261009-152403/backup/LocalNote/` 完整备份 75 个文件并逐文件哈希核对通过。当天此时为 12 行，原有 6 行与初始备份一致；测试行包含空父任务、缩进一层的“验收02”、“验收03”至“验收05”及末尾空任务。与此前复制后预期 13 行不同，不仅凭该快照判定完整复制流程通过或失败，需结合最终复验；未改写这些实际数据。
- 新确认问题：本人截图及补充反馈为“鼠标拖动跨行选中”后 Delete 不能删除。现有跨行选择只接入复制、划线等处理，删除仍由单个原生字段执行。新增真实鼠标拖选删除断言在修复前失败；测试失败的窗口缺少及时关闭还产生一次后续设置粘贴的级联失败，已完善该测试的窗口收尾。
- 跨行 Delete 修复：将后向及前向 Delete 接到已有跨行文本/行选择，完整选中的任务删除，部分选中的首尾文字保留；未选中的子项保留并移出被删除父项，避免误删或挂到无关任务下面。一次模型变更进入现有撤销历史；同步更新存活的原生编辑器文本与光标，避免继续输入复活已删内容。未增加产品功能或自动迁移数据。
- 删除修复验证：85/85 回归通过，耗时 9.038 秒；`./scripts/verify.sh` 完整通过。覆盖鼠标拖选删除、Shift-Down + 前向 Delete、一次 Command-Z 恢复、UTF-16 部分边界、未选行及子项保护、删除后继续输入，以及此前粘贴换行回归。
- 新修复包：`LocalData/acceptance-v0.2.0-20261009/fix-cross-row-delete/LocalNote.app`，版本字段仍为 0.2.0/build 2，包含此前末尾换行修复。可执行文件 SHA-256 为 `afd860fe174c74596d699554d56efa9c80617ec67e7b5c23cabaa80e0dc149a4`；同级清单与补丁记录来源。尚未安装，未发布。
- 隔离恢复结果：在 `restore-check-20261009-152403/isolated/LocalNote/` 副本移除当日日文件，真实 `FileDayStore` 确认该日读为空；随后从已验证备份恢复，全部 75 文件 SHA-256 与备份完全一致。使用真实 `FileDayStore` 与 `SyncSnapshotStore` 解码核对全部 39 个日文档、34 个同步快照，文字、勾选、缩进、类型、ID、时间戳均与备份一致，恢复期间实际目录哈希前后不变。证据在同级 `report.json`、`main.swift`、`RestoreProbe`。这是文件级隔离恢复与生产存储解码验证，通过；未声称存在内置恢复 UI 或已完成隔离副本的浮层人工验收。
- 本人跨行删除换包前退出反馈：“退出成功，图标消失”。
- 删除修复换包前备份：`LocalData/acceptance-v0.2.0-20261009/backup-before-delete-fix-20261009-154038/LocalNote/` 完整备份 75 个文件，逐文件 SHA-256 一致，原有 6 行与最初备份一致，当前当日为 12 行；同级 `previous-LocalNote.app` 保留旧 App，便于回退。
- 删除修复安装核验：在本人确认退出、数据与旧 App 完整备份后，将已核验本地修复包复制至 `/Applications/LocalNote.app`。实际版本为 0.2.0/build 2，可执行文件 SHA-256 与删除修复包完全一致，签名通过；换包期间实际数据目录全量哈希不变，未启动 App、未发布。证据见 `fix-cross-row-delete/installation-verification.json`。
- 本人最终复验反馈：“都正常”，确认鼠标拖选删除、一次撤销、重开保留、原有 6 行完整，以及最终退出成功、图标消失。
- 最终数据核验：撤销重开后的全部 12 行与删除修复换包前备份的 `items` 完全一致，包括文字、ID、类型、勾选、手动划线、缩进、创建及更新时间；原有 6 行与本轮最初备份完全一致。“验收02”缩进为 1。实际安装可执行文件仍与跨行 Delete 修复包哈希一致。证据保存于 `LocalData/acceptance-v0.2.0-20261009/final-verification.json`。
- 本轮结论：本地核心流程按本人反馈及上述核验通过，验收对象为 **0.2.0/build 2 本地修复版**，不是未修改的官方发布包。只修复单行粘贴末尾换行及跨行 Delete 两个已确认问题；85/85 回归与完整本地打包校验通过。源码变更及验收记录留在本地，未提交、未推送、未自动发布。
- 证据范围：复制粘贴完整流程按本人此前集中反馈通过，未保留两条副本出现时的 13 行快照，当前 12 行不能据此重建中间操作；备份恢复为隔离目录的文件级恢复及真实生产存储解码验证，未运行额外的恢复 UI。此前已通过项无需再次要求本人回报，本轮验收关闭。
- 运行状态：沙箱内 `pgrep` 无法获取进程列表，不能据此判定 App 已退出。

## Regression lesson

The original 20-test suite compiled only `LocalNoteCore`. It could validate
documents, Markdown, persistence, and HTTP request construction, but it never
compiled or rendered `AppModel`, `ContentView`, or the menu command setup. A
green result therefore said nothing about macOS first-responder behavior or
keyboard shortcuts in the status-item popover. The direct test build now
includes those app sources and exercises the real SwiftUI text controls.

The first sync tests also assumed date sections used Markdown headings such as
`## 20260814`. The real Notion page returned a plain date parent, tab-indented
children, and `<empty-block/>` separators. The API request succeeded, so the
old suite and UI reported success even though the selected day decoded as
empty. Regression fixtures now mirror that real response structure, including
empty to-do blocks and Notion's sequential numbered-list markers.

## Unit tests

### Domain and editing

- a new day has no rows and a stable date key;
- add, edit, delete, complete, strike, indent, and outdent preserve ordering;
- indentation cannot become negative or jump more than one level;
- completing a checkbox also strikes the row; unchecking preserves explicit
  user strike intent correctly;
- adding any incomplete child immediately reopens its checkbox parent and
  removes the completion-derived strikethrough;
- decoding older files tolerates missing optional fields.
- typing `1. ` on an empty checkbox row converts it to a numbered item without
  leaving the marker in its text;
- Return preserves numbered style and advances the visible prefix, while
  Backspace on an empty numbered child returns it to a parent-level checkbox
  without deletion;
- Return at the start or middle of a parent row splits at the caret before its
  descendants; Return at line end keeps adding a peer after the subtree;
- indenting a new empty checkbox peer automatically creates a numbered child,
  matching the checkbox-parent → numbered-children structure in the reference;
- a second numbered indent uses alphabetic prefixes and Shift-Tab returns to
  the numeric level;
- Backspace on an empty alphabetic row reuses that row as the next numeric item
  at its parent level (`b.` becomes `2.`);
- numbered sequences restart after a non-numbered peer at the same depth.
- Command-Z and Command-Shift-Z undo and redo both text edits and structural
  changes such as a caret split.
- Shift-Up/Shift-Down extends a consecutive row selection, and one
  Command-Shift-S action applies or removes manual strikethrough consistently
  across the whole selection.
- A mouse or trackpad drag can cross separate outline fields, preserve partial
  first/last-row endpoints, and Command-C copies the selected rows with newlines.

### Persistence

- saving then loading returns an identical document;
- missing day files return an empty document;
- corrupt files produce a recoverable error and are not overwritten;
- filenames are derived from local calendar dates, not UTC rollover;
- loading one day does not enumerate or decode historical day files.
- opening a calendar range reads only its fixed 42 date keys and uses the live
  in-memory document for the selected date.

### Calendar overview

- a month grid is Monday-first, contains exactly 42 days, and crosses month and
  year boundaries without changing shape;
- month navigation starts from day one so short months cannot be skipped;
- only non-empty checkbox rows count as to-dos;
- activity levels distinguish no to-dos, scheduled-but-incomplete days, and
  1, 2–3, 4–6, and 7+ completed to-dos;
- historical summaries load from their own day files while unsaved edits to the
  selected day appear immediately.

### Appearance themes

- appearance defaults to Follow System, System Native, and Blue;
- mode, theme, and accent changes persist immediately in `UserDefaults`;
- invalid future or removed raw values recover to safe defaults;
- forced light and dark modes override the supplied system appearance while
  Follow System continues to track it;
- all four curated themes provide paired light and dark palettes;
- all six accents produce six distinct calendar levels, with readable text on
  the two highest intensities;
- appearance changes and reset do not mutate note content or Notion settings;
- the settings gallery, midnight outline, and paper calendar are rendered at
  440 × 560 points for visual comparison.

### Markdown

- checkbox, numbered, bullet, and text rows round-trip;
- tabs encode hierarchy and are bounded on decode;
- checked and strikethrough states are preserved;
- Markdown control characters are escaped;
- an empty day produces an empty body;
- plain date parents unindent their Notion children for the local outline;
- `<empty-block/>` separators never become visible rows;
- empty Notion to-do blocks remain empty checkboxes.

### Synchronization

- unchanged documents perform no write;
- local-only edits push;
- remote-only edits pull;
- repeated pulls normalize Notion numbering without false conflicts or writes;
- bare empty numbered or bullet markers returned by Notion normalize without
  false conflicts, including when local edits need to be pushed;
- simultaneous changes produce a conflict and never overwrite;
- choosing Notion resolves a conflict without PATCH;
- choosing local re-fetches the page before one guarded PATCH;
- duplicate passive triggers do not queue redundant synchronization;
- an in-flight remote pull never replaces a newer local edit;
- requests time out instead of leaving the UI in a permanent syncing state;
- 401, 403, 404, 409, 429, and transient 5xx responses map to actionable states;
- authorization headers are present in requests but absent from logs.

## Integration tests

- stubbed HTTP transport validates Notion API paths, methods, headers, and JSON;
- Keychain save/read/delete is tested with a test-only service name;
- a packaged app has `LSUIElement=true` and launches without a Dock window;
- offline launch, edit, quit, and relaunch preserves content.

## UI regression coverage

The test executable renders the real SwiftUI outline in an AppKit window and
makes its `NSTextField` the first responder. It dispatches `Command-V` and
`Command-Shift-S` through the application Edit menu, then sends real Up, Down,
Shift-Down, Backspace, Tab, Shift-Tab, and Return key events through the field
editor, plus a real mouse drag across three outline fields. The tests verify
that cross-row copy, paste, and single- or multi-row strikethrough reach
`AppModel`, vertical navigation moves focus without changing content, Return
focuses its inserted row, and Backspace returns focus to the preceding row. Long-text coverage
asserts that a row wraps without a line limit, expands both on initial render
and during active editing, does not overlap the next row, and keeps the field
editor focused. A dedicated input method test keeps marked text, the marked
range, and first-responder focus alive while save and sync states publish view
updates. These checks prevent keyboard and layout regressions that model-only
tests cannot detect. Release acceptance also includes a manual pass through the
real status-item popover using an isolated data directory.

## Performance and longevity

- create ten years of daily fixture files, then load today without reading the
  other files;
- encode and decode a 2,000-row day without super-linear behavior;
- verify there is no repeating application timer while idle;
- run the release executable and sample idle CPU/RSS manually using `ps` or
  Activity Monitor;
- open and close the popover 200 times and check that retained document and
  view-model counts remain constant.

## Acceptance gate

Before pushing a development branch:

```sh
./scripts/verify.sh
./scripts/performance-smoke.sh
```
