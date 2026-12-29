using System;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using LocalNote.Core;
using Microsoft.Win32;
using Forms = System.Windows.Forms;

namespace LocalNote;

public partial class JournalWindow : Window
{
    readonly string root;
    readonly DispatcherTimer save = new() { Interval = TimeSpan.FromMilliseconds(260) };
    DayFile? file;
    internal Outline Editor { get; private set; } = null!;
    internal DateOnly Date { get; private set; }
    DateOnly lastToday = Day.Today, month;
    bool overview, dirty, exiting, failed, exporting;
    static readonly CultureInfo Chinese = CultureInfo.GetCultureInfo("zh-CN");
    static Brush Ink(string color) => (Brush)new BrushConverter().ConvertFromString(color)!;
    static readonly Brush[] Levels = new[] {"#F2F5F8", "#DFEEFF", "#BCD9FD", "#82B8FA", "#276AC2", "#123E84" }
        .Select(Ink).ToArray();
    static Visibility ShowIf(bool yes) => yes ? Visibility.Visible : Visibility.Collapsed;

    internal JournalWindow(string dataRoot, Func<SaveFileDialog, bool?>? showExportDialog = null,
        string? recoveryError = null, QuickAccess? quickAccess = null)
    {
        root = dataRoot;
        recoveryFailure = recoveryError;
        quick = quickAccess;
        InitializeComponent();
        InstallActions();
        // A timer from a preceding edit must never end a live IME composition.
        save.Tick += (_, _) => { if (composing == null) Flush(); };
        AddButton.Click += (_, _) => AddRow();
        StartButton.Click += async (_, _) =>
        {
            if (Locked) await RetryRecovery();
            else if (file == null) Navigate(Date);
            else AddRow();
        };
        Retry.Click += (_, _) => Flush();
        ExportButton.Click += (_, _) => ExportDay(showExportDialog ?? (dialog => dialog.ShowDialog(this)));
        CalendarButton.Click += (_, _) => ShowCalendar(!overview);
        DateButton.Click += (_, _) => Navigate(Day.Today);
        Today.Click += (_, _) => Navigate(Day.Today);
        Previous.Click += (_, _) => Step(-1);
        Next.Click += (_, _) => Step(1);
        CloseButton.Click += (_, _) => Collapse();
        Deactivated += (_, _) => { if (!exiting && !exporting && IsVisible && !HasMenu && !ToolOpen) Collapse(); };
        Closing += (_, e) => { if (!exiting) { e.Cancel = true; Collapse(); } };
        PreviewKeyDown += OnKey;
        PreviewMouseMove += OnDrag;
        PreviewMouseLeftButtonUp += EndDrag;
        foreach (char c in "一二三四五六日")
            Weekdays.Children.Add(Label(c.ToString(), 12, "#617286"));
        Legend.Children.Add(Label("少  ", 12, "#526377"));
        foreach (var color in Levels)
            Legend.Children.Add(new Border { Background = color, Width = 14, Height = 14,
                Margin = new Thickness(2), CornerRadius = new CornerRadius(3) });
        Legend.Children.Add(Label("  多", 12, "#526377"));
        Navigate(Day.Today);
    }

    static TextBlock Label(string text, double size, string color) => new()
    {
        Text = text, FontSize = size, Foreground = Ink(color),
        HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center
    };

