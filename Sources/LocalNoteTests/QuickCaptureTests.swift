#if LOCAL_NOTE_DIRECT_TESTS
import AppKit
import Carbon.HIToolbox

// Never register a real shortcut, show a panel or access the general pasteboard during tests.
private final class TestQuickRegistration: QuickShortcutRegistering {
    var calls = 0
    var active: QuickShortcut?
    var occupied: QuickShortcut?

    func replace(with shortcut: QuickShortcut?, action: @escaping () -> Void) -> Bool {
        calls += 1
        if shortcut != nil && shortcut == occupied { return false }
        active = shortcut
        return true
    }
}

private final class TestQuickStore: DayStoring {
    let files: FileDayStore
    var failWrites = false
    init(files: FileDayStore) { self.files = files }
    func load(dateKey: String) throws -> DayDocument { try files.load(dateKey: dateKey) }
    func loadIfPresent(dateKey: String) throws -> DayDocument? { try files.loadIfPresent(dateKey: dateKey) }
    func save(_ document: DayDocument) throws {
        if failWrites { throw CocoaError(.fileWriteOutOfSpace) }
        try files.save(document)
    }
}

func runQuickCaptureTests() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "dev.sealdot.LocalNote.quick-test.\(UUID().uuidString)"
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let store = TestQuickStore(files: FileDayStore(rootURL: root.appendingPathComponent("days")))
    let transport = StubTransport()
    let model = AppModel(dayStore: store,
                         snapshotStore: SyncSnapshotStore(rootURL: root.appendingPathComponent("sync")),
                         secretStore: TestSecretStore(), notionClient: NotionClient(transport: transport),
                         defaults: prefs, monitorsNetwork: false)

    // Q01. Settings are opt-in, replaceable and durable across process launches.
    let backend = TestQuickRegistration()
    var speaking = false
    let capture = QuickCaptureController(model: model, defaults: prefs, registration: backend, voiceOverEnabled: { speaking })
    capture.start()
    try expect(backend.calls == 0 && capture.shortcutLabel == "未设置", "no default global listener")
    let n = QuickShortcut(keyCode: UInt16(kVK_ANSI_N), flags: [.control, .option])
    let k = QuickShortcut(keyCode: UInt16(kVK_ANSI_K), flags: [.option, .command])
    capture.setShortcut(QuickShortcut(keyCode: UInt16(kVK_ANSI_N), flags: []))
    capture.setShortcut(QuickShortcut(keyCode: UInt16(kVK_ANSI_C), flags: [.command]))
    capture.setShortcut(QuickShortcut(keyCode: UInt16(kVK_ANSI_S), flags: [.command, .shift]))
    try expect(backend.calls == 0 && capture.issue != nil, "reject typing and standard editing shortcuts")
    capture.setShortcut(n)
    try expect(capture.shortcutLabel == "⌃⌥N" && backend.active == n, "display the registered combination")
    backend.occupied = k
    capture.setShortcut(k)
    try expect(backend.active == n && capture.shortcut == n && capture.issue != nil, "failed replacement preserves binding")
    let nextBackend = TestQuickRegistration()
    let next = QuickCaptureController(model: model, defaults: prefs, registration: nextBackend, voiceOverEnabled: { speaking })
    next.start()
    next.start()
    try expect(nextBackend.calls == 1 && nextBackend.active == n, "restore previous binding exactly once")
    next.setShortcut(k)
    try expect(nextBackend.active == k && next.issue == nil, "replace without leaving old binding")
    next.setShortcut(nil)
    next.start()
    try expect(nextBackend.active == nil && nextBackend.calls == 3, "clear registration and persisted preference")

    capture.setShortcut(n)
    speaking = true
    capture.refreshVoiceOverShortcut()
    try expect(backend.active == nil && capture.shortcut == n && capture.issue != nil, "release existing VoiceOver chord")
    speaking = false
    capture.refreshVoiceOverShortcut()
    try expect(backend.active == n && capture.issue == nil, "reacquire when VoiceOver exits")
    backend.occupied = nil
    capture.setShortcut(k)
    speaking = true
    capture.setShortcut(n)
    try expect(backend.active == k && capture.shortcut == k && capture.issue != nil, "do not override a working shortcut")
    capture.setShortcut(nil)

    // Q02 + Q04. First Return commits marked text. A change of local day needs a fresh press.
    var draft = QuickCaptureDraft(dateKey: "2026-12-31")
    var submissions = 0
    func submit(_ day: String, marked: Bool = false, repeatKey: Bool = false) -> Bool {
        draft.submit(today: day, isRepeat: repeatKey, hasMarkedText: marked) { _, _, _, _ in submissions += 1 }
    }
    draft.text = "  \n  "
    try expect(!submit("2026-12-31"), "blank content cannot create an empty day")
    draft.text = "中文输入"
    draft.kind = .text
    let previousID = draft.id
    try expect(!submit("2026-12-31", marked: true) && draft.hasText, "IME owns Return while composing")
    try expect(!submit("2027-01-01") && draft.needsDateConfirmation, "explicitly confirm the new date")
    try expect(!submit("2027-01-01", repeatKey: true), "held Return cannot confirm an accidental rollover")
    try expect(draft.id == previousID && draft.kind == .text && submissions == 0, "same pending edit until confirmation")
    try expect(submit("2027-01-01") && !submit("2027-01-01") && submissions == 1, "submit once then clear")
    try expect(!draft.hasText && draft.id != previousID && draft.kind == .checkbox, "reset default for a new entry")
    let pasted = QuickCaptureDraft.singleLine("- [ ] 保留原文\r\n第二行\n第三行\u{2028}第四行")
    try expect(pasted == "- [ ] 保留原文 第二行 第三行 第四行", "preview pasted lines as one literal entry")

    // Q03. Both same-day and offscreen appends preserve unrelated edits and the correct undo stack.
    let today = model.todayKey
    let yesterday = DateKey.adding(days: -1, to: today)!
    let first = model.addItem()!
    model.updateText(id: first, text: "今天的内存稿")
    let noteID = UUID()
    try model.submitQuickCapture(id: noteID, text: pasted, kind: .text, dateKey: today)
    let saved = try store.load(dateKey: today)
    try expect(saved.items.map(\.text) == ["今天的内存稿", pasted] && saved.items[1].kind == .text,
               "merge with latest in-memory edits and persist a literal note")
    try expect(model.undo() && model.document.items.map(\.id) == [first], "single undo removes only the new entry")
    try expect(model.redo(), "same-day capture is redoable")
    model.navigate(to: yesterday)
    let oldID = model.addItem()!
    model.updateText(id: oldID, text: "历史日的草稿")
    let offscreen = UUID()
    try model.submitQuickCapture(id: offscreen, text: "补到今天", kind: .checkbox, dateKey: today)
    try model.submitQuickCapture(id: offscreen, text: "补到今天", kind: .checkbox, dateKey: today)
    let original = try store.load(dateKey: yesterday)
    let after = try store.load(dateKey: today)
    try expect(model.dateKey == yesterday && model.document.items.map(\.id) == [oldID], "keep source day selected")
    try expect(original.items.first?.text == "历史日的草稿" && after.items.map(\.id) == [first, noteID, offscreen],
               "save source draft and append exactly once")
    try expect(model.undo() && model.document.items.first?.text.isEmpty == true, "history undo remains independent")

    // Q05. A failed save never publishes an uncommitted entry. Retry reuses the original ID.
    model.navigate(to: today)
    var retry = QuickCaptureDraft(dateKey: today)
    retry.text = "保留快记"
    let pendingID = retry.id
    func write(_ id: UUID, _ text: String, _ kind: OutlineItemKind, _ key: String) throws {
        try model.submitQuickCapture(id: id, text: text, kind: kind, dateKey: key)
    }
    store.failWrites = true
    try expect(!retry.submit(today: today, isRepeat: false, hasMarkedText: false, write: write), "fail closed")
    try expect(retry.failure != nil && retry.id == pendingID && retry.text == "保留快记", "preserve failed input")
    try expect(!model.canUndo && !model.document.items.contains(where: { $0.id == pendingID }), "no phantom mutation")
    store.failWrites = false
    try expect(retry.submit(today: today, isRepeat: false, hasMarkedText: false, write: write), "retry")
    let retried = try store.load(dateKey: today)
    try expect(retried.items.filter { $0.id == pendingID }.count == 1, "retry appends only once")
    model.navigate(to: yesterday)
    let damaged = Data("{bad day".utf8)
    let file = try store.files.fileURL(dateKey: today)
    try damaged.write(to: file)
    retry.text = "不覆盖坏文件"
    try expect(!retry.submit(today: today, isRepeat: false, hasMarkedText: false, write: write), "protect unreadable day")
    let preserved = try Data(contentsOf: file)
    try expect(preserved == damaged && retry.hasText && model.dateKey == yesterday, "original bytes intact")
    try expect(transport.requests.isEmpty, "no network traffic from local-only capture")
}

