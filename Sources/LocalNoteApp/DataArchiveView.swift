import AppKit
import SwiftUI
#if canImport(LocalNoteCore)
import LocalNoteCore
#endif

/// Owned by AppModel so a transient popover may close while a panel or file operation is active.
final class DataArchiveSession: ObservableObject {
    enum Page: String {
        case home = "批量导出与备份"
        case markdown = "导出 Markdown"
        case backup = "创建备份"
        case preview = "恢复预演"
        case confirm = "确认替换"
        case done = "操作结果"
    }

    enum RangeChoice: String, CaseIterable {
        case selected = "所选周", current = "本周", previous = "上周", all = "全部", custom = "自选"
    }

    @Published var page = Page.home
    @Published var choice = RangeChoice.selected
    @Published var first = Date()
    @Published var last = Date()
    @Published var report: DataArchive.Export?
    @Published var plan: DataArchive.Preview?
    @Published var selection = Set<String>()
    @Published var comparison: (key: String, text: String)?
    @Published var error: String?
    @Published var message = ""
    @Published var output: URL?
    @Published private(set) var activity: String?
    private(set) var progress: Progress?
    var isBusy: Bool { activity != nil }

    func reset() {
        guard !isBusy else { return }
        page = .home
        plan = nil
        report = nil
        comparison = nil
        selection.removeAll()
        output = nil
        message = ""
        error = nil
    }

    func chooseFolder(restoring: Bool = false, _ action: @escaping (URL) -> Void) {
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = restoring
        panel.canChooseDirectories = true
        panel.canCreateDirectories = !restoring
        panel.allowsMultipleSelection = false
        panel.prompt = restoring ? "预演恢复" : "选择文件夹"
        panel.message = restoring ? "选择包含 manifest.json 和 days 的备份文件夹。" : "将在所选位置新建明文文件夹。"
        activity = "等待选择文件夹…"
        panel.begin { [self] response in
            activity = nil
            guard response == .OK, let url = panel.url else { return }
            action(url)
        }
    }

    func run<T>(_ label: String, cancellable: Bool = true, showsPartialOutput: Bool = false,
                work: @escaping (Progress) throws -> T,
                failed: ((Error) -> Void)? = nil, done: @escaping (T) -> Void) {
        guard !isBusy else { return }
        let task = Progress(totalUnitCount: -1)
        progress = cancellable ? task : nil
        error = nil
        activity = label
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try work(task) }
            DispatchQueue.main.async { [self] in
                activity = nil
                progress = nil
                switch result {
                case .success(let value):
                    // A cancelled preview must never advance to the non-cancellable restore.
                    if !task.isCancelled || showsPartialOutput { done(value) }
                case .failure(let failure):
                    if let failed = failed { failed(failure) }
                    else if !task.isCancelled { error = failure.localizedDescription }
                }
            }
        }
    }
}

struct DataArchiveView: View {
    @ObservedObject private var model: AppModel
    @ObservedObject private var session: DataArchiveSession
    @Environment(\.colorScheme) private var colorScheme
    private let onBack: () -> Void

    init(model: AppModel, onBack: @escaping () -> Void) {
        self.model = model
        session = model.archiveSession
        self.onBack = onBack
    }

    private var theme: LocalNoteTheme {
        LocalNoteTheme.resolve(preferences: model.appearance, systemColorScheme: colorScheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(action: back) {
                    Label(backLabel, systemImage: "chevron.left")
                }
                .buttonStyle(PlainButtonStyle())
                .foregroundColor(theme.accent)
                .disabled(session.isBusy)
                Spacer()
                if let activity = session.activity {
                    ProgressView().scaleEffect(0.55).frame(width: 18, height: 18)
                    Text(activity).font(.caption)
                    if let progress = session.progress {
                        Button("取消") { progress.cancel() }
                    }
                }
            }
            Text(session.page.rawValue).font(.headline)
            if let error = model.archiveRecoveryError {
                Text(error).font(.caption).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("重试回滚", action: model.retryArchiveRecovery)
                    reveal(model.dataDirectory)
                }
            } else {
                if let error = session.error {
                    Text(error).foregroundColor(.red).font(.caption).fixedSize(horizontal: false, vertical: true)
                    if session.page == .backup { reveal(model.dataDirectory) }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        content
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8)
                }
                .id(session.page)
                .disabled(session.isBusy)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var backLabel: String {
        switch session.page {
        case .home: return "返回设置"
        case .confirm: return "返回预演"
        default: return "批量导出与备份"
        }
    }

