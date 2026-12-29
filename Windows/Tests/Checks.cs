using System;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Nodes;
using LocalNote.Core;

namespace LocalNote.Tests;

internal static partial class Checks
{
    static int checks;
    static readonly string Fixtures = Path.Combine(AppContext.BaseDirectory, "Fixtures");
    static string work = "";
    static void Require(bool ok, string name)
    {
        if (!ok) throw new InvalidOperationException(name);
        ++checks;
    }
    static DateOnly Date(string key) => DateOnly.ParseExact(key, "yyyy-MM-dd", CultureInfo.InvariantCulture);
    static readonly DateOnly SampleDate = Date("2026-12-25");

    static void Samples()
    {
        var expected = JsonNode.Parse(File.ReadAllBytes(Path.Combine(Fixtures,"expected.json")))!;
        int levels = 0;
        void Match(Day day, JsonNode node)
        {
            var a = day.Counts;
            Require(a.Completed == (int)node["completedTodos"]! && a.Total == (int)node["totalTodos"]! &&
                a.Level == (int)node["intensityLevel"]!, day.DateKey + " counters");
            Require(Markdown.Encode(day.Items) == (string)node["markdown"]!, day.DateKey + " Markdown");
            levels |= 1 << a.Level;
        }
        foreach (var spec in expected["days"]!.AsArray())
        {
            var date = Date((string)spec!["dateKey"]!);
            var source = DayFile.Open(Fixtures, date);
            var dest = DayFile.Open(work, date);
            Match(source.Saved, spec);
            dest.Save(source.Saved);
            Require(JsonNode.DeepEquals(JsonNode.Parse(File.ReadAllBytes(source.Path)),
                JsonNode.Parse(File.ReadAllBytes(dest.Path))), "all fields " + date);
            Match(DayFile.Open(work, date).Saved, spec);
        }
        Require(levels == 63, "all activity bands");
        var file = DayFile.Open(work, SampleDate);
        var editor = new Outline(file.Saved);
        var target = expected["afterOneToggle"]!;
        int i = Array.FindIndex(editor.Rows, row => row.Id == (string)target["toggleItemID"]!);
        Require(i == 2 && editor.Rows[i].Text == "确认场地", "fixture identity");
        editor.Toggle(new(i, 0));
        Match(editor.Document, target);
        Require(editor.Rows.Where(r => r.Checked).Select(r => r.Id).SequenceEqual(
            target["checkedItemIDs"]!.AsArray().Select(x => (string)x!)), "linked IDs");
        file.Save(editor.Document);
        Match(DayFile.Open(work, SampleDate).Saved, target);
        editor.Toggle(new(i, 0));
        Match(editor.Document, expected["days"]![1]!);
        file.Save(editor.Document);
        Require(DayFile.Open(work, SampleDate).Saved.Counts == new Activity(1,4), "second restart");
        Require(!file.Saved.Items[^1].Checked && file.Saved.Items[^1].Text == "   ", "space only");
        Console.WriteLine($"Swift fixtures, Markdown, JSON, 1/4 -> 3/4 -> 1/4: {checks}");
    }

    static void Editing()
    {
        static Outline Model(params Entry[] rows) => new(Day.Empty(SampleDate) with { Items = rows });
        static Entry Item(string text, int depth = 0, Kind kind = Kind.Checkbox) =>
            new() { Text = text, Depth = depth, Kind = kind };
        var a = Model(Item("工作"), Item("资料",1), Item("检查",2,Kind.Text), Item("周报"));
        a.Toggle(new(1,0));
        Require(!a.Rows[0].Checked, "unfinished descendant");
        a.Strike(new(new Caret(2,0)));
        Require(a.Rows[0].Checked && a.Rows[1].Checked && a.Document.Counts == new Activity(2,3), "bottom up");
        a.Enter(new(new Caret(1,2)));
        Require(a.Rows[3].Depth == 1 && !a.Rows[0].Checked, "new peer after subtree reopens parent");
        a.Undo(a.Focus);
        a.Enter(new(new Caret(0,1)));
        Require(a.Rows[0].Text == "工" && a.Rows[1].Text == "作" && a.Rows[2].Text == "资料", "split before subtree");
        a.Undo(a.Focus);
        a.Shift(new(1,0),-1);
        Require(a.Rows[1].Depth == 0 && a.Rows[2].Depth == 1, "outdent subtree");
        a.Shift(new(1,0),1);
        Require(a.Rows[1].Depth == 1 && a.Rows[2].Depth == 2 && a.Rows[1].Kind == Kind.Checkbox, "indent subtree");
        Require(!a.Shift(new(0,0),1), "no orphan indent");
        var b = Model(Item("开会"));
        b.Enter(new(new Caret(0,2)));
        b.Shift(b.Focus,1);
        Require(b.Prefix(1) == "1.", "automatic numbering");
        b.Type(1, "收集", 2, 0);
        b.Enter(new(b.Focus));
        b.Shift(b.Focus,1);
        Require(b.Prefix(2) == "a.", "alphabetic");
        b.EmptyBackspace(2);
        Require(b.Prefix(2) == "2.", "return to numbered");
        b.EmptyBackspace(2);
        Require(b.Rows[2].Kind == Kind.Checkbox && b.Rows[2].Depth == 0, "return to parent");
        b.EmptyBackspace(2);
        Require(b.Rows.Length == 2 && b.Focus == new Caret(1,2), "focus previous");
        b.Add();
        b.Type(2,"1. ",3,2);
        Require(b.Rows[2].Kind == Kind.Numbered && b.Rows[2].Text == "", "typed shortcut");
        var c = Model(Item("first"),Item("second"),Item("third"));
        var range = new SpanRows(new(0,2),new(2,3));
        c.Delete(range);
        Require(c.Rows.Select(x => x.Text).SequenceEqual(["fi","rd"]), "partial delete");
        c.Type(0,"fi!",3,2);
        Require(c.Rows[1].Text == "rd" && c.Rows[0].Text == "fi!", "no resurrection");
        c.Undo(c.Focus);
        c.Undo(c.Focus);
        Require(c.Rows[1].Text == "second", "one undo for whole delete");
        c.Redo(c.Focus);
        Require(c.Rows.Length == 2, "redo");
        var d = Model(Item("A"),Item("B",1),Item("C",2),Item("D",1),Item("E"));
        d.Delete(new(new(0,0),new(1,1)));
        Require(d.Rows.Select(x => x.Depth).SequenceEqual([0,0,0]) && d.Rows[0].Text == "C", "descendants survive");
        var e = Model(Item("📚AB"));
        e.Enter(new(new(0,2),new(0,3)));
        Require(e.Rows[0].Text == "📚" && e.Rows[1].Text == "B", "UTF-16 selection");
        var list = Markdown.ParseList("- [X] ~~父~~\r\n\t1. ~~子~~\r\n\t- ~~资料~~\r\n")!;
        e.Replace(new(new Caret(1,0)), "", list);
        Require(e.Rows[2].Id != list[1].Id && e.Rows[1].Checked && e.Rows[2].ManualStrikethrough &&
            e.Rows[3].Text == "资料B" && e.Focus == new Caret(3,2), "paste metadata and suffix");
        foreach (var ending in new[] { "\n","\r\n","\r","\n\r\n","\u2029" })
            Require(Markdown.TrimParagraph("  测试  " + ending) == "  测试  ", "strip single trailing paragraph");
        Require(Markdown.TrimParagraph("多\n行\n") == "多\n行\n", "internal multiline");
        var month = Day.Month(Date("2026-08-13")).ToArray();
        Require(month.Length == 42 && month[0] == Date("2026-07-27") && month[^1] == Date("2026-09-06"), "Monday first");
        Require(Day.First(Date("2028-01-31")).AddMonths(1) == Date("2028-02-01") &&
            Day.Month(Date("2028-02-29")).Contains(Date("2028-02-29")), "leap month");
        Console.WriteLine($"Editing and calendar cumulative: {checks}");
    }

