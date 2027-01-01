import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Combine
#if canImport(LocalNoteCore)
import LocalNoteCore
#endif

enum SettingsPane {
    case overview, appearance, notion, archive, quickCapture
}

struct DayExport {
    let dateKey: String
    let markdown: String

    init?(_ model: AppModel) {
        guard let text = model.dayMarkdown else { return nil }
        dateKey = model.dateKey
        markdown = text
    }

    func copy(to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(markdown, forType: .string)
    }

    func write(to url: URL) throws {
        try markdown.write(to: url, atomically: true, encoding: .utf8)
    }
}

struct ContentView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @ObservedObject var model: AppModel
    @State private var conflictChoice: SyncDecision?
    @State private var folderError = false
    @State private var settingsPane: SettingsPane
    @State private var exportMessage: String?
    @State private var showingSettings: Bool
    @State private var showingCalendar: Bool
    @State private var calendarMonthDateKey: String
    @State private var calendarSummaries: [String: DayActivitySummary]
    @State private var focusRequest: OutlineFocusRequest?
    @State private var activeItemID: UUID?
    @State private var searchReturnFocus: OutlineFocusRequest?
    @State private var selectionAnchorID: UUID?
    @State private var selectionExtentID: UUID?
    @State private var textSelection: OutlineTextSelection?
    @State private var outlineFolds = OutlineFolds()
    @State private var locatedHighlight: UUID?
    @State private var locationToken = UUID()
    @State private var calendarLabels: [String: String] = [:]
    @State private var calendarRequest = UUID()

    init(
        model: AppModel,
        initiallyShowingSettings: Bool = false,
        initiallyShowingCalendar: Bool = false,
        initialSettingsPane: SettingsPane = .overview
    ) {
        self.model = model
        _settingsPane = State(initialValue: initialSettingsPane)
        _showingSettings = State(initialValue: initiallyShowingSettings)
        _showingCalendar = State(initialValue: initiallyShowingCalendar)
        _calendarMonthDateKey = State(initialValue: model.dateKey)
        _calendarSummaries = State(initialValue: [:])
        _focusRequest = State(initialValue: nil)
        _activeItemID = State(initialValue: nil)
        _selectionAnchorID = State(initialValue: nil)
        _selectionExtentID = State(initialValue: nil)
        _textSelection = State(initialValue: nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let error = model.archiveRecoveryError {
                VStack(alignment: .leading, spacing: 14) {
                    Text("恢复尚未完成").font(.headline)
                    Text(error).fixedSize(horizontal: false, vertical: true)
                    Text("已暂停编辑和同步，原始副本保留在数据目录。").font(.caption)
                    HStack {
                        Button("数据文件夹", action: revealDataDirectory)
                        Button("重试恢复", action: model.retryArchiveRecovery)
                    }
                }.padding()
            } else if let page = model.journalPage {
                JournalWorkspace(model: model, session: model.journal, page: page, theme: resolvedTheme,
                                 back: exitJournal)
                if model.saveFailed { footer }
            } else {
                header.disabled(model.restoring)
                themedDivider
                if showingSettings {
                    if settingsPane == .archive {
                        DataArchiveView(model: model) { settingsPane = .overview }
                    } else { settings }
                } else if showingCalendar {
                    calendarOverview
                } else if model.isReadOnly {
                    protectedDay
                } else {
                    if let page = model.returningTo {
                        HStack {
                            Button("‹ 返回" + page.rawValue, action: model.returnToJournal)
                                .buttonStyle(PlainButtonStyle()).foregroundColor(resolvedTheme.accent)
                            Spacer()
                        }.padding(.horizontal, 14).frame(height: 28)
                    }
                    outline
                }
                themedDivider
                footer
            }
        }
        .frame(width: 440, height: 560)
        .foregroundColor(resolvedTheme.primaryText)
        .background(resolvedTheme.background)
        .accentColor(resolvedTheme.accent)
        .preferredColorScheme(model.appearance.mode.preferredColorScheme)
        .onAppear {
            updateCommandTarget()
            if showingCalendar { refreshCalendar() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            model.updateToday()
        }
        .onChange(of: showingSettings) { _ in updateCommandTarget() }
        .onChange(of: showingCalendar) { _ in updateCommandTarget() }
        .onChange(of: model.journalPage) { _ in updateCommandTarget() }
        .onReceive(NotificationCenter.default.publisher(for: .journalFind)) { _ in
            if !showingSettings && model.journalPage == nil { enterJournal(.search) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .journalBack)) { _ in
            if model.journalPage != nil { exitJournal() }
            else if model.returningTo != nil { model.returnToJournal() }
            else if showingCalendar { showingCalendar = false }
            else if showingSettings && !model.archiveSession.isBusy {
                if settingsPane == .overview { toggleSettings() }
                else { model.discardSettingsDraft(); settingsPane = .overview }
            }
        }
        .onChange(of: model.outlineSession) { _ in
            resetOutlineSession()
            if !model.archiveSession.isBusy && !model.restoring {
                showingCalendar = false
                showingSettings = false
            }
        }
        .onChange(of: model.document) { _ in
            if showingCalendar { refreshCalendar() }
        }
        .onChange(of: model.syncState) { state in
            if state != .conflict { conflictChoice = nil }
        }
        .onChange(of: model.dateKey) { _ in
            conflictChoice = nil
            exportMessage = nil
            if showingCalendar {
                calendarMonthDateKey = model.dateKey
                refreshCalendar()
            }
            resetOutlineSession()
        }
    }

    private func updateCommandTarget() {
        model.secondaryPage = showingCalendar || showingSettings || model.journalPage != nil
        OutlineCommandRouter.shared.outlineModel = model.secondaryPage ? nil : model
    }

    private func rememberOutlinePosition() {
        guard !showingCalendar && !showingSettings && model.journalPage == nil else { return }
        model.outlineScrollAnchor = OutlineCommandRouter.shared.outlineAnchor
    }

    private func enterJournal(_ page: JournalPage) {
        guard !model.writingBlocked else { return }
        rememberOutlinePosition()
        let calendar = showingCalendar
        searchReturnFocus = nil
        if page == .search, !calendar, let (id, range) = OutlineCommandRouter.shared.editingSelection,
           model.document.items.contains(where: { $0.id == id }) {
            searchReturnFocus = OutlineFocusRequest(token: UUID(), itemID: id,
                                                     caretOffset: range.location, selectionLength: range.length)
        }
        model.endEditingSession()
        showingCalendar = false
        showingSettings = false
        model.openJournal(page, calendar: calendar)
    }

    private func exitJournal() {
        let session = model.journal
        if model.journalPage == .draft {
            session.rebuild = false
            session.pendingTitles = nil
            session.message = ""
            model.journalPage = .review
            return
        }
        if model.journalPage == .review && session.selectedOnly { session.selectedOnly = false; return }
        let backToCalendar = session.fromCalendar
        let previous = model.journalPage == .search && model.dateKey == session.startDay ? searchReturnFocus : nil
        model.closeJournal()
        showingCalendar = backToCalendar
        searchReturnFocus = nil
        if showingCalendar { refreshCalendar() }
        else if let focus = previous, model.document.items.contains(where: { $0.id == focus.itemID }) {
            requestFocus(itemID: focus.itemID, caretOffset: focus.caretOffset, selectionLength: focus.selectionLength)
        }
    }

    private var resolvedTheme: LocalNoteTheme {
        LocalNoteTheme.resolve(
            preferences: model.appearance,
            systemColorScheme: systemColorScheme
        )
    }

    private var themedDivider: some View {
        Rectangle()
            .fill(resolvedTheme.separator)
            .frame(height: 1)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button(action: { model.navigate(days: -1) }) {
                Image(systemName: "chevron.left").frame(width: 18, height: 18)
            }
            .buttonStyle(PlainButtonStyle())
            .accessibility(label: Text("前一天"))
            .help("前一天")
            Button(action: goToToday) {
                Text(model.heading)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .buttonStyle(PlainButtonStyle())
            .help("回到今天")
            Button(action: { model.navigate(days: 1) }) {
                Image(systemName: "chevron.right").frame(width: 18, height: 18)
            }
            .buttonStyle(PlainButtonStyle())
            .accessibility(label: Text("后一天"))
            .help("后一天")
            Spacer(minLength: 2)
            if !model.isToday || (showingCalendar && calendarMonthDateKey.prefix(7) != model.todayKey.prefix(7)) {
                Button("回到今天", action: goToToday)
                    .buttonStyle(PlainButtonStyle())
                    .foregroundColor(resolvedTheme.accent)
                    .fixedSize()
            }
            Button(action: toggleCalendar) {
                Image(systemName: showingCalendar && !showingSettings ? "calendar.circle.fill" : "calendar")
            }
            .buttonStyle(PlainButtonStyle())
            .help(showingCalendar && !showingSettings ? "返回清单" : "日历、回顾与搜索")
            .accessibility(label: Text(showingCalendar ? "返回清单" : "日历概览"))
            Button(action: toggleSettings) {
                Image(systemName: showingSettings ? "xmark" : "gearshape")
            }
            .buttonStyle(PlainButtonStyle())
            .help(showingSettings ? "返回清单" : "设置")
            .accessibility(label: Text(showingSettings ? "返回清单" : "设置"))
        }
        .foregroundColor(resolvedTheme.primaryText)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var calendarOverview: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: { shiftCalendarMonth(by: -1) }) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(PlainButtonStyle())
                .accessibility(label: Text("上个月"))
                Spacer()
                Text(calendarMonthTitle)
                    .font(.headline)
                Spacer()
                Button(action: { shiftCalendarMonth(by: 1) }) {
                    Image(systemName: "chevron.right")
                }
                .buttonStyle(PlainButtonStyle())
                .accessibility(label: Text("下个月"))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            HStack(spacing: 6) {
                ForEach(Array(["一", "二", "三", "四", "五", "六", "日"].enumerated()), id: \.offset) { entry in
                    Text(entry.element)
                        .font(.caption)
                        .foregroundColor(resolvedTheme.secondaryText)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 14)

            VStack(spacing: 6) {
                ForEach(0..<6, id: \.self) { week in
                    HStack(spacing: 6) {
                        ForEach(Array(calendarDays[(week * 7)..<(week * 7 + 7)]), id: \.dateKey) { day in
                            calendarDayButton(day)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)

            Spacer(minLength: 7)

            HStack(spacing: 6) {
                Text("少")
                ForEach(0..<6, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(activityColor(level: level))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(resolvedTheme.separator.opacity(level == 0 ? 1 : 0), lineWidth: 1)
                        )
                        .frame(width: 14, height: 14)
                }
                Text("多")
                Spacer()
                Text("• 只有记录　颜色越深，完成越多")
            }
            .font(.caption2)
            .foregroundColor(resolvedTheme.secondaryText)
            .padding(.horizontal, 16)
            .padding(.bottom, 9)
            themedDivider
            HStack {
                let dates = DateKey.week(of: model.dateKey)
                Button(dates.contains(model.todayKey) ? "回顾本周" : "回顾该周") { enterJournal(.review) }
                    .help(DateKey.weekTitle(dates))
                Spacer()
                Button("接着做") { enterJournal(.carry) }
                Spacer()
                Button("搜索 ⌘F") { enterJournal(.search) }
            }
            .buttonStyle(PlainButtonStyle())
            .foregroundColor(resolvedTheme.accent)
            .padding(.horizontal, 18).frame(height: 38)
        }
    }

    private func calendarDayButton(_ day: CalendarDay) -> some View {
        let summary = calendarSummaries[day.dateKey]
        let level = summary?.intensityLevel ?? 0
        let isSelected = day.dateKey == model.dateKey
        let isToday = day.dateKey == model.todayKey
        return Button(action: { selectCalendarDay(day.dateKey) }) {
            ZStack {
                RoundedRectangle(cornerRadius: 7)
                    .fill(activityColor(level: level))
                RoundedRectangle(cornerRadius: 7)
                    .stroke(
                        isSelected
                            ? resolvedTheme.accent
                            : resolvedTheme.secondaryText.opacity(isToday ? 0.7 : 0.18),
                        lineWidth: isSelected ? 2 : 1
                    )
                Text("\(day.dayNumber)")
                    .font(.system(size: 12, weight: isSelected || isToday ? .semibold : .regular))
                    .foregroundColor(
                        day.isInDisplayedMonth
                            ? resolvedTheme.activityTextColor(level: level)
                            : resolvedTheme.secondaryText
                    )
                    .opacity(day.isInDisplayedMonth ? 1 : 0.45)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .overlay(Group {
                if calendarLabels[day.dateKey] == "只有记录" {
                    Circle().fill(resolvedTheme.secondaryText).frame(width: 4, height: 4).padding(.bottom, 4)
                } else if calendarLabels[day.dateKey] == "未能读取" {
                    Text("!").font(.caption).foregroundColor(.orange).padding(.bottom, 1)
                }
            }, alignment: .bottom)
        }
        .buttonStyle(PlainButtonStyle())
        .help(activityHelp(for: day, summary: summary))
        .accessibility(label: Text(activityHelp(for: day, summary: summary)))
    }

    private var calendarDays: [CalendarDay] {
        let days = DateKey.monthGrid(containing: calendarMonthDateKey)
        if days.count == 42 { return days }
        return (0..<42).map {
            CalendarDay(dateKey: "invalid-\($0)", dayNumber: $0 + 1, isInDisplayedMonth: false)
        }
    }

    private var calendarMonthTitle: String {
        let parts = calendarMonthDateKey.split(separator: "-")
        guard parts.count >= 2 else { return calendarMonthDateKey }
        return "\(parts[0])年\(Int(parts[1]) ?? 0)月"
    }

    private func activityColor(level: Int) -> Color {
        resolvedTheme.activityColor(level: level)
    }

    private func activityHelp(for day: CalendarDay, summary: DayActivitySummary?) -> String {
        if let label = calendarLabels[day.dateKey], !label.isEmpty { return day.dateKey + " · " + label }
        guard let summary = summary, summary.hasTodos else { return day.dateKey }
        return "\(day.dateKey)：完成 \(summary.completedTodos)/\(summary.totalTodos)"
    }

    private func goToToday() {
        model.navigateToToday()
        showingCalendar = false
    }

    private func toggleSettings() {
        rememberOutlinePosition()
        settingsPane = .overview
        exportMessage = nil
        folderError = false
        if showingSettings { model.discardSettingsDraft() }
        model.returningTo = nil
        model.locatedID = nil
        showingCalendar = false
        showingSettings.toggle()
    }

    private func toggleCalendar() {
        rememberOutlinePosition()
        model.returningTo = nil
        model.locatedID = nil
        if showingSettings {
            model.discardSettingsDraft()
            showingSettings = false
            showingCalendar = true
            calendarMonthDateKey = model.dateKey
            refreshCalendar()
            return
        }
        showingCalendar.toggle()
        if showingCalendar {
            calendarMonthDateKey = model.dateKey
            refreshCalendar()
        }
    }

    private func shiftCalendarMonth(by months: Int) {
        guard let shifted = DateKey.adding(months: months, to: calendarMonthDateKey) else { return }
        calendarMonthDateKey = shifted
        refreshCalendar()
    }

    private func selectCalendarDay(_ dateKey: String) {
        model.navigate(to: dateKey)
        showingCalendar = false
    }

    private func refreshCalendar() {
        let keys = DateKey.monthGrid(containing: calendarMonthDateKey).map(\.dateKey)
        let request = UUID()
        calendarRequest = request
        let reader = JournalReader(model)
        DispatchQueue.global(qos: .userInitiated).async {
            var summaries: [String: DayActivitySummary] = [:]
            var labels: [String: String] = [:]
            for key in keys {
                let state = reader.read(key)
                labels[key] = state.label
                if let day = state.document { summaries[key] = DayActivitySummary(document: day) }
            }
            let result = (summaries, labels)
            DispatchQueue.main.async {
                guard calendarRequest == request else { return }
                calendarSummaries = result.0
                calendarLabels = result.1
            }
        }
    }

    private func revealDataDirectory() {
        do {
            try FileManager.default.createDirectory(at: model.dataDirectory, withIntermediateDirectories: true)
            folderError = !NSWorkspace.shared.open(model.dataDirectory)
        } catch {
            folderError = true
        }
    }

    private var protectedDay: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundColor(.orange)
            Text("无法读取 \(model.dateKey) 的记录").font(.headline)
            Text("原文件已保留。请检查文件或从备份恢复后重试。")
                .foregroundColor(resolvedTheme.secondaryText)
                .multilineTextAlignment(.center)
            HStack {
                Button("在访达中显示数据文件夹", action: revealDataDirectory)
                Button("重新读取", action: model.retryLocalAccess)
            }
            if folderError { Text("无法打开文件夹，请检查访问权限。").foregroundColor(.red) }
            Spacer()
        }
        .padding(.horizontal, 20)
    }

    private func resetOutlineSession() {
        outlineFolds = OutlineFolds()
        activeItemID = nil
        focusRequest = nil
        locatedHighlight = nil
        locationToken = UUID()
        clearSelections()
    }

    private var outline: some View {
        var folds = outlineFolds
        folds.reconcile(with: model.document.items)
        // Scrolling to the first row removes its 10pt inset. Keep the top
        // padding intact unless the user previously scrolled down.
        let entryAnchor = model.outlineScrollAnchor
        return VStack(spacing: 0) {
            if model.document.items.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "checklist")
                        .font(.system(size: 32, weight: .light))
                        .foregroundColor(resolvedTheme.secondaryText)
                    Text(model.emptyTitle).font(.headline)
                    if model.isToday {
                        Text("点菜单栏的清单图标，随时回到这里。")
                            .foregroundColor(resolvedTheme.secondaryText)
                    }
                    Button(action: addAndFocusItem) {
                        Text(model.addTitle)
                            .fontWeight(.medium)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                            .foregroundColor(.white)
                            .background(resolvedTheme.accent.overlay(Color.black.opacity(0.26)))
                            .cornerRadius(7)
                    }
                    .buttonStyle(PlainButtonStyle())
                    if model.isToday {
                        Text("回车新增一项 · Tab 缩进为子项")
                            .font(.caption)
                            .foregroundColor(resolvedTheme.secondaryText)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(folds.visibleItems(in: model.document.items)) { item in
                                outlineRow(item, hiddenCount: folds.hiddenCount(for: item.id))
                                    .id(item.id)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }
                    .onAppear {
                        outlineFolds.reconcile(with: model.document.items)
                        restoreOutlinePosition(proxy, anchor: entryAnchor)
                    }
                    .onChange(of: model.locatedID) { _ in restoreOutlinePosition(proxy, anchor: entryAnchor) }
                    .onChange(of: focusRequest) { request in
                        guard let request = request else { return }
                        proxy.scrollTo(request.itemID)
                    }
                }
            }
        }
        .onChange(of: model.document.items) { items in outlineFolds.reconcile(with: items) }
    }

    private func restoreOutlinePosition(_ proxy: ScrollViewProxy, anchor: UUID?) {
        let located = model.locatedID
        guard let id = located ?? anchor,
              located != nil || id != model.document.items.first?.id,
              model.document.items.contains(where: { $0.id == id }) else { return }
        let date = model.dateKey
        let session = model.outlineSession
        if located != nil {
            clearSelections()
            outlineFolds.reveal(from: id, through: id, in: model.document.items)
        }
        // Wait for newly expanded rows to join the lazy stack before scrolling.
        DispatchQueue.main.async {
            guard model.dateKey == date, model.outlineSession == session, model.locatedID == located else { return }
            proxy.scrollTo(id, anchor: located == nil ? .top : .center)
            guard located != nil else { return }
            let token = UUID()
            locationToken = token
            locatedHighlight = id
            if model.returningTo == .search, let row = model.document.items.first(where: { $0.id == id }),
               model.journalPage == nil, !showingCalendar, !showingSettings {
                requestFocus(itemID: id, caretOffset: row.text.utf16.count)
                announceToVoiceOver("已定位，" + row.text)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                if locationToken == token { locatedHighlight = nil }
            }
        }
    }

    private func outlineRow(_ item: OutlineItem, hiddenCount: Int) -> some View {
        let isSelected = selectedItemIDs.contains(item.id)
        let selectedTextRange = textSelection?.range(for: item, in: model.document.items)
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            Color.clear.frame(width: CGFloat(item.depth * 18), height: 1)
            if item.kind == .checkbox {
                Button(action: {
                    clearSelections()
                    if item.checked { outlineFolds.expand(item.id) }
                    model.toggleCompletion(id: item.id)
                }) {
                    Image(systemName: item.checked ? "checkmark.square.fill" : "square")
                        .foregroundColor(item.checked ? resolvedTheme.accent : resolvedTheme.secondaryText)
                }
                .buttonStyle(PlainButtonStyle())
                .accessibility(label: Text(item.text.isEmpty ? "待办" : item.text))
                .accessibility(value: Text(item.checked ? "已完成" : "未完成"))
            } else {
                Text(model.displayPrefix(for: item))
                    .frame(width: 24, alignment: .trailing)
                    .foregroundColor(resolvedTheme.secondaryText)
            }
            ZStack {
                OutlineEditorField(
                    itemID: item.id,
                    kind: item.kind,
                    isStruck: item.isStruck,
                    textColor: item.isStruck
                        ? resolvedTheme.completedTextNSColor
                        : resolvedTheme.themeID == .systemNative
                            ? NSColor.labelColor
                            : resolvedTheme.primaryTextNSColor,
                    insertionPointColor: resolvedTheme.accentNSColor,
                    text: model.itemBinding(id: item.id),
                    focusRequest: focusRequest,
                    onCommit: { selection in
                        commitAndFocus(itemID: item.id, replacingUTF16Range: selection)
                    },
                    onDeleteEmpty: { deleteAndFocus(item.id) },
                    onExitStructuredItem: { model.exitStructuredItem(id: item.id) },
                    onApplyTypingShortcut: { kind in
                        model.applyTypingShortcut(id: item.id, kind: kind)
                    },
                    onMoveVertical: { direction, caretOffset in
                        moveFocus(from: item.id, direction: direction, caretOffset: caretOffset)
                    },
                    onMoveBranch: { direction in moveBranch(item, direction: direction) },
                    rowCommands: { rowCommands(for: item) },
                    onDisclose: { discloseBeforeEditing(item.id) },
                    onExtendSelection: { direction in
                        extendSelection(from: item.id, direction: direction)
                    },
                    onUndo: { caretOffset in
                        performHistory(.undo, from: item.id, caretOffset: caretOffset)
                    },
                    onRedo: { caretOffset in
                        performHistory(.redo, from: item.id, caretOffset: caretOffset)
                    },
                    onIndent: { changeLevel(item.id, indenting: true) },
                    onOutdent: { changeLevel(item.id, indenting: false) },
                    onToggleStrike: { toggleStrike(for: item.id) },
                    crossRowSelection: selectedTextRange,
                    onSelectRow: { extending in
                        clearTextSelection()
                        selectRow(item.id, extending: extending)
                    },
                    onClearTextSelection: clearSelections,
                    onDragTextSelection: updateTextSelection,
                    onCopySelection: copySelection,
                    onDeleteSelection: deleteSelection,
                    onPasteItems: { items, selection in
                        paste(items: items, replacing: item.id, selection: selection)
                    },
                    onTextChange: clearSelections,
                    onBeginEditing: {
                        activeItemID = item.id
                        focusRequest = nil
                        model.beginEditing(id: item.id)
                    },
                    onEndEditing: { model.endEditing(id: item.id) }
                )
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            }
            if hiddenCount > 0 {
                Button("▸ 已收起 \(hiddenCount) 行") { outlineFolds.expand(item.id) }
                    .font(.caption)
                    .foregroundColor(resolvedTheme.secondaryText)
                    .buttonStyle(PlainButtonStyle())
                    .fixedSize()
                    .help("展开这 \(hiddenCount) 行")
                    .accessibility(label: Text("展开已收起的 \(hiddenCount) 行"))
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(locatedHighlight == item.id ? resolvedTheme.accent.opacity(0.24)
                      : isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
        )
        .contentShape(Rectangle())
        .help("Tab 缩进 · Shift-Tab 减少层级 · 右键或 ⇧F10 查看行菜单")
        .contextMenu { OutlineRowAction.buttons(rowCommands(for: item)) }
    }

    private var hasCrossRowSelection: Bool { textSelection != nil || !selectedItemIDs.isEmpty }

    private func rowCommands(for item: OutlineItem) -> [OutlineRowAction] {
        let id = item.id
        let items = model.document.items
        let input = OutlineBranchInput.current(in: items)
        let canMove = input.allowsMoving(crossRow: hasCrossRowSelection)
        var commands: [OutlineRowAction] = []
        if hasCrossRowSelection {
            commands.append(OutlineRowAction("复制所选内容") { _ = copySelection() })
            commands.append(.divider)
        }
        if outlineFolds.hiddenCount(for: id) > 0 {
            commands.append(OutlineRowAction("展开") { outlineFolds.expand(id) })
        } else if OutlineBranches.canFold(in: items, id: id) {
            commands.append(OutlineRowAction("折叠已完成分支", enabled: !input.isComposing) {
                guard !OutlineBranchInput.current(in: model.document.items).isComposing,
                      outlineFolds.fold(id: id, in: model.document.items) else { return }
                clearSelections()
                // Never leave an invisible field editor as first responder.
                if let active = activeItemID, !outlineFolds.visibleItems(in: model.document.items).contains(where: { $0.id == active }) {
                    requestFocus(itemID: id, caretOffset: item.text.utf16.count)
                }
            })
        }
        if model.dateKey < model.todayKey, item.kind == .checkbox, !item.isStruck,
           !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            commands.append(OutlineRowAction("续做到今天…", enabled: !input.isComposing) {
                rememberOutlinePosition()
                model.openCarry(from: id)
            })
        }
        if let source = item.origin?.source {
            commands.append(OutlineRowAction("查看来源 · \(source.dateKey)", enabled: !input.isComposing) {
                rememberOutlinePosition()
                model.openSource(of: id)
            })
        }
        commands.append(OutlineRowAction("增加层级", enabled: !input.isComposing) { changeLevel(id, indenting: true) })
        commands.append(OutlineRowAction("减少层级", enabled: !input.isComposing) { changeLevel(id, indenting: false) })
        for direction in [-1, 1] {
            let title = direction < 0 ? "整组上移    ⌃⌘↑" : "整组下移    ⌃⌘↓"
            let enabled = canMove && OutlineBranches.canMove(in: items, id: id, direction: direction)
            commands.append(OutlineRowAction(title, enabled: enabled) { moveBranch(item, direction: direction) })
        }
        commands.append(OutlineRowAction(strikeActionTitle(for: id)) { toggleStrike(for: id) })
        let kinds: [(String, OutlineItemKind)] = [("复选框", .checkbox), ("编号", .numbered), ("项目符号", .bullet), ("正文", .text)]
        commands.append(OutlineRowAction("行类型", enabled: !input.isComposing, children: kinds.map { title, kind in
            OutlineRowAction(title) {
                if !discloseBeforeEditing(id) { model.changeKind(id: id, kind: kind) }
            }
        }))
        commands.append(.divider)
        commands.append(OutlineRowAction("删除", enabled: !input.isComposing) { deleteAndFocus(id) })
        return commands
    }

    private func moveBranch(_ item: OutlineItem, direction: Int) {
        let input = OutlineBranchInput.current(in: model.document.items)
        guard input.allowsMoving(crossRow: hasCrossRowSelection),
              model.moveBranch(id: item.id, direction: direction) else { return }
        let range = input.itemID == item.id ? input.range : NSRange(location: item.text.utf16.count, length: 0)
        requestFocus(itemID: item.id, caretOffset: range.location, selectionLength: range.length)
    }

    private func changeLevel(_ id: UUID, indenting: Bool) {
        guard !outlineFolds.discloseBeforeChanging(ids: [id], in: model.document.items, indenting: indenting) else { return }
        if indenting { model.indent(id: id) } else { model.outdent(id: id) }
    }

    private func discloseBeforeEditing(_ id: UUID) -> Bool {
        var ids = selectedItemIDs
        ids.insert(id)
        if let selection = textSelection {
            let items = model.document.items
            if let a = items.firstIndex(where: { $0.id == selection.anchor.itemID }),
               let b = items.firstIndex(where: { $0.id == selection.extent.itemID }) {
                ids.formUnion(items[min(a, b)...max(a, b)].map(\.id))
            }
        }
        return outlineFolds.discloseBeforeChanging(ids: ids, in: model.document.items)
    }

    private func addAndFocusItem() {
        clearSelections()
        guard let id = model.addItem() else { return }
        requestFocus(itemID: id, caretOffset: 0)
    }

    private func addPeerAndFocus(after id: UUID) {
        clearSelections()
        guard let insertedID = model.addPeer(after: id) else { return }
        requestFocus(itemID: insertedID, caretOffset: 0)
    }

    private func commitAndFocus(itemID: UUID, replacingUTF16Range selection: NSRange) {
        if outlineFolds.hiddenCount(for: itemID) > 0 {
            addPeerAndFocus(after: itemID)
            return
        }
        if let item = model.document.items.first(where: { $0.id == itemID }),
           (selection.location < item.text.utf16.count || selection.length > 0),
           discloseBeforeEditing(itemID) { return }
        clearSelections()
        guard let insertedID = model.commitItem(
            id: itemID,
            replacingUTF16Range: selection
        ) else { return }
        requestFocus(itemID: insertedID, caretOffset: 0)
    }

    private func moveFocus(from id: UUID, direction: Int, caretOffset: Int) {
        clearSelections()
        let visible = outlineFolds.visibleItems(in: model.document.items)
        guard let index = visible.firstIndex(where: { $0.id == id }) else { return }
        let targetIndex = index + direction
        guard visible.indices.contains(targetIndex) else { return }
        requestFocus(itemID: visible[targetIndex].id, caretOffset: caretOffset)
    }

    private var selectedItemIDs: Set<UUID> {
        guard let anchorID = selectionAnchorID,
              let extentID = selectionExtentID,
              anchorID != extentID,
              let anchorIndex = model.document.items.firstIndex(where: { $0.id == anchorID }),
              let extentIndex = model.document.items.firstIndex(where: { $0.id == extentID }) else {
            return []
        }
        let lowerBound = min(anchorIndex, extentIndex)
        let upperBound = max(anchorIndex, extentIndex)
        return Set(model.document.items[lowerBound...upperBound].map(\.id))
    }

    private func selectRow(_ id: UUID, extending: Bool) {
        guard extending else {
            clearRowSelection()
            return
        }
        let anchor = selectionAnchorID ?? activeItemID ?? id
        outlineFolds.reveal(from: anchor, through: id, in: model.document.items)
        selectionAnchorID = anchor
        selectionExtentID = id
    }

    private func extendSelection(from id: UUID, direction: Int) {
        guard let index = model.document.items.firstIndex(where: { $0.id == id }) else { return }
        let targetIndex = index + direction
        guard model.document.items.indices.contains(targetIndex) else { return }
        let target = model.document.items[targetIndex]
        let anchor = selectionAnchorID ?? id
        outlineFolds.reveal(from: anchor, through: target.id, in: model.document.items)
        selectionAnchorID = anchor
        selectionExtentID = target.id
        requestFocus(itemID: target.id, caretOffset: direction < 0 ? target.text.utf16.count : 0)
    }

    private func toggleStrike(for id: UUID) {
        let ids = selectedItemIDs
        if ids.count > 1, ids.contains(id) {
            model.toggleStrike(ids: ids)
        } else {
            model.toggleStrike(id: id)
        }
    }

    private func strikeActionTitle(for id: UUID) -> String {
        let ids = selectedItemIDs
        guard ids.count > 1, ids.contains(id) else {
            return model.document.items.first(where: { $0.id == id })?.manualStrikethrough == true
                ? "取消划线" : "划线"
        }
        let selected = model.document.items.filter { ids.contains($0.id) }
        return selected.allSatisfy(\.manualStrikethrough) ? "取消所选划线" : "为所选项划线"
    }

    private func clearRowSelection() {
        selectionAnchorID = nil
        selectionExtentID = nil
    }

    private func updateTextSelection(
        _ anchor: OutlineTextPosition,
        _ extent: OutlineTextPosition
    ) {
        guard anchor.itemID != extent.itemID else {
            textSelection = nil
            return
        }
        clearRowSelection()
        outlineFolds.reveal(from: anchor.itemID, through: extent.itemID, in: model.document.items)
        textSelection = OutlineTextSelection(anchor: anchor, extent: extent)
    }

    private func clearTextSelection() {
        textSelection = nil
    }

    private func clearSelections() {
        clearRowSelection()
        clearTextSelection()
    }

    private func copySelection(_ activeSelection: NSRange? = nil) -> Bool {
        let value: String?
        let items: [OutlineItem]?
        if let textSelection = textSelection {
            value = textSelection.text(in: model.document.items)
            items = textSelection.items(in: model.document.items)
        } else {
            let ids = selectedItemIDs
            if ids.count > 1 {
                let selectedItems = model.document.items.filter { ids.contains($0.id) }
                value = selectedItems.map(\.text).joined(separator: "\n")
                items = selectedItems
            } else if let activeItemID = activeItemID,
                      let item = model.document.items.first(where: { $0.id == activeItemID }),
                      activeSelection == NSRange(location: 0, length: item.text.utf16.count) {
                value = item.text
                items = [item]
            } else {
                value = nil
                items = nil
            }
        }
        guard let value = value, let items = items else { return false }
        return OutlineClipboard.write(items: items, plainText: value, to: .general)
    }

    private func deleteSelection() -> Bool {
        let items = model.document.items
        var ranges: [UUID: NSRange] = [:]
        if let textSelection = textSelection {
            for item in items {
                if let range = textSelection.range(for: item, in: items) {
                    ranges[item.id] = range
                }
            }
        } else {
            let ids = selectedItemIDs
            for item in items where ids.contains(item.id) {
                ranges[item.id] = NSRange(location: 0, length: item.text.utf16.count)
            }
        }
        guard ranges.count > 1,
              let firstIndex = items.firstIndex(where: { ranges[$0.id] != nil }) else { return false }
        clearSelections()
        guard model.deleteSelectedText(ranges: ranges) else { return false }
        let remaining = model.document.items
        if !remaining.isEmpty {
            let target = remaining[min(firstIndex, remaining.count - 1)]
            requestFocus(itemID: target.id, caretOffset: ranges[target.id]?.location ?? 0)
        } else {
            focusRequest = nil
        }
        return true
    }

    private func paste(items: [OutlineItem], replacing itemID: UUID, selection: NSRange) -> Bool {
        if discloseBeforeEditing(itemID) { return true }
        clearSelections()
        guard let result = model.paste(
            items: items,
            replacing: itemID,
            utf16Range: selection
        ) else { return false }
        requestFocus(itemID: result.itemID, caretOffset: result.caretOffset)
        return true
    }

    private func performHistory(
        _ direction: OutlineHistoryDirection,
        from itemID: UUID,
        caretOffset: Int
    ) -> OutlineHistoryFocus? {
        let previousItems = model.document.items
        let previousIndex = previousItems.firstIndex(where: { $0.id == itemID })
        let changed = direction == .undo ? model.undo() : model.redo()
        if changed {
            clearSelections()
            outlineFolds.reconcile(with: model.document.items)
        }
        guard changed, !model.document.items.isEmpty else {
            if model.document.items.isEmpty { focusRequest = nil }
            return nil
        }

        let previousIDs = Set(previousItems.map(\.id))
        let addedItems = model.document.items.filter { !previousIDs.contains($0.id) }
        let target: OutlineItem?
        if direction == .redo, let added = addedItems.first {
            target = added
        } else if let existing = model.document.items.first(where: { $0.id == itemID }) {
            target = existing
        } else {
            let fallbackIndex = min(max(0, (previousIndex ?? 1) - 1), model.document.items.count - 1)
            target = model.document.items[fallbackIndex]
        }
        guard let target = target else { return nil }
        let resolvedOffset = min(max(0, caretOffset), target.text.utf16.count)
        requestFocus(itemID: target.id, caretOffset: resolvedOffset)
        return OutlineHistoryFocus(itemID: target.id, caretOffset: resolvedOffset, text: target.text)
    }

    private func deleteAndFocus(_ id: UUID) {
        guard !discloseBeforeEditing(id) else { return }
        clearSelections()
        let items = outlineFolds.visibleItems(in: model.document.items)
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let previous = index > 0 ? items[index - 1] : nil
        let rootDepth = items[index].depth
        var nextIndex = index + 1
        while nextIndex < items.count && items[nextIndex].depth > rootDepth {
            nextIndex += 1
        }
        let next = nextIndex < items.count ? items[nextIndex] : nil
        model.delete(id: id)
        if let previous = previous {
            requestFocus(itemID: previous.id, caretOffset: previous.text.utf16.count)
        } else if let next = next {
            requestFocus(itemID: next.id, caretOffset: 0)
        }
    }

    private func requestFocus(itemID: UUID, caretOffset: Int, selectionLength: Int = 0) {
        outlineFolds.reveal(from: itemID, through: itemID, in: model.document.items)
        focusRequest = OutlineFocusRequest(
            token: UUID(),
            itemID: itemID,
            caretOffset: max(0, caretOffset),
            selectionLength: selectionLength
        )
    }

    private func copyMarkdown() {
        guard let day = DayExport(model) else { return }
        exportMessage = day.copy(to: .general) ? "已复制当天的 Markdown" : "复制失败，请重试"
    }

    private func exportMarkdown() {
        guard let day = DayExport(model) else { return }
        let key = day.dateKey
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(key).md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try day.write(to: url)
                exportMessage = "已导出 \(key) 的记录"
            } catch {
                exportMessage = "导出失败，请检查目标文件夹的权限"
            }
        }
    }

    private func settingsLink(_ title: String, icon: String, detail: String = "", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).frame(width: 18).foregroundColor(resolvedTheme.accent)
                Text(title)
                Spacer()
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundColor(resolvedTheme.secondaryText)
                    Image(systemName: "chevron.right").font(.caption).foregroundColor(resolvedTheme.secondaryText)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }

    private var settingsOverview: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("本地数据").font(.headline)
            Text("记录按日保存在本机。日文件和备份未加密。")
                .font(.caption)
                .foregroundColor(resolvedTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                settingsLink("在访达中显示数据文件夹", icon: "folder", action: revealDataDirectory)
                themedDivider
                settingsLink("复制当天为 Markdown", icon: "doc.on.doc", action: copyMarkdown)
                    .disabled(!model.canExportDay)
                themedDivider
                settingsLink("导出当天为 .md 文件…", icon: "square.and.arrow.up", action: exportMarkdown)
                    .disabled(!model.canExportDay)
                themedDivider
                settingsLink("批量导出与备份", icon: "archivebox", detail: "导出与恢复") { settingsPane = .archive }
            }
            .background(resolvedTheme.surface)
            .cornerRadius(9)
            if folderError {
                Text("无法打开数据文件夹，请检查访问权限。").foregroundColor(.red).font(.caption)
            }
            if let message = exportMessage {
                Text(message).font(.caption).foregroundColor(resolvedTheme.secondaryText)
            } else if !model.canExportDay {
                Text(model.isReadOnly ? "记录无法读取，已暂停导出。" : "这一天还没有可导出的记录。")
                    .font(.caption).foregroundColor(resolvedTheme.secondaryText)
            }
            Text("偏好设置").font(.headline).padding(.top, 10)
            VStack(spacing: 0) {
                settingsLink("外观", icon: "paintpalette", detail: model.appearance.mode.title) {
                    settingsPane = .appearance
                }
                themedDivider
                settingsLink("Notion 同步 · 实验功能", icon: "arrow.triangle.2.circlepath",
                             detail: model.syncEnabled ? "已启用" : (model.syncPaused ? "已暂停" : "未启用")) {
                    settingsPane = .notion
                }
                themedDivider
                settingsLink("快记快捷键", icon: "keyboard", detail: model.quickCapture.shortcutLabel) {
                    settingsPane = .quickCapture
                }
            }
            .background(resolvedTheme.surface)
            .cornerRadius(9)
        }
    }

    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if settingsPane == .overview {
                    settingsOverview
                } else {
                    Button(action: {
                        model.discardSettingsDraft()
                        settingsPane = .overview
                    }) {
                        Label("返回设置", systemImage: "chevron.left")
                    }
                    .buttonStyle(PlainButtonStyle())
                    .foregroundColor(resolvedTheme.accent)
                    if settingsPane == .quickCapture {
                        QuickCaptureSettings(controller: model.quickCapture)
                    } else if settingsPane == .appearance {
                        appearanceSettingsSection
                    } else {
                        notionSettingsSection
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.vertical, settingsPane == .appearance ? 10 : 18)
        }
        .id(settingsPane)
    }

    private var appearanceSettingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("外观")
                .font(.headline)

            Picker(
                "显示模式",
                selection: Binding(
                    get: { model.appearance.mode },
                    set: model.setAppearanceMode
                )
            ) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(SegmentedPickerStyle())
            .labelsHidden()
            .accessibility(label: Text("显示模式"))

            Text("主题")
                .font(.caption)
                .foregroundColor(resolvedTheme.secondaryText)

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())],
                spacing: 8
            ) {
                ForEach(ThemeID.allCases) { themeID in
                    Button(action: { model.setTheme(themeID) }) {
                        ThemePreviewTile(
                            themeID: themeID,
                            accentID: model.appearance.accent,
                            isSelected: model.appearance.theme == themeID
                        )
                    }
                    .buttonStyle(PlainButtonStyle())
                    .accessibility(label: Text("\(themeID.title)主题"))
                    .accessibility(value: Text(model.appearance.theme == themeID ? "已选择" : "未选择"))
                    .help("切换到\(themeID.title)主题")
                }
            }

            Text("强调色")
                .font(.caption)
                .foregroundColor(resolvedTheme.secondaryText)

            HStack(spacing: 12) {
                ForEach(AccentID.allCases) { accentID in
                    accentButton(accentID)
                }
                Spacer(minLength: 0)
            }

            Button(action: model.resetAppearance) {
                Text("恢复默认")
            }
            .buttonStyle(PlainButtonStyle())
            .foregroundColor(
                model.appearance == .standard
                    ? resolvedTheme.secondaryText
                    : resolvedTheme.accent
            )
            .disabled(model.appearance == .standard)
            .help("恢复跟随系统、系统原生主题和蓝色强调色")
        }
    }

    private func accentButton(_ accentID: AccentID) -> some View {
        let isSelected = model.appearance.accent == accentID
        let swatchColor = Color(
            LocalNoteTheme.accentColor(accentID, colorScheme: resolvedTheme.colorScheme)
        )
        return Button(action: { model.setAccent(accentID) }) {
            ZStack {
                Circle()
                    .fill(swatchColor)
                    .frame(width: 22, height: 22)
                if isSelected {
                    Circle()
                        .stroke(resolvedTheme.background, lineWidth: 2)
                        .frame(width: 24, height: 24)
                    Circle()
                        .stroke(swatchColor, lineWidth: 2)
                        .frame(width: 28, height: 28)
                }
            }
            .frame(width: 28, height: 28)
            .contentShape(Circle())
        }
        .buttonStyle(PlainButtonStyle())
        .accessibility(label: Text("\(accentID.title)强调色"))
        .accessibility(value: Text(isSelected ? "已选择" : "未选择"))
        .help("使用\(accentID.title)强调色")
    }

    private var notionSettingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Notion 同步 · 实验功能")
                .font(.headline)
            Text("启用后将自动同步当前日期，并整页写回 Markdown。请使用专用页面，先备份重要内容。Token 保存在钥匙串。")
                .font(.caption)
                .foregroundColor(resolvedTheme.secondaryText)
            Text("页面 ID 或 URL")
                .font(.caption)
            TextField("Notion 页面 ID", text: $model.notionPageID)
                .textFieldStyle(RoundedBorderTextFieldStyle())
                .background(resolvedTheme.surface)
            Text("Token")
                .font(.caption)
            SecureField("ntn_…", text: $model.notionToken)
                .textFieldStyle(RoundedBorderTextFieldStyle())
                .background(resolvedTheme.surface)
            HStack {
                if model.syncEnabled {
                    Button("停用同步", action: model.disableSync)
                } else {
                    Button("仅保存设置") { model.saveSettings() }
                }
                if !model.syncEnabled || model.hasSettingsDraft {
                    Button(model.syncEnabled ? "应用并同步" : "启用同步") {
                        if model.saveSettings(enableSync: true) { model.syncNow() }
                    }
                }
                if model.hasSettingsDraft {
                    Button("取消", action: model.discardSettingsDraft)
                }
            }
            if model.hasSettingsDraft {
                Text("未应用的更改不会用于同步。关闭设置将放弃更改。").font(.caption)
            } else if model.syncPaused {
                Text("配置已保留，同步已暂停。点“启用同步”后才会联网。").font(.caption)
            } else if !model.syncEnabled {
                Text("仅保存设置不会联网。").font(.caption)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            if model.saveFailed {
                HStack {
                    Text(model.damagedDuringEdit
                         ? "请先导出草稿，将原文件移到安全位置后重试。"
                         : "请先导出草稿，检查磁盘空间和权限后重试。")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("数据文件夹", action: revealDataDirectory)
                    if model.canExportDay { Button("导出草稿", action: exportMarkdown) }
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
            }
            if let choice = conflictChoice, model.syncState == .conflict, !showingSettings {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(model.dateKey) · " + (choice == .pull ? "用 Notion 覆盖本地" : "用本地覆盖 Notion"))
                        .font(.headline)
                    Text("将先在本机备份双方当天的内容，再用所选版本覆盖另一方。操作无法用撤销键恢复。")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("取消") { conflictChoice = nil }
                        Button("确认覆盖") {
                            // Commit the field editor before choosing a version. A newly
                            // committed edit invalidates this conflict in the model.
                            if let window = NSApp.keyWindow {
                                guard window.makeFirstResponder(nil) else { return }
                                model.endEditingSession()
                            }
                            conflictChoice = nil
                            if choice == .pull { model.resolveConflictUsingNotion() }
                            else { model.resolveConflictUsingLocal() }
                        }
                    }
                }
                .padding(14)
            } else {
                statusBar
            }
        }
    }

    private var statusBar: some View {
        HStack {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
            if let notice = model.continuationNotice, !model.saveFailed && model.syncState != .conflict {
                Text(notice).font(.caption).lineLimit(1)
                if notice.hasPrefix("已添加") {
                    Button("撤销") { _ = model.undo() }.buttonStyle(PlainButtonStyle()).foregroundColor(resolvedTheme.accent)
                } else {
                    Button("知道了") { model.continuationNotice = nil }.buttonStyle(PlainButtonStyle())
                }
            } else {
                Text(model.statusLabel)
                .font(.caption)
                .lineLimit(1)
                .foregroundColor(resolvedTheme.secondaryText)
            }
            Spacer()
            if model.saveFailed {
                Button("重试保存", action: model.retryLocalAccess)
            }
            if showingSettings {
                Button("退出 Local Note") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(PlainButtonStyle())
                    .foregroundColor(.red)
            } else if !model.isReadOnly && !model.saveFailed {
                if model.syncState == .conflict {
                    Button("保留 Notion") { conflictChoice = .pull }
                    Button("保留本地") { conflictChoice = .push }
                } else {
                    if !showingCalendar {
                        Button(action: addAndFocusItem) {
                            Image(systemName: "plus")
                        }
                        .buttonStyle(PlainButtonStyle())
                        .help("添加事项")
                        .accessibility(label: Text("添加事项"))
                    }
                    if model.syncEnabled {
                        Button(action: { model.syncNow() }) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(PlainButtonStyle())
                        .disabled(model.syncState == .syncing)
                        .help("立即同步")
                        .accessibility(label: Text("立即同步"))
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusColor: Color {
        switch model.syncState {
        case .synced: return .green
        case .syncing, .saving: return .orange
        case .conflict, .error: return .red
        case .notConfigured, .idle: return resolvedTheme.secondaryText
        }
    }
}

private struct ThemePreviewTile: View {
    let themeID: ThemeID
    let accentID: AccentID
    let isSelected: Bool

    private var lightTheme: LocalNoteTheme {
        LocalNoteTheme.resolve(
            preferences: AppearancePreferences(mode: .light, theme: themeID, accent: accentID),
            systemColorScheme: .light
        )
    }

    private var darkTheme: LocalNoteTheme {
        LocalNoteTheme.resolve(
            preferences: AppearancePreferences(mode: .dark, theme: themeID, accent: accentID),
            systemColorScheme: .dark
        )
    }

    var body: some View {
        VStack(spacing: 5) {
            ZStack(alignment: .bottomTrailing) {
                HStack(spacing: 0) {
                    miniOutline(theme: lightTheme)
                    miniOutline(theme: darkTheme)
                }
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(isSelected ? lightTheme.accent : lightTheme.separator, lineWidth: isSelected ? 2 : 1)
                )

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundColor(lightTheme.accent)
                        .background(Circle().fill(lightTheme.background))
                        .padding(5)
                }
            }
            .frame(height: 104)

            Text(themeID.title)
                .font(.caption)
        }
        .contentShape(Rectangle())
    }

    private func miniOutline(theme: LocalNoteTheme) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 3) {
                Image(systemName: "chevron.left")
                Text("20260819")
                    .font(.system(size: 5, weight: .semibold))
                Image(systemName: "chevron.right")
                Spacer(minLength: 1)
                Image(systemName: "calendar")
                Image(systemName: "gearshape")
            }
            .font(.system(size: 5, weight: .semibold))
            .foregroundColor(theme.primaryText.opacity(0.85))

            Rectangle()
                .fill(theme.separator)
                .frame(height: 1)

            HStack(spacing: 4) {
                Image(systemName: "square")
                    .font(.system(size: 7))
                Capsule().frame(width: 34, height: 3)
            }
            ForEach(0..<2, id: \.self) { index in
                HStack(spacing: 4) {
                    Image(systemName: index == 1 ? "checkmark.square.fill" : "square")
                        .font(.system(size: 7))
                        .foregroundColor(index == 1 ? theme.accent : theme.secondaryText)
                    Capsule()
                        .frame(width: CGFloat(28 + index * 8), height: 3)
                        .foregroundColor(theme.secondaryText.opacity(index == 1 ? 0.65 : 0.9))
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                ForEach(1..<6, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(theme.activityColor(level: level))
                        .frame(width: 8, height: 5)
                }
            }
        }
        .foregroundColor(theme.secondaryText)
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(theme.background)
    }
}

