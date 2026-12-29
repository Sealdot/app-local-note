using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using LocalNote.Core;

namespace LocalNote;

internal sealed class CarryWindow : Companion
{
    readonly DatePicker date;
    readonly CheckBox includeNotes = new() { Content = "显示说明，逐行选入", Margin = new Thickness(3,5,8,5) };
    readonly CheckBox independent = new() { Content = "来源断开或标识不足时，允许独立复制，不能自动去重", Margin = new Thickness(0,5,0,5) };
    internal readonly StackPanel Rows = new();
    readonly TextBox preview = Input("续做预览", true);
    readonly Button add;
    readonly Dictionary<int, (CheckBox Pick,TextBox Text)> controls = [];
    internal Snapshot? Source;
    internal CarryPlan? Plan;
    internal Task Pending = Task.CompletedTask;
    readonly TextBlock header = Note("");
    int generation;
    bool loading;

    internal CarryWindow(JournalWindow owner, int? row) : base(owner,"续做到今天",640,670)
    {
        date = Picker("来源日期", owner.Date);
        date.DisplayDateEnd = Day.Today.AddDays(-1).ToDateTime(TimeOnly.MinValue);
        Bar(Toolbar, Note("来源"), date, ActionButton("读取", () => Load(false,null)),
            ActionButton("近 14 天最近记录", () => Load(true,null)), includeNotes);
        Toolbar.Children.Add(header);
        Body.Children.Add(ScrollList(Rows));
        Bottom.Children.Add(independent);
        preview.IsReadOnly = true;
        preview.Height = 104;
        Bottom.Children.Add(preview);
        add = ActionButton("确认追加", Commit, true);
        Bar(Bottom, ActionButton("预览", Build), add, ActionButton("取消", Close));
        independent.Checked += (_,_) => Invalidate();
        independent.Unchecked += (_,_) => Invalidate();
        void NotesChanged(object sender, RoutedEventArgs e)
        {
            foreach (var option in controls)
            {
                if (Source!.Document!.Items[option.Key].Kind == Kind.Checkbox) continue;
                var parent = (Panel)option.Value.Pick.Parent;
                parent.Visibility = includeNotes.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
                if (includeNotes.IsChecked != true) option.Value.Pick.IsChecked = false;
            }
            Invalidate();
        }
        includeNotes.Checked += NotesChanged;
        includeNotes.Unchecked += NotesChanged;
        date.SelectedDateChanged += (_,_) =>
        {
            if (loading) return;
            ++generation;
            Source = null;
            controls.Clear();
            Rows.Children.Clear();
            Invalidate();
            header.Text = "点击读取查看这一天的可选项目";
        };
        Closed += (_,_) => generation++;
        Load(row == null, row);
    }

    void Invalidate()
    {
        Plan = null;
        preview.Clear();
        add.IsEnabled = false;
        Message($"已选 {controls.Values.Count(p => p.Pick.IsChecked == true)} 项 · 请先预览，再写入今天");
    }

    internal void Load(bool latest, int? selected)
    {
        if (!JournalView.CanStartFileAction) { Message("请先解决保存问题，再读取续做来源。"); return; }
        var requested = selected != null ? JournalView.Date :
            date.SelectedDate is { } d ? DateOnly.FromDateTime(d) : Day.Today;
        int request = ++generation;
        Source = null;
        Rows.Children.Clear();
        controls.Clear();
        Invalidate();
        header.Text = "读取中…";
        Pending = Read(request,latest,requested,selected,JournalView.Revision);
    }

