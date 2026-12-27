using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using LocalNote.Core;

namespace LocalNote;

public partial class JournalWindow
{
    internal readonly List<TextBox> Fields = [];
    readonly List<Border> rows = [];
    TextBox? composing;
    int active;
    int? anchor;
    Caret? drag;
    bool dragging;
    SpanRows? selection;
    bool HasMenu => Fields.Any(x => x.ContextMenu?.IsOpen == true);
    static readonly Brush Selected = Ink("#E4F0FF"), Muted = Ink("#657384"), TextInk = Ink("#172330");
    internal SpanRows Range
    {
        get
        {
            if (selection is { } selected) return selected;
            if (Fields.Count == 0) return default;
            var box = Fields[active];
            return new(new(active, box.SelectionStart), new(active, box.SelectionStart + box.SelectionLength));
        }
    }

    void AddRow()
    {
        if (file == null || overview) return;
        CommitComposition();
        Apply(Editor.Add());
    }

    void Apply(bool changed)
    {
        if (!changed) return;
        Changed();
        RenderRows(true);
    }

    void RenderRows(bool focus)
    {
        selection = null;
        anchor = null;
        drag = null;
        dragging = false;
        active = 0;
        Fields.Clear();
        rows.Clear();
        Lines.Children.Clear();
        Blank.Visibility = ShowIf(Editor.Rows.Length == 0);
        if (Editor.Rows.Length == 0)
        {
            BlankTitle.Text = file == null ? "暂时无法读取这一天" : Date == Day.Today ? "今天想完成什么？" : "这一天还没有记录";
            BlankHint.Text = file == null ? "原文件保持不变。请检查访问权限或从备份恢复，其他日期仍可使用。" :
                "按 Enter 继续添加，按 Tab 拆成小步骤";
            BlankIcon.Text = file == null ? "\uE7BA" : "\uE9D5";
            StartButton.Content = file == null ? "重新读取" : "写下第一项";
            if (focus) StartButton.Focus();
            return;
        }
        for (int i = 0; i < Editor.Rows.Length; ++i) BuildRow(i);
        if (focus) Position(Editor.Focus);
    }

    void BuildRow(int i)
    {
        var item = Editor.Rows[i];
        var container = new DockPanel { MinHeight = 37 };
        var line = new Border { Child = container, CornerRadius = new CornerRadius(5),
            Padding = new Thickness(Math.Min(item.Depth, 9) * 25, 0, 6, 0), Background = Brushes.Transparent };
        rows.Add(line);
        Lines.Children.Add(line);
        FrameworkElement mark;
        if (item.Kind == Kind.Checkbox)
        {
            var check = new CheckBox { IsChecked = item.Checked, Focusable = false };
            AutomationProperties.SetName(check, "完成 " + item.Text);
            void Toggle(object sender, RoutedEventArgs e) => Apply(Editor.Toggle(new(i, Fields[i].CaretIndex)));
            check.Checked += Toggle;
            check.Unchecked += Toggle;
            mark = check;
        }
        else
        {
            var glyph = Label(Editor.Prefix(i), 14, "#566980");
            mark = new Border { Child = glyph };
        }
        mark.Width = 32;
        mark.Height = 37;
        mark.VerticalAlignment = VerticalAlignment.Top;
        container.Children.Add(mark);
        var field = new TextBox
        {
            Foreground = item.Struck ? Muted : TextInk,
            TextDecorations = item.Struck ? TextDecorations.Strikethrough : null,
            Text = item.Text, FontSize = 15, IsUndoEnabled = false, BorderThickness = new Thickness(0),
            Background = Brushes.Transparent, TextWrapping = TextWrapping.Wrap,
            IsInactiveSelectionHighlightEnabled = true, SelectionBrush = Ink("#79B8FF"), SelectionOpacity = .56,
            Padding = new Thickness(2, 6, 1, 6), MinHeight = 37, VerticalContentAlignment = VerticalAlignment.Center,
            AcceptsReturn = false, AllowDrop = false, Tag = i
        };
        Fields.Add(field);
        container.Children.Add(field);
        AutomationProperties.SetName(field, $"第 {i + 1} 项");
        field.GotKeyboardFocus += (_, _) => active = i;
        field.PreviewMouseLeftButtonDown += (_, e) => BeginDrag(i, e);
        field.PreviewMouseRightButtonDown += (_, _) =>
        {
            if (selection is not { } range || i < range.Start.Row || i > range.End.Row) ClearSelection();
            field.Focus();
        };
        // Build menus on demand instead of materializing every menu item on each key.
        field.ContextMenu = new ContextMenu();
        field.ContextMenuOpening += (_, _) => field.ContextMenu = RowMenu(i);
        TextCompositionManager.AddPreviewTextInputStartHandler(field, (_, _) => composing = field);
        TextCompositionManager.AddPreviewTextInputUpdateHandler(field, (_, _) => composing = field);
        field.AddHandler(TextCompositionManager.PreviewTextInputEvent,
            new TextCompositionEventHandler((_, e) =>
            {
                composing = null;
                if (selection is { } range && e.Text.Length > 0)
                {
                    e.Handled = true;
                    Apply(Editor.Replace(range, e.Text));
                }
                else
                {
                    // Some IMEs commit the same text as the last pre-edit and emit
                    // no additional TextChanged. Check after TextBox handles the commit.
                    Dispatcher.BeginInvoke(() =>
                    {
                        if (composing == null && i < Fields.Count && Fields[i] == field &&
                            field.Text != Editor.Rows[i].Text) RecordText(i, field, field.CaretIndex);
                    }, System.Windows.Threading.DispatcherPriority.Input);
                }
            }), true);
        field.LostKeyboardFocus += (_, _) => { if (composing == field) CommitComposition(); };
        field.TextChanged += (_, e) =>
        {
            if (field == composing || i >= Fields.Count || Fields[i] != field) return;
            RecordText(i, field, e.Changes.FirstOrDefault()?.Offset ?? field.CaretIndex);
        };
        field.CommandBindings.Add(new CommandBinding(ApplicationCommands.Paste,
            (_, e) => { e.Handled = true; PasteClipboard(); }, (_, e) => { e.Handled = true; e.CanExecute = true; }));
    }

