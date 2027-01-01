#if LOCAL_NOTE_DIRECT_TESTS
import AppKit
import Carbon.HIToolbox
import SwiftUI

/// L01–L04 use synthetic days and no visible windows, keychain, network or clipboard.
func runOutlineBranchTests() throws {
    try testCompletedBranchFold()
    try testHiddenRowProtection()
    try testWholeBranchHistory()
    try testBranchCommandGuards()
}

private func testCompletedBranchFold() throws {
    let parent = OutlineItem(text: "准备周会", checked: true)
    let child = OutlineItem(depth: 1, text: "确认名单", checked: true)
    let step = OutlineItem(depth: 2, kind: .numbered, text: "发出邀约", manualStrikethrough: true)
    let rows = [parent, child, step]
    var folds = OutlineFolds()
    try expect(folds.visibleItems(in: rows) == rows, "L01 completing the last child cannot auto-fold")
    try expect(!folds.fold(id: parent.id, in: [parent]), "L01 leaf cannot fold")
    for index in rows.indices {
        var edited = rows
        edited[index].text = " \t\n"
        try expect(!folds.fold(id: parent.id, in: edited), "L01 blank parent or descendant")
        edited = rows
        edited[index].checked = false
        edited[index].manualStrikethrough = edited[index].kind == .checkbox
        try expect(!folds.fold(id: parent.id, in: edited), "L01 strike cannot replace check and notes need a strike")
    }
    try expect(folds.fold(id: child.id, in: rows), "L01 a complete nested branch may fold")
    try expect(folds.fold(id: parent.id, in: rows), "L01 a complete outer branch may fold")
    try expect(folds.hiddenCount(for: parent.id) == 2 && folds.visibleItems(in: rows) == [parent],
               "L01 badge counts all descendants")
    folds.expand(parent.id)
    try expect(folds.visibleItems(in: rows) == rows, "L01 expand reveals every counted row")
    for index in rows.indices {
        var edited = rows
        folds.fold(id: parent.id, in: rows)
        if index == 0 { edited[index].checked = false }
        else { edited[index].text += "（补充）" }
        folds.reconcile(with: edited)
        try expect(folds.visibleItems(in: edited) == edited, "L01 reopening parent or editing a child reveals it")
    }
}

private func testHiddenRowProtection() throws {
    let parent = OutlineItem(text: "准备周会", checked: true)
    let note = OutlineItem(depth: 1, kind: .text, text: "会议说明", manualStrikethrough: true)
    let last = OutlineItem(text: "跟进反馈")
    let rows = [parent, note, last]
    let day = DayDocument(dateKey: "2026-12-21", items: rows)
    var folds = OutlineFolds()
    folds.fold(id: parent.id, in: rows)
    try expect(folds.visibleItems(in: rows).map(\.id) == [parent.id, last.id], "L02 arrows skip closed rows")
    folds.reveal(from: parent.id, through: parent.id, in: rows)
    try expect(folds.hiddenCount(for: parent.id) == 1, "L02 a parent-only copy does not select hidden content")
    try expect(MarkdownCodec.encode(day).contains(note.text), "L02 whole-day export includes closed rows")
    let hit = JournalRow.rows(in: day, matching: note.text).first
    try expect(hit?.item.id == note.id, "L02 search includes closed rows")
    folds.reveal(from: note.id, through: note.id, in: rows)
    try expect(folds.visibleItems(in: rows) == rows, "L02 search jump reveals its target")
    for pair in [(parent, last), (last, parent), (parent, note)] {
        folds.fold(id: parent.id, in: rows)
        folds.reveal(from: pair.0.id, through: pair.1.id, in: rows)
        try expect(folds.visibleItems(in: rows) == rows, "L02 keyboard or drag selection across a fold reveals it")
    }
    folds.fold(id: parent.id, in: rows)
    try expect(folds.discloseBeforeChanging(ids: [parent.id], in: rows), "L02 first destructive gesture only reveals")
    try expect(!folds.discloseBeforeChanging(ids: [parent.id], in: rows), "L02 explicit second gesture may act")
    folds.fold(id: parent.id, in: rows)
    try expect(folds.discloseBeforeChanging(ids: [last.id], in: rows, indenting: true),
               "L02 inspect the folded target before nesting a sibling under it")
    let ancestor = OutlineItem(text: "整周")
    var nested = rows
    for index in nested.indices { nested[index].depth += 1 }
    nested.insert(ancestor, at: 0)
    folds.fold(id: parent.id, in: nested)
    try expect(folds.discloseBeforeChanging(ids: [ancestor.id], in: nested), "L02 protect a folded grandchild")
    var committed = day
    let newID = OutlineEditor.insertPeer(in: &committed, after: parent.id)
    try expect(committed.items[2].id == newID && committed.items[2].depth == 0,
               "L02 Return inserts a peer after the full branch")
    let top = OutlineRowFrames.firstVisible(in: [
        parent.id: CGRect(x: 0, y: -30, width: 80, height: 22),
        note.id: CGRect(x: 0, y: -3, width: 80, height: 22),
        last.id: CGRect(x: 0, y: 25, width: 80, height: 22)
    ])
    try expect(top == note.id, "L02 retain first partially visible row as return anchor")
}