private struct OutlineFocusRequest: Equatable {
    let token: UUID
    let itemID: UUID
    let caretOffset: Int
    let selectionLength: Int
}

struct OutlineTextPosition: Equatable {
    let itemID: UUID
    let utf16Offset: Int
}

struct OutlineTextSelection: Equatable {
    let anchor: OutlineTextPosition
    let extent: OutlineTextPosition

    func range(for item: OutlineItem, in items: [OutlineItem]) -> NSRange? {
        guard anchor.itemID != extent.itemID,
              let anchorIndex = items.firstIndex(where: { $0.id == anchor.itemID }),
              let extentIndex = items.firstIndex(where: { $0.id == extent.itemID }),
              let itemIndex = items.firstIndex(where: { $0.id == item.id }) else { return nil }
        let lowerIndex = min(anchorIndex, extentIndex)
        let upperIndex = max(anchorIndex, extentIndex)
        guard (lowerIndex...upperIndex).contains(itemIndex) else { return nil }

        let length = item.text.utf16.count
        let anchorOffset = min(max(0, anchor.utf16Offset), items[anchorIndex].text.utf16.count)
        let extentOffset = min(max(0, extent.utf16Offset), items[extentIndex].text.utf16.count)
        if anchorIndex < extentIndex {
            if itemIndex == anchorIndex {
                return NSRange(location: anchorOffset, length: length - anchorOffset)
            }
            if itemIndex == extentIndex {
                return NSRange(location: 0, length: extentOffset)
            }
        } else {
            if itemIndex == extentIndex {
                return NSRange(location: extentOffset, length: length - extentOffset)
            }
            if itemIndex == anchorIndex {
                return NSRange(location: 0, length: anchorOffset)
            }
        }
        return NSRange(location: 0, length: length)
    }

