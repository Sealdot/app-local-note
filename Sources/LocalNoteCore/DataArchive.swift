import CryptoKit
import Darwin
import Foundation

/// Operates on a LocalNote data directory. Reads never navigate, create a day or contact Notion.
/// Keep the application's write gate closed from the start of restore through its return.
public struct DataArchive {
    public enum Failure: LocalizedError {
        case invalid(String)
        case cancelled
        case recoveryRequired(URL, String)

        public var errorDescription: String? {
            switch self {
            case .invalid(let reason): return reason
            case .cancelled: return "已取消。没有发布备份或写入日记录。"
            case .recoveryRequired(let url, let detail):
                return "恢复尚未完整回滚，已保护本机记录。请保留 \(url.path)，检查磁盘空间和权限后重试。\(detail)"
            }
        }
    }

    public enum Step {
        case copying(String)
        case preparing(String)
        case installed(String)
    }

    public struct Export {
        public let directory: URL?
        public let first: String
        public let last: String
        public let total: Int
        public fileprivate(set) var written = 0
        public fileprivate(set) var empty = 0
        public fileprivate(set) var missing = 0
        public fileprivate(set) var errors: [String] = []
        public var unprocessed: Int { total - written - empty - missing - errors.count }
    }

    public struct Difference: Equatable, Identifiable {
        public enum State { case missing, identical, different, damaged, localOnly }
        public let dateKey: String
        public let state: State
        fileprivate let localHash: String?
        fileprivate let backupHash: String?
        public var id: String { dateKey }
        public var replaceable: Bool { state == .different || state == .damaged }
    }

    public struct Preview: Equatable {
        public let directory: URL
        public let days: [Difference]
        fileprivate let manifestHash: String
        public var additions: Set<String> { Set(days.filter { $0.state == .missing }.map(\.dateKey)) }
    }

    private struct Entry: Codable {
        let dateKey: String
        let path: String
        let byteCount: Int
        let sha256: String

        init(_ key: String, _ data: Data) {
            dateKey = key
            path = "days/\(key).json"
            byteCount = data.count
            sha256 = DataArchive.digest(data)
        }
    }

    private struct Manifest: Codable {
        let formatVersion: Int
        let appVersion: String
        let createdAt: Date
        let dayCount: Int
        let entries: [Entry]
    }

    private let root: URL
    private let fm = FileManager.default
    private var days: URL { root.appendingPathComponent("days", isDirectory: true) }
    private var pending: URL { root.appendingPathComponent("restore-pending.json") }
    private var safetyRoot: URL { root.appendingPathComponent("backups/restores", isDirectory: true) }

