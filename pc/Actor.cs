using System.Diagnostics;
using System.Text.Json.Nodes;

namespace Pasiphae.Pc;

/// <summary>
/// Carries out tool calls on this computer: observe, act, apps, status.
/// One call at a time (one pair of hands), every step through <see cref="Safety"/>.
/// </summary>
sealed class Actor(Store store, Tray ui) : IDisposable
{
    const int MaxSteps = 40;
    readonly ScreenReader _reader = new();
    readonly SemaphoreSlim _hands = new(1, 1);
    Snapshot? _last;

    /// <summary>Set by the stop hotkey: the running batch ends at its next step.</summary>
    public volatile bool StopRequested;

    /// <summary>A batch is running right now (for the window's "working" state).</summary>
    public volatile bool Busy;

    /// <summary>Runs one call and returns the body the relay expects: {ok, result} or {ok:false, error}.</summary>
    public async Task<JsonObject> Handle(string tool, JsonObject args)
    {
        var sw = Stopwatch.StartNew();
        await _hands.WaitAsync();
        try
        {
            if (store.Paused) throw new StepError("PAUSED", "The user paused Pasiphae on this computer. Ask them to resume it; don't retry.");
            if (Native.Locked()) throw new StepError("LOCKED", "The computer is locked. Ask them to unlock it, then try again.");
            var result = tool switch
            {
                "observe" => Observe(args),
                "act" => Act(args),
                "apps" => new JsonObject { ["text"] = Apps.Search(args["query"]?.ToString()) },
                "status" => Status(),
                _ => throw new StepError("BAD_ARGS", $"This computer doesn't have a \"{tool}\" tool."),
            };
            return new JsonObject { ["ok"] = true, ["result"] = result, ["ms"] = sw.ElapsedMilliseconds };
        }
        catch (StepError e)
        {
            return Fail(e.Code, e.Message);
        }
        catch (Exception e)
        {
            return Fail("ERROR", e.Message);
        }
        finally
        {
            _hands.Release();
        }
    }

    static JsonObject Fail(string code, string message) =>
        new() { ["ok"] = false, ["error"] = new JsonObject { ["code"] = code, ["message"] = message } };

    JsonObject Observe(JsonObject args)
    {
        var snap = _last = _reader.Read();
        var result = new JsonObject { ["screen"] = snap.Text };
        // Photograph first (a picture shouldn't have our own light show in it), then sweep.
        if (args["screenshot"]?.GetValueKind() == System.Text.Json.JsonValueKind.True && ScreenReader.Screenshot(snap) is { } jpeg)
            result["screenshot_jpeg_base64"] = jpeg;
        ui.Look(snap); // after the picture, so it isn't in it
        ui.Scan(snap);
        return result;
    }

