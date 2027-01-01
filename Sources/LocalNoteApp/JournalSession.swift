import Foundation
import Combine
#if canImport(LocalNoteCore)
import LocalNoteCore
#endif

struct JournalError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum JournalPage: String {
    case review = "回顾", draft = "周报", search = "搜索", carry = "接着做", source = "今天"
}

struct WeekDraft {
    var selected: [JournalRow.ID: JournalRow] = [:]
    var includeTitles = true
    var plain = false
    var output = ["", ""]
    var original = ["", ""]
    var copied: [Int: String] = [:]
    var snapshot: [JournalRow.ID: JournalRow] = [:]
    var needsReview = false
    var index: Int { plain ? 1 : 0 }
    var edited: Bool { output != original }
    var unsent: Bool { output.indices.contains { output[$0] != original[$0] && copied[$0] != output[$0] } }

    mutating func generate(_ week: WeekReview) {
        output = [true, false].map { week.report(selected: Set(selected.keys), titles: includeTitles, markdown: $0) }
        original = output
        snapshot = selected
        needsReview = false
        copied.removeAll()
    }
}

struct CarryEditor {
    var source: String
    var today: String
    var sourceDay: JournalDay
    var targetDay: JournalDay
    var rows: [JournalRow] = []
    var selected = Set<UUID>()
    var edits: [UUID: String] = [:]
    var ids: [UUID: UUID] = [:]
    var uncertain = Set<UUID>()
    var unread: [String] = []
    var expanded = false
    var confirmedCopy = false
    var plan: CarryPlan? {
        guard let diskSource = sourceDay.document, targetDay != .unreadable else { return nil }
        let target = targetDay.document ?? DayDocument(dateKey: today, fileID: UUID())
        return CarryPlan(source: diskSource, target: target, selected: selected, edits: edits,
                         uncertain: uncertain, ids: ids)
    }
    var hasChanges: Bool { !edits.isEmpty || !selected.isEmpty }
}

struct JournalReader {
    let key: String
    let current: JournalDay
    let store: DayStoring

    init(_ model: AppModel) {
        key = model.dateKey
        current = model.currentJournalDay
        // Do not share the foreground store's encoder/decoder with a worker.
        if let file = model.dayStore as? FileDayStore { store = FileDayStore(rootURL: file.rootURL) }
        else { store = model.dayStore }
    }

    func read(_ date: String) -> JournalDay { date == key ? current : JournalDay.read(date, using: store) }

    func searchDates(today: String, all: Bool) throws -> [String] {
        guard all, let file = store as? FileDayStore else {
            return (0..<90).compactMap { DateKey.adding(days: -$0, to: today) }
        }
        var dates = Set([key])
        do {
            for name in try FileManager.default.contentsOfDirectory(atPath: file.rootURL.path)
                where name.hasSuffix(".json") {
                let date = String(name.dropLast(5))
                if DateKey.isValid(date) { dates.insert(date) }
            }
        } catch CocoaError.fileReadNoSuchFile { return [key] }
        return dates.filter { $0 <= today }.sorted(by: >) + dates.filter { $0 > today }.sorted()
    }
}

final class JournalSession: ObservableObject {
    @Published var week = WeekReview(dates: [], today: "", days: [:])
    @Published var filter = JournalFilter.all
    @Published var selectedOnly = false
    @Published var draft = WeekDraft()
    @Published var rebuild = false
    @Published var pendingTitles: Bool?
    private var drafts: [String: WeekDraft] = [:]
    @Published var carry: CarryEditor?
    @Published var query = ""
    @Published var allDates = false
    @Published var results: [JournalRow] = []
    @Published var unread: [String] = []
    @Published var cursor = 0
    @Published var limit = 30
    @Published var scanning = false
    @Published var message = ""
    var returnRow: JournalRow.ID?
    private var lastCursor = 0
    var startDay = ""
    var startAnchor: UUID?
    var fromCalendar = false
    var inProgress: Bool { draft.unsent || drafts.values.contains(where: \.unsent) || carry?.hasChanges == true }
    private var pending: DispatchWorkItem?
    private var token: ScanCancellation?
    private let queue = DispatchQueue(label: "dev.sealdot.LocalNote.read", qos: .userInitiated)

    func cancelReads() {
        token?.cancel()
        token = nil
        pending?.cancel()
        pending = nil
        scanning = false
    }

    func resetAfterRestore() {
        cancelReads()
        results = []
        unread = []
        if carry?.hasChanges == true {
            // Keep the user's wording, invalidate the preview so the next open must recheck it.
            carry?.confirmedCopy = false
            carry?.targetDay = .unreadable
        } else { carry = nil }
        draft.needsReview = true
        for key in Array(drafts.keys) { drafts[key]?.needsReview = true }
        returnRow = nil
    }

