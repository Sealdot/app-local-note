using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading;
using LocalNote.Core;

namespace LocalNote.Tests;

internal static partial class Checks
{
    static Entry Row(string text,int depth = 0,Kind kind = Kind.Checkbox,bool done = false,bool strike = false) =>
        new() { Text = text, Depth = depth, Kind = kind, Checked = done, ManualStrikethrough = strike };
    static string Profile(string name) => Directory.CreateDirectory(Path.Combine(work,name)).FullName;
    static DayFile Put(string root, DateOnly date, params Entry[] rows)
    {
        var f = DayFile.Open(root,date);
        f.Save(f.Saved with { Items = rows });
        return f;
    }
    static void Reject(Action action,string name)
    {
        try { action(); }
        catch (Exception e) when (DayFile.IsStorageError(e) || e is InvalidDataException or OperationCanceledException)
        { Require(true,name); return; }
        throw new Exception("not rejected: " + name);
    }

    static void FeatureChecks()
    {
        Identities();
        SwiftBatch();
        WeekAndCarry();
        SearchRanges();
        CaptureAndRetry();
        BranchChecks();
        Console.WriteLine($"Identity, weekly review, search, capture, carry, branches cumulative: {checks}");
    }

    static void SwiftBatch()
    {
        string[] expected = ["- [x] ~~整理访谈记录~~", "- [x] ~~与设计核对交付范围~~",
            "- [x] ~~同步灰度发布计划~~", "保留旧入口，首周观察反馈",
            "- [ ] 灰度发布\n\t- [x] ~~核对名单~~\n\t- [ ] 确认上线时间\n\t私人备注：周一先单独问小林"];
        var first = Date("2026-12-14");
        var week = new WeekReview(Journal.Week(Path.Combine(Fixtures,"ArchiveV1"),first),first.AddDays(6));
        var selected = week.Rows.Where(r => r.Item.Text is "核对名单" or "确认上线时间").Select(r => r.Key).ToHashSet();
        var expectedReport = "## 12/14–12/20 工作回顾\n### 12/18 周五\n- 灰度发布\n  - [x] 核对名单\n  - [ ] 确认上线时间";
        Require(selected.Count == 2 && week.Report(selected,true,true) == expectedReport,
            "Swift report with two siblings, a single parent and no private note");
        Require(week.Report(selected,false,false) == "12/14–12/20 工作回顾\n12/18 周五\n✓ 核对名单\n○ 确认上线时间",
            "plain report without titles removes path indentation");
        var files = Archive.Export(Path.Combine(Fixtures,"ArchiveV1","days"),Profile("跨端导出"),first,first.AddDays(6));
        for (int i = 0; i < expected.Length; i++)
        {
            string name = Day.Key(first.AddDays(i)) + ".md";
            Require(File.ReadAllBytes(Path.Combine(files.Directory,name)).SequenceEqual(
                System.Text.Encoding.UTF8.GetBytes(expected[i])),"Swift batch bytes " + name);
        }
    }

