#if LOCAL_NOTE_DIRECT_TESTS
import AppKit
import Carbon.HIToolbox
import SwiftUI

// Explicit desktop checks only. Never run these as part of --background or in CI.
// Two independent, temporary copies of the test binary stand in for the user's
// applications. No events may be sent to a real editor or an unrelated window.
private func note(_ value: String) {
    print(value)
    fflush(stdout)
}

private func until(_ seconds: TimeInterval = 2, _ test: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    repeat {
        if test() { return true }
        let tick = Date().addingTimeInterval(0.008)
        if let event = NSApp.nextEvent(matching: .any, until: tick, inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
        NSApp.updateWindows()
        RunLoop.main.run(until: Date().addingTimeInterval(0.001))
    } while Date() < deadline
    return test()
}

private func settle(_ seconds: TimeInterval = 0.12) { _ = until(seconds) { false } }
private var front: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
private let own = getpid()
private var consoleUnlocked: Bool {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return session["CGSSessionScreenIsLocked"] as? Bool != true
}

private func sourceID(_ source: TISInputSource) -> String {
    guard let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return "" }
    return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
}
private var inputSource: TISInputSource { TISCopyCurrentKeyboardInputSource().takeRetainedValue() }

private func selectSource(_ id: String) throws {
    if sourceID(inputSource) == id { return }
    let list = TISCreateInputSourceList(nil, false).takeRetainedValue() as! [TISInputSource]
    let source = try list.first(where: { sourceID($0) == id }).unwrap("input source not enabled: \(id)")
    try expect(TISSelectInputSource(source) == noErr && until { sourceID(inputSource) == id }, "select input source \(id)")
    settle(0.17)
}

private func key(_ code: Int, flags: CGEventFlags = [], expected: pid_t, system: Bool = false) throws {
    try expect(consoleUnlocked && front == expected && (expected == own || peers.contains(expected)),
               "focus changed, stop keyboard test. unlocked=\(consoleUnlocked), ownKey=\(NSApp.keyWindow != nil)")
    for down in [true, false] {
        let e = try CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down).unwrap("key event")
        e.flags = flags
        if system { e.post(tap: .cghidEventTap) } else { e.postToPid(own) }
    }
    settle(0.065)
}

private var peers = Set<pid_t>()
private let modifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
private let chord: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
private let occupied = kVK_ANSI_6

private func peer(_ file: String, hold: Bool) -> Never {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 370, height: 86), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.title = hold ? "LocalNoteTests · 编辑器 A" : "LocalNoteTests · 编辑器 B"
    let field = NSTextField(string: "仅测试焦点 · 虚构内容")
    field.frame = NSRect(x: 18, y: 28, width: 330, height: 27)
    window.contentView?.addSubview(field)
    window.center()
    window.orderBack(nil)
    window.makeFirstResponder(field)
    var registration: EventHotKeyRef?
    var status: OSStatus = 0
    if hold {
        let key = QuickShortcut(keyCode: UInt16(occupied), flags: modifiers)
        status = RegisterEventHotKey(UInt32(occupied), key.modifiers, EventHotKeyID(signature: 0x51415445, id: 1),
                                     GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &registration)
    }
    let token = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                       object: NSApp, queue: nil) { _ in
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
    }
    try? "\(status)".write(toFile: file, atomically: true, encoding: .utf8)
    DispatchQueue.main.asyncAfter(deadline: .now() + 75) { exit(1) }
    withExtendedLifetime(token) { NSApp.run() }
    exit(1)
}

private func startPeer(_ dir: URL, _ label: String) throws -> Process {
    let ready = dir.appendingPathComponent(label)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    p.arguments = ["--desktop-peer", ready.path, label]
    try p.run()
    peers.insert(p.processIdentifier)
    guard until(6, { FileManager.default.fileExists(atPath: ready.path) }),
          (try? String(contentsOf: ready)) == "0" else {
        if p.isRunning { p.terminate() }
        throw TestFailure.message("peer failed to start or test combination unavailable")
    }
    return p
}

