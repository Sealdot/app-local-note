using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace LocalNote.Core;

public enum Kind { Checkbox, Numbered, Bullet, Text }

public sealed record Entry
{
    public string Id { get; init; } = Guid.NewGuid().ToString("D").ToUpperInvariant();
    public int Depth { get; init; }
    public Kind Kind { get; init; } = Kind.Text;
    public string Text { get; init; } = "";
    public bool Checked { get; init; }
    public bool ManualStrikethrough { get; init; }
    public string CreatedAt { get; init; } = Day.Now();
    private readonly string? updated;
    public string UpdatedAt { get => updated ?? CreatedAt; init => updated = value; }
    [JsonExtensionData] public Dictionary<string, JsonElement>? Other { get; init; }
    [JsonIgnore] public bool Struck => Checked || ManualStrikethrough;
}

public sealed record Day(string DateKey, Entry[] Items, string UpdatedAt)
{
    [JsonExtensionData] public Dictionary<string, JsonElement>? Other { get; init; }
    public static string Now() => DateTime.UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);
    public static string Key(DateOnly date) => date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
    public static DateOnly Today => DateOnly.FromDateTime(DateTime.Now);
    public static Day Empty(DateOnly date) => new(Key(date), [], Now());
    public static DateOnly First(DateOnly date) => new(date.Year, date.Month, 1);

    public static IEnumerable<DateOnly?> Month(DateOnly date)
    {
        var first = First(date);
        int start = first.DayNumber - ((int)first.DayOfWeek + 6) % 7;
        for (int i = start; i < start + 42; ++i)
            yield return i >= 0 && i <= DateOnly.MaxValue.DayNumber ? DateOnly.FromDayNumber(i) : null;
    }

    [JsonIgnore] public Activity Counts
    {
        get
        {
            int total = 0, completed = 0;
            foreach (var item in Items)
                if (item.Kind == Kind.Checkbox && !string.IsNullOrWhiteSpace(item.Text))
                {
                    ++total;
                    if (item.Checked) ++completed;
                }
            return new(completed, total);
        }
    }

    // Keep imported timestamp strings and UUIDs byte-for-byte on untouched rows.
    static bool Timestamp(string? s) => s != null && DateTimeOffset.TryParseExact(s,
        ["yyyy-MM-dd'T'HH:mm:ssK", "yyyy-MM-dd'T'HH:mm:ss.FFFFFFFK"],
        CultureInfo.InvariantCulture, DateTimeStyles.None, out _) &&
        (s.EndsWith('Z') || (s.Length >= 25 && s[^6] is '+' or '-'));

    public void Check(DateOnly date)
    {
        if (DateKey != Key(date) || !Timestamp(UpdatedAt) || Items == null)
            throw new JsonException("日文件格式或日期不符");
        var ids = new HashSet<Guid>();
        foreach (var e in Items)
            if (e == null || e.Text == null || !Guid.TryParseExact(e.Id, "D", out var id) || !ids.Add(id) ||
                e.Depth < 0 || e.Depth > 1024 || !Enum.IsDefined(e.Kind) ||
                !Timestamp(e.CreatedAt) || !Timestamp(e.UpdatedAt))
                throw new JsonException("条目格式错误或编号重复");
    }

    public static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.General)
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        WriteIndented = true,
        AllowDuplicateProperties = false,
        Converters = { new JsonStringEnumConverter<Kind>(JsonNamingPolicy.CamelCase, allowIntegerValues: false) }
    };
}

public readonly record struct Activity(int Completed, int Total)
{
    public int Level => Total == 0 ? 0 : Completed switch { 0 => 1, 1 => 2, <= 3 => 3, <= 6 => 4, _ => 5 };
}