    private func back() {
        if session.page == .home { onBack() }
        else if session.page == .confirm { session.page = .preview }
        else { session.reset() }
    }

    @ViewBuilder private var content: some View {
        switch session.page {
        case .home:
            caption("导出文件和备份都是明文，可能包含私人记录。请存放在可信位置。")
            VStack(spacing: 0) {
                link("导出 Markdown", "按天生成文件，给其他工具阅读", "doc.text", openMarkdown)
                Divider()
                link("创建备份", "保存全部日文件，换机时可恢复", "archivebox") {
                    session.error = nil
                    session.page = .backup
                }
                Divider()
                link("从备份恢复", "先比较差异，默认仅补缺失日期", "arrow.counterclockwise") {
                    session.chooseFolder(restoring: true, preview)
                }
            }
            .background(theme.surface)
            .cornerRadius(9)
        case .markdown: markdown
        case .backup:
            caption("包含全部本地日记录、空日、未来日期和续做来源。文件保留原始内容与标识，附 SHA-256 校验清单。")
            caption("不含 Notion 配置、凭据、同步状态、冲突副本、外观、快捷键和临时草稿。")
            caption("先保存当前记录，再将明文备份写入新文件夹。请妥善保管。")
            Button("选择保存位置…") { session.chooseFolder(backup) }
        case .preview, .confirm:
            if let plan = session.plan { restoreControls(plan) }
        case .done:
            Text(session.message).fixedSize(horizontal: false, vertical: true)
            if let output = session.output {
                caption("明文文件夹 · \(output.path)")
                reveal(output)
            }
            if let report = session.report { failures(report) }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundColor(theme.secondaryText).fixedSize(horizontal: false, vertical: true)
    }

    private func link(_ title: String, _ detail: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 18).foregroundColor(theme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    caption(detail)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundColor(theme.secondaryText)
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }

    private func reveal(_ url: URL) -> some View {
        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    // MARK: - Markdown

    private var range: ClosedRange<String>? {
        if session.choice == .all { return nil }
        let first = DateKey.make(from: session.first)
        let last = DateKey.make(from: session.last)
        return first <= last ? first...last : nil
    }

    private func openMarkdown() {
        session.page = .markdown
        setRange(.selected)
    }

    private func setRange(_ choice: DataArchiveSession.RangeChoice) {
        session.choice = choice
        if choice != .all && choice != .custom {
            let today = DateKey.make(from: Date())
            let base = choice == .selected ? model.dateKey :
                (choice == .current ? today : (DateKey.adding(days: -7, to: today) ?? today))
            let week = DateKey.week(of: base)
            session.first = DateKey.date(from: week.first ?? base) ?? Date()
            session.last = DateKey.date(from: week.last ?? base) ?? Date()
        }
        export()
    }

    private var markdown: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("日期范围", selection: Binding(get: { session.choice }, set: setRange)) {
                ForEach(DataArchiveSession.RangeChoice.allCases, id: \.self) { choice in
                    Text(choice.rawValue).tag(choice)
                }
            }
            .labelsHidden().pickerStyle(SegmentedPickerStyle())
            if session.choice == .custom {
                HStack {
                    DatePicker("起", selection: Binding(get: { session.first }, set: {
                        session.first = $0
                        export()
                    }), displayedComponents: .date)
                    DatePicker("止", selection: Binding(get: { session.last }, set: {
                        session.last = $0
                        export()
                    }), displayedComponents: .date)
                }
            }
            if let report = session.report {
                Text("\(report.first) 至 \(report.last) · 共 \(report.total) 天")
                caption("有内容 \(report.written) · 空日 \(report.empty) · 未找到 \(report.missing) · 未能读取 \(report.errors.count)")
                if model.needsSave, range?.contains(model.dateKey) ?? true {
                    caption("\(model.dateKey) 含草稿，导出前先保存。")
                }
                caption("每个有内容的日期生成一份明文 .md，包含折叠内容。无法从 Markdown 恢复行标识和续做关系。")
                Button("导出 \(report.written) 份文件…") {
                    session.chooseFolder { export(to: $0) }
                }.disabled(report.written == 0)
                failures(report)
            } else if !session.isBusy {
                Button("重新预览") { export() }
            }
        }
    }

