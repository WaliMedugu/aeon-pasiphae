using System.Net.WebSockets;
using System.Text;
using System.Text.Json.Nodes;

namespace Pasiphae.Pc;

/// <summary>
/// Voice input on the PC. The engine records (through <see cref="Mic"/>, which
/// works on any microphone), evens the level out, and streams it to Pasiphae's
/// speech recogniser; the window just asks "what has it heard so far?".
///
/// The level matters: a PC microphone often hears a voice 30–40 dB quieter
/// than a phone at your mouth, and the recogniser then guesses. Quiet speech is
/// raised to a steady level (up to 60x), easing off fast when it gets loud.
/// </summary>
sealed class Listener(Store store)
{
    readonly object _lock = new();
    Mic? _mic;
    ClientWebSocket? _ws;
    CancellationTokenSource? _cts;
    readonly List<JsonObject> _events = [];
    double _level, _peak = 0.01;
    bool _active, _finished;
    readonly SemaphoreSlim _sendLock = new(1, 1);

    public async Task<string?> Start()
    {
        Stop(quiet: true);
        if (!store.Linked) return "Link this computer first.";
        var cts = new CancellationTokenSource();
        var ws = new ClientWebSocket();
        ws.Options.SetRequestHeader("Authorization", $"Bearer {store.DeviceToken()}");
        try
        {
            var url = store.Relay.Replace("https://", "wss://").Replace("http://", "ws://") + "/voice";
            await ws.ConnectAsync(new Uri(url), new CancellationTokenSource(6000).Token);
        }
        catch
        {
            ws.Dispose();
            return "Couldn't reach Pasiphae's voice service. Check your internet.";
        }
        var mic = new Mic(OnFrame);
        lock (_lock)
        {
            _events.Clear();
            (_ws, _cts, _mic, _active, _finished, _level, _peak) = (ws, cts, mic, true, false, 0, 0.01);
        }
        var err = mic.Start();
        if (err != null) { Stop(quiet: true); return err; }
        _ = Task.Run(() => Receive(ws, cts.Token));
        return null;
    }

    void OnFrame(byte[] frame)
    {
        var ws = _ws;
        if (ws == null || !_active) return;
        int n = frame.Length / 2;
        double sum = 0;
        var x = new double[n];
        for (int i = 0; i < n; i++) { x[i] = BitConverter.ToInt16(frame, i * 2) / 32768.0; sum += x[i] * x[i]; }
        double rms = Math.Sqrt(sum / Math.Max(1, n));
        // Gain follows your voice: rises fast to meet it, settles slowly after.
        _peak = rms > _peak ? _peak * 0.4 + rms * 0.6 : _peak * 0.985 + rms * 0.015;
        double gain = Math.Clamp(0.12 / Math.Max(_peak, 0.0018), 1, 60);
        var outBytes = new byte[frame.Length];
        for (int i = 0; i < n; i++)
        {
            int v = (int)Math.Round(x[i] * gain * 32767);
            BitConverter.TryWriteBytes(outBytes.AsSpan(i * 2), (short)Math.Clamp(v, short.MinValue, short.MaxValue));
        }
        _level = Math.Clamp(rms * gain * 4, 0, 1);
        _ = Send(ws, outBytes, WebSocketMessageType.Binary);
    }

    async Task Send(ClientWebSocket ws, byte[] data, WebSocketMessageType type)
    {
        await _sendLock.WaitAsync();
        try { if (ws.State == WebSocketState.Open) await ws.SendAsync(data, type, true, CancellationToken.None); }
        catch { }
        finally { _sendLock.Release(); }
    }

    async Task Receive(ClientWebSocket ws, CancellationToken ct)
    {
        var buf = new byte[16 * 1024];
        try
        {
            while (ws.State == WebSocketState.Open && !ct.IsCancellationRequested)
            {
                using var ms = new MemoryStream();
                WebSocketReceiveResult r;
                do
                {
                    r = await ws.ReceiveAsync(buf, ct);
                    if (r.MessageType == WebSocketMessageType.Close) { Finish(); return; }
                    ms.Write(buf, 0, r.Count);
                } while (!r.EndOfMessage);
                if (JsonNode.Parse(Encoding.UTF8.GetString(ms.ToArray())) is not JsonObject j || j["type"]?.ToString() != "TurnInfo") continue;
                var text = j["transcript"]?.ToString()?.Trim() ?? "";
                bool end = j["event"]?.ToString() == "EndOfTurn";
                lock (_lock) _events.Add(new JsonObject { ["text"] = text, ["done"] = end });
                if (end) { Finish(); return; }
            }
        }
        catch { }
        Finish();
    }

    void Finish()
    {
        lock (_lock)
        {
            if (_finished) return;
            _finished = true;
        }
        Stop(quiet: true);
    }

    /// <summary>What's been heard since the last poll, how loud it is, and whether it's still listening.</summary>
    public JsonObject Poll()
    {
        lock (_lock)
        {
            var events = new JsonArray([.. _events.Select(e => (JsonNode)e.DeepClone())]);
            _events.Clear();
            return new JsonObject { ["events"] = events, ["level"] = _level, ["active"] = _active || events.Count > 0 };
        }
    }

    /// <summary>"I'm done talking": the recogniser wraps up and sends the final words.</summary>
    public void EndTurn()
    {
        var ws = _ws;
        _mic?.Dispose();
        _mic = null;
        if (ws != null) _ = Send(ws, Encoding.UTF8.GetBytes("{\"type\":\"ForceEndTurn\"}"), WebSocketMessageType.Text);
        _ = Task.Delay(1800).ContinueWith(_ => Finish());
    }

    public void Stop(bool quiet = false)
    {
        Mic? mic;
        ClientWebSocket? ws;
        lock (_lock)
        {
            (mic, ws) = (_mic, _ws);
            (_mic, _ws, _active) = (null, null, false);
            _cts?.Cancel();
            _cts = null;
            if (!quiet) _events.Clear();
        }
        mic?.Dispose();
        if (ws != null)
        {
            _ = Task.Run(async () =>
            {
                try
                {
                    await Send(ws, Encoding.UTF8.GetBytes("{\"type\":\"CloseStream\"}"), WebSocketMessageType.Text);
                    await ws.CloseAsync(WebSocketCloseStatus.NormalClosure, "done", new CancellationTokenSource(2000).Token);
                }
                catch { }
                ws.Dispose();
            });
        }
    }
}
