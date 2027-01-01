import Foundation

public struct RowReference: Codable, Hashable {
    public let dateKey: String
    public let fileID: UUID
    public let itemID: UUID

    public init(dateKey: String, fileID: UUID, itemID: UUID) {
        self.dateKey = dateKey
        self.fileID = fileID
        self.itemID = itemID
    }
}

public struct CarryOrigin: Codable, Equatable {
    public let source: RowReference
    public let root: RowReference

    public init(source: RowReference, root: RowReference) {
        self.source = source
        self.root = root
    }
}

public extension DateKey {
    static func week(of key: String, calendar: Calendar = .current) -> [String] {
        guard let date = date(from: key, calendar: calendar) else { return [] }
        let offset = (calendar.component(.weekday, from: date) + 5) % 7
        return (0..<7).compactMap { adding(days: $0 - offset, to: key, calendar: calendar) }
    }

    static func shortLabel(_ key: String, year: Bool = false, weekday: Bool = true) -> String {
        guard let value = date(from: key) else { return key }
        let parts = Calendar.current.dateComponents([.month, .day, .weekday], from: value)
        let suffix = ["日", "一", "二", "三", "四", "五", "六"][(parts.weekday ?? 1) - 1]
        return (year ? "\(key.prefix(4))/" : "") + "\(parts.month ?? 0)/\(parts.day ?? 0)" + (weekday ? " 周" + suffix : "")
    }

    static func weekTitle(_ days: [String]) -> String {
        guard let first = days.first, let last = days.last else { return "" }
        let year = first.prefix(4) != last.prefix(4)
        return shortLabel(first, year: year, weekday: false) + "–" + shortLabel(last, year: year, weekday: false)
    }
}

public struct JournalRow: Identifiable, Equatable {
    public struct ID: Hashable {
        public let dateKey: String
        public let itemID: UUID
        public init(_ dateKey: String, _ itemID: UUID) { self.dateKey = dateKey; self.itemID = itemID }
    }
    public let id: ID
    public let item: OutlineItem
    public let ancestors: [OutlineItem]
    public let reference: RowReference?
    public var dateKey: String { id.dateKey }
    public var path: String { ancestors.map(\.text).joined(separator: " › ") }
    public var isTask: Bool { item.kind == .checkbox }
    public var pending: Bool { isTask && !item.isStruck }
    public var root: RowReference? {
        guard let reference = reference else { return nil }
        return item.origin?.root ?? reference
    }

    public static func rows(in day: DayDocument, matching query: String? = nil) -> [JournalRow] {
        var ancestors: [OutlineItem] = []
        var result: [JournalRow] = []
        for item in day.items {
            while let last = ancestors.last, last.depth >= item.depth { ancestors.removeLast() }
            guard !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if query == nil || item.text.range(of: query ?? "", options: [.caseInsensitive, .literal]) != nil {
                let ref = day.rebuiltIdentities == true || item.inferredIdentity == true ? nil :
                    day.fileID.map { RowReference(dateKey: day.dateKey, fileID: $0, itemID: item.id) }
                result.append(JournalRow(id: ID(day.dateKey, item.id), item: item,
                                         ancestors: ancestors, reference: ref))
            }
            ancestors.append(item)
        }
        return result
    }
}

public enum JournalDay: Equatable {
    case missing, unreadable, saved(DayDocument), draft(DayDocument)

    public var document: DayDocument? {
        switch self {
        case .saved(let document), .draft(let document): return document
        default: return nil
        }
    }

    public var hasContent: Bool {
        document?.items.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } == true
    }

    public var label: String {
        switch self {
        case .unreadable: return "未能读取"
        case .missing: return "未找到本地记录"
        case .draft: return "草稿"
        case .saved(let day):
            if !hasContent { return "已保存的空日" }
            return DayActivitySummary(document: day).hasTodos ? "" : "只有记录"
        }
    }

    public static func read(_ key: String, using store: DayStoring) -> JournalDay {
        do { return try store.loadIfPresent(dateKey: key).map(JournalDay.saved) ?? .missing }
        catch { return .unreadable }
    }

    // File timestamps may be round-tripped to whole seconds. Compare the actual outline
    // and stable identities, never the clock or an invented UUID from a legacy row.
    public func sameOutline(as other: JournalDay) -> Bool {
        guard let a = document, let b = other.document else { return self == other }
        guard a.dateKey == b.dateKey, a.fileID == b.fileID, a.rebuiltIdentities == b.rebuiltIdentities,
              a.items.count == b.items.count else { return false }
        return zip(a.items, b.items).allSatisfy { l, r in
            (l.id == r.id || (l.inferredIdentity == true && r.inferredIdentity == true)) &&
            l.depth == r.depth && l.kind == r.kind && l.text == r.text && l.origin == r.origin &&
            l.checked == r.checked && l.manualStrikethrough == r.manualStrikethrough
        }
    }
}

public enum JournalFilter: String, CaseIterable {
    case all = "全部", checked = "已勾选", pending = "待跟进", notes = "记录"
}

public struct WeekReview {
    public let dates: [String]
    public let today: String
    public let days: [String: JournalDay]
    public let rows: [JournalRow]
    private let lastInWeek: [RowReference: JournalRow.ID]
    private let chains: [RowReference: [JournalRow]]

