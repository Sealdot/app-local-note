using System;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using LocalNote.Core;

namespace LocalNote;

internal sealed class HotkeySetting(string root, Func<int, string, bool> register, Action<int> unregister) : IDisposable
{
    internal static readonly string[] Prefixes = ["Ctrl+Alt+", "Ctrl+Shift+Alt+", "Win+Alt+"];
    readonly string path = Path.Combine(root, "quick-key.txt");
    int active;
    public string Current { get; private set; } = "";
    public string? Error { get; private set; }
    public int Active => active;

    public void Load()
    {
        try { if (File.Exists(path)) Set(File.ReadAllText(path), false); }
        catch (Exception e) when (DayFile.IsStorageError(e)) { Error = e.Message; }
    }

    public bool Set(string chord, bool save = true)
    {
        Error = null;
        if (chord != "" && (chord[^1] is < 'A' or > 'Z' || !Prefixes.Contains(chord[..^1])))
        { Error = "快捷键配置无效，请重新设置"; return false; }
        if (chord == Current && chord != "") return true;
        int next = active == 1 ? 2 : 1;
        if (chord != "" && !register(next, chord))
        { Error = "组合键已被占用或系统不允许，请换一组"; return false; }
        try
        {
            if (save)
            {
                Directory.CreateDirectory(root);
                if (chord == "") File.Delete(path);
                else
                {
                    string temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
                    try { File.WriteAllText(temp, chord); File.Move(temp, path, true); }
                    finally { File.Delete(temp); }
                }
            }
        }
        catch (Exception e) when (DayFile.IsStorageError(e))
        {
            if (chord != "") unregister(next);
            Error = e.Message;
            return false;
        }
        if (active != 0) unregister(active);
        Current = chord;
        active = chord == "" ? 0 : next;
        return true;
    }

    public void Dispose() { if (active != 0) unregister(active); active = 0; }
}

internal sealed class QuickAccess : IDisposable
{
    [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr window, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr window, int id);
    readonly Func<JournalWindow> journal;
    readonly Action<string> changed;
    readonly bool restoreFocus;
    internal readonly HotkeySetting Binding;
    HwndSource? receiver;
    QuickWindow? window;
    internal QuickWindow? Panel => window;
    public bool Visible => window?.IsVisible == true;
    public bool HasDraft => window?.Draft.Text.Length > 0;

    internal QuickAccess(string root, Func<JournalWindow> journal, Action<string> changed, bool restoreFocus = true)
    {
        this.journal = journal;
        this.changed = changed;
        this.restoreFocus = restoreFocus;
        Binding = new(root, Register, id => UnregisterHotKey(receiver!.Handle, id));
        Binding.Load();
        Update();
    }

    internal void Update() => changed(Binding.Error != null ? "快捷键不可用" : Binding.Current);

    bool Register(int id, string chord)
    {
        if (receiver == null)
        {
            receiver = new HwndSource(new HwndSourceParameters("Local Note Quick")
            { ParentWindow = new IntPtr(-3), Width = 0, Height = 0, WindowStyle = 0 });
            receiver.AddHook(Receive);
        }
        uint modifiers = chord[..^1] switch { "Ctrl+Alt+" => 3, "Ctrl+Shift+Alt+" => 7, _ => 9 };
        return RegisterHotKey(receiver.Handle, id, modifiers | 0x4000, chord[^1]);
    }

    IntPtr Receive(IntPtr hwnd, int message, IntPtr w, IntPtr l, ref bool handled)
    {
        if (message == 0x312 && Binding.Active != 0 && w.ToInt32() == Binding.Active)
        { handled = true; Open(); }
        return IntPtr.Zero;
    }

    public void Open()
    {
        var view = journal();
        if (view.Locked) { view.OpenPanel(); return; }
        window ??= new QuickWindow(view, restoreFocus);
        window.BringUp();
    }
    public void Dispose() { Binding.Dispose(); receiver?.Dispose(); }
}

internal sealed class BindingWindow : Companion
{
    public BindingWindow(JournalWindow view, QuickAccess quick) : base(view,"设置快记快捷键",440,320)
    {
        var binding = quick.Binding;
        var prefix = Choice("组合键",HotkeySetting.Prefixes);
        var key = Choice("字母", Enumerable.Range('A',26).Select(c => ((char)c).ToString()).ToArray());
        key.SelectedIndex = 'Q' - 'A';
        if (binding.Current.Length != 0)
        {
            prefix.SelectedIndex = Array.IndexOf(HotkeySetting.Prefixes, binding.Current[..^1]);
            key.SelectedIndex = binding.Current[^1] - 'A';
        }
        var status = Note("");
        Toolbar.Children.Add(Note("默认不绑定，设置后可在其他应用中唤起快记。"));
        Toolbar.Children.Add(status);
        void Refresh()
        {
            status.Text = binding.Current == "" ? "当前未启用" : "当前快捷键  " + binding.Current;
            Message(binding.Error ?? "");
            quick.Update();
        }
        Bar(Toolbar,prefix,key);
        Bar(Bottom,ActionButton("保存", () => { binding.Set($"{prefix.SelectedItem}{key.SelectedItem}"); Refresh(); }, true),
            ActionButton("清除", () => { binding.Set(""); Refresh(); }));
        Refresh();
    }
}

