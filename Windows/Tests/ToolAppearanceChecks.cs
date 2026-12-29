using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using LocalNote.Core;

namespace LocalNote.Tests;

internal static partial class Checks
{
    static void ToolAppearanceChecks()
    {
        static void WaitFor(Task task)
        {
            var watch = Stopwatch.StartNew();
            while (!task.IsCompleted && watch.ElapsedMilliseconds < 8000) { Pump(); Thread.Sleep(10); }
            if (!task.IsCompleted) throw new TimeoutException("tool load");
            task.GetAwaiter().GetResult();
            Pump();
        }
        static void KeyOn(UIElement field, Key key)
        {
            var e = new KeyEventArgs(Keyboard.PrimaryDevice, PresentationSource.FromVisual(field)!, 0, key)
                { RoutedEvent = Keyboard.PreviewKeyDownEvent };
            field.RaiseEvent(e);
            Pump();
        }

        string root = Path.Combine(work, "切换与定位");
        var day = Day.Today;
        var rows = Enumerable.Range(0, 70).Select(i => new Entry { Kind = Kind.Checkbox,
            Text = i == 0 ? "核对读书会名单" : i == 1 ? "核对读书会场地" : "后续安排 " + i }).ToArray();
        DayFile.Open(root,day).Save(Day.Empty(day) with { Items = rows });
        Require(Journal.Previous(root, day.AddDays(14)).Day?.Date == day &&
            Journal.Previous(root, day.AddDays(15)).Day == null, "automatic carry source is limited to 14 calendar days");
        var group = new Outline(Day.Empty(day) with { Items = [
            new Entry { Kind = Kind.Checkbox, Checked = true, Text = "读书会" },
            new Entry { Kind = Kind.Checkbox, Depth = 1, ManualStrikethrough = true, Text = "仍未勾选" }] });
        Require(!group.CanFold(0), "manual strike alone cannot hide an unchecked child");
        var view = new JournalWindow(root);
        view.OpenPanel();
        Pump();
        Require(view.MoreButton.ContextMenu.Items.OfType<MenuItem>().Any(m => (string)m.Header == "外观"),
            "appearance reachable in More");
        view.ChangeAppearance(new(2,3,5));
        view.ShowSearch();
        var search = (SearchWindow)view.tool!;
        search.Query.Text = "读书会";
        WaitFor(search.Pending);
        Require(search.Results?.Hits.Length == 2, "two distinct search hits");
        Capture(search, "search-night");
        KeyOn(search.Query, Key.Down);
        Require(Keyboard.FocusedElement is Button, "arrow enters results");
        KeyOn((UIElement)Keyboard.FocusedElement!, Key.Down);
        KeyOn((UIElement)Keyboard.FocusedElement!, Key.Enter);
        Require(!search.IsVisible && view.Fields[1].SelectionLength == 0 &&
            view.Fields[1].CaretIndex == rows[1].Text.Length, "Enter places caret after the exact row");
        Click(view.ReturnButton);
        WaitFor(search.Pending);
        Require(search.IsVisible && search.Query.Text == "读书会", "return preserves query");
        search.Query.Text = "后续";
        WaitFor(search.Pending);
        Require(search.Results?.Hits.Length == 68, "all matches counted beyond first page");
        KeyOn(search.Query, Key.Escape);
        Require(search.IsVisible && search.Query.Text == "" && search.Results == null, "Escape clears before leaving");
        search.Close();
        view.ShowWeek();
        var pages = (ReviewWindow)view.tool!;
        WaitFor(pages.Pending);
        CheckBox[] Choices() => pages.List.Children.OfType<DockPanel>()
            .Select(p => p.Children.OfType<CheckBox>().Single()).ToArray();
        Require(pages.Review!.Rows.Length == 70 && Choices().Length == 32, "first review page");
        Choices()[0].IsChecked = true;
        var scroller = (ScrollViewer)LogicalTreeHelper.GetParent(pages.List);
        scroller.ScrollToEnd();
        Pump();
        Require(Choices().Length >= 64, "scroll loads next review rows");
        if (Choices().Length < 70) Click(pages.List.Children.OfType<Button>().Single());
        Require(Choices().Length == 70 && pages.List.Children.OfType<TextBlock>().Count() == 1,
            "no rows skipped and no duplicate date headers");
        Choices()[69].IsChecked = true;
        pages.Filter.SelectedIndex = (int)ReviewFilter.Chosen;
        pages.Generate(true);
        Require(Choices().Length == 2 && pages.Manuscript.Text.Contains(rows[0].Text) &&
            pages.Manuscript.Text.Contains(rows[69].Text) && !pages.Manuscript.Text.Contains(rows[1].Text),
            "selected-only report across review pages");
        pages.Draft.Reset();
        pages.Close();
        view.ChangeAppearance(new(1,1,1));
        string input = Path.Combine(Fixtures, "ArchiveV1");
        var plan = Archive.Preview(Path.Combine(root, "days"), input);
        // The fixed fixture dates may include today. Keep today's synthetic file in that case.
        Archive.Restore(plan, []);
        view.Navigate(Date("2026-12-18"));
        view.ShowWeek();
        var review = (ReviewWindow)view.tool!;
        WaitFor(review.Pending);
        var report = review.Draft;
        report.Selection.Add(review.Review!.Rows.First().Key);
        review.Generate(true);
        review.Manuscript.Text = "Markdown 手稿";
        review.Format.SelectedIndex = 1;
        Require(review.Manuscript.Text == review.Review!.Report(report.Selection, false, true).ReplaceLineEndings("\r\n") &&
            report.HasUnsentEdits, "plain text generated separately from Markdown edits");
        review.Manuscript.Text = "纯文本手稿";
        review.Format.SelectedIndex = 0;
        Require(review.Manuscript.Text == "Markdown 手稿", "Markdown edits survive toggling formats");
        review.Close();
        view.ShowWeek();
        review = (ReviewWindow)view.tool!;
        WaitFor(review.Pending);
        review.Format.SelectedIndex = 1;
        Require(review.Manuscript.Text == "纯文本手稿", "plain text survives closing the window");
        report.MarkCopied();
        Require(report.HasUnsentEdits, "copy acknowledgement affects only the active format");
        report.Invalidate();
        Require(report.Selection.Count == 0 && report.Text == "纯文本手稿" && report.Stale, "review after restore");
        report.Reset();
        Require(!report.HasContent && report.Selection.Count == 0, "clear both formats and selections");
        review.Close();
        view.ShowArchive();
        var archive = (ArchiveWindow)view.tool!;
        WaitFor(archive.PreviewRange(true));
        Require(archive.PreviewRows.Children.Count >= 2 && archive.Plan == null && !view.busy,
            "non-destructive range preview");
        Capture(archive, "export-range");
        archive.Close();
        view.PrepareExit();
        view.Close();
    }
}