    JsonObject Status()
    {
        var h = Native.GetForegroundWindow();
        var app = Native.App(h);
        return new JsonObject
        {
            ["text"] = $"{Environment.MachineName}: online, {(store.Paused ? "paused" : "ready")}. " +
                       $"Focused: {(Safety.IsBlocked(app) ? $"{app} (off-limits)" : $"\"{Native.Title(h)}\" ({app})")}. Windows {Environment.OSVersion.Version.Build}.",
        };
    }

    // ── act ─────────────────────────────────────────────────────────────────

    JsonObject Act(JsonObject args)
    {
        if (args["steps"] is not JsonArray steps || steps.Count == 0 || steps.Count > MaxSteps)
            throw new StepError("BAD_ARGS", $"act needs \"steps\": 1 to {MaxSteps} of them.");
        var said = args["_said"]?.ToString();
        Safety.Begin(ui, said);
        var sw = Stopwatch.StartNew();
        var done = new JsonArray();
        int completed = 0;
        int? stoppedAt = null;
        string? typed = null; // what this batch typed last: shown when a send needs your OK
        StopRequested = false;
        _target = IntPtr.Zero;
        string? failure = null;
        Busy = true;
        try
        {
            for (int i = 0; i < steps.Count; i++)
            {
                var step = steps[i] as JsonObject ?? throw new StepError("BAD_ARGS", $"Step {i + 1} must be an object.");
                var (op, arg) = OpOf(step);
                var row = new JsonObject { ["step"] = i + 1, ["op"] = op };
                try
                {
                    if (StopRequested) throw new StepError("STOPPED", "The user stopped Pasiphae on this computer.");
                    ui.Acting(_target != IntPtr.Zero ? _target : Native.GetForegroundWindow(), Describe(op, arg), i + 1, steps.Count);
                    if (store.Paused) throw new StepError("PAUSED", "The user paused Pasiphae on this computer.");
                    HoldOnWhileYouType();
                    if (op is not ("open_app" or "open_url" or "focus" or "sleep")) KeepAim();
                    Expect(step["expect"] as JsonObject);
                    row["detail"] = Do(op, arg, said, ref typed);
                    if (op is not "sleep") _target = Native.GetForegroundWindow();
                    ui.Acting(_target, Describe(op, arg), i + 1, steps.Count);
                    row["ok"] = true;
                    completed++;
                }
                catch (StepError e)
                {
                    row["ok"] = false;
                    row["error"] = e.Code;
                    row["message"] = e.Message;
                    done.Add(row);
                    Store.Audit(op, Native.App(Native.GetForegroundWindow()), false, e.Code);
                    if (step["on_fail"]?.ToString() == "continue") continue;
                    failure = e.Code switch
                    {
                        "STOPPED" => "Stopped",
                        "USER_BUSY" => "Stopped: you're using the PC",
                        "NEEDS_APPROVAL" => "Not allowed",
                        "BLOCKED" => "That's off-limits here",
                        _ => "Couldn't finish that step",
                    };
                    stoppedAt = i + 1;
                    break;
                }
                done.Add(row);
            }
        }
        finally
        {
            Busy = false;
            ui.Finished(failure == null, failure ?? "Done");
        }
        var result = new JsonObject
        {
            ["ok"] = stoppedAt == null,
            ["completed"] = completed,
            ["total"] = steps.Count,
            ["ms"] = sw.ElapsedMilliseconds,
            ["steps"] = done,
        };
        if (stoppedAt != null) result["stopped_at"] = stoppedAt;
        if (args["observe"]?.ToString() != "none")
        {
            Thread.Sleep(350); // let the window settle from the last step
            result["screen"] = (_last = _reader.Read()).Text;
            ui.Look(_last);
            ui.Scan(_last);
        }
        return result;
    }

    static readonly string[] Ops = ["open_app", "open_url", "focus", "click", "type", "key", "scroll", "wait_for", "sleep"];

    static (string Op, JsonNode? Arg) OpOf(JsonObject step)
    {
        foreach (var op in Ops) if (step.ContainsKey(op)) return (op, step[op]);
        if (step.ContainsKey("tap")) return ("click", step["tap"]); // the phone's word for it
        throw new StepError("BAD_ARGS", $"Unknown step. Ops: {string.Join(", ", Ops)}.");
    }

    /// <summary>The step in plain words, for the island: "Opening Notepad…".</summary>
    static string Describe(string op, JsonNode? arg)
    {
        string? Text(string key) => arg is JsonObject o ? o[key]?.ToString() : arg is JsonValue ? arg.ToString() : null;
        return op switch
        {
            "open_app" => $"Opening {Text("app")}…",
            "open_url" => "Opening a link…",
            "focus" => $"Switching to {Text("")}…",
            "click" => Text("text") is { Length: > 0 and <= 28 } t && !int.TryParse(t, out _) ? $"Clicking “{t}”…" : "Clicking…",
            "type" => "Typing…",
            "key" => $"Pressing {Text("")}…",
            "scroll" => "Scrolling…",
            "wait_for" => "Waiting for the screen…",
            _ => "Working…",
        };
    }

    /// <summary>You're using the mouse or keyboard: wait for a pause instead of fighting you for them.</summary>
    void HoldOnWhileYouType()
    {
        if (!Native.UserActive()) return;
        ui.Acting(_target, "Hold on, waiting for you to pause…");
        var until = Environment.TickCount64 + 12_000;
        while (Native.UserActive(1500) && !StopRequested)
        {
            // Unlike a phone in your pocket, you're sitting at this one: never barge in.
            if (Environment.TickCount64 > until) throw new StepError("USER_BUSY", "The user is using the computer right now, so Pasiphae stopped. Tell them, and try again when they're ready.");
            Thread.Sleep(100);
        }
        Thread.Sleep(250);
    }

    /// <summary>The window this batch is working in. Input only ever goes there.</summary>
    IntPtr _target;

    /// <summary>
    /// Before a step: is the window in front still the one Pasiphae was working in?
    /// A dialog from the same program is fine (follow it). Another program means
    /// you, or something else, switched: go back, or stop rather than type into it.
    /// </summary>
    void KeepAim()
    {
        var front = Native.GetForegroundWindow();
        if (_target == IntPtr.Zero || front == _target) { _target = front; return; }
        if (Native.App(front) == Native.App(_target) || !Native.Exists(_target)) { _target = front; return; }
        if (Native.Focus(_target)) { Thread.Sleep(200); return; }
        throw new StepError("FOCUS_CHANGED", $"Another window (\"{Native.Title(front)}\") came to the front, so Pasiphae stopped. Use focus to go back to the right window.");
    }

    /// <summary>Right before input: the window that was checked must still be the one in front.</summary>
    static void Still(Snapshot snap)
    {
        if (Native.GetForegroundWindow() != snap.Hwnd)
            throw new StepError("FOCUS_CHANGED", "The window in front changed just now, so nothing was typed or clicked. Look again.");
    }

    void Expect(JsonObject? expect)
    {
        if (expect == null) return;
        var snap = _last = _reader.Read();
        if (expect["has_text"]?.ToString() is { } has && !snap.Has(has)) throw new StepError("EXPECT_FAILED", $"Expected to see \"{has}\" but it isn't on screen.");
        if (expect["not_text"]?.ToString() is { } not && snap.Has(not)) throw new StepError("EXPECT_FAILED", $"\"{not}\" is on screen, which wasn't expected.");
        if (expect["in_app"]?.ToString() is { } app && !snap.App.Contains(app, StringComparison.OrdinalIgnoreCase) && !snap.Title.Contains(app, StringComparison.OrdinalIgnoreCase))
            throw new StepError("EXPECT_FAILED", $"Expected to be in {app}, but the focused window is \"{snap.Title}\" ({snap.App}).");
    }

    string? Do(string op, JsonNode? arg, string? said, ref string? typed)
    {
        switch (op)
        {
            case "sleep":
                Thread.Sleep(Math.Clamp((int)(arg?.GetValue<double>() ?? 500), 0, 10_000));
                return null;

            case "open_app":
            {
                var name = arg is JsonObject o ? o["app"]?.ToString() : arg?.ToString();
                if (string.IsNullOrWhiteSpace(name)) throw new StepError("BAD_ARGS", "open_app needs an app name.");
                var before = Native.GetForegroundWindow();
                var opened = Apps.Open(name);
                // Windows often opens an app behind what you're doing (or just flashes
                // its taskbar button). Find the app's window and bring it forward
                // ourselves, so the next step lands in it and not in the old window.
                bool Mine(string title, string app) =>
                    title.Contains(opened, StringComparison.OrdinalIgnoreCase) ||
                    app.Replace(" ", "").Contains(opened.Replace(" ", ""), StringComparison.OrdinalIgnoreCase) ||
                    opened.Replace(" ", "").Contains(app, StringComparison.OrdinalIgnoreCase) && app.Length >= 4;
                bool front = false;
                for (int i = 0; i < 40 && !front; i++)
                {
                    Thread.Sleep(150);
                    var h = Native.GetForegroundWindow();
                    if (h != before && i >= 3) { front = true; break; } // something new came forward
                    if (Mine(Native.Title(h), Native.App(h))) { front = true; break; }
                    var w = Native.Windows().FirstOrDefault(x => Mine(x.Title, x.App));
                    if (w.Hwnd != IntPtr.Zero && Native.Focus(w.Hwnd)) front = true;
                }
                Thread.Sleep(500);
                // The name was allowed; the program behind it (wt, cmd, Code…) goes through the same door.
                if (front) Safety.RequireVisible(Native.App(Native.GetForegroundWindow()));
                Store.Audit("open_app", opened, front);
                if (!front) throw new StepError("NOT_IN_FRONT", $"{opened} was started but its window didn't come to the front. Use focus with its window title.");
                return opened;
            }

            case "open_url":
            {
                var url = arg?.ToString() ?? "";
                if (!Uri.TryCreate(url, UriKind.Absolute, out var u) || (u.Scheme != "https" && u.Scheme != "http"))
                    throw new StepError("BAD_ARGS", "open_url only opens http(s) links.");
                Process.Start(new ProcessStartInfo(u.AbsoluteUri) { UseShellExecute = true });
                Thread.Sleep(1500);
                Store.Audit("open_url", u.Host, true);
                return u.Host;
            }

            case "focus":
            {
                var want = arg?.ToString() ?? "";
                var all = Native.Windows();
                var hit = all.FirstOrDefault(w => w.Title.Equals(want, StringComparison.OrdinalIgnoreCase));
                if (hit.Hwnd == IntPtr.Zero) hit = all.FirstOrDefault(w => w.Title.Contains(want, StringComparison.OrdinalIgnoreCase) || w.App.Equals(want, StringComparison.OrdinalIgnoreCase));
                if (hit.Hwnd == IntPtr.Zero) throw new StepError("NOT_FOUND", $"No open window matches \"{want}\". Open: {string.Join(" | ", all.Take(10).Select(w => w.Title))}");
                Safety.RequireVisible(hit.App);
                if (!Native.Focus(hit.Hwnd)) throw new StepError("FAILED", $"Windows wouldn't bring \"{hit.Title}\" to the front.");
                Thread.Sleep(250);
                return hit.Title;
            }

            case "click":
            {
                var snap = Fresh();
                Safety.RequireVisible(snap.App);
                var (pt, item) = Locate(snap, arg);
                bool right = arg is JsonObject ro && ro["right"]?.GetValueKind() == System.Text.Json.JsonValueKind.True;
                bool twice = arg is JsonObject d && d["double"]?.GetValueKind() == System.Text.Json.JsonValueKind.True;
                string? how = null;
                if (item != null && !right && Safety.LooksLikeSend(item.Name))
                {
                    how = Safety.AllowSend(ui, snap.App, $"click “{item.Name}”", typed, said);
                    Native.Focus(snap.Hwnd); // the question took the keyboard; give it back
                    Thread.Sleep(150);
                }
                Still(snap);
                // Lock on and gather, a beat, then click: so you can see what it's about to touch.
                ui.Lock(item?.Rect ?? new Rectangle(pt.X - 16, pt.Y - 16, 32, 32), item == null ? "" : $"{item.Kind.ToUpperInvariant()}  {item.Name}");
                ui.Aim(pt.X, pt.Y);
                Thread.Sleep(220);
                Still(snap);
                ui.LetClicksThrough(true);
                try { Native.Click(pt.X, pt.Y, right, twice); } finally { ui.LetClicksThrough(false); }
                ui.Ripple(pt.X, pt.Y);
                Thread.Sleep(300);
                Store.Audit("click", snap.App, true, item?.Name);
                return how == null ? item?.Name : $"{item?.Name} · send ({how})";
            }

            case "type":
            {
                var o = arg as JsonObject;
                var text = o != null ? o["text"]?.ToString() : arg?.ToString();
                if (text == null) throw new StepError("BAD_ARGS", "type needs text.");
                var snap = Fresh();
                Safety.RequireVisible(snap.App);
                if (o?["into"] is { } into)
                {
                    var (pt, item) = Locate(snap, into);
                    if (item?.Password == true) throw new StepError("BLOCKED", "Pasiphae never types passwords. Ask the user to type it.");
                    Still(snap);
                    ui.LetClicksThrough(true);
                    try { Native.Click(pt.X, pt.Y); } finally { ui.LetClicksThrough(false); }
                    ui.Ripple(pt.X, pt.Y);
                    Thread.Sleep(250);
                }
                var focus = _reader.Focused();
                if (focus?.Password == true) throw new StepError("BLOCKED", "Pasiphae never types passwords. Ask the user to type it.");
                bool terminal = Safety.IsTerminal(snap.App);
                bool commandLine = Safety.IsCommandLine(snap.App, snap.Title, focus?.Name);
                if (focus is { Editable: false } && !terminal) throw new StepError("NOT_EDITABLE", $"The keyboard is on a {focus.Value.Kind} (\"{focus.Value.Name}\"), not a text box. Click a text box first (or use \"into\").");
                Safety.RequireTypable(snap.App, snap.Title, focus?.Name);
                bool append = o?["append"]?.GetValueKind() == System.Text.Json.JsonValueKind.True;
                bool submit = o?["submit"]?.GetValueKind() == System.Text.Json.JsonValueKind.True;
                Still(snap);
                // A terminal has no box to clear, and Ctrl+A means something else there.
                if (!append && !terminal) { Native.Chord(0x11, 0x41); Thread.Sleep(60); } // Ctrl+A: what's typed replaces what's there
                Native.TypeText(text, terminal ? 6 : 2);
                Thread.Sleep(150);
                // Check it landed as written. Fast typing can be scrambled by autocorrect
                // and input helpers; a wrong message must never be sent.
                if (!terminal && !Landed(text))
                {
                    if (append) throw new StepError("TYPE_MISMATCH", "The text didn't come out as written. Look at the box and fix it before going on.");
                    Still(snap);
                    Native.Chord(0x11, 0x41);
                    Thread.Sleep(80);
                    Native.TypeText(text, 12);
                    Thread.Sleep(200);
                    if (!Landed(text)) throw new StepError("TYPE_MISMATCH", "The text didn't come out as written, twice. Nothing was sent. Look at the box.");
                }
                typed = text;
                string? how = null;
                if (submit)
                {
                    how = Safety.AllowSend(ui, snap.App, commandLine ? "run this command" : "press Enter to send this", text, said);
                    Native.Focus(snap.Hwnd);
                    Thread.Sleep(120);
                    Still(snap);
                    Native.Chord(0x0D);
                    Thread.Sleep(300);
                }
                Store.Audit("type", snap.App, true, submit ? "and send" : null);
                return how == null ? null : $"send ({how})";
            }

            case "key":
            {
                var combo = arg?.ToString() ?? "";
                Safety.RequireKeyAllowed(combo);
                var keys = Native.ParseKeys(combo) ?? throw new StepError("BAD_ARGS", $"Unknown key \"{combo}\". Use names like enter, tab, esc, ctrl+s, alt+tab, f5.");
                var h = Native.GetForegroundWindow();
                var app = Native.App(h);
                Safety.RequireVisible(app);
                var k = combo.Replace(" ", "").ToLowerInvariant();
                string? how = null;
                // Enter sends in most chat boxes; Delete removes files.
                if (k is "enter" or "ctrl+enter" or "delete" or "del" or "shift+delete" or "shift+del")
                {
                    bool deleting = k.Contains("del");
                    // In a terminal, Enter runs whatever is on the line, even if an earlier step typed it: always ask.
                    bool terminal = Safety.IsTerminal(app);
                    if (deleting || typed != null || terminal)
                    {
                        how = Safety.AllowSend(ui, app, deleting ? "delete what's selected" : terminal ? "run the command on the line" : "press Enter to send this", deleting ? null : typed, said);
                        Native.Focus(h);
                        Thread.Sleep(120);
                    }
                }
                if (Native.GetForegroundWindow() != h) throw new StepError("FOCUS_CHANGED", "The window in front changed just now, so no key was pressed. Look again.");
                Native.Chord(keys);
                Thread.Sleep(250);
                Store.Audit("key", app, true, combo);
                return how == null ? combo : $"{combo} · send ({how})";
            }

            case "scroll":
            {
                var o = arg as JsonObject;
                var dir = (o != null ? o["dir"]?.ToString() : arg?.ToString())?.ToLowerInvariant() ?? "down";
                int amount = Math.Clamp((int)(o?["amount"]?.GetValue<double>() ?? 5), 1, 30);
                var snap = Fresh();
                Safety.RequireVisible(snap.App);
                var pt = o?["in"] is { } within ? Locate(snap, within).Point : new Point(snap.Bounds.Left + snap.Bounds.Width / 2, snap.Bounds.Top + snap.Bounds.Height / 2);
                Still(snap);
                Native.Wheel(pt.X, pt.Y, dir is "up" or "left" ? amount : -amount, dir is "left" or "right");
                Thread.Sleep(350);
                return dir;
            }

            case "wait_for":
            {
                var o = arg as JsonObject;
                var text = (o != null ? o["text"]?.ToString() : arg?.ToString()) ?? throw new StepError("BAD_ARGS", "wait_for needs text.");
                bool gone = o?["gone"]?.GetValueKind() == System.Text.Json.JsonValueKind.True;
                int timeout = Math.Clamp((int)(o?["timeout_ms"]?.GetValue<double>() ?? 8000), 200, 30_000);
                var until = Environment.TickCount64 + timeout;
                while (true)
                {
                    var snap = _last = _reader.Read();
                    if (snap.Has(text) != gone) return null;
                    if (Environment.TickCount64 > until || StopRequested)
                        throw new StepError("TIMEOUT", gone ? $"\"{text}\" is still on screen after {timeout} ms." : $"\"{text}\" didn't appear within {timeout} ms.");
                    Thread.Sleep(300);
                }
            }
        }
        throw new StepError("BAD_ARGS", $"Unknown op {op}.");
    }

    /// <summary>The box with the keyboard holds the text just typed (or can't be read, which isn't proof of a problem).</summary>
    bool Landed(string text)
    {
        static string Squash(string s) => new(s.Where(c => !char.IsWhiteSpace(c)).ToArray());
        var value = _reader.FocusedValue();
        return string.IsNullOrEmpty(value) || Squash(value).Contains(Squash(text));
    }

    /// <summary>The window as it is now (numbers from an older look may have moved).</summary>
    Snapshot Fresh() => _last = _reader.Read();

    /// <summary>Where to click for a target: a number from the screen, some visible text, or a spot in the window.</summary>
    static (Point Point, Item? Item) Locate(Snapshot snap, JsonNode? target)
    {
        if (snap.Blocked) throw new StepError("BLOCKED", $"Pasiphae is not allowed to use {snap.App} on this computer.");
        static Point Center(Rectangle r) => new(r.Left + r.Width / 2, r.Top + r.Height / 2);

        if (target is JsonObject o && o["xy"] is JsonArray xy && xy.Count == 2)
        {
            double x = xy[0]!.GetValue<double>(), y = xy[1]!.GetValue<double>();
            if (x is < 0 or > 1 || y is < 0 or > 1) throw new StepError("BAD_ARGS", "xy is a fraction of the window: 0 to 1.");
            return (new Point(snap.Bounds.Left + (int)(snap.Bounds.Width * x), snap.Bounds.Top + (int)(snap.Bounds.Height * y)), null);
        }
        if (target is JsonValue v && v.TryGetValue<int>(out var n))
        {
            var item = snap.Items.FirstOrDefault(i => i.Ref == n) ?? throw new StepError("NOT_FOUND", $"There's no [{n}] on screen now. Look again.");
            return (Center(item.Rect), item);
        }
        var obj = target as JsonObject;
        var text = (obj != null ? obj["text"]?.ToString() : target?.ToString())?.Trim();
        if (string.IsNullOrEmpty(text)) throw new StepError("BAD_ARGS", "Say what to click: a number, some visible text, or {\"xy\":[x,y]}.");
        bool exact = obj?["exact"]?.GetValueKind() == System.Text.Json.JsonValueKind.True;
        int nth = Math.Max(1, (int)(obj?["nth"]?.GetValue<double>() ?? 1));
        var hits = snap.Items.Where(i => i.Name.Equals(text, StringComparison.OrdinalIgnoreCase)).ToList();
        if (hits.Count == 0 && !exact) hits = snap.Items.Where(i => i.Name.Contains(text, StringComparison.OrdinalIgnoreCase)).ToList();
        if (hits.Count < nth) throw new StepError("NOT_FOUND", $"Nothing clickable on screen is called \"{text}\"{(nth > 1 ? $" (#{nth})" : "")}. Look again, or scroll.");
        return (Center(hits[nth - 1].Rect), hits[nth - 1]);
    }

    public void Dispose() => _reader.Dispose();
}
