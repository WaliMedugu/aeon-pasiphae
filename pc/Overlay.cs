using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Runtime.InteropServices;

namespace Pasiphae.Pc;

/// <summary>
/// What you see while Pasiphae works on this computer, matching the phone:
///  - the Aura: a living light around the window it's using, with a comet
///    running the edge and a ripple wherever it clicks;
///  - the Island: a small pill at the top of the screen with a tiny Pasiphae
///    orbiting inside it and the step it's on. ✕ stops it.
/// Both float above everything, never take the keyboard, and the Aura lets
/// every click through.
/// </summary>
sealed class Overlay : IDisposable
{
    public enum State { Working, Done, Error }

    static readonly Color Violet = Color.FromArgb(0x9B, 0x8C, 0xFF), Mint = Color.FromArgb(0x5E, 0xF2, 0xC0),
        Gold = Color.FromArgb(0xFF, 0xD5, 0x8A), Rose = Color.FromArgb(0xFF, 0x9B, 0xD5);

    readonly System.Windows.Forms.Timer _tick = new() { Interval = 33 };
    readonly Layer[] _edges = [new(true), new(true), new(true), new(true)]; // top, bottom, left, right
    readonly Layer _island = new(false);
    readonly List<(Layer Win, Point At, long Born)> _ripples = [];
    readonly List<(Layer Win, Rectangle Rect, string Label, long Born)> _locks = [];
    readonly Layer _scanWin = new(true);
    Rectangle _scanBounds;
    List<Rectangle> _scanItems = [];
    long _scanStart = -1, _batchStart;
    int _step, _steps;
    readonly List<(Layer Win, Point At, long Born)> _aims = [];
    readonly Layer _lookWin = new(true);
    Rectangle _lookBounds;
    long _lookStart = -1;
    readonly Action _onStop;

    IntPtr _target;
    Rectangle _bounds; // the window the aura is drawn around, in screen pixels
    float _scale = 1f;
    long _auraShownAt, _auraHideAt = long.MaxValue, _islandHideAt = long.MaxValue;
    bool _auraOn, _islandOn;
    string _label = "";
    State _state = State.Working;
    Rectangle _closeBox; // the ✕, in island pixels

    public Overlay(Action onStop)
    {
        _onStop = onStop;
        _tick.Tick += (_, _) => Frame();
        _island.Clicked += p =>
        {
            if (!_closeBox.Contains(p)) return;
            if (_state == State.Working) _onStop(); else HideIsland();
        };
    }

    static long Now => Environment.TickCount64;

    /// <summary>Pasiphae is working in this window, on this step.</summary>
    public void Acting(IntPtr hwnd, string label, int step = 0, int steps = 0)
    {
        if (!_islandOn || _state != State.Working) _batchStart = Now; // a new batch: restart the clock
        (_step, _steps) = (step, steps);
        _target = hwnd;
        _label = label;
        _state = State.Working;
        _auraHideAt = _islandHideAt = long.MaxValue;
        if (!_auraOn) { _auraOn = true; _auraShownAt = Now; }
        _islandOn = true;
        if (!_tick.Enabled) _tick.Start();
        Frame();
    }

    /// <summary>The batch ended: the light lingers a moment, the island says how it went.</summary>
    public void Finished(bool ok, string label)
    {
        if (!_islandOn) return;
        _state = ok ? State.Done : State.Error;
        _label = label;
        _auraHideAt = Now + 1400;
        _islandHideAt = Now + (ok ? 2600 : 6000);
    }

    /// <summary>Pasiphae's answer, on the island: stays long enough to read, then goes.</summary>
    public void Say(bool ok, string text)
    {
        _state = ok ? State.Done : State.Error;
        _label = text;
        _islandOn = true;
        if (_auraOn && _auraHideAt == long.MaxValue) _auraHideAt = Now;
        _islandHideAt = Now + Math.Clamp(2500 + text.Length * 70, 4000, 14000);
        if (!_tick.Enabled) _tick.Start();
    }

    /// <summary>Pasiphae just read this window: a soft band of light passes down it.</summary>
    public void Look(Rectangle bounds)
    {
        if (bounds.Width < 120 || bounds.Height < 120) return;
        _lookBounds = Rectangle.Intersect(bounds, Screen.FromRectangle(bounds).Bounds);
        _lookStart = Now;
        if (!_tick.Enabled) _tick.Start();
    }

