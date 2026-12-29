using System;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows.Automation;
using LocalNote.Core;

namespace LocalNote.Tests;

internal static partial class Checks
{
    static partial void InspectRelease(IntPtr panel, string profile, int pass)
    {
        var window = AutomationElement.FromHandle(panel);
        var fields = window.FindAll(TreeScope.Descendants,
            new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Edit))
            .Cast<AutomationElement>().ToArray();
        Require(fields.Length == 8,"extracted WPF editor count");
        var export = window.FindFirst(TreeScope.Descendants,
            new PropertyCondition(AutomationElement.NameProperty, "导出 Markdown 文件"));
        Require(export != null && export.Current.IsEnabled && export.TryGetCurrentPattern(InvokePattern.Pattern, out _),
            "extracted Markdown export button");
        var value = (ValuePattern)fields[2].GetCurrentPattern(ValuePattern.Pattern);
        var check = window.FindFirst(TreeScope.Descendants,
            new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.CheckBox));
        var toggle = (TogglePattern)check.GetCurrentPattern(TogglePattern.Pattern);
        if (pass == 1)
        {
            Require(value.Current.Value == "确认场地" && toggle.Current.ToggleState == ToggleState.Off,
                "extracted sample read");
            var task = window.FindFirst(TreeScope.Descendants,
                new PropertyCondition(AutomationElement.NameProperty,"完成 确认场地"));
            ((TogglePattern)task.GetCurrentPattern(TogglePattern.Pattern)).Toggle();
            // Do not open the target while ReplaceFile is acquiring its exclusive handle.
            var backup = Path.Combine(profile, "days", Day.Key(Day.Today) + ".json.bak");
            Require(SpinWait.SpinUntil(() => File.Exists(backup),5000), "packaged save completed");
            Require(SpinWait.SpinUntil(() =>
            {
                try { return DayFile.Open(profile,Day.Today).Saved.Counts == new Activity(3,4); }
                catch (IOException ex) when ((ex.HResult & 0xFFFF) is 32 or 33) { return false; }
            },5000), "auto-save in packaged process");
        }
        else
        {
            Require(value.Current.Value == "确认场地" && toggle.Current.ToggleState == ToggleState.On,
                "linked completion persisted after forced restart");
            var calendar = window.FindFirst(TreeScope.Descendants,
                new PropertyCondition(AutomationElement.NameProperty, "月历"));
            ((InvokePattern)calendar.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
            Require(SpinWait.SpinUntil(() => window.FindFirst(TreeScope.Descendants,
                new PropertyCondition(AutomationElement.NameProperty,Day.Key(Day.Today) + "  已完成 3 / 4")) != null,
                5000), "packaged calendar counts");
        }
    }
}