    async Task Read(int request, bool recent, DateOnly requested, int? selected, string revision)
    {
        string root = JournalView.Root;
        var target = Day.Today;
        try
        {
            var data = await Task.Run(() => recent ? Journal.Previous(root, target) :
                (Day: (Snapshot?)Snapshot.Read(root, requested), Missing: Array.Empty<DateOnly>()));
            if (request != generation) return;
            Source = data.Day;
            if (selected != null && Source?.Revision != revision)
            {
                Source = null;
                header.Text = "来源已变化，请重新读取并选择。";
                return;
            }
            var gaps = data.Missing.Length == 0 ? "" : " · 无法读取 " + string.Join("、",data.Missing.Select(Day.Key));
            if (Source == null || Source.Date >= target)
            { header.Text = "没有找到记录，可手选更早的日期" + gaps; return; }
            loading = true;
            date.SelectedDate = Source.Date.ToDateTime(TimeOnly.MinValue);
            loading = false;
            int tasks = 0;
            bool unstable = false;
            foreach (var row in Source.Rows())
            {
                bool task = CarryPlan.Eligible(row.Item);
                if (!task && row.Item.Kind == Kind.Checkbox) continue;
                if (task) tasks++;
                unstable |= row.Identity == null || row.Item.Origin != null;
                var panel = new DockPanel { Margin = new Thickness(0,4,0,4) };
                var pick = NameOf(new CheckBox { Content = task ? "续做" : "附上", VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(4,4,10,4), IsChecked = task && row.Index == selected }, "选入续做 " + row.Item.Text);
                var text = Input("改写 " + row.Item.Text);
                text.Text = row.Item.Text;
                text.MaxHeight = 100;
                text.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
                if (row.Path.Length > 0)
                {
                    var label = Note(row.Path);
                    DockPanel.SetDock(label,Dock.Top);
                    panel.Children.Add(label);
                }
                panel.Children.Add(pick); panel.Children.Add(text);
                if (!task && includeNotes.IsChecked != true) panel.Visibility = Visibility.Collapsed;
                controls[row.Index] = (pick,text);
                Rows.Children.Add(panel);
                pick.Checked += (_,_) => Invalidate();
                pick.Unchecked += (_,_) => Invalidate();
                text.TextChanged += (_,_) => Invalidate();
            }
            independent.IsChecked = false;
            independent.Visibility = unstable ? Visibility.Visible : Visibility.Collapsed;
            header.Text = $"{Day.Key(Source.Date)} · {Source.State} · {tasks} 项可续做" + gaps;
            Invalidate();
        }
        catch (Exception e) when (DayFile.IsStorageError(e)) { if (generation == request) Message(e.Message); }
    }

    internal void Build()
    {
        Invalidate();
        if (Source == null || !JournalView.CanStartFileAction) { Message("请先读取来源，确认当前日可保存。"); return; }
        try
        {
            var chosen = controls.Where(c => c.Value.Pick.IsChecked == true)
                .ToDictionary(c => c.Key,c => c.Value.Text.Text);
            if (!chosen.Keys.Any(i => CarryPlan.Eligible(Source.Document!.Items[i])))
            { Message("请至少选择一项未完成待办，说明需另外勾选。"); return; }
            var target = Snapshot.Read(JournalView.Root,Day.Today);
            if (target.Error != null) throw new IOException("今天的记录无法读取，已保护原件。");
            Plan = CarryPlan.Create(JournalView.Root,Source,target,chosen,independent.IsChecked == true);
            preview.Text = Markdown.Encode(Plan.Items);
            add.IsEnabled = Plan.Items.Length > 0;
            Message($"目标 {Day.Key(target.Date)} · 跳过重复 {Plan.Duplicates} 项 · 独立复制 {Plan.Copies} 项。请核对标题和正文。");
        }
        catch (Exception e) when (DayFile.IsStorageError(e)) { Message(e.Message); }
    }

    internal void Commit()
    {
        if (Plan == null || !add.IsEnabled) return;
        add.IsEnabled = false;
        try
        {
            JournalView.Append(Plan.Target.Date,Plan.Items,Plan);
            JournalView.Notice("已追加到 " + Day.Key(Plan.Target.Date) + "，可在目标日撤销");
            Plan = null;
            Close();
        }
        catch (Exception e) when (DayFile.IsStorageError(e))
        { Plan = null; Message("未写入，改写已保留。" + e.Message); }
    }
}
