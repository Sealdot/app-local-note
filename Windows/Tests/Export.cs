using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using LocalNote.Core;
using Microsoft.Win32;

namespace LocalNote.Tests;

internal static partial class Checks
{
    static void ExportFiles()
    {
        var folder = Directory.CreateDirectory(Path.Combine(work, "导出 文件 📚")).FullName;
        var expected = JsonNode.Parse(File.ReadAllBytes(Path.Combine(Fixtures, "expected.json")))!;
        foreach (var sample in expected["days"]!.AsArray())
        {
            var day = DayFile.Open(Fixtures, Date((string)sample!["dateKey"]!)).Saved;
            if (day.Items.Length == 0) continue;
            string target = Path.Combine(folder, day.DateKey + ".md");
            Markdown.WriteFile(target, day.Items);
            Require(File.ReadAllBytes(target).SequenceEqual(Encoding.UTF8.GetBytes((string)sample["markdown"]!)),
                day.DateKey + " exact Swift Markdown file");
        }

        Entry[] rows = [
            new() { Kind = Kind.Checkbox, Text = "整理 🧑‍💻 e\u0301", Checked = true },
            new() { Kind = Kind.Numbered, Depth = 1, Text = "甲\r\n乙\n\n丙\u2028丁  " },
            new() { Kind = Kind.Bullet, Depth = 2, Text = "资料 [A] * ~", ManualStrikethrough = true },
            new() { Kind = Kind.Text, Text = "- 正文\n末行\n" },
            new() { Kind = Kind.Checkbox, Text = "待办" }
        ];
        const string body = "- [x] ~~整理 🧑‍💻 e\u0301~~\n\t1. 甲\r\n乙\n\n丙\u2028丁  \n" +
            "\t\t- ~~资料 \\[A\\] \\* \\~~~\n\\- 正文\n末行\n\n- [ ] 待办";
        string path = Path.Combine(folder, "多行 记录.MD");
        File.WriteAllText(path, "old");
        Markdown.WriteFile(path, rows);
        Require(File.ReadAllBytes(path).SequenceEqual(Encoding.UTF8.GetBytes(body)),
            "replace with exact UTF-8, no BOM, no added newline, preserve multiline and whitespace");

        static void Reject(string target, Entry[] entries)
        {
            try { Markdown.WriteFile(target, entries); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException)
            { Require(true, "export refused"); return; }
            throw new Exception("unexpected export to " + target);
        }
        var file = DayFile.Open(work, SampleDate);
        byte[] primary = File.ReadAllBytes(file.Path), backup = File.ReadAllBytes(file.Path + ".bak");
        Reject(file.Path, rows);
        Reject(file.Path + ".bak", rows);
        Reject(file.Path + ":extra.md", rows);
        Require(File.ReadAllBytes(file.Path).SequenceEqual(primary) &&
            File.ReadAllBytes(file.Path + ".bak").SequenceEqual(backup), "day and backup preserved");
        using (File.OpenRead(path)) Reject(path, [new() { Text = "locked" }]);
        Reject(path, [new() { Text = "\ud800" }]);
        Require(File.ReadAllText(path) == body && !Directory.EnumerateFiles(folder, "*.tmp").Any(),
            "locked output and invalid Unicode leave target intact, no temporary files");
        Console.WriteLine($"Markdown files cumulative: {checks}");
    }