    /// <summary>About to click here: a ring of light gathers onto the spot.</summary>
    public void Aim(int x, int y)
    {
        _aims.Add((new Layer(true), new Point(x, y), Now));
        if (!_tick.Enabled) _tick.Start();
    }

    /// <summary>
    /// "Seeing": a line sweeps down the window and everything Pasiphae can point at
    /// lights up in brackets as the line passes it. Pure show; it reads the window
    /// the same either way.
    /// </summary>
    public void Scan(Rectangle bounds, List<Rectangle> items)
    {
        if (bounds.Width < 120 || bounds.Height < 120) return;
        _scanBounds = Rectangle.Intersect(bounds, Screen.FromRectangle(bounds).Bounds);
        _scanItems = items.Count > 160 ? items.GetRange(0, 160) : items;
        _scanStart = Now;
        if (!_tick.Enabled) _tick.Start();
    }

    /// <summary>Target lock: brackets close in on the thing about to be clicked, with its name.</summary>
    public void Lock(Rectangle rect, string label)
    {
        _locks.Add((new Layer(true), rect, label, Now));
        if (!_tick.Enabled) _tick.Start();
    }

    /// <summary>A ring blooming where Pasiphae clicked.</summary>
    public void Ripple(int x, int y)
    {
        var win = new Layer(true);
        _ripples.Add((win, new Point(x, y), Now));
    }

    /// <summary>While Pasiphae clicks, the island must not be in the way of what's under it.</summary>
    public void LetClicksThrough(bool on) => _island.SetClickThrough(on);

    void HideIsland()
    {
        _islandOn = false;
        _island.Hide();
    }

    void Frame()
    {
        // Decoration must never get in the way of the work: a drawing fault is logged, not thrown.
        try { FrameCore(); }
        catch (Exception e) { Store.Audit("overlay", "Pasiphae", false, e.GetType().Name + ": " + e.Message); }
    }

    void FrameCore()
    {
        long now = Now;
        if (_auraOn && _auraHideAt != long.MaxValue && now >= _auraHideAt + 300) // MaxValue = "not hiding"; adding to it would wrap around { _auraOn = false; foreach (var e in _edges) e.Hide(); }
        if (_islandOn && now >= _islandHideAt) HideIsland();

        if (_auraOn) DrawAura(now);
        if (_islandOn) DrawIsland(now);
        for (int i = _ripples.Count - 1; i >= 0; i--)
        {
            var (win, at, born) = _ripples[i];
            float t = (now - born) / 480f;
            if (t >= 1) { win.Hide(); win.Dispose(); _ripples.RemoveAt(i); continue; }
            int size = (int)(120 * _scale);
            win.Paint(new Rectangle(at.X - size / 2, at.Y - size / 2, size, size), 255, g =>
            {
                float r = size * (0.12f + 0.36f * t);
                using var pen = new Pen(Color.FromArgb((int)(220 * (1 - t)), Violet), 3f * _scale * (1 - t) + 1);
                g.DrawEllipse(pen, size / 2f - r, size / 2f - r, r * 2, r * 2);
            });
        }
        DrawLook(now);
        DrawAims(now);
        DrawLocks(now);
        DrawScan(now);
        if (!_auraOn && !_islandOn && _ripples.Count == 0 && _aims.Count == 0 && _lookStart < 0 && _locks.Count == 0 && _scanStart < 0) _tick.Stop();
    }

    // ── scan ────────────────────────────────────────────────────────────────

    const float ScanMs = 780f, ScanFadeMs = 420f;