    static void Identities()
    {
        string root = Profile("标识兼容");
        var friday = Date("2026-12-18");
        var f = Put(root,friday,Row("相同"),Row("相同"));
        Require(Guid.TryParse(f.Saved.FileID,out _) && f.Saved.Items.All(e => Guid.TryParse(e.Id,out _)), "UUIDs");
        var json = JsonNode.Parse(File.ReadAllBytes(f.Path))!;
        Require(json["fileID"] != null && json["fileId"] == null,"Swift fileID");
        json.AsObject().Remove("fileID");
        var rows = json["items"]!.AsArray();
        rows[0]!.AsObject().Remove("id");
        rows[1]!["inferredIdentity"] = true;
        rows[1]!["opaque"] = "ok";
        json["rebuiltIdentities"] = true;
        json["external"] = 7;
        File.WriteAllText(f.Path,json.ToJsonString());
        byte[] legacy = File.ReadAllBytes(f.Path);
        var old = Snapshot.Read(root,friday);
        Require(old.Rows().Count() == 2 && old.Rows().All(r => r.Identity == null), "old IDs never inferred as stable");
        var monday = Snapshot.Read(root,friday.AddDays(3));
        Reject(() => CarryPlan.Create(root,old,monday,new Dictionary<int,string>{{0,"改写"}},false), "legacy link");
        var independent = CarryPlan.Create(root,old,monday,new Dictionary<int,string>{{0,"改写"}},true);
        Require(independent.Copies == 1 && independent.Items.Single().Origin == null, "explicit independent copy");
        var live = old with { Draft = true };
        var earlier = live.Rows().First();
        var moved = live with { Document = live.Document! with { Items = live.Document.Items.Reverse().ToArray() } };
        Require(moved.Rows().First().Key != earlier.Key && moved.Rows().Last().Key == earlier.Key &&
            earlier.Resolve(moved.Document!,moved.Revision) < 0, "same-label draft selection must not follow index");
        Require(File.ReadAllBytes(f.Path).SequenceEqual(legacy) && !File.Exists(f.Path+".bak"), "reads never repair");
        File.AppendAllText(f.Path," ");
        var changed = DayFile.Open(root,friday);
        Require(old.Rows().First().Resolve(changed.Saved,changed.Revision) < 0,"stale legacy lookup rejected");
        changed.Save(changed.Saved);
        var reloaded = DayFile.Open(root,friday).Saved;
        Require(reloaded.Other!["external"].GetInt32()==7 && reloaded.Items[1].Other!["opaque"].GetString()=="ok" &&
            reloaded.Items[0].InferredIdentity && reloaded.Identity(reloaded.Items[0]) == null, "inferred & unknown fields");
        var swift = DayFile.Open(Path.Combine(Fixtures,"ArchiveV1"),Date("2026-12-21")).Saved;
        var id = swift.Items.Single(e => e.Origin != null).Origin!.Source;
        Require(id.DateKey == "2026-12-18" && id.ItemID.EndsWith("180003"), "Swift lineage decoded");
    }

