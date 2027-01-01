import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(LocalNoteCore)
import LocalNoteCore
#endif

enum TestFailure: Error, CustomStringConvertible {
    case message(String)

    var description: String {
        switch self {
        case let .message(value): return value
        }
    }
}

struct TestCase {
    let name: String
    let needsWindow: Bool
    let isPerformance: Bool
    let body: () throws -> Void

    init(_ name: String, performance: Bool = false, needsWindow: Bool = false, body: @escaping () throws -> Void) {
        self.name = name
        self.needsWindow = needsWindow
        isPerformance = performance
        self.body = body
    }
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure.message(message) }
}

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("LocalNoteTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
    return url
}

func notionResponse(markdown: String, truncated: Bool = false) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
        "object": "page_markdown",
        "id": "12345678-90ab-cdef-1234-567890abcdef",
        "markdown": markdown,
        "truncated": truncated,
        "unknown_block_ids": []
    ])
}

final class StubTransport: HTTPTransporting {
    var requests: [URLRequest] = []
    var responseData = Data()
    var statusCode = 200
    var headers: [String: String] = [:]
    var error: Error?

    func send(_ request: URLRequest, completion: @escaping (Result<(Data, HTTPURLResponse), Error>) -> Void) {
        requests.append(request)
        if let error = error {
            completion(.failure(error))
            return
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        completion(.success((responseData, response)))
    }
}

let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

#if LOCAL_NOTE_DIRECT_TESTS
let applicationTests = appTests() + [
    TestCase("Q01–Q05 quick capture lifecycle and isolated writes", body: runQuickCaptureTests),
    TestCase("L01–L04 fold visibility and sibling branch moves", body: runOutlineBranchTests)
] + journalAppTests() + journalWindowTests()
#else
let applicationTests: [TestCase] = []
#endif

let tests: [TestCase] = [
    TestCase("new document and append") {
        var document = DayDocument(dateKey: "2026-08-13", updatedAt: fixedDate)
        let id = OutlineEditor.append(to: &document, now: fixedDate)
        try expect(document.items.count == 1, "append should add one row")
        try expect(document.items[0].id == id, "append should return the new ID")
        try expect(document.items[0].kind == .checkbox, "top-level rows default to checkbox")
    },
    TestCase("peer insertion skips child subtree") {
        let parent = OutlineItem(depth: 0, kind: .checkbox, text: "parent", createdAt: fixedDate, updatedAt: fixedDate)
        let child = OutlineItem(depth: 1, kind: .numbered, text: "child", createdAt: fixedDate, updatedAt: fixedDate)
        let next = OutlineItem(depth: 0, kind: .checkbox, text: "next", createdAt: fixedDate, updatedAt: fixedDate)
        var document = DayDocument(dateKey: "2026-08-13", items: [parent, child, next], updatedAt: fixedDate)
        _ = OutlineEditor.insertPeer(in: &document, after: parent.id, now: fixedDate)
        try expect(document.items.count == 4, "peer insertion should add a row")
        try expect(document.items[2].text.isEmpty, "peer should be inserted after descendants")
        try expect(document.items[2].depth == 0, "peer should preserve depth")
    },
    TestCase("caret split inserts before descendants") {
        let parent = OutlineItem(depth: 0, kind: .checkbox, text: "准备周会", createdAt: fixedDate, updatedAt: fixedDate)
        let child = OutlineItem(depth: 1, kind: .numbered, text: "核对议程", createdAt: fixedDate, updatedAt: fixedDate)
        let next = OutlineItem(depth: 0, kind: .checkbox, text: "整理笔记", createdAt: fixedDate, updatedAt: fixedDate)
        var document = DayDocument(dateKey: "2026-08-20", items: [parent, child, next], updatedAt: fixedDate)
        let splitID = OutlineEditor.splitItem(
            in: &document,
            id: parent.id,
            replacingUTF16Range: NSRange(location: 0, length: 0),
            now: fixedDate
        )
        try expect(document.items.map(\.text) == ["", "准备周会", "核对议程", "整理笔记"], "line-start Return should split at the caret")
        try expect(document.items.map(\.depth) == [0, 0, 1, 0], "existing descendants should follow the moved parent text")
        try expect(document.items[1].id == splitID, "split should return the right-hand row ID")
    },
    TestCase("indent and outdent move subtree") {
        let first = OutlineItem(depth: 0, text: "first", createdAt: fixedDate, updatedAt: fixedDate)
        let second = OutlineItem(depth: 0, text: "second", createdAt: fixedDate, updatedAt: fixedDate)
        let child = OutlineItem(depth: 1, text: "child", createdAt: fixedDate, updatedAt: fixedDate)
        var document = DayDocument(dateKey: "2026-08-13", items: [first, second, child], updatedAt: fixedDate)
        OutlineEditor.indent(in: &document, id: second.id, now: fixedDate)
        try expect(document.items.map { $0.depth } == [0, 1, 2], "indent should move the whole subtree")
        OutlineEditor.outdent(in: &document, id: second.id, now: fixedDate)
        try expect(document.items.map { $0.depth } == [0, 0, 1], "outdent should restore the subtree")
    },
    TestCase("delete removes descendants") {
        let parent = OutlineItem(depth: 0, text: "parent")
        let child = OutlineItem(depth: 1, text: "child")
        let grandchild = OutlineItem(depth: 2, text: "grandchild")
        let next = OutlineItem(depth: 0, text: "next")
        var document = DayDocument(dateKey: "2026-08-13", items: [parent, child, grandchild, next])
        OutlineEditor.delete(in: &document, id: parent.id)
        try expect(document.items == [next], "deleting a parent should remove descendants")
    },
    TestCase("completion and manual strike are independent") {
        let item = OutlineItem(kind: .checkbox, text: "task")
        var document = DayDocument(dateKey: "2026-08-13", items: [item])
        OutlineEditor.toggleManualStrike(in: &document, id: item.id)
        OutlineEditor.toggleCompletion(in: &document, id: item.id)
        OutlineEditor.toggleCompletion(in: &document, id: item.id)
        try expect(document.items[0].manualStrikethrough, "explicit strike should survive unchecking")
        try expect(document.items[0].isStruck, "explicitly struck item should remain struck")
    },
    TestCase("manual strike can be applied consistently to multiple rows") {
        let first = OutlineItem(text: "first")
        let second = OutlineItem(text: "second", manualStrikethrough: true)
        let third = OutlineItem(text: "third")
        var document = DayDocument(dateKey: "2026-08-13", items: [first, second, third])
        let selectedIDs: Set<UUID> = [first.id, second.id]

        OutlineEditor.setManualStrike(in: &document, ids: selectedIDs, enabled: true, now: fixedDate)
        try expect(
            document.items.map(\.manualStrikethrough) == [true, true, false],
            "applying a batch strike should normalize every selected row"
        )

        OutlineEditor.setManualStrike(in: &document, ids: selectedIDs, enabled: false, now: fixedDate)
        try expect(
            document.items.map(\.manualStrikethrough) == [false, false, false],
            "removing a batch strike should leave unselected rows unchanged"
        )
    },
    TestCase("cross-row deletion preserves partial UTF-16 endpoints") {
        let first = OutlineItem(text: "甲😀乙")
        let middle = OutlineItem(text: "selected middle")
        let last = OutlineItem(text: "尾巴")
        let untouched = OutlineItem(text: "untouched", checked: true)
        var document = DayDocument(dateKey: "2026-10-09", items: [first, middle, last, untouched])
        OutlineEditor.deleteSelectedText(in: &document, ranges: [
            first.id: NSRange(location: 1, length: 3),
            middle.id: NSRange(location: 0, length: middle.text.utf16.count),
            last.id: NSRange(location: 0, length: 1)
        ], now: fixedDate)
        try expect(document.items.map(\.text) == ["甲", "巴", "untouched"], "only selected text should be removed")
        try expect(document.items.map(\.id) == [first.id, last.id, untouched.id], "surviving rows must keep their identities")
        try expect(document.items.last == untouched, "unselected content and completion state must be unchanged")
    },
    TestCase("deleting a selected parent preserves and outdents unselected descendants") {
        let before = OutlineItem(text: "unrelated parent")
        let selected = OutlineItem(text: "selected parent")
        let child = OutlineItem(depth: 1, kind: .numbered, text: "keep child")
        let grandchild = OutlineItem(depth: 2, kind: .numbered, text: "keep grandchild")
        let after = OutlineItem(text: "unrelated following row")
        var document = DayDocument(dateKey: "2026-10-09", items: [before, selected, child, grandchild, after])
        OutlineEditor.deleteSelectedText(in: &document, ranges: [
            selected.id: NSRange(location: 0, length: selected.text.utf16.count)
        ], now: fixedDate)
        try expect(document.items.map(\.id) == [before.id, child.id, grandchild.id, after.id], "unselected descendants must not be deleted")
        try expect(document.items.map(\.depth) == [0, 0, 1, 0], "surviving children must not attach to an unrelated preceding row")
        try expect(document.items.first == before && document.items.last == after, "unrelated rows must be unchanged")
    },
    TestCase("all completed subtasks automatically complete their parent") {
        let parent = OutlineItem(depth: 0, kind: .checkbox, text: "事项")
        let firstChild = OutlineItem(depth: 1, kind: .numbered, text: "子任务一")
        let secondChild = OutlineItem(
            depth: 1,
            kind: .numbered,
            text: "子任务二",
            manualStrikethrough: true
        )
        var document = DayDocument(dateKey: "2026-08-20", items: [parent, firstChild, secondChild])

        OutlineEditor.toggleManualStrike(in: &document, id: firstChild.id, now: fixedDate)

        try expect(document.items[0].checked, "the parent should complete when every subtask is struck")
    },
    TestCase("an incomplete subtask reopens its completed parent") {
        let parent = OutlineItem(depth: 0, kind: .checkbox, text: "事项", checked: true)
        let child = OutlineItem(
            depth: 1,
            kind: .numbered,
            text: "已完成子任务",
            manualStrikethrough: true
        )
        var document = DayDocument(dateKey: "2026-08-20", items: [parent, child])

        let newChildID = OutlineEditor.insertPeer(in: &document, after: child.id, now: fixedDate)

        try expect(newChildID != nil, "a new subtask should be inserted")
        try expect(document.items[2].depth == 1, "the new row should remain under the parent")
        try expect(!document.items[2].isStruck, "the new subtask should start incomplete")
        try expect(!document.items[0].checked, "the completed parent should reopen for an incomplete new subtask")
    },
    TestCase("reopening a subtask reopens every checkbox ancestor") {
        let parent = OutlineItem(depth: 0, kind: .checkbox, text: "事项", checked: true)
        let group = OutlineItem(depth: 1, kind: .checkbox, text: "分组", checked: true)
        let child = OutlineItem(
            depth: 2,
            kind: .numbered,
            text: "子任务",
            manualStrikethrough: true
        )
        var document = DayDocument(dateKey: "2026-08-20", items: [parent, group, child])

        OutlineEditor.toggleManualStrike(in: &document, id: child.id, now: fixedDate)

        try expect(!document.items[1].checked, "the direct checkbox parent should reopen")
        try expect(!document.items[0].checked, "higher checkbox ancestors should also reopen")
    },
    TestCase("indenting a new incomplete row reopens a completed parent") {
        let parent = OutlineItem(depth: 0, kind: .checkbox, text: "事项", checked: true)
        let newRow = OutlineItem(depth: 0, kind: .checkbox, text: "")
        var document = DayDocument(dateKey: "2026-08-20", items: [parent, newRow])

        OutlineEditor.indent(in: &document, id: newRow.id, now: fixedDate)

        try expect(document.items[1].depth == 1, "the row should become a child")
        try expect(!document.items[0].checked, "adding the incomplete child should reopen the parent")
    },
    TestCase("kind changes and depth boundaries remain valid") {
        let first = OutlineItem(depth: 0, kind: .checkbox, text: "first", checked: true)
        let second = OutlineItem(depth: 0, kind: .checkbox, text: "second")
        var document = DayDocument(dateKey: "2026-08-13", items: [first, second])
        OutlineEditor.outdent(in: &document, id: first.id)
        try expect(document.items[0].depth == 0, "top-level rows must not outdent below zero")
        OutlineEditor.indent(in: &document, id: second.id)
        OutlineEditor.indent(in: &document, id: second.id)
        try expect(document.items[1].depth == 1, "a row must not jump beyond its previous sibling")
        OutlineEditor.changeKind(in: &document, id: first.id, kind: .numbered)
        try expect(document.items[0].kind == .numbered, "row kind should change")
        try expect(!document.items[0].checked, "non-checkbox rows must clear checkbox state")
    },
    TestCase("numbered typing shortcuts require a complete leading marker") {
        try expect(OutlineTypingShortcut.kind(for: "1. ") == .numbered, "1. followed by space should start numbering")
        try expect(OutlineTypingShortcut.kind(for: "12) ") == .numbered, "number and closing parenthesis should start numbering")
        try expect(OutlineTypingShortcut.kind(for: "1.") == nil, "a marker without trailing space should remain literal text")
        try expect(OutlineTypingShortcut.kind(for: "version 1. ") == nil, "ordinary text ending in a number should not change row type")
    },
    TestCase("date keys follow the provided local calendar") {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let date = Date(timeIntervalSince1970: 1_786_555_199)
        let key = DateKey.make(from: date, calendar: calendar)
        try expect(DateKey.isValid(key), "generated date key should be valid")
        try expect(DateKey.adding(days: 1, to: "2026-12-31", calendar: calendar) == "2027-01-01", "date addition should cross years")
    },
    TestCase("calendar month grid is Monday-first and stable at six weeks") {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let days = DateKey.monthGrid(containing: "2026-08-19", calendar: calendar)
        try expect(days.count == 42, "month overview should always contain six weeks")
        try expect(days.first?.dateKey == "2026-07-27", "August 2026 should begin in the Monday week containing July 27")
        try expect(days.last?.dateKey == "2026-09-06", "six-week grid should end on Sunday")
        try expect(days.filter(\.isInDisplayedMonth).count == 31, "all August days should be marked in-month")
        try expect(DateKey.adding(months: 1, to: "2026-01-31", calendar: calendar) == "2026-02-01", "month navigation should not skip short months")
    },
    TestCase("day activity uses meaningful checkbox to-dos and completion tiers") {
        func summary(completed: Int, total: Int) -> DayActivitySummary {
            let completedItems = (0..<completed).map { OutlineItem(kind: .checkbox, text: "done \($0)", checked: true) }
            let openItems = (completed..<total).map { OutlineItem(kind: .checkbox, text: "open \($0)") }
            return DayActivitySummary(document: DayDocument(dateKey: "2026-08-19", items: completedItems + openItems))
        }
        try expect(summary(completed: 0, total: 0).intensityLevel == 0, "an empty day should be neutral")
        try expect(summary(completed: 0, total: 2).intensityLevel == 1, "open to-dos should mark the day")
        try expect(summary(completed: 1, total: 2).intensityLevel == 2, "one completed to-do should use the first completion tier")
        try expect(summary(completed: 3, total: 3).intensityLevel == 3, "two to three completions should share a tier")
        try expect(summary(completed: 6, total: 6).intensityLevel == 4, "four to six completions should share a tier")
        try expect(summary(completed: 7, total: 7).intensityLevel == 5, "seven or more completions should use the darkest tier")

        let ignored = DayDocument(dateKey: "2026-08-20", items: [
            OutlineItem(kind: .checkbox, text: "   ", checked: true),
            OutlineItem(kind: .text, text: "note", manualStrikethrough: true)
        ])
        try expect(!DayActivitySummary(document: ignored).hasTodos, "blank rows and non-checkbox notes should not count as to-dos")
    },
    TestCase("file store round-trip") {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileDayStore(rootURL: root)
        let item = OutlineItem(depth: 1, kind: .numbered, text: "测试", createdAt: fixedDate, updatedAt: fixedDate)
        let document = DayDocument(dateKey: "2026-08-13", items: [item], updatedAt: fixedDate)
        try store.save(document)
        let loaded = try store.load(dateKey: document.dateKey)
        try expect(loaded == document, "saved document should load unchanged")
    },
    TestCase("missing and corrupt day files are distinct") {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileDayStore(rootURL: root)
        let missing = try store.load(dateKey: "2026-08-13")
        try expect(missing.items.isEmpty, "missing file should return an empty day")
        try Data("not-json".utf8).write(to: try store.fileURL(dateKey: "2026-08-13"))
        do {
            _ = try store.load(dateKey: "2026-08-13")
            throw TestFailure.message("corrupt file should throw")
        } catch DayStoreError.corruptFile {
            // Expected.
        }
    },
    TestCase("older JSON tolerates optional fields") {
        let json = #"{"id":"F8245B35-0D9C-43D2-98DB-6B15D4CC7C88","text":"legacy"}"#
        let item = try JSONDecoder().decode(OutlineItem.self, from: Data(json.utf8))
        try expect(item.kind == .text, "legacy rows should default to text")
        try expect(item.depth == 0 && !item.checked, "legacy defaults should be safe")
    },
    TestCase("markdown round-trip preserves supported structure") {
        let items = [
            OutlineItem(depth: 0, kind: .checkbox, text: "一级", checked: true, createdAt: fixedDate, updatedAt: fixedDate),
            OutlineItem(depth: 1, kind: .numbered, text: "二级 *literal*", createdAt: fixedDate, updatedAt: fixedDate),
            OutlineItem(depth: 2, kind: .bullet, text: "三级", manualStrikethrough: true, createdAt: fixedDate, updatedAt: fixedDate),
            OutlineItem(depth: 0, kind: .text, text: "正文", createdAt: fixedDate, updatedAt: fixedDate)
        ]
        let document = DayDocument(dateKey: "2026-08-13", items: items, updatedAt: fixedDate)
        let markdown = MarkdownCodec.encode(document)
        let decoded = MarkdownCodec.decode(markdown, dateKey: document.dateKey, now: fixedDate)
        try expect(decoded.items.map { $0.depth } == items.map { $0.depth }, "depth should round-trip")
        try expect(decoded.items.map { $0.kind } == items.map { $0.kind }, "kind should round-trip")
        try expect(decoded.items.map { $0.text } == items.map { $0.text }, "text and escaping should round-trip")
        try expect(decoded.items[0].checked, "checked state should round-trip")
        try expect(decoded.items[2].manualStrikethrough, "manual strike should round-trip")
    },
    TestCase("plain text starting with list markers stays plain text") {
        let items = [
            OutlineItem(kind: .text, text: "- looks like a bullet"),
            OutlineItem(kind: .text, text: "1. looks numbered"),
            OutlineItem(kind: .text, text: "-"),
            OutlineItem(kind: .text, text: "1.")
        ]
        let document = DayDocument(dateKey: "2026-08-13", items: items)
        let decoded = MarkdownCodec.decode(MarkdownCodec.encode(document), dateKey: document.dateKey)
        try expect(decoded.items.map(\.kind) == [.text, .text, .text, .text], "escaped text must not become lists")
        try expect(decoded.items.map(\.text) == items.map(\.text), "escaped markers must restore exactly")
    },
    TestCase("Notion bare empty list markers normalize safely") {
        let decoded = MarkdownCodec.decode("1.\n-\n1. child\n- bullet", dateKey: "2026-08-20", now: fixedDate)
        try expect(decoded.items.map(\.kind) == [.numbered, .bullet, .numbered, .bullet], "bare Notion markers should retain their list kinds")
        try expect(decoded.items.map(\.text) == ["", "", "child", "bullet"], "bare Notion markers should decode as empty rows")
        try expect(MarkdownCodec.encode(decoded).hasPrefix("1. \n- \n"), "bare markers should canonicalize to local empty-list syntax")
    },
    TestCase("empty day encodes to an empty body") {
        try expect(MarkdownCodec.encode(DayDocument(dateKey: "2026-08-13")).isEmpty, "empty day body should be empty")
    },
    TestCase("Notion empty blocks and empty checkboxes decode safely") {
        let decoded = MarkdownCodec.decode("- [ ]\n<empty-block/>", dateKey: "2026-08-14")
        try expect(decoded.items.count == 1, "Notion structural empty blocks should not become rows")
        try expect(decoded.items[0].kind == .checkbox, "an empty Notion to-do should stay a checkbox")
        try expect(decoded.items[0].text.isEmpty, "an empty Notion to-do should stay empty")
    },
    TestCase("work log section extraction and replacement") {
        let page = "## 20260813\n\n- [ ] old\n\n## 20260812\n\n- [x] history"
        try expect(WorkLogMarkdown.section(in: page, dateKey: "2026-08-13") == "- [ ] old", "current day should be extracted")
        let replaced = WorkLogMarkdown.replacingSection(in: page, dateKey: "2026-08-13", body: "- [x] new")
        try expect(WorkLogMarkdown.section(in: replaced, dateKey: "2026-08-13") == "- [x] new", "current day should be replaced")
        try expect(replaced.contains("- [x] history"), "other dates must remain intact")
        let inserted = WorkLogMarkdown.replacingSection(in: page, dateKey: "2026-08-14", body: "- [ ] newest")
        try expect(inserted.hasPrefix("## 20260814"), "new day should be inserted first")
    },
    TestCase("plain Notion date blocks extract and preserve nesting") {
        let page = "20260814\n\t- [ ] first\n\t\t1. child\n\t- [ ]\n<empty-block/>\n20260813\n\t- [x] history"
        let body = WorkLogMarkdown.section(in: page, dateKey: "2026-08-14")
        try expect(body == "- [ ] first\n\t1. child\n- [ ]", "plain date children should be unindented for the local editor")
        let decoded = MarkdownCodec.decode(body, dateKey: "2026-08-14")
        try expect(decoded.items.map(\.depth) == [0, 1, 0], "Notion child indentation should map to local outline depth")
        try expect(decoded.items.map(\.kind) == [.checkbox, .numbered, .checkbox], "Notion list kinds should survive a pull")

        let replaced = WorkLogMarkdown.replacingSection(in: page, dateKey: "2026-08-14", body: "- [x] changed\n\t1. child")
        try expect(replaced.hasPrefix("20260814\n\t- [x] changed\n\t\t1. child\n<empty-block/>"), "plain date replacement should preserve Notion child nesting")
        try expect(replaced.contains("20260813\n\t- [x] history"), "plain date replacement must retain older days")

        let inserted = WorkLogMarkdown.replacingSection(in: page, dateKey: "2026-08-15", body: "- [ ] newest")
        try expect(inserted.hasPrefix("20260815\n\t- [ ] newest\n<empty-block/>\n20260814"), "new days should follow the page's existing plain-date style")
    },
    TestCase("sync planner never silently overwrites concurrent edits") {
        try expect(SyncPlanner.decide(base: "a", local: "b", remote: "a") == .push, "local-only change should push")
        try expect(SyncPlanner.decide(base: "a", local: "a", remote: "b") == .pull, "remote-only change should pull")
        try expect(SyncPlanner.decide(base: "a", local: "b", remote: "c") == .conflict, "concurrent changes should conflict")
        try expect(SyncPlanner.decide(base: "a", local: "b", remote: "b") == .noChange, "equal sides need no write")
    },
    TestCase("Notion page IDs normalize from URLs") {
        let raw = "1234567890abcdef1234567890abcdef"
        let expected = "12345678-90ab-cdef-1234-567890abcdef"
        try expect(NotionPageID.normalize(raw) == expected, "raw ID should normalize")
        let url = "https://www.notion.so/Work-Record-\(raw)?pvs=4"
        try expect(NotionPageID.normalize(url) == expected, "URL ID should normalize without query contamination")
        try expect(NotionPageID.normalize("not-a-page") == nil, "invalid IDs should fail")
    },
    TestCase("Notion GET request is correct and redaction-safe") {
        let transport = StubTransport()
        transport.responseData = try notionResponse(markdown: "hello")
        let client = NotionClient(transport: transport, baseURL: URL(string: "https://example.test")!)
        var received: Result<String, NotionError>?
        client.retrievePageMarkdown(pageID: "1234567890abcdef1234567890abcdef", token: "secret-token") { received = $0 }
        let markdown = try received?.get()
        try expect(markdown == "hello", "client should parse markdown")
        let request = try transport.requests.first.unwrap("request should be sent")
        try expect(request.httpMethod == "GET", "retrieve should use GET")
        try expect(request.url?.path.hasSuffix("/markdown") == true, "retrieve path should target markdown")
        try expect(request.timeoutInterval == NotionClient.requestTimeout, "Notion requests should have a bounded timeout")
        try expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token", "token should be in the authorization header")
        try expect(request.value(forHTTPHeaderField: "Notion-Version") == NotionClient.apiVersion, "API version should be explicit")
    },
    TestCase("Notion PATCH sends replace_content") {
        let transport = StubTransport()
        transport.responseData = try notionResponse(markdown: "updated")
        let client = NotionClient(transport: transport, baseURL: URL(string: "https://example.test")!)
        var received: Result<String, NotionError>?
        client.replacePageMarkdown(pageID: "1234567890abcdef1234567890abcdef", token: "token", markdown: "body") { received = $0 }
        let markdown = try received?.get()
        try expect(markdown == "updated", "client should parse update response")
        let request = try transport.requests.first.unwrap("request should be sent")
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        try expect(request.httpMethod == "PATCH", "replace should use PATCH")
        try expect(body?["type"] as? String == "replace_content", "replace payload should use replace_content")
        let replacement = body?["replace_content"] as? [String: Any]
        try expect(replacement?["new_str"] as? String == "body", "replace payload should contain markdown")
    },
    TestCase("Notion API errors are actionable") {
        let transport = StubTransport()
        transport.statusCode = 429
        transport.headers = ["Retry-After": "4"]
        transport.responseData = Data()
        let client = NotionClient(transport: transport, baseURL: URL(string: "https://example.test")!)
        var received: Result<String, NotionError>?
        client.retrievePageMarkdown(pageID: "1234567890abcdef1234567890abcdef", token: "token") { received = $0 }
        guard case let .failure(error)? = received else { throw TestFailure.message("429 should fail") }
        try expect(error == .http(status: 429, retryAfter: 4), "Retry-After should be retained")
    },
    TestCase("Notion API error codes have localized guidance") {
        let cases = [
            ("unauthorized", "Token 无效"),
            ("restricted_resource", "没有所需权限"),
            ("object_not_found", "尚未授权"),
            ("rate_limited", "稍后重试")
        ]
        for (code, expected) in cases {
            let transport = StubTransport()
            transport.statusCode = 400
            transport.responseData = try JSONSerialization.data(withJSONObject: [
                "code": code,
                "message": "server detail"
            ])
            let client = NotionClient(transport: transport, baseURL: URL(string: "https://example.test")!)
            var received: Result<String, NotionError>?
            client.retrievePageMarkdown(pageID: "1234567890abcdef1234567890abcdef", token: "token") { received = $0 }
            guard case let .failure(error)? = received else { throw TestFailure.message("\(code) should fail") }
            try expect(error.description.contains(expected), "\(code) should be actionable in Chinese")
        }
    },
    TestCase("common Notion HTTP failures remain distinguishable") {
        for status in [401, 403, 404, 409, 500, 503] {
            let transport = StubTransport()
            transport.statusCode = status
            let client = NotionClient(transport: transport, baseURL: URL(string: "https://example.test")!)
            var received: Result<String, NotionError>?
            client.retrievePageMarkdown(pageID: "1234567890abcdef1234567890abcdef", token: "token") { received = $0 }
            guard case let .failure(error)? = received else {
                throw TestFailure.message("HTTP \(status) should fail")
            }
            try expect(error == .http(status: status, retryAfter: nil), "HTTP \(status) should remain distinguishable")
        }
    },
    TestCase("Keychain round-trip uses an isolated test service") {
        let account = "test-\(UUID().uuidString)"
        let store = KeychainSecretStore(service: "dev.sealdot.LocalNote.tests.\(UUID().uuidString)")
        defer { try? store.delete(account: account) }
        try store.save("temporary-secret", account: account)
        let saved = try store.read(account: account)
        try expect(saved == "temporary-secret", "Keychain should return the saved secret")
        try store.delete(account: account)
        let deleted = try store.read(account: account)
        try expect(deleted == nil, "Keychain delete should remove the secret")
    },
    TestCase("ten years of history do not affect direct day loading", performance: true) {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileDayStore(rootURL: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: nil)
        for index in 0..<3650 {
            let url = root.appendingPathComponent("history-\(index).json")
            try Data("garbage".utf8).write(to: url)
        }
        let today = DayDocument(dateKey: "2026-08-13", items: [OutlineItem(text: "today")])
        try store.save(today)
        let start = Date()
        let loaded = try store.load(dateKey: today.dateKey)
        let elapsed = Date().timeIntervalSince(start)
        try expect(loaded.items.first?.text == "today", "today should load")
        try expect(elapsed < 1, "direct day load should not scan history")
    },
    TestCase("two thousand rows encode and decode linearly", performance: true) {
        let items = (0..<2000).map { index in
            OutlineItem(depth: min(index % 4, 3), kind: index % 5 == 0 ? .checkbox : .numbered, text: "row \(index)")
        }
        let document = DayDocument(dateKey: "2026-08-13", items: items)
        let start = Date()
        let markdown = MarkdownCodec.encode(document)
        let decoded = MarkdownCodec.decode(markdown, dateKey: document.dateKey)
        let elapsed = Date().timeIntervalSince(start)
        try expect(decoded.items.count == 2000, "all rows should round-trip")
        try expect(elapsed < 2, "2,000 rows should complete within smoke-test budget")
    }
] + applicationTests + dataArchiveTests() + journalCoreTests()

extension Optional {
    func unwrap(_ message: String) throws -> Wrapped {
        guard let value = self else { throw TestFailure.message(message) }
        return value
    }
}

#if LOCAL_NOTE_DIRECT_TESTS
// Native desktop interaction is opt-in, including when running the full regression suite.
if let mode = CommandLine.arguments.dropFirst().first, mode.hasPrefix("--desktop-") {
    runDesktopChecks(mode)
}
#endif

let performanceOnly = CommandLine.arguments.contains("--performance")
let background = CommandLine.arguments.contains("--background")
let selected = tests.filter { (!performanceOnly || $0.isPerformance) && (!background || !$0.needsWindow) }
var failures = 0
let suiteStart = Date()

for test in selected {
    do {
        try test.body()
        print("✓ \(test.name)")
    } catch {
        failures += 1
        print("✗ \(test.name): \(error)")
    }
}

let elapsed = String(format: "%.3f", Date().timeIntervalSince(suiteStart))
print("\n\(selected.count - failures)/\(selected.count) tests passed in \(elapsed)s")
if failures > 0 { exit(1) }