private func switchTo(_ pid: pid_t) throws {
    try expect(pid == own || peers.contains(pid), "only test processes can be activated")
    let app = try NSRunningApplication(processIdentifier: pid).unwrap("test app")
    if pid == own { NSApp.activate(ignoringOtherApps: true) }
    let requested = app.activate(options: [.activateIgnoringOtherApps])
    try expect(until(3) { front == pid }, "test editor did not activate, targetIsSelf=\(pid == own) accepted=\(requested) active=\(app.isActive)")
    settle()
}

private func views<T: NSView>(_ view: NSView, _ type: T.Type) -> [T] {
    if let found = view as? T { return [found] }
    return view.subviews.flatMap { views($0, type) }
}

private func mount(_ model: AppModel) throws -> NSWindow {
    let host = NSHostingController(rootView: ContentView(model: model))
    let window = NSWindow(contentViewController: host)
    window.title = "LocalNoteTests · 虚构清单"
    window.setContentSize(NSSize(width: 440, height: 560))
    window.isReleasedWhenClosed = false
    window.center()
    window.makeKeyAndOrderFront(nil)
    try switchTo(own)
    try expect(until { window.isKeyWindow }, "daily window not key")
    settle(0.2)
    return window
}

private func panel() -> QuickCapturePanel? {
    NSApp.windows.compactMap { $0 as? QuickCapturePanel }.first(where: { $0.isVisible })
}

private func compose(_ label: String, _ editor: NSTextView, expected: pid_t, commit: Int = kVK_Space) throws {
    let original = editor.string
    try selectSource("com.apple.inputmethod.SCIM.ITABC")
    for code in [kVK_ANSI_N, kVK_ANSI_I, kVK_ANSI_H, kVK_ANSI_A, kVK_ANSI_O] {
        try key(code, expected: expected)
    }
    try expect(until(1) { editor.hasMarkedText() }, "\(label) Pinyin composition did not start")
    try key(commit, expected: expected)
    try expect(until { !editor.hasMarkedText() && !editor.string.isEmpty }, "\(label) input did not commit")
    if commit == kVK_Space {
        let insertion = editor.string.hasPrefix(original) ? String(editor.string.dropFirst(original.count)) : editor.string
        try expect(insertion.range(of: "[\\u4E00-\\u9FFF]", options: .regularExpression) != nil, "\(label) Chinese candidate missing")
    }
    note("PASS \(label) real Apple Pinyin marked text and \(commit == kVK_Space ? "candidate selection" : "Return")")
}


// Let another helper take focus while the synchronous disk write is in flight.
// Do not re-enter the application's event loop from inside a store callback.
private final class SwitchingDayStore: DayStoring {
    let files: FileDayStore
    var duringWrite: (() -> Void)?
    init(_ files: FileDayStore) { self.files = files }
    func load(dateKey: String) throws -> DayDocument { try files.load(dateKey: dateKey) }
    func loadIfPresent(dateKey: String) throws -> DayDocument? { try files.loadIfPresent(dateKey: dateKey) }
    func save(_ document: DayDocument) throws {
        duringWrite?()
        try files.save(document)
    }
}

