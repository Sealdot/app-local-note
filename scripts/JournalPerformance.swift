import Foundation
#if JOURNAL_IDLE_WINDOW || JOURNAL_LOAD_CHECK
import AppKit
import SwiftUI
#endif

/// A read-only, synchronous probe of the same store, row matching and week
/// aggregation as the app. Excludes UI, debounce, dispatch and network time.
@main
enum JournalPerformance {
    static let today = "2026-12-27" // Sunday, so the whole sample week is in the past or today.
    static let rounds = 30
    static let warmups = 3

    struct Timing {
        let firstBatch: Double
        let complete: Double

        init(since start: UInt64, batch: UInt64? = nil) {
            let end = DispatchTime.now().uptimeNanoseconds
            firstBatch = Double((batch ?? end) - start) / 1_000_000
            complete = Double(end - start) / 1_000_000
        }
    }

    static func populate(_ url: URL, days: Int, rows: Int) throws -> FileDayStore {
        let store = FileDayStore(rootURL: url)
        for offset in 0..<days {
            let key = DateKey.adding(days: -offset, to: today)!
            let items = (0..<rows).map { index in
                OutlineItem(depth: index % 2, kind: index % 2 == 0 ? .checkbox : .numbered,
                            text: index == rows - 1 ? "确认交期 #\(index)" : "第 \(index) 项，整理第一版提案",
                            checked: index % 4 == 0)
            }
            try store.save(DayDocument(dateKey: key, items: items, fileID: UUID()))
        }
        return store
    }

    static func singleDay(_ store: FileDayStore, expected: Int) -> Timing {
        let start = DispatchTime.now().uptimeNanoseconds
        let day = JournalDay.read(today, using: store)
        precondition(day.document?.items.count == expected)
        return Timing(since: start)
    }

    static func week(_ store: FileDayStore) -> Timing {
        let start = DispatchTime.now().uptimeNanoseconds
        let dates = DateKey.week(of: today)
        let days = Dictionary(uniqueKeysWithValues: dates.map { ($0, JournalDay.read($0, using: store)) })
        let review = WeekReview(dates: dates, today: today, days: days)
        let all = review.filtered(.all)
        precondition(dates.first == "2026-12-21" && dates.last == today && all.count == 280)
        // WeekReview is materialized as one unit. All rows are available together.
        return Timing(since: start)
    }

    static func search(_ store: FileDayStore, allDates: Bool) throws -> Timing {
        let start = DispatchTime.now().uptimeNanoseconds
        let dates: [String]
        if allDates {
            let names = try FileManager.default.contentsOfDirectory(atPath: store.rootURL.path)
            dates = names.compactMap { name -> String? in
                guard name.hasSuffix(".json") else { return nil }
                let key = String(name.dropLast(5))
                return DateKey.isValid(key) ? key : nil
            }.sorted(by: >)
        } else {
            dates = (0..<90).map { DateKey.adding(days: -$0, to: today)! }
        }
        var count = 0
        var firstBatch: UInt64?
        for key in dates {
            let matches = autoreleasepool { () -> Int in
                guard let day = JournalDay.read(key, using: store).document else { return 0 }
                return JournalRow.rows(in: day, matching: "确认交期").count
            }
            count += matches
            if count >= 30 && firstBatch == nil { firstBatch = DispatchTime.now().uptimeNanoseconds }
        }
        precondition(count == (allDates ? 3_650 : 90) && firstBatch != nil)
        return Timing(since: start, batch: firstBatch)
    }

    static func stats(_ values: [Double]) -> String {
        let sorted = values.sorted()
        let median = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        let p95 = sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1]
        return String(format: "%.3f / %.3f", median, p95)
    }

    static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("LocalNote-Journal-\(UUID())")
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        #if JOURNAL_LOAD_CHECK
        try JournalLoad.verify(in: root)
        #elseif JOURNAL_IDLE_CHECK
        try IdleProbe.verify(in: root)
        #else
        let recent = try populate(root.appendingPathComponent("recent"), days: 7, rows: 40)
        let history = try populate(root.appendingPathComponent("history"), days: 3_650, rows: 40)
        let longDay = try populate(root.appendingPathComponent("long-day"), days: 1, rows: 500)
        let cases: [(String, () throws -> Timing)] = [
            ("Read today, 7 files", { singleDay(recent, expected: 40) }),
            ("Read today, 3650 files", { singleDay(history, expected: 40) }),
            ("Read 500-row day", { singleDay(longDay, expected: 500) }),
            ("Week Mon through Sun (7 days, 280 rows)", { week(history) }),
            ("Search 90 days (90 hits)", { try search(history, allDates: false) }),
            ("Search 3650 days incl. listing (3650 hits)", { try search(history, allDates: true) })
        ]
        var samples = Array(repeating: [Timing](), count: cases.count)
        print("Synthetic data only. Warmups \(warmups), measured \(rounds) per case. Median / nearest-rank P95, ms.")
        for round in -warmups..<rounds {
            for (index, entry) in cases.enumerated() {
                let timing = try autoreleasepool(invoking: entry.1)
                if round >= 0 { samples[index].append(timing) }
            }
        }
        print("Case | 30 matches or full read if unbatched | Full read")
        for (index, entry) in cases.enumerated() {
            print("\(entry.0) | \(stats(samples[index].map(\.firstBatch))) | \(stats(samples[index].map(\.complete)))")
        }
        #endif
    }
}

