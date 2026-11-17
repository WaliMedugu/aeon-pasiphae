using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Text;
using FlaUI.Core;
using FlaUI.Core.AutomationElements;
using FlaUI.Core.Definitions;
using FlaUI.UIA3;

namespace Pasiphae.Pc;

/// <summary>One thing on screen Pasiphae can point at: its number, what it is, where it is.</summary>
sealed record Item(int Ref, string Kind, string Name, Rectangle Rect, bool Password, bool Editable);

/// <summary>The focused window as the model sees it: numbered lines, plus where each number is.</summary>
sealed class Snapshot
{
    public IntPtr Hwnd;
    public string Title = "";
    public string App = "";
    public Rectangle Bounds;
    public bool Blocked;
    public List<Item> Items = [];
    public string Text = "";

    public bool Has(string text) => Text.Contains(text, StringComparison.OrdinalIgnoreCase);
}

/// <summary>
/// Reads the focused window through Windows UI Automation (the same interface
/// screen readers use) and turns it into short numbered lines. Words, not
/// pixels: it's fast, cheap for the model to read, and works at any zoom.
/// </summary>
sealed class ScreenReader : IDisposable
{
    const int MaxLines = 320;
    readonly UIA3Automation _uia = new();

    public ScreenReader()
    {
        _uia.ConnectionTimeout = TimeSpan.FromSeconds(4);
        _uia.TransactionTimeout = TimeSpan.FromSeconds(6);
    }

    static readonly HashSet<ControlType> Pointable =
    [
        ControlType.Button, ControlType.Hyperlink, ControlType.Edit, ControlType.CheckBox, ControlType.RadioButton,
        ControlType.ComboBox, ControlType.ListItem, ControlType.MenuItem, ControlType.TabItem, ControlType.TreeItem,
        ControlType.DataItem, ControlType.SplitButton, ControlType.Slider, ControlType.Spinner, ControlType.Document,
        ControlType.HeaderItem,
    ];

    public Snapshot Read()
    {
        var hwnd = Native.GetForegroundWindow();
        var snap = new Snapshot { Hwnd = hwnd, Title = Native.Title(hwnd), App = Native.App(hwnd) };
        if (Native.GetWindowRect(hwnd, out var r)) snap.Bounds = Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom);
        var sb = new StringBuilder();
        sb.Append("Window: \"").Append(Clip(snap.Title, 80)).Append("\" · ").Append(snap.App).Append('\n');

        if (Safety.IsBlocked(snap.App))
        {
            snap.Blocked = true;
            sb.Append($"(Off-limits: Pasiphae can't see or use {snap.App}. Switch windows with focus or open_app.)\n");
        }
        else if (hwnd != IntPtr.Zero)
        {
            try { Walk(snap, sb); }
            catch (Exception e) { sb.Append($"(This window couldn't be read: {e.GetType().Name} {e.Message}. Try pc_observe with screenshot.)\n"); }
        }

