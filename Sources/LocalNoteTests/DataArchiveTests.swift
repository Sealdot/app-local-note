import Foundation
#if canImport(LocalNoteCore)
import LocalNoteCore
#endif

private let archiveFM = FileManager.default

@discardableResult
private func archiveRejects(_ action: () throws -> Void) throws -> Error {
    do { try action() }
    catch { return error }
    throw TestFailure.message("Expected archive operation to be rejected")
}

private struct ArchiveFixture {
    let root: URL
    var source: URL { root.appendingPathComponent("source") }
    var local: URL { root.appendingPathComponent("local") }
    var donor: DataArchive { DataArchive(rootURL: source) }
    var archive: DataArchive { DataArchive(rootURL: local) }
    var sourceStore: FileDayStore { FileDayStore(rootURL: source.appendingPathComponent("days")) }
    var localStore: FileDayStore { FileDayStore(rootURL: local.appendingPathComponent("days")) }
    var sync: SyncSnapshotStore { SyncSnapshotStore(rootURL: local.appendingPathComponent("sync")) }

    init() throws {
        root = try temporaryDirectory()
        try archiveFM.createDirectory(at: sourceStore.rootURL, withIntermediateDirectories: true)
        try archiveFM.createDirectory(at: localStore.rootURL, withIntermediateDirectories: true)
    }

    func cleanup() { try? archiveFM.removeItem(at: root) }

    func sample(_ key: String, _ text: String = "跨年核对") -> DayDocument {
        DayDocument(dateKey: key, items: [OutlineItem(text: text)], fileID: UUID())
    }

    func backup() throws -> URL {
        try donor.backup(in: root, appVersion: "0.4.0", now: fixedDate)
    }

    func bytes(_ key: String) throws -> Data? {
        let file = try localStore.fileURL(dateKey: key)
        return archiveFM.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
    }
}

