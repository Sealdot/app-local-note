using System;
using System.Collections.Generic;
using System.Linq;

namespace LocalNote.Core;

public sealed partial class Outline
{
    readonly HashSet<string> folds = [];
    public bool Folded(int row) => folds.Contains(Rows[row].Id);
    public int Descendants(int row) => End(Rows, row) - row - 1;
    public bool CanFold(int row)
    {
        var parent = Rows[row];
        if (parent.Kind != Kind.Checkbox || !parent.Checked || string.IsNullOrWhiteSpace(parent.Text)) return false;
        int end = End(Rows, row);
        for (int i = row + 1; i < end; i++)
        {
            var child = Rows[i];
            if (string.IsNullOrWhiteSpace(child.Text) ||
                !(child.Kind == Kind.Checkbox ? child.Checked : child.ManualStrikethrough)) return false;
        }
        return end > row + 1;
    }

    public bool ToggleFold(int row)
    {
        if (folds.Remove(Rows[row].Id)) return true;
        return CanFold(row) && folds.Add(Rows[row].Id);
    }

    void RefreshFolds()
    {
        if (folds.Count == 0) return;
        folds.RemoveWhere(id =>
        {
            int i = Array.FindIndex(Rows, r => r.Id == id);
            return i < 0 || !CanFold(i);
        });
    }

    public bool Reveal(int start, int end)
    {
        if (folds.Count == 0) return false;
        bool changed = false;
        for (int i = 0; i <= end; i++)
            if (Folded(i) && End(Rows, i) > start) changed |= folds.Remove(Rows[i].Id);
        return changed;
    }

    public bool Hidden(int row)
    {
        if (folds.Count == 0) return false;
        int depth = Rows[row].Depth;
        for (int i = row - 1; i >= 0 && depth > 0; --i)
            if (Rows[i].Depth < depth)
            {
                if (Folded(i)) return true;
                depth = Rows[i].Depth;
            }
        return false;
    }

    public int Adjacent(int row, int delta)
    {
        int next = row + delta;
        while (next >= 0 && next < Rows.Length && Hidden(next)) next += delta;
        return next < 0 || next >= Rows.Length ? row : next;
    }

    public int Sibling(int row, int direction)
    {
        if (direction is not (-1 or 1)) return -1;
        int next = row + direction;
        while (next >= 0 && next < Rows.Length && Rows[next].Depth > Rows[row].Depth) next += direction;
        return next >= 0 && next < Rows.Length && Rows[next].Depth == Rows[row].Depth ? next : -1;
    }

    public bool Move(Caret pos, int direction)
    {
        int i = pos.Row, sibling = Sibling(i, direction);
        if (sibling < 0 || Hidden(i)) return false;
        int end = End(Rows, i);
        var rows = Rows.ToList();
        int destination = direction < 0 ? sibling : End(Rows, sibling) - (end - i);
        rows.RemoveRange(i, end - i);
        rows.InsertRange(destination, Rows[i..end]);
        return Commit(rows, pos, new(destination, pos.Offset));
    }

    // Publish the whole append only after persistence succeeds, as one undo step.
    public bool Append(Entry[] additions, Action<Day> persist)
    {
        if (additions.Length == 0) return false;
        return Commit([.. Rows, .. additions], Focus, new(Rows.Length, additions[0].Text.Length), persist: persist);
    }
}