    private func failures(_ report: DataArchive.Export) -> some View {
        LazyVStack(alignment: .leading, spacing: 5) {
            ForEach(report.errors, id: \.self) { error in caption(error) }
        }
    }

    private func export(to parent: URL? = nil) {
        let archive = model.archive
        let interval = range
        if parent == nil { session.report = nil }
        guard interval != nil || session.choice == .all else {
            session.error = "结束日期不能早于开始日期。"
            return
        }
        let dirty = model.needsSave && (interval?.contains(model.dateKey) ?? true)
        if parent != nil && dirty && !model.flushSave() {
            session.error = "草稿未保存。请重试保存，或返回设置单独导出当天。"
            return
        }
        let draft = parent == nil && dirty ? model.document : nil
        session.run(parent == nil ? "正在统计…" : "正在导出…", showsPartialOutput: parent != nil, work: { progress in
            try archive.markdown(range: interval, in: parent, draft: draft, progress: progress)
        }, done: { report in
            session.report = report
            if let output = report.directory {
                session.message = "已写 \(report.written) · 跳过 \(report.empty + report.missing) · 失败 \(report.errors.count) · 未处理 \(report.unprocessed)"
                session.output = output
                session.page = .done
            } else if report.unprocessed > 0 {
                session.report = nil
            }
        })
    }

    // MARK: - Backup and local recovery

    private func backup(_ parent: URL) {
        guard model.flushSave() else {
            session.error = "本地草稿未保存。请先重试保存，或返回设置单独导出当天。"
            return
        }
        let archive = model.archive
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.4.0"
        session.run("正在备份并核对…", showsPartialOutput: true, work: { progress -> (URL, Int) in
            var count = 0
            let folder = try archive.backup(in: parent, appVersion: version, progress: progress) { _ in count += 1 }
            return (folder, count)
        }, done: { output, count in
            session.output = output
            session.message = "已备份并核对 \(count) 天的本地日记录。"
            session.page = .done
        })
    }

    private func preview(_ url: URL) {
        let archive = model.archive
        session.run("正在校验备份…", work: { try archive.preview(url, progress: $0) }, done: { plan in
            present(plan)
        })
    }

    private func present(_ plan: DataArchive.Preview) {
        session.plan = plan
        session.selection = plan.additions
        session.comparison = nil
        session.page = .preview
    }