func testCaptureAndCarryAtMidnight() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let name = "dev.sealdot.LocalNote.midnight.\(UUID())"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    let store = TestQuickStore(files: FileDayStore(rootURL: root.appendingPathComponent("days")))
    let transport = DelayedTransport()
    let today = DateKey.make(from: Date())
    let yesterday = DateKey.adding(days: -1, to: today)!
    let earlier = DateKey.adding(days: -2, to: today)!
    let model = AppModel(dayStore: store, snapshotStore: SyncSnapshotStore(rootURL: root.appendingPathComponent("sync")),
                         secretStore: TestSecretStore(), notionClient: NotionClient(transport: transport),
                         defaults: defaults, today: DateKey.date(from: yesterday)!, monitorsNetwork: false)
    let task = OutlineItem(text: "上次的任务")
    try store.save(DayDocument(dateKey: earlier, items: [task], fileID: UUID()))
    model.navigate(to: earlier)
    model.notionPageID = "1234567890abcdef1234567890abcdef"
    model.notionToken = "test"
    try expect(model.saveSettings(enableSync: true), "isolated sync")
    model.syncNow()
    model.updateText(id: task.id, text: "历史日编辑")
    model.openJournal(.carry)
    model.journal.carry?.selected = [task.id]
    model.journal.carry?.edits[task.id] = "核对名单"
    var draft = QuickCaptureDraft(dateKey: yesterday)
    draft.text = "新的一天"
    func write(_ id: UUID, _ text: String, _ kind: OutlineItemKind, _ day: String) throws {
        try model.submitQuickCapture(id: id, text: text, kind: kind, dateKey: day)
    }
    try expect(!draft.submit(today: today, isRepeat: false, hasMarkedText: false, write: write) &&
               draft.needsDateConfirmation, "midnight requires a new confirmation")
    store.failWrites = true
    try expect(!draft.submit(today: today, isRepeat: false, hasMarkedText: false, write: write) &&
               draft.hasText && model.needsSave && model.journal.carry?.edits[task.id] == "核对名单", "preserve both drafts")
    try transport.succeedNext(markdown: "## \(DateKey.compact(earlier))\n\n- [ ] 旧回包")
    RunLoop.main.run(until: Date().addingTimeInterval(0.04))
    store.failWrites = false
    model.retryLocalAccess()
    try expect(draft.submit(today: today, isRepeat: false, hasMarkedText: false, write: write), "save quick capture")
    model.commitCarry()
    try expect(model.journal.carry?.today == today && model.dateKey == earlier, "obsolete destination needs review")
    model.commitCarry()
    let source = try store.load(dateKey: earlier), target = try store.load(dateKey: today)
    let untouched = try store.loadIfPresent(dateKey: yesterday)
    try expect(source.items.map(\.text) == ["历史日编辑"] && untouched == nil &&
               target.items.map(\.text) == ["新的一天", "核对名单"] && transport.requests.allSatisfy { $0.httpMethod == "GET" },
               "two explicit appends, no stale response, duplicates or file at the wrong date")
}
#endif
