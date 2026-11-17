using System.Diagnostics;
using Microsoft.Win32;

namespace Pasiphae.Pc;

/// <summary>
/// Pasiphae on this computer is an icon by the clock: it shows whether it's
/// connected, lets you pause it, and asks you before anything is sent.
/// Ctrl+Alt+Backspace stops it at once from anywhere.
/// </summary>
sealed class Tray : ApplicationContext
{
    readonly Store _store = Store.Load();
    readonly NotifyIcon _icon = new();
    readonly Control _ui = new(); // lives on the UI thread, so other threads can ask it to show things
    readonly HotkeyWindow _hotkey;
    readonly Overlay _overlay;
    readonly Api? _api;
    readonly Summoner _summoner = new(WindowExe);
    readonly Actor _actor;
    readonly Link _link;
    readonly Icon _on, _off;
    readonly ToolStripMenuItem _status = new() { Enabled = false };
    readonly ToolStripMenuItem _pause = new();
    readonly ToolStripMenuItem _linkItem = new();
    readonly ToolStripMenuItem _startup = new("Start with Windows") { CheckOnClick = true };
    LinkForm? _linkForm;

    /// <summary>Test mode: run one call, write the answer to a file, quit. No relay, no tray menu.</summary>
    public Tray(System.Text.Json.Nodes.JsonObject call, string outPath)
    {
        _ = _ui.Handle;
        (_on, _off) = Icons();
        _store.Paused = false;
        _actor = new Actor(_store, this);
        _link = new Link(_store, _actor, _ => { });
        _hotkey = new HotkeyWindow(() => _actor.StopRequested = true, () => { });
        _overlay = new Overlay(() => _actor.StopRequested = true);
        _icon.Icon = _on;
        _icon.Visible = true;
        Task.Run(async () =>
        {
            var body = await _actor.Handle(call["tool"]?.ToString() ?? "", call["args"] as System.Text.Json.Nodes.JsonObject ?? []);
            File.WriteAllText(outPath, body.ToJsonString(new System.Text.Json.JsonSerializerOptions { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping }));
            await Task.Delay(3200); // let the island say how it went
            Post(ExitThread);
        });
    }

    public Tray()
    {
        _ = _ui.Handle; // create it now, on this thread
        (_on, _off) = Icons();
        _actor = new Actor(_store, this);
        _link = new Link(_store, _actor, _ => Post(Refresh));
        _api = new Api(_store, _actor, _link, () => Post(Refresh), (text, state) => Post(() =>
        {
            if (state == "working") _overlay.Acting(IntPtr.Zero, text);
            else _overlay.Say(state == "done", text);
        }), _summoner);

        var menu = new ContextMenuStrip();
        _pause.Click += (_, _) => SetPaused(!_store.Paused);
        _linkItem.Click += (_, _) => { if (_store.Linked) Unlink(); else if (File.Exists(WindowExe)) OpenWindow(); else ShowLink(); };
        _startup.Checked = StartsWithWindows;
        _startup.Click += (_, _) => StartsWithWindows = _startup.Checked;
        menu.Items.AddRange([
            _status, new ToolStripSeparator(),
            new ToolStripMenuItem("Open Pasiphae", null, (_, _) => OpenWindow()) { Visible = File.Exists(WindowExe) },
            _pause, _linkItem,
            new ToolStripMenuItem("What it did here…", null, (_, _) => OpenLog()) { Visible = !File.Exists(WindowExe) },
            _startup, new ToolStripSeparator(),
            new ToolStripMenuItem("Quit", null, (_, _) => ExitThread()),
        ]);
        _icon.ContextMenuStrip = menu;
        _icon.Visible = true;
        _icon.DoubleClick += (_, _) => { if (File.Exists(WindowExe)) OpenWindow(); else if (!_store.Linked) ShowLink(); };

        _hotkey = new HotkeyWindow(() => { _actor.StopRequested = true; SetPaused(true); }, Summon);
        _overlay = new Overlay(() => _actor.StopRequested = true);
        Refresh();
        _link.Start();
        Backdrop.Clear();
        if (_store.Linked) _summoner.Warm();
        // With the full app installed, linking happens in its window; alone, in our small one.
        if (!_store.Linked && !File.Exists(WindowExe)) ShowLink();
    }

