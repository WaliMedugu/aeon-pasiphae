using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Pasiphae.Pc;

/// <summary>
/// What this computer remembers, in %APPDATA%\Pasiphae: which account it's linked
/// to, and its own key. The private key is encrypted for this Windows user
/// (DPAPI) and never leaves the machine; the relay only ever sees the public half.
/// </summary>
sealed class Store
{
    public const string DefaultRelay = "https://pasiphae-relay.pasiphae-relay.workers.dev";

    static readonly string Dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Pasiphae");
    static readonly string ConfigPath = Path.Combine(Dir, "config.json");
    static readonly string KeyPath = Path.Combine(Dir, "device.key");
    static readonly string AuditPath = Path.Combine(Dir, "activity.jsonl");

    public string Relay { get; set; } = DefaultRelay;
    public string? UserId { get; set; }
    public string? DeviceId { get; set; }
    public string? Email { get; set; }
    public bool Paused { get; set; }

    public bool Linked => UserId != null && DeviceId != null;

    public static Store Load()
    {
        Directory.CreateDirectory(Dir);
        try
        {
            if (File.Exists(ConfigPath)) return JsonSerializer.Deserialize<Store>(File.ReadAllText(ConfigPath)) ?? new Store();
        }
        catch { /* a damaged file just means linking again */ }
        return new Store();
    }

    public void Save()
    {
        var tmp = ConfigPath + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true }));
        File.Move(tmp, ConfigPath, true);
    }

    public void Unlink()
    {
        UserId = null;
        DeviceId = null;
        Save();
    }

    // ── this computer's key ─────────────────────────────────────────────────

    ECDsa? _key;

    ECDsa Key()
    {
        if (_key != null) return _key;
        var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        if (File.Exists(KeyPath))
        {
            try
            {
                key.ImportPkcs8PrivateKey(ProtectedData.Unprotect(File.ReadAllBytes(KeyPath), null, DataProtectionScope.CurrentUser), out _);
                return _key = key;
            }
            catch { key = ECDsa.Create(ECCurve.NamedCurves.nistP256); } // unreadable: make a new one (needs re-linking)
        }
        File.WriteAllBytes(KeyPath, ProtectedData.Protect(key.ExportPkcs8PrivateKey(), null, DataProtectionScope.CurrentUser));
        return _key = key;
    }

    /// <summary>
    /// A short-lived pass for the Pasiphae window to talk to the assistant as this
    /// linked computer: "pcd.user.computer.time.signature", good for two minutes.
    /// </summary>
    public string DeviceToken()
    {
        var ts = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        var message = $"{UserId}.{DeviceId}.{ts}";
        return $"pcd.{message}.{Sign(message)}";
    }

    public string PublicKey() => Convert.ToBase64String(Key().ExportSubjectPublicKeyInfo());

    /// <summary>Proves to the relay that this is the linked computer: signs its one-time challenge.</summary>
    public string Sign(string nonce) =>
        Convert.ToBase64String(Key().SignData(Encoding.UTF8.GetBytes(nonce), HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence));

    // ── activity log ────────────────────────────────────────────────────────

    static readonly object LogLock = new();

    /// <summary>One line per thing Pasiphae did here, so you can always check.</summary>
    public static void Audit(string op, string app, bool ok, string? detail = null)
    {
        try
        {
            lock (LogLock)
            {
                if (File.Exists(AuditPath) && new FileInfo(AuditPath).Length > 2_000_000) File.Move(AuditPath, AuditPath + ".old", true);
                // Same shape as the phone's log, so the Activity screen reads both.
                var line = new System.Text.Json.Nodes.JsonObject
                {
                    ["t"] = DateTimeOffset.Now.ToUnixTimeMilliseconds(), ["src"] = "relay", ["op"] = op, ["app"] = app, ["label"] = app, ["ok"] = ok,
                };
                if (!string.IsNullOrEmpty(detail)) line[ok ? "detail" : "error"] = detail;
                File.AppendAllText(AuditPath, line.ToJsonString() + "\n");
            }
        }
        catch { }
    }

    public static string AuditFile => AuditPath;

    /// <summary>The newest lines first, as the Activity screen wants them.</summary>
    public static List<string> RecentAudit(int limit)
    {
        try
        {
            lock (LogLock)
            {
                if (!File.Exists(AuditPath)) return [];
                var lines = File.ReadAllLines(AuditPath);
                return lines.Where(l => l.StartsWith('{')).Reverse().Take(Math.Clamp(limit, 1, 1000)).ToList();
            }
        }
        catch { return []; }
    }

    public static void ClearAudit()
    {
        try { lock (LogLock) File.WriteAllText(AuditPath, ""); } catch { }
    }
}