private func desktopCapture(_ f: AppFixture) throws {
    let store = SwitchingDayStore(f.dayStore)
    let model = AppModel(dayStore: store, snapshotStore: f.snapshotStore, secretStore: f.secrets,
                         notionClient: NotionClient(transport: StubTransport()), defaults: f.defaults, monitorsNetwork: false)
    let a = try startPeer(f.root, "A")
    defer { if a.isRunning { a.terminate(); a.waitUntilExit() } }
    let b = try startPeer(f.root, "B")
    defer { if b.isRunning { b.terminate(); b.waitUntilExit() } }
    try switchTo(a.processIdentifier)
    let capture = model.quickCapture
    capture.start()
    try expect(capture.shortcut == nil, "unbound on first start")
    let first = QuickShortcut(keyCode: UInt16(kVK_ANSI_8), flags: modifiers)
    let second = QuickShortcut(keyCode: UInt16(kVK_ANSI_9), flags: modifiers)
    let blocked = QuickShortcut(keyCode: UInt16(occupied), flags: modifiers)
    capture.setShortcut(first)
    try expect(capture.shortcut == first && capture.issue == nil, "first Carbon registration")
    capture.setShortcut(blocked)
    try expect(capture.shortcut == first && capture.issue != nil, "other process owns this hotkey")
    func invoke(_ code: Int) throws -> QuickCapturePanel {
        try key(code, flags: chord, expected: a.processIdentifier, system: true)
        try expect(until { panel()?.isKeyWindow == true && panel()?.firstResponder is NSTextView }, "global hotkey opens editable panel")
        return try panel().unwrap("quick panel")
    }
    let original = try invoke(kVK_ANSI_8)
    try expect(front == a.processIdentifier, "quick panel must be nonactivating")
    try key(kVK_Escape, expected: a.processIdentifier)
    try expect(until { !original.isVisible && front == a.processIdentifier }, "Escape returns to A")
    capture.setShortcut(second)
    try expect(capture.shortcut == second && capture.issue == nil, "replacement hotkey")
    func isFree(_ combination: QuickShortcut) -> Bool {
        var item: EventHotKeyRef?
        let result = RegisterEventHotKey(UInt32(combination.keyCode), combination.modifiers,
            EventHotKeyID(signature: 0x54455354, id: 9), GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &item)
        if let item = item { UnregisterEventHotKey(item) }
        return result == noErr
    }
    try expect(isFree(first), "old key released")
    note("PASS Q01 system registration, external conflict and retained hotkey, replacement and release")
    let quick = try invoke(kVK_ANSI_9)
    let again = try invoke(kVK_ANSI_9)
    try expect(quick === again && NSApp.windows.filter { $0 is QuickCapturePanel && $0.isVisible }.count == 1,
               "repeat reuses one panel")
    let field = try (quick.firstResponder as? NSTextView).unwrap("quick capture editor")
    try compose("Q02", field, expected: a.processIdentifier, commit: kVK_Return)
    try expect(quick.isVisible && model.document.items.isEmpty, "first Return must not submit marked text")
    try key(kVK_Return, expected: a.processIdentifier)
    try expect(until { !quick.isVisible && model.document.items.count == 1 && front == a.processIdentifier },
               "second Return submits once and returns keyboard ownership")
    let editor = try invoke(kVK_ANSI_9)
    let field2 = try (editor.firstResponder as? NSTextView).unwrap("quick capture resumed editor")
    try compose("Q02", field2, expected: a.processIdentifier)
    try expect(model.document.items.count == 1 && editor.isVisible, "candidate selection must not submit")
    try key(kVK_Return, expected: a.processIdentifier)
    try expect(until { !editor.isVisible && model.document.items.count == 2 }, "Chinese submitted once")
    let third = try invoke(kVK_ANSI_9)
    (third.firstResponder as? NSTextView)?.insertText("未提交内容", replacementRange: NSRange(location: 0, length: 0))
    try switchTo(b.processIdentifier)
    try expect(until { !third.isVisible } && capture.hasDraft && front == b.processIdentifier, "moving to B keeps draft and focus")
    try expect(model.document.items.count == 2, "no save on focus loss")
    note("PASS Q02 one panel, Return twice, Chinese submit, Escape to A and draft retained on resign to B")
    try switchTo(a.processIdentifier)
    let resumed = try invoke(kVK_ANSI_9)
    try expect((resumed.firstResponder as? NSTextView)?.string == "未提交内容", "recover the previous draft")
    var switched = false
    store.duringWrite = {
        guard consoleUnlocked && front == a.processIdentifier, let target = NSRunningApplication(processIdentifier: b.processIdentifier) else { return }
        _ = target.activate(options: [.activateIgnoringOtherApps])
        let deadline = Date().addingTimeInterval(1)
        while !target.isActive && Date() < deadline { Thread.sleep(forTimeInterval: 0.006) }
        switched = target.isActive
    }
    try key(kVK_Return, expected: a.processIdentifier)
    settle(0.3)
    let disk = try store.files.load(dateKey: model.todayKey)
    try expect(switched && front == b.processIdentifier && !resumed.isVisible && !capture.hasDraft,
               "editor B owns focus after the in-flight save, switched=\(switched), frontB=\(front == b.processIdentifier)")
    try expect(disk.items.count == 3 && disk.items.last?.text == "未提交内容", "save exactly once while switching")
    capture.setShortcut(nil)
    try expect(capture.shortcut == nil && isFree(second), "clear unregistered the system shortcut")
    note("PASS Q02 switched to B during save, saved one line, kept B in front")
}