    public init(dates: [String], today: String, days: [String: JournalDay]) {
        self.dates = dates
        self.today = today
        self.days = days
        rows = dates.flatMap { days[$0]?.document.map { JournalRow.rows(in: $0) } ?? [] }
        var latest: [RowReference: JournalRow.ID] = [:]
        var chains: [RowReference: [JournalRow]] = [:]
        // Only continued tasks need a history. Group once while reading the week,
        // so rendering each row does not re-scan the entire week on the main thread.
        let continued = Set(rows.compactMap { $0.item.origin?.root })
        for row in rows {
            guard let key = row.root else { continue }
            if row.dateKey <= today && row.isTask { latest[key] = row.id }
            if continued.contains(key) { chains[key, default: []].append(row) }
        }
        self.chains = chains
        lastInWeek = latest
    }

    public func history(of row: JournalRow) -> [JournalRow] {
        row.root.flatMap { chains[$0] } ?? []
    }

    public func filtered(_ filter: JournalFilter) -> [JournalRow] {
        rows.filter { row in
            if filter == .all { return true }
            guard row.dateKey <= today else { return false }
            switch filter {
            case .all: return true
            case .checked: return row.isTask && row.item.checked
            case .pending: return row.pending && (row.root.map { lastInWeek[$0] == row.id } ?? true)
            case .notes: return !row.isTask
            }
        }
    }

    public func report(selected: Set<JournalRow.ID>, titles: Bool, markdown: Bool) -> String {
        var output = [(markdown ? "## " : "") + DateKey.weekTitle(dates) + " 工作回顾"]
        var lastDay = ""
        var written = Set<JournalRow.ID>()
        for row in rows where selected.contains(row.id) {
            if lastDay != row.dateKey {
                lastDay = row.dateKey
                output.append((markdown ? "### " : "") + DateKey.shortLabel(lastDay) + (lastDay > today ? " · 安排" : ""))
            }
            var depth = 0
            for ancestor in row.ancestors {
                let key = JournalRow.ID(lastDay, ancestor.id)
                guard titles || selected.contains(key) else { continue }
                if written.insert(key).inserted {
                    output.append(String(repeating: "  ", count: depth) + (markdown ? "- " : "") + ancestor.text)
                }
                depth += 1
            }
            guard written.insert(row.id).inserted else { continue }
            var prefix = markdown ? "- " : ""
            if row.isTask {
                prefix += markdown ? (row.item.checked ? "[x] " : "[ ] ") : (row.item.checked ? "✓ " : "○ ")
            }
            let title: String
            if row.item.manualStrikethrough && !row.item.checked {
                title = markdown ? "~~\(row.item.text)~~" : "（已划线）\(row.item.text)"
            } else { title = row.item.text }
            output.append(String(repeating: "  ", count: depth) + prefix + title)
        }
        return output.joined(separator: "\n")
    }
}

public struct CarryPlan {
    public let additions: [OutlineItem]
    public let taskCount: Int
    public let duplicates: [UUID: UUID]
    public let copyOnly: Bool

    public init(source: DayDocument, target: DayDocument, selected: Set<UUID>,
                edits: [UUID: String] = [:], uncertain: Set<UUID> = [], ids: [UUID: UUID] = [:]) {
        let rows = JournalRow.rows(in: source)
        var existing: [RowReference: UUID] = [:]
        for item in target.items {
            if let root = item.origin?.root { existing[root] = item.id }
        }
        var duplicates: [UUID: UUID] = [:]
        let canLink = target.fileID != nil && target.rebuiltIdentities != true
        var roots = Set<RowReference>()
        var tasks = Set<UUID>()
        var copyOnly = false
        for row in rows where row.pending {
            if canLink, let root = row.root, !uncertain.contains(row.item.id) {
                if let found = existing[root] {
                    duplicates[row.item.id] = found
                } else if selected.contains(row.item.id), roots.insert(root).inserted {
                    tasks.insert(row.item.id)
                }
            } else if selected.contains(row.item.id) {
                tasks.insert(row.item.id)
                copyOnly = true
            }
        }
        self.duplicates = duplicates
        self.taskCount = tasks.count
        self.copyOnly = copyOnly
        var additions: [OutlineItem] = []
        var written = Set<UUID>()
        for row in rows where !tasks.isEmpty {
            let item = row.item
            let isTask = tasks.contains(item.id)
            guard isTask || (!row.isTask && selected.contains(item.id) && !item.isStruck) else { continue }
            for (depth, ancestor) in row.ancestors.enumerated() where written.insert(ancestor.id).inserted {
                additions.append(OutlineItem(id: ids[ancestor.id] ?? UUID(), depth: depth, kind: .text, text: ancestor.text))
            }
            guard written.insert(item.id).inserted else { continue }
            var newItem = OutlineItem(id: ids[item.id] ?? UUID(), depth: row.ancestors.count, kind: item.kind,
                                      text: edits[item.id] ?? item.text)
            if isTask, !copyOnly, let ref = row.reference, let root = row.root {
                newItem.origin = CarryOrigin(source: ref, root: root)
            }
            additions.append(newItem)
        }
        self.additions = additions
    }
}