    static void WeekAndCarry()
    {
        string root = Profile("分享隐私");
        var friday = Date("2026-12-25");
        var monday = friday.AddDays(3);
        var tuesday = monday.AddDays(1);
        Require(Journal.Monday(friday.AddDays(2)) == Date("2026-12-21") &&
            Journal.Monday(Date("2027-01-03")) == monday && Journal.Monday(monday)==monday,"ISO week boundaries");
        var file = Put(root,friday, Row("私密标题",done:true), Row("同名",1),Row("同名",1),
            Row("已完成",1,done:true),Row("手动划线",1,strike:true),Row("私密备注",1,Kind.Text),
            Row("说明",1,Kind.Numbered),Row("清单",1,Kind.Bullet));
        var bytes = File.ReadAllBytes(file.Path);
        var source = Snapshot.Read(root,friday);
        var target = Snapshot.Read(root,monday);
        Require(Journal.Previous(root,monday).Day?.Date==friday,"skip empty weekend");
        var sunday = Put(root,monday.AddDays(-1),Row("只是记录",kind:Kind.Text));
        Require(Journal.Previous(root,monday).Day?.Date == monday.AddDays(-1) &&
            !sunday.Saved.Items.Any(CarryPlan.Eligible), "notes Sunday stays default");
        File.WriteAllText(sunday.Path,"{bad");
        var back = Journal.Previous(root,monday);
        Require(back.Day?.Date==friday && back.Missing.SequenceEqual([monday.AddDays(-1)]),"weekend gap");
        Require(source.Rows().Where(r=>r.Pending).Select(r=>r.Index).SequenceEqual([1,2]),"eligible only");
        CarryPlan Plan(params int[] ids) => CarryPlan.Create(root,source,target,
            ids.ToDictionary(i=>i,i=>i==1?"公开行动":source.Document!.Items[i].Text),false);
        var plan = Plan(1,2,6);
        Require(plan.Items.Length == 4 && plan.Items[0].Kind == Kind.Text &&
            plan.Items.Count(i=>i.Text == "私密标题")==1 && plan.Items[^1].Kind==Kind.Numbered,"single shared path");
        Require(plan.Items[1].Origin!.Root.ItemID != plan.Items[2].Origin!.Root.ItemID &&
            !plan.Items.Any(i=>i.Text=="私密备注"), "same text, distinct IDs and explicit notes only");
        Reject(() => Plan(0),"completed parent");
        var single = Plan(1);
        var next = DayFile.Open(root,monday);
        var model = new Outline(next.Saved);
        single.Verify(root,next,monday);
        Require(model.Append(single.Items,next.Save) && model.Rows.Length==2 && model.Rows[0].Kind==Kind.Text,"carry child");
        var saved = JsonNode.Parse(File.ReadAllBytes(next.Path))!;
        var origins = saved["items"]![1]!["origin"]!;
        Require(origins["root"]!["fileID"]!.ToString()==source.Document!.FileID &&
            origins["source"]!["itemID"]!.ToString()==source.Document.Items[1].Id,"Swift lineage encoding");
        Reject(()=>single.Verify(root,next,monday),"repeat press");
        Require(model.Undo(model.Focus) && model.Rows.Length==0 && model.Redo(default) &&
            model.Rows[1].Origin!=null,"group undo and redo");
        var pasted = new Outline(Day.Empty(monday) with { Items=[Row("")] });
        pasted.Replace(new SpanRows(default(Caret)),"",single.Items);
        Require(pasted.Rows.All(r=>r.Origin==null),"ordinary paste independent");
        Require(File.ReadAllBytes(file.Path).SequenceEqual(bytes),"Friday unchanged");
        var hit = Journal.Search(root,"公开行动",false,monday).Hits.Single();
        var review = new WeekReview(Journal.Week(root,monday),monday);
        HashSet<string> selection = [hit.Key];
        string publish = review.Report(selection,false,false);
        Require(publish == "2026/12/28–2027/1/3 工作回顾\n12/28 周一\n○ 公开行动" && !publish.Contains("私密") && !publish.Contains(hit.Item.Id),
            "privacy: exact shared text");
        Require(review.Report(selection,true,false) == "## 2026/12/28–2027/1/3 工作回顾\n### 12/28 周一\n- [ ] 公开行动","Markdown report");
        var nextPlan = CarryPlan.Create(root,Snapshot.Read(root,monday),Snapshot.Read(root,tuesday),
            new Dictionary<int,string>{{1,"跟进一次"}},false);
        var second = DayFile.Open(root,tuesday);
        nextPlan.Verify(root,second,tuesday);
        var two = new Outline(second.Saved);
        two.Append(nextPlan.Items,second.Save);
        Require(two.Rows[1].Origin!.Source.DateKey==Day.Key(monday) &&
            two.Rows[1].Origin!.Root.DateKey==Day.Key(friday),"chain identity");
        two.Toggle(new(1,0)); second.Save(two.Document);
        var duplicate = CarryPlan.Create(root,source,Snapshot.Read(root,tuesday),
            new Dictionary<int,string>{{1,"不能重复"}},false);
        Require(duplicate.Duplicates==1 && duplicate.Items.Length==0,"done roots dedup after restart");
        Put(root,tuesday.AddDays(1),Row("手划",strike:true),Row("未来待办"),Row("资料",kind:Kind.Bullet));
        review = new(Journal.Week(root,monday),tuesday);
        Require(!review.Filter(ReviewFilter.Pending,selection).Any() &&
            review.Filter(ReviewFilter.Done,selection).Single().DayView.Date==tuesday, "latest weekly state only");
        Require(review.Filter(ReviewFilter.All,selection).Count()==7 &&
            review.Rows.Count(review.Future)==3 && review.Filter(ReviewFilter.Notes,selection).Count()==2,
            "all rows and future groups");
        var planKeys = review.Rows.Where(review.Future).Select(row => row.Key).ToHashSet();
        var future = review.Report(planKeys,true,false);
        Require(future.Contains("### 12/30 周三 · 安排") && future.Contains("- [ ] ~~手划~~") &&
            future.Contains("- 资料") && !future.Contains("公开行动"), "future plans require explicit selection");
        var earlier = new WeekReview(Journal.Week(root,friday),tuesday);
        Require(earlier.Filter(ReviewFilter.Pending,selection).Count()==2 &&
            earlier.Days.Any(d=>d.Error!=null),"later week cannot rewrite history");
        var copySource = Snapshot.Read(root,monday);
        var later = Snapshot.Read(root,tuesday.AddDays(2));
        var links = new Dictionary<int,string>{{1,"检查"}};
        var stale = CarryPlan.Create(root,copySource,later,links,false);
        File.WriteAllText(file.Path,"{}");
        Reject(()=>stale.Verify(root,DayFile.Open(root,later.Date),later.Date),"broken after preview");
        Reject(()=>CarryPlan.Create(root,copySource,later,links,false),"disconnected lineage");
        Require(CarryPlan.Create(root,copySource,later,links,true).Items[^1].Origin == null,"orphan manual copy");
        File.WriteAllBytes(file.Path,bytes);
        File.AppendAllText(next.Path," ");
        Reject(()=>stale.Verify(root,DayFile.Open(root,later.Date),later.Date),"changed source");
    }

