using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using LocalNote.Core;

namespace LocalNote;

public partial class JournalWindow
{
    internal readonly MenuItem ExportButton = new();
    readonly MenuItem CopyDayButton = new() { Header = "复制当天 Markdown" };
    readonly Dictionary<DateOnly, (Outline Editor, string Revision)> retained = [];
    readonly Dictionary<DateOnly, ReportDraft> reports = [];
    readonly QuickAccess? quick;
    internal Companion? tool;
    internal string? recoveryFailure;
    internal bool busy;
    bool ToolOpen => busy || tool?.IsVisible == true || quick?.Visible == true;
    internal string Root => root;
    internal string Revision => file?.Revision ?? "";
    internal bool Locked => recoveryFailure != null;
    internal Snapshot? Draft => dirty ? new(Date, Editor.Document, file!.Revision, Draft: true) : null;
    internal bool CanAppend => !busy && !Locked && composing == null && !exporting;
    internal bool CanStartFileAction => !busy && !Locked && composing == null && !exporting && Flush();

    void InstallActions()
    {
        var menu = MoreButton.ContextMenu = new ContextMenu { PlacementTarget = MoreButton, Placement = PlacementMode.Bottom };
        MoreButton.Click += (_, _) => menu.IsOpen = true;
        void Item(ContextMenu parent, string label, Action invoke, string gesture = "")
        {
            var option = new MenuItem { Header = label, InputGestureText = gesture };
            parent.Items.Add(option);
            option.Click += (_, _) => { if (composing == null && !busy && !exporting) invoke(); };
        }
        Item(menu, "搜索记录…", ShowSearch, "Ctrl+F");
        Item(menu, "周回顾与周报…", ShowWeek);
        Item(menu, "从历史日续做…", () => ShowCarry(null));
        if (quick != null)
        {
            Item(menu, "快速记录…", quick.Open);
            Item(menu, "设置快记快捷键…", () => OpenTool(() => new BindingWindow(this, quick)));
        }
        menu.Items.Add(new Separator());
        menu.Items.Add(CopyDayButton);
        menu.Items.Add(ExportButton);
        Item(menu, "批量导出、备份与恢复…", ShowArchive);
        menu.Items.Add(new Separator());
        menu.Items.Add(AppearanceMenu());
        var calendar = CalendarButton.ContextMenu = new ContextMenu();
        Item(calendar, "回顾选中日期所在周…", ShowWeek);
        Item(calendar, "搜索记录…", ShowSearch, "Ctrl+F");
        Item(calendar, "从历史日续做…", () => ShowCarry(null));
        CopyDayButton.Click += (_, _) =>
        {
            if (composing != null || !CopyDayButton.IsEnabled) return;
            try { Clipboard.SetText(DayText()); Notice("已复制当天的 Markdown"); }
            catch (ExternalException) { Notice("剪贴板忙，请重试"); }
        };
        ReturnButton.Click += (_, _) =>
        {
            if (tool != null && !busy) { ReturnButton.Visibility = Visibility.Collapsed; tool.Resume(); }
        };
    }

    internal string DayText() => Markdown.Encode(Editor.Rows).ReplaceLineEndings("\r\n");

    internal void Notice(string message)
    {
        ExportMessage.Text = message;
        ExportMessage.Foreground = colors.Text;
        ExportMessage.Visibility = Visibility.Visible;
    }

    internal void ShowSearch() => OpenTool(() => new SearchWindow(this));
    internal void ShowWeek() => OpenTool(() => new ReviewWindow(this, reports));
    internal void ShowCarry(int? row) => OpenTool(() => new CarryWindow(this, row));
    internal void ShowArchive() => OpenTool(() => new ArchiveWindow(this));

    void OpenTool(Func<Companion> factory)
    {
        if (busy || exporting || composing != null) return;
        if (Locked) { Notice("请先重试回滚，再使用记录工具。"); return; }
        if (tool?.IsVisible == true) { tool.Activate(); return; }
        tool?.Close();
        var next = tool = factory();
        next.Closed += (_, _) =>
        {
            if (tool == next) { tool = null; ReturnButton.Visibility = Visibility.Collapsed; }
        };
        next.Show();
    }