#if JOURNAL_IDLE_CHECK
// Only the explicit window variant mounts ContentView. Both modes use synthetic
// files, independent preferences, a fake secret store and a counting HTTP client.
private final class IdleProbe: DayStoring, SecretStoring, HTTPTransporting {
    let store: FileDayStore
    private(set) var reads: [String] = []
    private(set) var writes = 0
    private(set) var requests = 0

    init(_ store: FileDayStore) { self.store = store }

    func loadIfPresent(dateKey: String) throws -> DayDocument? {
        reads.append(dateKey)
        return try store.loadIfPresent(dateKey: dateKey)
    }
    func load(dateKey: String) throws -> DayDocument {
        try loadIfPresent(dateKey: dateKey) ?? DayDocument(dateKey: dateKey)
    }
    func save(_ day: DayDocument) throws { writes += 1 }
    func read(account: String) throws -> String? { nil }
    func save(_ value: String, account: String) throws { preconditionFailure("unexpected keychain save") }
    func delete(account: String) throws { preconditionFailure("unexpected keychain delete") }
    func send(_ request: URLRequest, completion: @escaping (Result<(Data, HTTPURLResponse), Error>) -> Void) {
        requests += 1
        completion(.failure(URLError(.notConnectedToInternet)))
    }

    static func verify(in root: URL) throws {
        let domain = "dev.sealdot.LocalNote.idle.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try JournalPerformance.populate(root.appendingPathComponent("days"), days: 90, rows: 40)
        let probe = IdleProbe(store)
        let day = JournalPerformance.today
        let now = DateKey.date(from: day)!
        let model = AppModel(dayStore: probe, snapshotStore: SyncSnapshotStore(rootURL: root.appendingPathComponent("sync")),
                             secretStore: probe, notionClient: NotionClient(transport: probe), defaults: defaults,
                             today: now, monitorsNetwork: false)
        #if JOURNAL_IDLE_WINDOW
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let keys = IdleRegistration()
        model.quickCapture = QuickCaptureController(model: model, defaults: defaults, registration: keys)
        model.quickCapture.start()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.contentViewController = NSHostingController(rootView: ContentView(model: model))
        panel.setContentSize(NSSize(width: 440, height: 560))
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.level = .normal
        panel.isReleasedWhenClosed = false
        if let frame = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.maxX - 450, y: frame.minY + 10))
        }
        let wasActive = NSRunningApplication.current.isActive
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        panel.contentView?.layoutSubtreeIfNeeded()
        precondition(panel.isVisible && !panel.isKeyWindow && (wasActive || !NSRunningApplication.current.isActive))
        let fm = FileManager.default
        let before = Set(try fm.subpathsOfDirectory(atPath: root.path))
        let cpu = clock()
        print("A07 mounted native 440x560 daily list, 40 rows, window visible, key=false, registration calls=\(keys.calls)")
        #endif
        model.prepareForOpen(now: now)
        model.syncNow()
        precondition(!model.syncEnabled && model.quickCapture.shortcut == nil)
        precondition(probe.reads == [day] && probe.writes == 0 && probe.requests == 0)
        print("A07 started \(Date()). Single-day load only, 90 synthetic files, no sync or hotkey.")
        fflush(stdout)
        let start = DispatchTime.now().uptimeNanoseconds
        // Use the same monotonic clock for the deadline and measured duration.
        // A wall-clock adjustment or an early wake should never shorten the run.
        let deadline = start + 600_000_000_000
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { break }
            let end = Date().addingTimeInterval(Double(deadline - now) / 1_000_000_000)
            let timer = Timer(fire: end, interval: 0, repeats: false) { _ in }
            RunLoop.main.add(timer, forMode: .default)
            RunLoop.main.run(until: end)
            timer.invalidate()
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
        print("A07 finished \(Date()). Seconds \(elapsed), reads \(probe.reads.count), writes \(probe.writes), HTTP \(probe.requests).")
        print("A07 dayUnchanged=\(model.dateKey == day) scanning=\(model.journal.scanning) sync=\(model.syncEnabled)")
        fflush(stdout)
        #if JOURNAL_IDLE_WINDOW
        let after = Set(try fm.subpathsOfDirectory(atPath: root.path))
        let seconds = Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
        print("A07 visible=\(panel.isVisible) key=\(panel.isKeyWindow) registrations=\(keys.calls) unchangedFiles=\(after == before) processCPUSeconds=\(seconds)")
        if after != before { print("Synthetic paths changed: \(after.symmetricDifference(before).sorted())") }
        fflush(stdout)
        guard panel.isVisible && !panel.isKeyWindow && keys.calls == 0 && before == after else {
            print("FAIL A07 window, shortcut or file assertions")
            exit(1)
        }
        #endif
        guard elapsed >= 600, model.dateKey == day, !model.journal.scanning, !model.syncEnabled,
              probe.reads == [day], probe.writes == 0, probe.requests == 0 else {
            print("FAIL A07 idle counters")
            exit(1)
        }
        print("PASS A07 idle checks")
    }
}
#endif

#if JOURNAL_IDLE_WINDOW
private final class IdleRegistration: QuickShortcutRegistering {
    private(set) var calls = 0
    func replace(with shortcut: QuickShortcut?, action: @escaping () -> Void) -> Bool {
        calls += 1
        return false
    }
}
#endif
