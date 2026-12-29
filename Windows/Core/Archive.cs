using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;

namespace LocalNote.Core;

public sealed record ExportResult(string Directory, int Written, int Skipped, string[] Failures, int Unprocessed);
public sealed record ExportPreview(DateOnly From, DateOnly To, int Ready, int Empty, int Missing,
    string[] Failures, string? DraftDate);
public sealed record RestoreEntry(string DateKey, string Kind, string LocalText, string BackupText)
{
    internal string? LocalHash { get; init; }
    internal string? BackupHash { get; init; }
}

public sealed class RestorePlan
{
    internal string Days { get; }
    internal string Backup { get; }
    internal string ManifestHash { get; }
    readonly RestoreEntry[] entries;
    public RestoreEntry[] Entries => (RestoreEntry[])entries.Clone();

    internal RestorePlan(string days, string backup, string hash, RestoreEntry[] entries)
        => (Days, Backup, ManifestHash, this.entries) = (days, backup, hash, entries);
}

// The caller serializes this work with editing, quick capture, and profile shutdown.
// Portable v1 backups contain raw day files only. Local recovery keeps a separate journal.
public static class Archive
{
    sealed record FileInfoV1(string DateKey, string Path, long ByteCount, string Sha256);
    sealed record Manifest(int FormatVersion, string AppVersion, string CreatedAt, int DayCount, FileInfoV1[] Entries);
    sealed record Change(string DateKey, string? Before, string After);
    sealed record Journal(Guid Id, Change[] Changes);

    static string Digest(byte[] bytes) => Convert.ToHexStringLower(SHA256.HashData(bytes));
    static string? Hash(byte[]? bytes) => bytes is null ? null : Digest(bytes);
    static string FileOf(string dir, string key) => Path.Combine(dir, key + ".json");
    static string Folder(string dir) => Path.TrimEndingDirectorySeparator(Path.GetFullPath(dir));
    static string Profile(string days) => Path.GetDirectoryName(days) ?? throw new IOException("日文件夹无效。");
    static string Pending(string days) => Path.Combine(Profile(days), "restore-pending.json");

    static DateOnly Date(string? key)
    {
        if (!DateOnly.TryParseExact(key, "yyyy-MM-dd", CultureInfo.InvariantCulture,
                DateTimeStyles.None, out var value) || Day.Key(value) != key)
            throw new InvalidDataException("无效的日文件日期。");
        return value;
    }

    // An inaccessible object or a broken link must never be treated as a missing day.
    static bool Exists(string path, bool folder)
    {
        FileAttributes attributes;
        try { attributes = File.GetAttributes(path); }
        catch (FileNotFoundException) { return false; }
        catch (DirectoryNotFoundException) { return false; }
        if ((attributes & (FileAttributes.ReparsePoint | FileAttributes.Device)) != 0 ||
            attributes.HasFlag(FileAttributes.Directory) != folder)
            throw new IOException($"{Path.GetFileName(path)} 不是普通{(folder ? "目录" : "文件")}。");
        return true;
    }

    static string RequireDirectory(string dir, bool create = false)
    {
        if (!Exists(dir, true) && create) Directory.CreateDirectory(dir);
        if (!Exists(dir, true)) throw new DirectoryNotFoundException($"找不到目录 {Path.GetFileName(dir)}。");
        return dir;
    }

    static byte[] Read(string path) => Exists(path, false) ? File.ReadAllBytes(path)
        : throw new FileNotFoundException($"缺少 {Path.GetFileName(path)}。");

    static byte[]? Current(string path) => Exists(path, false) ? File.ReadAllBytes(path) : null;