    internal bool Locate(Companion caller, JournalRow? row, DateOnly date)
    {
        if (busy || Locked || composing != null) return false;
        if (dirty && !Flush()) { caller.Message("当前日保存失败，草稿仍在。请先导出或重试保存。"); return false; }
        DayFile? target;
        try { target = DayFile.Open(root, date); }
        catch (Exception e) when (DayFile.IsStorageError(e)) { target = null; }
        var same = date == Date && !overview && file != null && target?.Revision == file.Revision;
        if (row != null && (target == null || row.Resolve(same ? Editor.Document : target.Saved, target.Revision) < 0))
        { caller.Message("原行已变化或无法确认身份，请刷新后重试。"); return false; }
        if (!same)
            if (!Navigate(date)) return false;
        if (row != null)
        {
            int i = file == null ? -1 : row.Resolve(Editor.Document, file.Revision);
            if (i < 0) { caller.Message("记录已变化，请刷新。"); return false; }
            if (Editor.Reveal(i,i)) RenderRows(false);
            ClearSelection();
            // A lookup should never select all the text for destructive replacement by the next key.
            Position(new(i, Fields[i].Text.Length));
            var highlight = rows[i];
            highlight.Background = colors.Selection;
            void ClearHighlight(object sender, KeyboardFocusChangedEventArgs args)
            {
                ((TextBox)sender).LostKeyboardFocus -= ClearHighlight;
                if (selection == null) highlight.Background = System.Windows.Media.Brushes.Transparent;
            }
            Fields[i].LostKeyboardFocus += ClearHighlight;
        }
        caller.Hide();
        ReturnButton.Content = "← 返回" + caller.Title;
        ReturnButton.Visibility = Visibility.Visible;
        Activate();
        return true;
    }

    internal void Append(DateOnly date, Entry[] entries, CarryPlan? plan = null)
    {
        if (!CanAppend) throw new IOException("当前无法写入，请稍后重试");
        if (date != Day.Today) throw new IOException("日期已变化，请再次确认");
        if (plan?.Source.Date == Date && dirty) throw new IOException("来源仍在编辑，请先保存后重新预览");
        bool current = date == Date;
        if (current && (file == null || failed || (dirty && plan != null)))
            throw new IOException("请先处理目标日的保存问题");
        var target = current ? file! : DayFile.Open(root, date);
        plan?.Verify(root, target, Day.Today);
        var editor = current ? Editor :
            retained.TryGetValue(date, out var history) && history.Revision == target.Revision
                ? history.Editor : new Outline(target.Saved);
        if (!editor.Append(entries, target.Save)) throw new IOException("没有新增项目");
        foreach (var old in retained.Keys.Where(d => d != date && d != Date).ToArray()) retained.Remove(old);
        retained[date] = (editor, target.Revision);
        if (current)
        {
            save.Stop();
            dirty = failed = false;
            int previous = active;
            var selectionBefore = Fields.Count > 0 ? Range : default;
            RenderRows(false);
            active = Math.Min(previous, Fields.Count - 1);
            if (selectionBefore.Multi) SelectTo(selectionBefore.Start.Row, selectionBefore.End.Row, selectionBefore);
            else if (selectionBefore.Start.Row == active)
                Fields[active].Select(selectionBefore.Start.Offset, selectionBefore.End.Offset - selectionBefore.Start.Offset);
            SetStatus();
        }
        if (overview) DrawMonth();
        if (tool is ReviewWindow { IsVisible: true } review) review.Load(review.Monday);
    }

    internal void ResetAfterRestore(string? failure)
    {
        retained.Clear();
        recoveryFailure = failure;
        foreach (var draft in reports.Values) draft.Invalidate();
        Navigate(Date);
    }

    bool ConfirmExit()
    {
        if (!reports.Values.Any(d => d.HasUnsentEdits) && quick?.HasDraft != true) return true;
        return MessageBox.Show("快记或周报仍有临时草稿。退出会丢弃这些内容，确定退出吗？",
            "退出 Local Note", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) == MessageBoxResult.Yes;
    }
}
