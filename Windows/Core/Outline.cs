using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;

namespace LocalNote.Core;

// WPF and the Mac field editor both address text with UTF-16 offsets.
public readonly record struct Caret(int Row, int Offset);
public readonly record struct SpanRows(Caret Start, Caret End)
{
    public SpanRows(Caret caret) : this(caret, caret) { }
    public static SpanRows Between(Caret a, Caret b) =>
        a.Row < b.Row || a.Row == b.Row && a.Offset <= b.Offset ? new(a, b) : new(b, a);
    public bool Multi => Start.Row != End.Row;
    public (int Left, int Right) Bounds(int index, Entry item) =>
        (index == Start.Row ? Start.Offset : 0, index == End.Row ? End.Offset : item.Text.Length);
}

public sealed partial class Outline(Day day)
{
    public Day Document { get; private set; } = day;
    public Entry[] Rows => Document.Items;
    public Caret Focus { get; private set; }
    readonly List<(Day Day, Caret Position)> undo = [], redo = [];
    long lastInput;
    string? typingId;

    public bool Undo(Caret caret) => Restore(undo, redo, caret);
    public bool Redo(Caret caret) => Restore(redo, undo, caret);
    bool Restore(List<(Day Day, Caret Position)> from, List<(Day Day, Caret Position)> to, Caret caret)
    {
        if (from.Count == 0) return false;
        to.Add((Document, caret));
        var (previous, pos) = from[^1];
        from.RemoveAt(from.Count - 1);
        Document = previous with { UpdatedAt = Day.Now() };
        RefreshFolds();
        Focus = pos;
        typingId = null;
        return true;
    }

    // Restrict parent recalculation to the changed branches. A checkbox with
    // no descendants, or one explicitly toggled by the user, stays manual.
    static void Parents(IReadOnlyList<Entry> list, int index, HashSet<string> ids)
    {
        var depth = list[index].Depth;
        for (int i = index - 1; i >= 0 && depth > 0; --i)
        {
            if (list[i].Depth >= depth) continue;
            depth = list[i].Depth;
            if (list[i].Kind == Kind.Checkbox) ids.Add(list[i].Id);
        }
    }

    static int End(IReadOnlyList<Entry> list, int root)
    {
        int end = root + 1;
        while (end < list.Count && list[end].Depth > list[root].Depth) ++end;
        return end;
    }

    bool Commit(List<Entry> list, Caret before, Caret after, HashSet<string>? parents = null, string? typing = null,
        Action<Day>? persist = null)
    {
        var now = Day.Now();
        if (parents is { Count: > 0 })
        {
            for (int i = list.Count - 1; i >= 0; --i)
            {
                var row = list[i];
                if (row.Kind != Kind.Checkbox || !parents.Contains(row.Id)) continue;
                int end = End(list, i);
                if (end == i + 1) continue;
                bool done = true;
                for (int j = i + 1; j < end; ++j)
                    if (!list[j].Struck) { done = false; break; }
                if (row.Checked != done) list[i] = row with { Checked = done, UpdatedAt = now };
            }
        }

        if (list.SequenceEqual(Rows)) return false;
        var next = Document with { Items = list.ToArray(), UpdatedAt = now };
        persist?.Invoke(next);
        long ticks = Environment.TickCount64;
        if (typing == null || typing != typingId || Focus != before || ticks - lastInput > 800)
        {
            undo.Add((Document, before));
            if (undo.Count > 100) undo.RemoveAt(0);
        }
        redo.Clear();
        lastInput = ticks;
        typingId = typing;
        Document = next;
        RefreshFolds();
        Focus = after;
        return true;
    }

    public bool Add() => Commit([.. Rows, new Entry { Kind = Kind.Checkbox }],
        Rows.Length == 0 ? default : new(Rows.Length - 1, Rows[^1].Text.Length), new(Rows.Length, 0));

