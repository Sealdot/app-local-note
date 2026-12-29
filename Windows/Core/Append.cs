using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace LocalNote.Core;

public sealed record CarryPlan(Snapshot Source, Snapshot Target, Entry[] Items, int Duplicates, int Copies)
{
    public static bool Eligible(Entry item) => item.Kind == Kind.Checkbox && !item.Struck &&
        !string.IsNullOrWhiteSpace(item.Text);

    static bool Intact(string root, JournalRow row)
    {
        var item = row.Item;
        var expected = item.Origin?.Root.Key;
        var date = row.DayView.Date;
        // References must lead strictly backwards to the stated root. Never
        // reconnect by label, index, or a newly generated ID after replacement.
        while (item.Origin is { } link)
        {
            if (link.Root.Key != expected || !Day.TryDate(link.Source.DateKey, out var earlier) || earlier >= date)
                return false;
            var document = Snapshot.Read(root, earlier).Document;
            var previous = document?.Items.FirstOrDefault(e => document.Identity(e)?.Key == link.Source.Key);
            if (previous == null) return false;
            if (previous.Origin == null) return link.Source.Key == expected;
            date = earlier;
            item = previous;
        }
        return true;
    }

    public static CarryPlan Create(string root, Snapshot source, Snapshot target, IReadOnlyDictionary<int, string> chosen,
        bool allowCopy)
    {
        if (source.Date >= target.Date || source.Document == null || target.Document == null ||
            source.Draft || target.Draft) throw new IOException("需要已保存的历史记录和可写的目标日");
        var rows = source.Document.Items;
        var roots = target.Document.Items.Where(r => r.Origin != null).Select(r => r.Origin!.Root.Key).ToHashSet();
        var included = new SortedSet<int>();
        var links = new Dictionary<int, Origin?>();
        var paths = source.Rows().ToDictionary(r => r.Index);
        int skipped = 0, copies = 0;
        foreach (var i in chosen.Keys.Order())
        {
            if (!paths.TryGetValue(i, out var row) || string.IsNullOrWhiteSpace(chosen[i]))
                throw new IOException("所选行不存在或内容为空");
            var item = row.Item;
            if (item.Kind == Kind.Checkbox && !Eligible(item)) throw new IOException("只能续做未完成的待办");
            if (row.Identity is not { } direct || !Intact(root,row))
            {
                if (!allowCopy) throw new IOException("来源断开或缺少可靠标识，需确认独立复制，无法关联或去重");
                links[i] = null;
                copies++;
            }
            else
            {
                var original = item.Origin?.Root ?? direct;
                if (!roots.Add(original.Key)) { skipped++; continue; }
                links[i] = new(direct, original);
            }
            included.Add(i);
            foreach (int parent in row.Parents)
                if (!string.IsNullOrWhiteSpace(rows[parent].Text)) included.Add(parent);
        }
        List<Entry> batch = [];
        foreach (int i in included)
        {
            bool selected = links.TryGetValue(i, out var origin);
            batch.Add(new()
            {
                Kind = selected ? rows[i].Kind : Kind.Text,
                Text = selected ? chosen[i] : rows[i].Text,
                Depth = paths[i].Parents.Count(included.Contains),
                ManualStrikethrough = selected && rows[i].ManualStrikethrough,
                Origin = origin
            });
        }
        return new(source, target, batch.ToArray(), skipped, copies);
    }

    public void Verify(string root, DayFile target, DateOnly today)
    {
        if (Target.Date != today || target.Date != today || target.Revision != Target.Revision ||
            !target.Unchanged() || DayFile.Open(root, Source.Date).Revision != Source.Revision)
            throw new IOException("日期、来源或目标已变化，请重新预览");
        var links = Items.Where(e => e.Origin != null).Select(e => e.Origin!.Source.Key).ToHashSet();
        foreach (var row in Source.Rows())
            if (links.Remove(row.Key) && !Intact(root,row)) throw new IOException("来源链已变化，请重新预览");
        if (links.Count != 0) throw new IOException("来源行已变化，请重新预览");
    }
}

public sealed class QuickDraft(DateOnly today)
{
    public DateOnly Date { get; private set; } = today;
    public string Text { get; set; } = "";
    public Kind Kind { get; set; } = Kind.Checkbox;
    public string Line => string.Join(" ", Text.ReplaceLineEndings("\n").Split('\n',
        StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries));
    public bool Writing { get; private set; }
    public void ResetDate(DateOnly now) { if (Text.Length == 0) Date = now; }
    public string? Submit(DateOnly now, bool repeat, Action<DateOnly, Entry> write)
    {
        if (Writing || repeat) return "";
        if (now != Date)
        {
            Date = now;
            return $"日期已变为 {Day.Key(now)}，请再次确认写入";
        }
        if (Line.Length == 0) return "请输入内容";
        Writing = true;
        try
        {
            write(now, new Entry { Text = Line, Kind = Kind });
            Text = "";
            return null;
        }
        catch (Exception e) when (DayFile.IsStorageError(e)) { return "未保存，草稿已保留。" + e.Message; }
        finally { Writing = false; }
    }
}
