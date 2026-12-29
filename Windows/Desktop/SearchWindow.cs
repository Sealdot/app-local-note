using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using LocalNote.Core;

namespace LocalNote;

internal sealed class SearchWindow : Companion
{
    internal readonly TextBox Query = Input("搜索词");
    internal readonly ComboBox Scope = Choice("日期范围", "近 90 天", "全部日期");
    readonly StackPanel list = new();
    readonly ScrollViewer scroll;
    readonly List<Button> resultButtons = [];
    bool composing;
    int displayed;
    Button? more;
    DateOnly? lastDate;
    const int PageSize = 64;
    CancellationTokenSource? request;
    internal SearchResult? Results;
    internal Task Pending = Task.CompletedTask;

    internal SearchWindow(JournalWindow owner) : base(owner, "搜索记录")
    {
        Toolbar.Children.Add(Query);
        Bar(Toolbar, Scope, ActionButton("重新搜索", () => Start(true)), Note("按字面搜索，忽略英文大小写"));
        scroll = ScrollList(list);
        Body.Children.Add(scroll);
        Query.TextChanged += (_, _) => Start(false);
        Scope.SelectionChanged += (_, _) => Start(false);
        Loaded += (_, _) => Query.Focus();
        Closed += (_, _) => { request?.Cancel(); request = null; };
        IsVisibleChanged += (_, _) => { if (!IsVisible) { request?.Cancel(); request = null; } };
        TextCompositionManager.AddPreviewTextInputStartHandler(Query, (_, _) => composing = true);
        TextCompositionManager.AddPreviewTextInputUpdateHandler(Query, (_, _) => composing = true);
        TextCompositionManager.AddPreviewTextInputHandler(Query, (_, _) => composing = false);
        Query.LostKeyboardFocus += (_, _) => composing = false;
        PreviewKeyDown += NavigateResults;
        Message("输入文字以搜索本机大纲");
    }

    void NavigateResults(object sender, KeyEventArgs e)
    {
        if (composing || e.Key == Key.ImeProcessed) return;
        if (e.Key == Key.F && Keyboard.Modifiers == ModifierKeys.Control)
        { Query.Focus(); Query.SelectAll(); e.Handled = true; return; }
        if (Keyboard.Modifiers != ModifierKeys.None || Scope.IsKeyboardFocusWithin) return;
        if (e.Key == Key.Escape && Query.Text.Length > 0)
        { Query.Clear(); Query.Focus(); e.Handled = true; return; }
        if (Results == null || Results.Hits.Length == 0) return;
        int index = e.OriginalSource is Button button ? resultButtons.IndexOf(button) : -1;
        if (index < 0 && !ReferenceEquals(e.OriginalSource, Query)) return;
        if (e.Key == Key.Enter)
        {
            e.Handled = true;
            if (e.IsRepeat) return;
            var hit = Results.Hits[Math.Max(0,index)];
            JournalView.Locate(this, hit, hit.DayView.Date);
        }
        else if (e.Key is Key.Up or Key.Down)
        {
            e.Handled = true;
            index += e.Key == Key.Down ? 1 : -1;
            if (index < 0) { Query.Focus(); return; }
            if (index == displayed && displayed < Results.Hits.Length) RenderNext();
            var item = resultButtons[Math.Min(index, displayed - 1)];
            item.Focus();
            item.BringIntoView();
        }
    }

    // Keep the number of WPF controls bounded on the first screen of a broad search.
    void RenderNext()
    {
        if (Results == null) return;
        if (more != null) { list.Children.Remove(more); more = null; }
        int end = Math.Min(Results.Hits.Length, displayed + PageSize);
        for (; displayed < end; displayed++)
        {
            var hit = Results.Hits[displayed];
            var date = hit.DayView.Date;
            if (lastDate != date)
            {
                list.Children.Add(Note((date > Day.Today ? "未来 · " : "") + Day.Key(date) +
                    (hit.DayView.Draft ? " · 草稿" : ""), 15));
                lastDate = date;
            }
            string label = (hit.Path.Length > 0 ? hit.Path + "\n" : "") + hit.Caption;
            var button = ActionButton(label, () => JournalView.Locate(this, hit, date));
            button.Content = Note(label,14);
            button.HorizontalContentAlignment = HorizontalAlignment.Left;
            resultButtons.Add(button);
            list.Children.Add(NameOf(button, Day.Key(date) + "  " + label));
        }
        if (displayed < Results.Hits.Length)
        {
            more = ActionButton($"显示更多 · {displayed} / {Results.Hits.Length}", RenderNext);
            list.Children.Add(more);
        }
    }

    internal override void Resume()
    {
        base.Resume();
        Start(true);
    }

    void Start(bool restore)
    {
        request?.Cancel();
        var pending = request = new();
        Pending = Run(pending, restore ? scroll.VerticalOffset : 0);
    }

    async Task Run(CancellationTokenSource current, double offset)
    {
        var token = current.Token;
        string query = Query.Text, root = JournalView.Root;
        bool all = Scope.SelectedIndex == 1;
        var draft = JournalView.Draft;
        int previous = offset > 0 ? displayed : 0;
        Results = null;
        resultButtons.Clear();
        more = null;
        lastDate = null;
        displayed = 0;
        list.Children.Clear();
        try
        {
            if (string.IsNullOrWhiteSpace(query)) { Message("输入文字以搜索本机大纲"); return; }
            Message("正在搜索…");
            await Task.Delay(150, token);
            var today = Day.Today;
            var result = await Task.Run(() => Journal.Search(root, query, all, today, draft, token), token);
            if (request != current || !IsVisible) return;
            Results = result;
            Message($"找到 {result.Hits.Length} 行" + (result.Errors.Length == 0 ? "" :
                $" · {result.Errors.Length} 天无法读取，结果不完整"));
            foreach (var error in result.Errors)
                list.Children.Add(ActionButton(Day.Key(error.Date) + "  无法读取，查看保护状态",
                    () => JournalView.Locate(this,null,error.Date)));
            do
            {
                RenderNext();
                if (displayed >= previous || displayed >= result.Hits.Length) break;
                await System.Windows.Threading.Dispatcher.Yield(System.Windows.Threading.DispatcherPriority.Background);
                if (request != current || !IsVisible) return;
            } while (true);
            scroll.UpdateLayout();
            scroll.ScrollToVerticalOffset(offset);
        }
        catch (OperationCanceledException) { }
        catch (Exception e) when (DayFile.IsStorageError(e))
        { if (request == current) Message("搜索未完成。" + e.Message); }
        finally
        {
            if (request == current) request = null;
            current.Dispose();
        }
    }
}
