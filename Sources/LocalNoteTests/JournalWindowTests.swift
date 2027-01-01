#if LOCAL_NOTE_DIRECT_TESTS
import AppKit
import Carbon.HIToolbox
import SwiftUI

// Keep tests which order a window to the front out of --background.
func journalWindowTests() -> [TestCase] {
    [
        TestCase("Q02 Q03 Q04 native quick panel Escape, resumed draft, Return and history focus", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let model = fixture.model
            model.navigate(days: -3)
            let start = model.dateKey
            let panel = QuickCapturePanel(model: model)
            defer { panel.orderOut(nil); panel.close() }
            func send(_ code: Int, _ text: String) throws {
                let event = try NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                    characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code))
                    .unwrap("quick panel key")
                panel.sendEvent(event)
            }
            panel.present()
            try expect(waitUntil { panel.firstResponder is NSTextView }, "panel must have an editable field")
            let editor = try (panel.firstResponder as? NSTextView).unwrap("quick editor")
            editor.insertText("今天确认上线时间", replacementRange: NSRange(location: 0, length: 0))
            try send(kVK_Escape, "\u{1b}")
            try expect(!panel.isVisible && panel.hasDraft && model.dateKey == start, "Escape retains unsaved draft")
            panel.present()
            try expect(waitUntil { (panel.firstResponder as? NSTextView)?.string == "今天确认上线时间" }, "resume the same text")
            try send(kVK_Return, "\r")
            let saved = try fixture.dayStore.load(dateKey: model.todayKey)
            try expect(!panel.isVisible && !panel.hasDraft && model.dateKey == start, "Return dismisses without changing day")
            try expect(saved.items.map(\.text) == ["今天确认上线时间"], "commit just once")
        },
        TestCase("A03 marked input stays in the search and weekly draft editors", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let model = fixture.model
            let id = try model.addItem().unwrap("new note")
            model.updateText(id: id, text: "上线清单")
            try expect(model.flushSave(), "save original")
            let original = model.document
            let host = NSHostingController(rootView: ContentView(model: model))
            let window = NSWindow(contentViewController: host)
            defer { window.close() }
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            func insertCandidate(in editor: NSTextView) throws {
                let length = editor.string.utf16.count
                editor.setSelectedRange(NSRange(location: length, length: 0))
                editor.setMarkedText("shang", selectedRange: NSRange(location: 5, length: 0),
                                     replacementRange: NSRange(location: NSNotFound, length: 0))
                let pending = editor.string
                let router = OutlineCommandRouter.shared
                for action in [#selector(router.undoLocalNote(_:)), #selector(router.redoLocalNote(_:)), #selector(router.pasteLocalNote(_:))] {
                    let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
                    try expect(!router.validateMenuItem(item), "marked text takes priority over editing commands")
                    router.perform(action, with: nil)
                }
                try expect(editor.hasMarkedText() && editor.string == pending, "preserve native candidate")
                editor.insertText("上", replacementRange: editor.markedRange())
                try expect(!editor.hasMarkedText() && editor.string.hasSuffix("上"), "commit exactly the candidate")
            }
            func queryEditor(in view: NSView) -> NSTextView? {
                if let field = view as? NSSearchField { return field.currentEditor() as? NSTextView }
                for child in view.subviews { if let text = queryEditor(in: child) { return text } }
                return nil
            }
            model.openJournal(.search)
            try expect(waitUntil { queryEditor(in: host.view) != nil }, "search takes focus")
            let search = try queryEditor(in: host.view).unwrap("native search editor")
            try insertCandidate(in: search)
            try expect(waitUntil { !model.journal.scanning && model.journal.query == "上" && model.journal.results.count == 1 },
                       "search only committed text, query=\(model.journal.query), hits=\(model.journal.results.count), text=\(search.string)")
            model.closeJournal()
            model.openJournal(.review)
            try expect(waitUntil { !model.journal.scanning && !model.journal.week.rows.isEmpty }, "week loaded")
            let row = model.journal.week.rows[0]
            model.journal.draft.selected[row.id] = row
            model.journal.draft.generate(model.journal.week)
            model.journalPage = .draft
            func report(in view: NSView) -> NSTextView? {
                if let text = view as? NSTextView, text.isEditable && !text.isFieldEditor { return text }
                for child in view.subviews { if let text = report(in: child) { return text } }
                return nil
            }
            try expect(waitUntil { report(in: host.view) != nil }, "mount report")
            let draft = try report(in: host.view).unwrap("native draft editor")
            try expect(window.makeFirstResponder(draft), "focus report")
            let initial = model.journal.draft.output[0]
            try insertCandidate(in: draft)
            try expect(waitUntil { model.journal.draft.output[0] == initial + "上" }, "commit into report only")
            try expect(model.document == original, "no edits to daily outline")
        },
        TestCase("A03 S04 closing search restores the outline field and caret", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let model = fixture.model
            let item = try model.addItem().unwrap("first row")
            model.updateText(id: item, text: "午后继续整理")
            let controller = NSHostingController(rootView: ContentView(model: model))
            let window = NSWindow(contentViewController: controller)
            defer { window.close() }
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            func textField(_ view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.identifier?.rawValue == item.uuidString { return field }
                for child in view.subviews { if let field = textField(child) { return field } }
                return nil
            }
            try expect(waitUntil { textField(controller.view) != nil }, "daily editor")
            let field = try textField(controller.view).unwrap("outline editor")
            try expect(window.makeFirstResponder(field), "focus on outline")
            let range = NSRange(location: 2, length: 2)
            (field.currentEditor() as? NSTextView)?.setSelectedRange(range)
            NotificationCenter.default.post(name: .journalFind, object: nil)
            try expect(waitUntil { model.journalPage == .search && field.currentEditor() == nil &&
                (window.firstResponder as? NSTextView)?.string == "" }, "focus leaves outline")
            NotificationCenter.default.post(name: .journalBack, object: nil)
            try expect(waitUntil { model.journalPage == nil &&
                (textField(controller.view)?.currentEditor() as? NSTextView)?.selectedRange() == range },
                "restore selection and insertion point on return")
        },
        TestCase("S02 S04 A03 native query input, arrows, jump and return", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let model = fixture.model
            let key = DateKey.adding(days: -1, to: model.todayKey)!
            let day = DayDocument(dateKey: key, items: [OutlineItem(text: "上线首日"), OutlineItem(text: "上线确认")], fileID: UUID())
            try fixture.dayStore.save(day)
            let controller = NSHostingController(rootView: ContentView(model: model))
            let window = NSWindow(contentViewController: controller)
            defer { window.close() }
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            NotificationCenter.default.post(name: .journalFind, object: nil)
            try expect(waitUntil { model.journalPage == .search }, "find command opens search")
            try expect(waitUntil { window.firstResponder is NSTextView }, "search field receives first responder")
            let editor = try (window.firstResponder as? NSTextView).unwrap("search field editor")
            editor.insertText("上线", replacementRange: NSRange(location: 0, length: 0))
            try expect(waitUntil { model.journal.results.count == 2 && !model.journal.scanning }, "two native hits")
            editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
            try expect(model.journal.cursor == 1, "down arrow advances selection")
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try expect(waitUntil { model.locatedID == day.items[1].id }, "Return navigates to exact match")
            model.returnToJournal()
            try expect(waitUntil { !model.journal.scanning && model.journal.cursor == 1 && model.journal.query == "上线" },
                       "return restores the selected hit, page=\(String(describing: model.journalPage)) query=\(model.journal.query) cursor=\(model.journal.cursor) results=\(model.journal.results.count)")
        }
    ]
}
#endif
