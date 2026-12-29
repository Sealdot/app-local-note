using System;
using System.ComponentModel;
using Microsoft.Win32.SafeHandles;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace LocalNote.Tests;

// An isolated desktop with no SwitchDesktop, global key injection or shell automation.
// Fail closed if the OS cannot create it. Every child gets the explicit private name.
internal static partial class Checks
{
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CreateDesktop(string name, IntPtr device, IntPtr mode, uint flags, uint access, IntPtr attributes);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool GetUserObjectInformation(IntPtr handle, int index, StringBuilder value, int size, out int needed);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr desk);
    [DllImport("user32.dll")] static extern IntPtr GetThreadDesktop(uint id);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct Startup
    {
        public int size;
        public string? reserved, desktop, title;
        public int x, y, width, height, columns, rows, fill, flags;
        public short show, padding;
        public IntPtr data, input, output, error;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct Info { public IntPtr process, thread; public int pid, tid; }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateProcess(string path, StringBuilder command, IntPtr sa, IntPtr tsa, bool inherit,
        uint flags, IntPtr environment, string? cwd, ref Startup startup, out Info process);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindow(string? cls, string name);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out int pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);

    static string desktopName = "LocalNoteTest-" + Guid.NewGuid().ToString("N");

    static partial void RunDesktop(string[] args)
    {
        var desk = CreateDesktop(desktopName, IntPtr.Zero, IntPtr.Zero, 0, 0x01FF, IntPtr.Zero);
        if (desk == IntPtr.Zero) throw new Win32Exception();
        try
        {
            var runner = Path.Combine(AppContext.BaseDirectory,"LocalNote.Tests.exe");
            var arguments = $"--private \"{work}\" {desktopName} {checks}";
            if (args.Length == 2) arguments += $" \"{Path.GetFullPath(args[1])}\"";
            using var child = Launch(runner,arguments);
            try
            {
                if (!child.WaitForExit(CheckIdle ? 720000u : 90000u)) throw new TimeoutException("private test process");
                string log = Path.Combine(work,"native.txt");
                if (File.Exists(log)) Console.Write(File.ReadAllText(log));
                if (child.ExitCode != 0) throw new Exception("Native test exit " + child.ExitCode);
                checks = int.Parse(File.ReadAllText(Path.Combine(work,"count.txt")));
            }
            finally { StopOwnChild(child); }
        }
        finally { CloseDesktop(desk); }
    }

    static int InPrivateProcess(string[] args)
    {
        var name = new StringBuilder(256);
        if (!GetUserObjectInformation(GetThreadDesktop(GetCurrentThreadId()),2,name,512,out _) ||
            !args[2].StartsWith("LocalNoteTest-",StringComparison.Ordinal) || name.ToString() != args[2]) return 3;
        work = args[1];
        desktopName = args[2];
        checks = int.Parse(args[3]);
        using var output = new StreamWriter(Path.Combine(work,"native.txt")) { AutoFlush = true };
        Console.SetOut(output);
        try
        {
            NativeControls();
            if (args.Length == 5) Packaged(args[4]);
            File.WriteAllText(Path.Combine(work,"count.txt"),checks.ToString());
            return 0;
        }
        catch (Exception ex) { Console.WriteLine(ex); return 1; }
    }

    [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(SafeProcessHandle process, uint ms);
    [DllImport("kernel32.dll")] static extern bool GetExitCodeProcess(SafeProcessHandle process, out int code);
    [DllImport("kernel32.dll")] static extern bool TerminateProcess(SafeProcessHandle process, uint code);
    [StructLayout(LayoutKind.Sequential)]
    struct Counters { public ulong reads, writes, other, bytesRead, bytesWritten, bytesOther; }
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetProcessIoCounters(SafeProcessHandle process, out Counters counters);
    static bool CheckIdle => Environment.GetEnvironmentVariable("LOCALNOTE_TEST_IDLE") == "1";
    [DllImport("user32.dll")] static extern uint WaitForInputIdle(SafeProcessHandle process, uint ms);
    sealed class Child(Info info) : IDisposable
    {
        readonly SafeProcessHandle handle = new(info.process,true);
        public int Id { get; } = info.pid;
        public bool WaitForExit(uint ms) => WaitForSingleObject(handle,ms) == 0;
        public bool WaitForInputIdle(uint ms) => Checks.WaitForInputIdle(handle,ms) == 0;
        public bool HasExited => WaitForExit(0);
        public Counters IO => GetProcessIoCounters(handle,out var counters) ? counters : throw new Win32Exception();
        public int ExitCode => GetExitCodeProcess(handle,out int code) ? code : throw new Win32Exception();
        public void Kill() => TerminateProcess(handle,1);
        public void Dispose() => handle.Dispose();
    }

    static Child Launch(string exe, string args)
    {
        var startup = new Startup { size = Marshal.SizeOf<Startup>(), desktop = desktopName };
        var cmd = new StringBuilder($"\"{exe}\" {args}");
        if (!CreateProcess(exe, cmd, IntPtr.Zero, IntPtr.Zero, false, 0x08000000, IntPtr.Zero,
            Path.GetDirectoryName(exe), ref startup, out var info)) throw new Win32Exception();
        CloseHandle(info.thread);
        return new Child(info);
    }

    static IntPtr Panel(int id)
    {
        var handle = FindWindow(null,"Local Note");
        GetWindowThreadProcessId(handle,out int pid);
        return id == pid && IsWindowVisible(handle) ? handle : IntPtr.Zero;
    }

    static void Packaged(string exe)
    {
        Require(Path.GetFileName(exe) == "LocalNote.exe" && File.Exists(exe), "extracted executable");
        var profile = Path.Combine(work,"日记 复验");
        Directory.CreateDirectory(Path.Combine(profile,"days"));
        var today = Core.Day.Key(Core.Day.Today);
        var sample = Core.DayFile.Open(Fixtures,SampleDate).Saved with { DateKey = today };
        var data = Core.DayFile.Open(profile, Core.Day.Today);
        data.Save(sample);
        for (int pass = 1; pass <= 2; ++pass)
        {
            using var app = Launch(exe,$"--data-dir \"{profile}\"");
            try
            {
                Require(app.WaitForInputIdle(12000) && !app.HasExited, "tray message loop");
                Thread.Sleep(450);
                Require(Panel(app.Id) == IntPtr.Zero, "no panel on initial launch");
                using var activate = Launch(exe,$"--data-dir \"{profile}\"");
                try
                {
                    Require(activate.WaitForExit(10000) && activate.ExitCode == 0, "single-instance activation");
                    Require(SpinWait.SpinUntil(() => Panel(app.Id) != IntPtr.Zero, 10000), "native panel visible");
                    Thread.Sleep(500);
                    Require(!app.HasExited && Panel(app.Id) != IntPtr.Zero, "panel stays open");
                    if (CheckIdle && pass == 1)
                    {
                        var date = Core.Day.Today;
                        var before = Core.DayFile.Open(profile,date);
                        Thread.Sleep(2000);
                        var start = app.IO;
                        Require(!app.WaitForExit(600000), "panel process survived ten minutes");
                        var end = app.IO;
                        Console.WriteLine($"Idle 600 s: reads {end.reads-start.reads}, writes {end.writes-start.writes}, " +
                            $"read bytes {end.bytesRead-start.bytesRead}, written bytes {end.bytesWritten-start.bytesWritten}");
                        Require(Panel(app.Id) != IntPtr.Zero && before.Unchanged() &&
                            !File.Exists(Path.Combine(profile, "quick-key.txt")), "idle panel and profile unchanged");
                    }
                    InspectRelease(Panel(app.Id), profile, pass);
                }
                finally { StopOwnChild(activate); }
            }
            finally { StopOwnChild(app); }
        }
        Console.WriteLine($"Clean extraction, single instance and restart: {checks}");
    }

    static void StopOwnChild(Child child)
    {
        if (child.HasExited) return;
        child.Kill();
        child.WaitForExit(5000);
    }
    static partial void InspectRelease(IntPtr panel, string profile, int pass);
}
