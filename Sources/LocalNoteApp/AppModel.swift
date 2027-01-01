import Foundation
import Network
import SwiftUI
#if canImport(LocalNoteCore)
import LocalNoteCore
#endif

enum AppSyncState: Equatable {
    case notConfigured
    case idle
    case saving
    case syncing
    case synced
    case conflict
    case error(String)

    var label: String {
        switch self {
        case .notConfigured: return "未配置 Notion"
        case .idle: return "仅本地"
        case .saving: return "正在保存…"
        case .syncing: return "正在同步…"
        case .synced: return "已同步"
        case .conflict: return "发现同步冲突"
        case let .error(message): return message
        }
    }
}

final class AppModel: ObservableObject {
    private struct Configuration: Equatable {
        let pageID: String
        let token: String
    }

    private enum LocalState {
        case missing, saved, dirty, saveFailed, damagedDuringEdit, unreadable
    }

    private static let seenKey = "hasSeenLocalNotePopover"
    static let enabledPageKey = "enabledNotionPageID"
    static let tokenAccount = "notion-token"
    static let pageIDDefaultsKey = "notionPageID"

    @Published private(set) var document: DayDocument
    @Published private(set) var dateKey: String
    @Published private(set) var todayKey: String
    private var lastOpenDay: String
    @Published private var localState: LocalState = .missing
    @Published private var remoteState: AppSyncState = .notConfigured
    @Published private var enabled: Configuration?
    private var saved: Configuration

    var isReadOnly: Bool { localState == .unreadable || writingBlocked }
    var needsSave: Bool { localState == .dirty || saveFailed }
    var saveFailed: Bool { localState == .saveFailed || localState == .damagedDuringEdit }
    var damagedDuringEdit: Bool { localState == .damagedDuringEdit }
    var syncEnabled: Bool { enabled != nil }
    var syncPaused: Bool { !syncEnabled && !saved.pageID.isEmpty && !saved.token.isEmpty }
    var dataDirectory: URL { snapshotStore.rootURL.deletingLastPathComponent() }
    var syncState: AppSyncState {
        switch localState {
        case .unreadable: return .error("无法读取当天记录，已暂停写入和同步")
        case .saveFailed: return .error("本地保存失败")
        case .damagedDuringEdit: return .error("原文件无法读取，草稿未保存")
        case .dirty: return .saving
        case .missing, .saved: return remoteState
        }
    }

    @Published private(set) var appearance: AppearancePreferences
    // Text fields edit drafts. Only an explicit enable action can commit network access.
    @Published var notionPageID: String
    @Published var notionToken: String

    let dayStore: DayStoring
    let journal = JournalSession()
    let archiveSession = DataArchiveSession()
    lazy var quickCapture = QuickCaptureController(model: self, defaults: defaults)
    @Published var journalPage: JournalPage?
    @Published var locatedID: UUID?
    @Published var returningTo: JournalPage?
    @Published var outlineSession = UUID()
    @Published var archiveRecoveryError: String?
    @Published private(set) var restoring = false
    @Published var continuationNotice: String?
    var outlineScrollAnchor: UUID?
    var secondaryPage = false
    private var activeWrites = Set<UUID>()
    private var diskBaseline: DayDocument?
    var archive: DataArchive { DataArchive(rootURL: dataDirectory) }
    var writingBlocked: Bool { restoring || archiveRecoveryError != nil }
    private let snapshotStore: SyncSnapshotStore
    private let secretStore: SecretStoring
    private let notionClient: NotionClient
    private let defaults: UserDefaults
    private var saveWorkItem: DispatchWorkItem?
    private var syncWorkItem: DispatchWorkItem?
    private var requestID: UUID?
    private var syncInFlight: Bool { requestID != nil }
    private var syncRequestedWhileInFlight = false
    private var documentRevision: UInt64 = 0
    private var undoStack: [DayDocument] = []
    private var redoStack: [DayDocument] = []
    private var activeEditingItemID: UUID?
    private var syncDeferredUntilEditingEnds = false
    private let networkMonitor: NWPathMonitor?
    private var networkWasAvailable = false