private func desktopMenu(_ f: AppFixture) throws {
    let a = try startPeer(f.root, "A")
    defer { if a.isRunning { a.terminate(); a.waitUntilExit() } }
    let model = f.model
    model.markPopoverSeen()
    let delegate = AppDelegate(model: model)
    delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    settle(0.25)
    try switchTo(a.processIdentifier)
    let toggle = NSSelectorFromString("togglePopover:")
    try expect(delegate.responds(to: toggle), "menu action")
    delegate.perform(toggle, with: nil)
    try expect(until { front == own && NSApp.keyWindow != nil },
               "menu opens for editing, active=\(NSApp.isActive), frontIsPeer=\(front == a.processIdentifier), " +
               "visible=\(NSApp.windows.filter { $0.isVisible }.map { String(describing: type(of: $0)) })")
    settle()
    delegate.perform(toggle, with: nil)
    try expect(until { front == a.processIdentifier }, "closing menu left an active application with no editor")
    let capture = model.quickCapture
    capture.setShortcut(QuickShortcut(keyCode: UInt16(kVK_ANSI_9), flags: modifiers))
    defer { capture.setShortcut(nil) }
    try key(kVK_ANSI_9, flags: chord, expected: a.processIdentifier, system: true)
    try expect(until { panel()?.firstResponder is NSTextView }, "quick capture after closing popover")
    let editor = try (panel()?.firstResponder as? NSTextView).unwrap("editor")
    editor.insertText("测试内容", replacementRange: NSRange(location: 0, length: 0))
    try key(kVK_Return, expected: a.processIdentifier)
    try expect(until { panel() == nil && front == a.processIdentifier && model.document.items.count == 1 },
               "return to editor A after menu toggle and quick capture")
    note("PASS Q02 real menu action close → global quick capture → editor A")
    withExtendedLifetime(delegate) {}
}

private func desktopEditing(_ f: AppFixture) throws {
    let model = f.model
    let id = try model.addItem().unwrap("first")
    model.updateText(id: id, text: "清单原文")
    let window = try mount(model)
    defer { window.close() }
    let content = try window.contentView.unwrap("test content")
    let field = try views(content, NSTextField.self).first { $0.identifier?.rawValue == id.uuidString }.unwrap("daily field")
    try expect(window.makeFirstResponder(field), "focus today's editor")
    let editor = try (field.currentEditor() as? NSTextView).unwrap("daily editor")
    editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
    try selectSource("com.apple.inputmethod.SCIM.ITABC")
    for keyCode in [kVK_ANSI_N, kVK_ANSI_I] { try key(keyCode, expected: own) }
    try expect(until { editor.hasMarkedText() }, "daily Pinyin composition")
    let original = model.document
    let value = editor.string
    let router = OutlineCommandRouter.shared
    router.undoLocalNote(nil)
    router.redoLocalNote(nil)
    router.pasteLocalNote(nil)
    try expect(model.document == original && editor.hasMarkedText() && value == editor.string, "protect marked text")
    try key(kVK_Space, expected: own)
    try expect(until { !editor.hasMarkedText() && model.document.items.first?.text == editor.string } &&
               editor.string != "清单原文", "only committed candidate updates model")
    let committed = editor.string
    router.undoLocalNote(nil)
    try expect(until { model.document.items.first?.text == "清单原文" }, "one undo after committing candidate")
    router.redoLocalNote(nil)
    try expect(until { model.document.items.first?.text == committed }, "one redo")
    note("PASS A03 marked-text undo/redo and paste isolation, undo/redo committed text")
    NotificationCenter.default.post(name: .journalFind, object: nil)
    try expect(until { views(content, NSSearchField.self).first?.currentEditor() != nil },
               "focus search, page=\(String(describing: model.journalPage)) fields=\(views(content, NSSearchField.self).count)")
    let search = try (window.firstResponder as? NSTextView).unwrap("search editor")
    try compose("A03 search", search, expected: own)
    try expect(until { !model.journal.scanning && model.journal.query == search.string }, "query commit")
    model.closeJournal()
    settle()
    model.openJournal(.review)
    try expect(until { !model.journal.scanning && !model.journal.week.rows.isEmpty }, "weekly review")
    let row = model.journal.week.rows[0]
    model.journal.draft.selected[row.id] = row
    model.journal.draft.generate(model.journal.week)
    model.journalPage = .draft
    try expect(until { views(content, NSTextView.self).contains { !$0.isFieldEditor && $0.isEditable } }, "report editor")
    let report = try views(content, NSTextView.self).first { !$0.isFieldEditor && $0.isEditable }.unwrap("report")
    try expect(window.makeFirstResponder(report), "focus report")
    report.setSelectedRange(NSRange(location: report.string.utf16.count, length: 0))
    let initial = report.string
    try compose("A03 report", report, expected: own)
    try expect(until { report.string != initial && model.journal.draft.output[0] == report.string }, "weekly edit")
    try expect(model.document.items.first?.text == committed, "search and report edit cannot change original")
    note("PASS A03 native daily → search → report, original unchanged")
}


