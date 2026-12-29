using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;
using LocalNote.Core;

namespace LocalNote;

internal sealed class ArchiveWindow : Companion
{
    readonly string days;
    readonly DatePicker from, to;
    internal readonly StackPanel PreviewRows = new();
    internal readonly HashSet<string> Replacements = [];
    internal RestorePlan? Plan;
    readonly Button cancel, restore;
    CancellationTokenSource? current;

    public ArchiveWindow(JournalWindow view) : base(view,"批量导出、备份与恢复",680,650)
    {
        days = Path.Combine(view.Root,"days");
        from = Picker("起始日期",Journal.Monday(view.Date));
        to = Picker("结束日期",WeekEnd(Journal.Monday(view.Date)));
        Bar(Toolbar, ActionButton("本周", () => SelectWeek(0)), ActionButton("上周", () => SelectWeek(-7)),
            ActionButton("全部日期", () => _ = PreviewRange(true)), ActionButton("预览导出范围", () => _ = PreviewRange(false)));
        Bar(Toolbar, Note("从"), from, Note("至"), to, ActionButton("导出 Markdown…", () => Pick("export")));
        Bar(Toolbar, ActionButton("备份全部日文件…", () => Pick("backup")),
            ActionButton("选择备份并预演…", () => Pick("preview")));
        Toolbar.Children.Add(Note("整日导出含私人备注和已折叠内容。备份只含明文日文件与校验清单。恢复默认只补缺失日期。"));
        Body.Children.Add(ScrollList(PreviewRows));
        cancel = ActionButton("取消操作",() => current?.Cancel());
        cancel.IsEnabled = false;
        restore = ActionButton("确认恢复…", () => _ = ApplyPlan(false),true);
        restore.IsEnabled = false;
        from.SelectedDateChanged += (_, _) => { if (Plan == null) PreviewRows.Children.Clear(); };
        to.SelectedDateChanged += (_, _) => { if (Plan == null) PreviewRows.Children.Clear(); };
        Bar(Bottom, restore, cancel, ActionButton("关闭",Close));
        Closing += (_,e) => { if (current != null) { current.Cancel(); e.Cancel = true; } };
        Bottom.Children.Remove(Feedback);
        Bottom.Children.Add(new ScrollViewer { Content = Feedback, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            MaxHeight = 115 });
    }

    static DateOnly WeekEnd(DateOnly monday) =>
        monday.AddDays(Math.Min(6, DateOnly.MaxValue.DayNumber - monday.DayNumber));

    void SelectWeek(int offset)
    {
        var monday = Journal.Monday(Day.Today).AddDays(offset);
        from.SelectedDate = monday.ToDateTime(TimeOnly.MinValue);
        to.SelectedDate = WeekEnd(monday).ToDateTime(TimeOnly.MinValue);
        _ = PreviewRange(false);
    }

    internal async Task PreviewRange(bool all)
    {
        if (current != null || JournalView.Locked) return;
        DateOnly? start = !all && from.SelectedDate is DateTime f ? DateOnly.FromDateTime(f) : null;
        DateOnly? end = !all && to.SelectedDate is DateTime t ? DateOnly.FromDateTime(t) : null;
        if (!all && (start == null || end == null)) { Message("请选择完整的日期范围。"); return; }
        var draft = JournalView.Draft?.Document;
        ClearPlan();
        Begin(true);
        var token = current!.Token;
        try
        {
            var summary = await Task.Run(() => Archive.PreviewExport(days, start, end, draft, token));
            if (all)
            {
                from.SelectedDate = summary.From.ToDateTime(TimeOnly.MinValue);
                to.SelectedDate = summary.To.ToDateTime(TimeOnly.MinValue);
            }
            PreviewRows.Children.Add(Note($"导出预览    {Day.Key(summary.From)} — {Day.Key(summary.To)}", 16));
            PreviewRows.Children.Add(Note($"有内容 {summary.Ready} 天    空白 {summary.Empty} 天    缺失 {summary.Missing} 天    无法读取 {summary.Failures.Length} 天",14));
            if (summary.DraftDate != null)
                PreviewRows.Children.Add(Note($"{summary.DraftDate} 含未保存草稿，批量导出前须保存成功。"));
            foreach (string failure in summary.Failures) PreviewRows.Children.Add(Note(failure));
            Message("预览未写入文件。导出时将重新读取，以实际保存的内容为准。");
        }
        catch (OperationCanceledException) { Message("已取消预览。"); }
        catch (Exception ex) when (Expected(ex)) { Message("无法预览。" + ex.Message); }
        finally { End(); }
    }

    void Pick(string mode)
    {
        var dialog = new OpenFolderDialog { Title = mode == "preview" ? "选择包含 manifest.json 的完整备份目录" :
            "选择新建输出文件夹的位置", AddToRecent = false };
        if (dialog.ShowDialog(this) == true) _ = Run(mode,dialog.FolderName);
    }