    init(
        dayStore: DayStoring,
        snapshotStore: SyncSnapshotStore,
        secretStore: SecretStoring,
        notionClient: NotionClient,
        defaults: UserDefaults = .standard,
        today: Date = Date(),
        monitorsNetwork: Bool = true
    ) {
        self.dayStore = dayStore
        self.snapshotStore = snapshotStore
        self.secretStore = secretStore
        self.notionClient = notionClient
        self.defaults = defaults
        networkMonitor = monitorsNetwork ? NWPathMonitor() : nil
        let key = DateKey.make(from: today)
        dateKey = key
        todayKey = key
        lastOpenDay = key
        document = DayDocument(dateKey: key)
        let storedPageID = defaults.string(forKey: Self.pageIDDefaultsKey) ?? ""
        let storedToken = (try? secretStore.read(account: Self.tokenAccount)) ?? ""
        saved = Configuration(pageID: storedPageID, token: storedToken)
        notionPageID = storedPageID
        notionToken = storedToken
        appearance = AppearancePreferences(defaults: defaults)
        if let pageID = NotionPageID.normalize(storedPageID), !storedToken.isEmpty,
           defaults.string(forKey: Self.enabledPageKey) == pageID {
            enabled = Configuration(pageID: pageID, token: storedToken)
        }
        do { try archive.recoverIfNeeded() }
        catch {
            archiveRecoveryError = error.localizedDescription
            disableSync()
        }
        load(dateKey: key)
        if monitorsNetwork { startNetworkMonitor() }
    }

    convenience init() {
        // Never redirect working notes into a temporary directory on an I/O error.
        let manager = FileManager.default
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? manager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let root = support.appendingPathComponent("LocalNote", isDirectory: true)
        self.init(
            dayStore: FileDayStore(rootURL: root.appendingPathComponent("days", isDirectory: true)),
            snapshotStore: SyncSnapshotStore(rootURL: root.appendingPathComponent("sync", isDirectory: true)),
            secretStore: KeychainSecretStore(),
            notionClient: NotionClient()
        )
    }

    deinit {
        networkMonitor?.cancel()
    }

    func itemBinding(id: UUID) -> Binding<String> {
        Binding(
            get: { [weak self] in self?.document.items.first(where: { $0.id == id })?.text ?? "" },
            set: { [weak self] value in self?.updateText(id: id, text: value) }
        )
    }

    @discardableResult
    func addItem() -> UUID? {
        var insertedID: UUID?
        mutate { document in
            insertedID = OutlineEditor.append(to: &document)
        }
        return insertedID
    }

    @discardableResult
    func addPeer(after id: UUID) -> UUID? {
        var insertedID: UUID?
        mutate { document in
            insertedID = OutlineEditor.insertPeer(in: &document, after: id)
        }
        return insertedID
    }

    @discardableResult
    func commitItem(id: UUID, replacingUTF16Range selection: NSRange) -> UUID? {
        var insertedID: UUID?
        mutate { document in
            guard let item = document.items.first(where: { $0.id == id }) else { return }
            let textLength = item.text.utf16.count
            if selection.location < textLength || selection.length > 0 {
                insertedID = OutlineEditor.splitItem(
                    in: &document,
                    id: id,
                    replacingUTF16Range: selection
                )
            } else {
                insertedID = OutlineEditor.insertPeer(in: &document, after: id)
            }
        }
        return insertedID
    }

    func updateText(id: UUID, text: String) {
        mutate { OutlineEditor.updateText(in: &$0, id: id, text: text) }
    }

