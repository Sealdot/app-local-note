import Foundation
import AppKit
import SwiftUI

// Offline fixtures only. No status item, real credentials, hotkey registration or visible windows.
private final class PreviewSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func save(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

@main
private enum JournalPreview {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let days = root.appendingPathComponent("days")
        let sample = URL(fileURLWithPath: "docs/v0.4.0/backup-example", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.copyItem(at: sample.appendingPathComponent("days"), to: days)
        let store = FileDayStore(rootURL: days)
        let today = "2026-12-21"
        try store.save(DayDocument(dateKey: today, items: [
            OutlineItem(text: "准备周会", checked: true),
            OutlineItem(depth: 1, kind: .numbered, text: "整理上周进展", manualStrikethrough: true),
            OutlineItem(depth: 1, kind: .numbered, text: "列出本周优先事项"),
            OutlineItem(text: "跟进反馈"),
            OutlineItem(depth: 1, kind: .numbered, text: "确认下一步安排"),
            OutlineItem(text: "写下今天的复盘")
        ], fileID: UUID()))
        let name = "dev.sealdot.LocalNote.preview.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let model = AppModel(dayStore: store, snapshotStore: SyncSnapshotStore(rootURL: root.appendingPathComponent("sync")),
                             secretStore: PreviewSecrets(), notionClient: NotionClient(), defaults: defaults,
                             today: DateKey.date(from: today)!, monitorsNetwork: false)
        func render(_ name: String, calendar: Bool = false, settings: SettingsPane? = nil) throws {
            let controller = NSHostingController(rootView: ContentView(model: model, initiallyShowingSettings: settings != nil,
                                                initiallyShowingCalendar: calendar, initialSettingsPane: settings ?? .overview))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.contentViewController = controller
            window.setContentSize(NSSize(width: 440, height: 560))
            window.isReleasedWhenClosed = false
            RunLoop.current.run(until: Date().addingTimeInterval(0.17))
            controller.view.layoutSubtreeIfNeeded()
            let bounds = controller.view.bounds
            guard bounds.width == 440 && bounds.height == 560,
                  let image = controller.view.bitmapImageRepForCachingDisplay(in: bounds) else {
                throw JournalError("Unexpected frame for \(name): \(bounds)")
            }
            controller.view.cacheDisplay(in: bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name + ".png"))
            precondition(!window.isVisible && !window.isKeyWindow)
            window.contentViewController = nil
            print("Offscreen \(name) 440 × 560")
        }
        app.appearance = NSAppearance(named: .aqua)
        model.setAppearanceMode(.light)
        try render("day")
        try render("calendar", calendar: true)
        try render("settings", settings: .overview)
        try render("shortcut", settings: .quickCapture)
        try render("archive", settings: .archive)
        model.archiveSession.plan = try model.archive.preview(sample)
        model.archiveSession.page = .preview
        try render("restore", settings: .archive)
        model.openJournal(.review, calendar: true)
        let session = model.journal
        session.readWeek("2026-12-18", model: model)
        try render("week")
        for row in session.week.rows where ["确认上线时间", "核对名单"].contains(row.item.text) {
            session.draft.selected[row.id] = row
        }
        session.draft.generate(session.week)
        model.journalPage = .draft
        try render("report")
        model.closeJournal()
        model.openJournal(.carry, calendar: true)
        if let row = session.carry?.rows.first(where: { $0.item.text == "确认上线时间" }) {
            session.carry?.selected.insert(row.item.id)
        }
        try render("carry")
        model.closeJournal()
        session.query = "上线"
        model.openJournal(.search)
        try render("search")
        model.closeJournal()
        for (index, theme) in ThemeID.allCases.enumerated() {
            model.setTheme(theme)
            for mode in [AppearanceMode.light, .dark] {
                model.setAppearanceMode(mode)
                let accents = CommandLine.arguments.contains("--matrix") ? AccentID.allCases :
                    [AccentID.allCases[(index * 2 + (mode == .dark ? 1 : 0)) % AccentID.allCases.count]]
                for accent in accents {
                    model.setAccent(accent)
                    let suffix = accents.count == 1 ? "" : "-" + accent.rawValue
                    try render(theme.rawValue + "-" + mode.rawValue + suffix, calendar: true)
                }
            }
        }
    }
}