    void CommitComposition()
    {
        if (composing == null) return;
        var field = composing;
        composing = null;
        int i = (int)field.Tag;
        if (i < Fields.Count && Fields[i] == field) RecordText(i, field, field.CaretIndex);
    }

    void RecordText(int i, TextBox field, int previous)
    {
        if (!Editor.Type(i, field.Text, field.CaretIndex, previous)) return;
        Changed();
        if (field.Text != Editor.Rows[i].Text) RenderRows(true);
        else if (((DockPanel)rows[i].Child).Children[0] is CheckBox check)
            AutomationProperties.SetName(check, "完成 " + field.Text);
    }

    void Position(Caret at)
    {
        if (Fields.Count == 0) return;
        active = Math.Clamp(at.Row, 0, Fields.Count - 1);
        var target = Fields[active];
        target.Focus();
        target.CaretIndex = Math.Clamp(at.Offset, 0, target.Text.Length);
        target.BringIntoView();
    }

    ContextMenu RowMenu(int i)
    {
        var menu = new ContextMenu { FontFamily = FontFamily, FontSize = 13 };
        void Option(string title, Action action, string shortcut = "")
        {
            var opt = new MenuItem { Header = title, InputGestureText = shortcut };
            opt.Click += (_, _) => action();
            menu.Items.Add(opt);
        }
        Caret Here() => new(i, Fields[i].SelectionStart);
        Option("复制", () => CopyClipboard(false), "Ctrl+C");
        Option("剪切", () => CopyClipboard(true), "Ctrl+X");
        Option("粘贴", PasteClipboard, "Ctrl+V");
        menu.Items.Add(new Separator());
        if (Editor.Rows[i].Kind == Kind.Checkbox) Option("切换完成状态", () => Apply(Editor.Toggle(Here())), "Ctrl+Enter");
        Option("切换删除线", () => Apply(Editor.Strike(Range)), "Ctrl+Shift+S");
        Option("增加缩进", () => Apply(Editor.Shift(Here(), 1)), "Tab");
        Option("减少缩进", () => Apply(Editor.Shift(Here(), -1)), "Shift+Tab");
        menu.Items.Add(new Separator());
        foreach (var (title, kind) in new[] { ("待办",Kind.Checkbox), ("编号",Kind.Numbered),
                                            ("项目符号",Kind.Bullet), ("正文",Kind.Text) })
            Option((Editor.Rows[i].Kind == kind ? "✓  " : "     ") + title, () => Apply(Editor.ChangeKind(Here(), kind)));
        menu.Items.Add(new Separator());
        Option(selection == null ? "删除当前行" : "删除选区", () => Apply(Editor.Delete(selection ?? Whole(i,i))));
        return menu;
    }

