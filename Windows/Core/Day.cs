using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace LocalNote.Core;

public enum Kind { Checkbox, Numbered, Bullet, Text }

public sealed record ItemRef(string DateKey, [property: JsonPropertyName("fileID")] string FileID,
    [property: JsonPropertyName("itemID")] string ItemID)
{
    [JsonExtensionData] public Dictionary<string, JsonElement>? Other { get; init; }
    [JsonIgnore] public string Key => $"{DateKey}/{FileID}/{ItemID}".ToUpperInvariant();
    [JsonIgnore] public bool Valid => Day.TryDate(DateKey, out _) && Guid.TryParseExact(FileID, "D", out _) &&
        Guid.TryParseExact(ItemID, "D", out _);
}

public sealed record Origin(ItemRef Source, ItemRef Root)
{
    [JsonExtensionData] public Dictionary<string, JsonElement>? Other { get; init; }
}

public sealed record Entry
{
    public string Id { get; init; } = Guid.NewGuid().ToString("D").ToUpperInvariant();
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public Origin? Origin { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)] public bool InferredIdentity { get; init; }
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
    [JsonPropertyName("fileID"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? FileID { get; init; }
    [JsonExtensionData] public Dictionary<string, JsonElement>? Other { get; init; }
    public static string Now() => DateTime.UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);
    public static string Key(DateOnly date) => date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
    public static DateOnly Today => DateOnly.FromDateTime(DateTime.Now);
    public static Day Empty(DateOnly date) => new(Key(date), [], Now()) { FileID = Guid.NewGuid().ToString("D").ToUpperInvariant() };
    public static bool TryDate(string key, out DateOnly date) =>
        DateOnly.TryParseExact(key, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out date);
    public static Day Decode(byte[] bytes, DateOnly date)
    {
        var data = bytes.AsSpan();
        if (data.StartsWith(System.Text.Encoding.UTF8.Preamble)) data = data[3..];
        var day = JsonSerializer.Deserialize<Day>(data, Json) ?? throw new JsonException();
        day.Check(date);
        // Swift accepts missing row IDs. Mark generated IDs so a later edit cannot
        // accidentally present those rows as stable cross-day references.
        using var doc = JsonDocument.Parse(bytes.AsMemory(bytes.Length - data.Length));
        int i = 0;
        foreach (var item in doc.RootElement.GetProperty("items").EnumerateArray())
        {
            if (!item.TryGetProperty("id", out _))
                day.Items[i] = day.Items[i] with { InferredIdentity = true };
            i++;
        }
        return day;
    }

    public ItemRef? Identity(Entry item)
    {
        if (FileID == null || item.InferredIdentity || Flag(Other,"rebuiltIdentities") ||
            Flag(Other,"inferredIdentity") || Flag(item.Other,"rebuiltIdentities")) return null;
        return new(DateKey, FileID, item.Id);
    }

    static bool Flag(Dictionary<string, JsonElement>? fields, string key) =>
        fields != null && fields.TryGetValue(key, out var v) && v.ValueKind is not (JsonValueKind.False or JsonValueKind.Null)
        && !(v.ValueKind == JsonValueKind.Array && v.GetArrayLength() == 0);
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
        if (DateKey != Key(date) || !Timestamp(UpdatedAt) || Items == null ||
            (FileID != null && !Guid.TryParseExact(FileID, "D", out _)))
            throw new JsonException("日文件格式或日期不符");
        var ids = new HashSet<Guid>();
        foreach (var e in Items)
            if (e == null || e.Text == null || !Guid.TryParseExact(e.Id, "D", out var id) || !ids.Add(id) ||
                e.Depth < 0 || e.Depth > 1024 || !Enum.IsDefined(e.Kind) ||
                !Timestamp(e.CreatedAt) || !Timestamp(e.UpdatedAt) ||
                (e.Origin is { } link && (link.Source?.Valid != true || link.Root?.Valid != true)))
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
