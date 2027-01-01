import Foundation
#if canImport(LocalNoteCore)
import LocalNoteCore
#endif

private func journalFixture(_ key: String) -> DayDocument {
    DayDocument(dateKey: key, items: [
        OutlineItem(text: "灰度发布", checked: true),
        OutlineItem(depth: 1, text: "核对名单", checked: true),
        OutlineItem(depth: 1, text: "确认上线时间"),
        OutlineItem(depth: 1, kind: .text, text: "私密备注"),
        OutlineItem(depth: 1, kind: .numbered, text: "Steps"),
        OutlineItem(kind: .bullet, text: "保留旧入口"),
        OutlineItem(text: "历史已划线", manualStrikethrough: true),
        OutlineItem(text: "   ")
    ], fileID: UUID())
}

func journalCoreTests() -> [TestCase] {
    [
        TestCase("A05 W01 civil weeks, leap day, cross-year and DST") {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
            let days = DateKey.week(of: "2027-01-03", calendar: calendar)
            try expect(days.first == "2026-12-28" && days.last == "2027-01-03", "Monday through Sunday")
            try expect(DateKey.weekTitle(days).contains("2027/"), "cross-year end visible")
            try expect(DateKey.week(of: "2026-03-08", calendar: calendar).first == "2026-03-02", "spring forward")
            try expect(DateKey.week(of: "2026-11-01", calendar: calendar).last == "2026-11-01", "fall back")
            try expect(DateKey.isValid("2028-02-29") && !DateKey.isValid("2027-02-29"), "no date normalization")
        },
        TestCase("W02 W03 mixed tasks, ancestor disclosure, privacy and future plans") {
            let day = journalFixture("2026-12-18")
            let next = DayDocument(dateKey: "2026-12-19", items: [OutlineItem(text: "安排事项")])
            let review = WeekReview(dates: DateKey.week(of: day.dateKey), today: day.dateKey,
                                    days: [day.dateKey: .saved(day), next.dateKey: .saved(next)])
            try expect(review.filtered(.all).count == 8, "empty rows omitted")
            try expect(review.filtered(.checked).count == 2, "checked only")
            try expect(review.filtered(.pending).map(\.item.text) == ["确认上线时间"], "unchecked child survives checked parent")
            try expect(review.filtered(.notes).count == 3, "all three non-task types")
            let selected = Set(review.rows[1...2].map(\.id))
            let report = review.report(selected: selected, titles: true, markdown: true)
            try expect(report == "## 12/14–12/20 工作回顾\n### 12/18 周五\n- 灰度发布\n  - [x] 核对名单\n  - [ ] 确认上线时间", "exact shared content")
            let plain = review.report(selected: selected, titles: false, markdown: false)
            try expect(!plain.contains("灰度") && !plain.contains("私密") && !plain.contains("[x]"), "private paths omitted")
            try expect(review.report(selected: [review.rows.last!.id], titles: false, markdown: true).contains(" · 安排"), "explicit plans marked")
        },
        TestCase("S02 case-insensitive literal search with paths and one result per row") {
            var doc = journalFixture("2026-12-18")
            doc.items.append(OutlineItem(text: "one.*ONE.*", checked: true))
            let result = JournalRow.rows(in: doc, matching: "steps")
            try expect(result.count == 1 && result[0].path == "灰度发布", "parent and numbered text")
            try expect(JournalRow.rows(in: doc, matching: ".*").count == 1, "literal, no regex")
            try expect(JournalRow.rows(in: doc, matching: "已划线").count == 1, "strike still searchable")
        },
        TestCase("C02 C03 explicit descendants, headings, duplicates and independent paste") {
            var source = journalFixture("2026-12-18")
            source.items.append(OutlineItem(text: "确认上线时间"))
            let target = DayDocument(dateKey: "2026-12-21", fileID: UUID())
            let child = source.items[2]
            let plan = CarryPlan(source: source, target: target, selected: [child.id, source.items.last!.id],
                                 edits: [child.id: "明天确认"])
            try expect(plan.taskCount == 2 && plan.additions.map(\.text) == ["灰度发布", "明天确认", "确认上线时间"],
                       "same title remains independent, private notes excluded")
            try expect(plan.additions.first?.kind == .text && plan.additions[1].id != child.id, "heading, new identity")
            var pasted = DayDocument(dateKey: target.dateKey, items: [OutlineItem()])
            let id = pasted.items[0].id
            _ = OutlineEditor.paste(plan.additions, in: &pasted, replacing: id, utf16Range: NSRange(location: 0, length: 0))
            try expect(pasted.items.allSatisfy { $0.origin == nil }, "ordinary paste must detach")
            source.items[0].checked = false
            let combined = CarryPlan(source: source, target: target, selected: [child.id, source.items[0].id, source.items[4].id])
            try expect(combined.additions.map(\.kind) == [.checkbox, .checkbox, .numbered], "one selected parent plus explicit explanation")
        },
        TestCase("W06 C04 source chains survive disk, no double counting or future leakage") {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let store = FileDayStore(rootURL: root)
            let friday = journalFixture("2026-12-18")
            var monday = DayDocument(dateKey: "2026-12-21", fileID: UUID())
            monday.items = CarryPlan(source: friday, target: monday, selected: [friday.items[2].id]).additions
            var tuesday = DayDocument(dateKey: "2026-12-22", fileID: UUID())
            tuesday.items = CarryPlan(source: monday, target: tuesday, selected: [monday.items[1].id]).additions
            tuesday.items[1].checked = true
            try store.save(tuesday)
            let persisted = try FileDayStore(rootURL: root).load(dateKey: tuesday.dateKey)
            let repeated = CarryPlan(source: friday, target: persisted, selected: [friday.items[2].id])
            try expect(repeated.taskCount == 0 && repeated.duplicates.count == 1, "dedupe by root across restarts")
            try expect(persisted.items.last?.origin?.source.itemID == monday.items[1].id, "direct provenance retained")
            let days: [String: JournalDay] = [monday.dateKey: .saved(monday), tuesday.dateKey: .saved(persisted)]
            let review = WeekReview(dates: DateKey.week(of: monday.dateKey), today: tuesday.dateKey, days: days)
            try expect(review.filtered(.pending).isEmpty, "latest state suppresses previous pending entry")
            let latest = try review.rows.last.unwrap("Tuesday continuation")
            try expect(review.history(of: latest).map(\.dateKey) == [monday.dateKey, tuesday.dateKey],
                       "history is grouped in date order by stable root")
            let prior = WeekReview(dates: review.dates, today: monday.dateKey, days: days)
            try expect(prior.filtered(.pending).count == 1, "tomorrow cannot rewrite today")
        },
        TestCase("C05 legacy files and regenerated identities never guess a link") {
            let json = #"{"dateKey":"2026-12-18","fileID":"00000000-0000-0000-0000-000000000001","items":[{"text":"legacy","kind":"checkbox"}],"updatedAt":0}"#
            let legacy = try JSONDecoder().decode(DayDocument.self, from: Data(json.utf8))
            let target = DayDocument(dateKey: "2026-12-21", fileID: UUID())
            let plan = CarryPlan(source: legacy, target: target, selected: [legacy.items[0].id])
            try expect(plan.copyOnly && plan.additions.first?.origin == nil, "generated identity not a source")
            var remote = journalFixture(legacy.dateKey)
            remote.rebuiltIdentities = true
            let copied = CarryPlan(source: remote, target: target, selected: [remote.items[2].id])
            try expect(copied.copyOnly && copied.additions.last?.origin == nil, "rebuilt remote row")
        }
    ]
}