    void DrawScan(long now)
    {
        if (_scanStart < 0) return;
        float t = (now - _scanStart) / ScanMs;
        if (t > 1 + ScanFadeMs / ScanMs) { _scanStart = -1; _scanWin.Hide(); return; }
        var b = _scanBounds;
        float s = _scale;
        float eased = t >= 1 ? 1 : 1 - MathF.Pow(1 - t, 2.2f); // quick start, soft landing
        float y = b.Height * eased;
        _scanWin.Paint(b, 255, g =>
        {
            // What the line has passed lights up, then fades.
            foreach (var it in _scanItems)
            {
                var r = new RectangleF(it.X - b.X, it.Y - b.Y, it.Width, it.Height);
                if (r.Top > y || r.Width < 6 || r.Height < 6) continue;
                float since = (y - r.Top) / b.Height * ScanMs + Math.Max(0, t - 1) * ScanMs;
                float a = Math.Clamp(1 - since / 520f, 0, 1);
                if (a <= 0.02f) continue;
                using var fill = new SolidBrush(Color.FromArgb((int)(26 * a), Mint));
                g.FillRectangle(fill, r);
                using var pen = new Pen(Color.FromArgb((int)(230 * a), Mint), 1.4f * s);
                Brackets(g, r, Math.Min(10 * s, Math.Min(r.Width, r.Height) / 2.2f), pen);
            }
            if (t < 1)
            {
                // The beam: a glow trailing above a bright line.
                float trail = 90 * s;
                using var glow = new LinearGradientBrush(new RectangleF(0, y - trail, b.Width, trail + 1), Color.FromArgb(0, Violet), Color.FromArgb(70, Violet), 90f);
                g.FillRectangle(glow, 0, y - trail, b.Width, trail);
                using var line = new Pen(Color.FromArgb(235, 255, 255, 255), 1.6f * s);
                g.DrawLine(line, 0, y, b.Width, y);
                using var halo = new Pen(Color.FromArgb(90, Mint), 5f * s);
                g.DrawLine(halo, 0, y, b.Width, y);
            }
        });
    }

    /// <summary>Four corner marks around a box, the way a targeting display frames things.</summary>
    static void Brackets(Graphics g, RectangleF r, float len, Pen pen)
    {
        g.DrawLines(pen, [new PointF(r.Left, r.Top + len), new PointF(r.Left, r.Top), new PointF(r.Left + len, r.Top)]);
        g.DrawLines(pen, [new PointF(r.Right - len, r.Top), new PointF(r.Right, r.Top), new PointF(r.Right, r.Top + len)]);
        g.DrawLines(pen, [new PointF(r.Right, r.Bottom - len), new PointF(r.Right, r.Bottom), new PointF(r.Right - len, r.Bottom)]);
        g.DrawLines(pen, [new PointF(r.Left + len, r.Bottom), new PointF(r.Left, r.Bottom), new PointF(r.Left, r.Bottom - len)]);
    }

    // ── target lock ─────────────────────────────────────────────────────────

    void DrawLocks(long now)
    {
        for (int i = _locks.Count - 1; i >= 0; i--)
        {
            var (win, rect, label, born) = _locks[i];
            float age = now - born;
            if (age > 1150) { win.Hide(); win.Dispose(); _locks.RemoveAt(i); continue; }
            float s = _scale;
            int reach = (int)(54 * s), top = (int)(30 * s);
            var area = Rectangle.FromLTRB(rect.Left - reach, rect.Top - reach - top, rect.Right + reach, rect.Bottom + reach);
            float close = Math.Min(1f, age / 170f);              // brackets fly in
            float eased = 1 - MathF.Pow(1 - close, 3);
            float fade = age < 760 ? 1f : Math.Max(0f, 1 - (age - 760) / 390f);
            win.Paint(area, (byte)(255 * fade), g =>
            {
                g.TranslateTransform(rect.Left - area.Left, rect.Top - area.Top);
                float gap = (1 - eased) * 44 * s + 4 * s + MathF.Sin(age / 90f) * 1.2f * s * close; // settles, then breathes
                var box = new RectangleF(-gap, -gap, rect.Width + 2 * gap, rect.Height + 2 * gap);
                using var soft = new Pen(Color.FromArgb(70, Violet), 5f * s);
                using var hard = new Pen(Color.FromArgb(245, 255, 255, 255), 1.8f * s) { StartCap = LineCap.Round, EndCap = LineCap.Round };
                float len = Math.Clamp(Math.Min(box.Width, box.Height) / 3f, 8 * s, 18 * s);
                Brackets(g, box, len, soft);
                Brackets(g, box, len, hard);
                // Hairlines running out from the middle of each side.
                using var hair = new Pen(Color.FromArgb((int)(150 * eased), Mint), 1f * s);
                float cx = rect.Width / 2f, cy = rect.Height / 2f, out_ = 30 * s * eased;
                g.DrawLine(hair, cx, box.Top - 4 * s, cx, box.Top - 4 * s - out_);
                g.DrawLine(hair, cx, box.Bottom + 4 * s, cx, box.Bottom + 4 * s + out_);
                g.DrawLine(hair, box.Left - 4 * s, cy, box.Left - 4 * s - out_, cy);
                g.DrawLine(hair, box.Right + 4 * s, cy, box.Right + 4 * s + out_, cy);
                // Its name, on a small plate above.
                if (label.Length > 0 && close >= 1)
                {
                    using var font = new Font("Consolas", 11.5f * s, FontStyle.Regular, GraphicsUnit.Pixel);
                    var text = label.Length > 34 ? label[..34] + "…" : label;
                    var size = g.MeasureString(text, font);
                    var plate = new RectangleF(Math.Max(-reach + 2, cx - size.Width / 2 - 7 * s), box.Top - 6 * s - size.Height - 6 * s, size.Width + 14 * s, size.Height + 5 * s);
                    using var path = Rounded(plate, 5 * s);
                    using var back = new SolidBrush(Color.FromArgb(225, 0x12, 0x12, 0x17));
                    using var edge = new Pen(Color.FromArgb(120, Mint), 1f * s);
                    g.FillPath(back, path);
                    g.DrawPath(edge, path);
                    using var ink = new SolidBrush(Color.FromArgb(240, 255, 255, 255));
                    g.DrawString(text, font, ink, plate.X + 7 * s, plate.Y + 2.5f * s);
                }
            });
        }
    }