    public init(rootURL: URL) { root = rootURL }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private static func valid(_ key: String) -> Bool {
        guard key.utf8.count == 10, !key.hasPrefix("0000"),
              let date = DateKey.date(from: key, calendar: calendar) else { return false }
        return DateKey.make(from: date, calendar: calendar) == key
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    private static func document(_ data: Data, key: String) throws -> DayDocument {
        struct Header: Decodable { let schemaVersion: Int? }
        guard let header = try? decode(Header.self, data), (header.schemaVersion ?? 1) == 1 else {
            throw Failure.invalid("\(key) · 日文件格式无法识别或版本不受支持。")
        }
        // A malicious depth must not make the Markdown encoder allocate unbounded indentation.
        // Markdown import supports up to 12 levels, the native editor can add one per row.
        guard let day = try? decode(DayDocument.self, data),
              Set(day.items.map(\.id)).count == day.items.count,
              day.items.allSatisfy({ $0.depth <= max(12, day.items.count) }) else {
            throw Failure.invalid("\(key) · 无法解析日记录，或行标识重复、缩进无效。")
        }
        guard day.dateKey == key else { throw Failure.invalid("\(key) · 文件名与正文日期不一致。") }
        return day
    }

    /// lstat also sees broken symlinks. An inaccessible path must never look like a missing day.
    private func exists(_ url: URL, type: FileAttributeType) throws -> Bool {
        do {
            let attributes = try fm.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == type else {
                throw Failure.invalid("\(url.lastPathComponent) · 不能使用链接或非预期的文件类型。")
            }
            return true
        } catch CocoaError.fileReadNoSuchFile { return false }
        catch CocoaError.fileNoSuchFile { return false }
    }

    private func read(_ url: URL) throws -> Data {
        guard try exists(url, type: .typeRegular) else { throw Failure.invalid("缺少 \(url.lastPathComponent)。") }
        return try Data(contentsOf: url)
    }

    private func current(_ url: URL) throws -> Data? {
        guard try exists(url.deletingLastPathComponent(), type: .typeDirectory),
              try exists(url, type: .typeRegular) else { return nil }
        return try read(url)
    }

    private func ensureDirectory(_ url: URL) throws {
        if try !exists(url, type: .typeDirectory) {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    private func keys(in directory: URL) throws -> [String] {
        guard try exists(directory, type: .typeDirectory) else { return [] }
        let files = try fm.contentsOfDirectory(atPath: directory.path)
        return try files.compactMap { file -> String? in
            guard file.lowercased().hasSuffix(".json") else { return nil }
            let key = String(file.dropLast(5))
            guard Self.valid(key), file == "\(key).json" else {
                throw Failure.invalid("\(file) · 日文件名无效，请先核对日期和重复文件。")
            }
            return key
        }.sorted()
    }

    private func freshDestination(_ parent: URL, name: String) -> URL {
        var candidate = parent.appendingPathComponent(name, isDirectory: true)
        var index = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(name)-\(index)", isDirectory: true)
            index += 1
        }
        return candidate
    }

    /// A nil destination previews the same classification, optionally with the active unsaved draft.
    /// A nil range means all saved dates, including future days. Missing gaps cost no file reads.
    public func markdown(range: ClosedRange<String>?, in parent: URL? = nil, draft: DayDocument? = nil,
                         progress: Progress = Progress()) throws -> Export {
        guard parent == nil || draft == nil else { throw Failure.invalid("请先保存草稿。") }
        var dates = try keys(in: days)
        if let draft = draft, !Self.valid(draft.dateKey) { throw DayStoreError.invalidDateKey }
        if let draft = draft, !dates.contains(draft.dateKey) { dates.append(draft.dateKey); dates.sort() }
        guard let first = range?.lowerBound ?? dates.first, let last = range?.upperBound ?? dates.last else {
            throw Failure.invalid("还没有可导出的本地记录。")
        }
        let calendar = Self.calendar
        guard Self.valid(first), Self.valid(last), first <= last,
              let start = DateKey.date(from: first, calendar: calendar),
              let end = DateKey.date(from: last, calendar: calendar) else { throw Failure.invalid("日期范围无效。") }
        let count = (calendar.dateComponents([.day], from: start, to: end).day ?? 0) + 1
        let folder = parent.map { freshDestination($0, name: "LocalNote-Markdown-\(first)-\(last)") }
        if let folder = folder {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        var result = Export(directory: folder, first: first, last: last, total: count)
        progress.totalUnitCount = Int64(count)
        progress.completedUnitCount = 0
        if progress.isCancelled { return result }
        for key in dates where first <= key && key <= last {
            if progress.isCancelled { return result }
            let date = DateKey.date(from: key, calendar: calendar)!
            let offset = calendar.dateComponents([.day], from: start, to: date).day ?? 0
            result.missing += offset - Int(progress.completedUnitCount)
            do {
                try autoreleasepool {
                    let day: DayDocument
                    if let draft = draft, key == draft.dateKey { day = draft }
                    else { day = try Self.document(read(days.appendingPathComponent("\(key).json")), key: key) }
                    guard day.items.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                        result.empty += 1
                        return
                    }
                    if let folder = folder {
                        let destination = folder.appendingPathComponent("\(key).md")
                        let staged = folder.appendingPathComponent(".\(UUID().uuidString).partial")
                        defer { try? fm.removeItem(at: staged) }
                        try Data(MarkdownCodec.encode(day).utf8).write(to: staged, options: .withoutOverwriting)
                        try fm.moveItem(at: staged, to: destination)
                    }
                    result.written += 1
                }
            } catch {
                let reason = error.localizedDescription
                result.errors.append(reason.hasPrefix(key) ? reason : "\(key) · \(reason)")
            }
            progress.completedUnitCount = Int64(offset + 1)
        }
        result.missing += count - Int(progress.completedUnitCount)
        progress.completedUnitCount = Int64(count)
        return result
    }

    // MARK: - Portable backups

    @discardableResult
    public func backup(in parent: URL, appVersion: String, now: Date = Date(),
                       progress: Progress = Progress(), onStep: (Step) throws -> Void = { _ in }) throws -> URL {
        let dates = try keys(in: days)
        guard !dates.isEmpty else { throw Failure.invalid("还没有可备份的本地日文件。") }
        let staging = parent.appendingPathComponent(".LocalNote-\(UUID().uuidString).partial", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let stagedDays = staging.appendingPathComponent("days")
        try ensureDirectory(stagedDays)
        progress.totalUnitCount = Int64(dates.count * 3)
        let entries: [Entry] = try dates.map { key in
            try autoreleasepool {
                if progress.isCancelled { throw Failure.cancelled }
                let data = try read(days.appendingPathComponent("\(key).json"))
                _ = try Self.document(data, key: key)
                let entry = Entry(key, data)
                try data.write(to: staging.appendingPathComponent(entry.path), options: .withoutOverwriting)
                try onStep(.copying(key))
                progress.completedUnitCount += 1
                return entry
            }
        }
        let manifest = Manifest(formatVersion: 1, appVersion: appVersion, createdAt: now,
                                dayCount: entries.count, entries: entries)
        try Self.encoded(manifest).write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
        _ = try validate(staging, progress: progress)
        for entry in entries {
            try autoreleasepool {
                if progress.isCancelled { throw Failure.cancelled }
                let source = try read(root.appendingPathComponent(entry.path))
                guard Self.digest(source) == entry.sha256 else {
                    throw Failure.invalid("\(entry.dateKey) · 备份期间记录有变化，请重试。")
                }
                progress.completedUnitCount += 1
            }
        }
        guard try keys(in: days) == dates else { throw Failure.invalid("备份期间日期列表有变，请重试。") }
        if progress.isCancelled { throw Failure.cancelled }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "'LocalNote-'yyyyMMdd-HHmm"
        let destination = freshDestination(parent, name: formatter.string(from: now))
        try fm.moveItem(at: staging, to: destination)
        return destination
    }

    private func validate(_ source: URL, progress: Progress) throws -> (Manifest, String) {
        if progress.isCancelled { throw Failure.cancelled }
        guard try exists(source, type: .typeDirectory) else { throw Failure.invalid("找不到备份文件夹。") }
        let bytes = try read(source.appendingPathComponent("manifest.json"))
        guard let manifest = try? Self.decode(Manifest.self, bytes) else {
            throw Failure.invalid("无法解析 manifest.json，请选择完整的备份文件夹。")
        }
        guard manifest.formatVersion == 1 else { throw Failure.invalid("不支持备份格式版本 \(manifest.formatVersion)。") }
        guard manifest.dayCount == manifest.entries.count, manifest.dayCount > 0, !manifest.appVersion.isEmpty else {
            throw Failure.invalid("备份清单中的日期数量或应用版本无效。")
        }
        guard try exists(source.appendingPathComponent("days"), type: .typeDirectory) else {
            throw Failure.invalid("备份缺少 days 文件夹。")
        }
        var seen = Set<String>()
        for entry in manifest.entries {
            if progress.isCancelled { throw Failure.cancelled }
            let key = entry.dateKey
            guard Self.valid(key) else { throw Failure.invalid("\(key) · 清单日期无效。") }
            guard seen.insert(key).inserted else { throw Failure.invalid("\(key) · 清单日期重复。") }
            guard entry.path == "days/\(key).json" else { throw Failure.invalid("\(key) · 清单相对路径无效。") }
            try autoreleasepool {
                let data = try read(source.appendingPathComponent(entry.path))
                guard data.count == entry.byteCount else { throw Failure.invalid("\(key) · 文件大小不符。") }
                guard Self.digest(data) == entry.sha256 else { throw Failure.invalid("\(key) · SHA-256 校验失败。") }
                _ = try Self.document(data, key: key)
            }
            progress.completedUnitCount += 1
        }
        let extra = Set(try keys(in: source.appendingPathComponent("days"))).subtracting(seen)
        if let key = extra.sorted().first { throw Failure.invalid("\(key) · 备份内有清单未列出的日期。") }
        return (manifest, Self.digest(bytes))
    }

    /// Compare raw bytes, since identical Markdown can hide differences in row IDs or provenance.
    public func preview(_ directory: URL, progress: Progress = Progress()) throws -> Preview {
        guard !directory.lastPathComponent.hasSuffix(".partial") else {
            throw Failure.invalid("该目录是未完成的备份，请选择完整的备份文件夹。")
        }
        guard directory.pathExtension.lowercased() != "md" else {
            throw Failure.invalid("Markdown 不保留行标识和续做来源，请选择包含 manifest.json 的备份文件夹。")
        }
        let (manifest, hash) = try validate(directory, progress: progress)
        var target = days
        while !fm.fileExists(atPath: target.path) && target.path != "/" { target.deleteLastPathComponent() }
        guard fm.isWritableFile(atPath: target.path) else { throw Failure.invalid("本机日记录文件夹不可写。") }
        let entries = Dictionary(uniqueKeysWithValues: manifest.entries.map { ($0.dateKey, $0.sha256) })
        let dates = Set(try keys(in: days)).union(entries.keys).sorted()
        let differences = try dates.map { key -> Difference in
            try autoreleasepool {
                if progress.isCancelled { throw Failure.cancelled }
                let local = try current(days.appendingPathComponent("\(key).json"))
                let localHash = local.map(Self.digest)
                let state: Difference.State
                if entries[key] == nil { state = .localOnly }
                else if let data = local {
                    if localHash == entries[key] { state = .identical }
                    else { state = (try? Self.document(data, key: key)) == nil ? .damaged : .different }
                } else { state = .missing }
                return Difference(dateKey: key, state: state, localHash: localHash, backupHash: entries[key])
            }
        }
        return Preview(directory: directory, days: differences, manifestHash: hash)
    }

    public func comparison(_ preview: Preview, day: Difference) throws -> (local: String, backup: String) {
        func text(_ directory: URL, hash: String?) throws -> String {
            let file = directory.appendingPathComponent("\(day.dateKey).json")
            let data = try current(file)
            guard data.map(Self.digest) == hash else { throw Failure.invalid("记录已变化，请重新预演。") }
            guard let data = data else { return "无记录" }
            guard let document = try? Self.document(data, key: day.dateKey) else { return "原件损坏，无法显示" }
            let value = MarkdownCodec.encode(document)
            return value.isEmpty ? "已保存的空日" : value
        }
        return try (text(days, hash: day.localHash), text(preview.directory.appendingPathComponent("days"), hash: day.backupHash))
    }

    // MARK: - Crash recovery
    // Every original is saved before installing anything. A single durable intent file
    // covers the whole batch including sync snapshots and per-day review markers.
    private enum Area: String, Codable, CaseIterable { case days, sync, review }
    private struct Change: Codable {
        let dateKey: String
        let area: Area
        let oldHash: String?
        let newHash: String?
        var path: String { "\(area.rawValue)/\(dateKey).json" }
    }

    private struct Journal: Codable {
        let id: UUID
        let changes: [Change]
    }

    private func marker(_ key: String) -> URL { root.appendingPathComponent("review/\(key).json") }

    public func needsReview(dateKey: String) -> Bool {
        guard Self.valid(dateKey) else { return true }
        do {
            guard try exists(root.appendingPathComponent("review"), type: .typeDirectory) else { return false }
            return try exists(marker(dateKey), type: .typeRegular)
        }
        catch { return true } // Fail closed if we cannot tell whether a comparison was requested.
    }

    public func clearReview(dateKey: String) throws {
        guard Self.valid(dateKey) else { throw DayStoreError.invalidDateKey }
        if try current(marker(dateKey)) != nil { try fm.removeItem(at: marker(dateKey)) }
    }

    /// Returns the local safety directory. The caller has already flushed edits and suspended sync.
    public func restore(_ plan: Preview, dates: Set<String>,
                        onStep: (Step) throws -> Void = { _ in }) throws -> URL {
        guard try !exists(pending, type: .typeRegular) else {
            throw Failure.recoveryRequired(safetyRoot, "请先完成上次恢复。")
        }
        let selected = plan.days.filter { dates.contains($0.dateKey) }
        guard !dates.isEmpty, dates.count == selected.count,
              selected.allSatisfy({ $0.state == .missing || $0.replaceable }) else {
            throw Failure.invalid("请选择可以新增或替换的日期。")
        }
        guard try preview(plan.directory) == plan else { throw Failure.invalid("文件已变化，请重新预演。") }
        let id = UUID()
        let safety = safetyRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        let incoming = safety.appendingPathComponent("incoming", isDirectory: true)
        try ensureDirectory(root)
        try ensureDirectory(root.appendingPathComponent("backups"))
        try ensureDirectory(safetyRoot)
        try fm.createDirectory(at: safety, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var keepSafety = false
        defer { if !keepSafety { try? fm.removeItem(at: safety) } }
        for area in Area.allCases {
            try ensureDirectory(root.appendingPathComponent(area.rawValue))
            try ensureDirectory(safety.appendingPathComponent(area.rawValue))
            try ensureDirectory(incoming.appendingPathComponent(area.rawValue))
        }
        var changes: [Change] = []
        for day in selected {
            let key = day.dateKey
            try onStep(.preparing(key))
            for area in Area.allCases {
                try autoreleasepool {
                    let path = "\(area.rawValue)/\(key).json"
                    let old = try current(root.appendingPathComponent(path))
                    let new: Data?
                    switch area {
                    case .days:
                        new = try read(plan.directory.appendingPathComponent(path))
                        guard old.map(Self.digest) == day.localHash, new.map(Self.digest) == day.backupHash else {
                            throw Failure.invalid("\(key) · 文件已变化，请重新预演。")
                        }
                    case .sync: new = nil
                    case .review: new = try Self.encoded(["dateKey": key])
                    }
                    guard old != new else { return }
                    let original = safety.appendingPathComponent(path)
                    let staged = incoming.appendingPathComponent(path)
                    if let old = old { try old.write(to: original, options: .withoutOverwriting) }
                    if let new = new { try new.write(to: staged, options: .withoutOverwriting) }
                    guard try current(original) == old, try current(staged) == new else {
                        throw Failure.invalid("\(key) · 安全副本或待写入文件未通过校验。")
                    }
                    changes.append(Change(dateKey: key, area: area, oldHash: old.map(Self.digest), newHash: new.map(Self.digest)))
                }
            }
        }
        let journal = Journal(id: id, changes: changes)
        let bytes = try Self.encoded(journal)
        let copy = safety.appendingPathComponent("journal.json")
        try bytes.write(to: copy, options: .atomic)
        guard try read(copy) == bytes else { throw Failure.invalid("安全副本记录无法读取。") }
        // No local day has been touched yet. Recheck the complete selection just before committing.
        for change in changes {
            guard try current(root.appendingPathComponent(change.path)).map(Self.digest) == change.oldHash else {
                throw Failure.invalid("\(change.dateKey) · 原件已变化，请重新预演。")
            }
        }
        try bytes.write(to: pending, options: .atomic)
        keepSafety = true
        do {
            for change in changes {
                let target = root.appendingPathComponent(change.path)
                guard try current(target).map(Self.digest) == change.oldHash else {
                    throw Failure.invalid("\(change.dateKey) · 恢复期间本机文件有变化。")
                }
                if change.newHash != nil {
                    // Same-volume rename consumes a staged file. Its absence also records which
                    // replacements happened if the process stops before completing the whole batch.
                    let staged = incoming.appendingPathComponent(change.path)
                    guard rename(staged.path, target.path) == 0 else {
                        throw Failure.invalid("\(change.dateKey) · 无法替换文件，请检查权限和磁盘空间。")
                    }
                } else {
                    try fm.removeItem(at: target)
                }
                if change.area == .days { try onStep(.installed(change.dateKey)) }
            }
            for change in changes {
                try autoreleasepool {
                    let data = try current(root.appendingPathComponent(change.path))
                    guard data.map(Self.digest) == change.newHash else {
                        throw Failure.invalid("\(change.dateKey) · 恢复后验读失败。")
                    }
                    if change.area == .days, let data = data { _ = try Self.document(data, key: change.dateKey) }
                }
            }
            try fm.removeItem(at: pending) // Commit point. Only a verified batch reaches this line.
            try? fm.removeItem(at: incoming)
            return safety
        } catch {
            try recoverIfNeeded()
            throw Failure.invalid("已整批回滚。\(error.localizedDescription)")
        }
    }

    /// Call before loading the first day, enabling sync or accepting writes. Re-running is safe.
    public func recoverIfNeeded() throws {
        var location = safetyRoot
        do {
            guard try exists(pending, type: .typeRegular) else { return }
            let bytes = try read(pending)
            let journal = try Self.decode(Journal.self, bytes)
            let safety = safetyRoot.appendingPathComponent(journal.id.uuidString)
            location = safety
            guard try exists(root.appendingPathComponent("backups"), type: .typeDirectory),
                  try exists(safetyRoot, type: .typeDirectory),
                  try exists(safety, type: .typeDirectory),
                  try read(safety.appendingPathComponent("journal.json")) == bytes,
                  !journal.changes.isEmpty,
                  journal.changes.allSatisfy({ Self.valid($0.dateKey) }),
                  Set(journal.changes.map(\.path)).count == journal.changes.count else {
                throw Failure.invalid("无法核对本机安全副本。")
            }
            let incoming = safety.appendingPathComponent("incoming")
            guard try exists(incoming, type: .typeDirectory) else { throw Failure.invalid("临时目录缺失。") }
            for change in journal.changes.reversed() {
                try autoreleasepool {
                    let original = try current(safety.appendingPathComponent(change.path))
                    guard original.map(Self.digest) == change.oldHash else {
                        throw Failure.invalid("\(change.dateKey) · 原件副本校验失败。")
                    }
                    let target = root.appendingPathComponent(change.path)
                    let data = try current(target)
                    if data == original { return }
                    // A still-staged file means we never installed it. Do not overwrite an external edit.
                    if change.newHash != nil, try current(incoming.appendingPathComponent(change.path)) != nil { return }
                    if change.newHash == nil, data != nil { return }
                    if let original = original { try original.write(to: target, options: .atomic) }
                    else if data != nil { try fm.removeItem(at: target) }
                    guard try current(target) == original else { throw Failure.invalid("\(change.dateKey) · 原件无法复原。") }
                }
            }
            try fm.removeItem(at: pending)
            try? fm.removeItem(at: incoming)
        } catch {
            throw Failure.recoveryRequired(location, error.localizedDescription)
        }
    }
}