// Never record audio. VO-Shift-C retrieves a single spoken test phrase and
// the desktop runner restores the original clipboard when the test exits.
private func toggleVoiceOver() {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_F5), keyDown: down)
        // The system F5 binding includes the function-key flag on laptops.
        event?.flags = [.maskCommand, .maskSecondaryFn]
        event?.post(tap: .cghidEventTap)
        if down { usleep(85_000) }
    }
}

private func spoken(_ word: String) throws -> Bool {
    let board = NSPasteboard.general
    let change = board.changeCount
    // VoiceOver observes modifier transitions independently of the key event.
    try expect(consoleUnlocked && front == own, "only read a spoken test phrase")
    let modifiers: [(Int, CGEventFlags)] = [(kVK_Control, .maskControl), (kVK_Option, .maskAlternate), (kVK_Shift, .maskShift)]
    var flags: CGEventFlags = []
    func modifier(_ code: Int, _ down: Bool) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)
        event?.type = .flagsChanged
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
        usleep(35_000)
    }
    do {
        for (code, flag) in modifiers { flags.insert(flag); modifier(code, true) }
        defer {
            for (code, flag) in modifiers.reversed() { flags.remove(flag); modifier(code, false) }
        }
        try key(kVK_ANSI_C, flags: flags, expected: own, system: true)
    }
    let updated = until(1.6) { board.changeCount != change }
    let matches = updated && board.string(forType: .string)?.contains(word) == true
    note("VoiceOver last phrase changed=\(updated), contains synthetic target=\(matches)")
    return matches
}

private func accessText(_ root: NSView) -> [String] {
    // SwiftUI lazily exposes its children after the first AX client request.
    // Scope the request to this test process, even with no visible windows.
    var ownWindows: CFTypeRef?
    _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &ownWindows)
    settle(0.1)
    var values: [String] = []
    var seen = Set<ObjectIdentifier>()
    func descend(_ object: NSObject) {
        guard seen.insert(ObjectIdentifier(object)).inserted && seen.count < 800 else { return }
        func attribute(_ name: String) -> AnyObject? {
            let selector = NSSelectorFromString(name)
            guard object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue()
        }
        for key in ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"] {
            if let text = attribute(key) as? String { values.append(text) }
        }
        for child in (attribute("accessibilityChildren") as? [NSObject]) ?? [] { descend(child) }
    }
    descend(root)
    return values
}

