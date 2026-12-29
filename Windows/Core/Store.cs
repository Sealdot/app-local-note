using System;
using System.IO;
using System.Security.Cryptography;
using System.Text.Json;

namespace LocalNote.Core;

// Only a successful read issues a write handle. Never turn a read error into an empty editable day.
public sealed class DayFile
{
    public string Path { get; }
    public DateOnly Date { get; }
    public Day Saved { get; private set; }
    byte[]? baseline;
    public string Revision { get; private set; } = "";
    public bool Exists => baseline != null;
    public bool Unchanged()
    {
        var current = Read();
        return (current == null) == (baseline == null) && current.AsSpan().SequenceEqual(baseline) &&
            (baseline != null || !File.Exists(Path + ".bak"));
    }

    public static DayFile Open(string root, DateOnly date) => new(root, date);

    DayFile(string root, DateOnly date)
    {
        Date = date;
        Path = System.IO.Path.Combine(root, "days", Day.Key(date) + ".json");
        baseline = Read();
        if (baseline == null)
        {
            if (File.Exists(Path + ".bak")) throw new IOException("主文件缺失，保留了备份");
            Saved = Day.Empty(date);
            return;
        }
        Saved = Day.Decode(baseline, date);
        Revision = Convert.ToHexString(SHA256.HashData(baseline));
    }

    byte[]? Read()
    {
        try { return File.ReadAllBytes(Path); }
        catch (FileNotFoundException) { return null; }
        catch (DirectoryNotFoundException) { return null; }
    }

    public static bool IsStorageError(Exception e) =>
        e is IOException or UnauthorizedAccessException or JsonException or NotSupportedException;

    public void Save(Day day)
    {
        day.Check(Date);
        var bytes = JsonSerializer.SerializeToUtf8Bytes(day, Day.Json);
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Path)!);
        var temp = Path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                stream.Write(bytes);
                stream.Flush(flushToDisk: true);
            }
            // Refuse external changes, including a file created, removed or damaged since loading.
            if (!Unchanged())
                throw new IOException("文件已被其他程序修改");
            if (baseline == null) File.Move(temp, Path);
            else File.Replace(temp, Path, Path + ".bak");
            baseline = bytes;
            Revision = Convert.ToHexString(SHA256.HashData(bytes));
            Saved = day;
        }
        finally
        {
            try { File.Delete(temp); } catch (Exception e) when (IsStorageError(e)) { }
        }
    }
}