    public bool Type(int i, string text, int offset, int previous)
    {
        if (Rows[i].Text == text) return false;
        if (Regex.IsMatch(text, @"^[0-9]+[.)] \z") && offset == text.Length)
            return ChangeKind(new(i, previous), Kind.Numbered, clear: true);
        List<Entry> list = [.. Rows];
        list[i] = list[i] with { Text = text, UpdatedAt = Day.Now() };
        return Commit(list, new(i, previous), new(i, offset), typing: list[i].Id);
    }

    public bool Enter(SpanRows range)
    {
        if (range.Multi)
        {
            var first = Rows[range.Start.Row];
            return Replace(range, "", [new Entry { Kind = first.Kind, Depth = first.Depth, Checked = first.Checked,
                ManualStrikethrough = first.ManualStrikethrough }, new Entry { Kind = first.Kind, Depth = first.Depth }]);
        }
        var (i, start) = range.Start;
        var row = Rows[i];
        List<Entry> list = [.. Rows];
        int insert = End(list, i);
        var next = new Entry { Kind = row.Kind, Depth = row.Depth };
        var ids = new HashSet<string>();
        if (start < row.Text.Length)
        {
            list[i] = row with { Text = row.Text[..start], UpdatedAt = Day.Now() };
            next = next with { Text = row.Text[range.End.Offset..] };
            insert = i + 1;
            ids.Add(next.Id);
        }
        list.Insert(insert, next);
        Parents(list, insert, ids);
        return Commit(list, range.Start, new(insert, 0), ids);
    }

    public bool Toggle(Caret pos)
    {
        var row = Rows[pos.Row];
        if (row.Kind != Kind.Checkbox) return Strike(new(pos));
        List<Entry> list = [.. Rows];
        list[pos.Row] = row with { Checked = !row.Checked, UpdatedAt = Day.Now() };
        var ids = new HashSet<string>();
        Parents(list, pos.Row, ids);
        return Commit(list, pos, pos, ids);
    }

    public bool Strike(SpanRows range)
    {
        List<Entry> list = [.. Rows];
        var ids = new HashSet<string>();
        bool strike = Copy(range, whole: true).Any(e => !e.ManualStrikethrough);
        for (int i = range.Start.Row; i <= range.End.Row; ++i)
        {
            Parents(list, i, ids);
            if (list[i].ManualStrikethrough != strike)
                list[i] = list[i] with { ManualStrikethrough = strike, UpdatedAt = Day.Now() };
        }
        return Commit(list, range.Start, range.Start, ids);
    }

    public bool ChangeKind(Caret pos, Kind kind, bool clear = false)
    {
        List<Entry> list = [.. Rows];
        var i = pos.Row;
        var row = list[i];
        if (row.Kind == kind && !clear) return false;
        list[i] = row with { Kind = kind, Checked = kind == Kind.Checkbox && row.Checked,
            Text = clear ? "" : row.Text, UpdatedAt = Day.Now() };
        var ids = new HashSet<string>();
        Parents(list, i, ids);
        if (kind == Kind.Checkbox) ids.Add(row.Id);
        return Commit(list, pos, clear ? new(i, 0) : pos, ids);
    }

    public bool Shift(Caret pos, int delta, bool exitList = false)
    {
        int i = pos.Row;
        var row = Rows[i];
        if (delta > 0 && (i == 0 || Rows[i - 1].Depth < row.Depth || row.Depth >= 1024)) return false;
        if (delta < 0 && row.Depth == 0) return exitList && ChangeKind(pos, Kind.Checkbox);
        var ids = new HashSet<string>();
        Parents(Rows, i, ids);
        List<Entry> list = [.. Rows];
        int end = End(list, i);
        for (int j = i; j < end; ++j)
        {
            if (list[j].Depth + delta > 1024) return false;
            list[j] = list[j] with { Depth = list[j].Depth + delta, UpdatedAt = Day.Now() };
        }
        if (delta > 0 && row.Kind == Kind.Checkbox && string.IsNullOrWhiteSpace(row.Text))
            list[i] = list[i] with { Kind = Kind.Numbered, Checked = false };
        if (exitList && !(row.Kind == Kind.Numbered && row.Depth > 1))
        {
            list[i] = list[i] with { Kind = Kind.Checkbox };
            ids.Add(row.Id);
        }
        Parents(list, i, ids);
        return Commit(list, pos, pos, ids);
    }

