import AppKit
import Foundation
import SwiftUI

// Two copies run in lockstep with journal-interaction.sh. Never order a window
// on screen, register shortcuts, access a user's credentials or use the network.
private final class InteractionSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func save(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

@main
private enum JournalInteraction {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .aqua)
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let store = FileDayStore(rootURL: dir.appendingPathComponent("days"))
        let key = "2026-12-20"
        for offset in 0..<90 {
            let date = DateKey.adding(days: -offset, to: key)!
            let items = (0..<40).map { index in
                OutlineItem(text: index == 0 ? "确认上线时间" : "本地测试记录 \(index)")
            }
            try store.save(DayDocument(dateKey: date, items: items, fileID: UUID()))
        }
        let long = String(repeating: "这行很长，需要换行。", count: 10)
        try store.save(DayDocument(dateKey: "2025-12-31", items: [OutlineItem(text: "复核上年事项")]))
        try store.save(DayDocument(dateKey: "2026-12-21", items: [OutlineItem(text: long), OutlineItem(text: "下一项")]))
        let name = "dev.sealdot.LocalNote.layout.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let model = AppModel(dayStore: store, snapshotStore: SyncSnapshotStore(rootURL: dir.appendingPathComponent("sync")),
                             secretStore: InteractionSecrets(), notionClient: NotionClient(), defaults: defaults,
                             today: DateKey.date(from: key)!, monitorsNetwork: false)
        model.setAppearanceMode(.light)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        func mount() {
            window.contentViewController = NSHostingController(rootView: ContentView(model: model))
            window.setContentSize(NSSize(width: 440, height: 560))
        }
        @discardableResult
        func draw(_ delay: Double = 0.002) -> NSBitmapImageRep {
            RunLoop.main.run(until: Date().addingTimeInterval(delay))
            let view = window.contentViewController!.view
            view.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && !window.isKeyWindow && view.bounds.size == NSSize(width: 440, height: 560))
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return bitmap
        }
        func duration(_ block: () -> Void) -> Double {
            let start = ProcessInfo.processInfo.systemUptime
            block()
            return 1000 * (ProcessInfo.processInfo.systemUptime - start)
        }
        for (state, date) in [("today", key), ("history", "2025-12-31"), ("long", "2026-12-21"), ("empty", "2026-12-22")] {
            model.navigate(to: date)
            mount()
            try draw(0.14).representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(state + ".png"))
            window.contentViewController = nil
        }
        model.navigate(to: key)
        let id = model.document.items[0].id
        print("ready")
        fflush(stdout)
        while readLine() != nil {
            autoreleasepool {
                let open = duration { mount(); draw() }
                let toggle = duration { model.toggleCompletion(id: id); draw() }
                var values = [open, toggle]
                #if JOURNAL_CANDIDATE
                func pump(_ done: () -> Bool) {
                    let limit = Date().addingTimeInterval(5)
                    while !done() && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
                    precondition(done())
                }
                values.append(duration {
                    model.openJournal(.review)
                    pump { !model.journal.scanning && model.journal.week.rows.count == 280 }
                    draw()
                })
                model.closeJournal()
                model.journal.query = ""
                model.openJournal(.search)
                draw()
                values.append(duration {
                    model.journal.query = "上线"
                    model.journal.search(model: model)
                    pump { !model.journal.results.isEmpty }
                    draw()
                })
                model.closeJournal()
                #endif
                window.contentViewController = nil
                print(values.map { String(format: "%.3f", $0) }.joined(separator: " "))
                fflush(stdout)
            }
        }
    }
}
