using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;

namespace LocalNote.Core;

public sealed record Snapshot(DateOnly Date, Day? Document, string Revision, string? Error = null, bool Draft = false)
{
    public bool HasText => Document?.Items.Any(e => !string.IsNullOrWhiteSpace(e.Text)) == true;
    public string State => Error != null ? "无法读取" : Draft ? "未保存草稿" :
        Revision.Length == 0 ? "无文件" : !HasText ? "空文件" : Document!.Counts.Total == 0 ? "仅记录" : "有待办";

    public static Snapshot Read(string root, DateOnly date, Snapshot? draft = null)
    {
        if (draft?.Date == date) return draft;
        try
        {
            var file = DayFile.Open(root, date);
            return new(date, file.Saved, file.Revision);
        }
        catch (Exception e) when (DayFile.IsStorageError(e)) { return new(date, null, "", e.Message); }
    }

    public IEnumerable<JournalRow> Rows()
    {
        if (Document == null) yield break;
        var path = new Stack<int>();
        for (int i = 0; i < Document.Items.Length; i++)
        {
            var item = Document.Items[i];
            while (path.TryPeek(out int p) && Document.Items[p].Depth >= item.Depth) path.Pop();
            if (string.IsNullOrWhiteSpace(item.Text)) continue;
            yield return new(this, i, path.Reverse().ToArray());
            path.Push(i);
        }
    }
}

public sealed record JournalRow(Snapshot DayView, int Index, int[] Parents)
{
    public Day Document => DayView.Document!;
    public Entry Item => Document.Items[Index];
    public string Path => string.Join(" › ", Parents.Select(i => Document.Items[i].Text));
    public ItemRef? Identity => Document.Identity(Item);
    // A draft's disk revision is unchanged when rows are moved or deleted.
    // Only use an ordinal against the identical unedited byte sequence.
    public string Key => Identity?.Key ?? (DayView.Draft ? $"{Document.DateKey}/draft/{Item.Id}" :
        $"{Document.DateKey}/{DayView.Revision}/{Index}");
    public string Root => Identity != null ? Item.Origin?.Root.Key ?? Key : Key;
    public bool Pending => Item.Kind == Kind.Checkbox && !Item.Struck;
    public string Caption => (Item.Kind switch
    {
        Kind.Checkbox => Item.Checked ? "已勾选" : "未勾选",
        Kind.Bullet => "项目符号", Kind.Numbered => "编号", _ => "正文"
    }) + (Item.ManualStrikethrough ? " · 已划线" : "") + "  " + Item.Text;

    public int Resolve(Day current, string revision)
    {
        if (current.DateKey != Document.DateKey) return -1;
        if (Identity is { } identity)
            return Array.FindIndex(current.Items, item => current.Identity(item)?.Key == identity.Key);
        if (!ReferenceEquals(Document, current) && (DayView.Draft || revision != DayView.Revision)) return -1;
        if (Index >= current.Items.Length || current.Items[Index].Text != Item.Text) return -1;
        return Index;
    }
}

public sealed record SearchResult(JournalRow[] Hits, Snapshot[] Errors);
public static class Journal
{
    public static DateOnly Monday(DateOnly date) => date.AddDays(-(((int)date.DayOfWeek + 6) % 7));

    public static Snapshot[] Week(string root, DateOnly selected, Snapshot? draft = null)
    {
        var start = Monday(selected);
        return Enumerable.Range(0, 7).TakeWhile(i => start.DayNumber + i <= DateOnly.MaxValue.DayNumber)
            .Select(i => Snapshot.Read(root, start.AddDays(i), draft)).ToArray();
    }

    static IEnumerable<DateOnly> Dates(string root, Snapshot? draft, CancellationToken token)
    {
        if (draft != null) yield return draft.Date;
        var folder = Path.Combine(root, "days");
        if (!Directory.Exists(folder)) yield break;
        foreach (var path in Directory.EnumerateFiles(folder, "*.json*"))
        {
            token.ThrowIfCancellationRequested();
            var name = Path.GetFileName(path);
            if (name.Length is not (15 or 19) || !Day.TryDate(name[..10], out var date) || draft?.Date == date) continue;
            if (name[10..] is ".json" or ".json.bak") yield return date;
        }
    }

