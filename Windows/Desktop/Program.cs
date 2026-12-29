using System;
using System.Drawing;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Threading;
using Forms = System.Windows.Forms;
using LocalNote.Core;

namespace LocalNote;

internal static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        string root;
        if (args.Length == 0)
            root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LocalNote");
        else if (args is ["--data-dir", var path] && Path.IsPathFullyQualified(path))
            root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
        else return 2; // Invalid test or portable paths must never fall back to the real profile.

        var key = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(root.ToUpperInvariant())));
        using var wake = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\LocalNote-" + key, out var first);
        if (!first) { wake.Set(); return 0; }

        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        // Resolve interrupted restore before the tray, hotkey or any DayFile can open.
        string? recoveryError = null;
        try { Task.Run(() => Archive.Recover(Path.Combine(root, "days"))).GetAwaiter().GetResult(); }
        catch (Exception e) when (DayFile.IsStorageError(e) || e is InvalidDataException) { recoveryError = e.Message; }
        using var icon = Icon.ExtractAssociatedIcon(Environment.ProcessPath!) ?? SystemIcons.Application;
        using var menu = new Forms.ContextMenuStrip();
        using var tray = new Forms.NotifyIcon { Text = "Local Note · 每日大纲", Icon = icon, ContextMenuStrip = menu };
        // No window or journal is opened until a deliberate click or a second launch.
        JournalWindow? panel = null;
        QuickAccess? quick = null;
        JournalWindow Panel() => panel ??= new JournalWindow(root, recoveryError: recoveryError, quickAccess: quick);
        void Open(bool today = false)
        {
            Panel().OpenPanel(today);
        }
        void Exit()
        {
            if (panel != null && !panel.PrepareExit()) { Open(); return; }
            tray.Visible = false;
            app.Shutdown();
        }
        menu.Items.Add("打开今天", null, (_, _) => Open(true));
        var capture = menu.Items.Add("快速记录", null, (_, _) => quick?.Open());
        quick = new QuickAccess(root, Panel, status => capture.Text = "快速记录" + (status == "" ? "" : "   " + status));
        menu.Items.Add("周回顾与周报", null, (_, _) => { Open(); Panel().ShowWeek(); });
        menu.Items.Add("搜索记录", null, (_, _) => { Open(); Panel().ShowSearch(); });
        if (recoveryError != null) tray.Text = "Local Note · 恢复受阻，请打开重试";
        menu.Items.Add("退出 Local Note", null, (_, _) => Exit());
        tray.MouseClick += (_, e) => { if (e.Button == Forms.MouseButtons.Left) Open(); };
        var listener = ThreadPool.RegisterWaitForSingleObject(wake, (_, _) =>
            app.Dispatcher.BeginInvoke(() => Open(), DispatcherPriority.Normal), null, Timeout.Infinite, false);
        app.SessionEnding += (_, _) => panel?.Flush();
        tray.Visible = true;
        try { return app.Run(); }
        finally { listener.Unregister(null); quick.Dispose(); tray.Visible = false; }
    }
}