    func text(in items: [OutlineItem]) -> String? {
        guard let anchorIndex = items.firstIndex(where: { $0.id == anchor.itemID }),
              let extentIndex = items.firstIndex(where: { $0.id == extent.itemID }),
              anchorIndex != extentIndex else { return nil }
        let lowerIndex = min(anchorIndex, extentIndex)
        let upperIndex = max(anchorIndex, extentIndex)
        return items[lowerIndex...upperIndex].map { item in
            guard let range = range(for: item, in: items) else { return "" }
            return (item.text as NSString).substring(with: range)
        }.joined(separator: "\n")
    }

    func items(in items: [OutlineItem]) -> [OutlineItem]? {
        guard let anchorIndex = items.firstIndex(where: { $0.id == anchor.itemID }),
              let extentIndex = items.firstIndex(where: { $0.id == extent.itemID }),
              anchorIndex != extentIndex else { return nil }
        let lowerIndex = min(anchorIndex, extentIndex)
        let upperIndex = max(anchorIndex, extentIndex)
        return items[lowerIndex...upperIndex].compactMap { item in
            guard let range = range(for: item, in: items) else { return nil }
            var fragment = item
            fragment.text = (item.text as NSString).substring(with: range)
            return fragment
        }
    }
}

enum OutlineClipboard {
    static let pasteboardType = NSPasteboard.PasteboardType("dev.sealdot.local-note.outline-items")