    /// <summary>The Pasiphae window (the Flutter app), installed beside this engine.</summary>
    static string WindowExe => Path.Combine(AppContext.BaseDirectory, "pasiphae.exe");

    /// <summary>Ctrl+Shift+Space: bring up the summon screen (the app's small second self).</summary>
    void Summon()
    {
        if (!File.Exists(WindowExe) || !_store.Linked) return;
        _summoner.Trigger();
    }

    static void OpenWindow()
    {
        try { Process.Start(new ProcessStartInfo(WindowExe) { UseShellExecute = true }); } catch { }
    }

    void Refresh()
    {
        var state = _link.Current;
        _status.Text = !_store.Linked ? "Not linked yet"
            : _store.Paused ? "Paused"
            : state switch { Link.State.Online => $"Ready · {_store.Email}", Link.State.Connecting => "Connecting…", _ => "Offline, retrying…" };
        _pause.Text = _store.Paused ? "Resume" : "Pause  (Ctrl+Alt+Backspace)";
        _pause.Enabled = _store.Linked;
        _linkItem.Text = _store.Linked ? "Unlink this computer" : "Link this computer…";
        _icon.Icon = _store.Linked && !_store.Paused && state == Link.State.Online ? _on : _off;
        _icon.Text = $"Pasiphae · {_status.Text}"[..Math.Min(63, $"Pasiphae · {_status.Text}".Length)];
    }

    void SetPaused(bool paused)
    {
        _store.Paused = paused;
        if (paused) Safety.RevokeAll(); // pausing also closes every door you opened
        _store.Save();
        Refresh();
        if (paused) Notify("Pasiphae is paused", "It won't touch this computer until you resume it from the tray icon.");
    }

