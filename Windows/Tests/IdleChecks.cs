using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using LocalNote.Core;

namespace LocalNote.Tests;

internal static partial class Checks
{
    // Opt in for release validation on a private desktop. Keep the normal build short.
    static bool MeasureIdle => Environment.GetEnvironmentVariable("LOCALNOTE_IDLE_CHECK") == "1";

    static void CheckIdlePackage(string exe)
    {
        if (!MeasureIdle || !File.Exists(Path.Combine(Path.GetDirectoryName(exe)!, "coreclr.dll"))) return;
        string profile = Path.Combine(work, "空闲检测");
        var today = Day.Today;
        for (int i = 0; i < 90; ++i)
        {
            var date = today.AddDays(-i);
            var rows = Enumerable.Range(1, 40).Select(n => new Entry
                { Kind = Kind.Checkbox, Text = "读书会记录 " + n }).ToArray();
            DayFile.Open(profile, date).Save(Day.Empty(date) with { Items = rows });
        }

        using var child = Launch(exe, $"--data-dir \"{profile}\"");
        try
        {
            Require(child.WaitForInputIdle(12000) && !child.HasExited, "idle trial started");
            using var activate = Launch(exe, $"--data-dir \"{profile}\"");
            try
            {
                Require(activate.WaitForExit(10000) && activate.ExitCode == 0 &&
                    SpinWait.SpinUntil(() => Panel(child.Id) != IntPtr.Zero, 10000), "idle journal opened");
            }
            finally { StopOwnChild(activate); }

            Thread.Sleep(2000);
            using var process = Process.GetProcessById(child.Id);
            using var watcher = new FileSystemWatcher(profile) { IncludeSubdirectories = true,
                NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite | NotifyFilters.Size };
            int changes = 0;
            watcher.Changed += (_, _) => Interlocked.Increment(ref changes);
            watcher.Created += (_, _) => Interlocked.Increment(ref changes);
            watcher.Deleted += (_, _) => Interlocked.Increment(ref changes);
            watcher.Renamed += (_, _) => Interlocked.Increment(ref changes);
            watcher.Error += (_, _) => Interlocked.Increment(ref changes);
            watcher.EnableRaisingEvents = true;
            var baseline = DayFile.Open(profile, today);
            var start = child.IO;
            var cpu = process.TotalProcessorTime;
            var timer = Stopwatch.StartNew();
            Require(!child.WaitForExit(600000), "packaged app stayed alive");
            timer.Stop();
            var end = child.IO;
            process.Refresh();
            Console.WriteLine($"Idle I/O: reads {end.reads-start.reads}, writes {end.writes-start.writes}, " +
                $"read bytes {end.bytesRead-start.bytesRead}, written bytes {end.bytesWritten-start.bytesWritten}");
            Console.WriteLine($"Idle 90 x 40: {timer.Elapsed.TotalSeconds:F3} s, " +
                $"CPU {(process.TotalProcessorTime - cpu).TotalSeconds:F3} s, profile events {changes}");
            Require(Panel(child.Id) != IntPtr.Zero && changes == 0 && baseline.Unchanged() &&
                !File.Exists(Path.Combine(profile, "quick-key.txt")), "journal stayed open without profile writes");
        }
        finally { StopOwnChild(child); }
    }
}