    private struct Payload: Codable {
        let version: Int
        let items: [OutlineItem]
    }

    static func write(items: [OutlineItem], plainText: String, to pasteboard: NSPasteboard) -> Bool {
        guard !items.isEmpty,
              let data = try? JSONEncoder().encode(Payload(version: 1, items: items)) else { return false }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(plainText, forType: .string)
        pasteboardItem.setData(data, forType: pasteboardType)
        pasteboard.clearContents()
        return pasteboard.writeObjects([pasteboardItem])
    }

    static func read(from pasteboard: NSPasteboard) -> [OutlineItem]? {
        guard let data = pasteboard.data(forType: pasteboardType),
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.version == 1,
              !payload.items.isEmpty else { return nil }
        return payload.items
    }
}

private enum OutlineHistoryDirection {
    case undo
    case redo
}

private struct OutlineHistoryFocus {
    let itemID: UUID
    let caretOffset: Int
    let text: String
}

private struct OutlineEditorField: NSViewRepresentable {
    let itemID: UUID
    let kind: OutlineItemKind
    let isStruck: Bool
    let textColor: NSColor
    let insertionPointColor: NSColor
    @Binding var text: String
    let focusRequest: OutlineFocusRequest?
    let onCommit: (NSRange) -> Void
    let onDeleteEmpty: () -> Void
    let onExitStructuredItem: () -> Void
    let onApplyTypingShortcut: (OutlineItemKind) -> Void
    let onMoveVertical: (_ direction: Int, _ caretOffset: Int) -> Void
    let onMoveBranch: (Int) -> Void
    let rowCommands: () -> [OutlineRowAction]
    let onDisclose: () -> Bool
    let onExtendSelection: (_ direction: Int) -> Void
    let onUndo: (_ caretOffset: Int) -> OutlineHistoryFocus?
    let onRedo: (_ caretOffset: Int) -> OutlineHistoryFocus?
    let onIndent: () -> Void
    let onOutdent: () -> Void
    let onToggleStrike: () -> Void
    let crossRowSelection: NSRange?
    let onSelectRow: (_ extending: Bool) -> Void
    let onClearTextSelection: () -> Void
    let onDragTextSelection: (_ anchor: OutlineTextPosition, _ extent: OutlineTextPosition) -> Void
    let onCopySelection: (NSRange?) -> Bool
    let onDeleteSelection: () -> Bool
    let onPasteItems: (_ items: [OutlineItem], _ selection: NSRange) -> Bool
    let onTextChange: () -> Void
    let onBeginEditing: () -> Void
    let onEndEditing: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = OutlineTextField()
        field.identifier = NSUserInterfaceItemIdentifier(itemID.uuidString)
        field.placeholderString = "待办事项"
        field.textColor = textColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = false
        field.maximumNumberOfLines = 0
        field.lineBreakMode = .byWordWrapping
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.allowsEditingTextAttributes = true
        field.delegate = context.coordinator
        field.onToggleStrike = onToggleStrike
        field.onMoveBranch = onMoveBranch
        field.rowCommands = rowCommands
        field.onDisclose = onDisclose
        field.onCutSelection = { [weak field, weak coordinator = context.coordinator] editor in
            guard let field = field, let coordinator = coordinator else { return false }
            return coordinator.cutSelection(in: field, editor: editor)
        }
        field.onUndo = onUndo
        field.onRedo = onRedo
        field.onBeginEditing = onBeginEditing
        field.onEndEditing = onEndEditing
        field.onSelectRow = onSelectRow
        field.onClearTextSelection = onClearTextSelection
        field.onDragTextSelection = onDragTextSelection
        field.onCopySelection = onCopySelection
        field.onPasteItems = onPasteItems
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        field.identifier = NSUserInterfaceItemIdentifier(itemID.uuidString)
        (field as? OutlineTextField)?.onToggleStrike = onToggleStrike
        (field as? OutlineTextField)?.onMoveBranch = onMoveBranch
        (field as? OutlineTextField)?.rowCommands = rowCommands
        (field as? OutlineTextField)?.onDisclose = onDisclose
        (field as? OutlineTextField)?.onUndo = onUndo
        (field as? OutlineTextField)?.onRedo = onRedo
        (field as? OutlineTextField)?.onBeginEditing = onBeginEditing
        (field as? OutlineTextField)?.onEndEditing = onEndEditing
        (field as? OutlineTextField)?.onSelectRow = onSelectRow
        (field as? OutlineTextField)?.onClearTextSelection = onClearTextSelection
        (field as? OutlineTextField)?.onDragTextSelection = onDragTextSelection
        (field as? OutlineTextField)?.onCopySelection = onCopySelection
        (field as? OutlineTextField)?.onPasteItems = onPasteItems
        (field as? OutlineTextField)?.applyTextAppearance(
            textColor: textColor,
            insertionPointColor: insertionPointColor
        )
        if field.currentEditor() == nil, field.stringValue != text {
            field.stringValue = text
            (field as? OutlineTextField)?.invalidateWrappingHeight()
        }
        (field as? OutlineTextField)?.applyStrikethrough(isStruck)
        (field as? OutlineTextField)?.applyCrossRowSelection(crossRowSelection)
        (field as? OutlineTextField)?.applyFocusRequest(focusRequest)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: OutlineEditorField