    const float LookMs = 900f;

    void DrawLook(long now)
    {
        if (_lookStart < 0) return;
        float t = (now - _lookStart) / LookMs;
        if (t >= 1) { _lookStart = -1; _lookWin.Hide(); return; }
        var b = _lookBounds;
        float s = _scale;
        float eased = 1 - MathF.Pow(1 - t, 2.4f);
        float band = Math.Min(260 * s, b.Height * 0.4f);
        float y = -band + (b.Height + band) * eased;
        float fade = MathF.Sin(MathF.PI * Math.Min(1, t * 1.15f)); // in, then out
        _lookWin.Paint(b, (byte)(255 * fade), g =>
        {
            // A wide, faint wash of the aura's colours, brightest along its leading edge.
            using var wash = new LinearGradientBrush(new RectangleF(0, y - 1, b.Width, band + 2), Color.FromArgb(0, Violet), Color.FromArgb(46, Violet), 90f);
            wash.InterpolationColors = new ColorBlend
            {
                Colors = [Color.FromArgb(0, Violet), Color.FromArgb(22, Violet), Color.FromArgb(40, Mint), Color.FromArgb(0, Mint)],
                Positions = [0f, 0.55f, 0.92f, 1f],
            };
            g.FillRectangle(wash, 0, y, b.Width, band);
            using var edge = new LinearGradientBrush(new RectangleF(0, 0, b.Width, 2), Color.FromArgb(0, Mint), Color.FromArgb(0, Mint), 0f);
            edge.InterpolationColors = new ColorBlend
            {
                Colors = [Color.FromArgb(0, Mint), Color.FromArgb(150, Mint), Color.FromArgb(150, Violet), Color.FromArgb(0, Violet)],
                Positions = [0f, 0.3f, 0.7f, 1f],
            };
            g.FillRectangle(edge, 0, y + band * 0.92f, b.Width, Math.Max(1f, 1.2f * s));
        });
    }

    void DrawAims(long now)
    {
        for (int i = _aims.Count - 1; i >= 0; i--)
        {
            var (win, at, born) = _aims[i];
            float t = (now - born) / 240f;
            if (t >= 1) { win.Hide(); win.Dispose(); _aims.RemoveAt(i); continue; }
            int size = (int)(150 * _scale);
            float eased = 1 - MathF.Pow(1 - t, 3);
            win.Paint(new Rectangle(at.X - size / 2, at.Y - size / 2, size, size), 255, g =>
            {
                float r = size * (0.46f - 0.38f * eased), c = size / 2f;
                using var glow = new Pen(Color.FromArgb((int)(60 * eased), Violet), 6f * _scale);
                using var ring = new Pen(Color.FromArgb((int)(210 * eased), 255, 255, 255), 1.4f * _scale);
                g.DrawEllipse(glow, c - r, c - r, r * 2, r * 2);
                g.DrawEllipse(ring, c - r, c - r, r * 2, r * 2);
            });
        }
    }