    SpanRows Whole(int a, int b)
    {
        int first = Math.Min(a,b), last = Math.Max(a,b);
        return new(new(first, 0), new(last, Editor.Rows[last].Text.Length));
    }

    void ClearSelection()
    {
        if (selection != null)
        {
            foreach (var line in rows) line.Background = Brushes.Transparent;
            foreach (var box in Fields) box.Select(box.CaretIndex, 0);
        }
        selection = null;
        anchor = null;
    }

    internal void SelectTo(int start, int end, SpanRows? partial = null)
    {
        ClearSelection();
        anchor = start;
        var range = partial ?? Whole(start, end);
        selection = range;
        for (int i = range.Start.Row; i <= range.End.Row; ++i)
        {
            var (left, right) = range.Bounds(i, Editor.Rows[i]);
            if (left == 0 && right == Fields[i].Text.Length) rows[i].Background = Selected;
            Fields[i].Select(left, right - left);
        }
        active = end;
        if (partial == null) Fields[end].BringIntoView();
    }

    static int Offset(TextBox box, Point p)
    {
        if (p.Y < 0) return 0;
        if (p.Y > box.ActualHeight) return box.Text.Length;
        int offset = box.GetCharacterIndexFromPoint(p, true);
        if (offset < 0) return p.X < 1 ? 0 : box.Text.Length;
        Rect rect = box.GetRectFromCharacterIndex(offset, true);
        if (p.X >= rect.Left - rect.Width / 2 && offset < box.Text.Length)
            return offset + (char.IsSurrogatePair(box.Text, offset) ? 2 : 1);
        return offset;
    }

