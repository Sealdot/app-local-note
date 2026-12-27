using System;
using System.Globalization;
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
    bool overview, dirty, exiting, failed;
    static readonly CultureInfo Chinese = CultureInfo.GetCultureInfo("zh-CN");
    static Brush Ink(string color) => (Brush)new BrushConverter().ConvertFromString(color)!;
    static readonly Brush[] Levels = new[] {"#F2F5F8", "#DFEEFF", "#BCD9FD", "#82B8FA", "#276AC2", "#123E84" }
        .Select(Ink).ToArray();
    static Visibility ShowIf(bool yes) => yes ? Visibility.Visible : Visibility.Collapsed;

    internal JournalWindow(string dataRoot)
    {
        root = dataRoot;
        InitializeComponent();
        // A timer from a preceding edit must never end a live IME composition.
        save.Tick += (_, _) => { if (composing == null) Flush(); };
        AddButton.Click += (_, _) => AddRow();
        StartButton.Click += (_, _) => { if (file == null) Navigate(Date); else AddRow(); };
        Retry.Click += (_, _) => Flush();
        CalendarButton.Click += (_, _) => ShowCalendar(!overview);
        DateButton.Click += (_, _) => Navigate(Day.Today);
        Today.Click += (_, _) => Navigate(Day.Today);
        Previous.Click += (_, _) => Step(-1);
        Next.Click += (_, _) => Step(1);
        CloseButton.Click += (_, _) => Collapse();
        Deactivated += (_, _) => { if (!exiting && IsVisible && !HasMenu) Collapse(); };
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
        if (today || lastToday != Day.Today) Navigate(Day.Today);
        lastToday = Day.Today;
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
        if (Flush()) Hide();
    }

    internal bool PrepareExit()
    {
        if (!Flush()) return false;
        exiting = true;
        return true;
    }

    internal bool Flush()
    {
        save.Stop();
        CommitComposition();
        if (!dirty) return true;
        try
        {
            file!.Save(Editor.Document);
            dirty = failed = false;
        }
        catch (Exception e) when (DayFile.IsStorageError(e)) { failed = true; }
        SetStatus();
        return !dirty;
    }

    void Changed()
    {
        dirty = true;
        save.Stop();
        save.Start();
        SetStatus();
    }

    void SetStatus()
    {
        Dot.Fill = Ink(failed || file == null ? "#B64A25" : dirty ? "#AE7409" : "#208664");
        Retry.Visibility = ShowIf(failed);
        Status.Text = overview ? "每日完成数" : file == null ? "已保护原文件" :
            failed ? "保存失败，编辑已保留" : dirty ? "正在保存…" : "仅本地";
        Status.ToolTip = failed ? "请检查磁盘空间、写入权限及外部改动。可先复制内容，重试成功后再切换或退出。" :
            "离线保存在当前电脑";
        Progress.Text = "";
        if (!overview && !failed && file != null)
        {
            var counts = Editor.Document.Counts;
            if (counts.Total > 0) Progress.Text = $"已完成 {counts.Completed} / {counts.Total}";
        }
    }

    internal bool Navigate(DateOnly target)
    {
        if (!Flush()) return false;
        Date = target;
        try { file = DayFile.Open(root, Date); }
        catch (Exception e) when (DayFile.IsStorageError(e)) { file = null; }
        Editor = new(file?.Saved ?? Day.Empty(Date));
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
        AddButton.Visibility = ShowIf(!overview && file != null);
        Blank.Visibility = ShowIf(!overview && Editor.Rows.Length == 0);
        SetStatus();
    }

    void ShowCalendar(bool visible)
    {
        if (!Flush()) return;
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
            Activity? stats;
            try { stats = date == Date ? file == null ? null : Editor.Document.Counts : DayFile.Open(root, date).Saved.Counts; }
            catch (Exception e) when (DayFile.IsStorageError(e)) { stats = null; }

            int level = stats?.Level ?? 0;
            string detail = stats == null ? "无法读取，已保护" : $"已完成 {stats.Value.Completed} / {stats.Value.Total}";
            var title = $"{Day.Key(date)}  {detail}";
            var content = new StackPanel();
            string color = level >= 4 ? "#FFFFFF" : date.Month != month.Month && level == 0 ? "#798799" : "#152A48";
            var number = Label(date.Day.ToString(), 15, color);
            number.FontWeight = date == Date || date == Day.Today ? FontWeights.Bold : FontWeights.Medium;
            content.Children.Add(number);
            content.Children.Add(Label(stats == null ? "!" : stats.Value.Total == 0 ? "" :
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