    func releaseResults() {
        cancelReads()
        results.removeAll()
        unread.removeAll()
        if let key = week.dates.first, !draft.selected.isEmpty || draft.edited { drafts[key] = draft }
        draft = WeekDraft()
        week = WeekReview(dates: [], today: "", days: [:])
    }

    func readWeek(_ day: String, model: AppModel) {
        cancelReads()
        let dates = DateKey.week(of: day)
        if let key = week.dates.first, key != dates.first {
            if !draft.selected.isEmpty || draft.edited { drafts[key] = draft }
            selectedOnly = false
        }
        if dates.first != week.dates.first {
            draft = drafts.removeValue(forKey: dates.first ?? "") ?? WeekDraft()
        }
        let reader = JournalReader(model)
        let today = model.todayKey
        message = ""
        scanning = true
        let job = ScanCancellation()
        token = job
        week = WeekReview(dates: dates, today: today, days: [:])
        let work = DispatchWorkItem { [weak self] in
            let days = Dictionary(uniqueKeysWithValues: dates.map { ($0, reader.read($0)) })
            let review = WeekReview(dates: dates, today: today, days: days)
            DispatchQueue.main.async {
                guard let self = self, self.token === job else { return }
                self.scanning = false
                self.week = review
                if self.draft.needsReview || self.hasChangedSelection {
                    self.message = "原记录有变化，请核对已选内容。"
                }
            }
        }
        pending = work
        queue.async(execute: work)
    }

    var hasChangedSelection: Bool {
        guard !draft.selected.isEmpty else { return false }
        let matched = week.rows.filter { draft.selected[$0.id] == $0 }
        return matched.count != draft.selected.count
    }

    func verifySelection() {
        let valid = week.rows.filter { draft.selected[$0.id] != nil }
        draft.selected = Dictionary(uniqueKeysWithValues: valid.map { ($0.id, $0) })
        draft.needsReview = false
        selectedOnly = false
        message = "已更新选择，无法定位的原行已移除。"
    }

    func search(model: AppModel, immediate: Bool = false, restore: Bool = false) {
        cancelReads()
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Navigation can trigger a second refresh as SwiftUI observes the reloaded
        // day. Keep the selection through both reads, even between result batches.
        if !restore {
            lastCursor = 0
            returnRow = nil
        } else if results.indices.contains(cursor) {
            lastCursor = cursor
            if returnRow == nil { returnRow = results[cursor].id }
        }
        let previous = returnRow
        message = ""
        results = []
        unread = []
        cursor = 0
        limit = 30
        guard !needle.isEmpty else { return }
        let reader = JournalReader(model)
        let today = model.todayKey
        let all = allDates
        let job = ScanCancellation()
        token = job
        scanning = true
        let work = DispatchWorkItem { [weak self] in
            var batch: [JournalRow] = []
            var bad: [String] = []
            var published = 0
            func publish(done: Bool, error: String = "") {
                let values = batch, unread = bad
                published += values.count
                batch.removeAll(keepingCapacity: true)
                bad.removeAll(keepingCapacity: true)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.token === job else { return }
                    if let previous = previous, let position = values.firstIndex(where: { $0.id == previous }) {
                        self.cursor = self.results.count + position
                        self.limit = max(self.limit, self.cursor + 30)
                    }
                    self.results += values
                    self.unread += unread
                    if done {
                        if let previous = previous, !self.results.contains(where: { $0.id == previous }) {
                            self.cursor = min(self.lastCursor, max(0, self.results.count - 1))
                            self.limit = max(self.limit, self.cursor + 30)
                        }
                        self.scanning = false
                        self.message = error
                    }
                }
            }
            do {
                let dates = try reader.searchDates(today: today, all: all)
                for (index, day) in dates.enumerated() {
                    if job.cancelled { return }
                    autoreleasepool {
                        let state = reader.read(day)
                        if state == .unreadable { bad.append(day) }
                        if let doc = state.document { batch += JournalRow.rows(in: doc, matching: needle) }
                    }
                    if !batch.isEmpty && (published == 0 || (published < 30 && published + batch.count >= 30) || index % 48 == 0) {
                        publish(done: false)
                    }
                }
                publish(done: true)
            } catch { publish(done: true, error: "未能列出本机记录，请检查文件夹权限。") }
        }
        pending = work
        queue.asyncAfter(deadline: .now() + (immediate ? 0 : 0.15), execute: work)
    }
}

private final class ScanCancellation {
    private let lock = NSLock()
    private var flag = false
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func cancel() { lock.lock(); flag = true; lock.unlock() }
}