    void Unlink()
    {
        if (MessageBox.Show("Unlink this computer? Pasiphae won't be able to use it until you link it again.", "Pasiphae", MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK) return;
        _link.Stop();
        _store.Unlink();
        Refresh();
    }

    void ShowLink()
    {
        if (_linkForm is { IsDisposed: false }) { _linkForm.Activate(); return; }
        _linkForm = new LinkForm(_link, _store.Email ?? "");
        _linkForm.FormClosed += (_, _) => Refresh();
        _linkForm.Show();
    }

    static void OpenLog()
    {
        if (!File.Exists(Store.AuditFile)) File.WriteAllText(Store.AuditFile, "");
        Process.Start(new ProcessStartInfo("notepad.exe") { ArgumentList = { Store.AuditFile } });
    }

    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";

    static bool StartsWithWindows
    {
        get { using var k = Registry.CurrentUser.OpenSubKey(RunKey); return k?.GetValue("Pasiphae") != null; }
        set
        {
            using var k = Registry.CurrentUser.OpenSubKey(RunKey, true);
            if (value) k?.SetValue("Pasiphae", $"\"{Environment.ProcessPath}\""); else k?.DeleteValue("Pasiphae", false);
        }
    }

    // ── called from the worker thread ───────────────────────────────────────

    void Post(Action a)
    {
        try { if (_ui.IsHandleCreated) _ui.BeginInvoke(a); } catch { }
    }

    /// <summary>Shows a small balloon by the clock.</summary>
    public void Notify(string title, string text) => Post(() => _icon.ShowBalloonTip(4000, title, text, ToolTipIcon.None));

    /// <summary>Pasiphae is on this step, in this window: light its edge, say so on the island.</summary>
    public void Acting(IntPtr hwnd, string label, int step = 0, int steps = 0) => Post(() => _overlay.Acting(hwnd, label, step, steps));

    /// <summary>The "seeing" sweep over a window Pasiphae just read.</summary>
    public void Scan(Snapshot snap)
    {
        if (snap.Blocked || snap.Items.Count == 0) return;
        var bounds = snap.Bounds;
        var items = snap.Items.Select(i => i.Rect).ToList();
        Post(() => _overlay.Scan(bounds, items));
    }

    /// <summary>Brackets closing on what's about to be clicked.</summary>
    public void Lock(Rectangle rect, string label) => Post(() => _overlay.Lock(rect, label));

    /// <summary>The batch ended.</summary>
    public void Finished(bool ok, string label) => Post(() => _overlay.Finished(ok, label));

    /// <summary>A soft light passing down a window Pasiphae just read.</summary>
    public void Look(Snapshot snap)
    {
        if (snap.Blocked || snap.Bounds.Width < 120) return;
        var b = snap.Bounds;
        Post(() => _overlay.Look(b));
    }

    /// <summary>A ring gathering onto the spot it's about to click.</summary>
    public void Aim(int x, int y) => Post(() => _overlay.Aim(x, y));

    /// <summary>A ring where Pasiphae clicked.</summary>
    public void Ripple(int x, int y) => Post(() => _overlay.Ripple(x, y));

    /// <summary>Around Pasiphae's own clicks, the island steps out of the way (waits until it has).</summary>
    public void LetClicksThrough(bool on)
    {
        try { _ui.Invoke(() => _overlay.LetClicksThrough(on)); } catch { }
    }

    /// <summary>
    /// "Let Pasiphae use Terminal?" 0 = no (or no answer), 1 = for 10 minutes, 2 = for an hour.
    /// </summary>
    public int AskAccess(string app)
    {
        // Your phone first (it's in your hand); this screen only if the phone can't be reached.
        var phone = _link.AskPhone($"Let Pasiphae use {app} on your PC?", $"{app} is normally off-limits, because a mistake there can do real damage. Allow it for 10 minutes only if you asked for this.");
        if (phone != null) return phone.Value ? 1 : 0;
        try
        {
            return (int)_ui.Invoke(() => AskForm.ShowAccess(
                $"Let Pasiphae use {app}?",
                $"{app} is normally off-limits, because a mistake there can do real damage. Allow it only if you asked for this.\n\nPasiphae will still ask before it runs a command, sends or deletes anything. Pause (Ctrl+Alt+Backspace) closes it again at once."));
        }
        catch { return 0; }
    }

    /// <summary>Asks you a yes/no question on top of everything. No answer in a minute means no.</summary>
    public bool Ask(string title, string detail)
    {
        // Your phone first (it's in your hand); this screen only if the phone can't be reached.
        var phone = _link.AskPhone(title, detail);
        if (phone != null) return phone.Value;
        try { return (bool)_ui.Invoke(() => AskForm.Show(title, detail)); }
        catch { return false; }
    }

    protected override void ExitThreadCore()
    {
        _link.Stop();
        _summoner.Stop();
        Backdrop.Clear();
        _api?.Dispose();
        _hotkey.Dispose();
        _overlay.Dispose();
        _icon.Visible = false;
        _icon.Dispose();
        _actor.Dispose();
        base.ExitThreadCore();
    }

    /// <summary>The logo as a tray icon: full colour when ready, greyed when not.</summary>
    static (Icon On, Icon Off) Icons()
    {
        try
        {
            using var s = typeof(Tray).Assembly.GetManifestResourceStream("logo.png");
            if (s == null) return (SystemIcons.Application, SystemIcons.Application);
            using var logo = new Bitmap(s);
            Icon Make(float alpha)
            {
                using var bmp = new Bitmap(32, 32);
                using (var g = Graphics.FromImage(bmp))
                {
                    g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
                    using var attrs = new System.Drawing.Imaging.ImageAttributes();
                    attrs.SetColorMatrix(new System.Drawing.Imaging.ColorMatrix { Matrix33 = alpha });
                    g.DrawImage(logo, new Rectangle(0, 0, 32, 32), 0, 0, logo.Width, logo.Height, GraphicsUnit.Pixel, attrs);
                }
                var h = bmp.GetHicon();
                var icon = (Icon)Icon.FromHandle(h).Clone();
                Native.DestroyIcon(h);
                return icon;
            }
            return (Make(1f), Make(0.4f));
        }
        catch { return (SystemIcons.Application, SystemIcons.Application); }
    }

    /// <summary>Listens for Ctrl+Alt+Backspace anywhere in Windows.</summary>
    sealed class HotkeyWindow : NativeWindow, IDisposable
    {
        readonly Action _stop, _summon;

        public HotkeyWindow(Action stop, Action summon)
        {
            (_stop, _summon) = (stop, summon);
            CreateHandle(new CreateParams());
            Native.RegisterHotKey(Handle, 1, 0x0001 | 0x0002, 0x08); // Alt + Ctrl + Backspace: stop
            Native.RegisterHotKey(Handle, 2, 0x0002 | 0x0004 | 0x4000, 0x20); // Ctrl + Shift + Space: summon (no auto-repeat)
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == 0x0312)
            {
                if (m.WParam.ToInt32() == 2) _summon(); else _stop();
            }
            base.WndProc(ref m);
        }

        public void Dispose()
        {
            Native.UnregisterHotKey(Handle, 2);
            Native.UnregisterHotKey(Handle, 1);
            DestroyHandle();
        }
    }
}

