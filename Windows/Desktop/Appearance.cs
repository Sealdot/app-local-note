using System;
using System.IO;
using System.Linq;
using System.Security;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using LocalNote.Core;
using Microsoft.Win32;

namespace LocalNote;

// Preferences are per profile and intentionally omitted from portable day backups.
internal sealed record Appearance(int Mode = 0, int Theme = 0, int Accent = 0)
{
    public static readonly string[] Modes = ["跟随系统", "浅色", "深色"];
    public static readonly string[] Themes = ["系统原生", "纸张", "石墨", "午夜"];
    public static readonly string[] Accents = ["蓝色", "绿色", "紫色", "橙色", "红色", "青色"];

    public static Appearance Load(string root)
    {
        try
        {
            var value = JsonSerializer.Deserialize<Appearance>(File.ReadAllBytes(Path.Combine(root, "appearance.json")), Day.Json);
            if (value is not null && (uint)value.Mode < Modes.Length && (uint)value.Theme < Themes.Length &&
                (uint)value.Accent < Accents.Length) return value;
        }
        catch (Exception e) when (DayFile.IsStorageError(e)) { }
        return new();
    }

    public void Save(string root)
    {
        Directory.CreateDirectory(root);
        var path = Path.Combine(root, "appearance.json");
        var temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllBytes(temp, JsonSerializer.SerializeToUtf8Bytes(this, Day.Json));
            File.Move(temp, path, true);
        }
        finally { try { File.Delete(temp); } catch (Exception e) when (DayFile.IsStorageError(e)) { } }
    }

    public bool Dark()
    {
        if (Mode != 0) return Mode == 2;
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            return key?.GetValue("AppsUseLightTheme") is 0;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or SecurityException)
        { return false; }
    }
}

// Recolor existing controls in place. Theme changes must not recreate text editors, lose an
// unfinished composition, change the active date, or put an operation on the outline undo stack.
internal sealed class JournalColors
{
    public readonly SolidColorBrush Paper = new(), Surface = new(), Text = new(), Secondary = new(),
        Divider = new(), Accent = new(), OnAccent = new(), Selection = new(), Tint = new(),
        Warning = new(), Success = new(), Pending = new();
    public readonly SolidColorBrush[] Levels = Six(), LevelText = Six();
    static SolidColorBrush[] Six() => Enumerable.Range(0, 6).Select(_ => new SolidColorBrush()).ToArray();

    // Surface, page, foreground, secondary text, rule. Values are paired by theme and mode.
    static readonly int[][] Palettes =
    [
        [0xF8FAFD, 0xFFFFFF, 0x172330, 0x526377, 0xD6E0EA],
        [0x2D2E31, 0x202124, 0xF2F2F2, 0xB6B7BB, 0x484A50],
        [0xF7F1E6, 0xFDF9F2, 0x2F2A24, 0x6D6052, 0xD8CEBE],
        [0x302A23, 0x24201B, 0xF3E9D9, 0xBFB2A0, 0x514637],
        [0xE9E9E7, 0xF4F4F2, 0x1F2022, 0x5D6065, 0xC7C8C9],
        [0x323335, 0x27282A, 0xF0F0EE, 0xB9BBC1, 0x505357],
        [0xEDF2F8, 0xF7FAFD, 0x162033, 0x53637C, 0xC8D2E0],
        [0x1A2536, 0x121A28, 0xECF3FF, 0xADBCD0, 0x364963]
    ];
    static readonly int[] Light = [0x105BB6, 0x136B44, 0x7840B8, 0xA64509, 0xB32939, 0x00696F];
    static readonly int[] Dark = [0x87BCFF, 0x64D4A1, 0xCEA3FF, 0xFFB26A, 0xFF919B, 0x5DD2D4];

    static Color Rgb(int n) => Color.FromRgb((byte)(n >> 16), (byte)(n >> 8), (byte)n);
    static Color Mix(Color a, Color b, double t)
    {
        byte Blend(byte x, byte y) => (byte)Math.Round(x + (y - x) * t);
        return Color.FromRgb(Blend(a.R, b.R), Blend(a.G, b.G), Blend(a.B, b.B));
    }

    static Color Foreground(Color color)
    {
        static double Linear(byte c) => c <= 10 ? c / 3294.6 : Math.Pow((c / 255.0 + .055) / 1.055, 2.4);
        return .2126 * Linear(color.R) + .7152 * Linear(color.G) + .0722 * Linear(color.B) > .179
            ? Colors.Black : Colors.White;
    }