func dataArchiveTests() -> [TestCase] {
    var tests: [TestCase] = [
        TestCase("D01 Markdown includes the whole outline in a closed date range, with exact counts and no overwrite") {
            let f = try ArchiveFixture()
            defer { f.cleanup() }
            let range = "2026-12-29"..."2027-01-03"
            var day = f.sample("2026-12-31")
            day.items.append(OutlineItem(depth: 1, kind: .numbered, text: "1 [文件] \\ ~", manualStrikethrough: true))
            day.items.append(OutlineItem(depth: 2, text: "已完成", checked: true))
            try f.localStore.save(day)
            try f.localStore.save(f.sample("2027-01-02", "  \n"))
            try f.localStore.save(f.sample("2027-01-03"))
            try Data([0xff]).write(to: f.localStore.fileURL(dateKey: "2026-12-30"))
            let draft = f.sample("2026-12-29")
            let preview = try f.archive.markdown(range: range, draft: draft)
            try expect(preview.directory == nil && preview.written == 3 && preview.missing == 1, "use draft in preview only")
            try archiveRejects { _ = try f.archive.markdown(range: range, in: f.root, draft: draft) }
            let result = try f.archive.markdown(range: range, in: f.root)
            try expect(result.total == 6 && result.written == 2 && result.empty == 1 && result.missing == 2 &&
                       result.errors.count == 1 && result.unprocessed == 0, "all six calendar days accounted for")
            let path = result.directory!.appendingPathComponent("2026-12-31.md")
            let markdown = try String(contentsOf: path, encoding: .utf8)
            try expect(markdown == MarkdownCodec.encode(day), "export identical to single-day Markdown")
            try Data("preserve".utf8).write(to: path)
            let next = try f.archive.markdown(range: range, in: f.root)
            let untouched = try Data(contentsOf: path)
            try expect(next.directory != result.directory && untouched == Data("preserve".utf8), "create a unique folder")
            let cancelled = Progress()
            cancelled.cancel()
            let partial = try f.archive.markdown(range: range, in: f.root, progress: cancelled)
            try expect(partial.unprocessed == 6 && partial.written == 0, "report cancelled work")
        },
        TestCase("D02 backup retains original day bytes and publishes no partial backups") {
            let f = try ArchiveFixture()
            defer { f.cleanup() }
            let legacy = Data(#"{"dateKey":"2026-12-18","items":[{"text":"旧版"}],"updatedAt":"2026-12-18T01:00:00Z"}"#.utf8)
            try legacy.write(to: f.sourceStore.fileURL(dateKey: "2026-12-18"))
            try f.sourceStore.save(DayDocument(dateKey: "2026-12-19"))
            var day = f.sample("2026-12-21")
            let source = RowReference(dateKey: "2026-12-17", fileID: UUID(), itemID: UUID())
            day.items[0].origin = CarryOrigin(source: source, root: source)
            try f.sourceStore.save(day)
            try Data("excluded".utf8).write(to: f.source.appendingPathComponent("preferences.json"))
            let snapshot = SyncSnapshotStore(rootURL: f.source.appendingPathComponent("sync"))
            try snapshot.save(SyncSnapshot(dateKey: day.dateKey, baseMarkdown: "excluded"))
            try snapshot.backUpConflict(local: day, remoteSection: "excluded")
            let folder = try f.backup()
            let output = try archiveFM.contentsOfDirectory(atPath: folder.path).sorted()
            try expect(output == ["days", "manifest.json"], "portable backup excludes config, sync and conflict data")
            let preview = try f.archive.preview(folder)
            try expect(preview.additions.count == 3, "backup includes empty day")
            for key in preview.additions {
                let before = try Data(contentsOf: f.sourceStore.fileURL(dateKey: key))
                let after = try Data(contentsOf: folder.appendingPathComponent("days/\(key).json"))
                try expect(before == after, "do not re-encode old files or lose carry identity")
            }
            let cancelled = Progress()
            try archiveRejects {
                _ = try f.donor.backup(in: f.root, appVersion: "test", progress: cancelled) { _ in cancelled.cancel() }
            }
            try archiveRejects {
                _ = try f.donor.backup(in: f.root, appVersion: "test") { _ in throw CocoaError(.fileWriteOutOfSpace) }
            }
            try archiveRejects {
                _ = try f.donor.backup(in: f.root, appVersion: "test") { step in
                    if case .copying("2026-12-18") = step { try f.sourceStore.save(f.sample("2026-12-18")) }
                }
            }
            try Data([0xff]).write(to: f.sourceStore.fileURL(dateKey: "2026-12-22"))
            try archiveRejects { _ = try f.backup() }
            let folders = try archiveFM.contentsOfDirectory(atPath: f.root.path)
            try expect(folders.count == 3, "only the verified backup is published; temporary outputs removed")
        },
        TestCase("D03 reject invalid manifest, dates, paths, links, content and hashes before changing local data") {
            let f = try ArchiveFixture()
            defer { f.cleanup() }
            let key = "2026-12-21"
            try f.sourceStore.save(f.sample(key))
            try f.localStore.save(f.sample(key, "原记录"))
            let local = try f.bytes(key)
            let folder = try f.backup()
            let manifest = folder.appendingPathComponent("manifest.json")
            let original = try Data(contentsOf: manifest)
            let file = folder.appendingPathComponent("days/\(key).json")
            let bytes = try Data(contentsOf: file)
            let partial = f.root.appendingPathComponent("incomplete.partial")
            try archiveFM.copyItem(at: folder, to: partial)
            try archiveRejects { _ = try f.archive.preview(partial, progress: Progress(totalUnitCount: 1)) }
            func reject(_ edit: (inout [String: Any], inout [[String: Any]]) -> Void) throws {
                var value = try JSONSerialization.jsonObject(with: original) as! [String: Any]
                var entries = value["entries"] as! [[String: Any]]
                edit(&value, &entries)
                value["entries"] = entries
                try JSONSerialization.data(withJSONObject: value).write(to: manifest)
                try archiveRejects { _ = try f.archive.preview(folder) }
                try original.write(to: manifest)
            }
            try reject { manifest, _ in manifest["formatVersion"] = 100 }
            try reject { manifest, entries in entries += entries; manifest["dayCount"] = 2 }
            try reject { _, entries in entries[0]["dateKey"] = "2026-02-29" }
            try reject { _, entries in entries[0]["path"] = "../days/\(key).json" }
            try reject { _, entries in entries[0]["byteCount"] = -1 }
            try reject { _, entries in entries[0]["sha256"] = String(repeating: "0", count: 64) }
            let renamed = file.deletingLastPathComponent().appendingPathComponent("2026-12-20.json")
            try archiveFM.moveItem(at: file, to: renamed)
            try reject { _, entries in
                entries[0]["dateKey"] = "2026-12-20"
                entries[0]["path"] = "days/2026-12-20.json"
            }
            try archiveRejects { _ = try f.archive.preview(folder) }
            try archiveFM.removeItem(at: renamed)
            try archiveFM.createSymbolicLink(at: file, withDestinationURL: f.sourceStore.fileURL(dateKey: key))
            try archiveRejects { _ = try f.archive.preview(folder) }
            try archiveFM.removeItem(at: file)
            try bytes.write(to: file)
            let markdown = f.root.appendingPathComponent("day.md")
            try Data("# Markdown".utf8).write(to: markdown)
            try archiveRejects { _ = try f.archive.preview(markdown) }
            try archiveFM.removeItem(at: manifest)
            try archiveRejects { _ = try f.archive.preview(folder) }
            let remaining = try f.bytes(key)
            try expect(local == remaining && !f.archive.needsReview(dateKey: key), "preview must not mutate local data or sync")
        },
        TestCase("D04 raw comparison preserves six local states and defaults only to missing days") {
            let f = try ArchiveFixture()
            defer { f.cleanup() }
            let keys = (14...19).map { "2026-12-\($0)" }
            for key in keys.dropLast() { try f.sourceStore.save(f.sample(key)) }
            try archiveFM.copyItem(at: f.sourceStore.fileURL(dateKey: keys[1]), to: f.localStore.fileURL(dateKey: keys[1]))
            try f.localStore.save(f.sample(keys[2])) // Same text, different IDs.
            try f.localStore.save(DayDocument(dateKey: keys[3]))
            try Data([0xff, 0x00]).write(to: f.localStore.fileURL(dateKey: keys[4]))
            try f.localStore.save(f.sample(keys[5]))
            let previous = try keys.map(f.bytes)
            let plan = try f.archive.preview(f.backup())
            try expect(plan.days.map(\.state) == [.missing, .identical, .different, .different, .damaged, .localOnly],
                       "include empty, damaged and local-only files")
            let pair = try f.archive.comparison(plan, day: plan.days[2])
            try expect(pair.local == pair.backup && plan.additions == [keys[0]], "do not merge identical text with different identities")
            try archiveRejects { _ = try f.archive.restore(plan, dates: []) }
            try archiveRejects { _ = try f.archive.restore(plan, dates: [keys[5]]) }
            _ = try f.archive.restore(plan, dates: plan.additions)
            let after = try keys.map(f.bytes)
            try expect(after.first! != nil && after.dropFirst() == previous.dropFirst(), "preserve all unselected dates exactly")
        },
        TestCase("D05 staging failure or stale comparison cannot start a replacement") {
            let f = try ArchiveFixture()
            defer { f.cleanup() }
            let first = "2026-12-18", last = "2026-12-21"
            try f.sourceStore.save(f.sample(first))
            try f.sourceStore.save(f.sample(last))
            try Data([0xde, 0xad]).write(to: f.localStore.fileURL(dateKey: first))
            let plan = try f.archive.preview(f.backup())
            try archiveRejects {
                _ = try f.archive.restore(plan, dates: [first, last]) { step in
                    if case .preparing(last) = step { throw CocoaError(.fileWriteOutOfSpace) }
                }
            }
            let old = try f.bytes(first)
            let missing = try f.bytes(last)
            try expect(old == Data([0xde, 0xad]) && missing == nil, "a partial safety copy must not modify any day")
            try f.localStore.save(f.sample(last, "另一笔写入"))
            let external = try f.bytes(last)
            try archiveRejects { _ = try f.archive.restore(plan, dates: [first, last]) }
            let now = try f.bytes(last)
            try expect(now == external && !f.archive.needsReview(dateKey: first), "reject stale preview")
        },
        TestCase("D06 rollback restores missing and damaged originals, including interrupted and failed verification") {
            let f = try ArchiveFixture()
            defer { f.cleanup() }
            let keys = ["2026-12-18", "2026-12-19", "2026-12-20"]
            for key in keys { try f.sourceStore.save(f.sample(key)) }
            let broken = Data([0x00, 0xff, 0x02])
            try broken.write(to: f.localStore.fileURL(dateKey: keys[1]))
            try f.sync.save(SyncSnapshot(dateKey: keys[0], baseMarkdown: "old snapshot"))
            let plan = try f.archive.preview(f.backup())
            let check = {
                let actual = try keys.map(f.bytes)
                try expect(actual == [nil, broken, nil], "whole batch rollback restores damaged bytes and missing state")
                try expect(f.sync.load(dateKey: keys[0])?.baseMarkdown == "old snapshot", "restore original sync snapshot")
                try expect(keys.allSatisfy { !f.archive.needsReview(dateKey: $0) }, "remove new markers on rollback")
            }
            try archiveRejects {
                _ = try f.archive.restore(plan, dates: Set(keys)) { step in
                    if case .installed(keys[2]) = step { try Data().write(to: f.localStore.fileURL(dateKey: keys[0])) }
                }
            }
            try check()
            let safety = f.local.appendingPathComponent("backups/restores")
            let offline = f.root.appendingPathComponent("unavailable")
            let error = try archiveRejects {
                _ = try f.archive.restore(plan, dates: Set(keys)) { step in
                    if case .installed(keys[1]) = step {
                        try archiveFM.moveItem(at: safety, to: offline)
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                }
            }
            guard case DataArchive.Failure.recoveryRequired = error else {
                throw TestFailure.message("incomplete rollback must leave an actionable write lock")
            }
            let reopened = DataArchive(rootURL: f.local)
            try archiveRejects { try reopened.recoverIfNeeded() }
            try archiveFM.moveItem(at: offline, to: safety)
            try reopened.recoverIfNeeded()
            try reopened.recoverIfNeeded()
            try check()
        },
        TestCase("D07 local restore quarantines old baselines and markers survive restart independently") {
            let f = try ArchiveFixture()
            defer { f.cleanup() }
            let keys = ["2026-12-18", "2026-12-21"]
            for key in keys {
                try f.sourceStore.save(f.sample(key))
                try f.sync.save(SyncSnapshot(dateKey: key, baseMarkdown: "old"))
            }
            let plan = try f.archive.preview(f.backup())
            let safety = try f.archive.restore(plan, dates: plan.additions)
            let reopened = DataArchive(rootURL: f.local)
            try reopened.recoverIfNeeded()
            for key in keys {
                try expect(f.sync.load(dateKey: key) == nil && reopened.needsReview(dateKey: key), "each day requires review")
                try expect(archiveFM.fileExists(atPath: safety.appendingPathComponent("sync/\(key).json").path),
                           "keep quarantined snapshot locally")
            }
            try reopened.clearReview(dateKey: keys[0])
            try expect(!f.archive.needsReview(dateKey: keys[0]) && f.archive.needsReview(dateKey: keys[1]), "independent review state")
        },
        TestCase("D08 a restored day invalidates previous comparisons and old search results") {
            let f = try ArchiveFixture()
            defer { f.cleanup() }
            let key = "2026-12-21"
            try f.sourceStore.save(f.sample(key, "新记录"))
            try f.localStore.save(f.sample(key, "原记录"))
            let plan = try f.archive.preview(f.backup())
            _ = try f.archive.restore(plan, dates: [key])
            try archiveRejects { _ = try f.archive.comparison(plan, day: plan.days[0]) }
            let day = try f.localStore.load(dateKey: key)
            try expect(JournalRow.rows(in: day, matching: "原记录").isEmpty &&
                       JournalRow.rows(in: day, matching: "新记录").count == 1, "search uses the newly verified outline")
        }
    ]
    #if LOCAL_NOTE_DIRECT_TESTS
    tests += archiveModelTests()
    #endif
    return tests
}

#if LOCAL_NOTE_DIRECT_TESTS
private final class ArchiveModelFixture {
    let files: ArchiveFixture
    let transport = DelayedTransport()
    let secrets = TestSecretStore()
    let suite = "dev.sealdot.LocalNote.archive-tests.\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite)!
    let key = DateKey.make(from: fixedDate)

    init() throws { files = try ArchiveFixture() }

    deinit {
        defaults.removePersistentDomain(forName: suite)
        files.cleanup()
    }

    func open() -> AppModel {
        AppModel(dayStore: files.localStore, snapshotStore: files.sync, secretStore: secrets,
                 notionClient: NotionClient(transport: transport, baseURL: URL(string: "https://example.test")!),
                 defaults: defaults, today: fixedDate, monitorsNetwork: false)
    }

    func configure(_ model: AppModel) throws {
        model.notionPageID = "1234567890abcdef1234567890abcdef"
        model.notionToken = "fixture-token"
        try expect(model.saveSettings(enableSync: true), "configure fake transport")
    }

    func install(_ model: AppModel) throws {
        try files.sourceStore.save(files.sample(key, "已恢复"))
        let plan = try model.archive.preview(files.backup())
        try model.beginArchiveRestore()
        try expect(model.writingBlocked && !model.syncEnabled, "writes and sync suspended while restoring")
        _ = try model.archive.restore(plan, dates: [key])
        model.finishArchiveRestore(changedDates: [key], recoveryError: nil)
    }

    func reply(_ text: String, until condition: () -> Bool) throws {
        try transport.succeedNext(markdown: text)
        let deadline = Date().addingTimeInterval(2)
        while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        try expect(condition(), "process delayed sync reply on main queue")
    }
}

private func archiveModelTests() -> [TestCase] {
    [
        TestCase("D05 app refuses restore with in-flight GET or invalidated but unacknowledged PATCH") {
            let fixture = try ArchiveModelFixture()
            try fixture.files.localStore.save(fixture.files.sample(fixture.key))
            let model = fixture.open()
            try fixture.configure(model)
            model.syncNow()
            try archiveRejects { try model.beginArchiveRestore() }
            try expect(model.syncEnabled && !model.writingBlocked, "no consent or lock changes before sync quiesces")
            try fixture.reply("") { fixture.transport.requests.count == 2 }
            try expect(fixture.transport.requests.last?.httpMethod == "PATCH", "a write is still outstanding")
            model.disableSync()
            try archiveRejects { try model.beginArchiveRestore() }
            try expect(!model.restoring, "ignoring a callback must not authorize restoration")
        },
        TestCase("D07 app stays paused after restart, requires comparison against empty and changed remote days") {
            let fixture = try ArchiveModelFixture()
            let original = fixture.open()
            try fixture.configure(original)
            try fixture.install(original)
            let model = fixture.open()
            model.syncNow()
            try expect(model.syncPaused && fixture.transport.requests.isEmpty, "sync consent remains paused across launches")
            try expect(model.saveSettings(enableSync: true), "manually resume")
            model.syncNow()
            try fixture.reply("") { model.syncState == .conflict }
            try expect(model.archive.needsReview(dateKey: fixture.key), "empty remote still guarded")
            model.disableSync()
            let reopened = fixture.open()
            try expect(reopened.saveSettings(enableSync: true), "manually resume after leaving a comparison unresolved")
            reopened.syncNow()
            let remote = "## \(DateKey.compact(fixture.key))\n\n- [ ] 远端修改"
            try fixture.reply(remote) { reopened.syncState == .conflict }
            try expect(fixture.transport.requests.map(\.httpMethod) == ["GET", "GET"] &&
                       reopened.document.items.first?.text == "已恢复", "no automatic remote or local replacement")
            reopened.resolveConflictUsingNotion()
            try fixture.reply(remote) { reopened.syncState == .synced }
            try expect(!reopened.archive.needsReview(dateKey: fixture.key) &&
                       reopened.document.items.first?.text == "远端修改", "explicit resolution releases only this date")
        },
        TestCase("Joint 3 D07 D08 L03 restore invalidates local history and guards the first sync after restart") {
            let f = try ArchiveModelFixture()
            let parent = OutlineItem(text: "已完", checked: true)
            let child = OutlineItem(depth: 1, text: "步骤", checked: true)
            try f.files.localStore.save(DayDocument(dateKey: f.key, items: [parent, child], fileID: UUID()))
            let model = f.open()
            try f.configure(model)
            let id = try model.addItem().unwrap("history")
            model.updateText(id: id, text: "旧条目")
            var folds = OutlineFolds()
            let session = model.outlineSession
            try expect(folds.fold(id: parent.id, in: model.document.items) && model.canUndo, "folded with undo")
            model.openJournal(.review)
            try expect(waitUntil { !model.journal.scanning }, "review available")
            let selected = try model.journal.week.rows.first.unwrap("selected task")
            model.journal.draft.selected[selected.id] = selected
            model.journal.draft.generate(model.journal.week)
            model.journal.draft.output[0] += "\n手写的结论"
            model.closeJournal()
            // The restore panel saves any dirty source and re-runs preview before it
            // takes the write lock. Only a reviewed, current plan can be installed.
            try expect(model.flushSave() && model.canUndo, "save before final preview")
            try f.install(model)
            model.openJournal(.review)
            try expect(waitUntil { !model.journal.scanning } && model.journal.draft.needsReview &&
                       model.journal.inProgress && model.journal.draft.output[0].hasSuffix("手写的结论") &&
                       model.outlineSession != session && !model.undo(), "draft protected, old folding and history invalid")
            model.journal.draft = WeekDraft() // simulate explicit discard before a normal quit
            try expect(!model.journal.inProgress, "no undelivered draft after explicit discard")
            let restarted = f.open()
            try expect(!restarted.canUndo && restarted.syncPaused && restarted.saveSettings(enableSync: true), "explicit resume")
            restarted.syncNow()
            try f.reply("") { restarted.syncState == .conflict }
            try expect(f.transport.requests.map(\.httpMethod) == ["GET"] && restarted.document.items.first?.text == "已恢复",
                       "no remote write until the restored day has been reviewed")
        },
        TestCase("D08 app keeps the edited weekly draft but drops obsolete selections, undo and outline state") {
            let fixture = try ArchiveModelFixture()
            let model = fixture.open()
            guard let item = model.addItem() else { throw TestFailure.message("test row missing") }
            model.updateText(id: item, text: "原稿")
            try expect(model.flushSave() && model.canUndo, "establish an undo history")
            let previous = model.outlineSession
            model.outlineScrollAnchor = item
            model.locatedID = item
            model.journal.draft.output[0] = "保留这段手改稿"
            model.journal.results = JournalRow.rows(in: model.document)
            model.journal.returnRow = model.journal.results.first?.id
            try fixture.install(model)
            try expect(!model.syncEnabled && !model.canUndo && !model.canRedo &&
                       model.document.items.first?.text == "已恢复", "reload without stale history or sync")
            try expect(model.outlineSession != previous && model.outlineScrollAnchor == nil && model.locatedID == nil,
                       "invalidate folded and selected rows")
            try expect(model.journal.draft.output[0] == "保留这段手改稿" && model.journal.draft.needsReview,
                       "preserve edited report and require review")
            try expect(model.journal.results.isEmpty && model.journal.returnRow == nil, "clear obsolete result anchors")
            model.journal.query = "已恢复"
            model.journal.search(model: model, immediate: true)
            let deadline = Date().addingTimeInterval(2)
            while model.journal.scanning && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            try expect(model.journal.results.map(\.item.text) == ["已恢复"], "new search reads the installed data")
        }
    ]
}
#endif