    @ViewBuilder private func restoreControls(_ plan: DataArchive.Preview) -> some View {
        let additions = plan.additions.intersection(session.selection)
        let replacements = session.selection.subtracting(additions)
        let impact = "新增 \(additions.count) 天，替换 \(replacements.count) 天"
        if session.page == .confirm {
            Text("以下 \(replacements.count) 天的本机记录将被替换。")
            Text(replacements.sorted().joined(separator: "、")).fixedSize(horizontal: false, vertical: true)
            if !additions.isEmpty { caption("同时新增 " + additions.sorted().joined(separator: "、")) }
            caption("将先在本机保留明文安全副本。恢复后请主动核对同步方向。")
            HStack {
                Button("取消") { session.page = .preview }
                Button("确认\(impact)") { restore(plan) }
            }
        } else {
            caption("\(plan.directory.lastPathComponent) · 原件相同自动跳过，差异默认保留本机。")
            caption("确认后先保存草稿并在本机保留明文安全副本。已启用的 Notion 同步将暂停。")
            HStack {
                Button(impact) {
                    if replacements.isEmpty { restore(plan) }
                    else { session.page = .confirm }
                }.disabled(session.selection.isEmpty)
                Button("重新预演") { preview(plan.directory) }
            }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(plan.days) { day in
                    dayControls(day, plan: plan)
                    Divider()
                }
            }
        }
    }

    private func dayControls(_ day: DataArchive.Difference, plan: DataArchive.Preview) -> some View {
        let selected = Binding<Bool>(get: { session.selection.contains(day.dateKey) }, set: { enabled in
            if enabled { session.selection.insert(day.dateKey) }
            else { session.selection.remove(day.dateKey) }
        })
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(day.dateKey).font(.system(.body, design: .monospaced))
                Spacer()
                switch day.state {
                case .missing: Toggle("新增", isOn: selected).toggleStyle(CheckboxToggleStyle())
                case .identical: caption("相同 · 跳过")
                case .localOnly: caption("仅本机 · 保留")
                case .damaged, .different:
                    caption(day.state == .damaged ? "本机损坏" : "有差异")
                    Button(session.comparison?.key == day.dateKey ? "收起" : "对照") {
                        compare(day, plan: plan)
                    }
                }
            }
            if day.replaceable {
                Picker("选择 \(day.dateKey) 的记录", selection: selected) {
                    Text("保留本机").tag(false)
                    Text(day.state == .damaged ? "修复本机" : "替换本机").tag(true)
                }.labelsHidden().pickerStyle(SegmentedPickerStyle())
            }
            if let comparison = session.comparison, comparison.key == day.dateKey {
                Text(comparison.text).font(.caption).fixedSize(horizontal: false, vertical: true)
                    .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.surface).cornerRadius(7)
            }
        }
    }

    private func compare(_ day: DataArchive.Difference, plan: DataArchive.Preview) {
        if session.comparison?.key == day.dateKey { session.comparison = nil; return }
        let archive = model.archive
        session.run("正在对照…", cancellable: false, work: { _ in
            try archive.comparison(plan, day: day)
        }, done: { local, backup in
            let note = local == backup ? "\n\n正文相同，文件标识、时间或其他字段有差异。" : ""
            session.comparison = (day.dateKey, "本机\n\(local)\n\n备份\n\(backup)\(note)")
        })
    }

    private func restore(_ plan: DataArchive.Preview) {
        // The initial preview never flushes a draft. Recheck after the user confirms,
        // before changing sync consent or closing the application's write gate.
        guard !model.needsSave || model.flushSave() else {
            session.error = "请先保存当前草稿，再重新预演。"
            return
        }
        let archive = model.archive
        session.run("正在核对所选日期…", work: { progress in
            try archive.preview(plan.directory, progress: progress)
        }, done: { current in
            guard current == plan else {
                present(current)
                session.error = "日期或内容已变化，已重新预演。请核对后再确认。"
                return
            }
            install(plan)
        })
    }

    private func install(_ plan: DataArchive.Preview) {
        let archive = model.archive
        let dates = session.selection
        let additions = plan.additions.intersection(dates).count
        let skipped = plan.days.filter { $0.state == .identical }.count
        let retained = plan.days.filter { $0.state != .missing && $0.state != .identical && !dates.contains($0.dateKey) }.count
        let omitted = plan.additions.count - additions
        let wasEnabled = model.syncEnabled
        do { try model.beginArchiveRestore() }
        catch { session.error = error.localizedDescription; return }
        session.run("正在留存副本并恢复…", cancellable: false, work: { _ in
            try archive.restore(plan, dates: dates)
        }, failed: { error in
            var locked: String?
            if case DataArchive.Failure.recoveryRequired = error { locked = error.localizedDescription }
            model.finishArchiveRestore(changedDates: [], recoveryError: locked)
            session.page = .preview
            session.comparison = nil
            session.error = error.localizedDescription + (wasEnabled ? " Notion 同步已暂停。" : "")
        }, done: { output in
            model.finishArchiveRestore(changedDates: dates, recoveryError: nil)
            session.plan = nil
            session.comparison = nil
            session.selection.removeAll()
            session.output = output
            session.message = (wasEnabled ? "本机已恢复，Notion 同步已暂停。" : "本机已恢复。") +
                "\n新增 \(additions) · 替换 \(dates.count - additions) · 跳过 \(skipped + omitted) · 保留本机 \(retained)\n下方是恢复前的安全副本。"
            session.page = .done
        })
    }
}
