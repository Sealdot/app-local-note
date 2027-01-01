import AppKit
import SwiftUI
#if canImport(LocalNoteCore)
import LocalNoteCore
#endif

struct JournalWorkspace: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: JournalSession
    let page: JournalPage
    let theme: LocalNoteTheme
    let back: () -> Void

    @State private var confirmDiscard = false
    @State private var expandedRow: JournalRow.ID?
    @State private var reviewLimit = 24
    @State private var newSource: String?
    @State private var showComparison = false

    var body: some View {
        VStack(spacing: 0) {
            bar
            divider
            if !session.message.isEmpty {
                Text(session.message).font(.caption).foregroundColor(theme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 6).background(theme.accent.opacity(0.11))
            }
            switch page {
            case .review: review
            case .draft: draft
            case .search: search
            case .carry: carry
            case .source: EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: model.document) { _ in
            guard model.journalPage == page else { return }
            switch page {
            case .search: session.search(model: model, immediate: true, restore: true)
            case .review: session.readWeek(session.week.dates.first ?? model.dateKey, model: model)
            case .draft:
                session.draft.needsReview = true
                session.message = "原记录有变化，请返回核对。已保留当前稿。"
            case .carry: model.refreshCarry(key: session.carry?.source)
            default: break
            }
        }
    }

    private var divider: some View { Rectangle().fill(theme.separator).frame(height: 1) }

    private var title: String {
        switch page {
        case .review: return DateKey.weekTitle(session.week.dates)
        case .draft: return "整理周报"
        case .search: return "搜索记录"
        default: return page.rawValue
        }
    }

    private var backTitle: String {
        if page == .draft { return "回顾" }
        if page == .review && session.selectedOnly { return "全部" }
        return session.fromCalendar ? "日历" : "清单"
    }

    private var bar: some View {
        HStack(spacing: 9) {
            Button(action: back) { Label(backTitle, systemImage: "chevron.left") }
                .foregroundColor(theme.accent)
            Spacer(minLength: 1)
            Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 1)
            if page == .review && !session.selectedOnly {
                if !session.week.dates.contains(model.todayKey) {
                    Button("本周") { changeWeek(model.todayKey) }.foregroundColor(theme.accent)
                }
                Button(action: { shiftWeek(-7) }) { Image(systemName: "chevron.left").frame(width: 18, height: 20) }
                    .accessibility(label: Text("上一周")).help("上一周")
                Button(action: { shiftWeek(7) }) { Image(systemName: "chevron.right").frame(width: 18, height: 20) }
                    .accessibility(label: Text("下一周")).help("下一周")
            } else if page == .draft {
                Button("清空草稿") { confirmDiscard = true }.font(.caption).foregroundColor(theme.secondaryText)
            } else if page == .carry {
                Button("清空选择") { session.carry = nil; model.refreshCarry() }.font(.caption)
                    .disabled(session.carry?.hasChanges != true)
            }
        }
        .buttonStyle(PlainButtonStyle()).padding(.horizontal, 14).frame(height: 43)
    }

    private func changeWeek(_ day: String) {
        reviewLimit = 24
        session.returnRow = nil
        session.readWeek(day, model: model)
    }

    private func shiftWeek(_ offset: Int) {
        if let start = session.week.dates.first, let day = DateKey.adding(days: offset, to: start) {
            changeWeek(day)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundColor(theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func footer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            divider
            HStack(spacing: 9, content: content)
                .padding(.horizontal, 14).frame(minHeight: 48)
        }
    }

    private func selectButton(_ selected: Bool, name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 16))
                .foregroundColor(selected ? theme.accent : theme.secondaryText)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle()).help((selected ? "移除 · " : "") + name)
        .accessibility(label: Text(name))
        .accessibility(value: Text(selected ? "已选" : "未选"))
    }

    private func empty(_ text: String) -> some View {
        Text(text).foregroundColor(theme.secondaryText)
            .frame(maxWidth: .infinity).padding(.vertical, 32)
    }

    private var displayed: [JournalRow] {
        session.selectedOnly ? session.week.rows.filter { session.draft.selected[$0.id] != nil }
            : session.week.filtered(session.filter)
    }

    private var review: some View {
        VStack(spacing: 0) {
            if !session.selectedOnly {
                Picker("筛选", selection: $session.filter) {
                    ForEach(JournalFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(SegmentedPickerStyle()).labelsHidden()
                .padding(.horizontal, 14).padding(.vertical, 10)
                .onChange(of: session.filter) { _ in
                    reviewLimit = 24
                    session.returnRow = nil
                }
            }
            if session.scanning {
                Spacer()
                ProgressView().scaleEffect(0.6)
                Spacer()
            } else {
                let filtered = displayed
                // Build only the first screenful and a buffer. Selections and exports
                // always use the complete week, including rows that are not mounted.
                let index = session.returnRow.flatMap { id in filtered.firstIndex { $0.id == id } }
                let count = max(reviewLimit, (index ?? 0) + 24)
                let byDay = Dictionary(grouping: filtered.prefix(count), by: \.dateKey)
                let changed = session.hasChangedSelection || session.draft.needsReview
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            if changed {
                                Button("核对并更新已选内容") { session.verifySelection() }
                                ForEach(Array(session.draft.selected.values).filter { old in
                                    !session.week.rows.contains(old)
                                }) { old in
                                    caption("原行已变化 · " + old.item.text)
                                }
                            }
                            if filtered.isEmpty {
                                empty(session.selectedOnly ? "还没有选择" : "没有符合条件的记录")
                            }
                            ForEach(session.week.dates, id: \.self) { date in
                                reviewDay(date, rows: byDay[date] ?? [])
                            }
                            if count < filtered.count {
                                Button("显示更多") { reviewLimit = count + 24 }
                                    .id(count).onAppear { reviewLimit = count + 24 }
                            }
                            let missing = session.week.dates.filter { session.week.days[$0] == .missing }
                            let emptyDays = session.week.dates.filter {
                                session.week.days[$0]?.label == "已保存的空日"
                            }
                            if !missing.isEmpty { caption("未找到本地记录 · " + dateList(missing)) }
                            if !emptyDays.isEmpty { caption("已保存的空日 · " + dateList(emptyDays)) }
                        }.padding(.horizontal, 14).padding(.bottom, 12)
                    }
                    .onAppear {
                        if let id = session.returnRow {
                            DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                }
                footer {
                    Button("已选 \(session.draft.selected.count) 条 · " + (session.selectedOnly ? "返回" : "查看")) {
                        session.selectedOnly.toggle()
                    }.buttonStyle(PlainButtonStyle()).foregroundColor(theme.accent)
                        .disabled(session.draft.selected.isEmpty && !session.selectedOnly)
                    Spacer()
                    if session.draft.edited {
                        Button("手改稿") { model.journalPage = .draft }
                    }
                    Button("整理周报", action: makeDraft)
                        .disabled(changed || session.draft.selected.isEmpty)
                }
            }
        }
    }

    private func dateList(_ days: [String]) -> String {
        days.map { DateKey.shortLabel($0, weekday: false) }.joined(separator: "、")
    }

    @ViewBuilder private func reviewDay(_ key: String, rows: [JournalRow]) -> some View {
        if session.week.days[key] == .unreadable {
            HStack {
                caption(key + " 未能读取")
                Button("重试") { session.readWeek(key, model: model) }
            }
        } else if !rows.isEmpty {
            let ids = Set(rows.map(\.item.id))
            HStack {
                caption((key > model.todayKey ? "接下来 · " : "") + DateKey.shortLabel(key))
                if case .draft = session.week.days[key] { caption("草稿") }
            }.padding(.top, 4)
            ForEach(rows) { row in
                reviewRow(row, ids: ids).id(row.id)
            }
        }
    }

    private func reviewRow(_ row: JournalRow, ids: Set<UUID>) -> some View {
        let selected = session.draft.selected[row.id] != nil
        let indent = row.ancestors.filter { ids.contains($0.id) }.count
        let path = row.ancestors.filter { !ids.contains($0.id) }.map(\.text).joined(separator: " › ")
        let related = session.week.history(of: row)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Button(action: { model.locate(row) }) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: row.isTask ? (row.item.checked ? "checkmark.square" : "square") : "text.alignleft")
                            .font(.caption).foregroundColor(theme.secondaryText)
                        VStack(alignment: .leading, spacing: 2) {
                            if !path.isEmpty { Text(path).font(.caption).foregroundColor(theme.secondaryText).lineLimit(1) }
                            Text(row.item.text).strikethrough(row.item.isStruck)
                                .foregroundColor(row.item.isStruck ? theme.secondaryText : theme.primaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(PlainButtonStyle()).help("查看原文")
                if related.count > 1 || row.item.origin != nil {
                    Button(action: { expandedRow = expandedRow == row.id ? nil : row.id }) {
                        Image(systemName: "clock.arrow.circlepath")
                    }.buttonStyle(PlainButtonStyle()).help("查看历次进度")
                        .accessibility(label: Text((expandedRow == row.id ? "收起历次进度 " : "查看历次进度 ") + row.item.text))
                }
                selectButton(selected, name: "选入周报 " + row.item.text) {
                    if selected { session.draft.selected.removeValue(forKey: row.id) }
                    else { session.draft.selected[row.id] = row }
                }
            }
            if expandedRow == row.id {
                ForEach(related) { entry in
                    Button(DateKey.shortLabel(entry.dateKey) + " · " + (entry.item.checked ? "已勾选 " : "记录 ") + entry.item.text) {
                        model.locate(entry)
                    }.buttonStyle(PlainButtonStyle()).font(.caption)
                }
                if let ref = row.item.origin?.source, !session.week.dates.contains(ref.dateKey) {
                    Button("查看来源 · " + ref.dateKey) { model.locateReference(ref) }
                }
            }
        }
        .padding(.leading, CGFloat(min(indent, 5)) * 16 + 9).padding(.trailing, 5).padding(.vertical, 4)
        .background(theme.surface).cornerRadius(7)
    }

    private func makeDraft() {
        session.message = ""
        if session.draft.edited && session.draft.snapshot != session.draft.selected {
            session.rebuild = true
        } else if !session.draft.edited {
            session.draft.generate(session.week)
        }
        model.journalPage = .draft
    }

    private var draft: some View {
        let selected = session.draft.selected
        let parentIDs = Set(selected.values.flatMap { row in
            row.ancestors.map { JournalRow.ID(row.dateKey, $0.id) }
        }).subtracting(selected.keys)
        let index = session.draft.index
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("输出格式", selection: $session.draft.plain) {
                    Text("Markdown").tag(false)
                    Text("纯文本").tag(true)
                }.pickerStyle(SegmentedPickerStyle()).labelsHidden()
                if !parentIDs.isEmpty {
                    Button(session.draft.includeTitles ? "去掉 \(parentIDs.count) 个父标题" : "保留父标题") {
                        if session.draft.edited {
                            session.pendingTitles = !session.draft.includeTitles
                            session.rebuild = true
                        } else {
                            session.draft.includeTitles.toggle()
                            session.draft.generate(session.week)
                        }
                    }.disabled(session.hasChangedSelection || session.rebuild)
                }
            }
            if session.rebuild {
                caption("重新生成会替换两种格式的手改稿。")
                HStack {
                    Button("保留当前稿") { session.rebuild = false; session.pendingTitles = nil }
                    Button("按新选择重新生成") {
                        if let value = session.pendingTitles { session.draft.includeTitles = value }
                        session.draft.generate(session.week)
                        session.rebuild = false
                        session.pendingTitles = nil
                    }.disabled(session.hasChangedSelection)
                }
            }
            TextEditor(text: Binding(get: { session.draft.output[index] }, set: {
                session.draft.output[index] = $0
                session.message = ""
            }))
            .id(index).font(.system(size: 13, design: index == 0 ? .monospaced : .default))
            .cornerRadius(6).accessibility(label: Text("周报草稿"))
            caption("仅复制框内文字。Markdown 与纯文本分别保留修改。")
        }
        .padding(14)
        .alert(isPresented: $confirmDiscard) {
            Alert(title: Text("清空本周选择和草稿？"), message: Text("不会更改原日记录。"),
                  primaryButton: .destructive(Text("清空")) { session.draft = WeekDraft(); back() },
                  secondaryButton: .cancel(Text("取消")))
        }
        .frame(maxHeight: .infinity)
        .modifier(ReportFooter(session: session, theme: theme))
    }


    private var search: some View {
        VStack(alignment: .leading, spacing: 8) {
            JournalSearchField(value: session.query, changed: { text in
                session.query = text
                session.search(model: model)
            }, move: { delta in
                guard !session.results.isEmpty else { return }
                session.cursor = min(session.results.count - 1, max(0, session.cursor + delta))
                if session.cursor >= session.limit { session.limit += 30 }
                let hit = session.results[session.cursor]
                announceToVoiceOver(DateKey.shortLabel(hit.dateKey, year: true) + "，" + hit.item.text)
            }, submit: {
                if session.results.indices.contains(session.cursor) { model.locate(session.results[session.cursor]) }
            }).frame(height: 25).padding(.horizontal, 14).padding(.top, 10)
            Picker("搜索范围", selection: $session.allDates) {
                Text("近 90 天").tag(false)
                Text("全部日期").tag(true)
            }.pickerStyle(SegmentedPickerStyle()).labelsHidden()
                // Keep a way out of the search field when macOS tabs only between text fields.
                .focusable(true)
                .onMoveCommand { direction in
                    switch direction {
                    case .left: session.allDates = false
                    case .right: session.allDates = true
                    default: break
                    }
                }
                .accessibility(label: Text("搜索范围"))
                .padding(.horizontal, 14)
                .onChange(of: session.allDates) { _ in session.search(model: model, immediate: true) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if !session.unread.isEmpty {
                            DisclosureGroup("有 \(session.unread.count) 天未读") {
                                caption(session.unread.joined(separator: "、"))
                                Button("重试") { session.search(model: model, immediate: true) }
                            }.font(.caption)
                        }
                        if session.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            empty("搜索本机的待办、步骤和记录")
                        } else if session.results.isEmpty && !session.scanning && session.message.isEmpty {
                            empty(session.allDates ? "已读记录中没有匹配内容" : "近 90 天没有匹配内容")
                            if !session.allDates {
                                Button("搜索全部日期") { session.allDates = true }.frame(maxWidth: .infinity)
                            }
                        }
                        ForEach(Array(session.results.prefix(session.limit).enumerated()), id: \.element.id) { index, row in
                            searchResult(row, index: index).id(index)
                        }
                        if session.results.count > session.limit {
                            Button("显示更多") { session.limit += 30 }
                                .onAppear { session.limit = min(session.limit + 30, session.results.count) }
                        }
                    }.padding(.horizontal, 14)
                }
                .onChange(of: session.cursor) { index in
                    DispatchQueue.main.async { proxy.scrollTo(index, anchor: .center) }
                }
            }
            footer {
                caption(session.scanning ? "正在查找… \(session.results.count) 条" : "本机 · \(session.results.count) 条")
                Spacer()
                if session.scanning {
                    Button("停止") { session.cancelReads(); session.message = "已停止，仅显示部分结果。" }
                } else if !session.message.isEmpty {
                    Button("重新查找") { session.search(model: model, immediate: true) }
                } else { caption("↑ ↓ 选择　↩ 查看原文") }
            }
        }
    }

    private func searchResult(_ row: JournalRow, index: Int) -> some View {
        var label = DateKey.shortLabel(row.dateKey, year: row.dateKey.prefix(4) != model.todayKey.prefix(4))
        if row.dateKey > model.todayKey { label = "安排 · " + label }
        if row.dateKey == model.dateKey && model.needsSave { label += " · 草稿" }
        if !row.path.isEmpty { label += "　" + row.path }
        return Button(action: { session.cursor = index; model.locate(row) }) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.caption).foregroundColor(theme.secondaryText).lineLimit(1)
                highlighted(row.item.text).lineLimit(3)
            }
            .padding(.vertical, 8).padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(index == session.cursor ? theme.accent.opacity(0.15) : theme.surface)
            .cornerRadius(7).contentShape(Rectangle())
        }.buttonStyle(PlainButtonStyle())
        .accessibility(label: Text(label + "，" + row.item.text))
        .accessibility(addTraits: index == session.cursor ? .isSelected : [])
    }

    private func highlighted(_ value: String) -> Text {
        let needle = session.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = value.range(of: needle, options: [.caseInsensitive, .literal]) else { return Text(value) }
        let before = value[..<range.lowerBound].suffix(20)
        let after = value[range.upperBound...].prefix(64)
        return Text((before.startIndex == value.startIndex ? "" : "…") + String(before)) +
            Text(String(value[range])).bold().foregroundColor(theme.accent) +
            Text(String(after) + (after.endIndex == value.endIndex ? "" : "…"))
    }

    @ViewBuilder private var carry: some View {
        if let editor = session.carry {
            let plan = editor.plan
            let tasks = editor.rows.filter(\.pending)
            let notes = editor.rows.filter { !$0.isTask && !$0.item.isStruck }
            let count = plan?.taskCount ?? 0
            let copy = plan?.copyOnly == true
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    sourcePicker(editor)
                    if let key = newSource {
                        caption("更换为 \(key) 会清空当前选择和改写。")
                        HStack {
                            Button("继续当前选择") { newSource = nil }
                            Button("更换日期") { session.carry = nil; model.refreshCarry(key: key); newSource = nil }
                        }
                    }
                    if !editor.unread.isEmpty {
                        HStack {
                            caption("未能读取 · " + dateList(editor.unread))
                            Button("重试") { model.refreshCarry() }
                        }
                    }
                    if editor.sourceDay == .missing {
                        caption("未找到本地记录")
                    }
                    let retained = editor.edits.filter { !editor.selected.contains($0.key) }
                    if !retained.isEmpty {
                        caption("下列改写的来源已变化，可先复制留存")
                        ForEach(Array(retained.keys), id: \.self) { id in
                            TextField("改写", text: .constant(retained[id] ?? ""))
                        }
                    }
                    if editor.sourceDay == .unreadable || editor.targetDay == .unreadable {
                        caption(editor.targetDay == .unreadable ? "今天的文件无法读取，已停止写入。" : "来源日无法读取。")
                        Button("重新读取") { model.refreshCarry(key: editor.source) }
                    } else if tasks.isEmpty {
                        empty("没有待继续的待办，请选择其他日期")
                    } else {
                        caption("选择待办 · 原日记录保留")
                        ForEach(tasks) { row in carryRow(row, editor: editor, duplicate: plan?.duplicates[row.item.id]) }
                        if count > 0 && !notes.isEmpty {
                            DisclosureGroup("附带说明（可选）", isExpanded: Binding(
                                get: { editor.expanded }, set: { session.carry?.expanded = $0 }
                            )) {
                                ForEach(notes) { row in carryRow(row, editor: editor, duplicate: nil) }
                            }.font(.caption)
                        }
                        if let plan = plan, count > 0 {
                            carryPreview(plan, editor: editor)
                        }
                    }
                }.padding(14)
            }
            footer {
                if count == 0 { caption("只添加选中的步骤") }
                else { caption("另含 \((plan?.additions.count ?? 0) - count) 行标题或说明") }
                Spacer()
                Button(copy ? "复制到今天" : "添加 \(count) 项到今天") { model.commitCarry() }
                    .disabled(count == 0 || newSource != nil || (copy && !editor.confirmedCopy) ||
                              plan?.additions.contains(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) == true)
            }
        }
    }

    private func sourcePicker(_ editor: CarryEditor) -> some View {
        let date = DateKey.date(from: editor.source) ?? Date()
        let yesterday = DateKey.adding(days: -1, to: model.todayKey).flatMap { DateKey.date(from: $0) } ?? date
        return HStack {
            DatePicker("从", selection: Binding(get: { newSource.flatMap { DateKey.date(from: $0) } ?? date },
                                                 set: { newDate in
                let key = DateKey.make(from: newDate)
                if editor.hasChanges { newSource = key }
                else { model.refreshCarry(key: key) }
            }), in: ...yesterday, displayedComponents: .date)
            .datePickerStyle(FieldDatePickerStyle())
            Spacer()
            Text("→ 今天 " + DateKey.shortLabel(model.todayKey, weekday: false))
        }
    }

    private func carryRow(_ row: JournalRow, editor: CarryEditor, duplicate: UUID?) -> some View {
        let id = row.item.id
        let selected = editor.selected.contains(id)
        let target = editor.targetDay.document
        return HStack {
            Button(action: { model.locate(row) }) {
                VStack(alignment: .leading, spacing: 2) {
                    if !row.path.isEmpty { Text(row.path).font(.caption).foregroundColor(theme.secondaryText).lineLimit(1) }
                    Text(row.item.text).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(PlainButtonStyle()).help("查看原文")
            if let duplicate = duplicate, let target = target {
                Button("今天已有 · 查看") {
                    if let match = JournalRow.rows(in: target).first(where: { $0.item.id == duplicate }) { model.locate(match) }
                }.font(.caption)
            } else {
                selectButton(selected, name: (row.isTask ? "续做 " : "附带 ") + row.item.text) {
                    var refreshed = editor
                    if selected {
                        refreshed.selected.remove(id)
                        refreshed.edits.removeValue(forKey: id)
                    } else { refreshed.selected.insert(id) }
                    if !refreshed.rows.contains(where: { $0.pending && refreshed.selected.contains($0.item.id) }) {
                        refreshed.selected.removeAll()
                        refreshed.edits.removeAll()
                    }
                    refreshed.confirmedCopy = false
                    session.carry = refreshed
                }
                .disabled(!selected && !canCombine(row, editor))
            }
        }.padding(.vertical, 4).padding(.horizontal, 9)
            .background(theme.surface).cornerRadius(6)
    }

    private func canCombine(_ row: JournalRow, _ editor: CarryEditor) -> Bool {
        guard row.isTask, let first = editor.rows.first(where: { $0.pending && editor.selected.contains($0.item.id) }) else {
            return true
        }
        func uncertain(_ row: JournalRow) -> Bool { row.root == nil || editor.uncertain.contains(row.item.id) }
        return uncertain(first) == uncertain(row)
    }

    @ViewBuilder private func carryPreview(_ plan: CarryPlan, editor: CarryEditor) -> some View {
        caption("将追加到今天末尾 · 可改写")
        ForEach(plan.additions) { item in
            if let id = editor.ids.first(where: { $0.value == item.id })?.key, editor.selected.contains(id) {
                HStack {
                    if item.kind == .checkbox { Image(systemName: "square").foregroundColor(theme.secondaryText) }
                    TextField("内容", text: Binding(get: { item.text }, set: { value in
                        session.carry?.edits[id] = value
                        session.carry?.confirmedCopy = false
                    }))
                }.padding(.leading, CGFloat(min(6, item.depth)) * 16)
            } else { caption(item.text + " · 标题") }
        }
        if plan.copyOnly {
            caption("无法确认来源，只能复制。不会保留关联，后续不能自动查重。请与可靠来源分开添加。")
            DisclosureGroup("核对今天已有的记录", isExpanded: $showComparison) {
                if let target = editor.targetDay.document {
                    ForEach(target.items) { caption($0.text) }
                } else { caption("未找到今天的记录") }
            }
            Toggle("已核对，仅复制这一次", isOn: Binding(
                get: { editor.confirmedCopy }, set: { session.carry?.confirmedCopy = $0 }
            ))
        }
    }
}

extension WeekDraft {
    mutating func copyCurrent(to pasteboard: NSPasteboard) -> Bool {
        let format = index
        let text = output[format]
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else { return false }
        copied[format] = text
        return true
    }
}

private struct ReportFooter: ViewModifier {
    @ObservedObject var session: JournalSession
    let theme: LocalNoteTheme
    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            Rectangle().fill(theme.separator).frame(height: 1)
            HStack {
                Text("已选 \(session.draft.selected.count) 条").font(.caption).foregroundColor(theme.secondaryText)
                Spacer()
                Button("复制") {
                    session.message = session.draft.copyCurrent(to: .general)
                        ? "已复制" : "复制失败，请选中文字按 ⌘C。"
                }.disabled(session.draft.output[session.draft.index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(.horizontal, 14).frame(height: 48)
        }
    }
}

/// Wait for marked text to commit before searching. AppKit owns candidate-window keys.
private struct JournalSearchField: NSViewRepresentable {
    var value: String
    let changed: (String) -> Void
    let move: (Int) -> Void
    let submit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSSearchField {
        let field = FocusedSearchField()
        field.placeholderString = "搜索待办、步骤和记录"
        field.setAccessibilityLabel("搜索记录")
        field.delegate = context.coordinator
        field.stringValue = value
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != value && (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = value
        }
    }

    private final class FocusedSearchField: NSSearchField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window = window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self = self, let window = window, self.window === window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: JournalSearchField
        init(_ parent: JournalSearchField) { self.parent = parent }
        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSearchField,
                  (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            parent.changed(field.stringValue)
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveUp(_:)): parent.move(-1)
            case #selector(NSResponder.moveDown(_:)): parent.move(1)
            case #selector(NSResponder.insertNewline(_:)): parent.submit()
            default: return false
            }
            return true
        }
    }
}
