using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using LocalNote.Core;

namespace LocalNote;

internal sealed class ReportDraft
{
    internal readonly HashSet<string> Selection = [];
    // Each format is editable. Switching a combo box must not relabel or discard a manual draft.
    readonly string[] texts = ["", ""];
    readonly string?[] sources = new string?[2];
    readonly bool[] stale = new bool[2];
    internal int Format;
    internal bool WithPaths = true;
    internal string Text { get => texts[Format]; set => texts[Format] = value; }
    internal string? Basis { get => sources[Format]; set => sources[Format] = value; }
    internal bool Stale { get => stale[Format]; set => stale[Format] = value; }
    internal bool HasContent => texts.Any(text => text.Length > 0);
    internal void Invalidate() { Array.Fill(stale, true); Selection.Clear(); }
    internal void Reset()
    {
        Array.Fill(texts, "");
        Array.Clear(sources);
        Array.Clear(stale);
        Selection.Clear();
    }
}

internal sealed class ReviewWindow : Companion
{
    readonly Dictionary<DateOnly, ReportDraft> reports;
    internal readonly ComboBox Filter = Choice("回顾筛选", "全部", "已勾选", "待跟进", "记录", "已选");
    internal readonly ComboBox Format = Choice("周报格式", "Markdown", "纯文本");
    readonly CheckBox paths = new() { Content = "带父标题", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(5) };
    internal readonly TextBox Manuscript = Input("周报草稿", true);
    internal readonly StackPanel List = new();
    readonly TextBlock title = Note("",16), summary = Note(""), count = Note("");
    readonly ScrollViewer scroll;
    internal DateOnly Monday;
    internal WeekReview? Review;
    internal ReportDraft Draft = null!;
    internal Task Pending = Task.CompletedTask;
    int generation;
    bool loading;

    internal ReviewWindow(JournalWindow owner, Dictionary<DateOnly, ReportDraft> drafts)
        : base(owner, "周回顾与周报", 700, 710)
    {
        reports = drafts;
        Bar(Toolbar, ActionButton("上周", () => Step(-7)), title, ActionButton("下周", () => Step(7)),
            ActionButton("本周", () => Load(Day.Today)), ActionButton("刷新", () => Load(Monday)));
        Toolbar.Children.Add(summary);
        Bar(Toolbar, Filter, count);
        scroll = ScrollList(List);
        Body.Children.Add(scroll);
        Bar(Bottom, Format, paths, ActionButton("整理周报", () => Generate(false), true),
            ActionButton("复制当前稿", () => CopyText(Manuscript.Text)),
            ActionButton("清空草稿", () =>
            {
                if (!Confirm("清空本周的 Markdown、纯文本草稿和已选行？")) return;
                Draft.Reset();
                Manuscript.Clear();
                Render();
            }));
        Manuscript.Height = 140;
        Bottom.Children.Add(Manuscript);
        Filter.SelectionChanged += (_, _) => Render();
        Format.SelectionChanged += (_, _) =>
        {
            if (loading || Format.SelectedIndex < 0) return;
            Draft.Format = Format.SelectedIndex;
            loading = true;
            Manuscript.Text = Draft.Text;
            Manuscript.IsUndoEnabled = false;
            Manuscript.IsUndoEnabled = true;
            loading = false;
            Changed();
        };
        paths.Click += (_, _) => { Draft.WithPaths = paths.IsChecked == true; Changed(); };
        Manuscript.TextChanged += (_, _) => { if (!loading) { Draft.Text = Manuscript.Text; Changed(); } };
        Closed += (_, _) => generation++;
        Load(owner.Date);
    }

    internal override void Resume()
    {
        base.Resume();
        Load(Monday);
    }

    void Step(int offset)
    {
        if (Monday.DayNumber + offset >= 0 && Monday.DayNumber + offset <= DateOnly.MaxValue.DayNumber)
            Load(Monday.AddDays(offset));
    }