    static void SearchRanges()
    {
        string root = Profile("跨日查找");
        var date = Date("2027-01-01");
        foreach (int delta in new[] {0,-89,-90,1})
            Put(root,date.AddDays(delta),Row("父",done:true),Row("a.B[中] A.b[中]",1,Kind.Numbered,strike:true));
        var f = Put(root,date.AddDays(-4));
        File.WriteAllText(f.Path,"bad");
        var recent = Journal.Search(root,"  A.b[中]  ",false,date);
        Require(recent.Hits.Length==2 && recent.Hits.All(h=>h.Path=="父") && recent.Errors.Length==1,
            "90 day inclusive boundary and literal search, one hit per row");
        Require(Journal.Search(root,"[中]",true,date).Hits.Select(h=>h.DayView.Date).SequenceEqual(
            new[]{date,date.AddDays(-89),date.AddDays(-90),date.AddDays(1)}),"all dates and future");
        Require(Journal.Search(root,"   ",true,date).Errors.Length==0,"blank search never scans");
        Reject(()=>Journal.Search(root,"中",true,date,token:new CancellationToken(true)),"cancel old search");
        var draft = new Snapshot(date,Day.Empty(date) with { Items=[Row("草稿")] },"",Draft:true);
        Require(Journal.Search(root,"草稿",false,date,draft).Hits.Single().DayView.Draft,"search in-memory edit");
        var before = recent.Hits.First();
        Put(root,date,Row("父"),Row(before.Item.Text,1));
        var current = DayFile.Open(root,date);
        Require(before.Resolve(current.Saved,current.Revision)<0, "never jump to rebuilt ID with matching text");
        foreach (var civil in new[] { Date("2026-03-08"),Date("2026-11-01"),Date("2028-02-29") })
        {
            var week = Journal.Week(root,civil);
            Require(week.Select(d=>d.Date.DayNumber).SequenceEqual(Enumerable.Range(Journal.Monday(civil).DayNumber,7)),
                "civil calendar across DST and leap days");
        }
    }