private func testWholeBranchHistory() throws {
    let dir = try temporaryDirectory()
    let suite = "dev.sealdot.LocalNote.tests.branch.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }
    let store = FileDayStore(rootURL: dir.appendingPathComponent("days"))
    let key = DateKey.make(from: fixedDate)
    var parent = OutlineItem(text: "准备周会", checked: true)
    let ref = RowReference(dateKey: "2022-01-01", fileID: UUID(), itemID: UUID())
    parent.origin = CarryOrigin(source: ref, root: ref)
    let a = OutlineItem(depth: 1, kind: .numbered, text: "第一项", manualStrikethrough: true)
    let b = OutlineItem(depth: 1, kind: .numbered, text: "第二项", manualStrikethrough: true)
    let other = OutlineItem(text: "跟进反馈")
    let child = OutlineItem(depth: 1, text: "跟进步骤")
    let grandchild = OutlineItem(depth: 2, text: "确认时间")
    let day = DayDocument(dateKey: key, items: [parent, a, b, other, child, grandchild], fileID: UUID())
    try store.save(day)
    func makeModel() -> AppModel {
        AppModel(
            dayStore: store,
            snapshotStore: SyncSnapshotStore(rootURL: dir.appendingPathComponent("sync")),
            secretStore: TestSecretStore(),
            notionClient: NotionClient(transport: StubTransport()),
            defaults: defaults, today: fixedDate, monitorsNetwork: false
        )
    }
    let model = makeModel()
    let original = model.document
    let rows = original.items
    var folds = OutlineFolds()
    folds.fold(id: parent.id, in: rows)
    try expect(!model.canUndo && !model.needsSave, "L03 collapse doesn't change document state")
    for (id, direction) in [(parent.id, -1), (other.id, 1), (a.id, -1), (b.id, 1), (grandchild.id, -1),
                            (grandchild.id, 1), (UUID(), -1), (a.id, 0)] {
        try expect(!model.moveBranch(id: id, direction: direction), "L04 reject boundary or invalid move")
    }
    try expect(!model.canUndo && !model.needsSave && model.document == original, "L04 rejects cannot dirty history")
    try expect(model.moveBranch(id: parent.id, direction: 1), "L03 swap whole top-level branches")
    let moved = model.document
    try expect(moved.items == Array(rows[3...]) + Array(rows[0..<3]), "L03 preserve all children and identity fields")
    folds.reconcile(with: moved.items)
    try expect(folds.visibleItems(in: moved.items).map(\.id) == [other.id, child.id, grandchild.id, parent.id],
               "L03 fold follows moved parent")
    try expect(model.undo() && !model.canUndo && model.document == original, "L03 one undo restores whole move")
    try expect(model.redo() && !model.canRedo && model.document == moved, "L03 one redo restores whole move")
    try expect(model.moveBranch(id: b.id, direction: -1), "L03 same-parent single-row move")
    try expect(model.displayPrefix(for: b) == "1." && model.displayPrefix(for: a) == "2.", "L03 renumber siblings")
    try expect(model.undo() && model.flushSave(), "L03 persist moved outline after undo")
    let saved = try store.load(dateKey: key)
    try expect(saved.items == moved.items && OutlineFolds().visibleItems(in: saved.items).count == rows.count,
               "L03 a new session contains the whole tree and no folds")
    try store.save(original)
    try testOffscreenBranchMenu(makeModel(), parent: parent.id, child: a.id, sibling: other.id)
}