    internal void Load(DateOnly selected)
    {
        Monday = Journal.Monday(selected);
        title.Text = Day.Key(Monday) + " — " +
            Day.Key(Monday.AddDays(Math.Min(6, DateOnly.MaxValue.DayNumber - Monday.DayNumber)));
        if (!reports.TryGetValue(Monday, out var draft)) reports[Monday] = draft = new();
        Draft = draft;
        loading = true;
        Format.SelectedIndex = Draft.Format;
        paths.IsChecked = Draft.WithPaths;
        Manuscript.Text = Draft.Text;
        Manuscript.IsUndoEnabled = false;
        Manuscript.IsUndoEnabled = true;
        loading = false;
        Review = null;
        List.Children.Clear();
        count.Text = "";
        summary.Text = "正在读取本周记录…";
        Pending = Refresh(++generation, Monday, JournalView.Root, JournalView.Draft);
    }

    async Task Refresh(int request, DateOnly monday, string root, Snapshot? draft)
    {
        var days = await Task.Run(() => Journal.Week(root, monday, draft));
        if (generation != request) return;
        Review = new(days, Day.Today);
        var present = Review.Rows.Select(r => r.Key).ToHashSet();
        if (Draft.Selection.RemoveWhere(k => !present.Contains(k)) > 0) Draft.Stale = true;
        summary.Text = string.Join("  ·  ", days.Select(d => $"{d.Date:MM/dd} {d.State}")) +
            (days.Any(d => d.Error != null) ? "  ·  结果不完整" : "");
        Render();
    }

    void Render()
    {
        if (Review == null) return;
        List.Children.Clear();
        var rows = Review.Filter((ReviewFilter)Filter.SelectedIndex, Draft.Selection).ToList();
        if (rows.Count == 0) List.Children.Add(Note("这项筛选下没有记录。可以查看上周。"));
        DateOnly? last = null;
        foreach (var row in rows)
        {
            var date = row.DayView.Date;
            if (last != date)
            {
                List.Children.Add(Note((Review.Future(row) ? "未来安排 · " : "") + Day.Key(date),15));
                last = date;
            }
            var panel = new DockPanel { Margin = new Thickness(0,3,0,3) };
            var go = NameOf(ActionButton("原文", () => JournalView.Locate(this,row,date)), "定位原文 " + row.Item.Text);
            DockPanel.SetDock(go, Dock.Right);
            panel.Children.Add(go);
            var label = (row.Path.Length > 0 ? row.Path + " › " : "") + row.Caption;
            var pick = NameOf(new CheckBox { Content = Note(label,14), IsChecked = Draft.Selection.Contains(row.Key),
                VerticalAlignment = VerticalAlignment.Center, VerticalContentAlignment = VerticalAlignment.Center },
                "选入周报 " + label);
            pick.Click += (_, _) =>
            {
                if (pick.IsChecked == true) Draft.Selection.Add(row.Key); else Draft.Selection.Remove(row.Key);
                if (Filter.SelectedIndex == (int)ReviewFilter.Chosen) Render(); else Changed();
            };
            panel.Children.Add(pick);
            List.Children.Add(panel);
        }
        Changed();
    }

    string Basis() => $"{Review!.Version}:{Draft.WithPaths}:{Draft.Format}:{string.Join(",", Draft.Selection.Order())}";
    void Changed()
    {
        count.Text = $"已选 {Draft.Selection.Count} 项";
        if (Review == null) return;
        bool changed = Draft.Stale || Draft.Text.Length > 0 && Basis() != Draft.Basis;
        Message(changed ? "来源、选项或格式有变化。当前草稿已保留，整理前请核对。" :
            "只输出所选行，可移除父标题。草稿保留到退出程序。");
    }

    internal void Generate(bool confirmed)
    {
        if (Review == null) return;
        if (Draft.Selection.Count == 0) { Message("请先选入周报内容。"); return; }
        if (Manuscript.Text.Length > 0 && !confirmed && !Confirm("用当前选择重新生成？这将替换框内现有草稿。")) return;
        Draft.Basis = Basis();
        Draft.Stale = false;
        Manuscript.Text = Review.Report(Draft.Selection, Draft.Format == 0, Draft.WithPaths);
        Changed();
    }
}
