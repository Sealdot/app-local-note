import Foundation
#if canImport(LocalNoteCore)
import LocalNoteCore
#endif

extension AppModel {
    func openJournal(_ page: JournalPage, calendar: Bool = false) {
        guard !writingBlocked else { return }
        journal.startDay = dateKey
        journal.startAnchor = outlineScrollAnchor
        journal.fromCalendar = calendar
        returningTo = nil
        locatedID = nil
        continuationNotice = nil
        journal.message = ""
        journal.returnRow = nil
        journalPage = page
        switch page {
        case .review:
            journal.filter = .all
            journal.selectedOnly = false
            journal.readWeek(dateKey, model: self)
        case .search: journal.search(model: self, immediate: true)
        case .carry: refreshCarry(key: journal.carry?.source)
        default: break
        }
    }

    func closeJournal() {
        journal.releaseResults()
        journal.message = ""
        journal.rebuild = false
        journal.pendingTitles = nil
        journalPage = nil
        returningTo = nil
        locatedID = nil
    }

    func openCarry(from id: UUID) {
        if let carry = journal.carry, carry.hasChanges && carry.source != dateKey {
            openJournal(.carry)
            journal.message = "已保留上次选择。请先完成或清空，再更换来源。"
            return
        }
        let key = dateKey
        openJournal(.carry)
        refreshCarry(key: key, choosing: id)
    }

    func openSource(of id: UUID) {
        guard let ref = document.items.first(where: { $0.id == id })?.origin?.source else { return }
        journal.startDay = dateKey
        journal.startAnchor = outlineScrollAnchor
        locateReference(ref)
    }

    func locateReference(_ ref: RowReference) {
        let old = journalDay(ref.dateKey).document
        guard old?.fileID == ref.fileID, let doc = old,
              let row = JournalRow.rows(in: doc).first(where: { $0.item.id == ref.itemID }) else {
            let warning = "来源已变化，请按日期 \(ref.dateKey) 核对。"
            if journalPage == nil { continuationNotice = warning } else { journal.message = warning }
            return
        }
        locate(row)
    }

    func locate(_ row: JournalRow) {
        let page = journalPage ?? .source
        if row.dateKey != dateKey && !flushSave() {
            journal.message = "原日未保存，请先重试。"
            return
        }
        guard let day = journalDay(row.dateKey).document,
              row.reference == nil || row.reference?.fileID == day.fileID,
              let item = day.items.first(where: { $0.id == row.item.id }),
              item.text == row.item.text else {
            journal.message = "原行已变化，请刷新后重新选择。"
            return
        }
        journal.cancelReads()
        journal.returnRow = row.id
        if dateKey != row.dateKey { navigate(to: row.dateKey) }
        guard dateKey == row.dateKey, document.items.contains(where: { $0.id == row.item.id }) else {
            journal.message = "原行已变化，请重新查找。"
            return
        }
        locatedID = row.item.id
        returningTo = page
        journalPage = nil
    }

    func returnToJournal() {
        guard let page = returningTo else { return }
        let start = journal.startDay
        guard dateKey == start || flushSave() else { return }
        if dateKey != start { navigate(to: start) }
        guard dateKey == start else { return }
        returningTo = nil
        locatedID = nil
        outlineScrollAnchor = journal.startAnchor
        if page == .source { return }
        journalPage = page
        switch page {
        case .review: journal.readWeek(journal.week.dates.first ?? dateKey, model: self)
        case .search: journal.search(model: self, immediate: true, restore: true)
        case .carry: refreshCarry(key: journal.carry?.source)
        default: break
        }
    }

    func refreshCarry(key: String? = nil, choosing: UUID? = nil) {
        var missing: [String] = []
        let previous = journal.carry
        var source = key ?? ""
        if source.isEmpty || source >= todayKey {
            for offset in 1...14 {
                guard let candidate = DateKey.adding(days: -offset, to: todayKey) else { continue }
                let day = journalDay(candidate)
                if day == .unreadable { missing.append(candidate) }
                if day.hasContent { source = candidate; break }
            }
        }
        if source.isEmpty || source >= todayKey { source = DateKey.adding(days: -1, to: todayKey) ?? "" }
        let day = journalDay(source)
        var editor = CarryEditor(source: source, today: todayKey, sourceDay: day, targetDay: journalDay(todayKey))
        editor.unread = missing
        if let doc = day.document {
            editor.rows = JournalRow.rows(in: doc)
            editor.ids = Dictionary(uniqueKeysWithValues: doc.items.map { ($0.id, UUID()) })
            var cache: [String: DayDocument] = [:]
            for row in editor.rows where row.pending {
                guard let origin = row.item.origin else { continue }
                for ref in [origin.root, origin.source] {
                    if cache[ref.dateKey] == nil { cache[ref.dateKey] = journalDay(ref.dateKey).document }
                    guard let day = cache[ref.dateKey], day.fileID == ref.fileID,
                          day.rebuiltIdentities != true, day.items.contains(where: { $0.id == ref.itemID }) else {
                        editor.uncertain.insert(row.item.id)
                        continue
                    }
                }
            }
        }
        journal.message = ""
        if let old = previous, old.source == source, old.hasChanges {
            let valid = Set(editor.rows.filter { !$0.item.isStruck }.map(\.item.id))
            editor.edits = old.edits
            editor.expanded = old.expanded
            editor.selected = old.selected.intersection(valid)
            for id in editor.ids.keys { if let oldID = old.ids[id] { editor.ids[id] = oldID } }
            if !old.sourceDay.sameOutline(as: day) || old.today != todayKey || !old.targetDay.sameOutline(as: editor.targetDay) {
                journal.message = "日期或内容已变化，已保留改写。请重新核对后提交。"
            }
        }
        if let id = choosing { editor.selected = [id] }
        journal.carry = editor
    }

    func commitCarry(now: Date = Date()) {
        guard let editor = journal.carry, !writingBlocked else { return }
        updateToday(now)
        guard editor.today == todayKey, editor.source < todayKey,
              editor.sourceDay.sameOutline(as: journalDay(editor.source)),
              editor.targetDay.sameOutline(as: journalDay(todayKey)) else {
            refreshCarry(key: editor.source)
            journal.message = "日期或内容已变化，请核对后再次提交。"
            return
        }
        guard let plan = editor.plan, plan.taskCount > 0,
              plan.additions.allSatisfy({ !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            journal.message = "请选择待办并补全内容。"
            return
        }
        if plan.copyOnly && !editor.confirmedCopy {
            journal.message = "请先查看今天的清单，确认仅复制。"
            return
        }
        do {
            try appendToday(plan.additions, target: editor.today, expected: editor.targetDay, showToday: true, now: now)
            journal.carry = nil
            closeJournal()
            locatedID = plan.additions.first(where: { $0.kind == .checkbox })?.id
            continuationNotice = "已添加 \(plan.taskCount) 项"
        } catch { journal.message = error.localizedDescription }
    }
}