/// <summary>"Let Pasiphae click Send in Outlook?" Always on top; closes itself as "no" after a minute.</summary>
sealed class AskForm : Form
{
    AskForm(string title, string detail, string yesText = "Allow", string? longerText = null)
    {
        Text = "Pasiphae";
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = MinimizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        TopMost = true;
        ShowInTaskbar = true;
        Font = new Font("Segoe UI", 10f);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(LogicalToDeviceUnits(460), LogicalToDeviceUnits(230));
        Padding = new Padding(LogicalToDeviceUnits(18));

        var heading = new Label { Text = title, Dock = DockStyle.Top, AutoSize = false, Height = LogicalToDeviceUnits(54), Font = new Font("Segoe UI Semibold", 12f) };
        var body = new Label { Text = detail, Dock = DockStyle.Fill, AutoEllipsis = true };
        var buttons = new FlowLayoutPanel { Dock = DockStyle.Bottom, FlowDirection = FlowDirection.RightToLeft, Height = LogicalToDeviceUnits(44) };
        var no = new Button { Text = "Don’t allow", DialogResult = DialogResult.No, AutoSize = true, Padding = new Padding(8, 2, 8, 2) };
        var yes = new Button { Text = yesText, DialogResult = DialogResult.Yes, AutoSize = true, Padding = new Padding(12, 2, 12, 2) };
        buttons.Controls.AddRange([no, yes]);
        if (longerText != null)
        {
            buttons.Controls.Add(new Button { Text = longerText, DialogResult = DialogResult.OK, AutoSize = true, Padding = new Padding(12, 2, 12, 2) });
            ClientSize = new Size(LogicalToDeviceUnits(520), LogicalToDeviceUnits(270));
        }
        Controls.AddRange([body, heading, buttons]);
        // Neither button is the default: a stray Enter (Pasiphae's or yours) must not approve.
        CancelButton = no;

        var timer = new System.Windows.Forms.Timer { Interval = 60_000 };
        timer.Tick += (_, _) => { timer.Stop(); DialogResult = DialogResult.No; };
        Shown += (_, _) => { timer.Start(); Activate(); };
        FormClosed += (_, _) => timer.Dispose();
    }