        init(_ parent: OutlineEditorField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            let editor = field.currentEditor() as? NSTextView
            if let editor = editor, editor.hasMarkedText() {
                return
            }
            if parent.kind == .checkbox,
               let shortcutKind = OutlineTypingShortcut.kind(for: field.stringValue) {
                editor?.string = ""
                editor?.setSelectedRange(NSRange(location: 0, length: 0))
                field.stringValue = ""
                parent.onApplyTypingShortcut(shortcutKind)
                (field as? OutlineTextField)?.invalidateWrappingHeight()
                return
            }
            guard parent.text != field.stringValue else { return }
            parent.onTextChange()
            parent.text = field.stringValue
            (field as? OutlineTextField)?.invalidateWrappingHeight()
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)):
                parent.onMoveVertical(-1, textView.selectedRange().location)
                return true
            case #selector(NSResponder.moveDown(_:)):
                parent.onMoveVertical(1, textView.selectedRange().location)
                return true
            case #selector(NSResponder.moveUpAndModifySelection(_:)):
                parent.onExtendSelection(-1)
                return true
            case #selector(NSResponder.moveDownAndModifySelection(_:)):
                parent.onExtendSelection(1)
                return true
            case #selector(NSResponder.deleteBackward(_:)):
                if parent.onDisclose() { return true }
                if deleteSelection(in: control, editor: textView) { return true }
                if textView.string.isEmpty {
                    if parent.kind == .numbered || parent.kind == .bullet {
                        DispatchQueue.main.async { self.parent.onExitStructuredItem() }
                    } else {
                        DispatchQueue.main.async { self.parent.onDeleteEmpty() }
                    }
                    return true
                }
                return false
            case #selector(NSResponder.deleteForward(_:)):
                if parent.onDisclose() { return true }
                return deleteSelection(in: control, editor: textView)
            case #selector(NSResponder.insertNewline(_:)):
                let selection = textView.selectedRange()
                DispatchQueue.main.async { self.parent.onCommit(selection) }
                return true
            case #selector(NSResponder.insertTab(_:)):
                DispatchQueue.main.async { self.parent.onIndent() }
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                DispatchQueue.main.async { self.parent.onOutdent() }
                return true
            default:
                return false
            }
        }

        func cutSelection(in control: NSControl, editor: NSTextView) -> Bool {
            if parent.onDisclose() { return true }
            guard parent.onCopySelection(nil) else { return false }
            _ = deleteSelection(in: control, editor: editor)
            return true
        }

        private func deleteSelection(in control: NSControl, editor: NSTextView) -> Bool {
            let caretOffset = editor.selectedRange().location
            guard parent.onDeleteSelection() else { return false }
            if let field = control as? OutlineTextField, field.currentEditor() === editor {
                let text = parent.text
                field.stringValue = text
                editor.string = text
                editor.setSelectedRange(NSRange(location: min(caretOffset, text.utf16.count), length: 0))
                field.invalidateWrappingHeight()
            }
            return true
        }
    }
}