internal sealed class QuickWindow : Window
{
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr handle);
    readonly JournalWindow journal;
    readonly bool restoreFocus;
    IntPtr previous;
    internal readonly QuickDraft Draft = new(Day.Today);
    internal readonly TextBox Field = new() { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap,
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(6), Margin = new Thickness(0,8,0,8) };
    readonly TextBlock preview = new() { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0,4,0,8) };
    internal readonly TextBlock Status = new() { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0,5,0,5) };
    internal readonly ComboBox Type = new() { ItemsSource = new[] { "待办","正文","项目符号","编号" }, SelectedIndex = 0,
        Width = 94, Padding = new Thickness(4) };
    static readonly Kind[] Kinds = [Kind.Checkbox, Kind.Text, Kind.Bullet, Kind.Numbered];
    readonly Button submit = new() { Content = "写入今天", Padding = new Thickness(12,5,12,5) };
    bool composing, leave, submitting;

    internal QuickWindow(JournalWindow journal, bool restoreFocus = false)
    {
        this.journal = journal;
        this.restoreFocus = restoreFocus;
        journal.StyleTool(this);
        submit.SetResourceReference(BackgroundProperty, "ActionBrush");
        submit.SetResourceReference(ForegroundProperty, "OnAction");
        Title = "快速记录";
        Width = 460; Height = 320; MinHeight = 270; MinWidth = 380;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        ShowInTaskbar = false;
        FontFamily = journal.FontFamily; FontSize = 14;
        var panel = new DockPanel { Margin = new Thickness(16) };
        var top = new StackPanel();
        var bottom = new StackPanel();
        top.Children.Add(Status);
        var actions = new DockPanel();
        DockPanel.SetDock(submit,Dock.Right);
        actions.Children.Add(submit);
        var cancel = new Button { Content = "取消", Margin = new Thickness(8,0,8,0), Padding = new Thickness(10,5,10,5) };
        DockPanel.SetDock(cancel,Dock.Right);
        actions.Children.Add(cancel);
        Type.HorizontalAlignment = HorizontalAlignment.Left;
        actions.Children.Add(Type);
        bottom.Children.Add(new ScrollViewer { Content = preview, MaxHeight = 76, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        bottom.Children.Add(actions);
        DockPanel.SetDock(top,Dock.Top);
        DockPanel.SetDock(bottom,Dock.Bottom);
        panel.Children.Add(top); panel.Children.Add(bottom); panel.Children.Add(Field);
        Content = panel;
        System.Windows.Automation.AutomationProperties.SetName(Field, "快记内容");
        System.Windows.Automation.AutomationProperties.SetName(Type, "快记类型");
        TextCompositionManager.AddPreviewTextInputStartHandler(Field, (_,_) => composing = true);
        TextCompositionManager.AddPreviewTextInputUpdateHandler(Field, (_,_) => composing = true);
        TextCompositionManager.AddPreviewTextInputHandler(Field, (_,_) => composing = false);
        Field.LostKeyboardFocus += (_,_) => composing = false;
        Field.TextChanged += (_,_) =>
        {
            Draft.Text = Field.Text;
            preview.Text = "将写为一行  " + Draft.Line;
            submit.IsEnabled = Draft.Line.Length != 0;
        };
        submit.IsEnabled = false;
        submit.Click += (_,_) => Save(false);
        cancel.Click += (_,_) => { Field.Clear(); Dismiss(); };
        PreviewKeyDown += (_,e) =>
        {
            if (composing || e.Key == Key.ImeProcessed) return;
            if (e.Key == Key.Escape) { e.Handled = true; Dismiss(); }
            if (e.Key == Key.Enter && (Field.IsKeyboardFocusWithin || submit.IsKeyboardFocused))
            { e.Handled = true; Save(e.IsRepeat); }
        };
        Deactivated += (_,_) => { if (!leave && !submitting) Hide(); };
        Closing += (_,e) => { if (!leave) { e.Cancel = true; Hide(); } };
    }

    internal void BringUp()
    {
        if (!IsVisible)
        {
            if (restoreFocus) previous = GetForegroundWindow();
            if (Field.Text.Length == 0) Draft.ResetDate(Day.Today);
            Status.Text = $"{Day.Key(Draft.Date)} · 回车写入，Esc 暂存到本次退出前";
            Show();
        }
        Activate();
        Field.Focus();
    }

    internal void Save(bool repeat)
    {
        if (composing || submitting || repeat) return;
        submitting = true;
        try
        {
            Draft.Kind = Kinds[Type.SelectedIndex];
            var reason = Draft.Submit(Day.Today, repeat, (date, row) => journal.Append(date,[row]));
            if (reason != null) { Status.Text = reason; return; }
            Field.Clear();
            Dismiss();
        }
        finally { submitting = false; }
    }

    void Dismiss()
    {
        bool returning = restoreFocus && previous != IntPtr.Zero &&
            GetForegroundWindow() == new WindowInteropHelper(this).Handle;
        leave = true;
        Hide();
        leave = false;
        if (returning) SetForegroundWindow(previous);
    }
}
