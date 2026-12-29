using System;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Automation.Provider;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using LocalNote.Core;

namespace LocalNote.Tests;

internal static partial class Checks
{
    static void Pump() => Dispatcher.CurrentDispatcher.Invoke(() => { }, DispatcherPriority.ApplicationIdle);
    static void Click(Button button)
    {
        var peer = new ButtonAutomationPeer(button);
        ((IInvokeProvider)peer.GetPattern(PatternInterface.Invoke)!).Invoke();
        Pump();
    }
    static void Press(TextBox field, Key key)
    {
        var e = new KeyEventArgs(Keyboard.PrimaryDevice, PresentationSource.FromVisual(field)!, 0, key)
            { RoutedEvent = Keyboard.PreviewKeyDownEvent };
        field.RaiseEvent(e);
        Pump();
    }
    static void Capture(Window view, string name)
    {
        Pump();
        view.UpdateLayout();
        var bitmap = new RenderTargetBitmap((int)view.ActualWidth * 2, (int)view.ActualHeight * 2,
            192, 192, PixelFormats.Pbgra32);
        bitmap.Render(view);
        var png = new PngBitmapEncoder();
        png.Frames.Add(BitmapFrame.Create(bitmap));
        using var dest = File.Create(Path.Combine(work, name + ".png"));
        png.Save(dest);
    }
    static CheckBox Box(JournalWindow view, int index) =>
        (CheckBox)((DockPanel)((Border)view.Lines.Children[index]).Child).Children[0];