    public void Set(Appearance style, bool dark)
    {
        var palette = Palettes[style.Theme * 2 + (dark ? 1 : 0)];
        Surface.Color = Rgb(palette[0]);
        Paper.Color = Rgb(palette[1]);
        Text.Color = Rgb(palette[2]);
        Secondary.Color = Rgb(palette[3]);
        Divider.Color = Rgb(palette[4]);
        Accent.Color = Rgb((dark ? Dark : Light)[style.Accent]);
        OnAccent.Color = Foreground(Accent.Color);
        Selection.Color = Mix(Paper.Color, Accent.Color, .23);
        Tint.Color = Mix(Paper.Color, Accent.Color, .09);
        Warning.Color = Rgb(dark ? 0xFFA37A : 0xA33819);
        Success.Color = Rgb(dark ? 0x74D9B3 : 0x16674E);
        Pending.Color = Rgb(dark ? 0xF3C569 : 0x8C6008);
        for (int i = 0; i < Levels.Length; i++)
        {
            var shade = i == 0 ? Mix(Paper.Color, Text.Color, .05) : Mix(Paper.Color, Accent.Color, .19 * i);
            Levels[i].Color = shade;
            LevelText[i].Color = Foreground(shade);
        }
    }
}

public partial class JournalWindow
{
    readonly JournalColors colors = new();
    internal Appearance Preferences { get; private set; } = new();
    bool? darkMode;

    void InitializeAppearance()
    {
        Preferences = Appearance.Load(root);
        RefreshAppearance();
        Activated += (_, _) => { if (Preferences.Mode == 0) RefreshAppearance(); };
    }

    void RefreshAppearance()
    {
        bool dark = Preferences.Dark();
        if (darkMode == dark) return;
        darkMode = dark;
        colors.Set(Preferences, dark);
        // WPF may freeze a brush stored in a shared style. DynamicResource lookups receive
        // fresh snapshots, leaving the brushes held by live text editors mutable.
        Resources["PageBrush"] = colors.Paper.Clone();
        Resources["SurfaceBrush"] = colors.Surface.Clone();
        Resources["MainInk"] = colors.Text.Clone();
        Resources["SecondaryInk"] = colors.Secondary.Clone();
        Resources["DividerBrush"] = colors.Divider.Clone();
        Resources["ActionBrush"] = colors.Accent.Clone();
        Resources["OnAction"] = colors.OnAccent.Clone();
        Resources["ActionTint"] = colors.Tint.Clone();
    }

    internal void ChangeAppearance(Appearance value)
    {
        value.Save(root);
        Preferences = value;
        darkMode = null;
        RefreshAppearance();
    }

    // Only share the button style. The compact daily checkbox template has no content
    // presenter and would hide labels on review and restore choices.
    internal void StyleTool(Window tool)
    {
        void Apply()
        {
            RefreshAppearance();
            tool.Background = colors.Paper;
            tool.Foreground = colors.Text;
            foreach (string key in new[] { "ActionBrush", "OnAction", "ActionTint", "MainInk", "SecondaryInk",
                "SurfaceBrush", "PageBrush", "DividerBrush" }) tool.Resources[key] = Resources[key];
        }
        Apply();
        tool.Activated += (_, _) => Apply();
        tool.Resources[typeof(Button)] = Resources[typeof(Button)];
        foreach (var type in new[] { typeof(CheckBox), typeof(RadioButton), typeof(Expander), typeof(TextBox) })
        {
            var style = new Style(type);
            style.Setters.Add(new Setter(Control.ForegroundProperty, new DynamicResourceExtension("MainInk")));
            if (type == typeof(TextBox))
            {
                style.Setters.Add(new Setter(Control.BackgroundProperty, new DynamicResourceExtension("SurfaceBrush")));
                style.Setters.Add(new Setter(Control.BorderBrushProperty, new DynamicResourceExtension("DividerBrush")));
                style.Setters.Add(new Setter(TextBox.CaretBrushProperty, new DynamicResourceExtension("MainInk")));
            }
            tool.Resources[type] = style;
        }
    }

    internal MenuItem AppearanceMenu()
    {
        var menu = new MenuItem { Header = "外观" };
        void Group(string title, string[] options, Func<int> selected, Func<int, Appearance> next)
        {
            var group = new MenuItem { Header = title };
            for (int i = 0; i < options.Length; ++i)
            {
                int index = i;
                var item = new MenuItem { Header = options[i], IsChecked = index == selected() };
                item.Click += (_, _) =>
                {
                    try { ChangeAppearance(next(index)); }
                    catch (Exception ex) when (DayFile.IsStorageError(ex))
                    {
                        MessageBox.Show(this, "无法保存外观，已保留原设置。请检查数据目录的写入权限。", "Local Note");
                    }
                };
                group.Items.Add(item);
            }
            group.SubmenuOpened += (_, _) =>
            {
                for (int i = 0; i < options.Length; i++) ((MenuItem)group.Items[i]).IsChecked = selected() == i;
            };
            menu.Items.Add(group);
        }
        Group("显示模式", Appearance.Modes, () => Preferences.Mode, i => Preferences with { Mode = i });
        Group("主题", Appearance.Themes, () => Preferences.Theme, i => Preferences with { Theme = i });
        Group("强调色", Appearance.Accents, () => Preferences.Accent, i => Preferences with { Accent = i });
        return menu;
    }
}
