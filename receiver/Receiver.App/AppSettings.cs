using System.IO;
using System.Text.Json;
using Microsoft.Win32;

namespace Receiver.App;

/// <summary>Stored in receiver.json beside the program, so the whole thing can be moved as one folder.</summary>
public sealed class AppSettings
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web) { WriteIndented = true };
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string RunName = "PC Upload Receiver";

    public string MainFolder { get; set; } = "";
    public int Port { get; set; } = 47800;
    public string PcName { get; set; } = "";

    private static string FilePath => Path.Combine(AppContext.BaseDirectory, "receiver.json");

    /// <summary>Which iPhones have been allowed.</summary>
    public static string AllowedPath => Path.Combine(AppContext.BaseDirectory, "allowed-iphones.json");

    public static AppSettings Load()
    {
        AppSettings s;
        try { s = JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(FilePath), Json) ?? new(); }
        catch (FileNotFoundException) { s = new(); }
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