// The hidden variant checks the labels and view focus without posting system
// events. It complements, but cannot substitute for, listening with VoiceOver.
func verifyAccessibilityTree() throws {
    let f = try appFixture()
    defer { try? FileManager.default.removeItem(at: f.root) }
    let model = f.model
    let id = try model.addItem().unwrap("test task")
    model.updateText(id: id, text: "上线首日")
    let other = try model.addItem().unwrap("other task")
    model.updateText(id: other, text: "上线确认")
    let long = try model.addItem().unwrap("long task")
    model.updateText(id: long, text: String(repeating: "检查长标题换行", count: 24))
    try expect(model.flushSave(), "save accessibility fixture")
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
                          styleMask: .titled, backing: .buffered, defer: false)
    let view = NSHostingView(rootView: ContentView(model: model))
    window.contentView = view
    defer { window.contentView = nil }
    func draw() throws {
        RunLoop.current.run(until: Date().addingTimeInterval(0.18))
        view.layoutSubtreeIfNeeded()
        try expect(!window.isVisible && !window.isKeyWindow && view.bounds.size == NSSize(width: 440, height: 560),
                   "hidden daily fixture must not steal focus or expand")
    }
    try draw()
    let daily = accessText(view)
    let names = ["前一天", "后一天", "设置", "日历概览", "添加事项", "上线首日", "未完成"]
    let missing = names.filter { !daily.contains($0) }
    try expect(missing.isEmpty, "missing daily names \(missing), first values \(daily.prefix(13))")
    note("PASS A06 native daily accessibility labels and completion value at 440x560")
    model.openJournal(.review)
    try draw()
    let review = accessText(view)
    try expect(review.contains("选入周报 上线首日") && review.contains("未选") && review.contains("上一周"),
               "review selection needs its own accessible action and value \(review.prefix(16))")
    note("PASS A06 separate week selection name and state")
    model.closeJournal()
    try draw()
    NotificationCenter.default.post(name: .journalFind, object: nil)
    try draw()
    let search = try views(view, NSSearchField.self).first.unwrap("search")
    try expect(until { search.currentEditor() != nil }, "search field becomes first responder")
    window.recalculateKeyViewLoop()
    search.currentEditor()?.doCommand(by: #selector(NSResponder.insertTab(_:)))
    settle()
    let left = search.currentEditor() == nil
    for (code, text, allDates) in [(kVK_RightArrow, "\u{f703}", true), (kVK_LeftArrow, "\u{f702}", false)] {
        let arrow = try NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code)).unwrap("scope arrow")
        window.sendEvent(arrow)
        try expect(until { model.journal.allDates == allDates }, "choose search scope by keyboard")
    }
    window.selectPreviousKeyView(nil)
    settle()
    try expect(left && search.currentEditor() != nil, "full keyboard Tab and reverse Tab, left=\(left)")
    note("PASS A06 search Tab, right to all dates, left to recent and reverse Tab")
    let editor = try (search.currentEditor() as? NSTextView).unwrap("focus on search")
    editor.setMarkedText("shang", selectedRange: NSRange(location: 5, length: 0),
                         replacementRange: NSRange(location: NSNotFound, length: 0))
    try expect(editor.hasMarkedText() && model.journal.query.isEmpty, "do not search marked text")
    editor.insertText("上线", replacementRange: editor.markedRange())
    try expect(waitUntil { !model.journal.scanning && model.journal.results.count == 2 },
               "search hits, query=\(model.journal.query), text=\(editor.string) marked=\(editor.hasMarkedText()) field=\(search.stringValue)")
    editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
    try draw()
    try expect(accessText(view).contains(where: { $0.contains("上线确认") }), "second hit exposed to assistive technology")
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    try draw()
    try expect(until {
        views(view, NSTextField.self).contains { $0.identifier?.rawValue == other.uuidString && $0.currentEditor() != nil }
    }, "focus goes to the matching native editor")
}

