using System.IO;
using System.Text.Json;
using Microsoft.Win32;

namespace Receiver.App;

/// <summary>Kept in this person's own app data folder, so the program is one file that can sit anywhere.</summary>
public sealed class AppSettings
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web) { WriteIndented = true };
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string RunName = "PC Upload Receiver";

    public string MainFolder { get; set; } = "";
    public int Port { get; set; } = 47800;
    public string PcName { get; set; } = "";

    private static readonly string FilePath = DataFile("receiver.json");

    /// <summary>Which iPhones have been allowed.</summary>
    public static readonly string AllowedPath = DataFile("allowed-iphones.json");

    private static string DataFile(string name)
    {
        var folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PC Upload Receiver");
        Directory.CreateDirectory(folder);
        var file = Path.Combine(folder, name);
        // Earlier versions kept these beside the program.
        var old = Path.Combine(AppContext.BaseDirectory, name);
        try { if (!File.Exists(file) && File.Exists(old)) File.Move(old, file); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        return file;
    }

    public static AppSettings Load()
    {
        AppSettings s;
        try { s = JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(FilePath), Json) ?? new(); }
        catch (Exception e) when (e is FileNotFoundException or JsonException) { s = new(); }
        if (string.IsNullOrWhiteSpace(s.PcName)) s.PcName = Environment.MachineName;
        return s;
    }

    public void Save() => File.WriteAllText(FilePath, JsonSerializer.Serialize(this, Json));

    public static bool StartsWithWindows
    {
        get
        {
            using var k = Registry.CurrentUser.OpenSubKey(RunKey);
            return k?.GetValue(RunName) is string;
        }
        set
        {
            using var k = Registry.CurrentUser.CreateSubKey(RunKey);
            if (value) k.SetValue(RunName, $"\"{Environment.ProcessPath}\" --hidden");
            else k.DeleteValue(RunName, throwOnMissingValue: false);
        }
    }
}
