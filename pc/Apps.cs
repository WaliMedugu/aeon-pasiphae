using System.Diagnostics;
using System.Text.Json;

namespace Pasiphae.Pc;

/// <summary>
/// The Start menu's own list of apps (classic and Store apps alike). Pasiphae
/// can only start what's on this list, by name: it never runs a command line.
/// </summary>
static class Apps
{
    static List<(string Name, string Id)> _apps = [];
    static long _loadedAt;
    static readonly object Lock = new();

    /// <summary>Names that would start something off-limits, whatever it's called on this PC.</summary>
    static readonly string[] Refused =
    [
        "registry", "windows security", "group policy",
        "1password", "bitwarden", "keepass", "lastpass", "dashlane", "nordpass", "proton pass", "enpass", "roboform", "authy", "pasiphae",
    ];

    static List<(string Name, string Id)> All()
    {
        lock (Lock)
        {
            if (_apps.Count > 0 && Environment.TickCount64 - _loadedAt < 10 * 60_000) return _apps;
            // Windows keeps this list; PowerShell is the supported way to read it.
            // This is Pasiphae's own fixed command, never anything the model wrote.
            var psi = new ProcessStartInfo("powershell.exe", "-NoProfile -NonInteractive -Command \"Get-StartApps | ConvertTo-Json -Compress\"")
            {
                RedirectStandardOutput = true, UseShellExecute = false, CreateNoWindow = true,
            };
            using var p = Process.Start(psi)!;
            var json = p.StandardOutput.ReadToEnd();
            p.WaitForExit(15_000);
            var list = new List<(string, string)>();
            using var doc = JsonDocument.Parse(string.IsNullOrWhiteSpace(json) ? "[]" : json);
            var root = doc.RootElement;
            foreach (var e in root.ValueKind == JsonValueKind.Array ? root.EnumerateArray().ToArray() : [root])
            {
                var name = e.GetProperty("Name").GetString() ?? "";
                var id = e.GetProperty("AppID").GetString() ?? "";
                if (name.Length > 0 && id.Length > 0) list.Add((name, id));
            }
            _loadedAt = Environment.TickCount64;
            return _apps = list;
        }
    }

    static bool IsRefused(string name) =>
        Refused.Any(r => name.Equals(r, StringComparison.OrdinalIgnoreCase) || name.Contains(r, StringComparison.OrdinalIgnoreCase) && r.Length > 4);

    /// <summary>A guarded name isn't refused outright: it's allowed if you opened that door (your words, or a yes on this PC).</summary>
    static void Gate(string name)
    {
        if (IsRefused(name)) Safety.PermitByName(name);
    }

    public static string Search(string? query)
    {
        var q = (query ?? "").Trim();
        var hits = All().Where(a => (q.Length == 0 || a.Name.Contains(q, StringComparison.OrdinalIgnoreCase)))
            .Select(a => a.Name).Distinct().OrderBy(n => n).Take(60).ToList();
        return hits.Count == 0 ? $"No app on this computer matches \"{q}\"." : string.Join("\n", hits);
    }

    /// <summary>Starts an app by its Start-menu name. Returns the name it matched.</summary>
    public static string Open(string name)
    {
        name = name.Trim();
        Gate(name);
        var all = All();
        var hit = all.FirstOrDefault(a => a.Name.Equals(name, StringComparison.OrdinalIgnoreCase));
        if (hit.Id == null) hit = all.Where(a => a.Name.StartsWith(name, StringComparison.OrdinalIgnoreCase)).OrderBy(a => a.Name.Length).FirstOrDefault();
        if (hit.Id == null) hit = all.Where(a => a.Name.Contains(name, StringComparison.OrdinalIgnoreCase)).OrderBy(a => a.Name.Length).FirstOrDefault();
        if (hit.Id == null) throw new StepError("NOT_FOUND", $"No app called \"{name}\" on this computer. Use pc_apps to search.");
        Gate(hit.Name);
        // shell:AppsFolder starts exactly that Start-menu entry, classic or Store.
        var start = new ProcessStartInfo("explorer.exe") { UseShellExecute = false };
        start.ArgumentList.Add($"shell:AppsFolder\\{hit.Id}");
        Process.Start(start);
        return hit.Name;
    }
}