private func desktopAccessibility(_ f: AppFixture, speaking: Bool) throws {
    let model = f.model
    var ids: [UUID] = []
    for text in ["上线首日", "上线确认", String(repeating: "长标题检验", count: 20)] {
        let id = try model.addItem().unwrap("daily row")
        ids.append(id)
        model.updateText(id: id, text: text)
    }
    try expect(model.flushSave(), "fixture persisted")
    let window = try mount(model)
    defer { window.close() }
    let root = try window.contentView.unwrap("daily content")
    try selectSource("com.apple.keylayout.ABC")
    let voice = NSWorkspace.shared
    let originallySpeaking = voice.isVoiceOverEnabled
    let keys = model.quickCapture
    let combination = QuickShortcut(keyCode: UInt16(kVK_ANSI_N), flags: [.control, .option])
    defer {
        keys.setShortcut(nil)
        if speaking && !originallySpeaking && voice.isVoiceOverEnabled {
            toggleVoiceOver()
            if !until(4, { !voice.isVoiceOverEnabled }), consoleUnlocked && voice.isVoiceOverEnabled &&
                !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.VoiceOver").isEmpty {
                toggleVoiceOver()
                _ = until(4) { !voice.isVoiceOverEnabled }
            }
        }
        note("VoiceOver initial state restored: \(voice.isVoiceOverEnabled == originallySpeaking)")
    }
    if speaking {
        if !originallySpeaking {
            keys.setShortcut(combination)
            try expect(keys.shortcut == combination && keys.issue == nil, "register pre-existing shortcut before VO")
            try expect(front == own, "only enable when test window owns focus")
            toggleVoiceOver()
            try expect(until(6) { voice.isVoiceOverEnabled }, "system did not start VoiceOver")
            settle(2.4)
            try expect(until { keys.issue != nil && keys.shortcutLabel.contains("不可用") }, "release matching binding on VO activation")
        }
        keys.setShortcut(combination)
        try expect(keys.issue != nil, "VoiceOver chord blocked")
        note("PASS A06 Q01 VoiceOver active, reserved combination protected")
    }
    let daily = accessText(root)
    let names = ["前一天", "后一天", "设置", "日历概览", "添加事项", "上线首日", "未完成"]
    let missing = names.filter { !daily.contains($0) }
    note("A06 native accessibility attributes \(daily.count), missing \(missing), fullKeyboardAccess=\(NSApp.isFullKeyboardAccessEnabled)")
    model.openJournal(.review)
    try expect(until { !model.journal.scanning }, "load review")
    settle(0.35)
    let review = accessText(root)
    let distinguishes = review.contains("选入周报 上线首日") && review.contains("未选")
    note("A06 review distinguishes select from complete: \(distinguishes)")
    model.closeJournal()
    settle()
    model.journal.query = "上线"
    model.openJournal(.search)
    try expect(until { model.journal.results.count == 2 && views(root, NSSearchField.self).first?.currentEditor() != nil }, "open native search")
    settle(0.38)
    let search = try views(root, NSSearchField.self).first.unwrap("search field")
    if !speaking {
        try key(kVK_Tab, expected: own)
        let left = search.currentEditor() == nil
        try key(kVK_RightArrow, expected: own)
        try expect(until { model.journal.allDates }, "scope changed to all dates")
        try key(kVK_LeftArrow, expected: own)
        try expect(until { !model.journal.allDates }, "scope changed to recent dates")
        try key(kVK_Tab, flags: .maskShift, expected: own)
        try expect(until { search.currentEditor() != nil } && left, "Tab and Shift Tab round trip")
        try expect(until { !model.journal.scanning && model.journal.results.count == 2 }, "scope restored")
        note("PASS A06 focus forward and back, scope switching in native search")
    }
    try key(kVK_DownArrow, expected: own)
    try expect(until { model.journal.cursor == 1 }, "move to second hit")
    if speaking {
        settle(1.4)
        let match = try spoken("上线确认")
        try expect(match, "VoiceOver did not report the second search hit")
        note("PASS A06 VoiceOver spoke the selected result")
    }
    try key(kVK_Return, expected: own)
    try expect(until {
        model.locatedID == ids[1] &&
        views(root, NSTextField.self).first { $0.identifier?.rawValue == ids[1].uuidString }?.currentEditor() != nil
    }, "editing focus follows original row")
    note("PASS A06 jump brings keyboard focus to exact daily editor")
    try expect(missing.isEmpty && distinguishes, "accessibility labels or selection state missing")
}