    public bool EmptyBackspace(int i)
    {
        var row = Rows[i];
        if (row.Text.Length != 0) return false;
        if (row.Kind is Kind.Numbered or Kind.Bullet) return Shift(new(i, 0), -1, true);
        return Delete(new(new Caret(i, 0)));
    }

    public Entry[] Copy(SpanRows range, bool whole = false)
    {
        var result = new List<Entry>();
        for (int i = range.Start.Row; i <= range.End.Row; ++i)
        {
            var item = Rows[i];
            var (left, right) = range.Bounds(i, item);
            result.Add(whole ? item : item with { Text = item.Text[left..right] });
        }
        return result.ToArray();
    }

    public bool Delete(SpanRows range) => Replace(range, "");
    public bool Replace(SpanRows range, string text, Entry[]? fragment = null)
    {
        int start = range.Start.Row, stop = range.End.Row;
        var list = new List<Entry>();
        var ids = new HashSet<string>();
        var removed = new Stack<int>();
        var now = Day.Now();
        bool deleting = text == "" && fragment == null;
        var point = range.Start;
        bool firstGone = false;
        for (int i = 0; i < Rows.Length; ++i)
        {
            var item = Rows[i];
            while (removed.TryPeek(out int d) && d >= item.Depth) removed.Pop();
            if (i >= start && i <= stop)
            {
                var (left, right) = range.Bounds(i, item);
                bool replace = i == start && !deleting;
                if (!replace || fragment != null) Parents(Rows, i, ids);
                if (!replace && left == 0 && right == item.Text.Length)
                {
                    if (i == start) firstGone = true;
                    removed.Push(item.Depth);
                    continue;
                }
                if (replace && fragment is { Length: > 0 })
                {
                    foreach (var source in fragment)
                    {
                        var fresh = new Entry { Kind = source.Kind, Text = source.Text, Depth = source.Depth,
                            ManualStrikethrough = source.ManualStrikethrough, Checked = source.Checked };
                        if (list.Count == start) fresh = fresh with { Text = item.Text[..left] + fresh.Text };
                        list.Add(fresh);
                        Parents(list, list.Count - 1, ids);
                        ids.Add(fresh.Id);
                    }
                    point = new(list.Count - 1, list[^1].Text.Length);
                    list[^1] = list[^1] with { Text = list[^1].Text + item.Text[right..] };
                    continue;
                }
                var insert = replace ? text : "";
                if (i == start) point = new(i, left + insert.Length);
                if (insert.Length > 0 || left != right)
                    item = item with { Text = item.Text[..left] + insert + item.Text[right..], UpdatedAt = now };
            }
            if (removed.Count > 0) item = item with { Depth = item.Depth - removed.Count, UpdatedAt = now };
            list.Add(item);
        }
        if (firstGone) point = start == 0 ? default : new(start - 1, list[start - 1].Text.Length);
        return Commit(list, range.Start, point, ids);
    }

    public string Prefix(int i)
    {
        var item = Rows[i];
        if (item.Kind != Kind.Numbered) return item.Kind == Kind.Bullet ? "•" : "";
        int number = 1;
        for (int j = i - 1; j >= 0; --j)
        {
            if (Rows[j].Depth < item.Depth) break;
            if (Rows[j].Depth > item.Depth) continue;
            if (Rows[j].Kind != Kind.Numbered) break;
            number++;
        }
        if (item.Depth == 2) return (char)(96 + Math.Min(number, 26)) + ".";
        if (item.Depth < 3) return number + ".";
        string roman = "";
        number = Math.Min(20, number);
        foreach (var (value, token) in new[] { (10,"x"), (9,"ix"), (5,"v"), (4,"iv"), (1,"i") })
            while (number >= value) { roman += token; number -= value; }
        return roman + ".";
    }
}