private final class OutlineTextField: NSTextField {
    var onToggleStrike: (() -> Void)?
    var onMoveBranch: ((Int) -> Void)?
    var rowCommands: (() -> [OutlineRowAction])?
    var onDisclose: (() -> Bool)?
    var onCutSelection: ((NSTextView) -> Bool)?
    private var branchMonitor: Any?
    var onUndo: ((Int) -> OutlineHistoryFocus?)?
    var onRedo: ((Int) -> OutlineHistoryFocus?)?
    var onBeginEditing: (() -> Void)?
    var onEndEditing: (() -> Void)?
    var onSelectRow: ((Bool) -> Void)?
    var onClearTextSelection: (() -> Void)?
    var onDragTextSelection: ((OutlineTextPosition, OutlineTextPosition) -> Void)?
    var onCopySelection: ((NSRange?) -> Bool)?
    var onPasteItems: (([OutlineItem], NSRange) -> Bool)?
    private var pendingFocusRequest: OutlineFocusRequest?
    private var appliedFocusToken: UUID?
    private var measuredWidth: CGFloat = 0
    private var strikethroughEnabled = false
    private var crossRowSelection: NSRange?
    private var crossRowPanRecognizer: NSPanGestureRecognizer?
    private weak var recognizedFieldEditor: NSTextView?
    private var recognizedSelectionAnchor: OutlineTextPosition?

