using System;
using System.IO;
using System.Linq;
using System.Windows.Controls;
using System.Windows.Media;

namespace LocalNote.Tests;

internal static partial class Checks
{
    static void AppearanceChecks(JournalWindow view)
    {
        var original = view.Preferences;
        var field = view.Fields[0];
        var contents = field.Text;
        var saved = File.ReadAllBytes(Path.Combine(work, "days", "2026-12-25.json"));
        var palette = new JournalColors();
        for (int theme = 0; theme < Appearance.Themes.Length; ++theme)
        for (int mode = 1; mode <= 2; ++mode)
        for (int accent = 0; accent < Appearance.Accents.Length; ++accent)
        {
            var value = new Appearance(mode, theme, accent);
            view.ChangeAppearance(value);
            palette.Set(value, mode == 2);
            Pump();
            Require(((SolidColorBrush)view.Background).Color == palette.Paper.Color &&
                ((SolidColorBrush)view.AddButton.Background).Color == palette.Accent.Color &&
                ((SolidColorBrush)field.CaretBrush).Color == palette.Text.Color &&
                palette.Levels.Select(b => b.Color).Distinct().Count() == 6 && Appearance.Load(work) == value,
                $"palette {mode}/{theme}/{accent}");
        }
        Capture(view, "midnight");
        var menu = view.AppearanceMenu();
        Require(menu.Items.Cast<MenuItem>().Select(item => item.Items.Count).SequenceEqual(new[] {3,4,6}),
            "appearance menu choices");
        view.ChangeAppearance(original);
        Pump();
        Require(view.Fields[0] == field && field.Text == contents &&
            File.ReadAllBytes(Path.Combine(work, "days", "2026-12-25.json")).SequenceEqual(saved), "theme preserves editor and day");
    }
}