    static void WriteNew(string path, byte[] data)
    {
        using var stream = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None);
        stream.Write(data);
        stream.Flush(flushToDisk: true);
    }

    static void AtomicWrite(string path, byte[] bytes, bool overwrite)
    {
        string tmp = path + "." + Guid.NewGuid().ToString("N") + ".partial";
        try
        {
            WriteNew(tmp, bytes);
            File.Move(tmp, path, overwrite);
        }
        finally { try { File.Delete(tmp); } catch (Exception e) when (DayFile.IsStorageError(e)) { } }
    }

    static string[] Keys(string days)
    {
        if (!Exists(days, true)) return [];
        var keys = new SortedSet<string>(StringComparer.Ordinal);
        foreach (string path in Directory.EnumerateFileSystemEntries(days))
        {
            if (!path.EndsWith(".json", StringComparison.OrdinalIgnoreCase)) continue;
            var key = Path.GetFileNameWithoutExtension(path);
            Date(key);
            if (Path.GetFileName(path) != key + ".json" || !keys.Add(key))
                throw new InvalidDataException($"{key} 日文件名无效或重复。");
        }
        return keys.ToArray();
    }

    static Day Document(string key, byte[] raw)
    {
        try
        {
            var day = Day.Decode(raw, Date(key));
            if (day.Other?.TryGetValue("schemaVersion", out var version) == true &&
                (version.ValueKind != JsonValueKind.Number || !version.TryGetInt32(out int n) || n != 1))
                throw new JsonException("不支持的日文件版本。");
            if (day.Items.Any(x => x.Depth > Math.Max(12, day.Items.Length)))
                throw new JsonException("缩进过深。");
            return day;
        }
        catch (JsonException ex) { throw new InvalidDataException($"{key} 日文件损坏、日期不符或版本不受支持。", ex); }
    }

    static string FreeName(string parent, string name)
    {
        string path = Path.Combine(RequireDirectory(parent), name);
        for (int i = 2; File.Exists(path) || Directory.Exists(path); i++)
            path = Path.Combine(parent, $"{name}-{i}");
        return path;
    }

    // A preview must not create the destination, flush the editor, or silently forget its draft.
    public static ExportPreview PreviewExport(string daysDir, DateOnly? from, DateOnly? to,
        Day? draft = null, CancellationToken cancel = default)
    {
        var days = Folder(daysDir);
        var keys = new SortedSet<string>(Keys(days), StringComparer.Ordinal);
        if (draft != null) keys.Add(draft.DateKey);
        if (keys.Count == 0 && (from == null || to == null)) throw new InvalidDataException("还没有可导出的记录。");
        DateOnly start = from ?? Date(keys.Min), end = to ?? Date(keys.Max);
        if (start > end) throw new ArgumentException("起始日不能晚于结束日。");
        int ready = 0, empty = 0, missing = end.DayNumber - start.DayNumber + 1;
        var errors = new List<string>();
        string? draftDate = null;
        foreach (var key in keys.GetViewBetween(Day.Key(start), Day.Key(end)))
        {
            cancel.ThrowIfCancellationRequested();
            --missing;
            try
            {
                bool pending = draft?.DateKey == key;
                if (pending) draftDate = key;
                var day = pending ? draft! : Document(key, Read(FileOf(days, key)));
                if (day.Items.All(x => string.IsNullOrWhiteSpace(x.Text))) ++empty;
                else ++ready;
            }
            catch (Exception e) when (DayFile.IsStorageError(e) || e is InvalidDataException)
            { errors.Add($"{key} · {e.Message}"); }
        }
        return new(start, end, ready, empty, missing, errors.ToArray(), draftDate);
    }

    // Iterating existing files instead of every day also handles very sparse date ranges.
    public static ExportResult Export(string daysDir, string destination, DateOnly from, DateOnly to,
                                      CancellationToken cancel = default)
    {
        if (from > to) throw new ArgumentException("起始日不能晚于结束日。");
        string days = Folder(daysDir);
        var keys = Keys(days).Where(key => Date(key) >= from && Date(key) <= to).ToArray();
        string folder = FreeName(destination, $"LocalNote-Markdown-{Day.Key(from)}-{Day.Key(to)}");
        RequireDirectory(folder, true);
        int written = 0, skipped = to.DayNumber - from.DayNumber + 1 - keys.Length, remaining = keys.Length;
        var errors = new List<string>();
        foreach (var key in keys)
        {
            if (cancel.IsCancellationRequested) break;
            try
            {
                var day = Document(key, Read(FileOf(days, key)));
                if (day.Items.All(x => string.IsNullOrWhiteSpace(x.Text))) ++skipped;
                else
                {
                    AtomicWrite(Path.Combine(folder, key + ".md"), Encoding.UTF8.GetBytes(Markdown.Encode(day.Items)), false);
                    ++written;
                }
            }
            catch (Exception ex) when (DayFile.IsStorageError(ex) || ex is InvalidDataException)
            { errors.Add($"{key} · {ex.Message}"); }
            --remaining;
        }
        return new(folder, written, skipped, errors.ToArray(), remaining);
    }

    public static string Backup(string daysDir, string destination, CancellationToken cancel = default)
    {
        string days = Folder(daysDir);
        var keys = Keys(days);
        if (keys.Length == 0) throw new InvalidDataException("没有可备份的日文件。");
        var final = FreeName(destination, "LocalNote-" + DateTime.Now.ToString("yyyyMMdd-HHmm", CultureInfo.InvariantCulture));
        string temp = final + "." + Guid.NewGuid().ToString("N") + ".partial";
        var files = new List<FileInfoV1>();
        try
        {
            var output = RequireDirectory(Path.Combine(temp, "days"), true);
            foreach (var key in keys)
            {
                cancel.ThrowIfCancellationRequested();
                var raw = Read(FileOf(days, key));
                Document(key, raw);
                WriteNew(FileOf(output, key), raw);
                files.Add(new(key, $"days/{key}.json", raw.Length, Digest(raw)));
            }
            string version = typeof(Archive).Assembly.GetName().Version?.ToString(3) ?? "0.4.0";
            var manifest = new Manifest(1, version, Day.Now(), files.Count, files.ToArray());
            WriteNew(Path.Combine(temp, "manifest.json"), JsonSerializer.SerializeToUtf8Bytes(manifest, Day.Json));
            Validate(temp, cancel);
            if (!Keys(days).SequenceEqual(keys) || files.Any(f => Digest(Read(FileOf(days, f.DateKey))) != f.Sha256))
                throw new IOException("备份过程中本机记录有变化，请重试。");
            cancel.ThrowIfCancellationRequested();
            Directory.Move(temp, final);
            return final;
        }
        finally
        {
            try { if (Directory.Exists(temp)) Directory.Delete(temp, true); }
            catch (Exception e) when (DayFile.IsStorageError(e)) { /* A .partial folder is never importable. */ }
        }
    }

    static (Manifest Data, string Digest) Validate(string root, CancellationToken cancel)
    {
        byte[] raw = Read(Path.Combine(RequireDirectory(root), "manifest.json"));
        var manifest = JsonSerializer.Deserialize<Manifest>(raw, Day.Json);
        if (manifest is not { FormatVersion: 1, DayCount: > 0, Entries: not null } ||
            manifest.Entries.Length != manifest.DayCount || string.IsNullOrWhiteSpace(manifest.AppVersion) ||
            !DateTimeOffset.TryParseExact(manifest.CreatedAt, ["yyyy-MM-dd'T'HH:mm:ssK", "yyyy-MM-dd'T'HH:mm:ss.FFFFFFFK"],
                CultureInfo.InvariantCulture, DateTimeStyles.None, out _) || manifest.CreatedAt.Length < 20 ||
            !(manifest.CreatedAt.EndsWith('Z') || manifest.CreatedAt[^6] is '+' or '-'))
            throw new InvalidDataException("备份版本、日期或清单数量不符。");
        string dir = RequireDirectory(Path.Combine(root, "days"));
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var item in manifest.Entries)
        {
            cancel.ThrowIfCancellationRequested();
            if (item is null) throw new InvalidDataException("清单条目无效。");
            string key = item.DateKey;
            Date(key);
            if (!seen.Add(key) || item.Path != $"days/{key}.json")
                throw new InvalidDataException($"{key} 日期重复或路径不符。");
            var data = Read(FileOf(dir, key));
            if (data.Length != item.ByteCount || Digest(data) != item.Sha256)
                throw new InvalidDataException($"{key} 文件大小或 SHA-256 校验失败。");
            Document(key, data);
        }
        if (!seen.SetEquals(Keys(dir))) throw new InvalidDataException("备份文件与清单不一致。");
        return (manifest, Digest(raw));
    }

    public static RestorePlan Preview(string daysDir, string backup, CancellationToken cancel = default)
    {
        string days = Folder(daysDir), root = Folder(backup);
        if (root.EndsWith(".partial", StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("请选择已完成的备份目录。");
        if (Exists(Pending(days), false)) throw new IOException("请先完成上次恢复的回滚。");
        var (data, hash) = Validate(root, cancel);
        var source = data.Entries.ToDictionary(file => file.DateKey, StringComparer.Ordinal);
        var rows = new List<RestoreEntry>();
        foreach (string key in Keys(days).Union(source.Keys).Order(StringComparer.Ordinal))
        {
            cancel.ThrowIfCancellationRequested();
            string path = FileOf(days, key);
            byte[]? current = Current(path);
            string? before = Hash(current);
            string local = "", restored = "", kind = "localOnly";
            bool damaged = false;
            if (current != null)
            {
                try { local = Markdown.Encode(Document(key, current).Items); }
                catch (InvalidDataException) { local = "本机日文件损坏，将保留原始字节。"; damaged = true; }
            }
            if (source.TryGetValue(key, out var file))
            {
                if (current == null && Exists(path + ".bak", false))
                    throw new IOException($"{key} 主文件缺失但有本机备份，请先核对。");
                byte[] raw = Read(FileOf(Path.Combine(root, "days"), key));
                if (Digest(raw) != file.Sha256) throw new IOException($"{key} 备份已变化。");
                restored = Markdown.Encode(Document(key, raw).Items);
                kind = current == null ? "missing" : damaged ? "corrupt" : before == file.Sha256 ? "same" : "different";
            }
            rows.Add(new(key, kind, local, restored) { LocalHash = before, BackupHash = file?.Sha256 });
        }
        return new(days, root, hash, rows.ToArray());
    }

    static string Safety(string days, Guid id, bool create)
    {
        string dir = RequireDirectory(Path.Combine(Profile(days), "backups"), create);
        dir = RequireDirectory(Path.Combine(dir, "restores"), create);
        return RequireDirectory(Path.Combine(dir, id.ToString("D")), create);
    }

    static void Verify(string path, string? expected)
    {
        if (Hash(Current(path)) != expected) throw new IOException($"{Path.GetFileName(path)} 已变化，请重新核对。");
    }

    // Never trust edited preview rows as write instructions. Re-read both sides, and bind the
    // selection to the original byte hashes even when the rendered text looks unchanged.
    public static string Restore(RestorePlan plan, IEnumerable<string> replace)
    {
        var current = Preview(plan.Days, plan.Backup);
        if (current.ManifestHash != plan.ManifestHash || !current.Entries.SequenceEqual(plan.Entries))
            throw new IOException("预演后记录或备份发生变化，请重新预演。");
        var selection = new HashSet<string>(replace, StringComparer.Ordinal);
        if (!selection.IsSubsetOf(current.Entries.Where(r => r.Kind is "different" or "corrupt").Select(r => r.DateKey)))
            throw new InvalidDataException("只能明确替换存在差异或损坏的日期。");
        var changes = current.Entries.Where(r => r.Kind == "missing" || selection.Contains(r.DateKey))
            .Select(r => new Change(r.DateKey, r.LocalHash, r.BackupHash!)).ToArray();
        if (changes.Length == 0) throw new InvalidDataException("没有需要恢复的日期。");

        string days = RequireDirectory(plan.Days, true), pending = Pending(days);
        var journal = new Journal(Guid.NewGuid(), changes);
        string safety = Safety(days, journal.Id, true);
        string originals = RequireDirectory(Path.Combine(safety, "days"), true);
        string incoming = RequireDirectory(Path.Combine(safety, "incoming"), true);
        string source = RequireDirectory(Path.Combine(plan.Backup, "days"));
        foreach (var change in changes)
        {
            string key = change.DateKey;
            if (change.Before != null)
            {
                WriteNew(FileOf(originals, key), Read(FileOf(days, key)));
                Verify(FileOf(originals, key), change.Before);
            }
            WriteNew(FileOf(incoming, key), Read(FileOf(source, key)));
            Verify(FileOf(incoming, key), change.After);
        }
        var intent = JsonSerializer.SerializeToUtf8Bytes(journal, Day.Json);
        string copy = Path.Combine(safety, "journal.json");
        WriteNew(copy, intent);
        Verify(copy, Digest(intent));
        foreach (var change in changes) Verify(FileOf(days, change.DateKey), change.Before);
        AtomicWrite(pending, intent, false);
        try
        {
            foreach (var change in changes)
            {
                string path = FileOf(days, change.DateKey);
                Verify(path, change.Before);
                // The staged file disappears in the same operation that installs the new bytes.
                File.Move(FileOf(incoming, change.DateKey), path, overwrite: change.Before != null);
            }
            foreach (var change in changes) Verify(FileOf(days, change.DateKey), change.After);
            File.Delete(pending);
            return safety;
        }
        catch (Exception ex)
        {
            Recover(days);
            throw new IOException("恢复未完成，已回滚本批次。" + ex.Message, ex);
        }
    }

    // A failure here must block editing. Never overwrite an external edit while undoing a batch.
    public static void Recover(string daysDir)
    {
        string days = Folder(daysDir), pending = Pending(days);
        string location = Path.Combine(Profile(days), "backups", "restores");
        try
        {
            var raw = Current(pending);
            if (raw is null) return;
            RequireDirectory(days);
            var journal = JsonSerializer.Deserialize<Journal>(raw, Day.Json);
            if (journal is not { Changes.Length: > 0 } || journal.Id == Guid.Empty)
                throw new InvalidDataException("恢复记录无效。");
            location = Safety(days, journal.Id, false);
            Verify(Path.Combine(location, "journal.json"), Digest(raw));
            string originals = RequireDirectory(Path.Combine(location, "days"));
            string incoming = RequireDirectory(Path.Combine(location, "incoming"));
            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (var change in journal.Changes)
            {
                if (change is null || change.After is not { Length: 64 } || !seen.Add(change.DateKey))
                    throw new InvalidDataException("恢复记录的文件清单无效。");
                Date(change.DateKey);
                Verify(FileOf(originals, change.DateKey), change.Before);
            }
            foreach (var change in journal.Changes.Reverse())
            {
                string key = change.DateKey;
                if (Exists(FileOf(incoming, key), false)) continue; // Not installed.
                var target = FileOf(days, key);
                string? now = Hash(Current(target));
                if (now == change.Before) continue; // Already rolled back.
                if (now != change.After) throw new IOException($"{key} 已被其他程序修改。");
                if (change.Before == null) File.Delete(target);
                else
                {
                    var original = Read(FileOf(originals, key));
                    if (Digest(original) != change.Before) throw new IOException($"{key} 安全副本已变化。");
                    AtomicWrite(target, original, true);
                }
                Verify(target, change.Before);
            }
            File.Delete(pending);
        }
        catch (Exception ex) when (DayFile.IsStorageError(ex) || ex is InvalidDataException)
        {
            throw new IOException($"无法完成回滚，已暂停写入。请保留安全副本，排除问题后重试。{location} · {ex.Message}", ex);
        }
    }
}
