using System;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using LocalNote.Core;

namespace LocalNote.Tests;

internal static partial class Checks
{
    static void Wait(Task task)
    {
        var limit = Environment.TickCount64 + 12000;
        while (!task.IsCompleted && Environment.TickCount64 < limit)
        {
            var frame = new DispatcherFrame();
            var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(16) };
            timer.Tick += (_,_) => { timer.Stop(); frame.Continue = false; };
            timer.Start();
            Dispatcher.PushFrame(frame);
        }
        if (!task.IsCompleted) throw new TimeoutException("Private dispatcher");
        task.GetAwaiter().GetResult();
        Pump();
    }

    static void FeatureControls()
    {
        var root = Profile("六项原生");
        var today = Day.Today;
        var past = today.AddDays(-2);
        var src = Put(root,past,Row("已完成分组",done:true), Row("检索 准备名单",1,done:true),
            Row("检索 说明",1,Kind.Numbered,strike:true), Row("跟进反馈"),Row("只给自己看",kind:Kind.Text));
        var current = Put(root,today,Row("今日已有"));
        JournalWindow view = null!;
        using var quick = new QuickAccess(root,()=>view,_=>{},restoreFocus:false);
        view = new JournalWindow(root,quickAccess:quick);
        view.OpenPanel();
        view.Navigate(past);
        Pump();
        Click(view.MoreButton);
        var menu = view.MoreButton.ContextMenu!;
        Require(menu.IsOpen && menu.Items.OfType<MenuItem>().Any(i=>i.Header.ToString()!.Contains("快速记录")) &&
            menu.Items.Contains(view.ExportButton), "More native actions");
        menu.IsOpen = false;
        Require(view.DayText() == Markdown.Encode(src.Saved.Items).ReplaceLineEndings("\r\n"),"whole outline copy body");
        view.Fields[0].Focus();
        view.Handle(Key.OemPeriod,ModifierKeys.Control);
        Require(view.Editor.Folded(0) && !view.Fields[1].IsVisible && view.DayText().Contains("准备名单"),
            "fold hides only the view");
        Capture(view,"folded");
        view.Handle(Key.Down,ModifierKeys.None);
        Require(view.Range.Start.Row==3,"Down skips hidden");
        view.Handle(Key.Up,ModifierKeys.None);
        view.Handle(Key.Back,ModifierKeys.None);
        Require(!view.Editor.Folded(0) && view.Fields.Count==5 && src.Unchanged(),"reveal before deletion");
        view.Fold(0);
        view.Handle(Key.Down,ModifierKeys.Alt);
        Require(view.Editor.Folded(1) && view.Editor.Rows[0].Text == "跟进反馈","move folded group");
        view.Handle(Key.Z,ModifierKeys.Control);
        Require(view.Editor.Folded(0),"undo folded move");
        view.Fields[0].Select(0,1);
        view.Handle(Key.Down,ModifierKeys.Alt);
        Require(view.Editor.Folded(0),"no move from partial selection");
        view.Fields[0].Select(0,0);
        view.Flush();

        view.ShowSearch();
        var search = (SearchWindow)view.tool!;
        search.Query.Text = "早先";
        var prior = search.Pending;
        search.Query.Text = "检索";
        search.Scope.SelectedIndex = 1;
        Wait(search.Pending);
        Wait(prior);
        Require(search.Results!.Hits.Length==2 && search.Results.Hits[0].Path=="已完成分组", "latest search and path");
        Capture(search,"search");
        Require(view.Locate(search,search.Results.Hits[0],past) && !view.Editor.Folded(0) &&
            view.Fields[1].Text.Contains("准备名单") && view.Fields[1].SelectionLength == 0 &&
            view.Fields[1].CaretIndex == view.Fields[1].Text.Length && view.ReturnButton.IsVisible,"reveal search hit");
        view.Fields[1].Text = "新的文字";
        Click(view.ReturnButton);
        Wait(search.Pending);
        Require(search.Query.Text=="检索" && search.Scope.SelectedIndex==1 && search.Results!.Hits.Length==1,
            "return re-runs latest scope");
        search.Query.Text = "关闭";
        var closed = search.Pending;
        search.Close(); Wait(closed);
        Require(!search.IsVisible && view.tool==null,"cancel on close");
        view.Flush();

        view.ShowWeek();
        var week = (ReviewWindow)view.tool!;
        Wait(week.Pending);
        var chosen = week.List.Children.OfType<DockPanel>().SelectMany(p=>p.Children.OfType<CheckBox>())
            .First(b=>AutomationProperties.GetName(b).Contains("跟进反馈"));
        chosen.IsChecked = true;
        week.Filter.SelectedIndex = (int)ReviewFilter.Chosen;
        Require(week.Draft.Selection.Count==1 && week.List.Children.OfType<DockPanel>().Count()==1 &&
            !view.Editor.Rows[3].Checked,"report selection separate from completion");
        week.Generate(true);
        Require(week.Manuscript.Text.Contains("跟进反馈") && !week.Manuscript.Text.Contains("只给自己看"),"report privacy");
        week.Manuscript.Text = "人工整理的周报";
        view.Fields[4].Text = "改过的私人备注";
        view.Flush();
        Wait(week.Pending);
        Require(week.Manuscript.Text=="人工整理的周报" && week.Feedback.Text.Contains("保留") &&
            week.Review!.Rows.Any(r=>r.Item.Text=="改过的私人备注"), "edited sources refresh without losing manual text");
        week.Format.SelectedIndex = 1;
        Require(week.Manuscript.Text.Contains("跟进反馈") && !week.Manuscript.Text.Contains("只给自己看") &&
            week.Feedback.Text.Contains("保留"), "plain draft retains the selected content and the stale flag");
        week.Format.SelectedIndex = 0;
        Require(week.Manuscript.Text=="人工整理的周报" && week.Feedback.Text.Contains("保留"), "format change protects text");
        var monday = week.Monday;
        week.Load(monday.AddDays(-7)); Wait(week.Pending);
        Require(view.Date==past && week.Manuscript.Text=="","week paging leaves date");
        week.Load(monday); Wait(week.Pending);
        Require(week.Manuscript.Text=="人工整理的周报","per-week draft persists");
        week.Filter.SelectedIndex = 0;
        Capture(week,"review");
        week.Close();

        view.ShowCarry(3);
        var carry = (CarryWindow)view.tool!;
        Wait(carry.Pending);
        var picks = carry.Rows.Children.OfType<DockPanel>().SelectMany(p=>p.Children.OfType<CheckBox>()).ToList();
        Require(picks.Count(b=>b.IsChecked==true)==1 && AutomationProperties.GetName(picks.First(b=>b.IsChecked==true))
            .Contains("跟进反馈"),"right-click preselection");
        var edit = ((DockPanel)picks.First(b=>b.IsChecked==true).Parent).Children.OfType<TextBox>().Single();
        edit.Text="改写后跟进";
        carry.Build();
        Require(carry.Plan!.Items.Single().Text=="改写后跟进","preview rewritten text");
        Capture(carry,"carry");

        quick.Open();
        var capture = quick.Panel!;
        capture.Field.Text="第一行\r\n第二行";
        quick.Open();
        Require(quick.Panel==capture && capture.Draft.Line=="第一行 第二行", "one quick window");
        capture.Hide(); quick.Open();
        Require(capture.Field.Text.Contains("第二行"),"quick draft survives blur");
        capture.Type.SelectedIndex = 1;
        var ime = new TextComposition(InputManager.Current,capture.Field,"",TextCompositionAutoComplete.Off);
        TextCompositionManager.StartComposition(ime);
        capture.Save(false);
        Require(current.Unchanged(),"IME confirm does not submit");
        TextCompositionManager.CompleteComposition(ime);
        Pump();
        capture.Field.Text = "第一行\r\n第二行";
        Capture(capture,"quick");
        capture.Save(true);
        Require(current.Unchanged(),"held Enter does not submit");
        capture.Save(false);
        Require(DayFile.Open(root,today).Saved.Items[^1] is { Kind: Kind.Text, Text: "第一行 第二行" } &&
            view.Date==past && !capture.IsVisible, "capture appends today only");
        carry.Commit();
        Require(carry.IsVisible && carry.Plan==null && edit.Text=="改写后跟进", "capture invalidates stale carry");
        carry.Build();
        carry.Commit();
        Require(!carry.IsVisible && DayFile.Open(root,today).Saved.Items.Length==3 && view.Date==past,"fresh append");
        view.Navigate(today);
        view.Handle(Key.Z,ModifierKeys.Control);
        Require(view.Editor.Rows.Length==2 && view.Editor.Rows[^1].Kind==Kind.Text,"undo only carried batch");
        view.Handle(Key.Y,ModifierKeys.Control);
        view.Flush();

        view.Navigate(past);
        byte[] source = File.ReadAllBytes(src.Path);
        File.WriteAllText(src.Path,"{foreign");
        view.Fields[3].Text="仍在编辑";
        Require(!view.Flush(),"history save failure");
        quick.Open();
        capture.Field.Text = "在今天添加";
        capture.Save(false);
        Require(view.Draft != null && view.Retry.IsVisible && view.Date==past && view.Fields[3].Text=="仍在编辑" &&
            File.ReadAllText(src.Path)=="{foreign", "quick preserves failed historical draft");
        view.ShowSearch();
        search = (SearchWindow)view.tool!;
        search.Query.Text="在今天添加";
        Wait(search.Pending);
        Require(!view.Locate(search,search.Results!.Hits.Single(),today) && search.IsVisible &&
            view.Retry.IsVisible && view.Date==past, "failed navigation stays in results");
        search.Close();
        File.WriteAllBytes(src.Path,source);
        Require(view.Flush(),"history retry");

        view.ShowArchive();
        var data = (ArchiveWindow)view.tool!;
        var save = data.Run("backup",root);
        Require(view.busy && !view.CanAppend && !view.PrepareExit() && !view.Navigate(today),"block UI writes and exit");
        Reject(()=>view.Append(today,[Row("不允许")]),"no capture during backup");
        Wait(save);
        var path = Directory.GetDirectories(root,"LocalNote-*").Single();
        Wait(data.Run("export",root));
        Require(data.Feedback.Text.Contains("未处理 0") && !view.busy,"date-range export UI");
        data.Close();
        view.Fields[3].Text="恢复前临时文字";
        view.Flush();
        view.ShowArchive();
        data = (ArchiveWindow)view.tool!;
        Wait(data.Run("preview",path));
        var radios = data.PreviewRows.Children.OfType<StackPanel>().SelectMany(p=>p.Children.OfType<WrapPanel>())
            .SelectMany(p=>p.Children.OfType<RadioButton>()).ToList();
        Require(radios.Count==2 && radios[0].IsChecked==true && data.Replacements.Count==0, "keep by default");
        radios[1].IsChecked=true;
        radios[0].IsChecked=true;
        Require(data.Replacements.Count==0,"explicit keep cancels replace");
        radios[1].IsChecked=true;
        Capture(data,"restore");
        var restore = data.ApplyPlan(true);
        Require(view.busy && !view.CanAppend && !view.Navigate(today),"restore excludes editing");
        Reject(()=>view.Append(today,[Row("不允许")]),"no capture during restore");
        Wait(restore);
        Require(!view.busy && !view.Locked && view.Editor.Rows[3].Text=="仍在编辑" && !view.Editor.Undo(default) &&
            !view.Editor.Folded(0),"successful restore invalidates stale editor state");
        data.Close();
        view.ShowWeek();
        week = (ReviewWindow)view.tool!;
        Wait(week.Pending);
        Require(week.Manuscript.Text=="人工整理的周报" && week.Draft.Stale && week.Draft.Selection.Count==0,
            "restore retains manuscript but clears stale row selection");
        week.Manuscript.Clear();
        week.Close();
        view.ShowSearch(); search = (SearchWindow)view.tool!;
        search.Query.Text="恢复前临时文字"; Wait(search.Pending);
        Require(search.Results!.Hits.Length==0,"search after restore re-reads files");
        search.Close();
        Require(view.PrepareExit(),"clean exit after resolving drafts");
        view.Close();

        string marker = Path.Combine(root,"restore-pending.json");
        File.WriteAllText(marker,"bad");
        string? reason = null;
        try { Archive.Recover(Path.Combine(root,"days")); }
        catch (IOException ex) { reason=ex.Message; }
        var blocked = new JournalWindow(root,recoveryError:reason);
        blocked.OpenPanel();
        Wait(blocked.RetryRecovery());
        Require(blocked.Locked && !blocked.CanAppend && !blocked.AddButton.IsVisible && blocked.Fields.Count==0,
            "recovery failure keeps profile locked");
        File.Delete(marker);
        Wait(blocked.RetryRecovery());
        Require(!blocked.Locked && blocked.Fields.Count==4,"recovery retry reloads");
        blocked.PrepareExit(); blocked.Close();
        Console.WriteLine($"Private WPF feature channels: {checks}");
    }
}