    void BeginDrag(int i, MouseButtonEventArgs e)
    {
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) && i != active)
        {
            SelectTo(anchor ?? active, i);
            e.Handled = true;
            return;
        }
        ClearSelection();
        if (e.ClickCount == 1 && Keyboard.Modifiers == ModifierKeys.None)
            drag = new(i, Offset(Fields[i], e.GetPosition(Fields[i])));
    }

    void OnDrag(object sender, MouseEventArgs e)
    {
        if (drag is not { } from || e.LeftButton != MouseButtonState.Pressed) return;
        double y = e.GetPosition(Scroll).Y;
        if (y < 10) Scroll.LineUp();
        if (y > Scroll.ActualHeight - 10) Scroll.LineDown();
        int i = 0;
        while (i < Fields.Count - 1 && e.GetPosition(Fields[i]).Y > Fields[i].ActualHeight) ++i;
        if (!dragging && i == from.Row) return;
        e.Handled = true;
        if (!dragging) { Mouse.Capture(Lines); dragging = true; }
        var to = new Caret(i, Offset(Fields[i], e.GetPosition(Fields[i])));
        var range = SpanRows.Between(from, to);
        SelectTo(from.Row, i, range);
        if (i == from.Row) { selection = null; anchor = null; rows[i].Background = Brushes.Transparent; }
    }

    void EndDrag(object sender, MouseButtonEventArgs e)
    {
        drag = null;
        if (!dragging) return;
        if (Mouse.Captured == Lines) Mouse.Capture(null);
        dragging = false;
        e.Handled = true;
    }

    void OnKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.ImeProcessed || composing != null) return;
        if (e.Key == Key.Escape)
        {
            if (overview) ShowCalendar(false);
            else if (selection != null) ClearSelection();
            else Collapse();
            e.Handled = true;
            return;
        }
        if (file == null || overview) return;
        var modifiers = Keyboard.Modifiers;
        if (modifiers == ModifierKeys.Control && e.Key == Key.N) { e.Handled = true; AddRow(); return; }
        if (modifiers == ModifierKeys.Control && e.Key is Key.Z or Key.Y && Fields.Count == 0)
        {
            e.Handled = true;
            Apply(e.Key == Key.Z ? Editor.Undo(default) : Editor.Redo(default));
            return;
        }
        if (e.OriginalSource is not TextBox && selection == null) return;
        e.Handled = Handle(e.Key, modifiers);
    }

    internal bool Handle(Key key, ModifierKeys mods)
    {
        if (Fields.Count == 0 || composing != null || key == Key.ImeProcessed) return false;
        var range = Range;
        var pos = range.Start;
        bool shift = mods.HasFlag(ModifierKeys.Shift);
        if (mods.HasFlag(ModifierKeys.Control))
        {
            switch (key)
            {
                case Key.Z: Apply(shift ? Editor.Redo(pos) : Editor.Undo(pos)); return true;
                case Key.Y: Apply(Editor.Redo(pos)); return true;
                case Key.Enter: Apply(Editor.Toggle(pos)); return true;
                case Key.S when shift: Apply(Editor.Strike(range)); return true;
                case Key.C: case Key.X: CopyClipboard(key == Key.X); return true;
                case Key.V: PasteClipboard(); return true;
                case Key.A when shift: SelectTo(0, Fields.Count - 1); return true;
            }
        }
        if (selection != null && key == Key.A && mods.HasFlag(ModifierKeys.Control))
        {
            SelectTo(0, Fields.Count - 1);
            return true;
        }
        if (key is Key.Delete or Key.Back && selection != null)
        {
            Apply(Editor.Delete(range));
            return true;
        }
        if ((mods & ~ModifierKeys.Shift) != 0) return false;
        switch (key)
        {
            case Key.Enter: Apply(Editor.Enter(range)); return true;
            case Key.Tab: Apply(Editor.Shift(pos, shift ? -1 : 1)); return true;
            case Key.Back when Fields[active].Text.Length == 0: Apply(Editor.EmptyBackspace(active)); return true;
            case Key.Up: case Key.Down:
                int next = Math.Clamp(active + (key == Key.Down ? 1 : -1), 0, Fields.Count - 1);
                if (shift) SelectTo(anchor ?? active, next);
                else { ClearSelection(); Position(new(next, pos.Offset)); }
                return true;
            case Key.Left: case Key.Right: case Key.Home: case Key.End:
                if (selection == null) return false;
                ClearSelection();
                Position(key is Key.Left or Key.Home ? range.Start : range.End);
                return true;
        }
        return false;
    }

    const string Format = "dev.sealdot.local-note.windows.outline.v1";
    internal DataObject CopyData()
    {
        var range = Range;
        bool whole = range.Start == range.End || selection != null;
        if (range.Start == range.End) range = Whole(active, active);
        var items = Editor.Copy(range);
        var data = new DataObject();
        data.SetText(whole ? Markdown.Encode(items).ReplaceLineEndings("\r\n") : items[0].Text);
        if (whole) data.SetData(Format, new MemoryStream(JsonSerializer.SerializeToUtf8Bytes(items, Day.Json)));
        return data;
    }

    void CopyClipboard(bool cut)
    {
        try
        {
            var range = Range;
            Clipboard.SetDataObject(CopyData(), true);
            if (!cut) return;
            if (selection != null || range.Start == range.End) Apply(Editor.Delete(selection ?? Whole(active, active)));
            else Fields[active].SelectedText = "";
        }
        catch (ExternalException) { Status.Text = "剪贴板忙，请重试"; }
    }

    void PasteClipboard()
    {
        try { if (Clipboard.GetDataObject() is { } data) PasteData(data); }
        catch (ExternalException) { Status.Text = "剪贴板忙，请重试"; }
    }

    internal void PasteData(IDataObject data)
    {
        Entry[]? fragment = null;
        if (data.GetDataPresent(Format, false))
        {
            try
            {
                if (data.GetData(Format, false) is MemoryStream bytes)
                {
                    var items = JsonSerializer.Deserialize<Entry[]>(bytes.ToArray(), Day.Json);
                    if (items is { Length: > 0 })
                    {
                        new Day(Day.Key(Date), items, Day.Now()).Check(Date);
                        fragment = items;
                    }
                }
            }
            catch (Exception ex) when (ex is JsonException or NotSupportedException or InvalidOperationException) { }
        }
        string text = Markdown.TrimParagraph(data.GetData(DataFormats.UnicodeText) as string ?? "");
        fragment ??= Markdown.ParseList(text);
        if (fragment != null || text.Length > 0) Apply(Editor.Replace(Range, text, fragment));
    }
}
