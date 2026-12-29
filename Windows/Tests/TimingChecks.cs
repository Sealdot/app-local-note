using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Windows.Controls;
using System.Windows.Threading;
using LocalNote.Core;

namespace LocalNote.Tests;

internal static partial class Checks
{
    static bool MeasureTimings => Environment.GetEnvironmentVariable("LOCALNOTE_TIMINGS") == "1";

    // WPF control latency on an isolated desktop. No system hotkeys, injected keys or foreground changes.
    static void TimingChecks()
    {
        if (!MeasureTimings || !Path.GetFileName(work).EndsWith("-win-x64", StringComparison.Ordinal)) return;

        static void UntilRendered(System.Threading.Tasks.Task pending)
        {
            if (!pending.IsCompleted)
            {
                var frame = new DispatcherFrame();
                pending.GetAwaiter().OnCompleted(() => frame.Continue = false);
                Dispatcher.PushFrame(frame);
            }
            pending.GetAwaiter().GetResult();
            Pump();
        }

        static void Measure(string name, Action action, Action reset)
        {
            var samples = new double[30];
            for (int i = -3; i < samples.Length; ++i)
            {
                var watch = Stopwatch.StartNew();
                action();
                watch.Stop();
                if (i >= 0) samples[i] = watch.Elapsed.TotalMilliseconds;
                reset();
                Pump();
            }
            Array.Sort(samples);
            Console.WriteLine($"WPF timings {name}, n=30, median {(samples[14]+samples[15])/2:F1} ms, P95 {samples[28]:F1} ms");
        }

        var root = Profile("计时样例");
        var today = Day.Today;
        var rows = Enumerable.Range(0, 40).Select(i => Row(i == 1 ? "读书会 核对名单" : $"借阅记录 {i}", i % 3)).ToArray();
        for (int i = 0; i < 90; ++i) Put(root, today.AddDays(-i), rows);
        var view = new JournalWindow(root);
        view.OpenPanel();
        Pump();
        using var quick = new QuickAccess(root, () => view, _ => {}, restoreFocus: false);
        Measure("show quick capture", () =>
        {
            quick.Open();
            Pump();
            if (!quick.Panel!.Field.IsVisible) throw new InvalidOperationException("capture not shown");
        }, () => quick.Panel!.Hide());
        view.OpenPanel();
        view.Navigate(Journal.Monday(today).AddDays(-7));
        Measure("previous week (280 rows)", () =>
        {
            view.ShowWeek();
            var week = (ReviewWindow)view.tool!;
            UntilRendered(week.Pending);
            if (week.Review!.Rows.Length != 280 || week.List.Children.OfType<DockPanel>().Count() != 32)
                throw new InvalidOperationException("first review page unavailable");
        }, () => view.tool!.Close());

        view.OpenPanel();
        view.ShowSearch();
        var search = (SearchWindow)view.tool!;
        Pump();
        Measure("search 90 days including debounce", () =>
        {
            search.Query.Text = "核对名单";
            UntilRendered(search.Pending);
            if (search.Results!.Hits.Length != 90) throw new InvalidOperationException("missing search results");
        }, () => search.Query.Clear());
        search.Close();
        view.PrepareExit();
        view.Close();
    }
}