    [DllImport("user32.dll")]
    static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int cx, int cy, uint flags);

    internal void OpenPanel(bool today = false)
    {
        if (exporting || busy) return;
        if (tool?.IsVisible == true) { tool.Activate(); return; }
        var currentDay = Day.Today;
        if ((today || lastToday != currentDay) && Navigate(currentDay)) lastToday = currentDay;
        if (!IsVisible)
        {
            var area = Forms.Screen.FromPoint(Forms.Cursor.Position).WorkingArea;
            var handle = new WindowInteropHelper(this).EnsureHandle();
            // Place the hidden HWND on the target display before querying per-monitor DPI.
            SetWindowPos(handle, IntPtr.Zero, area.Left, area.Top, 0, 0, 0x15);
            var scale = VisualTreeHelper.GetDpi(this);
            Height = Math.Clamp(area.Height / scale.DpiScaleY - 20, MinHeight, 560);
            SetWindowPos(handle, IntPtr.Zero, Math.Max(area.Left, area.Right - (int)(Width * scale.DpiScaleX) - 12),
                Math.Max(area.Top, area.Bottom - (int)(Height * scale.DpiScaleY) - 12), 0, 0, 0x15);
            Show();
        }
        Activate();
    }

    void DragHeader(object sender, MouseButtonEventArgs e)
    {
        if (e.LeftButton == MouseButtonState.Pressed && e.OriginalSource == sender) DragMove();
    }

    void Collapse()
    {
        if (!busy && !exporting && Flush()) Hide();
    }

    internal bool PrepareExit()
    {
        if (exporting || busy || !Flush() || !ConfirmExit()) return false;
        exiting = true;
        return true;
    }

    internal bool Flush()
    {
        save.Stop();
        CommitComposition();
        if (!dirty) return true;
        if (busy || recoveryFailure != null) return false;
        try
        {
            file!.Save(Editor.Document);
            dirty = failed = false;
        }
        catch (Exception e) when (DayFile.IsStorageError(e)) { failed = true; }
        SetStatus();
        if (tool is ReviewWindow { IsVisible: true } review) review.Load(review.Monday);
        return !dirty;
    }

    void Changed()
    {
        ExportMessage.Visibility = Visibility.Collapsed;
        dirty = true;
        save.Stop();
        save.Start();
        SetStatus();
    }

    void SetStatus()
    {
        Dot.Fill = Ink(failed || file == null ? "#B64A25" : dirty ? "#AE7409" : "#208664");
        Retry.Visibility = ShowIf(failed);
        ExportButton.IsEnabled = !overview && file != null && Editor.Rows.Length > 0;
        ExportButton.Header = failed ? "导出草稿为 Markdown…" : "导出当天为 Markdown…";
        CopyDayButton.IsEnabled = ExportButton.IsEnabled;
        ExportButton.ToolTip = file == null ? "记录无法读取，已暂停导出" :
            Editor.Rows.Length == 0 ? "这一天还没有可导出的记录" :
            $"将 {Day.Key(Date)} 的完整大纲导出为 Markdown 文件 (.md)";
        Status.Text = recoveryFailure != null ? "恢复受阻，已锁定写入" : overview ? "每日完成数" : file == null ? "已保护原文件" :
            failed ? "保存失败，编辑已保留" : dirty ? "正在保存…" : "仅本地";
        Status.ToolTip = failed ? "可先导出草稿。请检查磁盘空间、写入权限及外部改动，重试成功后再切换或退出。" :
            "离线保存在当前电脑";
        Progress.Text = "";
        if (!overview && !failed && file != null)
        {
            var counts = Editor.Document.Counts;
            if (counts.Total > 0) Progress.Text = $"已完成 {counts.Completed} / {counts.Total}";
        }
    }

    void ExportDay(Func<SaveFileDialog, bool?> show)
    {
        if (exporting || !ExportButton.IsEnabled || composing != null) return;
        // Snapshot the whole selected day before the modal dispatcher loop. The editor
        // replaces its Day on edits, so the file name and contents always agree.
        var day = Editor.Document;
        bool pending = save.IsEnabled;
        save.Stop();
        exporting = true;
        ExportMessage.Visibility = Visibility.Collapsed;
        try
        {
            var dialog = new SaveFileDialog
            {
                Title = $"导出 {day.DateKey} 的大纲",
                FileName = day.DateKey + ".md",
                Filter = "Markdown 文件 (*.md)|*.md", DefaultExt = ".md", AddExtension = true,
                OverwritePrompt = true, CheckPathExists = true, CreateTestFile = false,
                AddToRecent = false, RestoreDirectory = true
            };
            if (show(dialog) != true) return;
            Markdown.WriteFile(dialog.FileName, day.Items);
            ExportMessage.Foreground = Ink("#18684F");
            ExportMessage.Text = $"已导出 {day.DateKey} 的" + (failed ? "草稿" : "大纲");
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException
            or NotSupportedException or ExternalException)
        {
            ExportMessage.Foreground = Ink("#B64A25");
            ExportMessage.Text = e switch
            {
                System.Text.EncoderFallbackException => "导出失败，文字中有无效字符，请检查后重试。",
                ArgumentException => "导出失败，请选择以 .md 结尾的有效文件名。",
                _ => "导出失败，请检查文件是否被占用，或换个可写的位置重试。"
            };
        }
        finally
        {
            exporting = false;
            if (pending && dirty) save.Start();
        }
        ExportMessage.Visibility = Visibility.Visible;
    }

    internal bool Navigate(DateOnly target)
    {
        if (busy || exporting || !Flush()) return false;
        if (file != null && Date != target && retained.ContainsKey(Date))
            retained[Date] = (Editor, file.Revision);
        Date = target;
        try { file = recoveryFailure == null ? DayFile.Open(root, Date) : null; }
        catch (Exception e) when (DayFile.IsStorageError(e)) { file = null; }
        if (file != null && retained.TryGetValue(Date, out var state) && state.Revision == file.Revision)
        {
            Editor = state.Editor;
            if (Editor.Rows.Length > 0) Editor.Reveal(0, Editor.Rows.Length - 1);
        }
        else
        {
            retained.Remove(Date);
            Editor = new(file?.Saved ?? Day.Empty(Date));
        }
        ShowCalendar(false);
        RenderRows(false);
        Scroll.ScrollToTop();
        return true;
    }

    void Step(int direction)
    {
        if (overview)
        {
            month = month.AddMonths(direction);
            DrawMonth();
        }
        else Navigate(Date.AddDays(direction));
    }

    void Header()
    {
        string prev = overview ? "上一月" : "上一天", next = overview ? "下一月" : "下一天";
        Previous.ToolTip = prev;
        Next.ToolTip = next;
        AutomationProperties.SetName(Previous, prev);
        AutomationProperties.SetName(Next, next);
        DateButton.Content = overview ? month.ToString("yyyy年M月", Chinese) :
            Date.ToString("yyyy年M月d日  ddd", Chinese);
        Previous.IsEnabled = (overview ? month : Date) != DateOnly.MinValue;
        Next.IsEnabled = overview ? month != Day.First(DateOnly.MaxValue) : Date != DateOnly.MaxValue;
        CalendarButton.Content = overview ? "\uEA37" : "\uE787";
        CalendarButton.ToolTip = overview ? "返回大纲" : "月历";
        AutomationProperties.SetName(CalendarButton, (string)CalendarButton.ToolTip);
        Today.Visibility = ShowIf(overview || Date != Day.Today);
        Calendar.Visibility = Legend.Visibility = ShowIf(overview);
        Scroll.Visibility = ShowIf(!overview);
        ExportButton.Visibility = ShowIf(!overview);
        CalendarButton.IsEnabled = recoveryFailure == null;
        ExportMessage.Visibility = Visibility.Collapsed;
        AddButton.Visibility = ShowIf(!overview && file != null);
        Blank.Visibility = ShowIf(!overview && Editor.Rows.Length == 0);
        SetStatus();
    }

    void ShowCalendar(bool visible)
    {
        if (busy || !Flush() || visible && recoveryFailure != null) return;
        overview = visible;
        if (visible)
        {
            month = Day.First(Date);
            DrawMonth();
        }
        else Header();
    }

    void DrawMonth()
    {
        Header();
        Cells.Children.Clear();
        foreach (var value in Day.Month(month))
        {
            if (value is not DateOnly date) { Cells.Children.Add(new Border()); continue; }
            var document = date == Date ? file == null ? null : Editor.Document : Snapshot.Read(root, date).Document;
            Activity? stats = document?.Counts;
            bool notes = stats?.Total == 0 && document!.Items.Any(row => !string.IsNullOrWhiteSpace(row.Text));

            int level = stats?.Level ?? 0;
            string detail = stats == null ? "无法读取，已保护" : notes ? "仅记录" : $"已完成 {stats.Value.Completed} / {stats.Value.Total}";
            var title = $"{Day.Key(date)}  {detail}";
            var content = new StackPanel();
            string color = level >= 4 ? "#FFFFFF" : date.Month != month.Month && level == 0 ? "#798799" : "#152A48";
            var number = Label(date.Day.ToString(), 15, color);
            number.FontWeight = date == Date || date == Day.Today ? FontWeights.Bold : FontWeights.Medium;
            content.Children.Add(number);
            content.Children.Add(Label(stats == null ? "!" : notes ? "•" : stats.Value.Total == 0 ? "" :
                $"{stats.Value.Completed}/{stats.Value.Total}", 11, stats == null ? "#B44228" : color));
            var cell = new Button
            {
                Content = content, Tag = date, Background = Levels[level], ToolTip = title,
                Margin = new Thickness(2.5), Padding = new Thickness(0),
                BorderThickness = new Thickness(date == Date ? 2 : 1),
                BorderBrush = date == Date ? Ink("#12366C") : date == Day.Today ? Ink("#497BB0") : Brushes.Transparent
            };
            AutomationProperties.SetName(cell, title);
            cell.Click += (_, _) => Navigate(date);
            Cells.Children.Add(cell);
        }
    }
}