    deinit {
        if let monitor = branchMonitor { NSEvent.removeMonitor(monitor) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopBranchMonitor() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func stopBranchMonitor() {
        if let monitor = branchMonitor { NSEvent.removeMonitor(monitor) }
        branchMonitor = nil
    }

    // NSTextView is the first responder while editing. Limit interception to
    // this field's key window and allow the input method to finish first.
    private func startBranchMonitor() {
        guard branchMonitor == nil else { return }
        branchMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, !self.isHiddenOrHasHiddenAncestor,
                  let window = self.window, window.isKeyWindow,
                  event.window === window, let editor = self.currentEditor() as? NSTextView,
                  window.firstResponder === editor, !editor.hasMarkedText(),
                  let command = OutlineBranchShortcut.match(
                    keyCode: event.keyCode, modifiers: event.modifierFlags,
                    characters: event.charactersIgnoringModifiers
                  ) else { return event }
            switch command {
            case .move(let direction):
                self.onMoveBranch?(direction)
            case .showMenu:
                self.branchMenu()?.popUp(positioning: nil, at: NSPoint(x: 0, y: self.bounds.maxY), in: self)
            case .cut:
                guard self.onCutSelection?(editor) == true else { return event }
            }
            return nil
        }
    }

    private func branchMenu() -> NSMenu? {
        guard let commands = rowCommands?() else { return nil }
        return OutlineRowAction.menu(commands)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        branchMenu() ?? super.menu(for: event)
    }

    // During field editing the shared NSTextView owns right-clicks. Preserve
    // its native text commands alongside the same outline actions.
    @objc(textView:menu:forEvent:atIndex:)
    func editorMenu(_ editor: NSTextView, menu: NSMenu, event: NSEvent, index: Int) -> NSMenu {
        guard !editor.hasMarkedText(), let result = branchMenu() else { return menu }
        if !menu.items.isEmpty, let copy = menu.copy() as? NSMenu {
            if let cut = copy.items.first(where: { $0.action == #selector(NSText.cut(_:)) }) {
                cut.action = #selector(cutLocalNote(_:))
                cut.target = self
            }
            let native = NSMenuItem(title: "文本编辑", action: nil, keyEquivalent: "")
            native.submenu = copy
            result.insertItem(.separator(), at: 0)
            result.insertItem(native, at: 0)
        }
        return result
    }

    // Native menu Cut, Delete Word and accessibility edits can bypass
    // doCommandBy. Reject only the first destructive change near a fold.
    @objc(textView:shouldChangeTextInRange:replacementString:)
    func allowEdit(_ editor: NSTextView, range: NSRange, replacement: String?) -> Bool {
        guard !editor.hasMarkedText(), range.length > 0, replacement != nil else { return true }
        return onDisclose?() != true
    }

    override var intrinsicContentSize: NSSize {
        guard let cell = cell else { return super.intrinsicContentSize }
        let width = bounds.width > 0 ? bounds.width : super.intrinsicContentSize.width
        guard width > 0 else { return super.intrinsicContentSize }
        let fittingBounds = NSRect(
            x: 0,
            y: 0,
            width: width,
            height: CGFloat.greatestFiniteMagnitude
        )
        let measured = cell.cellSize(forBounds: fittingBounds)
        let oneLineHeight = ceil(font?.boundingRectForFont.height ?? super.intrinsicContentSize.height)
        return NSSize(
            width: NSView.noIntrinsicMetric,
            height: max(oneLineHeight, ceil(measured.height))
        )
    }

    override func layout() {
        super.layout()
        if abs(bounds.width - measuredWidth) > 0.5 {
            measuredWidth = bounds.width
            invalidateWrappingHeight()
        }
    }

    override func mouseDown(with event: NSEvent) {
        onClearTextSelection?()
        onSelectRow?(event.modifierFlags.contains(.shift))
        guard event.clickCount == 1, let window = window else {
            super.mouseDown(with: event)
            return
        }
        if currentEditor() == nil, !window.makeFirstResponder(self) {
            super.mouseDown(with: event)
            return
        }
        guard let editor = currentEditor() as? NSTextView,
              let itemID = identifier.flatMap({ UUID(uuidString: $0.rawValue) }) else {
            super.mouseDown(with: event)
            return
        }

        let anchorOffset = characterOffset(atWindowPoint: event.locationInWindow)
        editor.setSelectedRange(NSRange(location: anchorOffset, length: 0))
        while let trackingEvent = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if trackingEvent.type == .leftMouseUp { break }
            guard let target = Self.closestOutlineField(
                to: trackingEvent.locationInWindow,
                in: window
            ), let targetID = target.identifier.flatMap({ UUID(uuidString: $0.rawValue) }) else {
                continue
            }
            let extentOffset = target.characterOffset(atWindowPoint: trackingEvent.locationInWindow)
            let anchor = OutlineTextPosition(itemID: itemID, utf16Offset: anchorOffset)
            let extent = OutlineTextPosition(itemID: targetID, utf16Offset: extentOffset)
            onDragTextSelection?(anchor, extent)
            if target === self {
                let lowerBound = min(anchorOffset, extentOffset)
                editor.setSelectedRange(
                    NSRange(location: lowerBound, length: abs(extentOffset - anchorOffset))
                )
            } else {
                let ownFrame = convert(bounds, to: nil)
                let targetFrame = target.convert(target.bounds, to: nil)
                let selection = targetFrame.midY < ownFrame.midY
                    ? NSRange(location: anchorOffset, length: editor.string.utf16.count - anchorOffset)
                    : NSRange(location: 0, length: anchorOffset)
                editor.setSelectedRange(selection)
            }
        }
    }

    func invalidateWrappingHeight() {
        invalidateIntrinsicContentSize()
        needsLayout = true
        superview?.needsLayout = true
    }

    func applyStrikethrough(_ enabled: Bool) {
        strikethroughEnabled = enabled
        renderTextAppearance()
    }

    func applyCrossRowSelection(_ range: NSRange?) {
        crossRowSelection = range
        renderTextAppearance()
    }

    private func renderTextAppearance() {
        let styleKey = NSAttributedString.Key.strikethroughStyle
        let styleValue = NSUnderlineStyle.single.rawValue
        if let editor = currentEditor() as? NSTextView, let storage = editor.textStorage {
            let foregroundColor = editor.textColor ?? textColor ?? NSColor.labelColor
            editor.textColor = foregroundColor
            let range = NSRange(location: 0, length: storage.length)
            if range.length > 0 {
                storage.removeAttribute(.backgroundColor, range: range)
                storage.addAttribute(.foregroundColor, value: foregroundColor, range: range)
                if strikethroughEnabled {
                    storage.addAttribute(styleKey, value: styleValue, range: range)
                } else {
                    storage.removeAttribute(styleKey, range: range)
                }
            }
            if let layoutManager = editor.layoutManager {
                layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
                layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
                if let selectedRange = clampedCrossRowSelection(length: storage.length),
                   selectedRange.length > 0 {
                    layoutManager.addTemporaryAttributes(
                        [
                            .backgroundColor: NSColor.selectedTextBackgroundColor,
                            .foregroundColor: NSColor.selectedTextColor
                        ],
                        forCharacterRange: selectedRange
                    )
                }
            }
            var attributes = editor.typingAttributes
            if strikethroughEnabled {
                attributes[styleKey] = styleValue
            } else {
                attributes.removeValue(forKey: styleKey)
            }
            attributes[.foregroundColor] = foregroundColor
            editor.typingAttributes = attributes
            return
        }

        let foregroundColor = textColor ?? NSColor.labelColor
        let attributed = NSMutableAttributedString(string: stringValue)
        let range = NSRange(location: 0, length: attributed.length)
        if range.length > 0 {
            if let font = font {
                attributed.addAttribute(.font, value: font, range: range)
            }
            attributed.addAttribute(.foregroundColor, value: foregroundColor, range: range)
            if strikethroughEnabled {
                attributed.addAttribute(styleKey, value: styleValue, range: range)
            }
            if let selectedRange = clampedCrossRowSelection(length: attributed.length),
               selectedRange.length > 0 {
                attributed.addAttributes(
                    [
                        .backgroundColor: NSColor.selectedTextBackgroundColor,
                        .foregroundColor: NSColor.selectedTextColor
                    ],
                    range: selectedRange
                )
            }
        }
        attributedStringValue = attributed
    }

    func applyTextAppearance(
        textColor: NSColor,
        insertionPointColor: NSColor
    ) {
        self.textColor = textColor
        guard let editor = currentEditor() as? NSTextView else { return }
        editor.textColor = textColor
        editor.insertionPointColor = insertionPointColor
        if let storage = editor.textStorage, storage.length > 0 {
            storage.addAttribute(
                .foregroundColor,
                value: textColor,
                range: NSRange(location: 0, length: storage.length)
            )
        }
        var attributes = editor.typingAttributes
        attributes[.foregroundColor] = textColor
        editor.typingAttributes = attributes
    }

    private func clampedCrossRowSelection(length: Int) -> NSRange? {
        guard let selection = crossRowSelection else { return nil }
        let location = min(max(0, selection.location), length)
        let upperBound = min(max(location, selection.location + selection.length), length)
        return NSRange(location: location, length: upperBound - location)
    }

    private static func closestOutlineField(to point: NSPoint, in window: NSWindow) -> OutlineTextField? {
        guard let contentView = window.contentView else { return nil }
        let fields = outlineFields(in: contentView)
        return fields.min { first, second in
            verticalDistance(from: point, to: first)
                < verticalDistance(from: point, to: second)
        }
    }

    private func installCrossRowPanRecognizer() {
        guard let editor = currentEditor() as? NSTextView else { return }
        if recognizedFieldEditor === editor, crossRowPanRecognizer != nil { return }
        removeCrossRowPanRecognizer()
        let recognizer = NSPanGestureRecognizer(target: self, action: #selector(handleCrossRowPan(_:)))
        recognizer.buttonMask = 0x1
        recognizer.delaysPrimaryMouseButtonEvents = false
        editor.addGestureRecognizer(recognizer)
        recognizedFieldEditor = editor
        crossRowPanRecognizer = recognizer
    }

    private func removeCrossRowPanRecognizer() {
        if let recognizer = crossRowPanRecognizer {
            recognizedFieldEditor?.removeGestureRecognizer(recognizer)
        }
        recognizedFieldEditor = nil
        crossRowPanRecognizer = nil
        recognizedSelectionAnchor = nil
    }

    @objc private func handleCrossRowPan(_ recognizer: NSPanGestureRecognizer) {
        guard let editor = recognizedFieldEditor,
              let window = window,
              let itemID = identifier.flatMap({ UUID(uuidString: $0.rawValue) }) else { return }
        let windowPoint = editor.convert(recognizer.location(in: editor), to: nil)
        switch recognizer.state {
        case .began:
            onClearTextSelection?()
            let translation = recognizer.translation(in: editor)
            let anchorPoint = editor.convert(
                NSPoint(
                    x: recognizer.location(in: editor).x - translation.x,
                    y: recognizer.location(in: editor).y - translation.y
                ),
                to: nil
            )
            recognizedSelectionAnchor = OutlineTextPosition(
                itemID: itemID,
                utf16Offset: characterOffset(atWindowPoint: anchorPoint)
            )
        case .changed, .ended:
            guard let anchor = recognizedSelectionAnchor,
                  let target = Self.closestOutlineField(to: windowPoint, in: window),
                  let targetID = target.identifier.flatMap({ UUID(uuidString: $0.rawValue) }) else { return }
            let extentOffset = target.characterOffset(atWindowPoint: windowPoint)
            onDragTextSelection?(
                anchor,
                OutlineTextPosition(itemID: targetID, utf16Offset: extentOffset)
            )
            if target === self {
                let lowerBound = min(anchor.utf16Offset, extentOffset)
                editor.setSelectedRange(
                    NSRange(location: lowerBound, length: abs(extentOffset - anchor.utf16Offset))
                )
            }
            if recognizer.state == .ended { recognizedSelectionAnchor = nil }
        case .cancelled, .failed:
            recognizedSelectionAnchor = nil
        default:
            break
        }
    }

    private static func outlineFields(in view: NSView) -> [OutlineTextField] {
        // LazyVStack can retain a folded child's hidden field at its old frame.
        // Such a field must never become a drag-selection endpoint.
        guard !view.isHidden else { return [] }
        let current = (view as? OutlineTextField).map { [$0] } ?? []
        return current + view.subviews.flatMap(outlineFields)
    }

    private static func verticalDistance(from point: NSPoint, to field: OutlineTextField) -> CGFloat {
        let frame = field.convert(field.bounds, to: nil)
        if point.y < frame.minY { return frame.minY - point.y }
        if point.y > frame.maxY { return point.y - frame.maxY }
        return 0
    }

    private func characterOffset(atWindowPoint windowPoint: NSPoint) -> Int {
        let length = stringValue.utf16.count
        guard length > 0 else { return 0 }
        if let editor = currentEditor() as? NSTextView {
            let editorPoint = editor.convert(windowPoint, from: nil)
            return min(length, editor.characterIndexForInsertion(at: editorPoint))
        }
        let localPoint = convert(windowPoint, from: nil)
        let drawingRect = cell?.drawingRect(forBounds: bounds) ?? bounds
        let attributed = NSMutableAttributedString(attributedString: attributedStringValue)
        if attributed.length != length {
            attributed.setAttributedString(NSAttributedString(string: stringValue))
        }
        if attributed.length > 0, attributed.attribute(.font, at: 0, effectiveRange: nil) == nil {
            attributed.addAttribute(
                .font,
                value: font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize),
                range: NSRange(location: 0, length: attributed.length)
            )
        }

        let storage = NSTextStorage(attributedString: attributed)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(
            containerSize: NSSize(
                width: max(1, drawingRect.width),
                height: CGFloat.greatestFiniteMagnitude
            )
        )
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        container.lineBreakMode = .byWordWrapping
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        layoutManager.ensureLayout(for: container)

        let y = isFlipped
            ? localPoint.y - drawingRect.minY
            : drawingRect.maxY - localPoint.y
        let textPoint = NSPoint(x: localPoint.x - drawingRect.minX, y: max(0, y))
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: textPoint,
            in: container,
            fractionOfDistanceThroughGlyph: &fraction
        )
        var lineGlyphRange = NSRange()
        let usedLineRect = layoutManager.lineFragmentUsedRect(
            forGlyphAt: min(glyphIndex, max(0, layoutManager.numberOfGlyphs - 1)),
            effectiveRange: &lineGlyphRange
        )
        if textPoint.x <= usedLineRect.minX {
            return min(length, layoutManager.characterIndexForGlyph(at: lineGlyphRange.location))
        }
        if textPoint.x >= usedLineRect.maxX {
            let lastGlyph = min(layoutManager.numberOfGlyphs, NSMaxRange(lineGlyphRange))
            guard lastGlyph > 0 else { return 0 }
            let lastCharacter = layoutManager.characterIndexForGlyph(at: lastGlyph - 1)
            let glyphCharacterRange = layoutManager.characterRange(
                forGlyphRange: NSRange(location: lastGlyph - 1, length: 1),
                actualGlyphRange: nil
            )
            return min(length, max(lastCharacter + 1, NSMaxRange(glyphCharacterRange)))
        }
        let characterIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        return min(length, characterIndex + (fraction >= 0.5 ? 1 : 0))
    }

