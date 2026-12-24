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
