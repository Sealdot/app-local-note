using System;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using LocalNote.Core;

namespace LocalNote;

// Secondary windows own their keyboard routes. The outline's preview handlers
// cannot intercept editing in search, review, capture or preview controls.
internal class Companion : Window
{
    protected readonly JournalWindow JournalView;
    protected readonly StackPanel Toolbar = new();
    protected readonly StackPanel Bottom = new();
    protected readonly Grid Body = new();
    internal readonly TextBlock Feedback = Note("");
    public Companion(JournalWindow owner, string title, double width = 600, double height = 600)
    {
        JournalView = owner;
        Title = title;
        Owner = owner;
        Width = width; Height = height;
        MinWidth = Math.Min(400, width);
        MinHeight = Math.Min(320, height);
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        FontFamily = owner.FontFamily;
        FontSize = 14;
        Background = Brushes.White;
        Foreground = owner.Foreground;
        var panel = new DockPanel { Margin = new Thickness(18,14,18,14) };
        Content = panel;
        DockPanel.SetDock(Toolbar, Dock.Top);
        DockPanel.SetDock(Bottom, Dock.Bottom);
        panel.Children.Add(Toolbar);
        panel.Children.Add(Bottom);
        panel.Children.Add(Body);
        AutomationProperties.SetLiveSetting(Feedback, AutomationLiveSetting.Polite);
        Bottom.Children.Add(Feedback);
        KeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape && !JournalView.busy) { e.Handled = true; Close(); }
        };
    }

    internal virtual void Resume() { Show(); Activate(); }
    internal void Message(string message) => Feedback.Text = message;
    protected static TextBlock Note(string text, double size = 13) => new()
    {
        Text = text, TextWrapping = TextWrapping.Wrap, FontSize = size, Foreground = Brushes.DarkSlateGray,
        Margin = new Thickness(2,5,4,5), VerticalAlignment = VerticalAlignment.Center
    };
    protected static T NameOf<T>(T control, string name) where T : UIElement
    {
        AutomationProperties.SetName(control, name);
        return control;
    }
    protected static WrapPanel Bar(Panel parent, params UIElement[] children)
    {
        var row = new WrapPanel { Margin = new Thickness(0,2,0,4) };
        foreach (var child in children) row.Children.Add(child);
        parent.Children.Add(row);
        return row;
    }
    protected static Button ActionButton(string label, Action action, bool primary = false)
    {
        var button = new Button
        {
            Content = label, Padding = new Thickness(10,5,10,5), Margin = new Thickness(0,2,6,2),
            Background = primary ? Brushes.RoyalBlue : Brushes.AliceBlue,
            Foreground = primary ? Brushes.White : Brushes.MidnightBlue,
            BorderBrush = primary ? Brushes.RoyalBlue : Brushes.LightSteelBlue
        };
        button.Click += (_, _) => action();
        return button;
    }
    protected static TextBox Input(string name, bool multiline = false) => NameOf(new TextBox
    {
        Padding = new Thickness(6), AcceptsReturn = multiline, TextWrapping = TextWrapping.Wrap,
        VerticalScrollBarVisibility = multiline ? ScrollBarVisibility.Auto : ScrollBarVisibility.Hidden,
        Margin = new Thickness(0,3,4,5), MinHeight = 32
    }, name);
    protected static ComboBox Choice(string name, params string[] labels) =>
        NameOf(new ComboBox { ItemsSource = labels, SelectedIndex = 0, MinWidth = 90,
            Margin = new Thickness(0,2,8,2), Padding = new Thickness(6,5,6,5) }, name);
    protected static DatePicker Picker(string title, DateOnly date) =>
        NameOf(new DatePicker { SelectedDate = date.ToDateTime(TimeOnly.MinValue), Width = 145,
            Margin = new Thickness(2,3,8,2), Language = System.Windows.Markup.XmlLanguage.GetLanguage("zh-CN") },title);
    protected bool Confirm(string text) => MessageBox.Show(this, text, Title,
        MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) == MessageBoxResult.Yes;
    protected void CopyText(string text)
    {
        if (text.Length == 0) return;
        try { Clipboard.SetText(text); Message("已复制当前文本"); }
        catch (ExternalException) { Message("剪贴板忙，请重试"); }
    }
    protected static ScrollViewer ScrollList(Panel list) => new()
    {
        Content = list, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
    };
}
