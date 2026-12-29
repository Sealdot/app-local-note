using System;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using LocalNote.Core;

namespace LocalNote.Tests;

internal static partial class Checks
{
    static void Layout()
    {
        var root = Directory.CreateDirectory(Path.Combine(work, "虚构布局")).FullName;
        var view = new JournalWindow(root);
        view.OpenPanel();
        var history = Day.Today.Year == 2024 ? Date("2023-12-31") : Date("2024-12-31");
        void Scenario(DateOnly date, string name, int count, bool longText = false)
        {
            if (count > 0)
            {
                var rows = Enumerable.Range(0, count).Select(i => new Entry
                {
                    Kind = Kind.Checkbox, Depth = i % 4 == 0 ? 0 : 1, Checked = i is 1 or 2,
                    Text = longText && i == 0 ? "整理读书会本月的活动记录，核对下周活动场地与参会名单，再准备两份资料分给各组。" :
                        new[] { "准备周末读书会", "确认活动场地", "整理书目", "检查图书归还情况" }[i % 4]
                }).ToArray();
                DayFile.Open(root, date).Save(Day.Empty(date) with { Items = rows });
            }
            view.Navigate(date);
            Pump();
            view.UpdateLayout();
            Capture(view, "layout-" + name);
            int visible = view.Lines.Children.OfType<Border>().Count(line =>
                line.TranslatePoint(new Point(0,line.ActualHeight), view.Scroll).Y <= view.Scroll.ActualHeight);
            string line = $"{name} {view.ActualWidth}x{view.ActualHeight} body={view.Scroll.ActualHeight} full={visible}";
            File.AppendAllText(Path.Combine(work,"layout.txt"), line + "\n");
            Require(view.ActualWidth == 440 && view.ActualHeight == 560 && view.Scroll.ActualHeight >= 454 &&
                (count == 0 || visible >= 11), "layout height and full rows");
            Require(!view.Today.IsVisible || view.Today.TranslatePoint(new Point(view.Today.ActualWidth,0), view).X <=
                view.MoreButton.TranslatePoint(default, view).X, "no date and more overlap");
            Require(view.DateButton.ActualWidth > 100 && view.AddButton.IsVisible, "header and add");
        }
        Scenario(Day.Today, "today", 17);
        Scenario(history, "year", 17);
        Scenario(history.AddDays(1), "long", 17, true);
        Scenario(history.AddDays(2), "empty", 0);
        view.PrepareExit();
        view.Close();
    }
}