#if LOCAL_NOTE_DIRECT_TESTS
import AppKit
import SwiftUI

func journalAppTests() -> [TestCase] {
    [
        TestCase("W04 exact edited text in each format on an isolated native pasteboard") {
            var draft = WeekDraft()
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            draft.output = ["## 上周回顾\n\n- [x] 发布 👩🏽‍💻  \n", "  手改内容\n第二行\t末尾  "]
            try expect(draft.copyCurrent(to: board) && board.string(forType: .string) == draft.output[0] &&
                       board.pasteboardItems?.count == 1 && draft.unsent, "Markdown verbatim, plain text still unsent")
            draft.plain = true
            try expect(draft.copyCurrent(to: board) && board.string(forType: .string) == draft.output[1] &&
                       !draft.unsent, "plain text verbatim without inferred headings or metadata")
            draft.output[1] += "\n新增"
            try expect(draft.unsent, "keep quit protection on edits after copy")
            draft.plain = false
            let before = board.changeCount
            draft.output[0] = "  \n"
            try expect(!draft.copyCurrent(to: board) && board.changeCount == before, "empty copy cannot clear clipboard")
        },
        TestCase("W03 W04 W05 read only week, draft roundtrip and stale selection") {
            let transport = StubTransport()
            let fixture = try appFixture(transport: transport)
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let model = fixture.model
            let key = "2026-12-18"
            let doc = journalFixture(key)
            try fixture.dayStore.save(doc)
            try fixture.dayStore.save(DayDocument(dateKey: "2026-12-15"))
            let bad = try fixture.dayStore.fileURL(dateKey: "2026-12-16")
            try Data("bad".utf8).write(to: bad)
            model.navigate(to: "2026-12-17")
            let active = try model.addItem().unwrap("draft line")
            model.changeKind(id: active, kind: .text)
            model.updateText(id: active, text: "手动记录")
            model.openJournal(.review, calendar: true)
            let session = model.journal
            try expect(waitUntil { !session.scanning }, "finish weekly read")
            try expect(session.week.days[model.dateKey]?.label == "草稿", "live memory wins")
            try expect(session.week.days["2026-12-14"] == .missing, "missing")
            try expect(session.week.days["2026-12-15"]?.label == "已保存的空日", "valid empty")
            try expect(session.week.days["2026-12-16"] == .unreadable, "unreadable")
            try expect(session.draft.selected.isEmpty && transport.requests.isEmpty, "read never shares or syncs")
            let match = try session.week.filtered(.pending).first.unwrap("pending child")
            session.draft.selected[match.id] = match
            session.filter = .pending
            session.draft.generate(session.week)
            session.draft.output[0] += "\n手改内容"
            let manual = session.draft.output[0]
            session.draft.plain = true
            try expect(!session.draft.output[1].contains("手改内容") && session.inProgress, "independent formats")
            model.locate(match)
            try expect(model.dateKey == key && model.locatedID == match.item.id, "locate original")
            model.updateText(id: match.item.id, text: "已变化")
            model.returnToJournal()
            try expect(waitUntil { !session.scanning }, "re-read")
            try expect(session.filter == .pending && session.hasChangedSelection && session.draft.output[0] == manual, "do not overwrite edits")
            session.verifySelection()
            try expect(!session.hasChangedSelection, "recheck")
            model.closeJournal()
            model.openJournal(.review)
            try expect(waitUntil { !session.scanning } && session.draft.output[0] == manual, "retained in process")
        },
        TestCase("S01 S02 S03 S04 cancelled search, boundary, draft, unreadable, locate and return") {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let model = fixture.model, session = model.journal
            let key = model.todayKey
            for n in [-90, -89, 1] {
                try fixture.dayStore.save(journalFixture(DateKey.adding(days: n, to: key)!))
            }
            let bad = try fixture.dayStore.fileURL(dateKey: DateKey.adding(days: -1, to: key)!)
            try Data("bad".utf8).write(to: bad)
            let id = try model.addItem().unwrap("today")
            model.updateText(id: id, text: "Steps steps")
            model.openJournal(.search)
            try expect(!session.scanning && session.results.isEmpty, "empty search does no work")
            session.query = "旧入口"
            session.search(model: model)
            session.query = "STEPS"
            session.search(model: model, immediate: true)
            try expect(waitUntil { !session.scanning }, "search drained")
            try expect(session.results.count == 2 && session.results.first?.item.id == id, "inclusive 90 day boundary and draft")
            try expect(session.unread.count == 1, "report partial results")
            session.allDates = true
            session.search(model: model, immediate: true)
            try expect(waitUntil { !session.scanning } && session.results.count == 4, "all dates")
            try expect(session.results.last!.dateKey > key, "future last")
            let hit = session.results[1]
            model.locate(hit)
            try expect(model.locatedID == hit.item.id && model.dateKey == hit.dateKey, "jump to result")
            model.returnToJournal()
            // An empty opening day can be re-created by navigation and invalidate
            // the SwiftUI document in the same event as the Return key.
            session.search(model: model, immediate: true, restore: true)
            try expect(waitUntil { !session.scanning } && session.cursor == 1 && session.query == "STEPS", "return with cursor")
            try fixture.dayStore.save(journalFixture(hit.dateKey))
            model.locate(hit)
            try expect(model.journalPage == .search && model.dateKey == key, "must not navigate to a same-text replacement")
            session.search(model: model, immediate: true)
            model.closeJournal()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            try expect(session.results.isEmpty && !session.scanning, "late delivery detached")
        },
        TestCase("C01 C02 C03 C04 C06 selective carry, concurrent quick capture, one undo and redo") {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let model = fixture.model
            let now = DateKey.date(from: "2026-12-21")!
            model.prepareForOpen(now: now)
            let source = journalFixture("2026-12-18")
            let task = source.items[2].id
            try fixture.dayStore.save(source)
            let path = try fixture.dayStore.fileURL(dateKey: source.dateKey)
            let before = try Data(contentsOf: path)
            model.openJournal(.carry)
            try expect(model.journal.carry?.source == source.dateKey && model.journal.carry?.selected.isEmpty == true, "skip empty weekend")
            model.journal.carry?.selected.insert(task)
            model.journal.carry?.edits[task] = "改写后"
            let quick = OutlineItem(text: "quick")
            try model.appendToday([quick], target: model.todayKey, expected: nil, showToday: false, now: now)
            model.commitCarry(now: now)
            try expect(model.document.items.count == 1 && model.journalPage == .carry, "review changed target")
            model.commitCarry(now: now)
            try expect(model.document.items.map(\.text) == ["quick", "灰度发布", "改写后"], "append over latest version")
            try expect(model.undo() && model.document.items == [quick], "undo entire carry")
            try expect(model.redo() && model.document.items.count == 3 && model.flushSave(), "redo entire carry")
            model.openJournal(.carry)
            try expect(model.journal.carry?.plan?.duplicates[task] != nil, "renamed row deduped")
            let old = try Data(contentsOf: path)
            try expect(old == before, "source bytes unchanged")
            try fixture.dayStore.save(DayDocument(dateKey: "2026-12-20", items: [OutlineItem(kind: .text, text: "周末")]))
            model.refreshCarry()
            try expect(model.journal.carry?.source == "2026-12-20" && model.journal.carry?.plan?.taskCount == 0, "keep notes-only weekend")
            let weekend = try fixture.dayStore.fileURL(dateKey: "2026-12-20")
            try Data("broken".utf8).write(to: weekend)
            model.refreshCarry()
            try expect(model.journal.carry?.unread == ["2026-12-20"] && model.journal.carry?.source == source.dateKey,
                       "surface a corrupt weekend while suggesting the most recent readable day")
            let older = journalFixture("2026-11-30")
            try fixture.dayStore.save(older)
            model.refreshCarry(key: older.dateKey)
            try expect(model.journal.carry?.source == older.dateKey && model.journal.carry?.rows.contains(where: { $0.pending }) == true,
                       "explicit source beyond fourteen days")
            model.navigate(to: source.dateKey)
            model.openCarry(from: task)
            try expect(model.journal.carry?.selected == [task], "context action preselects exactly one task")
        },
        TestCase("C05 C06 post-preview changes and midnight block writing") {
            let fixture = try appFixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let model = fixture.model
            let today = model.todayKey
            let key = DateKey.adding(days: -1, to: today)!
            var source = journalFixture(key)
            try fixture.dayStore.save(source)
            model.openJournal(.carry)
            model.journal.carry?.selected.insert(source.items[2].id)
            source.items[2].text = "外部修改"
            try fixture.dayStore.save(source)
            model.commitCarry()
            try expect(model.document.items.isEmpty && model.journal.carry?.rows[2].item.text == "外部修改", "source changed")
            let tomorrow = DateKey.date(from: DateKey.adding(days: 1, to: today)!)!
            model.commitCarry(now: tomorrow)
            try expect(model.document.items.isEmpty && model.journalPage == .carry, "midnight requires confirmation")
        },
        TestCase("Joint 1 W03 S04 C03 private parent, explicit carry, search and exact weekly share") {
            let f = try appFixture()
            defer { try? FileManager.default.removeItem(at: f.root) }
            let model = f.model, session = model.journal
            let monday = DateKey.date(from: "2026-12-21")!
            model.prepareForOpen(now: monday)
            var friday = journalFixture("2026-12-18")
            friday.items[0].text = "机密项目"
            let task = friday.items[2]
            try f.dayStore.save(friday)
            let url = try f.dayStore.fileURL(dateKey: friday.dateKey)
            let before = try Data(contentsOf: url)
            model.openJournal(.carry)
            session.carry?.selected.insert(task.id)
            model.commitCarry(now: monday)
            try expect(model.document.items.map(\.text) == ["机密项目", task.text], "do not carry a sibling note")
            session.query = task.text
            model.openJournal(.search)
            try expect(waitUntil { !session.scanning } && session.results.count == 2, "original and continuation")
            let hit = try session.results.last.unwrap("Friday search result")
            model.locate(hit)
            try expect(model.dateKey == friday.dateKey && model.locatedID == task.id, "exact source")
            model.returnToJournal()
            try expect(waitUntil { !session.scanning } && session.cursor == 1, "return to original hit")
            model.closeJournal()
            model.openJournal(.review)
            session.readWeek(friday.dateKey, model: model)
            try expect(waitUntil { !session.scanning }, "load previous week")
            session.draft.selected[hit.id] = hit
            session.draft.includeTitles = false
            session.draft.generate(session.week)
            let after = try Data(contentsOf: url)
            try expect(before == after && session.draft.output[0] == "## 12/14–12/20 工作回顾\n### 12/18 周五\n- [ ] 确认上线时间",
                       "share body must contain no ID, private title or note and never change Friday")
        },
        TestCase("Joint 2 Q04 C06 midnight with a pending sync, failed disk write and two drafts", body: testCaptureAndCarryAtMidnight),
        TestCase("Q05 delayed remote response does not erase quick addition") {
            let transport = DelayedTransport()
            let fixture = try appFixture(transport: transport, pageID: "0123456789abcdef0123456789abcdef", token: "isolated")
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            let model = fixture.model
            model.syncNow()
            let key = model.todayKey
            try model.submitQuickCapture(id: UUID(), text: "keep me", kind: .text, dateKey: key)
            try transport.succeedNext(markdown: "## \(key)\n- [ ] outdated")
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            try expect(model.document.items.map(\.text) == ["keep me"] && transport.requests.count == 1, "late GET rejected")
            let disk = try fixture.dayStore.load(dateKey: key)
            try expect(disk.items.map(\.text) == ["keep me"], "quick append persisted")
        }
    ]
}
#endif