    /// <summary>0 = no, 1 = allow for 10 minutes, 2 = allow for an hour.</summary>
    public static int ShowAccess(string title, string detail)
    {
        using var f = new AskForm(title, detail, "Allow for 10 minutes", "Allow for an hour");
        return f.ShowDialog() switch { DialogResult.Yes => 1, DialogResult.OK => 2, _ => 0 };
    }

    public static bool Show(string title, string detail)
    {
        using var f = new AskForm(title, detail);
        return f.ShowDialog() == DialogResult.Yes;
    }
}

/// <summary>Linking: type your Pasiphae email, then approve the same number on your phone.</summary>
sealed class LinkForm : Form
{
    readonly Link _link;
    readonly TextBox _email = new() { PlaceholderText = "you@example.com" };
    readonly Button _go = new() { Text = "Link this computer", AutoSize = true, Padding = new Padding(12, 3, 12, 3) };
    readonly Label _code = new() { AutoSize = false, TextAlign = ContentAlignment.MiddleCenter, Font = new Font("Segoe UI Semibold", 40f) };
    readonly Label _hint = new() { AutoSize = false, TextAlign = ContentAlignment.TopCenter };
    readonly System.Windows.Forms.Timer _poll = new() { Interval = 1500 };
    Link.LinkStart? _start;

    public LinkForm(Link link, string email)
    {
        _link = link;
        Text = "Pasiphae";
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        Font = new Font("Segoe UI", 10f);
        AutoScaleMode = AutoScaleMode.Dpi;
        int u(int v) => LogicalToDeviceUnits(v);
        ClientSize = new Size(u(440), u(330));

        var heading = new Label { Text = "Link this computer to Pasiphae", Font = new Font("Segoe UI Semibold", 13f), Bounds = new Rectangle(u(24), u(20), u(392), u(30)) };
        var sub = new Label { Text = "Enter the email you use in the Pasiphae app on your phone. Your phone will ask you to approve.", Bounds = new Rectangle(u(24), u(54), u(392), u(44)) };
        _email.Bounds = new Rectangle(u(24), u(104), u(392), u(28));
        _email.Text = email;
        _go.Location = new Point(u(24), u(142));
        _code.Bounds = new Rectangle(u(24), u(180), u(392), u(76));
        _hint.Bounds = new Rectangle(u(24), u(258), u(392), u(60));
        Controls.AddRange([heading, sub, _email, _go, _code, _hint]);
        AcceptButton = _go;

        _go.Click += async (_, _) => await Begin();
        _poll.Tick += async (_, _) => await Poll();
        FormClosed += (_, _) => _poll.Dispose();
    }

    async Task Begin()
    {
        var email = _email.Text.Trim();
        if (!email.Contains('@')) { _hint.Text = "Type the email you use in the Pasiphae app."; return; }
        _go.Enabled = false;
        _hint.Text = "Asking your phone…";
        try
        {
            _start = await _link.BeginLink(email);
            _code.Text = _start.Code;
            _hint.Text = _start.PhoneOnline
                ? "Approve this number on your phone."
                : "Open Pasiphae on your phone, then approve this number there.";
            _poll.Start();
        }
        catch (Exception e)
        {
            _hint.Text = e.Message;
            _go.Enabled = true;
        }
    }

    bool _polling;

    async Task Poll()
    {
        if (_start == null || _polling) return;
        _polling = true;
        try
        {
            switch (await _link.PollLink(_start, _email.Text.Trim()))
            {
                case "linked":
                    _poll.Stop();
                    _code.Text = "✓";
                    _hint.Text = "Linked. Pasiphae lives by the clock (bottom right). You can close this.";
                    break;
                case "denied":
                    Reset("That was declined on the phone.");
                    break;
                case "expired":
                    Reset("That took too long. Try again.");
                    break;
            }
        }
        catch { /* a blip: the next tick retries */ }
        finally { _polling = false; }
    }

    void Reset(string why)
    {
        _poll.Stop();
        _start = null;
        _code.Text = "";
        _hint.Text = why;
        _go.Enabled = true;
    }
}