    @discardableResult
    func paste(
        items: [OutlineItem],
        replacing id: UUID,
        utf16Range selection: NSRange
    ) -> OutlinePasteResult? {
        var result: OutlinePasteResult?
        mutate { document in
            result = OutlineEditor.paste(
                items,
                in: &document,
                replacing: id,
                utf16Range: selection
            )
        }
        return result
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    @discardableResult
    func undo() -> Bool {
        guard !isReadOnly, let previous = undoStack.popLast() else { return false }
        redoStack.append(document)
        restoreFromHistory(previous)
        return true
    }

    @discardableResult
    func redo() -> Bool {
        guard !isReadOnly, let next = redoStack.popLast() else { return false }
        undoStack.append(document)
        restoreFromHistory(next)
        return true
    }

    func beginEditing(id: UUID) {
        guard activeEditingItemID != id else { return }
        activeEditingItemID = id
        documentRevision &+= 1
        if syncInFlight { syncDeferredUntilEditingEnds = true }
    }

    func endEditing(id: UUID) {
        guard activeEditingItemID == id else { return }
        endEditingSession()
    }

    func endEditingSession() {
        activeEditingItemID = nil
        if syncDeferredUntilEditingEnds {
            syncDeferredUntilEditingEnds = false
            scheduleSync()
        }
    }

    func toggleCompletion(id: UUID) {
        mutate { OutlineEditor.toggleCompletion(in: &$0, id: id) }
    }

    func toggleStrike(id: UUID) {
        mutate { OutlineEditor.toggleManualStrike(in: &$0, id: id) }
    }

    func toggleStrike(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        mutate { document in
            let selectedItems = document.items.filter { ids.contains($0.id) }
            guard !selectedItems.isEmpty else { return }
            let shouldStrike = !selectedItems.allSatisfy(\.manualStrikethrough)
            OutlineEditor.setManualStrike(in: &document, ids: ids, enabled: shouldStrike)
        }
    }

    func indent(id: UUID) {
        mutate { document in
            guard let index = document.items.firstIndex(where: { $0.id == id }) else { return }
            let original = document.items[index]
            OutlineEditor.indent(in: &document, id: id)
            guard document.items[index].depth > original.depth,
                  original.kind == .checkbox,
                  original.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            OutlineEditor.changeKind(in: &document, id: id, kind: .numbered)
        }
    }

    func outdent(id: UUID) {
        mutate { OutlineEditor.outdent(in: &$0, id: id) }
    }

    func delete(id: UUID) {
        mutate { OutlineEditor.delete(in: &$0, id: id) }
    }

    @discardableResult
    func deleteSelectedText(ranges: [UUID: NSRange]) -> Bool {
        let previous = document
        mutate { OutlineEditor.deleteSelectedText(in: &$0, ranges: ranges) }
        return document != previous
    }

    func changeKind(id: UUID, kind: OutlineItemKind) {
        mutate { OutlineEditor.changeKind(in: &$0, id: id, kind: kind) }
    }

    func exitStructuredItem(id: UUID) {
        mutate { document in
            guard let item = document.items.first(where: { $0.id == id }) else { return }
            if item.kind == .numbered, item.depth > 1 {
                OutlineEditor.outdent(in: &document, id: id)
                return
            }
            OutlineEditor.changeKind(in: &document, id: id, kind: .checkbox)
            if item.depth > 0 {
                OutlineEditor.outdent(in: &document, id: id)
            }
        }
    }

    func applyTypingShortcut(id: UUID, kind: OutlineItemKind) {
        mutate { document in
            OutlineEditor.updateText(in: &document, id: id, text: "")
            OutlineEditor.changeKind(in: &document, id: id, kind: kind)
        }
    }

    @discardableResult
    func moveBranch(id: UUID, direction: Int) -> Bool {
        var changed = false
        mutate { changed = OutlineBranches.move(in: &$0, id: id, direction: direction) }
        return changed
    }

    var needsIntroduction: Bool { !defaults.bool(forKey: Self.seenKey) }

    func markPopoverSeen() {
        defaults.set(true, forKey: Self.seenKey)
    }

    func updateToday(_ now: Date = Date()) {
        todayKey = DateKey.make(from: now)
    }

    func prepareForOpen(now: Date = Date()) {
        updateToday(now)
        guard todayKey != lastOpenDay, activeEditingItemID == nil, !saveFailed else { return }
        navigate(to: todayKey)
        if dateKey == todayKey { lastOpenDay = todayKey }
    }

    var isToday: Bool { dateKey == todayKey }

    private func dateLabel(withWeekday: Bool) -> String {
        guard let date = DateKey.date(from: dateKey) else { return dateKey }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar.current
        let year = dateKey.prefix(4) == todayKey.prefix(4) ? "" : "yyyy年"
        formatter.dateFormat = year + "M月d日" + (withWeekday ? " EEE" : "")
        return formatter.string(from: date)
    }

    var heading: String { dateLabel(withWeekday: true) + (isToday ? " · 今天" : "") }
    var emptyTitle: String {
        if isToday { return "今天还没有记录" }
        return dateLabel(withWeekday: false) + (dateKey < todayKey ? "没有记录" : "还没有安排")
    }
    var addTitle: String {
        if isToday { return "添加第一项" }
        return (dateKey < todayKey ? "补记 " : "安排 ") + dateLabel(withWeekday: false)
    }

    var statusLabel: String {
        switch syncState {
        case .notConfigured:
            let local = localState == .saved ? "已保存在本机" : "本机模式"
            return syncPaused ? local + " · 同步已暂停" : local
        case .idle: return localState == .saved ? "已存本机 · 待同步" : "待同步"
        default: return syncState.label
        }
    }

    var canExportDay: Bool { !isReadOnly && !document.items.isEmpty }

    var dayMarkdown: String? {
        guard canExportDay else { return nil }
        return MarkdownCodec.encode(document)
    }

    func navigate(days: Int) {
        guard let next = DateKey.adding(days: days, to: dateKey) else { return }
        navigate(to: next)
    }

    func navigateToToday() {
        navigate(to: todayKey)
    }

    func navigate(to dateKey: String) {
        guard !writingBlocked, DateKey.isValid(dateKey), dateKey != self.dateKey, flushSave() else { return }
        returningTo = nil
        locatedID = nil
        outlineScrollAnchor = nil
        load(dateKey: dateKey)
    }

    func retryLocalAccess() {
        if isReadOnly { load(dateKey: dateKey) }
        else if saveFailed && flushSave() { scheduleSync() }
    }

    func activitySummaries(for dateKeys: [String]) -> [String: DayActivitySummary] {
        var summaries: [String: DayActivitySummary] = [:]
        for key in Set(dateKeys) where DateKey.isValid(key) {
            if key == dateKey {
                summaries[key] = DayActivitySummary(document: document)
            } else if let historicalDocument = try? dayStore.load(dateKey: key) {
                summaries[key] = DayActivitySummary(document: historicalDocument)
            }
        }
        return summaries
    }

    func setAppearanceMode(_ mode: AppearanceMode) {
        guard appearance.mode != mode else { return }
        appearance.mode = mode
        persistAppearance()
    }

    func setTheme(_ theme: ThemeID) {
        guard appearance.theme != theme else { return }
        appearance.theme = theme
        persistAppearance()
    }

    func setAccent(_ accent: AccentID) {
        guard appearance.accent != accent else { return }
        appearance.accent = accent
        persistAppearance()
    }

    func resetAppearance() {
        guard appearance != .standard else { return }
        appearance = .standard
        persistAppearance()
    }

    var hasSettingsDraft: Bool {
        notionPageID != saved.pageID || notionToken != saved.token
    }

    func discardSettingsDraft() {
        notionPageID = saved.pageID
        notionToken = saved.token
    }

    func disableSync() {
        defaults.removeObject(forKey: Self.enabledPageKey)
        enabled = nil
        invalidateSync()
        discardSettingsDraft()
    }

    @discardableResult
    func saveSettings(enableSync: Bool = false) -> Bool {
        guard !writingBlocked else { return false }
        let page = notionPageID.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = notionToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let pageID = NotionPageID.normalize(page) ?? ""
        guard page.isEmpty || !pageID.isEmpty else {
            remoteState = .error("Notion 页面 ID 或 URL 无效")
            return false
        }
        guard !enableSync || (!pageID.isEmpty && !token.isEmpty) else {
            remoteState = .error("请填写页面和 Token")
            return false
        }
        do {
            if token.isEmpty {
                try secretStore.delete(account: Self.tokenAccount)
            } else {
                try secretStore.save(token, account: Self.tokenAccount)
            }
        } catch {
            remoteState = .error("无法保存 Notion Token")
            return false
        }
        defaults.set(pageID, forKey: Self.pageIDDefaultsKey)
        saved = Configuration(pageID: pageID, token: token)
        discardSettingsDraft()
        enabled = enableSync ? saved : nil
        defaults.set(enabled?.pageID, forKey: Self.enabledPageKey)
        invalidateSync()
        return true
    }

    // All transport completions re-enter the main queue and check this request's
    // identity. Leaving the day or changing consent invalidates even a pending GET.
    private func invalidateSync() {
        syncWorkItem?.cancel()
        syncWorkItem = nil
        requestID = nil
        syncRequestedWhileInFlight = false
        syncDeferredUntilEditingEnds = false
        remoteState = syncEnabled ? .idle : .notConfigured
    }

    private struct SyncRequest {
        let id = UUID()
        let config: Configuration
        let key: String
        let revision: UInt64
        let local: String
        let resolution: SyncDecision?
    }

    func resolveConflictUsingNotion() { startSync(resolution: .pull) }
    func resolveConflictUsingLocal() { startSync(resolution: .push) }

    func syncNow(queueIfBusy: Bool = false) {
        startSync(queueIfBusy: queueIfBusy)
    }

    private func startSync(resolution: SyncDecision? = nil, queueIfBusy: Bool = false) {
        guard let config = enabled, !hasSettingsDraft, !isReadOnly, !saveFailed else { return }
        guard resolution == nil || (syncState == .conflict && activeEditingItemID == nil) else { return }
        syncWorkItem?.cancel()
        guard !syncInFlight else {
            if queueIfBusy { syncRequestedWhileInFlight = true }
            return
        }
        guard flushSave() else { return }
        let request = SyncRequest(config: config, key: dateKey, revision: documentRevision,
                                  local: MarkdownCodec.encode(document), resolution: resolution)
        requestID = request.id
        remoteState = .syncing
        notionClient.retrievePageMarkdown(pageID: config.pageID, token: config.token) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.requestID == request.id else { return }
                guard self.documentRevision == request.revision, !self.hasSettingsDraft else {
                    if self.activeEditingItemID != nil { self.syncDeferredUntilEditingEnds = true }
                    self.finishSync(state: request.resolution == nil ? .idle : .conflict)
                    return
                }
                switch result {
                case let .failure(error): self.finishSync(state: .error(error.description))
                case let .success(page): self.applyPage(page, for: request)
                }
            }
        }
    }

    private func applyPage(_ page: String, for request: SyncRequest) {
        let section = WorkLogMarkdown.section(in: page, dateKey: request.key)
        let remote = canonicalMarkdown(section, dateKey: request.key)
        let snapshot = snapshotStore.load(dateKey: request.key)
        // A missing file can be recreated and saved offline before the first GET.
        // Only use a baseline that belongs to this exact local file, day and page.
        let needsReview = archive.needsReview(dateKey: request.key)
        if needsReview, request.resolution == nil, request.local != remote {
            finishSync(state: .conflict)
            return
        }
        let sameTarget = !needsReview && snapshot?.pageID == request.config.pageID && snapshot?.dateKey == request.key
        let sameFile = snapshot?.fileID == document.fileID
        let base = sameTarget && sameFile ? snapshot?.baseMarkdown ?? "" : ""
        let decision = request.resolution ?? SyncPlanner.decide(
            base: canonicalMarkdown(base, dateKey: request.key), local: request.local, remote: remote
        )
        // Losing a remote section (including its heading) must never silently
        // clear a previously synced local day. Require an explicit choice.
        if request.resolution == nil && decision == .pull && remote.isEmpty && !request.local.isEmpty {
            finishSync(state: .conflict)
            return
        }
        if activeEditingItemID != nil && (decision == .pull || request.resolution != nil) {
            syncDeferredUntilEditingEnds = true
            finishSync(state: request.resolution == nil ? .idle : .conflict)
            return
        }
        if request.resolution != nil {
            do {
                try snapshotStore.backUpConflict(local: document, remoteSection: section)
            } catch {
                finishSync(state: .error("备份失败，未覆盖任何记录"))
                return
            }
        }
        switch decision {
        case .noChange:
            completeSync(request, markdown: request.local)
        case .conflict:
            finishSync(state: .conflict)
        case .pull:
            var pulled = MarkdownCodec.decode(remote, dateKey: request.key)
            pulled.fileID = document.fileID
            pulled.rebuiltIdentities = true
            do {
                try dayStore.save(pulled)
                diskBaseline = pulled
                document = pulled
                localState = .saved
                clearHistory()
                documentRevision &+= 1
                completeSync(request, markdown: remote)
            } catch {
                finishSync(state: .error("同步内容无法保存到本地"))
            }
        case .push:
            let updated = WorkLogMarkdown.replacingSection(in: page, dateKey: request.key, body: request.local)
            activeWrites.insert(request.id)
            notionClient.replacePageMarkdown(pageID: request.config.pageID, token: request.config.token,
                                             markdown: updated) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.activeWrites.remove(request.id)
                    guard self.requestID == request.id else { return }
                    switch result {
                    case let .failure(error): self.finishSync(state: .error(error.description))
                    case .success: self.completeSync(request, markdown: request.local)
                    }
                }
            }
        }
    }

    private func completeSync(_ request: SyncRequest, markdown: String) {
        do {
            try snapshotStore.save(SyncSnapshot(dateKey: request.key, baseMarkdown: markdown,
                                                pageID: request.config.pageID, fileID: document.fileID))
            if archive.needsReview(dateKey: request.key) {
                try archive.clearReview(dateKey: request.key)
            }
            finishSync(state: MarkdownCodec.encode(document) == markdown ? .synced : .idle)
        } catch {
            finishSync(state: .error("同步快照保存失败，请检查本地空间"))
        }
    }

    private func finishSync(state: AppSyncState) {
        requestID = nil
        remoteState = state
        if syncRequestedWhileInFlight {
            syncRequestedWhileInFlight = false
            syncNow()
        }
    }

    @discardableResult
    func flushSave() -> Bool {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        guard needsSave else { return true }
        do {
            guard !writingBlocked else { return false }
            try dayStore.save(document)
            diskBaseline = document
            localState = .saved
            return true
        } catch DayStoreError.corruptFile {
            localState = .damagedDuringEdit
            return false
        } catch {
            localState = .saveFailed
            return false
        }
    }

    func displayPrefix(for item: OutlineItem) -> String {
        switch item.kind {
        case .checkbox, .text: return ""
        case .bullet: return "•"
        case .numbered:
            guard let index = document.items.firstIndex(where: { $0.id == item.id }) else { return "1." }
            var number = 1
            if index > 0 {
                for previous in document.items[..<index].reversed() {
                    if previous.depth < item.depth { break }
                    if previous.depth == item.depth {
                        guard previous.kind == .numbered else { break }
                        number += 1
                    }
                }
            }
            if item.depth == 2 { return alphabetic(number) + "." }
            if item.depth >= 3 { return roman(number).lowercased() + "." }
            return "\(number)."
        }
    }

    private func mutate(_ mutation: (inout DayDocument) -> Void) {
        guard !isReadOnly else { return }
        var updated = document
        mutation(&updated)
        guard updated != document else { return }
        continuationNotice = nil
        undoStack.append(document)
        if undoStack.count > 100 { undoStack.removeFirst(undoStack.count - 100) }
        redoStack.removeAll()
        document = updated
        documentRevision &+= 1
        scheduleSave()
        scheduleSync()
    }

    private func restoreFromHistory(_ restored: DayDocument) {
        continuationNotice = nil
        document = restored
        documentRevision &+= 1
        scheduleSave()
        scheduleSync()
    }

    private func clearHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        if !saveFailed { localState = .dirty }
        remoteState = syncEnabled ? .idle : .notConfigured
        let workItem = DispatchWorkItem { [weak self] in self?.flushSave() }
        saveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
    }

    private func scheduleSync() {
        guard syncEnabled, !isReadOnly else { return }
        syncWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in self?.syncNow(queueIfBusy: true) }
        syncWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: workItem)
    }

    private func load(dateKey: String) {
        invalidateSync()
        self.dateKey = dateKey
        diskBaseline = nil
        continuationNotice = nil
        documentRevision &+= 1
        activeEditingItemID = nil
        clearHistory()
        do {
            let existing = try dayStore.loadIfPresent(dateKey: dateKey)
            diskBaseline = existing
            // A new identity survives the first save, navigation and restarts.
            document = existing ?? DayDocument(dateKey: dateKey, fileID: UUID())
            localState = existing == nil ? .missing : .saved
        } catch {
            document = DayDocument(dateKey: dateKey)
            localState = .unreadable
        }
    }

    private func canonicalMarkdown(_ markdown: String, dateKey: String) -> String {
        MarkdownCodec.encode(MarkdownCodec.decode(markdown, dateKey: dateKey))
    }

    private func persistAppearance() {
        appearance.save(to: defaults)
    }

    private func startNetworkMonitor() {
        guard let networkMonitor = networkMonitor else { return }
        networkMonitor.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            let available = path.status == .satisfied
            if available && !self.networkWasAvailable {
                DispatchQueue.main.async { self.syncNow() }
            }
            self.networkWasAvailable = available
        }
        networkMonitor.start(queue: DispatchQueue(label: "dev.sealdot.LocalNote.network", qos: .utility))
    }

    private func alphabetic(_ value: Int) -> String {
        guard value > 0 else { return "a" }
        return String(UnicodeScalar(96 + min(value, 26))!)
    }

    private func roman(_ value: Int) -> String {
        let values = [(10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")]
        var number = max(1, min(value, 20))
        var result = ""
        for pair in values {
            while number >= pair.0 {
                result += pair.1
                number -= pair.0
            }
        }
        return result
    }
}

extension AppModel {
    var currentJournalDay: JournalDay {
        switch localState {
        case .unreadable: return .unreadable
        case .missing: return .missing
        case .dirty, .saveFailed, .damagedDuringEdit: return .draft(document)
        case .saved: return .saved(document)
        }
    }

    func journalDay(_ key: String) -> JournalDay {
        key == dateKey ? currentJournalDay : JournalDay.read(key, using: dayStore)
    }

    var diskDay: JournalDay { diskBaseline.map(JournalDay.saved) ?? .missing }

    func beginArchiveRestore() throws {
        guard !writingBlocked, !syncInFlight, activeWrites.isEmpty, remoteState != .conflict else {
            throw JournalError("请等待同步结束或处理冲突后再恢复。")
        }
        guard flushSave() else { throw JournalError("请先保留当前草稿并重试保存。") }
        disableSync()
        restoring = true
    }

    func finishArchiveRestore(changedDates: Set<String>, recoveryError: String?) {
        archiveRecoveryError = recoveryError
        restoring = false
        guard recoveryError == nil, !changedDates.isEmpty else { return }
        reloadAfterRecovery()
    }

    private func reloadAfterRecovery() {
        journal.resetAfterRestore()
        outlineSession = UUID()
        outlineScrollAnchor = nil
        locatedID = nil
        returningTo = nil
        load(dateKey: dateKey)
    }

    func retryArchiveRecovery() {
        guard archiveRecoveryError != nil, !restoring else { return }
        do {
            try archive.recoverIfNeeded()
            archiveRecoveryError = nil
            reloadAfterRecovery()
        } catch { archiveRecoveryError = error.localizedDescription }
    }

    func submitQuickCapture(id: UUID, text: String, kind: OutlineItemKind, dateKey: String) throws {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw JournalError("请输入内容。") }
        guard kind == .text || kind == .checkbox else { throw JournalError("请选择待办或记录。") }
        try appendToday([OutlineItem(id: id, kind: kind, text: clean)], target: dateKey,
                        expected: nil, showToday: false)
    }

    /// All application mutations, including network callbacks, enter on the main queue.
    /// Save a candidate before publishing it. A failed append never enters the undo stack.
    func appendToday(_ items: [OutlineItem], target: String, expected: JournalDay?,
                     showToday: Bool, now: Date = Date()) throws {
        precondition(Thread.isMainThread)
        guard target == DateKey.make(from: now), !items.isEmpty else {
            throw JournalError("日期已变化，请核对今天后重试。")
        }
        guard !writingBlocked else { throw JournalError("正在恢复，请稍后再试。") }
        let current = dateKey == target
        guard !current || (remoteState != .conflict && !isReadOnly && !saveFailed) else {
            throw JournalError("今天的记录暂时不可写，请先处理保存或同步问题。")
        }
        if !current && !flushSave() { throw JournalError("原日有未保存内容，请重试保存。") }
        let disk = JournalDay.read(target, using: dayStore)
        if disk == .unreadable { throw JournalError("今天的记录无法读取，原文件已保留。") }
        let existing = current ? currentJournalDay : disk
        if let expected = expected, !expected.sameOutline(as: existing) {
            throw JournalError("今天的记录已变化，请重新核对。")
        }
        let ids = Set(items.map(\.id))
        if let doc = disk.document, ids.isSubset(of: Set(doc.items.map(\.id))) {
            // Retry of the same submission after a late acknowledgement.
            if current, !needsSave { diskBaseline = doc; document = doc; localState = .saved }
            return
        }
        if current && !disk.sameOutline(as: diskDay) {
            throw JournalError("本机文件已变化，请重新读取后核对。")
        }
        var next = current ? document : (disk.document ?? DayDocument(dateKey: target, fileID: UUID()))
        guard ids.count == items.count, ids.isDisjoint(with: next.items.map(\.id)) else {
            throw JournalError("记录标识重复，请重新核对。")
        }
        let before = next
        next.items.append(contentsOf: items)
        next.updatedAt = now
        do { try dayStore.save(next) }
        catch { throw JournalError("保存失败，请检查空间与权限后重试。") }
        guard current || showToday else { return }
        if !current {
            invalidateSync()
            clearHistory()
            dateKey = target
            activeEditingItemID = nil
            outlineScrollAnchor = nil
        }
        saveWorkItem?.cancel()
        saveWorkItem = nil
        undoStack.append(before)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
        document = next
        documentRevision &+= 1
        diskBaseline = next
        localState = .saved
        remoteState = syncEnabled ? .idle : .notConfigured
        scheduleSync()
    }
}