    internal async Task Run(string mode, string folder)
    {
        if (current != null || !JournalView.CanStartFileAction)
        { Message("请先处理未保存的记录或恢复问题。"); return; }
        var begin = from.SelectedDate;
        var end = to.SelectedDate;
        if (mode == "export" && (!begin.HasValue || !end.HasValue)) { Message("请选择完整的日期范围。"); return; }
        ClearPlan();
        Begin(true);
        var token = current!.Token;
        try
        {
            if (mode == "export")
            {
                var a = DateOnly.FromDateTime(begin!.Value);
                var b = DateOnly.FromDateTime(end!.Value);
                var result = await Task.Run(() => Archive.Export(days,folder,a,b,token));
                Message($"写入 {result.Written} · 跳过 {result.Skipped} · 失败 {result.Failures.Length} · 未处理 {result.Unprocessed}" +
                    "\n" + result.Directory + "\n" + string.Join("\n",result.Failures));
            }
            else if (mode == "backup")
            {
                var destination = await Task.Run(() => Archive.Backup(days,folder,token));
                Message("已校验备份\n" + destination);
            }
            else
            {
                Plan = await Task.Run(() => Archive.Preview(days,folder,token));
                Render();
            }
        }
        catch (OperationCanceledException) { Message("操作已取消"); }
        catch (Exception ex) when (Expected(ex)) { Message("操作未完成。" + ex.Message); }
        finally { End(); }
    }

    static bool Expected(Exception e) => DayFile.IsStorageError(e) || e is InvalidDataException or ArgumentException;

    void ClearPlan()
    {
        Plan = null;
        Replacements.Clear();
        PreviewRows.Children.Clear();
        restore.IsEnabled = false;
    }

    void Begin(bool cancellable)
    {
        current = new();
        JournalView.busy = true;
        JournalView.IsEnabled = false;
        Toolbar.IsEnabled = Body.IsEnabled = restore.IsEnabled = false;
        cancel.IsEnabled = cancellable;
        Message(cancellable ? "正在读取与校验…" : "正在保存安全副本并恢复，完成前请勿退出。");
    }

    void End()
    {
        current!.Dispose();
        current = null;
        JournalView.busy = false;
        JournalView.IsEnabled = Toolbar.IsEnabled = Body.IsEnabled = true;
        cancel.IsEnabled = false;
        restore.IsEnabled = Plan != null;
    }

    void Render()
    {
        var entries = Plan!.Entries;
        foreach (var item in entries)
        {
            var line = new StackPanel();
            string state = item.Kind switch
            {
                "missing" => "缺失 · 将补入", "same" => "相同 · 不变", "localOnly" => "仅本机 · 保留",
                "different" => "内容有差异", _ => "本机文件损坏"
            };
            var controls = Bar(line, Note(item.DateKey + "   " + state,14));
            if (item.Kind is "different" or "corrupt")
            {
                foreach (bool replace in new[] { false,true })
                {
                    string title = replace ? "替换为备份" : "保留本机";
                    var choice = NameOf(new RadioButton { Content = title, GroupName = item.DateKey,
                        Margin = new Thickness(10,6,4,2), IsChecked = !replace },item.DateKey + title);
                    choice.Checked += (_,_) =>
                    { if (replace) Replacements.Add(item.DateKey); else Replacements.Remove(item.DateKey); };
                    controls.Children.Add(choice);
                }
            }
            string local = item.Kind == "missing" ? "无文件" : item.LocalText.Length == 0 ? "空日" : item.LocalText;
            string backup = item.Kind == "localOnly" ? "无文件" : item.BackupText.Length == 0 ? "空日" : item.BackupText;
            line.Children.Add(new Expander { Header = "核对本机与备份", Content = Note($"本机\n{local}\n\n备份\n{backup}") });
            PreviewRows.Children.Add(line);
        }
        Message($"核对 {entries.Length} 天，自动补入 {entries.Count(e => e.Kind == "missing")} 天。预演尚未写入。");
    }

    internal async Task ApplyPlan(bool confirmed)
    {
        if (Plan == null || current != null || !JournalView.CanStartFileAction)
        { Message("请先重新预演，并解决未保存的编辑。"); return; }
        var plan = Plan;
        string[] targets = Replacements.Order().ToArray();
        int missing = plan.Entries.Count(e => e.Kind == "missing");
        if (!confirmed && !Confirm($"将补入 {missing} 天，替换 {targets.Length} 天。恢复前会保留安全副本。\n" +
            (targets.Length == 0 ? "所有现有日期保持不变。" : "仅替换以下日期\n" + string.Join("、",targets)))) return;
        Begin(false);
        string? failure = null, safety = null;
        try { safety = await Task.Run(() => Archive.Restore(plan, targets)); }
        catch (Exception ex) when (Expected(ex))
        {
            Message("恢复未完成，请重新核对。" + ex.Message);
            try { await Task.Run(() => Archive.Recover(days)); }
            catch (Exception error) when (Expected(error)) { failure = error.Message; }
        }
        finally { ClearPlan(); End(); }
        if (safety != null || failure != null)
        {
            JournalView.ResetAfterRestore(failure);
            if (failure != null) { Close(); return; }
            Message("已恢复并重载。请核对旧周稿。安全副本\n" + safety);
        }
    }
}

public partial class JournalWindow
{
    internal async Task RetryRecovery()
    {
        if (busy || recoveryFailure == null) return;
        busy = true;
        IsEnabled = false;
        string? failure = null;
        try { await Task.Run(() => Archive.Recover(Path.Combine(root,"days"))); }
        catch (Exception e) when (DayFile.IsStorageError(e) || e is InvalidDataException)
        { failure = e.Message; }
        finally { busy = false; IsEnabled = true; }
        ResetAfterRestore(failure);
    }
}
