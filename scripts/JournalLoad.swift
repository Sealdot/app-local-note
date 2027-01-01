#if JOURNAL_LOAD_CHECK
import AppKit
import SwiftUI

/// Exercise the real asynchronous search and Markdown export on private fixtures.
/// Windows never become visible. Sample run-loop gaps, including offscreen drawing.
enum JournalLoad {
    private final class Secrets: SecretStoring {
        func read(account: String) throws -> String? { nil }
        func save(_ value: String, account: String) throws { preconditionFailure() }
        func delete(account: String) throws { preconditionFailure() }
    }

    static func verify(in root: URL) throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let name = "dev.sealdot.LocalNote.load.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = try JournalPerformance.populate(root.appendingPathComponent("days"), days: 3650, rows: 40)
        let model = AppModel(dayStore: store, snapshotStore: SyncSnapshotStore(rootURL: root.appendingPathComponent("sync")),
                             secretStore: Secrets(), notionClient: NotionClient(), defaults: defaults,
                             today: DateKey.date(from: JournalPerformance.today)!, monitorsNetwork: false)
        let journal = model.journal
        let archive = model.archive
        let session = model.archiveSession
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
                              styleMask: .titled, backing: .buffered, defer: false)
        func mount<V: View>(_ view: V) {
            window.contentViewController = NSHostingController(rootView: view)
            window.setContentSize(NSSize(width: 440, height: 560))
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
        var previous = now()
        var worst = 0.0
        func sample() {
            let tick = now()
            worst = max(worst, tick - previous)
            previous = tick
        }
        func wait(_ ready: () -> Bool) {
            let start = now()
            while !ready() {
                RunLoop.main.run(until: Date().addingTimeInterval(0.002))
                sample()
                precondition(now() - start < 30_000)
            }
        }
        func draw() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            let view = window.contentViewController!.view
            view.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && view.bounds.size == NSSize(width: 440, height: 560))
            view.cacheDisplay(in: view.bounds, to: view.bitmapImageRepForCachingDisplay(in: view.bounds)!)
            sample()
        }
        func measure(_ operation: () -> Void) -> Double {
            let start = now()
            operation()
            draw()
            return now() - start
        }
        var misses = [Double](), feedback = [Double](), changed = [Double]()
        var exporting = [Double](), cancelled = [Double](), gaps = [Double]()
        model.openJournal(.search)
        mount(ContentView(model: model))
        for step in -JournalPerformance.warmups..<JournalPerformance.rounds {
            autoreleasepool {
                journal.allDates = false
                journal.query = ""
                journal.search(model: model)
                draw()
                let miss = measure {
                    journal.query = "虚构无命中词"
                    journal.search(model: model)
                    wait { !journal.scanning }
                    precondition(journal.results.isEmpty && journal.unread.isEmpty && journal.message.isEmpty)
                }
                journal.allDates = true
                journal.query = ""
                draw()
                previous = now()
                worst = 0
                let first = measure {
                    journal.query = "确认交期"
                    journal.search(model: model)
                }
                precondition(journal.scanning)
                wait { journal.results.count >= 30 }
                draw()
                let reset = measure {
                    journal.query = ""
                    journal.search(model: model)
                }
                precondition(journal.results.isEmpty && !journal.scanning)
                if step >= 0 { misses.append(miss); feedback.append(first); changed.append(reset); gaps.append(worst) }
            }
        }
        journal.query = "确认交期"
        worst = 0
        previous = now()
        let full = measure {
            journal.search(model: model, immediate: true)
            wait { !journal.scanning }
            precondition(journal.results.count == 3650)
        }
        let searchGap = worst
        model.closeJournal()
        precondition(journal.results.isEmpty)
        session.page = .markdown
        session.choice = .all
        mount(DataArchiveView(model: model, onBack: {}))
        for step in -JournalPerformance.warmups..<JournalPerformance.rounds {
            let dest = root.appendingPathComponent("export-\(step)")
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: dest) }
            session.report = nil
            draw()
            previous = now()
            worst = 0
            let first = measure {
                session.run("正在导出…", showsPartialOutput: true, work: { progress in
                    try archive.markdown(range: nil, in: dest, progress: progress)
                }, done: { session.report = $0 })
            }
            precondition(session.isBusy && session.progress != nil)
            wait { !session.isBusy || session.progress!.completedUnitCount >= 8 }
            let cancel = measure {
                session.progress?.cancel()
                wait { !session.isBusy }
            }
            precondition(session.error == nil && session.report!.written >= 8 && session.report!.unprocessed > 0)
            if step >= 0 { exporting.append(first); cancelled.append(cancel); gaps.append(worst) }
        }
        print("3650 synthetic days. 3 warmups + 30 samples. P50 / P95 ms including offscreen rendering.")
        for (key, data) in [("90-day miss", misses), ("All dates feedback", feedback),
                            ("Clear search", changed), ("Export feedback", exporting), ("Export cancel", cancelled)] {
            print("\(key): \(JournalPerformance.stats(data))")
        }
        print(String(format: "One full 3650-day search: %.3f ms. Worst sampled loop gap %.3f ms (full scan), %.3f ms (cancel runs).",
                     full, searchGap, gaps.max()!))
    }
}
#endif
