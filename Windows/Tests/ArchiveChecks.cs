using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading;
using LocalNote.Core;

namespace LocalNote.Tests;

internal static class ArchiveChecks
{
    public static int Run()
    {
        int count = 0;
        void Check(bool ok, string message)
        {
            if (!ok) throw new InvalidOperationException(message);
            ++count;
        }
        void Refuses(Action action, string reason)
        {
            try { action(); }
            catch (Exception e) when (DayFile.IsStorageError(e) || e is InvalidDataException or OperationCanceledException)
            { ++count; return; }
            throw new InvalidOperationException("Expected refusal: " + reason);
        }

        var root = Directory.CreateTempSubdirectory("LocalNote-Archive-").FullName;
        try
        {
            var input = Path.Combine(AppContext.BaseDirectory, "Fixtures", "ArchiveV1");
            var profile = Path.Combine(root, "示例 数据");
            var days = Path.Combine(profile, "days");
            string Local(int n) => Path.Combine(days, $"2026-12-{n}.json");
            string From(int n) => Path.Combine(input, "days", $"2026-12-{n}.json");
            var plan = Archive.Preview(days, input);
            Check(plan.Entries.Length == 7 && plan.Entries.All(e => e.Kind == "missing") &&
                !Directory.Exists(profile), "Swift v1 read-only preview");
            Archive.Restore(plan, []);
            var copy = Archive.Backup(days, root);
            foreach (int n in new[] {14, 15, 16, 17, 18, 19, 21})
            {
                byte[] raw = File.ReadAllBytes(From(n));
                Check(File.ReadAllBytes(Local(n)).SequenceEqual(raw), "verbatim import " + n);
                Check(File.ReadAllBytes(Path.Combine(copy, "days", Path.GetFileName(From(n)))).SequenceEqual(raw),
                    "verbatim backup " + n);
            }
            Check(Archive.Preview(days, copy).Entries.All(e => e.Kind == "same"), "identical round trip");
            Check(Archive.Backup(days, root) != copy, "no backup overwrite");
            var range = Archive.PreviewExport(days, new(2026,12,14), new(2026,12,20));
            Check(range is { Ready: 5, Missing: 1, Empty: 1, Failures.Length: 0, DraftDate: null }, "preview exact counts");
            var draft = Day.Empty(new(2026,12,20)) with { Items = [new Entry { Text = "还没保存" }] };
            var all = Archive.PreviewExport(days, null, null, draft);
            Check(all is { Ready: 7, Missing: 0, Empty: 1, DraftDate: "2026-12-20" } &&
                all.To == new DateOnly(2026,12,21) && !File.Exists(Local(20)), "all dates includes unsaved draft without writing");
            var export = Archive.Export(days, root, new(2026,12,14), new(2026,12,20));
            Check(export is { Written: 5, Skipped: 2, Failures.Length: 0, Unprocessed: 0 }, "inclusive dates and empty day");
            const string text = "- [ ] 灰度发布\n\t- [x] ~~核对名单~~\n\t- [ ] 确认上线时间\n\t私人备注：周一先单独问小林";
            Check(File.ReadAllBytes(Path.Combine(export.Directory, "2026-12-18.md")).SequenceEqual(Encoding.UTF8.GetBytes(text)),
                "complete daily Markdown, LF without BOM");
            var cancelled = new CancellationToken(true);
            var partial = Archive.Export(days, root, new(2026,12,14), new(2026,12,20), cancelled);
            Check(partial.Directory != export.Directory && partial.Written == 0 && partial.Unprocessed + partial.Skipped == 7,
                "cancelled export keeps the previous result");
            Refuses(() => Archive.Backup(days, root, cancelled), "cancel backup");
            Check(!Directory.EnumerateDirectories(root, "*.partial").Any(), "no incomplete backup published");

            var manifest = Path.Combine(copy, "manifest.json");
            var original = File.ReadAllBytes(manifest);
            void InvalidManifest(Action<JsonNode> mutate)
            {
                var data = JsonNode.Parse(original)!;
                mutate(data);
                File.WriteAllText(manifest, data.ToJsonString());
                Refuses(() => Archive.Preview(days, copy), "invalid manifest");
                File.WriteAllBytes(manifest, original);
            }
            InvalidManifest(m => m["formatVersion"] = 2);
            InvalidManifest(m => m["dayCount"] = 6);
            InvalidManifest(m => m["entries"]![0]!["path"] = "../days/2026-12-14.json");
            InvalidManifest(m => m["entries"]![1] = m["entries"]![0]!.DeepClone());
            InvalidManifest(m => m["entries"]![0]!["sha256"] = new string('0',64));
            InvalidManifest(m => m["createdAt"] = "2026-12-21T00:00:00");
            InvalidManifest(m => m["entries"]![0] = null);
            var extra = Path.Combine(copy, "days", "2026-12-22.json");
            File.WriteAllText(extra, "{}");
            Refuses(() => Archive.Preview(days, copy), "unlisted file");
            File.Delete(extra);
            var tampered = Path.Combine(copy, "days", "2026-12-14.json");
            File.Delete(tampered);
            Refuses(() => Archive.Preview(days, copy), "missing file");
            File.Copy(From(14), tampered);
            Refuses(() => Archive.Preview(days, export.Directory), "no import of Markdown");
            Refuses(() => Archive.Restore(plan, []), "stale preview");

            File.Delete(Local(14));
            File.WriteAllText(Local(15), "{bad");
            File.AppendAllText(Local(16), " ");
            File.WriteAllText(Local(20), JsonSerializer.Serialize(Day.Empty(new(2026,12,20)), Day.Json));
            File.WriteAllText(Local(14) + ".bak", "old");
            Refuses(() => Archive.Preview(days, copy), "ambiguous missing file");
            File.Delete(Local(14) + ".bak");
            var mixed = Archive.Preview(days, copy);
            Check(mixed.Entries.Select(e => e.Kind).SequenceEqual(new[]
                {"missing","corrupt","different","same","same","same","localOnly","same"}), "classify the complete union");
            Refuses(() => Archive.Restore(mixed, ["2026-12-20"]), "never replace a local-only day");
            Check(!File.Exists(Local(14)), "validate selection before write");
            Refuses(() => Archive.Backup(days, root), "corrupt source");
            var errors = Archive.Export(days, root, new(2026,12,14), new(2027,1,1));
            Check(errors is { Written: 4, Skipped: 14, Failures.Length: 1 } && errors.Failures[0].Contains("2026-12-15"),
                "continue after a bad day across a year boundary");
            File.AppendAllText(tampered, " ");
            Refuses(() => Archive.Restore(mixed, []), "backup changed after preview");
            File.Copy(From(14), tampered, true);
            Check(!File.Exists(Local(14)), "no partial write");
            var before = File.ReadAllBytes(Local(16));
            Archive.Restore(mixed, []);
            Check(File.Exists(Local(14)) && File.ReadAllText(Local(15)) == "{bad" &&
                File.ReadAllBytes(Local(16)).SequenceEqual(before) && File.Exists(Local(20)), "fill missing only");
            File.Delete(Local(14));
            var safety = Archive.Restore(Archive.Preview(days, copy), ["2026-12-15", "2026-12-16"]);
            Check(File.ReadAllText(Path.Combine(safety, "days", "2026-12-15.json")) == "{bad" &&
                File.ReadAllBytes(Local(15)).SequenceEqual(File.ReadAllBytes(From(15))), "explicit corrupt replacement and safety copy");

            // Re-create the exact disk state after two renames but before the third and before commit.
            var pending = Path.Combine(profile, "restore-pending.json");
            File.Copy(Path.Combine(safety, "journal.json"), pending);
            File.Move(Local(16), Path.Combine(safety, "incoming", "2026-12-16.json"));
            File.WriteAllBytes(Local(16), before);
            File.AppendAllText(Local(15), " external");
            Refuses(() => Archive.Recover(days), "external edit while interrupted");
            Check(File.Exists(pending) && File.ReadAllText(Local(15)).EndsWith(" external"), "keep journal and foreign bytes");
            Refuses(() => Archive.Preview(days, input), "block overlapping restores");
            File.Copy(From(15), Local(15), true);
            Archive.Recover(days);
            Archive.Recover(days);
            Check(!File.Exists(pending) && !File.Exists(Local(14)) && File.ReadAllText(Local(15)) == "{bad" &&
                File.ReadAllBytes(Local(16)).SequenceEqual(before), "idempotent recovery including absent and damaged originals");

            File.Copy(From(17), Local(15), true);
            Refuses(() => Archive.Backup(days, root), "mismatched document date");
            var day = JsonNode.Parse(File.ReadAllBytes(From(15)))!;
            day["schemaVersion"] = 2;
            File.WriteAllText(Local(15), day.ToJsonString());
            Refuses(() => Archive.Backup(days, root), "unknown day format");
            day["schemaVersion"] = 1;
            day["items"]!.AsArray().Add(day["items"]![0]!.DeepClone());
            File.WriteAllText(Local(15), day.ToJsonString());
            Refuses(() => Archive.Backup(days, root), "duplicate item id");
            Console.WriteLine($"Archive v1: {count} assertions");
            return count;
        }
        finally { Directory.Delete(root, recursive: true); }
    }
}