    // ── aura ────────────────────────────────────────────────────────────────

    void DrawAura(long now)
    {
        if (_target == IntPtr.Zero || !Native.GetWindowRect(_target, out var r) || !Native.IsWindowVisible(_target) || Native.IsIconic(_target))
        {
            foreach (var e in _edges) e.Hide();
            return;
        }
        var screen = Screen.FromHandle(_target);
        _scale = Native.DpiFor(_target) / 96f;
        // A maximised window hangs a few pixels off-screen: keep the light on the glass.
        _bounds = Rectangle.Intersect(Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom), screen.Bounds);
        if (_bounds.Width < 80 || _bounds.Height < 80) { foreach (var e in _edges) e.Hide(); return; }

        // Fade in over 250 ms, out over 300 ms.
        float fade = Math.Min(1f, (now - _auraShownAt) / 250f);
        if (now > _auraHideAt) fade = Math.Max(0f, 1f - (now - _auraHideAt) / 300f);
        byte alpha = (byte)(255 * fade);

        int t = (int)(16 * _scale);
        int w = _bounds.Width, h = _bounds.Height;
        Rectangle[] strips =
        [
            new(_bounds.X, _bounds.Y, w, t), new(_bounds.X, _bounds.Bottom - t, w, t),
            new(_bounds.X, _bounds.Y + t, t, h - 2 * t), new(_bounds.Right - t, _bounds.Y + t, t, h - 2 * t),
        ];
        float phase = now % 9000 / 9000f; // the colours take 9 s to go round
        float comet = now % 3600 / 3600f; // the comet, 3.6 s
        for (int i = 0; i < 4; i++)
        {
            var strip = strips[i];
            // Each strip paints the same picture, shifted: together they make one frame.
            _edges[i].Paint(strip, alpha, g =>
            {
                g.TranslateTransform(_bounds.X - strip.X, _bounds.Y - strip.Y);
                AuraScene(g, w, h, phase, comet);
            });
        }
    }

    void AuraScene(Graphics g, int w, int h, float phase, float comet)
    {
        float inset = 2 * _scale, radius = 11 * _scale;
        using var path = Rounded(new RectangleF(inset, inset, w - 2 * inset, h - 2 * inset), radius);
        float[] widths = [6, 3.6f, 2, 1f]; // half the phone's numbers: a monitor's pixels are about twice the size of a phone's
        int[] alphas = [28, 46, 80, 235];
        for (int i = 0; i < widths.Length; i++)
        {
            using var brush = new LinearGradientBrush(new RectangleF(0, 0, w, h), Color.Black, Color.Black, phase * 360f);
            brush.InterpolationColors = new ColorBlend
            {
                Colors = [A(alphas[i], Violet), A(alphas[i], Mint), A(alphas[i], Gold), A(alphas[i], Rose), A(alphas[i], Violet)],
                Positions = [0f, 0.25f, 0.5f, 0.75f, 1f],
            };
            using var pen = new Pen(brush, widths[i] * _scale) { LineJoin = LineJoin.Round };
            g.DrawPath(pen, path);
        }
        // HUD corner marks, just inside the light.
        using (var mark = new Pen(Color.FromArgb(210, 255, 255, 255), 1.5f * _scale) { StartCap = LineCap.Round, EndCap = LineCap.Round })
            Brackets(g, new RectangleF(7 * _scale, 7 * _scale, w - 14 * _scale, h - 14 * _scale), 20 * _scale, mark);
        // The comet: a short bright stroke with a fading tail, running the edge.
        using var flat = (GraphicsPath)path.Clone();
        flat.Flatten(null, 0.5f);
        var pts = flat.PathPoints;
        if (pts.Length < 2) return;
        var lens = new float[pts.Length];
        float total = 0;
        for (int i = 0; i < pts.Length; i++)
        {
            var a = pts[i];
            var b = pts[(i + 1) % pts.Length];
            total += lens[i] = MathF.Sqrt((b.X - a.X) * (b.X - a.X) + (b.Y - a.Y) * (b.Y - a.Y));
        }
        PointF At(float d)
        {
            d = (d % total + total) % total;
            for (int i = 0; i < pts.Length; i++)
            {
                if (d <= lens[i] && lens[i] > 0)
                {
                    var a = pts[i];
                    var b = pts[(i + 1) % pts.Length];
                    return new PointF(a.X + (b.X - a.X) * d / lens[i], a.Y + (b.Y - a.Y) * d / lens[i]);
                }
                d -= lens[i];
            }
            return pts[0];
        }
        float head = comet * total, step = 5 * _scale;
        for (int i = 0; i < 26; i++)
        {
            using var pen = new Pen(Color.FromArgb((int)(240 * (1 - i / 26f)), Color.White), 1.4f * _scale) { StartCap = LineCap.Round, EndCap = LineCap.Round };
            g.DrawLine(pen, At(head - i * step), At(head - (i + 1) * step));
        }
    }

    static Color A(int alpha, Color c) => Color.FromArgb(alpha, c);

    static GraphicsPath Rounded(RectangleF r, float radius)
    {
        float d = radius * 2;
        var p = new GraphicsPath();
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    // ── island ──────────────────────────────────────────────────────────────

    void DrawIsland(long now)
    {
        var screen = _target != IntPtr.Zero ? Screen.FromHandle(_target) : Screen.PrimaryScreen!;
        float s = _scale = (_target != IntPtr.Zero ? Native.DpiFor(_target) : 96) / 96f;
        using var font = new Font("Segoe UI", 14f * s, FontStyle.Regular, GraphicsUnit.Pixel);
        var label = _label.Length > 110 ? _label[..110] + "…" : _label;
        // Mission clock and step count, in small mono type after the words.
        var elapsed = TimeSpan.FromMilliseconds(Math.Max(0, (_state == State.Working ? now : _auraHideAt == long.MaxValue ? now : _auraHideAt - 1400) - _batchStart));
        var meta = (_steps > 1 ? $"{_step:00}/{_steps:00}  " : "") + $"{(int)elapsed.TotalMinutes}:{elapsed.Seconds:00}";
        using var metaFont = new Font("Consolas", 11.5f * s, FontStyle.Regular, GraphicsUnit.Pixel);
        int metaW = TextRenderer.MeasureText(meta, metaFont).Width + (int)(16 * s);
        int bars = (int)(26 * s); // the little equaliser
        int textW = TextRenderer.MeasureText(label, font).Width + metaW + bars;
        int h = (int)(50 * s), orb = (int)(34 * s), pad = (int)(8 * s), x = (int)(32 * s);
        int w = pad + orb + (int)(10 * s) + textW + (int)(10 * s) + x + pad;
        int margin = (int)(14 * s); // room for the soft shadow
        var rect = new Rectangle(screen.WorkingArea.X + (screen.WorkingArea.Width - w) / 2 - margin, screen.WorkingArea.Y + (int)(10 * s) - margin / 2, w + 2 * margin, h + 2 * margin);
        _closeBox = new Rectangle(margin + w - pad - x, margin + (h - x) / 2, x, x);
        var accent = _state switch { State.Working => Color.FromArgb(0xAE, 0x9F, 0xFF), State.Done => Color.FromArgb(0x7C, 0xF2, 0xC0), _ => Color.FromArgb(0xFF, 0x6A, 0x88) };
        float angle = _state == State.Working ? now % 1600 / 1600f * MathF.PI * 2 : 0.6f;

        _island.Paint(rect, 255, g =>
        {
            g.TranslateTransform(margin, margin);
            // Shadow, then the pill.
            for (int i = 6; i >= 1; i--)
            {
                using var sh = Rounded(new RectangleF(-i, -i + 3 * s, w + 2 * i, h + 2 * i), h / 2f + i);
                using var sb = new SolidBrush(Color.FromArgb(10, 0, 0, 0));
                g.FillPath(sb, sh);
            }
            using (var pill = Rounded(new RectangleF(0, 0, w, h), h / 2f))
            {
                using var fill = new SolidBrush(Color.FromArgb(0xF2, 0x12, 0x12, 0x17));
                using var line = new Pen(Color.FromArgb(0x33, 255, 255, 255), Math.Max(1f, s));
                g.FillPath(fill, pill);
                g.DrawPath(line, pill);
            }
            Orb(g, new RectangleF(pad, (h - orb) / 2f, orb, orb), accent, angle);
            using (var white = new SolidBrush(Color.White))
                g.DrawString(label, font, white, pad + orb + 10 * s, (h - font.GetHeight(g)) / 2f);
            float mx = w - pad - x - 8 * s - metaW - bars + 16 * s;
            using (var faint = new SolidBrush(Color.FromArgb(150, 255, 255, 255)))
                g.DrawString(meta, metaFont, faint, mx + bars, (h - metaFont.GetHeight(g)) / 2f);
            // Five bars that dance while it works and lie flat when it's done.
            for (int i = 0; i < 5; i++)
            {
                float lvl = _state == State.Working ? 0.3f + 0.7f * MathF.Abs(MathF.Sin(now / 170f + i * 1.3f) * MathF.Cos(now / 310f + i * 0.7f)) : 0.18f;
                float bh = 16 * s * lvl, bw = 2.2f * s;
                using var bar = new SolidBrush(Color.FromArgb(220, accent));
                g.FillRectangle(bar, mx + i * 4.2f * s, h / 2f - bh / 2, bw, bh);
            }
            // ✕
            var c = new RectangleF(w - pad - x, (h - x) / 2f, x, x);
            using (var disc = new SolidBrush(Color.FromArgb(0x1F, 255, 255, 255))) g.FillEllipse(disc, c);
            using var cross = new Pen(Color.FromArgb(0xCC, 255, 255, 255), 1.6f * s) { StartCap = LineCap.Round, EndCap = LineCap.Round };
            float k = x * 0.16f, cx = c.X + c.Width / 2, cy = c.Y + c.Height / 2;
            g.DrawLine(cross, cx - k, cy - k, cx + k, cy + k);
            g.DrawLine(cross, cx - k, cy + k, cx + k, cy - k);
        });
    }

    /// <summary>A tiny Pasiphae: a lit moon with a dot running along a tilted orbit.</summary>
    static void Orb(Graphics g, RectangleF box, Color accent, float angle)
    {
        float w = box.Width, cx = box.X + w / 2, cy = box.Y + w / 2, r = w * 0.22f;
        using (var glowPath = new GraphicsPath())
        {
            glowPath.AddEllipse(box);
            using var glow = new PathGradientBrush(glowPath) { CenterColor = Color.FromArgb(0x66, accent), SurroundColors = [Color.FromArgb(0, accent)] };
            g.FillPath(glow, glowPath);
        }
        var state = g.Save();
        g.TranslateTransform(cx, cy);
        g.RotateTransform(-22f);
        float ax = w * 0.44f, ay = w * 0.15f;
        float dx = MathF.Cos(angle) * ax, dy = MathF.Sin(angle) * ay;
        bool behind = MathF.Sin(angle) < 0; // the far half of the orbit passes behind the moon
        using var orbit = new Pen(Color.FromArgb(0x99, accent), w * 0.035f);
        using var dot = new SolidBrush(Color.White);
        void Moon()
        {
            using var moonPath = new GraphicsPath();
            moonPath.AddEllipse(-r, -r, 2 * r, 2 * r);
            using var moon = new PathGradientBrush(moonPath) { CenterPoint = new PointF(-r * 0.4f, -r * 0.4f), CenterColor = Color.White, SurroundColors = [accent] };
            g.FillPath(moon, moonPath);
        }
        g.DrawEllipse(orbit, -ax, -ay, 2 * ax, 2 * ay);
        if (behind) g.FillEllipse(dot, dx - w * 0.06f, dy - w * 0.06f, w * 0.12f, w * 0.12f);
        Moon();
        if (!behind) g.FillEllipse(dot, dx - w * 0.06f, dy - w * 0.06f, w * 0.12f, w * 0.12f);
        g.Restore(state);
    }

    public void Dispose()
    {
        _tick.Dispose();
        foreach (var e in _edges) e.Dispose();
        _island.Dispose();
        foreach (var r in _ripples) r.Win.Dispose();
        foreach (var l in _locks) l.Win.Dispose();
        _scanWin.Dispose();
        foreach (var a in _aims) a.Win.Dispose();
        _lookWin.Dispose();
    }

    /// <summary>
    /// A borderless window whose every pixel has its own transparency (so glows
    /// and rounded shapes blend with whatever is behind). Never takes focus.
    /// </summary>
    sealed class Layer(bool clickThrough) : Form
    {
        Bitmap? _bmp;
        bool _complained;
        bool _through = clickThrough;
        public event Action<Point>? Clicked;

        protected override bool ShowWithoutActivation => true;

        protected override CreateParams CreateParams
        {
            get
            {
                var cp = base.CreateParams;
                cp.Style = unchecked((int)0x80000000); // WS_POPUP
                cp.ExStyle |= 0x80000 | 0x80 | 0x08000000 | 0x8 | (_through ? 0x20 : 0); // layered, tool window, no-activate, topmost, (transparent to clicks)
                return cp;
            }
        }

        public void SetClickThrough(bool on)
        {
            if (_through == on || !IsHandleCreated) { _through = on; return; }
            _through = on;
            int ex = GetWindowLong(Handle, -20);
            SetWindowLong(Handle, -20, on ? ex | 0x20 : ex & ~0x20);
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == 0x0021) { m.Result = 3; return; } // WM_MOUSEACTIVATE → MA_NOACTIVATE
            if (m.Msg == 0x0202) Clicked?.Invoke(new Point((short)(m.LParam.ToInt64() & 0xFFFF), (short)((m.LParam.ToInt64() >> 16) & 0xFFFF)));
            base.WndProc(ref m);
        }

        /// <summary>Draws a frame and puts it on screen at <paramref name="where"/>.</summary>
        public void Paint(Rectangle where, byte alpha, Action<Graphics> draw)
        {
            if (where.Width <= 0 || where.Height <= 0) return;
            if (_bmp == null || _bmp.Width != where.Width || _bmp.Height != where.Height)
            {
                _bmp?.Dispose();
                _bmp = new Bitmap(where.Width, where.Height, System.Drawing.Imaging.PixelFormat.Format32bppPArgb);
            }
            using (var g = Graphics.FromImage(_bmp))
            {
                g.Clear(Color.Transparent);
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
                draw(g);
            }
            if (!IsHandleCreated) CreateHandle();
            IntPtr screen = GetDC(IntPtr.Zero), mem = CreateCompatibleDC(screen), hbmp = _bmp.GetHbitmap(Color.FromArgb(0)), old = SelectObject(mem, hbmp);
            try
            {
                var size = new SIZE { cx = where.Width, cy = where.Height };
                var src = new POINT();
                var dst = new POINT { x = where.X, y = where.Y };
                var blend = new BLENDFUNCTION { BlendOp = 0, SourceConstantAlpha = alpha, AlphaFormat = 1 };
                if (!UpdateLayeredWindow(Handle, screen, ref dst, ref size, mem, ref src, 0, ref blend, 2) && !_complained)
                {
                    _complained = true;
                    Store.Audit("overlay", "Pasiphae", false, $"UpdateLayeredWindow failed ({Marshal.GetLastWin32Error()}) at {where}");
                }
            }
            finally
            {
                SelectObject(mem, old);
                DeleteObject(hbmp);
                DeleteDC(mem);
                ReleaseDC(IntPtr.Zero, screen);
            }
            if (!Visible) ShowWindow(Handle, 4); // SW_SHOWNOACTIVATE
        }

        public new void Hide()
        {
            if (IsHandleCreated) ShowWindow(Handle, 0);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) _bmp?.Dispose();
            base.Dispose(disposing);
        }

        [StructLayout(LayoutKind.Sequential)] struct POINT { public int x, y; }
        [StructLayout(LayoutKind.Sequential)] struct SIZE { public int cx, cy; }
        [StructLayout(LayoutKind.Sequential, Pack = 1)] struct BLENDFUNCTION { public byte BlendOp, BlendFlags, SourceConstantAlpha, AlphaFormat; }

        [DllImport("user32.dll", SetLastError = true)] static extern bool UpdateLayeredWindow(IntPtr hwnd, IntPtr dst, ref POINT pos, ref SIZE size, IntPtr src, ref POINT srcPos, int key, ref BLENDFUNCTION blend, int flags);
        [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr hwnd);
        [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr hwnd, IntPtr dc);
        [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr hwnd, int cmd);
        [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr hwnd, int index);
        [DllImport("user32.dll")] static extern int SetWindowLong(IntPtr hwnd, int index, int value);
        [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
        [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr obj);
        [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr obj);
        [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
    }
}