// Three separate process lifetimes exercise the real preferences and Carbon
// services. No desktop activation, text, general pasteboard or key events.
private func verifyRestart(_ mode: String) throws {
    let child = "--desktop-binding-worker"
    if mode == child {
        guard CommandLine.arguments.count == 4, let uuid = UUID(uuidString: CommandLine.arguments[2]) else {
            throw TestFailure.message("missing disposable preference suite")
        }
        let name = "dev.sealdot.LocalNote.registration.\(uuid)"
        let defaults = UserDefaults(suiteName: name)!
        let fixture = try appFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let controller = QuickCaptureController(model: fixture.model, defaults: defaults)
        let key = QuickShortcut(keyCode: UInt16(kVK_ANSI_9), flags: modifiers)
        controller.start()
        switch CommandLine.arguments[3] {
        case "bind":
            try expect(controller.shortcut == nil, "unexpected default shortcut")
            controller.setShortcut(key)
            try expect(controller.shortcut == key && controller.issue == nil, "register shortcut")
        case "restart":
            try expect(controller.shortcut == key && controller.issue == nil, "restore Carbon registration after restart")
            controller.setShortcut(nil)
        case "clear":
            try expect(controller.shortcut == nil && controller.shortcutLabel == "未设置", "clear survives restart")
        default: throw TestFailure.message("invalid binding phase")
        }
        _ = defaults.synchronize()
        return
    }
    let id = UUID()
    let name = "dev.sealdot.LocalNote.registration.\(id)"
    defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
    for step in ["bind", "restart", "clear"] {
        let childProcess = Process()
        childProcess.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        childProcess.arguments = [child, id.uuidString, step]
        try childProcess.run()
        childProcess.waitUntilExit()
        try expect(childProcess.terminationStatus == 0, "registration phase \(step)")
    }
    note("PASS Q01 fresh process → bind → restart with active Carbon shortcut → clear → restart unbound")
}

func runDesktopChecks(_ mode: String) -> Never {
    let app = NSApplication.shared
    if mode == "--desktop-restart" || mode == "--desktop-binding-worker" {
        app.setActivationPolicy(.prohibited)
        do { try verifyRestart(mode); exit(0) }
        catch { note("FAIL \(error)"); exit(1) }
    }
    if mode == "--desktop-audit" {
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        do { try verifyAccessibilityTree(); note("PASS A06 accessibility and focus"); exit(0) }
        catch { note("FAIL \(error)"); exit(1) }
    }
    guard consoleUnlocked else { note("SKIP desktop locked"); exit(2) }
    app.setActivationPolicy(.accessory)
    if mode == "--desktop-peer" {
        guard CommandLine.arguments.count == 4 else { exit(2) }
        peer(CommandLine.arguments[2], hold: CommandLine.arguments[3] == "A")
    }
    let previous = NSWorkspace.shared.frontmostApplication
    let original = inputSource
    app.mainMenu = ApplicationMenu.make()
    // Keep the main dispatch queue free to run deferred SwiftUI focus callbacks.
    app.finishLaunching()
    settle(0.1)
    do {
        var failed = false
        do {
            try expect(AXIsProcessTrusted() && CGPreflightPostEventAccess(), "requires existing local Accessibility access")
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let board = NSPasteboard.general
            let saved = pasteboardSnapshot(board)
            defer { restorePasteboard(saved, to: board) }
            board.clearContents()
            board.setString("虚构测试粘贴文本", forType: .string)
            switch mode {
            case "--desktop-quick": try desktopCapture(fixture)
            case "--desktop-edit": try desktopEditing(fixture)
            case "--desktop-menu": try desktopMenu(fixture)
            case "--desktop-access": try desktopAccessibility(fixture, speaking: false)
            case "--desktop-voice":
                let initial = NSWorkspace.shared.isVoiceOverEnabled
                try desktopAccessibility(fixture, speaking: true)
                try expect(NSWorkspace.shared.isVoiceOverEnabled == initial, "could not restore VoiceOver")
            default: throw TestFailure.message("unknown desktop check")
            }
        } catch {
            note("FAIL \(mode) \(error)")
            failed = true
        }
        panel()?.orderOut(nil)
        if (front == own || peers.contains(front ?? -1)), let previous = previous {
            _ = previous.activate(options: [.activateIgnoringOtherApps])
            settle(0.2)
        }
        if sourceID(original) != sourceID(inputSource) {
            _ = TISSelectInputSource(original)
            _ = until { sourceID(original) == sourceID(inputSource) }
        }
        let restored = sourceID(original) == sourceID(inputSource)
        if !restored { failed = true }
        note("Restored original input source: \(restored)")
        exit(failed ? 1 : 0)
    }
}
#endif
