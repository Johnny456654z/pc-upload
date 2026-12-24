using System.Globalization;
using System.Text;

namespace Receiver.Core;

/// <summary>Keeps every name the phone sends inside the main folder and valid on Windows.</summary>
public static class PathRules
{
    public const string WorkFolder = ".pcupload";
    private const string Forbidden = "<>:\"/\\|?*";
    private static readonly HashSet<string> Reserved = new(
        new[] { "CON", "PRN", "AUX", "NUL" }
            .Concat(Enumerable.Range(1, 9).SelectMany(i => new[] { $"COM{i}", $"LPT{i}" })),
        StringComparer.OrdinalIgnoreCase);

    public static string CleanName(string name)
    {
        var sb = new StringBuilder();
        foreach (var c in name.Normalize(NormalizationForm.FormC))
            sb.Append(c < 32 || Forbidden.Contains(c) ? '_' : c);
        var clean = sb.ToString().Trim().TrimEnd('.', ' ');
        if (clean.Length == 0) clean = "file";
        if (Reserved.Contains(clean.Split('.')[0].Trim())) clean = "_" + clean;
        if (clean.Length > 150)
        {
            var ext = Path.GetExtension(clean);
            if (ext.Length > 12) ext = "";
            clean = clean[..(150 - ext.Length)].TrimEnd('.', ' ') + ext;
        }
        return clean;
    }

    /// <summary>IMG_1234.HEIC with the caption "At the beach" becomes "IMG_1234 (At the beach).HEIC".</summary>
    public static string WithCaption(string cleanName, string? caption)
    {
        const int longest = 80; // The whole caption is always in the details file.
        var ext = Path.GetExtension(cleanName);
        var stem = Path.GetFileNameWithoutExtension(cleanName);
        var room = Math.Min(longest, 150 - stem.Length - ext.Length - 3);
        var text = CaptionForName(caption ?? "");
        if (text.Length == 0 || room < 8) return cleanName;
        if (text.Length > room)
        {
            // Cuts between whole characters, never through the middle of an emoji.
            var kept = new StringBuilder();
            var parts = StringInfo.GetTextElementEnumerator(text);
            while (parts.MoveNext() && kept.Length + parts.GetTextElement().Length < room) kept.Append(parts.GetTextElement());
            text = kept.ToString().TrimEnd() + "\u2026";
        }
        return $"{stem} ({text}){ext}";
    }

    private static string CaptionForName(string caption)
    {
        var o = new StringBuilder();
        foreach (var c in caption.Normalize(NormalizationForm.FormC))
        {
            if (c is '/' or '\\' or '|') o.Append('-');
            else if (c == '"') o.Append('\'');
            else if (char.IsWhiteSpace(c) || c < 32 || Forbidden.Contains(c)) o.Append(' ');
            // Invisible direction marks can make a file name read as something it isn't. Joiners are part of emoji.
            else if (char.GetUnicodeCategory(c) is UnicodeCategory.Control or UnicodeCategory.Format && c != '\u200D') continue;
            else o.Append(c);
        }
        return string.Join(' ', o.ToString().Split(' ', StringSplitOptions.RemoveEmptyEntries));
    }

    /// <summary>True for "name", and for "name (2)" and so on.</summary>
    public static bool IsNumbered(string file, string name)
    {
        if (file.Equals(name, StringComparison.OrdinalIgnoreCase)) return true;
        string stem = Path.GetFileNameWithoutExtension(file), want = Path.GetFileNameWithoutExtension(name) + " (";
        return stem.StartsWith(want, StringComparison.OrdinalIgnoreCase) && stem.EndsWith(')')
            && stem[want.Length..^1] is { Length: > 0 and < 7 } n && n.All(char.IsAsciiDigit);
    }

    public static bool IsSafeSegment(string s) =>
        s.Length > 0 && s != "." && s != ".."
        && !s.StartsWith('.')
        && !s.EndsWith('.') && !s.EndsWith(' ')
        && !s.Any(c => c < 32 || Forbidden.Contains(c))
        && !Reserved.Contains(s.Split('.')[0].Trim());

    /// <summary>Turns "Vacation/Italy" into a full path, or throws if it tries to leave the main folder.</summary>
    public static string Resolve(string root, string relative)
    {
        var fullRoot = Path.GetFullPath(root);
        if (string.IsNullOrEmpty(relative)) return fullRoot;
        var parts = relative.Split('/');
        if (!parts.All(IsSafeSegment)) throw new ReceiverException(400, "That folder name isn't allowed.");
        return Path.Combine(new[] { fullRoot }.Concat(parts).ToArray());
    }

    public static string Numbered(string name, int n)
    {
        if (n <= 1) return name;
        return $"{Path.GetFileNameWithoutExtension(name)} ({n}){Path.GetExtension(name)}";
    }
}

public sealed class ReceiverException(int status, string message, long? offset = null) : Exception(message)
{
    public int Status { get; } = status;
    public long? Offset { get; } = offset;
}
