using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using Microsoft.Win32;

namespace Receiver.App;

/// <summary>
/// Windows can block the iPhone without ever saying so. This notices, and lets this program in
/// after the person agrees in Windows' own question.
/// </summary>
public static class Firewall
{
    public const string Argument = "--allow-in-firewall";
    private const string RuleName = "PC Upload Receiver";
    private const string Policy = @"SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy";

    /// <summary>True when Windows' firewall is on and nothing lets this program in on a home network.</summary>
    public static bool IsBlocking(int port)
    {
        try
        {
            using var home = Registry.LocalMachine.OpenSubKey(Policy + @"\StandardProfile");
            if (home?.GetValue("EnableFirewall") is 0) return false;
            using var key = Registry.LocalMachine.OpenSubKey(Policy + @"\FirewallRules");
            if (key is null) return false;
            return Blocks(key.GetValueNames().Select(n => key.GetValue(n) as string ?? ""), Environment.ProcessPath!, port);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Security.SecurityException) { return false; }
    }

    public static bool Blocks(IEnumerable<string> all, string program, int port)
    {
        var rules = all.Where(r => Has(r, "Active=TRUE") && Has(r, "Dir=In") && Has(r, $"App={program}")
            && (Has(r, "Profile=Private") || !r.Contains("|Profile="))).ToList();
        return rules.Any(r => Has(r, "Action=Block"))
            || !rules.Any(r => (Has(r, "Protocol=6") || !r.Contains("|Protocol=")) && (Has(r, $"LPort={port}") || !r.Contains("|LPort=")));
    }

    private static bool Has(string rule, string part) => rule.Contains($"|{part}|", StringComparison.OrdinalIgnoreCase);

    /// <summary>Starts this program once more as administrator, only to add the two rules.</summary>
    public static async Task AskWindowsAsync(int port)
    {
        try
        {
            using var p = Process.Start(new ProcessStartInfo(Environment.ProcessPath!, $"{Argument} {port}") { UseShellExecute = true, Verb = "runas" });
            if (p is not null) await p.WaitForExitAsync();
        }
        catch (Win32Exception) { /* They answered No. The button stays. */ }
    }

    /// <summary>Only this program, only on networks marked private, and only from devices on the same network.</summary>
    public static int Allow(int port)
    {
        var program = $"program={Environment.ProcessPath}";
        // An old rule that blocks this program would win over a new one.
        Netsh("delete", "rule", "name=all", "dir=in", program);
        var ok = true;
        foreach (var (protocol, on) in new[] { ("TCP", port), ("UDP", 5353) })
            ok &= Netsh("add", "rule", $"name={RuleName}", "dir=in", "action=allow", program, $"protocol={protocol}",
                        $"localport={on}", "profile=private", "remoteip=localsubnet") == 0;
        return ok ? 0 : 1;
    }

    private static int Netsh(params string[] words)
    {
        var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "netsh.exe")) { CreateNoWindow = true, UseShellExecute = false };
        foreach (var word in words.Prepend("firewall").Prepend("advfirewall")) start.ArgumentList.Add(word);
        using var p = Process.Start(start)!;
        p.WaitForExit();
        return p.ExitCode;
    }
}