    static void NativeControls()
    {
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        // Tests drive WPF without Application.Run. Install the UI context that Run would
        // normally provide before raising events with asynchronous continuations.
        System.Threading.SynchronizationContext.SetSynchronizationContext(
            new DispatcherSynchronizationContext(Dispatcher.CurrentDispatcher));
        TimingChecks();
        Layout();
        ToolAppearanceChecks();
        FeatureControls();
        ExportControls();
        bool pickerOpened = false;
        var view = new JournalWindow(work, _ => { pickerOpened = true; return false; });
        view.OpenPanel();
        Pump();
        Require(view.IsVisible && new WindowInteropHelper(view).Handle != IntPtr.Zero, "WPF HWND");
        view.Navigate(SampleDate);
        Pump();
        Require(view.Fields.Count == 8 && view.Progress.Text.Contains("1 / 4"), "real fields");
        Capture(view, "outline");
        AppearanceChecks(view);
        var check = new CheckBoxAutomationPeer(Box(view,2));
        ((IToggleProvider)check.GetPattern(PatternInterface.Toggle)!).Toggle();
        Pump();
        Require(Box(view,0).IsChecked == true && view.Progress.Text.Contains("3 / 4"), "UI parent toggle");
        Click(view.CalendarButton);
        Require(view.Cells.Children.Count == 42 && !view.AddButton.IsVisible, "calendar controls");
        var cell = view.Cells.Children.OfType<Button>().Single(b => (DateOnly)b.Tag == SampleDate);
        Require(AutomationProperties.GetName(cell).Contains("3 / 4"), "accessible counts");
        Click(view.Next);
        Capture(view,"calendar");
        Click(view.Previous);
        Click(view.Cells.Children.OfType<Button>().Single(b => (DateOnly)b.Tag == SampleDate));
        Require(view.Date == SampleDate && view.Fields.Count == 8 && Box(view,0).IsChecked == true, "calendar to day");
        Click(view.Next);
        Require(view.Date == SampleDate.AddDays(1), "next");
        Click(view.Previous);
        Require(view.Date == SampleDate, "previous");
        Click(view.DateButton);
        Require(view.Date == Day.Today, "local today");

        var scratch = Date("2028-02-29");
        view.Navigate(scratch);
        Click(view.StartButton);
        var field = view.Fields.Single();
        field.Text = "第一项📚";
        field.CaretIndex = 3;
        Press(field,Key.Enter);
        Require(view.Fields.Count == 2 && view.Fields[1].Text == "📚", "real split");
        Require(view.Handle(Key.Z,ModifierKeys.Control) && view.Fields.Single().Text == "第一项📚", "undo split");
        view.Fields[0].CaretIndex = view.Fields[0].Text.Length;
        Press(view.Fields[0],Key.Enter);
        Press(view.Fields[1],Key.Tab);
        Require(view.Editor.Prefix(1) == "1.", "UI Tab");
        var data = new DataObject();
        data.SetText("任务  \r\n");
        view.PasteData(data);
        Require(view.Fields[1].Text == "任务  " && view.Fields[1].CaretIndex == 4, "paste caret");
        Press(view.Fields[1],Key.Enter);
        Press(view.Fields[2],Key.Back);
        Require(view.Editor.Rows[2].Kind == Kind.Checkbox, "UI Backspace");
        view.Fields[2].Text = "最后一项";
        view.Fields[2].CaretIndex = 0;
        view.SelectTo(0,2,new(new(0,1),new(2,2)));
        Press(view.Fields[0],Key.Delete);
        Require(view.Fields.Select(x => x.Text).SequenceEqual(["第","一项"]), "Delete partial endpoints");
        view.Fields[0].SelectedText = "!";
        Require(view.Editor.Rows[0].Text == "第!", "typing after Delete");
        view.Handle(Key.Z,ModifierKeys.Control);
        view.Handle(Key.Z,ModifierKeys.Control);
        Require(view.Fields.Count == 3 && view.Fields[1].Text == "任务  ", "restore rows");
        view.Fields[0].Focus();
        view.Handle(Key.Down,ModifierKeys.Shift);
        var copy = view.CopyData();
        Press(view.Fields[0],Key.Back);
        Require(view.Fields.Count == 1 && view.Fields[0].Text == "最后一项", "Shift+Down then Backspace");
        view.Fields[0].SelectAll();
        view.PasteData(copy);
        Require(view.Fields.Count == 2 && view.Editor.Rows[1].Kind == Kind.Numbered && view.Editor.Rows[1].Depth == 1,
            "structured WPF DataObject");

        field = view.Fields[1];
        field.Focus();
        var ime = new TextComposition(InputManager.Current,field,"",TextCompositionAutoComplete.Off);
        TextCompositionManager.StartComposition(ime);
        field.Text = "拼音组合中";
        var delay = new DispatcherFrame();
        var hold = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(410) };
        hold.Tick += (_, _) => { hold.Stop(); delay.Continue = false; };
        hold.Start();
        Dispatcher.PushFrame(delay);
        Require(view.Editor.Rows[1].Text != "拼音组合中", "timer must not commit IME pre-edit");
        view.ExportButton.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
        Require(!pickerOpened && view.Editor.Rows[1].Text != "拼音组合中", "no export during IME pre-edit");
        Require(!view.Handle(Key.Enter,ModifierKeys.None) && !view.Handle(Key.ImeProcessed,ModifierKeys.None),
            "IME owns Enter while composing");
        TextCompositionManager.CompleteComposition(ime);
        Pump();
        Require(view.Fields.Count == 2, "composition did not split");
        field.Text = "中文输入";
        field.CaretIndex = field.Text.Length;
        view.Handle(Key.S, ModifierKeys.Control | ModifierKeys.Shift);
        Require(view.Editor.Rows[1].ManualStrikethrough && Box(view,0).IsChecked == true, "strike updates parent");
        field = view.Fields[1];
        Require(view.Flush() && DayFile.Open(work,scratch).Saved.Items[1].Text == "中文输入", "save on demand");
        File.WriteAllText(DayFile.Open(work,scratch).Path,"{truncated");
        field.Text = "继续编辑";
        Require(!view.Navigate(SampleDate) && view.Date == scratch && view.Fields[1].Text == "继续编辑" &&
            view.Retry.IsVisible, "external edit blocks navigation");
        var protectedView = new JournalWindow(work);
        protectedView.OpenPanel();
        protectedView.Navigate(scratch);
        Pump();
        Require(protectedView.Fields.Count == 0 && !protectedView.AddButton.IsVisible &&
            protectedView.BlankTitle.Text.Contains("无法读取"), "corrupt state");
        Require(!protectedView.ExportButton.IsEnabled, "no export of an unreadable day");
        Capture(protectedView,"protected");
        Click(protectedView.Next);
        Require(protectedView.Date == scratch.AddDays(1), "other days accessible");
        protectedView.PrepareExit();
        protectedView.Close();
        view.Hide();
        Console.WriteLine($"Native WPF cumulative: {checks}");
        _ = app;
    }
}
