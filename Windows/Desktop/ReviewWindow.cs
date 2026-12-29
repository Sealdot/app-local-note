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
    readonly bool[] unsent = new bool[2];
    internal int Format;
    internal bool WithPaths = true;
    internal string Text
    {
        get => texts[Format];
        set { texts[Format] = value; unsent[Format] = value.Length > 0; }
    }
    internal string? Basis;
    internal bool Stale;
    internal bool HasContent => texts.Any(text => text.Length > 0);
    internal bool HasUnsentEdits => unsent.Any(flag => flag);
    internal void MarkCopied() => unsent[Format] = false;
    internal void Build(WeekReview week, string basis)
    {
        texts[0] = week.Report(Selection, true, WithPaths).ReplaceLineEndings("\r\n");
        texts[1] = week.Report(Selection, false, WithPaths).ReplaceLineEndings("\r\n");
        Array.Clear(unsent);
        Basis = basis;
        Stale = false;
    }
    internal void Invalidate() { Stale = true; Selection.Clear(); }
    internal void Reset()
    {
        Array.Fill(texts, "");
        Array.Clear(unsent);
        Basis = null;
        Stale = false;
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
    readonly Button generate;
    readonly TextBlock title = Note("",16), summary = Note(""), count = Note("");
    const int PageSize = 32;
    readonly ScrollViewer scroll;
    JournalRow[] filtered = [];
    int displayed;
    Button? more;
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
        scroll.ScrollChanged += (_, e) =>
        {
            if (e.VerticalChange > 0 && scroll.ScrollableHeight - scroll.VerticalOffset < 120 &&
                more?.IsKeyboardFocusWithin != true) AppendPage();
        };
        Body.Children.Add(scroll);
        generate = ActionButton("整理周报", () => Generate(false), true);
        Bar(Bottom, Format, paths, generate,
            ActionButton("复制当前稿", () => { if (CopyText(Manuscript.Text)) Draft.MarkCopied(); }),
            ActionButton("清空草稿", () =>
            {
                if (!Confirm("清空本周的 Markdown、纯文本草稿和已选行？")) return;
                Draft.Reset();
                DisplayDraft();
                Render();
            }));
        Manuscript.Height = 140;
        Bottom.Children.Add(Manuscript);
        Filter.SelectionChanged += (_, _) => Render();
        Format.SelectionChanged += (_, _) =>
        {
            if (loading || Format.SelectedIndex < 0) return;
            Draft.Format = Format.SelectedIndex;
            DisplayDraft();
            Changed();
        };
        paths.Checked += (_, _) => UpdatePaths(true);
        paths.Unchecked += (_, _) => UpdatePaths(false);
        Manuscript.TextChanged += (_, _) => { if (!loading) { Draft.Text = Manuscript.Text; Changed(); } };
        Closed += (_, _) => generation++;
        Load(owner.Date);
    }

    void DisplayDraft()
    {
        loading = true;
        Manuscript.IsUndoEnabled = false;
        Manuscript.Text = Draft.Text;
        Manuscript.IsUndoEnabled = true;
        loading = false;
    }

    void UpdatePaths(bool value)
    {
        if (loading) return;
        Draft.WithPaths = value;
        Changed();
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
        DisplayDraft();
        Review = null;
        filtered = [];
        more = null;
        List.Children.Clear();
        count.Text = "";
        generate.IsEnabled = false;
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
        more = null;
        filtered = Review.Filter((ReviewFilter)Filter.SelectedIndex, Draft.Selection).ToArray();
        displayed = 0;
        scroll.ScrollToTop();
        if (filtered.Length == 0) List.Children.Add(Note("这项筛选下没有记录。可以查看上周。"));
        AppendPage();
        Changed();
    }

    // Keep the full week for filtering and reports. Build controls only as the user reaches them.
    void AppendPage()
    {
        if (Review == null || displayed >= filtered.Length) return;
        bool focusNext = more?.IsKeyboardFocusWithin == true;
        if (more != null) { List.Children.Remove(more); more = null; }
        int end = Math.Min(filtered.Length, displayed + PageSize);
        for (; displayed < end; ++displayed)
        {
            var row = filtered[displayed];
            var date = row.DayView.Date;
            if (displayed == 0 || filtered[displayed - 1].DayView.Date != date)
                List.Children.Add(Note((Review.Future(row) ? "未来安排 · " : "") + Day.Key(date),15));
            var panel = new DockPanel { Margin = new Thickness(0,3,0,3) };
            var go = NameOf(ActionButton("原文", () => JournalView.Locate(this,row,date)), "定位原文 " + row.Item.Text);
            DockPanel.SetDock(go, Dock.Right);
            panel.Children.Add(go);
            var label = (row.Path.Length > 0 ? row.Path + " › " : "") + row.Caption;
            var pick = NameOf(new CheckBox { Content = Note(label,14), IsChecked = Draft.Selection.Contains(row.Key),
                VerticalAlignment = VerticalAlignment.Center, VerticalContentAlignment = VerticalAlignment.Center },
                "选入周报 " + label);
            void Select(object sender, RoutedEventArgs e)
            {
                if (pick.IsChecked == true) Draft.Selection.Add(row.Key); else Draft.Selection.Remove(row.Key);
                if (Filter.SelectedIndex == (int)ReviewFilter.Chosen) Render(); else Changed();
            }
            pick.Checked += Select;
            pick.Unchecked += Select;
            panel.Children.Add(pick);
            List.Children.Add(panel);
            if (focusNext) { focusNext = false; pick.Focus(); pick.BringIntoView(); }
        }
        if (displayed < filtered.Length)
        {
            more = ActionButton($"显示更多 · {displayed} / {filtered.Length}", AppendPage);
            List.Children.Add(more);
        }
    }

    string Basis() => $"{Review!.Version}:{Draft.WithPaths}:{string.Join(",", Draft.Selection.Order())}";
    void Changed()
    {
        generate.IsEnabled = Review != null && Draft.Selection.Count > 0;
        count.Text = $"已选 {Draft.Selection.Count} 项";
        if (Review == null) return;
        bool changed = Draft.Stale || Draft.HasContent && Basis() != Draft.Basis;
        Message(changed ? "来源或选择有变化。两种格式的草稿已保留，整理前请核对。" :
            "仅整理所选行，可去掉父标题。两种格式各自保留修改，退出后清空。");
    }

    internal void Generate(bool confirmed)
    {
        if (Review == null) return;
        if (Draft.Selection.Count == 0) { Message("请先选入周报内容。"); return; }
        if (Draft.HasContent && !confirmed && !Confirm("按新选择生成周报？将替换 Markdown 和纯文本两份草稿。")) return;
        Draft.Build(Review, Basis());
        DisplayDraft();
        Changed();
    }
}
