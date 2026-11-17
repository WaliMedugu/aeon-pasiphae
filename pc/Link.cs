using System.Net.Http.Json;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json.Nodes;

namespace Pasiphae.Pc;

/// <summary>
/// The connection to the relay. This computer dials out (no open ports), proves
/// itself by signing the relay's one-time challenge with its own key, then waits
/// for tool calls. Same protocol as the phone:
///   relay → pc  {type:"challenge", nonce}      pc → relay  {type:"auth", sig}
///   relay → pc  {type:"ready"}
///   relay → pc  {type:"call", id, tool, args}  pc → relay  {type:"result", id, body}
/// </summary>
sealed class Link(Store store, Actor actor, Action<Link.State> onState)
{
    public enum State { Unlinked, Connecting, Online, Offline }

    public State Current { get; private set; } = State.Unlinked;
    CancellationTokenSource? _cts;
    static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(20) };

    void Set(State s)
    {
        Current = s;
        onState(s);
    }

    public void Start()
    {
        Stop();
        if (!store.Linked) { Set(State.Unlinked); return; }
        _cts = new CancellationTokenSource();
        _ = Task.Run(() => Loop(_cts.Token));
    }

    public void Stop()
    {
        _cts?.Cancel();
        _cts = null;
    }

    async Task Loop(CancellationToken ct)
    {
        int attempt = 0;
        while (!ct.IsCancellationRequested)
        {
            Set(State.Connecting);
            bool wasOnline = false;
            try
            {
                using var ws = new ClientWebSocket();
                ws.Options.KeepAliveInterval = TimeSpan.FromSeconds(25);
                var url = new Uri($"{store.Relay.Replace("https://", "wss://").Replace("http://", "ws://")}/phone?uid={Uri.EscapeDataString(store.UserId!)}&device={store.DeviceId}");
                await ws.ConnectAsync(url, ct);
                var sendLock = new SemaphoreSlim(1, 1);
                async Task Send(JsonObject msg)
                {
                    var bytes = Encoding.UTF8.GetBytes(msg.ToJsonString());
                    await sendLock.WaitAsync(ct);
                    try { await ws.SendAsync(bytes, WebSocketMessageType.Text, true, ct); } finally { sendLock.Release(); }
                }

                while (ws.State == WebSocketState.Open)
                {
                    var text = await Receive(ws, ct);
                    if (text == null) break;
                    if (JsonNode.Parse(text) is not JsonObject msg) continue;
                    switch (msg["type"]?.ToString())
                    {
                        case "challenge":
                            await Send(new JsonObject { ["type"] = "auth", ["sig"] = store.Sign(msg["nonce"]!.ToString()) });
                            break;
                        case "ready":
                            attempt = 0;
                            wasOnline = true;
                            _send = Send;
                            Set(State.Online);
                            break;
                        case "ask_result":
                            if (_asks.TryRemove(msg["id"]?.ToString() ?? "", out var waiting))
                                waiting.TrySetResult(msg["unreachable"]?.GetValue<bool>() == true ? null : msg["approved"]?.GetValue<bool>() == true);
                            break;
                        case "call":
                            // Don't block the socket while working; Actor takes calls one at a time.
                            _ = Task.Run(async () =>
                            {
                                var body = await actor.Handle(msg["tool"]?.ToString() ?? "", msg["args"] as JsonObject ?? []);
                                try { await Send(new JsonObject { ["type"] = "result", ["id"] = msg["id"]?.ToString(), ["body"] = body }); } catch { }
                            }, ct);
                            break;
                    }
                }
                // 4001: the relay doesn't know this key. 4002: unlinked from the phone.
                if (ws.CloseStatus is (WebSocketCloseStatus)4001 or (WebSocketCloseStatus)4002)
                {
                    store.Unlink();
                    Set(State.Unlinked);
                    return;
                }
            }
            catch (OperationCanceledException) { return; }
            catch (WebSocketException e) when (e.Message.Contains("403"))
            {
                store.Unlink();
                Set(State.Unlinked);
                return;
            }
            catch { /* network down, relay restarting: try again */ }

            _send = null;
            foreach (var w in _asks.Values) w.TrySetResult(null); // the line dropped: ask here instead
            _asks.Clear();
            if (ct.IsCancellationRequested) return;
            Set(State.Offline);
            attempt = wasOnline ? 0 : attempt + 1;
            try { await Task.Delay(TimeSpan.FromSeconds(Math.Min(60, 2 << Math.Min(attempt, 5))), ct); } catch { return; }
        }
    }

    // ── asking you on your phone ────────────────────────────────────────────

    Func<JsonObject, Task>? _send;
    readonly System.Collections.Concurrent.ConcurrentDictionary<string, TaskCompletionSource<bool?>> _asks = new();

    /// <summary>
    /// Puts a yes/no question on your phone and waits for the answer.
    /// True/false is your answer; null means the phone couldn't be reached
    /// (so the question should be asked on this computer's screen instead).
    /// No answer within <paramref name="seconds"/> counts as no.
    /// </summary>
    public bool? AskPhone(string title, string detail, int seconds = 90)
    {
        var send = _send;
        if (send == null) return null;
        var id = Guid.NewGuid().ToString("N");
        var answer = new TaskCompletionSource<bool?>(TaskCreationOptions.RunContinuationsAsynchronously);
        _asks[id] = answer;
        try
        {
            send(new JsonObject { ["type"] = "ask", ["id"] = id, ["title"] = title, ["detail"] = detail }).Wait(5000);
            return answer.Task.Wait(TimeSpan.FromSeconds(seconds)) ? answer.Task.Result : false;
        }
        catch { return null; }
        finally { _asks.TryRemove(id, out _); }
    }

    static async Task<string?> Receive(ClientWebSocket ws, CancellationToken ct)
    {
        var buffer = new byte[16 * 1024];
        using var ms = new MemoryStream();
        while (true)
        {
            var r = await ws.ReceiveAsync(buffer, ct);
            if (r.MessageType == WebSocketMessageType.Close) return null;
            ms.Write(buffer, 0, r.Count);
            if (r.EndOfMessage) return Encoding.UTF8.GetString(ms.ToArray());
            if (ms.Length > 4_000_000) return null;
        }
    }

    // ── linking: the phone approves a matching number ───────────────────────

    public sealed record LinkStart(string Id, string UserId, string Code, bool PhoneOnline);

    public async Task<LinkStart> BeginLink(string email)
    {
        var res = await Http.PostAsJsonAsync($"{store.Relay}/pc/link", new { email, name = Environment.MachineName, public_key = store.PublicKey() });
        var body = await res.Content.ReadFromJsonAsync<JsonObject>() ?? [];
        if (!res.IsSuccessStatusCode) throw new InvalidOperationException(body["error"]?.ToString() ?? $"The server said {(int)res.StatusCode}.");
        return new LinkStart(body["link"]!.ToString(), body["user"]!.ToString(), body["code"]!.ToString(), body["online"]?.GetValue<bool>() ?? false);
    }

    /// <summary>"pending", "denied", "expired", or "linked" (and then this computer is saved as linked).</summary>
    public async Task<string> PollLink(LinkStart start, string email)
    {
        var body = await Http.GetFromJsonAsync<JsonObject>($"{store.Relay}/pc/link/status?u={Uri.EscapeDataString(start.UserId)}&id={start.Id}") ?? [];
        var state = body["state"]?.ToString() ?? "expired";
        if (state == "linked")
        {
            store.UserId = start.UserId;
            store.DeviceId = body["device"]!.ToString();
            store.Email = email;
            store.Save();
            Start();
        }
        return state;
    }
}
