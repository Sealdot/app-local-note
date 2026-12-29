using System;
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
        PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.F && Keyboard.Modifiers == ModifierKeys.Control)
            { Query.Focus(); Query.SelectAll(); e.Handled = true; }
        };
        Message("输入文字以搜索本机大纲");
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
        Results = null;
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
            DateOnly? last = null;
            int rendered = 0;
            foreach (var hit in result.Hits)
            {
                if (++rendered % 40 == 0)
                {
                    await System.Windows.Threading.Dispatcher.Yield(System.Windows.Threading.DispatcherPriority.Background);
                    if (request != current || !IsVisible) return;
                }
                var date = hit.DayView.Date;
                if (last != date)
                {
                    list.Children.Add(Note((date > today ? "未来 · " : "") + Day.Key(date) +
                        (hit.DayView.Draft ? " · 草稿" : ""), 15));
                    last = date;
                }
                string label = (hit.Path.Length > 0 ? hit.Path + "\n" : "") + hit.Caption;
                var button = ActionButton(label, () => JournalView.Locate(this,hit,date));
                button.Content = Note(label,14);
                button.HorizontalContentAlignment = HorizontalAlignment.Left;
                list.Children.Add(NameOf(button, Day.Key(date) + "  " + label));
            }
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
