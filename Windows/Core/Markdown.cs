using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace LocalNote.Core;

public static class Markdown
{
    public static string Encode(IEnumerable<Entry> rows) => string.Join("\n", rows.Select(EncodeRow));

    // The caller obtains overwrite consent in the save dialog. Never open an existing
    // target for writing or let an alternate data stream bypass the .md restriction.
    public static void WriteFile(string path, IEnumerable<Entry> rows)
    {
        if (!Path.IsPathFullyQualified(path) ||
            !Path.GetExtension(path).Equals(".md", StringComparison.OrdinalIgnoreCase) ||
            Path.GetFileName(path).IndexOfAny(Path.GetInvalidFileNameChars()) >= 0)
            throw new ArgumentException("请选择 .md 文件", nameof(path));

        bool replace = File.Exists(path);
        byte[] bytes = new UTF8Encoding(false, true).GetBytes(Encode(rows));
        string temp = Path.Combine(Path.GetDirectoryName(path)!, $".localnote-{Guid.NewGuid():N}.tmp");
        var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None);
        try
        {
            using (stream)
            {
                stream.Write(bytes);
                stream.Flush(flushToDisk: true);
            }
            File.Move(temp, path, overwrite: replace);
        }
        finally
        {
            try { File.Delete(temp); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }

    static string EncodeRow(Entry item)
    {
        string marker = item.Kind switch
        {
            Kind.Checkbox => item.Checked ? "- [x] " : "- [ ] ",
            Kind.Numbered => "1. ",
            Kind.Bullet => "- ",
            _ => ""
        };
        var body = new StringBuilder();
        if (item.Kind == Kind.Text && Regex.IsMatch(item.Text, @"^(?:-|\d+\.)(?: |$)")) body.Append('\\');
        foreach (char c in item.Text)
        {
            if ("\\*~\u0060$[]<>{}|^".Contains(c)) body.Append('\\');
            body.Append(c);
        }
        string line = item.Struck && body.Length > 0 ? $"~~{body}~~" : body.ToString();
        return new string('\t', item.Depth) + marker + line;
    }

    public static string TrimParagraph(string input)
    {
        var one = input.TrimEnd('\r', '\n', '\u2028', '\u2029');
        return one.Length > 0 && one.IndexOfAny(['\r','\n','\u2028','\u2029']) < 0 ? one : input;
    }

    // Plain paragraphs, including internal line breaks and spaces, remain verbatim.
    // Interpret only unambiguous list fragments as outline rows.
    public static Entry[]? ParseList(string text)
    {
        var lines = text.ReplaceLineEndings("\n").TrimEnd('\n').Split('\n');
        if (!lines.Any(s => Regex.IsMatch(s, @"^\t*(?:- \[[ xX]\](?: |$)|(?:-|\d+\.)(?: |$))"))) return null;
        var result = new List<Entry>();
        foreach (var line in lines)
        {
            var body = line.TrimStart('\t');
            int depth = Math.Min(line.Length - body.Length, 12);
            Kind kind = Kind.Text;
            bool check = false;
            var m = Regex.Match(body, @"^(?:- \[([ xX])\]|(\d+\.)|(-))(?: |$)");
            if (m.Success)
            {
                kind = m.Groups[1].Success ? Kind.Checkbox : m.Groups[2].Success ? Kind.Numbered : Kind.Bullet;
                check = kind == Kind.Checkbox && m.Groups[1].Value != " ";
                body = body[m.Length..];
            }
            bool strike = body.Length >= 4 && body.StartsWith("~~") && body.EndsWith("~~");
            if (strike) body = body[2..^2];
            body = Regex.Replace(body, @"\\([\\*~\x60$\[\]<>{}|^0-9-])", "$1");
            result.Add(new Entry { Kind = kind, Depth = depth, Text = body,
                Checked = check, ManualStrikethrough = strike && !check });
        }
        return result.ToArray();
    }
}
