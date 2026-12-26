#if LOCAL_NOTE_DIRECT_TESTS
import AppKit
import Carbon.HIToolbox
import Foundation
import SwiftUI
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class TestSecretStore: SecretStoring {
    var values: [String: String] = [:]
    var failure: Error?

    func read(account: String) throws -> String? {
        if let failure = failure { throw failure }
        return values[account]
    }

    func save(_ value: String, account: String) throws {
        if let failure = failure { throw failure }
        values[account] = value
    }

    func delete(account: String) throws {
        if let failure = failure { throw failure }
        values.removeValue(forKey: account)
    }
}

final class DelayedTransport: HTTPTransporting {
    typealias Completion = (Result<(Data, HTTPURLResponse), Error>) -> Void
    var requests: [URLRequest] = []
    private var completions: [Completion] = []

    func send(_ request: URLRequest, completion: @escaping Completion) {
        requests.append(request)
        completions.append(completion)
    }

    func succeedNext(markdown: String, truncated: Bool = false) throws {
        guard !completions.isEmpty else { throw TestFailure.message("no delayed request is waiting") }
        let request = requests[requests.count - completions.count]
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        let data = try JSONSerialization.data(withJSONObject: [
            "object": "page_markdown",
            "id": "12345678-90ab-cdef-1234-567890abcdef",
            "markdown": markdown,
            "truncated": truncated,
            "unknown_block_ids": []
        ])
        let completion = completions.removeFirst()
        completion(.success((data, response)))
    }
}

private struct IntentionalStoreError: Error {}

private final class FailingDayStore: DayStoring {
    func load(dateKey: String) throws -> DayDocument { DayDocument(dateKey: dateKey) }
    func save(_ document: DayDocument) throws { throw IntentionalStoreError() }
}

private struct AppFixture {
    let root: URL
    let dayStore: FileDayStore
    let snapshotStore: SyncSnapshotStore
    let secrets: TestSecretStore
    let defaults: UserDefaults
    let model: AppModel
}

private func appFixture(
    transport: HTTPTransporting = StubTransport(),
    pageID: String = "",
    token: String = "",
    enabled: Bool = true
) throws -> AppFixture {
    let root = try temporaryDirectory()
    let dayStore = FileDayStore(rootURL: root.appendingPathComponent("days", isDirectory: true))
    let snapshotStore = SyncSnapshotStore(rootURL: root.appendingPathComponent("sync", isDirectory: true))
    let secrets = TestSecretStore()
    if !token.isEmpty { secrets.values[AppModel.tokenAccount] = token }
    let suiteName = "dev.sealdot.LocalNote.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    if !pageID.isEmpty { defaults.set(pageID, forKey: AppModel.pageIDDefaultsKey) }
    if enabled, let normalized = NotionPageID.normalize(pageID) {
        defaults.set(normalized, forKey: AppModel.enabledPageKey)
    }
    let model = AppModel(
        dayStore: dayStore,
        snapshotStore: snapshotStore,
        secretStore: secrets,
        notionClient: NotionClient(transport: transport, baseURL: URL(string: "https://example.test")!),
        defaults: defaults,
        monitorsNetwork: false
    )
    return AppFixture(
        root: root,
        dayStore: dayStore,
        snapshotStore: snapshotStore,
        secrets: secrets,
        defaults: defaults,
        model: model
    )
}

@discardableResult
private func waitUntil(
    timeout: TimeInterval = 2,
    condition: () -> Bool
) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    return condition()
}

private func allTextFields(in view: NSView) -> [NSTextField] {
    let current = (view as? NSTextField).map { [$0] } ?? []
    return current + view.subviews.flatMap(allTextFields)
}

private func sendKey(
    keyCode: UInt16,
    characters: String,
    modifiers: NSEvent.ModifierFlags = [],
    to editor: NSTextView,
    window: NSWindow
) throws {
    let event = try NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: keyCode
    ).unwrap("keyboard event should be created")
    editor.interpretKeyEvents([event])
}

private func pasteboardSnapshot(_ pasteboard: NSPasteboard) -> [NSPasteboardItem] {
    (pasteboard.pasteboardItems ?? []).map { source in
        let copy = NSPasteboardItem()
        for type in source.types {
            if let data = source.data(forType: type) { copy.setData(data, forType: type) }
        }
        return copy
    }
}

private func restorePasteboard(_ items: [NSPasteboardItem], to pasteboard: NSPasteboard) {
    pasteboard.clearContents()
    if !items.isEmpty { pasteboard.writeObjects(items) }
}

private func colorSignature(_ color: NSColor) -> String {
    let resolved = color.usingColorSpace(.sRGB) ?? color
    return String(
        format: "%.4f-%.4f-%.4f-%.4f",
        resolved.redComponent,
        resolved.greenComponent,
        resolved.blueComponent,
        resolved.alphaComponent
    )
}