    static void Protection()
    {
        static void Refuses(Action call, string name)
        {
            try { call(); }
            catch (Exception ex) when (DayFile.IsStorageError(ex)) { Require(true,name); return; }
            throw new Exception(name);
        }
        var key = Date("2025-09-10");
        var f = DayFile.Open(work,key);
        Require(!File.Exists(f.Path),"read missing day does not write");
        var e = new Outline(f.Saved);
        e.Add();
        e.Type(0,"原始 📚",5,0);
        f.Save(e.Document);
        byte[] first = File.ReadAllBytes(f.Path);
        var stale = DayFile.Open(work,key);
        e.Toggle(new(0,0));
        f.Save(e.Document);
        Require(File.ReadAllBytes(f.Path+".bak").SequenceEqual(first), "previous valid copy");
        Refuses(() => stale.Save(stale.Saved),"reject stale writers");
        Refuses(() => f.Save(Day.Empty(SampleDate)),"reject wrong day");
        Require(DayFile.Open(work,key).Saved.Items.Single().Checked, "restart checked");
        var obj = JsonNode.Parse(first)!;
        var row = obj["items"]![0]!;
        var invalid = new[] { "{", "null", "{}", "[]", obj.ToJsonString().Replace("2025-09-10","2025-02-30"),
            obj.ToJsonString().Replace("checkbox","futureKind"), obj.ToJsonString().Replace((string)row["id"]!,"bad-id"),
            obj.ToJsonString().Replace((string)obj["updatedAt"]!,"broken") };
        foreach (var bad in invalid)
        {
            File.WriteAllText(f.Path,bad);
            Refuses(() => DayFile.Open(work,key), "invalid JSON");
            Refuses(() => f.Save(e.Document), "changed after open");
            Require(File.ReadAllText(f.Path) == bad, "corrupt original retained");
        }
        row["future"] = 15;
        obj["other"] = true;
        File.WriteAllText(f.Path,obj.ToJsonString());
        var extra = DayFile.Open(work,key);
        extra.Save(extra.Saved);
        Require(JsonNode.DeepEquals(obj,JsonNode.Parse(File.ReadAllBytes(f.Path))), "unknown metadata");
        obj["items"]!.AsArray().Add(row.DeepClone());
        File.WriteAllText(f.Path,obj.ToJsonString());
        Refuses(() => DayFile.Open(work,key),"duplicate ID");
        Require(!Directory.EnumerateFiles(Path.Combine(work,"days"),"*.tmp").Any(),"no abandoned transaction");
        Console.WriteLine($"Storage protection cumulative: {checks}");
    }

    [STAThread]
    static int Main(string[] args)
    {
        try
        {
            if (args is ["--private", ..]) return InPrivateProcess(args);
            if (args.Length < 1 || !Path.IsPathFullyQualified(args[0]) || Directory.Exists(args[0]))
                throw new ArgumentException("A new absolute test directory is required.");
            work = Directory.CreateDirectory(args[0]).FullName;
            Samples();
            Editing();
            Protection();
            ExportFiles();
            checks += ArchiveChecks.Run();
            FeatureChecks();
            RunDesktop(args);
            Console.WriteLine($"PASS {checks} assertions");
            return 0;
        }
        catch (Exception ex) { Console.Error.WriteLine(ex); return 1; }
    }
    static partial void RunDesktop(string[] args);
}