    static void ExportControls()
    {
        string root = Directory.CreateDirectory(Path.Combine(work, "导出 测试")).FullName;
        var source = DayFile.Open(root, SampleDate);
        source.Save(DayFile.Open(Fixtures, SampleDate).Saved);
        // Substitute only the shell picker. Exercise the real button, dialog options and file writer.
        Func<SaveFileDialog, bool?> pick = _ => throw new Exception("unexpected save dialog");
        var view = new JournalWindow(root, dialog => pick(dialog));
        view.OpenPanel();
        view.Navigate(SampleDate.AddDays(-1));
        Pump();
        Require(!view.ExportButton.IsEnabled, "empty date has no export");
        Click(view.CalendarButton);
        Require(!view.ExportButton.IsVisible, "calendar has no ambiguous export");
        Click(view.Cells.Children.OfType<Button>().Single(b => (DateOnly)b.Tag == SampleDate));
        Require(view.MoreButton.IsVisible && view.ExportButton.IsEnabled, "export selected day");

        void Export(string target, bool confirm = true, Action? modal = null)
        {
            int calls = 0;
            pick = dialog =>
            {
                ++calls;
                Require(dialog.FileName == "2026-12-25.md" && dialog.DefaultExt.TrimStart('.') == "md" &&
                    dialog.Filter.Contains("*.md") && dialog.AddExtension && dialog.OverwritePrompt &&
                    !dialog.CreateTestFile && !dialog.AddToRecent, "selected date and safe picker settings");
                modal?.Invoke();
                dialog.FileName = target;
                return confirm;
            };
            view.ExportButton.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent));
            Pump();
            Require(calls == 1 && view.IsVisible, "one export, panel remains open");
        }

        Box(view, 2).IsChecked = true;
        Require(view.Flush(), "prepare linked completions");
        view.SelectTo(1, 2);
        var before = view.Editor.Document;
        var selection = view.Range;
        var copy = view.CopyData();
        string path = Path.Combine(root, "读书会 📚.md");
        Export(path);
        var spec = JsonNode.Parse(File.ReadAllBytes(Path.Combine(Fixtures, "expected.json")))!;
        Require(File.ReadAllText(path) == (string)spec["afterOneToggle"]!["markdown"]! &&
            view.ExportMessage.IsVisible && view.ExportMessage.Text.Contains("2026-12-25"),
            "whole selected day with linked parent, never just the selection");
        Require(view.Editor.Document == before && view.Range == selection &&
            copy.GetText() == "\t- [x] ~~整理书目~~\r\n\t- [x] ~~确认场地~~" &&
            view.CopyData().GetText() == copy.GetText(), "in-memory copy keeps CRLF and selection");
        Require(view.Handle(Key.Z, ModifierKeys.Control) && !Box(view, 0).IsChecked!.Value &&
            view.Handle(Key.Y, ModifierKeys.Control) && view.Flush(), "export leaves undo and redo intact");

        var saved = File.ReadAllBytes(source.Path);
        var backup = File.ReadAllBytes(source.Path + ".bak");
        string draft = Path.Combine(root, "草稿.md");
        view.Fields[2].Text = "新稿 📚\r\n第二行";
        var live = view.Editor.Document;
        Export(draft, modal: () =>
        {
            // Stay in a private, owned modal window longer than the normal save interval.
            var popup = new Window { Owner = view, ShowInTaskbar = false, Width = 120, Height = 80 };
            var hold = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(410) };
            hold.Tick += (_, _) => { hold.Stop(); popup.Close(); };
            hold.Start();
            popup.ShowDialog();
            view.OpenPanel(true);
            Require(!view.PrepareExit() && view.Date == SampleDate && view.IsVisible &&
                File.ReadAllBytes(source.Path).SequenceEqual(saved), "modal does not hide, save or switch the day");
        });
        Require(File.ReadAllText(draft) == Markdown.Encode(live.Items) && File.ReadAllText(draft).Contains("新稿 📚"),
            "export captures live pending edit and multiline text");
        File.WriteAllText(source.Path, "{external");
        var wait = new DispatcherFrame();
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(450) };
        timer.Tick += (_, _) => { timer.Stop(); wait.Continue = false; };
        timer.Start();
        Dispatcher.PushFrame(wait);
        Require(view.Retry.IsVisible && ((string)view.ExportButton.Header).Contains("导出草稿"),
            "pending save resumes and reports external conflict");

        view.Fields[2].Text = "冲突后续写 📝";
        Require(!view.Flush(), "draft still cannot save");
        string previous = File.ReadAllText(draft);
        Export(draft, confirm: false);
        Require(!view.ExportMessage.IsVisible && File.ReadAllText(draft) == previous, "cancel preserves old export");
        Export(source.Path);
        Require(view.ExportMessage.Text.Contains("导出失败") && view.Retry.IsVisible, "refuse JSON destination");
        Export(Path.Combine(root, "不存在", "记录.md"));
        Require(view.ExportMessage.IsVisible && view.ExportMessage.Text.Contains("导出失败") &&
            view.Status.Text.Contains("保存失败"), "export failure independent of save failure");
        Export(draft);
        Require(File.ReadAllText(draft).Contains("冲突后续写 📝") && view.Retry.IsVisible &&
            view.ExportMessage.Text.Contains("草稿") && !view.Navigate(SampleDate.AddDays(1)) && !view.PrepareExit(),
            "successful draft export does not unblock switching or exit");
        Require(File.ReadAllText(source.Path) == "{external" && File.ReadAllBytes(source.Path + ".bak").SequenceEqual(backup),
            "export never overwrites conflicting JSON or backup");
        Capture(view, "export-draft");
        File.WriteAllBytes(source.Path, saved);
        Click(view.Retry);
        Require(!view.Retry.IsVisible && DayFile.Open(root, SampleDate).Saved.Items[2].Text == "冲突后续写 📝",
            "normal retry saves the draft after resolving conflict");
        Click(view.Next);
        Require(!view.ExportButton.IsEnabled && !view.ExportMessage.IsVisible, "another day retains no prior export");
        view.PrepareExit();
        view.Close();
        Console.WriteLine($"Native Markdown export cumulative: {checks}");
    }
}