    static void CaptureAndRetry()
    {
        string root = Profile("日期与输入");
        var prior = Date("2026-12-31");
        var now = prior.AddDays(1);
        var source = Put(root,prior,Row("待办"));
        var target = DayFile.Open(root,now);
        var editor = new Outline(target.Saved);
        var plan = CarryPlan.Create(root,Snapshot.Read(root,prior),Snapshot.Read(root,now),
            new Dictionary<int,string>{{0,"续做"}},false);
        var quick = new QuickDraft(prior){Text="  中文\r\n第二行 \n "};
        int calls = 0;
        void Submit(DateOnly date,Entry item)
        {
            Require(date==now && item.Text=="中文 第二行","normalized preview");
            ++calls;
            if (calls==1) throw new IOException("simulated disk full");
            editor.Append([item],target.Save);
        }
        Require(quick.Submit(now,false,Submit)!.Contains("再次") && calls==0,"midnight confirmation");
        Require(quick.Submit(now,true,Submit)!=null && calls==0,"key repeat");
        Require(quick.Submit(now,false,Submit)!.Contains("未保存") && quick.Line.Length>0 && editor.Rows.Length==0,
            "capture failure retains draft");
        Require(quick.Submit(now,false,Submit)==null && quick.Line.Length==0 && editor.Rows.Length==1,"retry once");
        Require(quick.Submit(now,false,Submit)!=null && calls==2,"empty duplicate");
        Reject(()=>plan.Verify(root,target,now),"changed target");
        var rebuilt = CarryPlan.Create(root,Snapshot.Read(root,prior),Snapshot.Read(root,now),
            new Dictionary<int,string>{{0,"续做"}},false);
        rebuilt.Verify(root,target,now);
        Reject(()=>editor.Append(rebuilt.Items,_=>throw new IOException()),"failed append");
        Require(editor.Rows.Length==1 && editor.Rows[0].Text=="中文 第二行","failed append has no history side effects");
        editor.Append(rebuilt.Items,target.Save);
        Require(DayFile.Open(root,now).Saved.Items.Select(r=>r.Text).SequenceEqual(["中文 第二行","续做"]) &&
            editor.Undo(editor.Focus) && editor.Rows.Single().Text=="中文 第二行","two explicit appends, one undo");
        Require(source.Unchanged(),"history preserved");
        var bindings = new Dictionary<int,string>();
        bool Register(int id,string chord) => chord!="Ctrl+Alt+E" && bindings.TryAdd(id,chord);
        using (var keys = new HotkeySetting(root, Register,id => bindings.Remove(id)))
        {
            keys.Load();
            Require(keys.Active==0 && bindings.Count==0,"no default hotkey");
            Require(keys.Set("Ctrl+Alt+Q") && !keys.Set("Ctrl+Alt+E") && keys.Error!=null &&
                bindings.Values.Single()=="Ctrl+Alt+Q","conflict keeps prior registration");
            Require(keys.Set("Win+Alt+M") && bindings.Values.Single()=="Win+Alt+M","replacement");
        }
        using var loaded = new HotkeySetting(root,Register,id=>bindings.Remove(id));
        loaded.Load();
        Require(loaded.Current=="Win+Alt+M" && loaded.Set("") && bindings.Count==0,"restart and clear");
    }

    static void BranchChecks()
    {
        Outline Model(params Entry[] items) => new(Day.Empty(SampleDate) with { Items=items });
        foreach (var blocker in new[] { Row("未完成",1),Row("正文",1,Kind.Text),Row("编号",1,Kind.Numbered),
            Row("   ",1,done:true) })
            Require(!Model(Row("组",done:true),blocker).CanFold(0),"blocking descendant");
        var model = Model(Row("组一",done:true),Row("子",1,done:true),Row("说明",2,Kind.Text,strike:true),
            Row("组二"),Row("编号",1,Kind.Numbered),Row("末项"));
        var ids = model.Rows.Select(i=>i.Id).ToArray();
        Require(!model.Folded(0) && model.ToggleFold(0) && model.Hidden(2) &&
            model.Adjacent(0,1)==3 && model.Adjacent(3,-1)==0, "manual fold skip descendants");
        Require(model.Move(new(0,0),1) && model.Rows.Select(i=>i.Id).SequenceEqual(
            new[] {ids[3],ids[4],ids[0],ids[1],ids[2],ids[5]}) && model.Folded(2),"whole sibling move");
        Require(model.Undo(model.Focus) && model.Folded(0) && model.Redo(default) && model.Folded(2),"fold follows history");
        Require(model.Reveal(4,4) && !model.Hidden(4) && !new Outline(model.Document).Folded(2),"reveal and reopen");
        var untouched = Model(Row("甲"),Row("一",1),Row("乙"),Row("二",1));
        Require(!untouched.Move(new(1,0),1) && !untouched.Move(new(2,0),1) &&
            !untouched.Move(new(0,0),-1) && !untouched.Undo(default),"no cross-parent and no phantom undo");
    }
}