func appTests() -> [TestCase] {
    [
        TestCase("menu bar app registers standard editing shortcuts") {
            let mainMenu = ApplicationMenu.make()
            let editMenu = try mainMenu.items.compactMap(\.submenu)
                .first(where: { $0.title == "编辑" })
                .unwrap("edit menu should exist")
            func action(for key: String) -> Selector? {
                editMenu.items.first(where: { $0.keyEquivalent.lowercased() == key })?.action
            }
            try expect(
                action(for: "v") == #selector(OutlineCommandRouter.pasteLocalNote(_:)),
                "Command-V must route through outline-aware paste handling"
            )
            try expect(action(for: "a") == #selector(NSText.selectAll(_:)), "Command-A must route to the text responder")
            try expect(action(for: "x") == #selector(NSText.cut(_:)), "Command-X must route to the text responder")
            try expect(
                action(for: "c") == #selector(OutlineCommandRouter.copyLocalNote(_:)),
                "Command-C must route through outline-aware copy handling"
            )
            let copyItem = try editMenu.items.first(where: { $0.keyEquivalent.lowercased() == "c" })
                .unwrap("copy menu item should exist")
            try expect(copyItem.target === OutlineCommandRouter.shared, "copy should use the outline command router")
            let pasteItem = try editMenu.items.first(where: { $0.keyEquivalent.lowercased() == "v" })
                .unwrap("paste menu item should exist")
            try expect(pasteItem.target === OutlineCommandRouter.shared, "paste should use the outline command router")
            let undoItem = try editMenu.items.first(where: { $0.title == "撤销" })
                .unwrap("undo menu item should exist")
            try expect(
                undoItem.action == #selector(OutlineCommandRouter.undoLocalNote(_:)),
                "Command-Z must route to model-backed outline history"
            )
            try expect(undoItem.target === OutlineCommandRouter.shared, "undo should use the outline command router")
            let redoItem = try editMenu.items.first(where: { $0.title == "重做" })
                .unwrap("redo menu item should exist")
            try expect(
                redoItem.action == #selector(OutlineCommandRouter.redoLocalNote(_:)),
                "Command-Shift-Z must route to model-backed outline history"
            )
            try expect(
                redoItem.keyEquivalentModifierMask == [.command, .shift],
                "redo shortcut should use Command-Shift"
            )
            let strikeItem = try editMenu.items
                .first(where: { $0.title == "切换划线" })
                .unwrap("strikethrough menu item should exist")
            try expect(
                strikeItem.action == #selector(OutlineCommandRouter.toggleLocalNoteStrikethrough(_:)),
                "Command-Shift-S must route to the outline responder"
            )
            try expect(strikeItem.keyEquivalent == "s", "strikethrough shortcut should use S")
            try expect(
                strikeItem.keyEquivalentModifierMask == [.command, .shift],
                "strikethrough shortcut should use Command-Shift"
            )
        },
        TestCase("cross-row text selection preserves partial endpoints") {
            let first = OutlineItem(text: "first")
            let second = OutlineItem(text: "second")
            let third = OutlineItem(text: "third")
            let items = [first, second, third]
            let forward = OutlineTextSelection(
                anchor: OutlineTextPosition(itemID: first.id, utf16Offset: 2),
                extent: OutlineTextPosition(itemID: third.id, utf16Offset: 3)
            )
            try expect(forward.text(in: items) == "rst\nsecond\nthi", "forward drag should keep partial endpoints")
            try expect(
                forward.range(for: first, in: items) == NSRange(location: 2, length: 3),
                "the first row should select from the mouse anchor"
            )
            try expect(
                forward.range(for: second, in: items) == NSRange(location: 0, length: 6),
                "intermediate rows should be fully selected"
            )
            try expect(
                forward.range(for: third, in: items) == NSRange(location: 0, length: 3),
                "the last row should select through the mouse extent"
            )

            let reverse = OutlineTextSelection(
                anchor: OutlineTextPosition(itemID: third.id, utf16Offset: 3),
                extent: OutlineTextPosition(itemID: first.id, utf16Offset: 2)
            )
            try expect(reverse.text(in: items) == forward.text(in: items), "reverse drag should copy document order")
        },
        TestCase("mouse drag across outline fields copies and deletes only the selected rows", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let pasteboard = NSPasteboard.general
            let pasteboardItems = pasteboardSnapshot(pasteboard)
            defer { restorePasteboard(pasteboardItems, to: pasteboard) }
            let beforeID = try fixture.model.addItem().unwrap("unselected preceding row should be added")
            fixture.model.updateText(id: beforeID, text: "untouched before")
            let firstID = try fixture.model.addItem().unwrap("first row should be added")
            fixture.model.updateText(id: firstID, text: "first")
            let secondID = try fixture.model.addPeer(after: firstID).unwrap("second row should be added")
            fixture.model.updateText(id: secondID, text: "second")
            fixture.model.changeKind(id: secondID, kind: .numbered)
            fixture.model.indent(id: secondID)
            let thirdID = try fixture.model.addPeer(after: secondID).unwrap("third row should be added")
            fixture.model.updateText(id: thirdID, text: "third")
            fixture.model.changeKind(id: thirdID, kind: .checkbox)
            fixture.model.outdent(id: thirdID)
            let afterID = try fixture.model.addItem().unwrap("unselected following row should be added")
            fixture.model.updateText(id: afterID, text: "untouched after")
            let originalItems = fixture.model.document.items

            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            defer { window.close() }
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()
            let fields = allTextFields(in: controller.view)
            let firstField = try fields.first(where: { $0.identifier?.rawValue == firstID.uuidString })
                .unwrap("first field should be rendered")
            let thirdField = try fields.first(where: { $0.identifier?.rawValue == thirdID.uuidString })
                .unwrap("third field should be rendered")
            let firstRect = firstField.convert(firstField.bounds, to: nil)
            let thirdRect = thirdField.convert(thirdField.bounds, to: nil)
            let start = NSPoint(x: firstRect.minX + 1, y: firstRect.midY)
            let end = NSPoint(x: thirdRect.maxX - 1, y: thirdRect.midY)
            func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
                try NSEvent.mouseEvent(
                    with: type,
                    location: point,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: type == .leftMouseUp ? 0 : 1
                ).unwrap("mouse event should be created")
            }
            let mouseDown = try mouseEvent(.leftMouseDown, at: start)
            let mouseDrag = try mouseEvent(.leftMouseDragged, at: end)
            let mouseUp = try mouseEvent(.leftMouseUp, at: end)
            NSApplication.shared.postEvent(mouseDrag, atStart: false)
            NSApplication.shared.postEvent(mouseUp, atStart: false)
            firstField.mouseDown(with: mouseDown)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))

            let menu = ApplicationMenu.make()
            NSApplication.shared.mainMenu = menu
            let copyItem = try menu.items.compactMap(\.submenu)
                .flatMap(\.items)
                .first(where: { $0.title == "复制" })
                .unwrap("copy menu item should exist")
            pasteboard.clearContents()
            try expect(
                NSApplication.shared.sendAction(copyItem.action!, to: copyItem.target, from: copyItem),
                "copy should reach the cross-row mouse selection"
            )
            let copiedText = pasteboard.string(forType: .string)
            try expect(
                copiedText == "first\nsecond\nthird",
                "mouse-selected rows should copy as newline-delimited text; copied \(String(describing: copiedText))"
            )
            let copiedItems = try OutlineClipboard.read(from: pasteboard)
                .unwrap("cross-row copy should include structured outline data")
            try expect(
                copiedItems.map(\.kind) == [.checkbox, .numbered, .checkbox]
                    && copiedItems.map(\.depth) == [0, 1, 0],
                "cross-row copy should retain row kinds and hierarchy"
            )
            let editor = try (firstField.currentEditor() as? NSTextView).unwrap("drag anchor editor should be active")
            try sendKey(keyCode: 51, characters: "\u{7f}", to: editor, window: window)
            let untouched = originalItems.filter { $0.id == beforeID || $0.id == afterID }
            try expect(
                waitUntil { fixture.model.document.items == untouched },
                "Delete must remove all mouse-selected rows and preserve both unselected neighbors"
            )
            try expect(fixture.model.undo(), "the cross-row deletion should be undoable")
            try expect(fixture.model.document.items == originalItems, "one undo must restore text, IDs, and hierarchy")
            window.close()
        },
        TestCase("partial mouse selection deletion updates the live editor before further typing", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let firstID = try fixture.model.addItem().unwrap("first row should be added")
            fixture.model.updateText(id: firstID, text: "first")
            let middleID = try fixture.model.addItem().unwrap("middle row should be added")
            fixture.model.updateText(id: middleID, text: "middle")
            let lastID = try fixture.model.addItem().unwrap("last row should be added")
            fixture.model.updateText(id: lastID, text: "third")
            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            defer { window.close() }
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()
            let fields = allTextFields(in: controller.view)
            let firstField = try fields.first(where: { $0.identifier?.rawValue == firstID.uuidString })
                .unwrap("first field should render")
            let lastField = try fields.first(where: { $0.identifier?.rawValue == lastID.uuidString })
                .unwrap("last field should render")
            func point(in field: NSTextField, at offset: Int) throws -> NSPoint {
                try expect(window.makeFirstResponder(field), "endpoint field should accept focus")
                let editor = try (field.currentEditor() as? NSTextView).unwrap("endpoint editor should be active")
                let rect = editor.firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
                return window.convertPoint(fromScreen: NSPoint(x: rect.minX, y: rect.midY))
            }
            let end = try point(in: lastField, at: 3)
            let start = try point(in: firstField, at: 2)
            func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
                try NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
                    .unwrap("mouse event should be created")
            }
            NSApplication.shared.postEvent(try event(.leftMouseDragged, at: end), atStart: false)
            NSApplication.shared.postEvent(try event(.leftMouseUp, at: end), atStart: false)
            firstField.mouseDown(with: try event(.leftMouseDown, at: start))
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            let editor = try (firstField.currentEditor() as? NSTextView).unwrap("drag editor should remain active")
            try sendKey(keyCode: 51, characters: "\u{7f}", to: editor, window: window)
            try expect(waitUntil { fixture.model.document.items.map(\.text) == ["fi", "rd"] }, "partial endpoints should be retained")
            try expect(waitUntil { firstField.currentEditor() === editor && editor.string == "fi" }, "the active editor must show the remaining prefix")
            try expect(editor.selectedRange() == NSRange(location: 2, length: 0), "the caret should stay at the deletion boundary")
            editor.insertText("!", replacementRange: editor.selectedRange())
            try expect(waitUntil { fixture.model.document.items.map(\.text) == ["fi!", "rd"] }, "further typing must not resurrect deleted text")
        },
        TestCase("Shift-Down selection supports forward Delete and one Command-Z restores it", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let beforeID = try fixture.model.addItem().unwrap("preceding row should be added")
            fixture.model.updateText(id: beforeID, text: "keep before")
            let firstID = try fixture.model.addItem().unwrap("first selected row should be added")
            fixture.model.updateText(id: firstID, text: "delete first")
            let secondID = try fixture.model.addItem().unwrap("second selected row should be added")
            fixture.model.updateText(id: secondID, text: "delete second")
            let afterID = try fixture.model.addItem().unwrap("following row should be added")
            fixture.model.updateText(id: afterID, text: "keep after")
            let original = fixture.model.document.items
            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            defer { window.close() }
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()
            let fields = allTextFields(in: controller.view)
            let firstField = try fields.first(where: { $0.identifier?.rawValue == firstID.uuidString })
                .unwrap("first selected field should render")
            let secondField = try fields.first(where: { $0.identifier?.rawValue == secondID.uuidString })
                .unwrap("second selected field should render")
            let afterField = try fields.first(where: { $0.identifier?.rawValue == afterID.uuidString })
                .unwrap("following field should render")
            try expect(window.makeFirstResponder(firstField), "first selected field should accept focus")
            let firstEditor = try (firstField.currentEditor() as? NSTextView).unwrap("first editor should be active")
            try sendKey(keyCode: 125, characters: "\u{f701}", modifiers: [.shift], to: firstEditor, window: window)
            try expect(waitUntil { secondField.currentEditor() != nil }, "selection endpoint should receive focus")
            let secondEditor = try (secondField.currentEditor() as? NSTextView).unwrap("second editor should be active")
            try sendKey(keyCode: 117, characters: "\u{f728}", to: secondEditor, window: window)
            let untouched = original.filter { $0.id == beforeID || $0.id == afterID }
            try expect(waitUntil { fixture.model.document.items == untouched }, "forward Delete should remove selected rows only")
            try expect(waitUntil { afterField.currentEditor() != nil }, "deletion should leave an editable surviving row focused")
            let menu = ApplicationMenu.make()
            NSApplication.shared.mainMenu = menu
            let undoItem = try menu.items.compactMap(\.submenu).flatMap(\.items)
                .first(where: { $0.title == "撤销" }).unwrap("undo menu item should exist")
            try expect(
                NSApplication.shared.sendAction(undoItem.action!, to: undoItem.target, from: undoItem),
                "Command-Z action should reach the surviving editor"
            )
            try expect(waitUntil { fixture.model.document.items == original }, "one undo must restore the whole selection")
        },
        TestCase("Command-V reaches a real SwiftUI outline field", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let pasteboard = NSPasteboard.general
            let pasteboardItems = pasteboardSnapshot(pasteboard)
            defer { restorePasteboard(pasteboardItems, to: pasteboard) }
            fixture.model.addItem()
            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()
            let field = try allTextFields(in: controller.view)
                .first(where: { $0.placeholderString == "待办事项" })
                .unwrap("outline text field should be rendered")
            try expect(window.makeFirstResponder(field), "outline field should accept first responder")
            field.selectText(nil)
            try expect(window.firstResponder is NSTextView, "outline field editor should become first responder")

            pasteboard.clearContents()
            pasteboard.setString("快捷键粘贴", forType: .string)
            let menu = ApplicationMenu.make()
            NSApplication.shared.mainMenu = menu
            let pasteItem = try menu.items.compactMap(\.submenu)
                .flatMap(\.items)
                .first(where: { $0.keyEquivalent == "v" })
                .unwrap("paste menu item should exist")
            try expect(
                NSApplication.shared.sendAction(pasteItem.action!, to: pasteItem.target, from: pasteItem),
                "paste action should reach the field editor"
            )
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            let editorValue = (window.firstResponder as? NSTextView)?.string ?? "<no editor>"
            let modelValue = fixture.model.document.items.first?.text ?? "<missing>"
            try expect(
                modelValue == "快捷键粘贴",
                "paste should update the AppModel binding (editor='\(editorValue)', field='\(field.stringValue)', model='\(modelValue)')"
            )
            window.close()
        },
        TestCase("single-line paste ignores trailing line endings and keeps the caret after the text", needsWindow: true) {
            let pasteboard = NSPasteboard.general
            let pasteboardItems = pasteboardSnapshot(pasteboard)
            defer { restorePasteboard(pasteboardItems, to: pasteboard) }
            let text = "验收01 准备周会"
            for ending in ["", "\n", "\r\n"] {
                let fixture = try appFixture()
                defer { try? FileManager.default.removeItem(at: fixture.root) }
                let targetID = try fixture.model.addItem().unwrap("target row should be added")
                let controller = NSHostingController(rootView: ContentView(model: fixture.model))
                let window = NSWindow(contentViewController: controller)
                defer { window.close() }
                window.setContentSize(NSSize(width: 440, height: 560))
                window.makeKeyAndOrderFront(nil)
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                controller.view.layoutSubtreeIfNeeded()
                let field = try allTextFields(in: controller.view)
                    .first(where: { $0.identifier?.rawValue == targetID.uuidString })
                    .unwrap("target field should be rendered")
                try expect(window.makeFirstResponder(field), "target field should accept focus")
                field.selectText(nil)
                let editor = try (field.currentEditor() as? NSTextView).unwrap("field editor should be active")
                pasteboard.clearContents()
                pasteboard.setString(text + ending, forType: .string)
                let menu = ApplicationMenu.make()
                NSApplication.shared.mainMenu = menu
                let pasteItem = try menu.items.compactMap(\.submenu)
                    .flatMap(\.items)
                    .first(where: { $0.keyEquivalent == "v" })
                    .unwrap("paste menu item should exist")
                try expect(
                    NSApplication.shared.sendAction(pasteItem.action!, to: pasteItem.target, from: pasteItem),
                    "paste action should reach the field editor"
                )
                try expect(
                    waitUntil { fixture.model.document.items.first?.text == text },
                    "pasting a task must not store a trailing line ending (ending=\(ending.debugDescription))"
                )
                try expect(fixture.model.document.items.count == 1, "paste must not create an extra task")
                try expect(field.currentEditor() === editor, "paste must preserve editing focus")
                try expect(editor.string == text, "the editor must match the stored text")
                try expect(
                    editor.selectedRange() == NSRange(location: text.utf16.count, length: 0),
                    "the caret must stay immediately after the pasted text"
                )
            }
        },
        TestCase("structured paste preserves outline styles and hierarchy", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let pasteboard = NSPasteboard.general
            let pasteboardItems = pasteboardSnapshot(pasteboard)
            defer { restorePasteboard(pasteboardItems, to: pasteboard) }
            let targetID = try fixture.model.addItem().unwrap("target row should be added")
            let sourceItems = [
                OutlineItem(depth: 0, kind: .checkbox, text: "项目", checked: false),
                OutlineItem(depth: 1, kind: .numbered, text: "梳理模块"),
                OutlineItem(depth: 2, kind: .text, text: "已完成的说明", manualStrikethrough: true),
                OutlineItem(depth: 0, kind: .checkbox, text: "已完成", checked: true)
            ]
            try expect(
                OutlineClipboard.write(
                    items: sourceItems,
                    plainText: sourceItems.map(\.text).joined(separator: "\n"),
                    to: pasteboard
                ),
                "structured clipboard payload should be written"
            )

            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()
            let field = try allTextFields(in: controller.view)
                .first(where: { $0.identifier?.rawValue == targetID.uuidString })
                .unwrap("target field should be rendered")
            try expect(window.makeFirstResponder(field), "target field should accept focus")
            field.selectText(nil)

            let menu = ApplicationMenu.make()
            NSApplication.shared.mainMenu = menu
            let pasteItem = try menu.items.compactMap(\.submenu)
                .flatMap(\.items)
                .first(where: { $0.keyEquivalent == "v" })
                .unwrap("paste menu item should exist")
            try expect(
                NSApplication.shared.sendAction(pasteItem.action!, to: pasteItem.target, from: pasteItem),
                "structured paste should reach the outline field"
            )
            try expect(
                waitUntil { fixture.model.document.items.count == sourceItems.count },
                "all copied rows should be inserted"
            )
            try expect(
                fixture.model.document.items.map(\.kind) == sourceItems.map(\.kind),
                "row kinds should survive paste"
            )
            try expect(
                fixture.model.document.items.map(\.depth) == sourceItems.map(\.depth),
                "outline hierarchy should survive paste"
            )
            try expect(
                fixture.model.document.items.map(\.checked) == sourceItems.map(\.checked),
                "checkbox completion should survive paste"
            )
            try expect(
                fixture.model.document.items.map(\.manualStrikethrough) == sourceItems.map(\.manualStrikethrough),
                "manual strikethrough should survive paste"
            )
            try expect(
                Set(fixture.model.document.items.map(\.id)).isDisjoint(with: Set(sourceItems.map(\.id))),
                "pasted rows should receive new identities"
            )
            window.close()
        },
        TestCase("Command-Shift-S toggles the focused outline row", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.model.addItem()
            let id = try fixture.model.document.items.first.map(\.id).unwrap("outline row should exist")
            fixture.model.updateText(id: id, text: "toggle strike")
            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()

            let field = try allTextFields(in: controller.view)
                .first(where: { $0.stringValue == "toggle strike" })
                .unwrap("outline text field should be rendered")
            try expect(
                field.allowsEditingTextAttributes,
                "outline fields must preserve strikethrough attributes while the caret is active"
            )
            try expect(window.makeFirstResponder(field), "outline field should accept first responder")
            try expect(window.firstResponder is NSTextView, "outline field editor should become first responder")
            try expect(field.currentEditor() === window.firstResponder, "outline field should own the active field editor")
            try expect(
                field.responds(to: #selector(OutlineCommandRouter.toggleLocalNoteStrikethrough(_:))),
                "outline field should expose the strikethrough responder action"
            )

            let menu = ApplicationMenu.make()
            NSApplication.shared.mainMenu = menu
            let strikeItem = try menu.items.compactMap(\.submenu)
                .flatMap(\.items)
                .first(where: { $0.title == "切换划线" })
                .unwrap("strikethrough menu item should exist")
            try expect(
                NSApplication.shared.sendAction(strikeItem.action!, to: strikeItem.target, from: strikeItem),
                "strikethrough action should reach the focused outline field"
            )
            try expect(
                waitUntil { fixture.model.document.items.first?.manualStrikethrough == true },
                "the focused row should become struck"
            )
            try expect(
                NSApplication.shared.sendAction(strikeItem.action!, to: strikeItem.target, from: strikeItem),
                "strikethrough action should remain available after toggling"
            )
            try expect(
                waitUntil { fixture.model.document.items.first?.manualStrikethrough == false },
                "pressing the shortcut again should remove strikethrough"
            )
            window.close()
        },
        TestCase("dark appearance keeps active outline typing visible", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let itemID = try fixture.model.addItem().unwrap("outline row should be added")
            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.appearance = NSAppearance(named: .darkAqua)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()

            let field = try allTextFields(in: controller.view)
                .first(where: { $0.identifier?.rawValue == itemID.uuidString })
                .unwrap("outline field should be rendered")
            try expect(window.makeFirstResponder(field), "outline field should accept focus")
            let editor = try (field.currentEditor() as? NSTextView).unwrap("field editor should be active")
            let typingColor = editor.typingAttributes[.foregroundColor] as? NSColor
            try expect(
                typingColor?.isEqual(NSColor.labelColor) == true,
                "dark-mode typing should use the system label color"
            )

            editor.insertText("夜间输入", replacementRange: editor.selectedRange())
            let insertedColor = editor.textStorage?.attribute(
                .foregroundColor,
                at: 0,
                effectiveRange: nil
            ) as? NSColor
            try expect(
                insertedColor?.isEqual(NSColor.labelColor) == true,
                "new dark-mode text should retain the system label color"
            )
            window.close()
        },
        TestCase("Shift-Down selects consecutive rows for one strikethrough action", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let pasteboard = NSPasteboard.general
            let pasteboardItems = pasteboardSnapshot(pasteboard)
            defer { restorePasteboard(pasteboardItems, to: pasteboard) }
            let firstID = try fixture.model.addItem().unwrap("first row should be added")
            fixture.model.updateText(id: firstID, text: "first")
            let secondID = try fixture.model.addPeer(after: firstID).unwrap("second row should be added")
            fixture.model.updateText(id: secondID, text: "second")
            let thirdID = try fixture.model.addPeer(after: secondID).unwrap("third row should be added")
            fixture.model.updateText(id: thirdID, text: "third")

            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()

            let fields = allTextFields(in: controller.view)
            let firstField = try fields
                .first(where: { $0.identifier?.rawValue == firstID.uuidString })
                .unwrap("first field should be rendered")
            let secondField = try fields
                .first(where: { $0.identifier?.rawValue == secondID.uuidString })
                .unwrap("second field should be rendered")
            try expect(window.makeFirstResponder(firstField), "first field should accept focus")
            let firstEditor = try (firstField.currentEditor() as? NSTextView)
                .unwrap("first editor should be active")

            try sendKey(
                keyCode: 125,
                characters: "\u{f701}",
                modifiers: [.shift],
                to: firstEditor,
                window: window
            )
            try expect(
                waitUntil { secondField.currentEditor() != nil },
                "Shift-Down should extend the row selection and focus its endpoint"
            )
            try expect(firstField.currentEditor() == nil, "only the focused field should expose the shared editor")

            let menu = ApplicationMenu.make()
            NSApplication.shared.mainMenu = menu
            let copyItem = try menu.items.compactMap(\.submenu)
                .flatMap(\.items)
                .first(where: { $0.title == "复制" })
                .unwrap("copy menu item should exist")
            pasteboard.clearContents()
            try expect(
                NSApplication.shared.sendAction(copyItem.action!, to: copyItem.target, from: copyItem),
                "copy should reach the multi-row selection endpoint"
            )
            try expect(
                pasteboard.string(forType: .string) == "first\nsecond",
                "copy should preserve selected row boundaries as newlines"
            )
            let strikeItem = try menu.items.compactMap(\.submenu)
                .flatMap(\.items)
                .first(where: { $0.title == "切换划线" })
                .unwrap("strikethrough menu item should exist")
            try expect(
                NSApplication.shared.sendAction(strikeItem.action!, to: strikeItem.target, from: strikeItem),
                "strikethrough action should reach the multi-row selection endpoint"
            )
            try expect(
                waitUntil {
                    fixture.model.document.items.map(\.manualStrikethrough) == [true, true, false]
                },
                "one action should strike every selected row and no unselected row"
            )
            try expect(
                waitUntil {
                    controller.view.layoutSubtreeIfNeeded()
                    guard firstField.attributedStringValue.length > 0 else { return false }
                    return firstField.attributedStringValue.attribute(
                        .strikethroughStyle,
                        at: 0,
                        effectiveRange: nil
                    ) != nil
                },
                "the inactive selected row should render its strikethrough"
            )
            try expect(
                waitUntil {
                    controller.view.layoutSubtreeIfNeeded()
                    guard let storage = (secondField.currentEditor() as? NSTextView)?.textStorage,
                          storage.length > 0 else { return false }
                    return storage.attribute(
                        NSAttributedString.Key.strikethroughStyle,
                        at: 0,
                        effectiveRange: nil
                    ) != nil
                },
                "the focused selected row should render its strikethrough"
            )
            try expect(
                NSApplication.shared.sendAction(strikeItem.action!, to: strikeItem.target, from: strikeItem),
                "the selected rows should remain available for a second action"
            )
            try expect(
                waitUntil {
                    fixture.model.document.items.map(\.manualStrikethrough) == [false, false, false]
                },
                "a second action should remove strikethrough from the whole selection"
            )
            window.close()
        },
        TestCase("long outline text wraps and grows without overlapping the next row", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let longID = try fixture.model.addItem().unwrap("long row should be added")
            fixture.model.updateText(
                id: longID,
                text: "在阅读小组的活动结束后，整理本月的读书笔记并附上 reading_list.md 中的参考资料，还要检查这段较长文字能否在清单中完整换行展示"
            )
            let nextID = try fixture.model.addPeer(after: longID).unwrap("next row should be added")
            fixture.model.updateText(id: nextID, text: "其他事项")

            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()

            let fields = allTextFields(in: controller.view)
            let longField = try fields
                .first(where: { $0.identifier?.rawValue == longID.uuidString })
                .unwrap("long field should be rendered")
            let nextField = try fields
                .first(where: { $0.identifier?.rawValue == nextID.uuidString })
                .unwrap("next field should be rendered")
            let longRect = longField.convert(longField.bounds, to: controller.view)
            let nextRect = nextField.convert(nextField.bounds, to: controller.view)

            try expect(!longField.usesSingleLineMode, "outline fields must allow automatic wrapping")
            try expect(longField.maximumNumberOfLines == 0, "outline fields must not truncate wrapped lines")
            try expect(
                longRect.height > nextRect.height * 1.5,
                "a wrapped item should grow beyond a one-line item (long=\(longRect.height), short=\(nextRect.height))"
            )
            try expect(
                longRect.maxY <= nextRect.minY + 1 || nextRect.maxY <= longRect.minY + 1,
                "a wrapped item must not overlap the following row (long=\(longRect), next=\(nextRect))"
            )
            try expect(window.makeFirstResponder(longField), "long field should remain editable")
            let editor = try (longField.currentEditor() as? NSTextView).unwrap("long field editor should be active")
            try expect(!editor.isHorizontallyResizable, "the active field editor must wrap instead of scrolling sideways")
            try expect(
                editor.textContainer?.widthTracksTextView == true,
                "the active field editor must wrap at the visible row width"
            )
            let initialHeight = longField.bounds.height
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            editor.insertText(
                "；继续补充一段足够长的输入内容，验证编辑过程中高度可以实时增长，而且不会让光标离开当前事项",
                replacementRange: editor.selectedRange()
            )
            try expect(
                waitUntil {
                    controller.view.layoutSubtreeIfNeeded()
                    return longField.bounds.height > initialHeight + 5
                        && fixture.model.document.items.first?.text == editor.string
                },
                "typing past the current line count should grow the active row and update the model"
            )
            try expect(longField.currentEditor() === editor, "growing a row must preserve the active editor")
            let grownRect = longField.convert(longField.bounds, to: controller.view)
            let movedNextRect = nextField.convert(nextField.bounds, to: controller.view)
            try expect(
                grownRect.maxY <= movedNextRect.minY + 1 || movedNextRect.maxY <= grownRect.minY + 1,
                "a row that grows while editing must keep the following row outside its bounds"
            )
            window.close()
        },
        TestCase("Up and Down move focus between outline rows", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let firstID = try fixture.model.addItem().unwrap("first row should be added")
            fixture.model.updateText(id: firstID, text: "1234")
            let secondID = try fixture.model.addPeer(after: firstID).unwrap("second row should be added")
            fixture.model.updateText(id: secondID, text: "xy")
            let thirdID = try fixture.model.addPeer(after: secondID).unwrap("third row should be added")

            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()
            let fields = allTextFields(in: controller.view)
            let firstField = try fields
                .first(where: { $0.identifier?.rawValue == firstID.uuidString })
                .unwrap("first field should be rendered")
            let secondField = try fields
                .first(where: { $0.identifier?.rawValue == secondID.uuidString })
                .unwrap("second field should be rendered")
            let thirdField = try fields
                .first(where: { $0.identifier?.rawValue == thirdID.uuidString })
                .unwrap("third field should be rendered")

            try expect(window.makeFirstResponder(firstField), "first field should accept focus")
            let firstEditor = try (window.firstResponder as? NSTextView).unwrap("first editor should be active")
            firstEditor.setSelectedRange(NSRange(location: 3, length: 0))
            try sendKey(keyCode: 125, characters: "\u{f701}", to: firstEditor, window: window)
            try expect(waitUntil { secondField.currentEditor() != nil }, "Down should focus the next row")
            let secondEditor = try (secondField.currentEditor() as? NSTextView).unwrap("second editor should be active")
            try expect(secondEditor.selectedRange().location == 2, "Down should preserve and clamp the caret column")

            try sendKey(keyCode: 125, characters: "\u{f701}", to: secondEditor, window: window)
            try expect(waitUntil { thirdField.currentEditor() != nil }, "Down should focus an empty next row")
            let thirdEditor = try (thirdField.currentEditor() as? NSTextView).unwrap("third editor should be active")
            try expect(thirdEditor.selectedRange().location == 0, "an empty row should place the caret at its start")

            try sendKey(keyCode: 126, characters: "\u{f700}", to: thirdEditor, window: window)
            try expect(waitUntil { secondField.currentEditor() != nil }, "Up should focus the previous row")
            try expect(
                fixture.model.document.items.map(\.text) == ["1234", "xy", ""],
                "vertical navigation must not change row content"
            )
            window.close()
        },
        TestCase("save and sync status updates preserve marked text input", needsWindow: true) {
            let transport = DelayedTransport()
            let fixture = try appFixture(
                transport: transport,
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_test"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.model.addItem()
            let id = try fixture.model.document.items.first.map(\.id).unwrap("outline row should exist")
            fixture.model.updateText(id: id, text: "安排")
            fixture.model.flushSave()
            let key = fixture.model.dateKey
            try fixture.snapshotStore.save(SyncSnapshot(dateKey: key, baseMarkdown: "- [ ] 安排", pageID: fixture.model.notionPageID, fileID: fixture.model.document.fileID))
            fixture.model.syncNow()
            try expect(transport.requests.count == 1, "sync should be in flight before editing starts")
            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()

            let field = try allTextFields(in: controller.view)
                .first(where: { $0.stringValue == "安排" })
                .unwrap("outline text field should be rendered")
            try expect(window.makeFirstResponder(field), "outline field should accept first responder")
            let editor = try (window.firstResponder as? NSTextView).unwrap("field editor should become first responder")
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            editor.setMarkedText(
                "xia'wu",
                selectedRange: NSRange(location: 6, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
            let composingText = editor.string
            let composingRange = editor.markedRange()
            try expect(editor.hasMarkedText(), "fixture should contain an active input-method composition")
            try expect(
                fixture.model.document.items.first?.text == "安排",
                "marked text should not be persisted before the input method commits it"
            )

            fixture.model.toggleCompletion(id: id)
            try transport.succeedNext(markdown: "\(DateKey.compact(key))\n\t- [ ] 安排\n<empty-block/>")
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            controller.view.layoutSubtreeIfNeeded()
            try expect(window.firstResponder === editor, "sync status changes must not move keyboard focus")
            try expect(editor.hasMarkedText(), "sync status changes must preserve marked text")
            try expect(editor.string == composingText, "sync status changes must not rewrite the active editor")
            try expect(editor.markedRange() == composingRange, "sync status changes must preserve the composition range")
            window.close()
        },
        TestCase("Backspace clears text before removing an empty outline row", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.model.addItem()
            let id = try fixture.model.document.items.first.map(\.id).unwrap("outline row should exist")
            fixture.model.updateText(id: id, text: "x")
            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()

            let field = try allTextFields(in: controller.view)
                .first(where: { $0.placeholderString == "待办事项" })
                .unwrap("outline text field should be rendered")
            try expect(window.makeFirstResponder(field), "outline field should accept first responder")
            let editor = try (window.firstResponder as? NSTextView).unwrap("field editor should become first responder")
            try sendKey(keyCode: 51, characters: "\u{7f}", to: editor, window: window)
            try expect(
                waitUntil { fixture.model.document.items.count == 1 && fixture.model.document.items[0].text.isEmpty },
                "the first Backspace should clear the final character without deleting the row"
            )
            try sendKey(keyCode: 51, characters: "\u{7f}", to: editor, window: window)
            try expect(waitUntil { fixture.model.document.items.isEmpty }, "the next Backspace on the empty row should delete it")
            window.close()
        },
        TestCase("Backspace on an empty row focuses the previous row", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let firstID = try fixture.model.addItem().unwrap("first row should be added")
            fixture.model.updateText(id: firstID, text: "previous")
            let secondID = try fixture.model.addPeer(after: firstID).unwrap("second row should be added")
            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()
            let fields = allTextFields(in: controller.view)
            let firstField = try fields
                .first(where: { $0.identifier?.rawValue == firstID.uuidString })
                .unwrap("first field should be rendered")
            let secondField = try fields
                .first(where: { $0.identifier?.rawValue == secondID.uuidString })
                .unwrap("second field should be rendered")
            try expect(window.makeFirstResponder(secondField), "empty second field should accept focus")
            let editor = try (window.firstResponder as? NSTextView).unwrap("second editor should be active")

            try sendKey(keyCode: 51, characters: "\u{7f}", to: editor, window: window)
            try expect(waitUntil { fixture.model.document.items.count == 1 }, "Backspace should remove the empty row")
            try expect(waitUntil { firstField.currentEditor() != nil }, "Backspace should focus the previous row")
            let previousEditor = try (firstField.currentEditor() as? NSTextView).unwrap("previous editor should be active")
            try expect(previousEditor.selectedRange().location == "previous".utf16.count, "caret should move to the previous row end")
            window.close()
        },
        TestCase("Tab and Return follow outline-editor conventions", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.model.addItem()
            let firstID = try fixture.model.document.items.first.map(\.id).unwrap("first row should exist")
            fixture.model.updateText(id: firstID, text: "first")
            fixture.model.addPeer(after: firstID)
            let secondID = try fixture.model.document.items.last.map(\.id).unwrap("second row should exist")
            fixture.model.updateText(id: secondID, text: "second")
            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()
            let secondField = try allTextFields(in: controller.view)
                .first(where: { $0.stringValue == "second" })
                .unwrap("second outline field should be rendered")
            try expect(window.makeFirstResponder(secondField), "second field should accept first responder")
            let editor = try (window.firstResponder as? NSTextView).unwrap("second field editor should become first responder")

            try sendKey(keyCode: 48, characters: "\t", to: editor, window: window)
            try expect(waitUntil { fixture.model.document.items.last?.depth == 1 }, "Tab should indent the current row")
            try sendKey(keyCode: 48, characters: "\u{19}", modifiers: [.shift], to: editor, window: window)
            try expect(waitUntil { fixture.model.document.items.last?.depth == 0 }, "Shift-Tab should outdent the current row")
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            try sendKey(keyCode: 36, characters: "\r", to: editor, window: window)
            try expect(waitUntil { fixture.model.document.items.count == 3 }, "Return should add a peer row")
            let insertedID = try fixture.model.document.items.last.map(\.id).unwrap("inserted peer should exist")
            try expect(
                waitUntil {
                    allTextFields(in: controller.view)
                        .first(where: { $0.identifier?.rawValue == insertedID.uuidString })?
                        .currentEditor() != nil
                },
                "Return should focus the inserted peer row"
            )
            window.close()
        },
        TestCase("adding an incomplete child reopens and unstrikes its completed parent", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let parentID = try fixture.model.addItem().unwrap("parent row should be added")
            fixture.model.updateText(id: parentID, text: "其他事项")
            let childID = try fixture.model.addPeer(after: parentID).unwrap("child row should be added")
            fixture.model.indent(id: childID)
            fixture.model.updateText(id: childID, text: "已完成子任务")
            fixture.model.toggleStrike(id: childID)
            try expect(
                fixture.model.document.items.first?.checked == true,
                "a parent whose children are all complete should start checked"
            )

            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()
            let fields = allTextFields(in: controller.view)
            let parentField = try fields
                .first(where: { $0.identifier?.rawValue == parentID.uuidString })
                .unwrap("parent field should be rendered")
            let childField = try fields
                .first(where: { $0.identifier?.rawValue == childID.uuidString })
                .unwrap("child field should be rendered")
            try expect(window.makeFirstResponder(childField), "completed child should accept focus")
            let editor = try (childField.currentEditor() as? NSTextView)
                .unwrap("completed child editor should be active")
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))

            try sendKey(keyCode: 36, characters: "\r", to: editor, window: window)
            try expect(
                waitUntil {
                    guard fixture.model.document.items.count == 3 else { return false }
                    let parent = fixture.model.document.items[0]
                    let newChild = fixture.model.document.items[2]
                    return !parent.checked
                        && !parent.isStruck
                        && newChild.depth == 1
                        && newChild.kind == .numbered
                        && !newChild.isStruck
                },
                "Return should immediately reopen the parent when it adds an incomplete child"
            )
            try expect(
                waitUntil {
                    controller.view.layoutSubtreeIfNeeded()
                    guard parentField.attributedStringValue.length > 0 else { return false }
                    return parentField.attributedStringValue.attribute(
                        .strikethroughStyle,
                        at: 0,
                        effectiveRange: nil
                    ) == nil
                },
                "the reopened parent should render without strikethrough"
            )
            window.close()
        },
        TestCase("Return at the caret splits a parent before its descendants", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let parentID = try fixture.model.addItem().unwrap("parent row should be added")
            fixture.model.updateText(id: parentID, text: "准备周会")
            let childID = try fixture.model.addPeer(after: parentID).unwrap("child candidate should be added")
            fixture.model.indent(id: childID)
            fixture.model.updateText(id: childID, text: "核对议程")
            let nextID = try fixture.model.addPeer(after: parentID).unwrap("next parent should be added")
            fixture.model.updateText(id: nextID, text: "整理笔记")

            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()
            let parentField = try allTextFields(in: controller.view)
                .first(where: { $0.identifier?.rawValue == parentID.uuidString })
                .unwrap("parent field should be rendered")
            try expect(window.makeFirstResponder(parentField), "parent field should accept focus")
            let editor = try (parentField.currentEditor() as? NSTextView).unwrap("parent editor should be active")
            editor.setSelectedRange(NSRange(location: 0, length: 0))

            try sendKey(keyCode: 36, characters: "\r", to: editor, window: window)
            try expect(
                waitUntil {
                    fixture.model.document.items.map(\.text) == ["", "准备周会", "核对议程", "整理笔记"]
                },
                "Return at line start should split where the caret is instead of skipping the child subtree"
            )
            try expect(
                fixture.model.document.items.map(\.depth) == [0, 0, 1, 0],
                "the existing child should remain under the moved parent text"
            )
            let splitID = fixture.model.document.items[1].id
            try expect(
                waitUntil {
                    controller.view.layoutSubtreeIfNeeded()
                    return allTextFields(in: controller.view)
                        .first(where: { $0.identifier?.rawValue == splitID.uuidString })?
                        .currentEditor() != nil
                },
                "the right-hand row should receive focus at the split point"
            )

            let menu = ApplicationMenu.make()
            NSApplication.shared.mainMenu = menu
            let undoItem = try menu.items.compactMap(\.submenu)
                .flatMap(\.items)
                .first(where: { $0.title == "撤销" })
                .unwrap("undo item should exist")
            try expect(
                NSApplication.shared.sendAction(undoItem.action!, to: undoItem.target, from: undoItem),
                "Command-Z action should reach model history"
            )
            try expect(
                waitUntil { fixture.model.document.items.map(\.text) == ["准备周会", "核对议程", "整理笔记"] },
                "undo should restore the parent and remove the caret split"
            )
            let redoItem = try menu.items.compactMap(\.submenu)
                .flatMap(\.items)
                .first(where: { $0.title == "重做" })
                .unwrap("redo item should exist")
            try expect(
                NSApplication.shared.sendAction(redoItem.action!, to: redoItem.target, from: redoItem),
                "Command-Shift-Z action should reach model history"
            )
            try expect(
                waitUntil { fixture.model.document.items.map(\.text) == ["", "准备周会", "核对议程", "整理笔记"] },
                "redo should reapply the caret split"
            )
            window.close()
        },
        TestCase("number shortcut creates a continuing numbered structure", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let firstID = try fixture.model.addItem().unwrap("first row should be added")
            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()
            let firstField = try allTextFields(in: controller.view)
                .first(where: { $0.identifier?.rawValue == firstID.uuidString })
                .unwrap("first outline field should be rendered")
            try expect(window.makeFirstResponder(firstField), "first field should accept focus")
            let firstEditor = try (window.firstResponder as? NSTextView).unwrap("first editor should be active")

            try sendKey(keyCode: 18, characters: "1", to: firstEditor, window: window)
            try sendKey(keyCode: 47, characters: ".", to: firstEditor, window: window)
            try sendKey(keyCode: 49, characters: " ", to: firstEditor, window: window)
            try expect(
                waitUntil {
                    fixture.model.document.items.first?.kind == .numbered
                        && fixture.model.document.items.first?.text.isEmpty == true
                        && firstEditor.string.isEmpty
                },
                "typing 1. and space should convert the live row without leaving marker text"
            )
            try expect(firstField.currentEditor() === firstEditor, "shortcut conversion should preserve keyboard focus")

            try sendKey(keyCode: 0, characters: "first", to: firstEditor, window: window)
            try expect(waitUntil { fixture.model.document.items.first?.text == "first" }, "numbered row text should persist")
            try sendKey(keyCode: 36, characters: "\r", to: firstEditor, window: window)
            try expect(waitUntil { fixture.model.document.items.count == 2 }, "Return should add the next numbered row")
            let secondID = try fixture.model.document.items.last.map(\.id).unwrap("second numbered row should exist")
            try expect(fixture.model.document.items.last?.kind == .numbered, "the peer should preserve numbered style")
            try expect(fixture.model.displayPrefix(for: fixture.model.document.items[0]) == "1.", "the first row should display 1.")
            try expect(fixture.model.displayPrefix(for: fixture.model.document.items[1]) == "2.", "the peer should display 2.")
            try expect(
                waitUntil {
                    controller.view.layoutSubtreeIfNeeded()
                    return allTextFields(in: controller.view)
                        .contains(where: { $0.identifier?.rawValue == secondID.uuidString && $0.currentEditor() != nil })
                },
                "Return should focus the second numbered row"
            )
            let resolvedSecondField = try allTextFields(in: controller.view)
                .first(where: { $0.identifier?.rawValue == secondID.uuidString })
                .unwrap("second outline field should be rendered")
            let secondEditor = try (resolvedSecondField.currentEditor() as? NSTextView).unwrap("second editor should be active")

            try sendKey(keyCode: 51, characters: "\u{7f}", to: secondEditor, window: window)
            try expect(
                waitUntil {
                    fixture.model.document.items.count == 2
                        && fixture.model.document.items.last?.kind == .checkbox
                },
                "Backspace on an empty numbered row should return it to a normal to-do instead of deleting it"
            )
            try expect(resolvedSecondField.currentEditor() != nil, "returning to a to-do should preserve focus")

            let thirdID = try fixture.model.addPeer(after: secondID).unwrap("third row should be added")
            fixture.model.changeKind(id: thirdID, kind: .numbered)
            let third = try fixture.model.document.items.first(where: { $0.id == thirdID }).unwrap("third row should exist")
            try expect(fixture.model.displayPrefix(for: third) == "1.", "a numbered sequence should restart after a checkbox peer")
            window.close()
        },
        TestCase("Tab and Backspace create the reference checkbox-number hierarchy", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let parentID = try fixture.model.addItem().unwrap("parent to-do should be added")
            fixture.model.updateText(id: parentID, text: "阅读计划")
            let firstChildID = try fixture.model.addPeer(after: parentID).unwrap("empty peer should be added")
            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()

            let firstChildField = try allTextFields(in: controller.view)
                .first(where: { $0.identifier?.rawValue == firstChildID.uuidString })
                .unwrap("empty peer field should be rendered")
            try expect(window.makeFirstResponder(firstChildField), "empty peer should accept focus")
            let firstChildEditor = try (window.firstResponder as? NSTextView).unwrap("empty peer editor should be active")
            try sendKey(keyCode: 48, characters: "\t", to: firstChildEditor, window: window)
            try expect(
                waitUntil {
                    fixture.model.document.items[1].depth == 1
                        && fixture.model.document.items[1].kind == .numbered
                        && fixture.model.displayPrefix(for: fixture.model.document.items[1]) == "1."
                },
                "Tab on a new empty checkbox should create the first numbered child"
            )
            try expect(firstChildField.currentEditor() === firstChildEditor, "automatic numbering should preserve focus")

            try sendKey(keyCode: 0, characters: "first child", to: firstChildEditor, window: window)
            try expect(waitUntil { fixture.model.document.items[1].text == "first child" }, "first child text should persist")
            try sendKey(keyCode: 36, characters: "\r", to: firstChildEditor, window: window)
            try expect(waitUntil { fixture.model.document.items.count == 3 }, "Return should create the second numeric child")
            let alphaID = try fixture.model.document.items.last.map(\.id).unwrap("nested candidate should exist")
            try expect(
                waitUntil {
                    controller.view.layoutSubtreeIfNeeded()
                    return allTextFields(in: controller.view)
                        .contains(where: { $0.identifier?.rawValue == alphaID.uuidString && $0.currentEditor() != nil })
                },
                "new numeric child should receive focus"
            )
            let alphaField = try allTextFields(in: controller.view)
                .first(where: { $0.identifier?.rawValue == alphaID.uuidString })
                .unwrap("nested candidate field should render")
            let alphaEditor = try (alphaField.currentEditor() as? NSTextView).unwrap("nested candidate editor should be active")
            try sendKey(keyCode: 48, characters: "\t", to: alphaEditor, window: window)
            try expect(
                waitUntil {
                    fixture.model.document.items[2].depth == 2
                        && fixture.model.displayPrefix(for: fixture.model.document.items[2]) == "a."
                },
                "a second indent should use the alphabetic child marker from the reference"
            )

            try sendKey(keyCode: 0, characters: "alpha child", to: alphaEditor, window: window)
            try expect(waitUntil { fixture.model.document.items[2].text == "alpha child" }, "alphabetic child text should persist")
            try sendKey(keyCode: 36, characters: "\r", to: alphaEditor, window: window)
            try expect(waitUntil { fixture.model.document.items.count == 4 }, "Return should continue the alphabetic list")
            let secondNumericID = try fixture.model.document.items.last.map(\.id).unwrap("second numeric candidate should exist")
            try expect(
                waitUntil {
                    controller.view.layoutSubtreeIfNeeded()
                    return allTextFields(in: controller.view)
                        .contains(where: { $0.identifier?.rawValue == secondNumericID.uuidString && $0.currentEditor() != nil })
                },
                "continued alphabetic child should receive focus"
            )
            let secondNumericField = try allTextFields(in: controller.view)
                .first(where: { $0.identifier?.rawValue == secondNumericID.uuidString })
                .unwrap("second numeric candidate field should render")
            let secondNumericEditor = try (secondNumericField.currentEditor() as? NSTextView).unwrap("continued child editor should be active")
            try sendKey(keyCode: 48, characters: "\u{19}", modifiers: [.shift], to: secondNumericEditor, window: window)
            try expect(
                waitUntil {
                    fixture.model.document.items[3].depth == 1
                        && fixture.model.displayPrefix(for: fixture.model.document.items[3]) == "2."
                },
                "Shift-Tab should return from alphabetic children to the next numeric item"
            )

            try sendKey(keyCode: 0, characters: "second child", to: secondNumericEditor, window: window)
            try expect(waitUntil { fixture.model.document.items[3].text == "second child" }, "second numeric child text should persist")
            try sendKey(keyCode: 36, characters: "\r", to: secondNumericEditor, window: window)
            try expect(waitUntil { fixture.model.document.items.count == 5 }, "Return should create an empty third numeric item")
            let nextParentID = try fixture.model.document.items.last.map(\.id).unwrap("next parent candidate should exist")
            try expect(
                waitUntil {
                    controller.view.layoutSubtreeIfNeeded()
                    return allTextFields(in: controller.view)
                        .contains(where: { $0.identifier?.rawValue == nextParentID.uuidString && $0.currentEditor() != nil })
                },
                "empty third numeric item should receive focus"
            )
            let nextParentField = try allTextFields(in: controller.view)
                .first(where: { $0.identifier?.rawValue == nextParentID.uuidString })
                .unwrap("next parent candidate field should render")
            let nextParentEditor = try (nextParentField.currentEditor() as? NSTextView).unwrap("next parent candidate editor should be active")
            try sendKey(keyCode: 51, characters: "\u{7f}", to: nextParentEditor, window: window)
            try expect(
                waitUntil {
                    fixture.model.document.items.count == 5
                        && fixture.model.document.items[4].depth == 0
                        && fixture.model.document.items[4].kind == .checkbox
                },
                "Backspace should turn an empty numbered child into the next top-level checkbox"
            )
            try expect(nextParentField.currentEditor() != nil, "returning to the next parent should preserve focus")
            window.close()
        },
        TestCase("Backspace on an empty alphabetic row continues the parent numbered list", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let parentID = try fixture.model.addItem().unwrap("parent to-do should be added")
            fixture.model.updateText(id: parentID, text: "其他事项")

            let firstNumberID = try fixture.model.addPeer(after: parentID).unwrap("first numbered row should be added")
            fixture.model.indent(id: firstNumberID)
            fixture.model.updateText(id: firstNumberID, text: "部门周会")

            let firstAlphaID = try fixture.model.addPeer(after: firstNumberID).unwrap("first alphabetic row should be added")
            fixture.model.indent(id: firstAlphaID)
            fixture.model.updateText(id: firstAlphaID, text: "更新周报内容")

            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()

            let firstAlphaField = try allTextFields(in: controller.view)
                .first(where: { $0.identifier?.rawValue == firstAlphaID.uuidString })
                .unwrap("first alphabetic field should be rendered")
            try expect(window.makeFirstResponder(firstAlphaField), "first alphabetic field should accept focus")
            let editor = try (window.firstResponder as? NSTextView).unwrap("first alphabetic editor should be active")
            try sendKey(keyCode: 36, characters: "\r", to: editor, window: window)

            try expect(
                waitUntil {
                    fixture.model.document.items.count == 4
                        && fixture.model.document.items[3].depth == 2
                        && fixture.model.document.items[3].kind == .numbered
                        && fixture.model.displayPrefix(for: fixture.model.document.items[3]) == "b."
                },
                "Return on non-empty a. should create an empty b."
            )
            let emptyAlphaID = fixture.model.document.items[3].id
            try expect(
                waitUntil {
                    controller.view.layoutSubtreeIfNeeded()
                    return allTextFields(in: controller.view)
                        .first(where: { $0.identifier?.rawValue == emptyAlphaID.uuidString })?
                        .currentEditor() != nil
                },
                "the empty b. row should receive keyboard focus"
            )

            let emptyAlphaField = try allTextFields(in: controller.view)
                .first(where: { $0.identifier?.rawValue == emptyAlphaID.uuidString })
                .unwrap("empty alphabetic field should be rendered")
            let emptyAlphaEditor = try (emptyAlphaField.currentEditor() as? NSTextView)
                .unwrap("empty alphabetic editor should be active")
            try sendKey(keyCode: 51, characters: "\u{7f}", to: emptyAlphaEditor, window: window)

            try expect(
                waitUntil {
                    fixture.model.document.items.count == 4
                        && fixture.model.document.items[3].id == emptyAlphaID
                        && fixture.model.document.items[3].depth == 1
                        && fixture.model.document.items[3].kind == .numbered
                        && fixture.model.displayPrefix(for: fixture.model.document.items[3]) == "2."
                },
                "Backspace on empty b. should reuse the row as parent-level 2."
            )
            try expect(
                waitUntil {
                    controller.view.layoutSubtreeIfNeeded()
                    return allTextFields(in: controller.view)
                        .first(where: { $0.identifier?.rawValue == emptyAlphaID.uuidString })?
                        .currentEditor() != nil
                },
                "the converted 2. row should keep keyboard focus"
            )
            window.close()
        },
        TestCase("paste reaches both real Notion settings fields", needsWindow: true) {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let pasteboard = NSPasteboard.general
            let pasteboardItems = pasteboardSnapshot(pasteboard)
            defer { restorePasteboard(pasteboardItems, to: pasteboard) }
            let controller = NSHostingController(
                rootView: ContentView(model: fixture.model, initiallyShowingSettings: true, initialSettingsPane: .notion)
            )
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()
            let fields = allTextFields(in: controller.view)
            let pageField = try fields.first(where: { $0.placeholderString == "Notion 页面 ID" })
                .unwrap("page ID field should be rendered")
            let tokenField = try fields.first(where: { $0.placeholderString == "ntn_…" })
                .unwrap("token field should be rendered")
            let menu = ApplicationMenu.make()
            let pasteItem = try menu.items.compactMap(\.submenu)
                .flatMap(\.items)
                .first(where: { $0.keyEquivalent == "v" })
                .unwrap("paste menu item should exist")

            try expect(window.makeFirstResponder(pageField), "page field should accept first responder")
            pageField.selectText(nil)
            pasteboard.clearContents()
            pasteboard.setString("https://notion.so/1234567890abcdef1234567890abcdef", forType: .string)
            try expect(
                NSApplication.shared.sendAction(pasteItem.action!, to: pasteItem.target, from: pasteItem),
                "paste should reach the page field"
            )
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            try expect(fixture.model.notionPageID.contains("1234567890abcdef"), "page URL should update its binding")

            try expect(window.makeFirstResponder(tokenField), "token field should accept first responder")
            tokenField.selectText(nil)
            pasteboard.clearContents()
            pasteboard.setString("ntn_settings_test", forType: .string)
            try expect(
                NSApplication.shared.sendAction(pasteItem.action!, to: pasteItem.target, from: pasteItem),
                "paste should reach the secure token field"
            )
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            try expect(fixture.model.notionToken == "ntn_settings_test", "token paste should update its binding")
            window.close()
        },
        TestCase("appearance preferences persist immediately and reset together") {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let itemID = try fixture.model.addItem().unwrap("appearance fixture row should exist")
            fixture.model.updateText(id: itemID, text: "appearance must not edit content")
            fixture.model.notionPageID = "notion-value-stays-local"
            let originalDocument = fixture.model.document

            fixture.model.setAppearanceMode(.dark)
            fixture.model.setTheme(.midnight)
            fixture.model.setAccent(.teal)

            try expect(
                AppearancePreferences(defaults: fixture.defaults)
                    == AppearancePreferences(mode: .dark, theme: .midnight, accent: .teal),
                "appearance changes should persist without a save button"
            )
            try expect(fixture.model.document == originalDocument, "appearance changes must not mutate note content")
            try expect(fixture.model.notionPageID == "notion-value-stays-local", "appearance changes must not touch Notion settings")

            fixture.model.resetAppearance()
            try expect(fixture.model.appearance == .standard, "reset should update the live appearance")
            try expect(AppearancePreferences(defaults: fixture.defaults) == .standard, "reset should persist every default")
        },
        TestCase("unknown stored appearance values recover to safe defaults") {
            let suiteName = "dev.sealdot.LocalNote.appearance.invalid.\(UUID().uuidString)"
            let defaults = try UserDefaults(suiteName: suiteName).unwrap("appearance defaults suite should exist")
            defer { defaults.removePersistentDomain(forName: suiteName) }
            defaults.set("future-mode", forKey: AppearancePreferences.modeDefaultsKey)
            defaults.set("removed-theme", forKey: AppearancePreferences.themeDefaultsKey)
            defaults.set("missing-accent", forKey: AppearancePreferences.accentDefaultsKey)
            try expect(
                AppearancePreferences(defaults: defaults) == .standard,
                "unknown persisted values should never block launch"
            )
        },
        TestCase("appearance modes and paired themes resolve deterministically") {
            try expect(
                AppearanceMode.system.resolvedColorScheme(systemColorScheme: .dark) == .dark,
                "follow-system should use the environment scheme"
            )
            try expect(
                AppearanceMode.light.resolvedColorScheme(systemColorScheme: .dark) == .light,
                "forced light should ignore a dark environment"
            )
            try expect(
                AppearanceMode.dark.resolvedColorScheme(systemColorScheme: .light) == .dark,
                "forced dark should ignore a light environment"
            )

            for themeID in ThemeID.allCases {
                let light = LocalNoteTheme.resolve(
                    preferences: AppearancePreferences(mode: .light, theme: themeID),
                    systemColorScheme: .dark
                )
                let dark = LocalNoteTheme.resolve(
                    preferences: AppearancePreferences(mode: .dark, theme: themeID),
                    systemColorScheme: .light
                )
                try expect(light.colorScheme == .light && dark.colorScheme == .dark, "each theme should provide paired modes")
                try expect(
                    colorSignature(light.backgroundNSColor) != colorSignature(dark.backgroundNSColor),
                    "paired theme backgrounds should be visually distinct"
                )
            }
        },
        TestCase("every accent produces distinct calendar levels with readable high intensity text") {
            for themeID in ThemeID.allCases {
                for accentID in AccentID.allCases {
                    for mode in [AppearanceMode.light, .dark] {
                        let theme = LocalNoteTheme.resolve(
                            preferences: AppearancePreferences(mode: mode, theme: themeID, accent: accentID),
                            systemColorScheme: .light
                        )
                        try expect(theme.activityNSColors.count == 6, "calendar themes should always expose six levels")
                        try expect(
                            Set(theme.activityNSColors.map(colorSignature)).count == 6,
                            "calendar completion levels should remain visually distinct"
                        )
                        for level in 4...5 {
                            let ratio = LocalNoteTheme.contrastRatio(
                                theme.activityTextNSColor(level: level),
                                theme.activityNSColors[level]
                            )
                            try expect(ratio >= 4.5, "high-intensity day text should meet the readable contrast target")
                        }
                    }
                }
            }
        },
        TestCase("AppModel undo and redo restore text edits") {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let id = try fixture.model.addItem().unwrap("row should be added")
            fixture.model.updateText(id: id, text: "第一版")
            fixture.model.updateText(id: id, text: "第二版")
            try expect(fixture.model.canUndo, "text editing should create undo history")
            try expect(fixture.model.undo(), "undo should succeed")
            try expect(fixture.model.document.items.first?.text == "第一版", "undo should restore the previous text")
            try expect(fixture.model.canRedo, "undo should create redo history")
            try expect(fixture.model.redo(), "redo should succeed")
            try expect(fixture.model.document.items.first?.text == "第二版", "redo should restore the newer text")
        },
        TestCase("AppModel edits persist across date navigation") {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let originalDate = fixture.model.dateKey
            fixture.model.addItem()
            let id = try fixture.model.document.items.first.map(\.id).unwrap("new row should exist")
            fixture.model.updateText(id: id, text: "离线记录")
            fixture.model.toggleCompletion(id: id)
            fixture.model.flushSave()
            fixture.model.navigate(days: -1)
            try expect(fixture.model.document.items.isEmpty, "another day should load independently")
            fixture.model.navigate(days: 1)
            try expect(fixture.model.dateKey == originalDate, "navigation should return to the original day")
            try expect(fixture.model.document.items.first?.text == "离线记录", "text should survive reload")
            try expect(fixture.model.document.items.first?.checked == true, "completion should survive reload")
        },
        TestCase("calendar summaries combine historical files with the live selected day") {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let currentKey = fixture.model.dateKey
            let historicalKey = try DateKey.adding(days: -2, to: currentKey).unwrap("historical date should exist")
            let history = DayDocument(dateKey: historicalKey, items: [
                OutlineItem(kind: .checkbox, text: "finished", checked: true),
                OutlineItem(kind: .checkbox, text: "open")
            ])
            try fixture.dayStore.save(history)

            let liveID = try fixture.model.addItem().unwrap("live row should be created")
            fixture.model.updateText(id: liveID, text: "not saved yet")
            let summaries = fixture.model.activitySummaries(for: [historicalKey, currentKey])

            try expect(summaries[historicalKey]?.completedTodos == 1, "history should load from its daily file")
            try expect(summaries[historicalKey]?.totalTodos == 2, "history should include open and completed to-dos")
            try expect(summaries[currentKey]?.totalTodos == 1, "the selected day should reflect unsaved in-memory edits")

            fixture.model.navigate(to: historicalKey)
            try expect(fixture.model.dateKey == historicalKey, "calendar selection should navigate directly to its date")
            try expect(fixture.model.document.items.map(\.text) == ["finished", "open"], "calendar selection should load the target day's outline")
        },
        TestCase("first launch respects background, login and service events") {
            try expect(LaunchPresentation.isInteractive(event: nil, arguments: []), "a direct launch is interactive")
            try expect(!LaunchPresentation.isInteractive(event: nil, arguments: ["--background"]), "background runs stay hidden")
            for source in [keyAELaunchedAsLogInItem, keyAELaunchedAsServiceItem] {
                let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass),
                                                   eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil,
                                                   returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
                event.setParam(NSAppleEventDescriptor(enumCode: OSType(source)), forKeyword: AEKeyword(keyAEPropData))
                try expect(!LaunchPresentation.isInteractive(event: event, arguments: []), "system starts should stay quiet")
            }
            let f = try appFixture()
            defer { try? FileManager.default.removeItem(at: f.root) }
            try expect(f.model.needsIntroduction, "new users should see the introduction")
            f.model.markPopoverSeen()
            let reopened = AppModel(dayStore: f.dayStore, snapshotStore: f.snapshotStore, secretStore: f.secrets,
                                    notionClient: NotionClient(transport: StubTransport()), defaults: f.defaults, monitorsNetwork: false)
            try expect(!reopened.needsIntroduction, "show the introduction only on the first opening")
        },
        TestCase("same-day review sticks and a new day opens today without interrupting typing") {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let model = fixture.model
            let base = DateKey.date(from: "2026-08-19")!
            let next = DateKey.date(from: "2026-08-20")!
            model.prepareForOpen(now: base)
            model.navigate(days: -2)
            model.prepareForOpen(now: base)
            try expect(model.dateKey == "2026-08-17" && !model.isToday, "reopening must keep the reviewed date")
            try expect(!model.emptyTitle.contains("今天") && model.addTitle.contains("补记"), "identify the historical date")
            let id = try model.addItem().unwrap("historical row")
            model.beginEditing(id: id)
            model.updateText(id: id, text: "in progress")
            model.prepareForOpen(now: next)
            try expect(model.dateKey == "2026-08-17", "never switch during editing")
            model.endEditingSession()
            model.prepareForOpen(now: next)
            try expect(model.dateKey == "2026-08-20" && model.heading.contains("今天"), "open the new day")
            let persisted = try fixture.dayStore.load(dateKey: "2026-08-17")
            try expect(persisted.items.first?.text == "in progress", "save the old draft to its selected date")
            model.navigate(days: 1)
            try expect(model.emptyTitle.contains("安排"), "future date must be explicit")
            model.navigateToToday()
            try expect(model.dateKey == "2026-08-20", "return today respects the injected clock")
        },
        TestCase("local status and export follow the selected day alone") {
            let f = try appFixture()
            defer { try? FileManager.default.removeItem(at: f.root) }
            let model = f.model
            try expect(model.statusLabel == "本机模式" && model.dayMarkdown == nil, "a fresh day has no saved claim")
            let id = try model.addItem().unwrap("parent")
            model.updateText(id: id, text: "work")
            let child = try model.addPeer(after: id).unwrap("child")
            model.indent(id: child)
            model.updateText(id: child, text: "step")
            model.toggleCompletion(id: id)
            try expect(model.statusLabel == "正在保存…", "do not claim success before persistence")
            try expect(waitUntil { model.statusLabel == "已保存在本机" }, "show the completed save")
            model.syncNow()
            try expect(model.statusLabel == "已保存在本机", "an unconfigured sync must not reset local status")
            let body = try model.dayMarkdown.unwrap("current-day Markdown")
            try expect(body.contains("- [x]") && body.contains("\t1. step"), "preserve nesting and completion")
            let day = try DayExport(model).unwrap("exportable day")
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            try expect(day.copy(to: board) && board.string(forType: .string) == body, "copy the selected day as plain Markdown")
            let url = f.root.appendingPathComponent("day.md")
            try day.write(to: url)
            let onDisk = try String(contentsOf: url, encoding: .utf8)
            try expect(onDisk == body && day.dateKey == model.dateKey, "file and pasteboard must agree")
            try expect(model.dataDirectory.standardizedFileURL == f.root.standardizedFileURL, "reveal the actual data root")
            model.navigate(days: -1)
            try expect(model.dayMarkdown == nil && model.statusLabel == "本机模式", "no export of another day's data")
            model.navigateToToday()
            try expect(model.dayMarkdown == body && model.statusLabel == "已保存在本机", "export after reload stays identical")
        },
        TestCase("a missing remote section cannot silently clear the saved local day") {
            let transport = StubTransport()
            let page = "12345678-90ab-cdef-1234-567890abcdef"
            let f = try appFixture(transport: transport, pageID: page, token: "test")
            defer { try? FileManager.default.removeItem(at: f.root) }
            let key = f.model.dateKey
            let id = try f.model.addItem().unwrap("synced row")
            f.model.updateText(id: id, text: "original")
            f.model.flushSave()
            let before = f.model.document
            let file = try f.dayStore.fileURL(dateKey: key)
            let bytes = try Data(contentsOf: file)
            let body = MarkdownCodec.encode(before)
            try f.snapshotStore.save(SyncSnapshot(dateKey: key, baseMarkdown: body, pageID: page, fileID: f.model.document.fileID))
            transport.responseData = try notionResponse(markdown: "# Notes\n\nSome other section")
            f.model.syncNow()
            try expect(waitUntil { f.model.syncState == .conflict }, "require an explicit choice before clearing a day")
            let after = try Data(contentsOf: file)
            try expect(bytes == after && before == f.model.document, "keep both disk and editor intact")
            try expect(transport.requests.map(\.httpMethod) == ["GET"], "never push over a missing section automatically")
        },
        TestCase("resolving a conflict waits for the editor and backs up exactly once") {
            let transport = StubTransport()
            let f = try appFixture(transport: transport, pageID: "12345678-90ab-cdef-1234-567890abcdef", token: "test")
            defer { try? FileManager.default.removeItem(at: f.root) }
            let id = try f.model.addItem().unwrap("local row")
            f.model.beginEditing(id: id)
            f.model.updateText(id: id, text: "mine")
            transport.responseData = try notionResponse(markdown: "## \(f.model.dateKey)\n\n- [ ] theirs")
            f.model.syncNow()
            try expect(waitUntil { f.model.syncState == .conflict }, "show the conflict during editing")
            f.model.resolveConflictUsingNotion()
            try expect(f.model.syncState == .conflict && transport.requests.count == 1, "keep conflict while editing")
            let directory = f.snapshotStore.conflictDirectory
            try expect(!FileManager.default.fileExists(atPath: directory.path), "do not create a premature backup")
            f.model.endEditingSession()
            f.model.resolveConflictUsingNotion()
            try expect(waitUntil { f.model.syncState == .synced }, "apply the choice after editing ends")
            let copies = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            try expect(copies.count == 1 && f.model.document.items.first?.text == "theirs", "one backup for one actual replacement")
        },
        TestCase("newly editing a missing local day never authorizes overwriting its old remote content") {
            let transport = StubTransport()
            let page = "12345678-90ab-cdef-1234-567890abcdef"
            let f = try appFixture(transport: transport, pageID: page, token: "test")
            defer { try? FileManager.default.removeItem(at: f.root) }
            let key = DateKey.adding(days: -1, to: f.model.dateKey)!
            let original = "- [ ] previous"
            try f.snapshotStore.save(SyncSnapshot(dateKey: key, baseMarkdown: original, pageID: page))
            f.model.navigate(to: key)
            let id = try f.model.addItem().unwrap("new entry before the first fetch")
            f.model.updateText(id: id, text: "new entry")
            try expect(waitUntil { !f.model.needsSave }, "exercise the regular delayed save")
            transport.responseData = try notionResponse(markdown: "## \(key)\n\n\(original)")
            f.model.syncNow()
            try expect(waitUntil { f.model.syncState != .syncing }, "process the remote day")
            try expect(transport.requests.map(\.httpMethod) == ["GET"], "an orphaned snapshot must not authorize a PATCH")
            try expect(f.model.syncState == .conflict && f.model.document.items.first?.text == "new entry", "require a choice")
        },
        TestCase("a recreated file stays independent across navigation and restart until reconciliation") {
            let transport = StubTransport()
            let page = "12345678-90ab-cdef-1234-567890abcdef"
            let f = try appFixture(transport: transport, pageID: page, token: "test")
            defer { try? FileManager.default.removeItem(at: f.root) }
            let key = f.model.dateKey
            transport.responseData = try notionResponse(markdown: "## \(key)\n\n- [ ] original")
            f.model.syncNow()
            try expect(waitUntil { f.model.syncState == .synced }, "create an actual file and snapshot")
            f.model.navigate(days: -1)
            try FileManager.default.removeItem(at: f.dayStore.fileURL(dateKey: key))
            f.model.navigate(to: key)
            let id = try f.model.addItem().unwrap("new offline entry")
            f.model.updateText(id: id, text: "written offline")
            f.model.navigate(days: -1)
            let restarted = AppModel(dayStore: f.dayStore, snapshotStore: f.snapshotStore, secretStore: f.secrets,
                                     notionClient: NotionClient(transport: transport), defaults: f.defaults, monitorsNetwork: false)
            restarted.syncNow()
            try expect(waitUntil { restarted.syncState != .syncing }, "finish reading the unchanged remote day")
            try expect(transport.requests.map(\.httpMethod) == ["GET", "GET"] && restarted.syncState == .conflict,
                       "the stale baseline must not become valid on restart")
            restarted.resolveConflictUsingNotion()
            try expect(waitUntil { restarted.syncState == .synced }, "reconcile with a confirmed choice")
            let backups = try FileManager.default.contentsOfDirectory(at: f.snapshotStore.conflictDirectory, includingPropertiesForKeys: nil)
            let backup = try backups.first.unwrap("backup of the recreated file")
            let copy = try String(contentsOf: backup.appendingPathComponent("local.json"), encoding: .utf8)
            try expect(copy.contains("written offline"), "preserve the fresh local entry before replacement")
            let restored = try restarted.document.items.first.unwrap("original row")
            restarted.updateText(id: restored.id, text: "intentional edit")
            restarted.syncNow()
            try expect(waitUntil { restarted.syncState == .synced } && transport.requests.last?.httpMethod == "PATCH",
                       "after reconciliation normal sync must resume")
        },
        TestCase("a missing file with a previous sync snapshot restores the remote day without PATCH") {
            let transport = StubTransport()
            let page = "12345678-90ab-cdef-1234-567890abcdef"
            let f = try appFixture(transport: transport, pageID: page, token: "test")
            defer { try? FileManager.default.removeItem(at: f.root) }
            let key = f.model.dateKey
            let markdown = "- [ ] original"
            try f.snapshotStore.save(SyncSnapshot(dateKey: key, baseMarkdown: markdown, pageID: page))
            transport.responseData = try notionResponse(markdown: "## \(key)\n\n\(markdown)")
            f.model.syncNow()
            try expect(waitUntil { f.model.syncState == .synced }, "complete the recovery")
            let restored = try f.dayStore.load(dateKey: key)
            try expect(transport.requests.map(\.httpMethod) == ["GET"], "a missing file is not a user deletion")
            try expect(restored.items.first?.text == "original", "restore the remote day into the missing file")
        },
        TestCase("deliberately saved empty day still pushes against its own unchanged target") {
            let transport = StubTransport()
            let page = "12345678-90ab-cdef-1234-567890abcdef"
            let f = try appFixture(transport: transport, pageID: page, token: "test")
            defer { try? FileManager.default.removeItem(at: f.root) }
            let key = f.model.dateKey
            let id = try f.model.addItem().unwrap("new row")
            f.model.updateText(id: id, text: "original")
            f.model.flushSave()
            let original = MarkdownCodec.encode(f.model.document)
            try f.snapshotStore.save(SyncSnapshot(dateKey: key, baseMarkdown: original, pageID: page, fileID: f.model.document.fileID))
            f.model.delete(id: id)
            f.model.navigate(days: 1)
            f.model.navigate(to: key)
            transport.responseData = try notionResponse(markdown: "## \(key)\n\n\(original)")
            f.model.syncNow()
            try expect(waitUntil { f.model.syncState == .synced }, "sync an explicitly emptied day")
            try expect(transport.requests.map(\.httpMethod) == ["GET", "PATCH"], "preserve deliberate deletions")
            try expect(f.model.document.items.isEmpty, "a deleted row must not reappear")
        },
        TestCase("unreadable historical days survive navigation, edits and sync") {
            let transport = StubTransport()
            let fixture = try appFixture(transport: transport, pageID: "1234567890abcdef1234567890abcdef", token: "test")
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let key = DateKey.adding(days: -1, to: fixture.model.dateKey)!
            let url = try fixture.dayStore.fileURL(dateKey: key)
            let original = Data("{broken".utf8)
            try FileManager.default.createDirectory(at: fixture.dayStore.rootURL, withIntermediateDirectories: true)
            try original.write(to: url)
            fixture.model.navigate(days: -1)
            fixture.model.syncNow()
            let inserted = fixture.model.addItem()
            fixture.model.navigate(days: 1)
            let kept = try Data(contentsOf: url)
            try expect(kept == original, "switching dates must preserve the exact original bytes")
            try expect(inserted == nil && transport.requests.isEmpty, "an unreadable day is read-only and offline")
        },
        TestCase("failed startup read survives termination without a save") {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let url = try fixture.dayStore.fileURL(dateKey: fixture.model.dateKey)
            try FileManager.default.createDirectory(at: fixture.dayStore.rootURL, withIntermediateDirectories: true)
            let original = Data("truncated".utf8)
            try original.write(to: url)
            let model = AppModel(dayStore: fixture.dayStore, snapshotStore: fixture.snapshotStore,
                                 secretStore: fixture.secrets, notionClient: NotionClient(transport: StubTransport()),
                                 defaults: fixture.defaults, monitorsNetwork: false)
            model.flushSave()
            let kept = try Data(contentsOf: url)
            try expect(kept == original, "termination must never replace a failed startup read")
            guard case .error = model.syncState else { throw TestFailure.message("startup error must remain visible") }
        },
        TestCase("write failure keeps the draft and prevents date changes") {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let model = AppModel(dayStore: FailingDayStore(), snapshotStore: fixture.snapshotStore,
                                 secretStore: fixture.secrets, notionClient: NotionClient(transport: StubTransport()),
                                 defaults: fixture.defaults, monitorsNetwork: false)
            let key = model.dateKey
            let id = try model.addItem().unwrap("editable")
            model.updateText(id: id, text: "draft")
            model.flushSave()
            model.syncNow()
            model.navigate(days: -1)
            try expect(model.dateKey == key && model.document.items.first?.text == "draft", "retain the unsaved document")
            try expect(model.syncState.label == "本地保存失败", "reopen must not mask a failed save")
        },
        TestCase("draft Notion settings never authorize automatic sync") {
            let transport = StubTransport()
            let fixture = try appFixture(transport: transport)
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let model = fixture.model
            model.notionPageID = "1234567890abcdef1234567890abcdef"
            model.notionToken = "draft"
            model.addItem()
            model.endEditingSession()
            model.syncNow()
            try expect(transport.requests.isEmpty, "an unsaved draft must not send even a GET")
            try expect(model.saveSettings(), "save-only settings should persist")
            model.syncNow()
            try expect(transport.requests.isEmpty, "saving credentials alone does not authorize requests")
        },
        TestCase("an invalid day can only resume editing after a successful re-read") {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let key = DateKey.adding(days: -2, to: fixture.model.dateKey)!
            let url = try fixture.dayStore.fileURL(dateKey: key)
            try FileManager.default.createDirectory(at: fixture.dayStore.rootURL, withIntermediateDirectories: true)
            try Data("broken".utf8).write(to: url)
            fixture.model.navigate(to: key)
            fixture.model.retryLocalAccess()
            try expect(fixture.model.isReadOnly, "an unsuccessful retry must keep the write lock")
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(DayDocument(dateKey: fixture.model.dateKey, items: [OutlineItem(text: "restored")])).write(to: url)
            fixture.model.retryLocalAccess()
            try expect(!fixture.model.isReadOnly && fixture.model.document.items.first?.text == "restored", "reload the repaired file")
            try expect(fixture.model.addItem() != nil, "allow editing after recovery")
            fixture.model.flushSave()
        },
        TestCase("a different date in a valid JSON file cannot redirect writes") {
            let f = try appFixture()
            defer { try? FileManager.default.removeItem(at: f.root) }
            let key = f.model.dateKey
            try f.dayStore.save(DayDocument(dateKey: key, items: [OutlineItem(text: "preserve me")]))
            let original = try f.dayStore.fileURL(dateKey: key)
            let other = try f.dayStore.fileURL(dateKey: DateKey.adding(days: -1, to: key)!)
            try FileManager.default.copyItem(at: original, to: other)
            f.model.navigate(days: -1)
            try expect(f.model.isReadOnly && f.model.addItem() == nil, "the embedded day must match the file name")
        },
        TestCase("corruption during editing blocks save and sync and retains the live draft") {
            let transport = StubTransport()
            let f = try appFixture(transport: transport, pageID: "1234567890abcdef1234567890abcdef", token: "test")
            defer { try? FileManager.default.removeItem(at: f.root) }
            let id = try f.model.addItem().unwrap("new row")
            f.model.updateText(id: id, text: "local")
            f.model.flushSave()
            let url = try f.dayStore.fileURL(dateKey: f.model.dateKey)
            let bad = Data("broken".utf8)
            try bad.write(to: url)
            f.model.updateText(id: id, text: "draft")
            f.model.syncNow()
            let bytes = try Data(contentsOf: url)
            try expect(f.model.damagedDuringEdit && f.model.canExportDay, "offer recovery and allow exporting the live draft")
            try expect(bytes == bad && f.model.saveFailed, "never replace the failed file")
            try expect(transport.requests.isEmpty && f.model.document.items.first?.text == "draft", "retain the draft locally")
        },
        TestCase("legacy credentials are inactive until explicitly enabled and can be disabled") {
            let transport = StubTransport()
            transport.responseData = try notionResponse(markdown: "")
            let f = try appFixture(transport: transport, pageID: "1234567890abcdef1234567890abcdef", token: "test", enabled: false)
            defer { try? FileManager.default.removeItem(at: f.root) }
            func restart() -> AppModel {
                AppModel(dayStore: f.dayStore, snapshotStore: f.snapshotStore, secretStore: f.secrets,
                         notionClient: NotionClient(transport: transport), defaults: f.defaults, monitorsNetwork: false)
            }
            f.model.syncNow()
            try expect(f.model.syncPaused && f.model.statusLabel.contains("已暂停"), "show that saved credentials are paused")
            try expect(!f.model.syncEnabled && transport.requests.isEmpty, "old preferences do not prove consent")
            try expect(f.model.saveSettings(enableSync: true), "explicit enable")
            let resumed = restart()
            resumed.syncNow()
            try expect(waitUntil { resumed.syncState == .synced }, "an enabled target can resume")
            resumed.disableSync()
            restart().syncNow()
            try expect(transport.requests.count == 1 && !restart().syncEnabled, "disable must survive restart")
        },
        TestCase("a draft cannot replace the active target and failure cannot mix credentials") {
            let transport = StubTransport()
            let pageID = "12345678-90ab-cdef-1234-567890abcdef"
            let f = try appFixture(transport: transport, pageID: pageID, token: "committed")
            defer { try? FileManager.default.removeItem(at: f.root) }
            f.model.notionPageID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
            f.model.notionToken = "draft"
            f.model.syncNow()
            try expect(transport.requests.isEmpty, "do not dispatch with a draft")
            f.secrets.failure = IntentionalStoreError()
            try expect(!f.model.saveSettings(enableSync: true), "a failed credential change must not enable the target")
            try expect(f.defaults.string(forKey: AppModel.pageIDDefaultsKey) == pageID, "page ID must not change before Keychain success")
            f.model.discardSettingsDraft()
            f.model.syncNow()
            try expect(transport.requests.last?.url?.path.contains(pageID) == true, "use only the committed page")
            try expect(transport.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer committed", "use only the committed secret")
        },
        TestCase("disabled sync drops the pending GET before any write") {
            let transport = DelayedTransport()
            let f = try appFixture(transport: transport, pageID: "1234567890abcdef1234567890abcdef", token: "test")
            defer { try? FileManager.default.removeItem(at: f.root) }
            let id = try f.model.addItem().unwrap("new row")
            f.model.updateText(id: id, text: "keep offline")
            f.model.syncNow()
            f.model.disableSync()
            try transport.succeedNext(markdown: "")
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            try expect(transport.requests.count == 1 && !f.model.syncEnabled, "no write after disable")
        },
        TestCase("a delayed conflict response cannot replace a newer edit") {
            let transport = DelayedTransport()
            let f = try appFixture(transport: transport, pageID: "1234567890abcdef1234567890abcdef", token: "test")
            defer { try? FileManager.default.removeItem(at: f.root) }
            let id = try f.model.addItem().unwrap("new row")
            f.model.updateText(id: id, text: "own")
            let remote = "## \(f.model.dateKey)\n\n- [ ] theirs"
            f.model.syncNow()
            try transport.succeedNext(markdown: remote)
            try expect(waitUntil { f.model.syncState == .conflict }, "enter conflict")
            f.model.resolveConflictUsingNotion()
            f.model.updateText(id: id, text: "later")
            try transport.succeedNext(markdown: remote)
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            f.model.flushSave()
            let persisted = try f.dayStore.load(dateKey: f.model.dateKey)
            try expect(persisted.items.first?.text == "later", "an old conflict response must not replace new content")
        },
        TestCase("Notion settings validate normalize and use the secret store") {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.model.notionPageID = "https://www.notion.so/Work-1234567890abcdef1234567890abcdef?pvs=4"
            fixture.model.notionToken = "  ntn_test-token  "
            try expect(fixture.model.saveSettings(), "valid settings should save")
            let expected = "12345678-90ab-cdef-1234-567890abcdef"
            try expect(fixture.model.notionPageID == expected, "page URL should normalize")
            try expect(fixture.defaults.string(forKey: AppModel.pageIDDefaultsKey) == expected, "page ID should use defaults")
            try expect(fixture.secrets.values[AppModel.tokenAccount] == "ntn_test-token", "token should be trimmed and stored as a secret")
            fixture.model.notionPageID = "not a Notion page"
            try expect(!fixture.model.saveSettings(), "invalid page IDs should be rejected before networking")
            try expect(fixture.defaults.string(forKey: AppModel.pageIDDefaultsKey) == expected, "invalid input must not overwrite valid settings")
        },
        TestCase("clearing settings removes the saved token") {
            let fixture = try appFixture(
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_existing"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.model.notionPageID = ""
            fixture.model.notionToken = ""
            try expect(fixture.model.saveSettings(), "empty settings should disable sync cleanly")
            try expect(fixture.secrets.values[AppModel.tokenAccount] == nil, "clearing token should delete the secret")
            try expect(fixture.model.syncState == .notConfigured, "cleared settings should show not configured")
        },
        TestCase("secret-store failure is surfaced without pretending to save") {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.secrets.failure = IntentionalStoreError()
            fixture.model.notionPageID = "12345678-90ab-cdef-1234-567890abcdef"
            fixture.model.notionToken = "ntn_test"
            try expect(!fixture.model.saveSettings(), "secret failure should fail settings save")
            try expect(fixture.model.syncState.label.contains("无法保存"), "secret failure should be visible")
        },
        TestCase("local save failures remain visible") {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let model = AppModel(
                dayStore: FailingDayStore(),
                snapshotStore: SyncSnapshotStore(rootURL: root.appendingPathComponent("sync")),
                secretStore: TestSecretStore(),
                notionClient: NotionClient(transport: StubTransport(), baseURL: URL(string: "https://example.test")!),
                monitorsNetwork: false
            )
            model.addItem()
            model.flushSave()
            try expect(model.syncState.label == "本地保存失败", "failed local writes must not appear successful")
        },
        TestCase("Notion local-only change pushes the selected day") {
            let transport = StubTransport()
            transport.responseData = try notionResponse(markdown: "")
            let fixture = try appFixture(
                transport: transport,
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_test"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.model.addItem()
            let id = try fixture.model.document.items.first.map(\.id).unwrap("new row should exist")
            fixture.model.updateText(id: id, text: "push me")
            fixture.model.syncNow()
            try expect(waitUntil { fixture.model.syncState == .synced }, "push should finish")
            try expect(transport.requests.map(\.httpMethod) == ["GET", "PATCH"], "push should read before replacing")
            let patch = try transport.requests.last.unwrap("PATCH should be sent")
            let body = try JSONSerialization.jsonObject(with: patch.httpBody ?? Data()) as? [String: Any]
            let replace = body?["replace_content"] as? [String: Any]
            let markdown = replace?["new_str"] as? String
            try expect(markdown?.contains("push me") == true, "replacement should contain the local row")
        },
        TestCase("Notion remote-only change pulls without writing remote") {
            let transport = StubTransport()
            let fixture = try appFixture(
                transport: transport,
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_test"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let remote = "\(DateKey.compact(fixture.model.dateKey))\n\t- [x] remote row\n<empty-block/>"
            transport.responseData = try notionResponse(markdown: remote)
            fixture.model.syncNow()
            try expect(waitUntil { fixture.model.syncState == .synced }, "pull should finish")
            try expect(transport.requests.count == 1, "pull should not PATCH Notion")
            try expect(fixture.model.document.items.first?.text == "remote row", "remote content should load locally")
            try expect(fixture.model.document.items.first?.checked == true, "remote completion should load locally")
        },
        TestCase("Notion numbering normalization does not create a false conflict") {
            let transport = StubTransport()
            let fixture = try appFixture(
                transport: transport,
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_test"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let key = DateKey.compact(fixture.model.dateKey)
            transport.responseData = try notionResponse(
                markdown: "\(key)\n\t- [ ] group\n\t\t1. first\n\t\t2. second\n<empty-block/>"
            )

            fixture.model.syncNow()
            try expect(waitUntil { fixture.model.syncState == .synced }, "initial numbered pull should finish")
            try expect(fixture.model.document.items.map(\.depth) == [0, 1, 1], "numbered pull should preserve hierarchy")

            fixture.model.syncNow()
            try expect(waitUntil { fixture.model.syncState == .synced && transport.requests.count == 2 }, "a repeated pull should remain synced")
            try expect(transport.requests.map(\.httpMethod) == ["GET", "GET"], "equivalent Notion numbering must not trigger PATCH")
        },
        TestCase("Notion bare empty numbering does not conflict with local edits") {
            let transport = StubTransport()
            let fixture = try appFixture(
                transport: transport,
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_test"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let parentID = try fixture.model.addItem().unwrap("parent should be added")
            fixture.model.updateText(id: parentID, text: "group")
            let childID = try fixture.model.addPeer(after: parentID).unwrap("empty child candidate should be added")
            fixture.model.indent(id: childID)
            fixture.model.flushSave()
            let baseMarkdown = MarkdownCodec.encode(fixture.model.document)
            try fixture.snapshotStore.save(
                SyncSnapshot(dateKey: fixture.model.dateKey, baseMarkdown: baseMarkdown, pageID: fixture.model.notionPageID, fileID: fixture.model.document.fileID)
            )

            fixture.model.updateText(id: childID, text: "local child")
            let key = DateKey.compact(fixture.model.dateKey)
            transport.responseData = try notionResponse(
                markdown: "\(key)\n\t- [ ] group\n\t\t1.\n<empty-block/>"
            )
            fixture.model.syncNow()

            try expect(waitUntil { fixture.model.syncState == .synced }, "Notion whitespace normalization should still allow the local push")
            try expect(transport.requests.map(\.httpMethod) == ["GET", "PATCH"], "equivalent empty numbering must not trigger a conflict")
            let patch = try transport.requests.last.unwrap("local edits should be pushed")
            let body = try JSONSerialization.jsonObject(with: patch.httpBody ?? Data()) as? [String: Any]
            let replacement = body?["replace_content"] as? [String: Any]
            try expect((replacement?["new_str"] as? String)?.contains("local child") == true, "the safe push should retain local edits")
        },
        TestCase("unchanged Notion day performs no remote write") {
            let transport = StubTransport()
            let fixture = try appFixture(
                transport: transport,
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_test"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.model.addItem()
            let id = try fixture.model.document.items.first.map(\.id).unwrap("row should exist")
            fixture.model.updateText(id: id, text: "same")
            fixture.model.flushSave()
            let localMarkdown = MarkdownCodec.encode(fixture.model.document)
            try fixture.snapshotStore.save(SyncSnapshot(dateKey: fixture.model.dateKey, baseMarkdown: localMarkdown, pageID: fixture.model.notionPageID, fileID: fixture.model.document.fileID))
            transport.responseData = try notionResponse(
                markdown: "## \(DateKey.compact(fixture.model.dateKey))\n\n\(localMarkdown)"
            )
            fixture.model.syncNow()
            try expect(waitUntil { fixture.model.syncState == .synced }, "no-change sync should finish")
            try expect(transport.requests.count == 1, "unchanged content should only be retrieved")
        },
        TestCase("Notion concurrent changes stop at conflict") {
            let transport = StubTransport()
            let fixture = try appFixture(
                transport: transport,
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_test"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let key = fixture.model.dateKey
            fixture.model.addItem()
            let localID = try fixture.model.document.items.first.map(\.id).unwrap("local row should exist")
            fixture.model.updateText(id: localID, text: "local")
            fixture.model.flushSave()
            try fixture.snapshotStore.save(SyncSnapshot(dateKey: key, baseMarkdown: "- [ ] base", pageID: fixture.model.notionPageID, fileID: fixture.model.document.fileID))
            transport.responseData = try notionResponse(
                markdown: "## \(DateKey.compact(key))\n\n- [ ] remote"
            )
            fixture.model.syncNow()
            try expect(waitUntil { fixture.model.syncState == .conflict }, "concurrent edits should surface a conflict")
            try expect(transport.requests.count == 1, "conflict must never PATCH remote content")
            try expect(fixture.model.document.items.first?.text == "local", "conflict must retain local content")
        },
        TestCase("a conflict can be resolved using Notion") {
            let transport = StubTransport()
            let fixture = try appFixture(
                transport: transport,
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_test"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let key = fixture.model.dateKey
            fixture.model.addItem()
            let id = try fixture.model.document.items.first.map(\.id).unwrap("local row should exist")
            fixture.model.updateText(id: id, text: "local")
            fixture.model.flushSave()
            try fixture.snapshotStore.save(SyncSnapshot(dateKey: key, baseMarkdown: "- [ ] base", pageID: fixture.model.notionPageID, fileID: fixture.model.document.fileID))
            transport.responseData = try notionResponse(
                markdown: "\(DateKey.compact(key))\n\t- [ ] remote\n<empty-block/>"
            )

            fixture.model.syncNow()
            try expect(waitUntil { fixture.model.syncState == .conflict }, "fixture should enter conflict")
            fixture.model.resolveConflictUsingNotion()
            try expect(waitUntil { fixture.model.syncState == .synced }, "Notion resolution should finish")
            try expect(fixture.model.document.items.first?.text == "remote", "Notion resolution should replace the local day")
            let backups = try FileManager.default.contentsOfDirectory(at: fixture.snapshotStore.conflictDirectory,
                                                                     includingPropertiesForKeys: nil)
            let backup = try backups.first.unwrap("a conflict backup is required")
            let local = try String(contentsOf: backup.appendingPathComponent("local.json"), encoding: .utf8)
            let remote = try String(contentsOf: backup.appendingPathComponent("notion.md"), encoding: .utf8)
            try expect(local.contains("local") && remote.contains("remote"), "both versions must be recoverable")
            try expect(transport.requests.map(\.httpMethod) == ["GET", "GET"], "Notion resolution should never PATCH remote content")
        },
        TestCase("a conflict can be resolved using local content") {
            let transport = StubTransport()
            let fixture = try appFixture(
                transport: transport,
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_test"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let key = fixture.model.dateKey
            fixture.model.addItem()
            let id = try fixture.model.document.items.first.map(\.id).unwrap("local row should exist")
            fixture.model.updateText(id: id, text: "local winner")
            fixture.model.flushSave()
            try fixture.snapshotStore.save(SyncSnapshot(dateKey: key, baseMarkdown: "- [ ] base", pageID: fixture.model.notionPageID, fileID: fixture.model.document.fileID))
            transport.responseData = try notionResponse(
                markdown: "\(DateKey.compact(key))\n\t- [ ] remote\n<empty-block/>"
            )

            fixture.model.syncNow()
            try expect(waitUntil { fixture.model.syncState == .conflict }, "fixture should enter conflict")
            fixture.model.resolveConflictUsingLocal()
            try expect(waitUntil { fixture.model.syncState == .synced }, "local resolution should finish")
            try expect(transport.requests.map(\.httpMethod) == ["GET", "GET", "PATCH"], "local resolution should re-read before one PATCH")
            let patch = try transport.requests.last.unwrap("resolution PATCH should be sent")
            let body = try JSONSerialization.jsonObject(with: patch.httpBody ?? Data()) as? [String: Any]
            let replace = body?["replace_content"] as? [String: Any]
            try expect((replace?["new_str"] as? String)?.contains("local winner") == true, "local resolution should write the selected local day")
        },
        TestCase("truncated Notion pages fail safely before replacement") {
            let transport = StubTransport()
            transport.responseData = try notionResponse(markdown: "partial", truncated: true)
            let fixture = try appFixture(
                transport: transport,
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_test"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.model.addItem()
            fixture.model.syncNow()
            try expect(waitUntil {
                if case .error = fixture.model.syncState { return true }
                return false
            }, "truncation should become an error")
            try expect(transport.requests.count == 1, "partial remote content must never be replaced")
            try expect(fixture.model.syncState.label.contains("页面过大"), "error should explain the safety stop")
        },
        TestCase("passive sync triggers do not queue redundant requests") {
            let transport = DelayedTransport()
            let fixture = try appFixture(
                transport: transport,
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_test"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }

            fixture.model.syncNow()
            fixture.model.syncNow()
            try expect(transport.requests.count == 1, "an in-flight passive sync should not queue another GET")
            try transport.succeedNext(markdown: "")
            try expect(waitUntil { fixture.model.syncState == .synced }, "the original passive sync should finish")
            try expect(transport.requests.count == 1, "finishing a passive sync should not start a duplicate")
        },
        TestCase("edits requested during a sync trigger a follow-up sync") {
            let transport = DelayedTransport()
            let fixture = try appFixture(
                transport: transport,
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_test"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.model.addItem()
            fixture.model.syncNow()
            try expect(transport.requests.count == 1, "first retrieve should be waiting")
            let id = try fixture.model.document.items.first.map(\.id).unwrap("new row should exist")
            fixture.model.updateText(id: id, text: "newer edit")
            fixture.model.syncNow(queueIfBusy: true)
            try transport.succeedNext(markdown: "")
            try expect(waitUntil { transport.requests.count == 2 }, "first sync should issue its PATCH")
            try transport.succeedNext(markdown: "")
            try expect(waitUntil { transport.requests.count == 3 }, "pending edit should start another retrieve")
        },
        TestCase("a remote pull cannot overwrite an edit made during the request") {
            let transport = DelayedTransport()
            let fixture = try appFixture(
                transport: transport,
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_test"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.model.addItem()
            let id = try fixture.model.document.items.first.map(\.id).unwrap("local row should exist")
            fixture.model.updateText(id: id, text: "base")
            fixture.model.flushSave()
            let key = fixture.model.dateKey
            try fixture.snapshotStore.save(SyncSnapshot(dateKey: key, baseMarkdown: "- [ ] base", pageID: fixture.model.notionPageID, fileID: fixture.model.document.fileID))

            fixture.model.syncNow()
            try expect(transport.requests.count == 1, "retrieve should be waiting")
            fixture.model.updateText(id: id, text: "正在输入")
            try transport.succeedNext(
                markdown: "\(DateKey.compact(key))\n\t- [ ] remote edit\n<empty-block/>"
            )
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            try expect(
                fixture.model.document.items.first?.text == "正在输入",
                "the response must not replace a newer local edit"
            )
        },
        TestCase("a remote pull waits until the active editor resigns", needsWindow: true) {
            let transport = DelayedTransport()
            let fixture = try appFixture(
                transport: transport,
                pageID: "12345678-90ab-cdef-1234-567890abcdef",
                token: "ntn_test"
            )
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.model.addItem()
            let id = try fixture.model.document.items.first.map(\.id).unwrap("local row should exist")
            fixture.model.updateText(id: id, text: "base")
            fixture.model.flushSave()
            let key = fixture.model.dateKey
            try fixture.snapshotStore.save(SyncSnapshot(dateKey: key, baseMarkdown: "- [ ] base", pageID: fixture.model.notionPageID, fileID: fixture.model.document.fileID))
            let remotePage = "\(DateKey.compact(key))\n\t- [ ] remote edit\n<empty-block/>"

            let controller = NSHostingController(rootView: ContentView(model: fixture.model))
            let window = NSWindow(contentViewController: controller)
            window.setContentSize(NSSize(width: 440, height: 560))
            window.makeKeyAndOrderFront(nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            controller.view.layoutSubtreeIfNeeded()
            let field = try allTextFields(in: controller.view)
                .first(where: { $0.stringValue == "base" })
                .unwrap("outline text field should be rendered")
            try expect(window.makeFirstResponder(field), "outline field should accept first responder")
            let editor = try (window.firstResponder as? NSTextView).unwrap("field editor should become first responder")

            fixture.model.syncNow()
            try transport.succeedNext(markdown: remotePage)
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            try expect(window.firstResponder === editor, "a deferred pull must preserve editor focus")
            try expect(fixture.model.document.items.first?.text == "base", "a focused row must not be replaced")

            try expect(window.makeFirstResponder(nil), "the field editor should be able to resign")
            fixture.model.syncNow()
            try expect(waitUntil { transport.requests.count == 2 }, "sync should retry after editing ends")
            try transport.succeedNext(markdown: remotePage)
            try expect(waitUntil { fixture.model.syncState == .synced }, "the deferred pull should finish")
            try expect(fixture.model.document.items.first?.text == "remote edit", "remote content should apply after editing")
            window.close()
        }
    ]
}

#endif