    public static SearchResult Search(string root, string query, bool all, DateOnly today, Snapshot? draft = null,
        CancellationToken token = default)
    {
        if (string.IsNullOrWhiteSpace(query)) return new([], []);
        query = query.Trim();
        List<JournalRow> hits = [];
        List<Snapshot> errors = [];
        IEnumerable<DateOnly> dates = all ? Dates(root, draft, token).Distinct().OrderBy(d => d > today).ThenByDescending(d => d)
            : Enumerable.Range(0, Math.Min(90, today.DayNumber + 1)).Select(i => today.AddDays(-i));
        foreach (var date in dates)
        {
            token.ThrowIfCancellationRequested();
            var day = Snapshot.Read(root, date, draft);
            if (day.Error != null) errors.Add(day);
            foreach (var hit in day.Rows())
            {
                token.ThrowIfCancellationRequested();
                if (hit.Item.Text.Contains(query, StringComparison.OrdinalIgnoreCase)) hits.Add(hit);
            }
        }
        return new(hits.ToArray(), errors.ToArray());
    }

    public static (Snapshot? Day, DateOnly[] Missing) Previous(string root, DateOnly target, Snapshot? draft = null)
    {
        List<DateOnly> gaps = [];
        for (int offset = 1; offset <= Math.Min(14, target.DayNumber); ++offset)
        {
            var date = target.AddDays(-offset);
            var day = Snapshot.Read(root, date, draft);
            if (day.Error != null) gaps.Add(date);
            else if (day.HasText) return (day, gaps.ToArray());
        }
        return (null, gaps.ToArray());
    }
}

public enum ReviewFilter { All, Done, Pending, Notes, Chosen }
public sealed class WeekReview(Snapshot[] days, DateOnly today)
{
    public Snapshot[] Days { get; } = days;
    public JournalRow[] Rows { get; } = days.SelectMany(d => d.Rows()).ToArray();
    public bool Future(JournalRow row) => row.DayView.Date > today;
    public string Version => string.Join("|", Days.Select(d => d.Error ?? (d.Draft ?
        System.Text.Json.JsonSerializer.Serialize(d.Document, Day.Json) : d.Revision)));

    public IEnumerable<JournalRow> Filter(ReviewFilter filter, ISet<string> selection)
    {
        var last = Rows.Where(r => !Future(r) && r.Item.Kind == Kind.Checkbox)
            .GroupBy(r => r.Root).Select(g => g.Last().Key).ToHashSet();
        return Rows.Where(r => filter switch
        {
            ReviewFilter.Done => !Future(r) && r.Item.Kind == Kind.Checkbox && r.Item.Checked,
            ReviewFilter.Pending => !Future(r) && r.Pending && last.Contains(r.Key),
            ReviewFilter.Notes => !Future(r) && r.Item.Kind != Kind.Checkbox,
            ReviewFilter.Chosen => selection.Contains(r.Key),
            _ => true
        });
    }

    // Matching Mac reports are readable excerpts. Daily Markdown uses a separate encoder.
    public string Report(ISet<string> selection, bool markdown, bool includeParents)
    {
        if (Days.Length == 0) return "";
        bool year = Days[0].Date.Year != Days[^1].Date.Year;
        string Short(DateOnly date) => (year ? $"{date.Year:D4}/" : "") + $"{date.Month}/{date.Day}";
        var lines = new List<string>
        {
            (markdown ? "## " : "") + Short(Days[0].Date) + "–" + Short(Days[^1].Date) + " 工作回顾"
        };
        const string weekdays = "日一二三四五六";
        foreach (var group in Rows.Where(r => selection.Contains(r.Key)).GroupBy(r => r.DayView.Date))
        {
            var date = group.Key;
            lines.Add((markdown ? "### " : "") + $"{date.Month}/{date.Day} 周{weekdays[(int)date.DayOfWeek]}" +
                (date > today ? " · 安排" : ""));
            var written = new HashSet<int>();
            var chosen = group.Select(r => r.Index).ToHashSet();
            foreach (var row in group)
            {
                int depth = 0;
                foreach (int index in row.Parents)
                {
                    if (!includeParents && !chosen.Contains(index)) continue;
                    if (written.Add(index))
                        lines.Add(new string(' ', depth * 2) + (markdown ? "- " : "") + row.Document.Items[index].Text);
                    ++depth;
                }
                if (!written.Add(row.Index)) continue;
                var item = row.Item;
                string prefix = markdown ? "- " : "";
                if (item.Kind == Kind.Checkbox)
                    prefix += markdown ? item.Checked ? "[x] " : "[ ] " : item.Checked ? "✓ " : "○ ";
                string text = item.Text;
                if (item.ManualStrikethrough && !item.Checked)
                    text = markdown ? $"~~{text}~~" : "（已划线）" + text;
                lines.Add(new string(' ', depth * 2) + prefix + text);
            }
        }
        return string.Join("\n", lines);
    }
}