/// Exercise the real SwiftUI row and AppKit menu without ordering a window on
/// screen or sending events to the active app. LazyVStack may keep hidden views.
private func testOffscreenBranchMenu(_ model: AppModel, parent: UUID, child: UUID, sibling: UUID) throws {
    if NSApp == nil { _ = NSApplication.shared.setActivationPolicy(.prohibited) }
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
        styleMask: .borderless, backing: .buffered, defer: true
    )
    let host = NSHostingView(rootView: ContentView(model: model))
    window.contentView = host
    defer { window.contentView = nil }
    let original = model.document

    func fields(in view: NSView) -> [NSTextField] {
        guard !view.isHidden else { return [] }
        let field = (view as? NSTextField).map { [$0] } ?? []
        return field + view.subviews.flatMap(fields)
    }
    func field(_ id: UUID) -> NSTextField? {
        fields(in: host).first(where: { $0.identifier?.rawValue == id.uuidString })
    }
    func render() throws {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.075))
        host.layoutSubtreeIfNeeded()
        try expect(!window.isVisible && !window.isKeyWindow, "L02 fixture must remain offscreen")
    }
    func command(_ title: String) throws {
        let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        )
        guard let click = event, let menu = field(parent)?.menu(for: click),
              let index = menu.items.firstIndex(where: { $0.title.hasPrefix(title) && $0.isEnabled }) else {
            throw TestFailure.message("L02 missing row action \(title)")
        }
        menu.performActionForItem(at: index)
        try render()
    }

    try render()
    try expect(field(child) != nil && field(sibling) != nil, "L01 children begin visible")
    try expect(OutlineRowFrames.firstVisible(in: host) == model.document.items.first?.id,
               "L02 read the native top row on navigation without a layout observer")
    try command("折叠已完成分支")
    try expect(field(child) == nil && field(sibling) != nil && !model.canUndo, "L01 hide only descendants")
    try command("删除")
    try expect(field(child) != nil && model.document == original && !model.canUndo, "L02 first delete reveals")
    try command("折叠已完成分支")
    guard let parentField = field(parent), window.makeFirstResponder(parentField),
          let editor = parentField.currentEditor() as? NSTextView else {
        throw TestFailure.message("L02 offscreen field editor unavailable")
    }
    let allowed = editor.shouldChangeText(in: NSRange(location: 0, length: 1), replacementString: "")
    try render()
    try expect(!allowed && field(child) != nil && model.document == original, "L02 native delete reveals first")
    try command("折叠已完成分支")
    try command("整组下移")
    try expect(field(child) == nil && model.document.items.first?.id == sibling, "L03 folded menu move")
    try expect(model.undo() && model.document == original, "L03 one undo for menu move")
    try render()
    try expect(field(child) == nil, "L03 undo keeps collapse")
    model.locatedID = child
    try render()
    try expect(field(child) != nil, "L02 search location reveals an actual hidden editor")
}

private func testBranchCommandGuards() throws {
    var input = OutlineBranchInput(itemID: UUID(), range: NSRange(location: 2, length: 0), textLength: 4)
    try expect(input.allowsMoving(crossRow: false), "L04 allow caret-only move")
    try expect(!input.allowsMoving(crossRow: true), "L04 reject multi-row selection")
    input.range = NSRange(location: 1, length: 2)
    try expect(!input.allowsMoving(crossRow: false), "L04 reject partial selection")
    input.range = NSRange(location: 0, length: 4)
    try expect(input.allowsMoving(crossRow: false), "L04 allow a single fully selected row")
    input.multipleRanges = true
    try expect(!input.allowsMoving(crossRow: false), "L04 reject disjoint selections")
    input.multipleRanges = false
    input.isComposing = true
    try expect(!input.allowsMoving(crossRow: false), "L04 leave marked text with input method")
    func command(_ key: Int, _ flags: NSEvent.ModifierFlags) -> OutlineBranchShortcut? {
        OutlineBranchShortcut.match(keyCode: UInt16(key), modifiers: flags, characters: nil)
    }
    try expect(command(kVK_UpArrow, [.command, .control, .function, .numericPad]) == .move(-1),
               "L04 native arrow flags")
    try expect(command(kVK_DownArrow, [.command, .control]) == .move(1), "L04 move down")
    try expect(command(kVK_F10, .shift) == .showMenu, "L04 keyboard row menu")
    for flags: NSEvent.ModifierFlags in [[], .shift, .command, .control, [.shift, .command, .control]] {
        try expect(command(kVK_UpArrow, flags) == nil, "L04 don't intercept existing arrow commands")
    }
}
#endif