    func applyFocusRequest(_ request: OutlineFocusRequest?) {
        pendingFocusRequest = request
        guard let request = request,
              request.itemID.uuidString == identifier?.rawValue,
              appliedFocusToken != request.token else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self,
                  self.pendingFocusRequest == request,
                  !self.isHiddenOrHasHiddenAncestor,
                  let window = self.window,
                  window.makeFirstResponder(self) else { return }
            self.appliedFocusToken = request.token
            self.scrollToVisible(self.bounds)
            guard let editor = self.currentEditor() as? NSTextView else { return }
            let location = min(request.caretOffset, editor.string.utf16.count)
            let length = min(request.selectionLength, editor.string.utf16.count - location)
            editor.setSelectedRange(NSRange(location: location, length: length))
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            OutlineCommandRouter.shared.didBeginEditing(self)
            onBeginEditing?()
            applyStrikethrough(strikethroughEnabled)
            installCrossRowPanRecognizer()
            startBranchMonitor()
        }
        return accepted
    }

    override func textDidBeginEditing(_ notification: Notification) {
        super.textDidBeginEditing(notification)
        OutlineCommandRouter.shared.didBeginEditing(self)
        onBeginEditing?()
        applyStrikethrough(strikethroughEnabled)
        installCrossRowPanRecognizer()
        startBranchMonitor()
    }

    override func textDidEndEditing(_ notification: Notification) {
        stopBranchMonitor()
        removeCrossRowPanRecognizer()
        onEndEditing?()
        OutlineCommandRouter.shared.didEndEditing(self)
        super.textDidEndEditing(notification)
        applyStrikethrough(strikethroughEnabled)
    }

    @objc func toggleLocalNoteStrikethrough(_ sender: Any?) {
        onToggleStrike?()
    }

    @objc func copyLocalNote(_ sender: Any?) {
        if onCopySelection?((currentEditor() as? NSTextView)?.selectedRange()) == true { return }
        (currentEditor() as? NSTextView)?.copy(sender)
    }

    @objc func cutLocalNote(_ sender: Any?) {
        guard let editor = currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
        if onCutSelection?(editor) != true { editor.cut(sender) }
    }

    @objc func pasteLocalNote(_ sender: Any?) {
        guard let editor = currentEditor() as? NSTextView else { return }
        if let items = OutlineClipboard.read(from: .general),
           onPasteItems?(items, editor.selectedRange()) == true {
            return
        }
        if let plainText = NSPasteboard.general.string(forType: .string),
           plainText.last?.isNewline == true {
            // Copying a single task from another app can include its paragraph
            // ending. Do not turn that ending into an invisible second line.
            let text = String(plainText.reversed().drop(while: { $0.isNewline }).reversed())
            if !text.isEmpty, !text.contains(where: { $0.isNewline }) {
                editor.insertText(text, replacementRange: editor.selectedRange())
                return
            }
        }
        editor.paste(sender)
    }

    @objc func undoLocalNote(_ sender: Any?) {
        performHistoryAction(onUndo)
    }

    @objc func redoLocalNote(_ sender: Any?) {
        performHistoryAction(onRedo)
    }

    private func performHistoryAction(_ action: ((Int) -> OutlineHistoryFocus?)?) {
        guard let action = action else { return }
        let editor = currentEditor() as? NSTextView
        let caretOffset = editor?.selectedRange().location ?? stringValue.utf16.count
        guard let focus = action(caretOffset) else { return }
        guard focus.itemID.uuidString == identifier?.rawValue else { return }
        stringValue = focus.text
        editor?.string = focus.text
        editor?.setSelectedRange(NSRange(location: focus.caretOffset, length: 0))
        invalidateWrappingHeight()
    }
}
