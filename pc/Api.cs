using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Pasiphae.Pc;

/// <summary>
/// How the Pasiphae window (the Flutter app) talks to this engine: a tiny web
/// server on this computer only (127.0.0.1), on a random port, that answers only
/// callers who know a random key. Both are written to engine.json in your own
/// AppData folder, which other Windows users can't read.
/// The window asks the same questions the phone app asks its core: status,
/// pause, activity, link, unlink.
/// </summary>
sealed class Api : IDisposable
{
    readonly HttpListener _http = new();
    readonly string _key = Convert.ToHexString(RandomNumberGenerator.GetBytes(24));
    readonly Store _store;
    readonly Actor _actor;
    readonly Link _link;
    readonly Action _changed;
    readonly Action<string, string> _island;
    readonly Summoner _summoner;
    readonly Listener _listener;
    Link.LinkStart? _linking;
    string _linkEmail = "";

    public static string InfoPath => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Pasiphae", "engine.json");

    public Api(Store store, Actor actor, Link link, Action changed, Action<string, string> island, Summoner summoner)
    {
        (_store, _actor, _link, _changed, _island, _summoner) = (store, actor, link, changed, island, summoner);
        _listener = new Listener(store);
        int port = 0;
        for (int i = 0; i < 20; i++)
        {
            port = Random.Shared.Next(41000, 48000);
            try
            {
                _http.Prefixes.Clear();
                _http.Prefixes.Add($"http://127.0.0.1:{port}/");
                _http.Start();
                break;
            }
            catch (HttpListenerException) { port = 0; }
        }
        if (port == 0) return; // no window support this run; the tray still works
        File.WriteAllText(InfoPath, JsonSerializer.Serialize(new { port, key = _key, pid = Environment.ProcessId }));
        _ = Task.Run(Loop);
    }

    async Task Loop()
    {
        while (_http.IsListening)
        {
            HttpListenerContext ctx;
            try { ctx = await _http.GetContextAsync(); } catch { return; }
            _ = Task.Run(() => Serve(ctx));
        }
    }

    async Task Serve(HttpListenerContext ctx)
    {
        try
        {
            // Only our own window: right key, and never a web page (browsers send an Origin).
            if (ctx.Request.Headers["X-Pasiphae-Key"] != _key || ctx.Request.Headers["Origin"] != null || ctx.Request.HttpMethod != "POST")
            {
                ctx.Response.StatusCode = 403;
                ctx.Response.Close();
                return;
            }
            using var reader = new StreamReader(ctx.Request.InputStream, Encoding.UTF8);
            var call = JsonNode.Parse(await reader.ReadToEndAsync()) as JsonObject ?? [];
            JsonNode? result;
            try { result = await Call(call["method"]?.ToString() ?? "", call["args"] as JsonObject ?? []); }
            catch (Exception e) { result = new JsonObject { ["error"] = e.Message }; }
            var bytes = Encoding.UTF8.GetBytes(new JsonObject { ["result"] = result }.ToJsonString());
            ctx.Response.ContentType = "application/json";
            await ctx.Response.OutputStream.WriteAsync(bytes);
            ctx.Response.Close();
        }
        catch { try { ctx.Response.Abort(); } catch { } }
    }

    async Task<JsonNode?> Call(string method, JsonObject args)
    {
        switch (method)
        {
            case "status":
                return new JsonObject
                {
                    ["serviceOn"] = true,
                    ["acting"] = _actor.Busy,
                    ["paused"] = _store.Paused,
                    ["relayUrl"] = _store.Linked ? _store.Relay : null,
                    ["userId"] = _store.UserId,
                    ["email"] = _store.Email,
                    ["relayState"] = _link.Current switch { Link.State.Online => "ONLINE", Link.State.Connecting => "CONNECTING", Link.State.Offline => "OFFLINE", _ => "UNPAIRED" },
                    ["devLink"] = false,
                    ["devLinkEnabled"] = false,
                    ["notificationAccess"] = true,
                    ["batteryExempt"] = true,
                    ["notificationsAllowed"] = true,
                    ["notificationPermission"] = true,
                    ["assistantRole"] = true,
                    ["defaultTrust"] = "ask",
                    ["pendingApprovals"] = 0,
                    ["device"] = Environment.MachineName,
                    ["android"] = "",
                    ["platform"] = "windows",
                };
            case "setPaused":
                _store.Paused = args["paused"]?.GetValue<bool>() ?? false;
                if (_store.Paused) _actor.StopRequested = true;
                _store.Save();
                _changed();
                return null;
            case "unpair":
                _link.Stop();
                _store.Unlink();
                _changed();
                return null;
            case "audit":
                return new JsonArray([.. Store.RecentAudit(args["limit"]?.GetValue<int>() ?? 300).Select(l => (JsonNode)l)]);
            case "clearAudit":
                Store.ClearAudit();
                return null;
            case "linkStart":
                _linkEmail = args["email"]?.ToString()?.Trim() ?? "";
                _linking = await _link.BeginLink(_linkEmail);
                return new JsonObject { ["code"] = _linking.Code, ["online"] = _linking.PhoneOnline };
            case "linkPoll":
            {
                if (_linking == null) return "expired";
                var state = await _link.PollLink(_linking, _linkEmail);
                if (state != "pending") _linking = null;
                if (state == "linked") _changed();
                return state;
            }
            // Voice: the engine records and streams; the window polls for words.
            case "voiceStart":
                return await _listener.Start() is { } problem ? new JsonObject { ["error"] = problem } : new JsonObject { ["ok"] = true };
            case "voicePoll":
                return _listener.Poll();
            case "voiceEnd":
                _listener.EndTurn();
                return null;
            case "voiceCancel":
                _listener.Stop();
                return null;
            case "awaitSummon":
                // The hidden summon screen waits here until the hotkey wants it.
                return await _summoner.Next() is { } backdrop ? new JsonObject { ["backdrop"] = backdrop } : null;
            case "summonShow":
                _summoner.Show();
                Backdrop.Clear(); // the screen has the pictures in memory now: don't leave them on disk
                return null;
            case "island":
                // The summon screen put itself away: the island at the top carries its words.
                _island(args["text"]?.ToString() ?? "", args["state"]?.ToString() ?? "working");
                return null;
            case "deviceToken":
                return _store.Linked ? _store.DeviceToken() : null;
            case "offLimits":
                return new JsonArray([.. Safety.OffLimitsForPeople.Select(n => (JsonNode)n)]);
            // Lists the phone has and a PC doesn't (yet).
            case "apps" or "grants" or "approvals":
                return new JsonArray();
            case "memory" or "audioState":
                return new JsonObject();
            case "audioFocus":
                return false;
            default:
                return null; // phone-only settings: nothing to do here
        }
    }

    public void Dispose()
    {
        try { _http.Stop(); } catch { }
        try { File.Delete(InfoPath); } catch { }
    }
}