        var others = Native.Windows().Where(w => w.Hwnd != hwnd).Take(12).ToList();
        if (others.Count > 0)
        {
            sb.Append("Other windows: ");
            sb.Append(string.Join(" | ", others.Select(w => $"\"{Clip(w.Title, 40)}\"")));
            sb.Append('\n');
        }
        snap.Text = sb.ToString();
        return snap;
    }

    void Walk(Snapshot snap, StringBuilder sb)
    {
        var cache = new CacheRequest { AutomationElementMode = AutomationElementMode.Full, TreeScope = TreeScope.Element };
        var p = _uia.PropertyLibrary;
        cache.Add(p.Element.Name);
        cache.Add(p.Element.ControlType);
        cache.Add(p.Element.BoundingRectangle);
        cache.Add(p.Element.IsOffscreen);
        cache.Add(p.Element.IsEnabled);
        cache.Add(p.Element.IsPassword);
        cache.Add(p.Element.HasKeyboardFocus);
        cache.Add(p.Value.Value);
        cache.Add(p.Value.IsReadOnly);
        cache.Add(p.Toggle.ToggleState);
        cache.Add(p.SelectionItem.IsSelected);

        AutomationElement[] all;
        using (cache.Activate())
        {
            all = _uia.FromHandle(snap.Hwnd).FindAllDescendants();
        }

        int lines = 0, more = 0;
        string last = "";
        foreach (var el in all)
        {
            ControlType type;
            string name;
            Rectangle rect;
            try
            {
                if (el.Properties.IsOffscreen.ValueOrDefault) continue;
                type = el.Properties.ControlType.ValueOrDefault;
                rect = el.Properties.BoundingRectangle.ValueOrDefault;
                name = (el.Properties.Name.ValueOrDefault ?? "").Trim();
            }
            catch { continue; }
            if (rect.Width < 2 || rect.Height < 2 || !rect.IntersectsWith(snap.Bounds)) continue;

            bool pointable = Pointable.Contains(type);
            bool isText = type == ControlType.Text;
            if (!pointable && !isText) continue;

            bool password = Try(() => el.Properties.IsPassword.ValueOrDefault);
            string value = password ? "" : (Get<string>(el, p.Value.Value) ?? "").Trim();
            bool editable = type is var t && (t == ControlType.Edit || t == ControlType.Document || t == ControlType.ComboBox)
                && !Get<bool>(el, p.Value.IsReadOnly);

            if (isText)
            {
                // Labels inside buttons repeat the button's name: skip the echo.
                if (name.Length == 0 || name == last) continue;
                if (lines >= MaxLines) { more++; continue; }
                sb.Append(Clip(name, 200)).Append('\n');
                last = name;
                lines++;
                continue;
            }
            if (name.Length == 0 && value.Length == 0 && !editable) continue; // unnamed chrome: nothing to say
            // A page's own container: keep it only if it's where you type.
            if (type == ControlType.Document && !editable) continue;
            if (lines >= MaxLines) { more++; continue; }

            int n = snap.Items.Count + 1;
            snap.Items.Add(new Item(n, type.ToString(), name, rect, password, editable));
            sb.Append('[').Append(n).Append("] ").Append(type).Append(' ').Append('"').Append(Clip(name, 120)).Append('"');
            if (password) sb.Append(" (password: hidden, never typed by Pasiphae)");
            else if (value.Length > 0 && value != name) sb.Append(" = \"").Append(Clip(value, 160)).Append('"');
            if (Get<ToggleState>(el, p.Toggle.ToggleState) == ToggleState.On) sb.Append(" (on)");
            if (Get<bool>(el, p.SelectionItem.IsSelected)) sb.Append(" (selected)");
            if (Try(() => el.Properties.HasKeyboardFocus.ValueOrDefault)) sb.Append(" (focused)");
            if (!Try(() => el.Properties.IsEnabled.ValueOrDefault)) sb.Append(" (disabled)");
            sb.Append('\n');
            last = name;
            lines++;
        }
        if (more > 0) sb.Append($"… {more} more lines not shown (scroll, or be more specific).\n");
        if (lines == 0) sb.Append("(No readable controls here. Try pc_observe with screenshot.)\n");
    }

    /// <summary>A pattern property (value, checked, selected), or its default when the control doesn't have it.</summary>
    static T? Get<T>(AutomationElement el, FlaUI.Core.Identifiers.PropertyId id)
    {
        try { return el.FrameworkAutomationElement.TryGetPropertyValue<T>(id, out var v) ? v : default; } catch { return default; }
    }

    static T? Try<T>(Func<T> f)
    {
        try { return f(); } catch { return default; }
    }

    static string Clip(string s, int max)
    {
        s = s.Replace('\n', ' ').Replace('\r', ' ');
        return s.Length <= max ? s : s[..max] + "…";
    }

    /// <summary>The element that has the keyboard right now (to check before typing).</summary>
    public (string Kind, string Name, bool Password, bool Editable)? Focused()
    {
        try
        {
            var el = _uia.FocusedElement();
            if (el == null) return null;
            var type = el.Properties.ControlType.ValueOrDefault;
            // Only a real text box. A page or a pane with the keyboard is not somewhere to type.
            bool editable = type == ControlType.Edit || type == ControlType.ComboBox
                || (type == ControlType.Document && !Get<bool>(el, _uia.PropertyLibrary.Value.IsReadOnly));
            return (type.ToString(), el.Properties.Name.ValueOrDefault ?? "", el.Properties.IsPassword.ValueOrDefault, editable);
        }
        catch { return null; }
    }

    /// <summary>What's in the box that has the keyboard, or null if it can't be read.</summary>
    public string? FocusedValue()
    {
        try
        {
            var el = _uia.FocusedElement();
            if (el == null || el.Properties.IsPassword.ValueOrDefault) return null;
            return Get<string>(el, _uia.PropertyLibrary.Value.Value);
        }
        catch { return null; }
    }

    /// <summary>A picture of the focused window, small enough to send (JPEG, at most 1400 px wide).</summary>
    public static string? Screenshot(Snapshot snap)
    {
        if (snap.Blocked || snap.Bounds.Width < 10 || snap.Bounds.Height < 10) return null;
        try
        {
            var b = Rectangle.Intersect(snap.Bounds, SystemInformation.VirtualScreen);
            using var full = new Bitmap(b.Width, b.Height);
            using (var g = Graphics.FromImage(full)) g.CopyFromScreen(b.Location, Point.Empty, b.Size);
            double scale = Math.Min(1.0, 1400.0 / b.Width);
            using var small = new Bitmap((int)(b.Width * scale), (int)(b.Height * scale));
            using (var g = Graphics.FromImage(small))
            {
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.DrawImage(full, 0, 0, small.Width, small.Height);
            }
            var jpeg = ImageCodecInfo.GetImageEncoders().First(c => c.FormatID == ImageFormat.Jpeg.Guid);
            using var ep = new EncoderParameters(1);
            ep.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, 62L);
            using var ms = new MemoryStream();
            small.Save(ms, jpeg, ep);
            return Convert.ToBase64String(ms.ToArray());
        }
        catch { return null; }
    }

    public void Dispose() => _uia.Dispose();
}
