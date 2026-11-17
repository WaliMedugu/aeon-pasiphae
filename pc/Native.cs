using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace Pasiphae.Pc;

/// <summary>The handful of Win32 calls Pasiphae needs: windows, mouse, keyboard.</summary>
static class Native
{
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll", EntryPoint = "GetDpiForWindow")] static extern uint GetDpiForWindow(IntPtr hWnd);

    /// <summary>The scale of the screen a window is on (96 = 100%).</summary>
    public static float DpiFor(IntPtr hWnd)
    {
        try { var d = GetDpiForWindow(hWnd); return d == 0 ? 96 : d; } catch { return 96; }
    }
    [DllImport("user32.dll", EntryPoint = "IsWindow")] public static extern bool Exists(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int max);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr hWnd, int index);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int size);
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO info);
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint mods, uint vk);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("user32.dll")] static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr desktop);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr icon);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr hWnd, int attr, out int value, int size);

    delegate bool EnumProc(IntPtr hWnd, IntPtr l);

    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public InputUnion U; }
    [StructLayout(LayoutKind.Explicit)] struct InputUnion { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr extra; }

    const uint KEYUP = 0x0002, UNICODE = 0x0004, EXTENDED = 0x0001;
    const uint LEFTDOWN = 0x0002, LEFTUP = 0x0004, RIGHTDOWN = 0x0008, RIGHTUP = 0x0010, WHEEL = 0x0800, HWHEEL = 0x1000;

    /// <summary>When Pasiphae last moved the mouse or pressed a key, so it can tell its own input from yours.</summary>
    static long _lastInject;

    static void Send(params INPUT[] inputs)
    {
        SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>());
        Interlocked.Exchange(ref _lastInject, Environment.TickCount64);
    }

    /// <summary>You touched the mouse or keyboard in the last <paramref name="ms"/> (not Pasiphae).</summary>
    public static bool UserActive(int ms = 1200)
    {
        var info = new LASTINPUTINFO { cbSize = (uint)Marshal.SizeOf<LASTINPUTINFO>() };
        if (!GetLastInputInfo(ref info)) return false;
        long last = Environment.TickCount64 - unchecked((uint)Environment.TickCount - info.dwTime);
        return Environment.TickCount64 - last < ms && last > Interlocked.Read(ref _lastInject) + 120;
    }

    public static void Click(int x, int y, bool right = false, bool twice = false)
    {
        SetCursorPos(x, y);
        Interlocked.Exchange(ref _lastInject, Environment.TickCount64);
        Thread.Sleep(40);
        for (int i = 0; i < (twice ? 2 : 1); i++)
        {
            Send(Mouse(right ? RIGHTDOWN : LEFTDOWN), Mouse(right ? RIGHTUP : LEFTUP));
            if (twice) Thread.Sleep(60);
        }
    }

    public static void Wheel(int x, int y, int notches, bool horizontal = false)
    {
        SetCursorPos(x, y);
        Thread.Sleep(30);
        Send(new INPUT { type = 0, U = new InputUnion { mi = new MOUSEINPUT { dwFlags = horizontal ? HWHEEL : WHEEL, mouseData = unchecked((uint)(notches * 120)) } } });
    }

    static INPUT Mouse(uint flags) => new() { type = 0, U = new InputUnion { mi = new MOUSEINPUT { dwFlags = flags } } };
    static INPUT Key(ushort vk, bool up) => new() { type = 1, U = new InputUnion { ki = new KEYBDINPUT { wVk = vk, dwFlags = (up ? KEYUP : 0) | (IsExtended(vk) ? EXTENDED : 0) } } };
    static INPUT Char(char c, bool up) => new() { type = 1, U = new InputUnion { ki = new KEYBDINPUT { wScan = c, dwFlags = UNICODE | (up ? KEYUP : 0) } } };
    static bool IsExtended(ushort vk) => vk is >= 0x21 and <= 0x2E or 0x5B or 0x5C; // arrows, home/end, ins/del, win

    /// <summary>
    /// Types text as Unicode, so any language and layout works. A line break is
    /// Shift+Enter (never "send"). One character at a time with a breath between:
    /// sent in a burst, Windows' text services mix the characters up.
    /// </summary>
    public static void TypeText(string text, int pauseMs = 2)
    {
        foreach (var c in text.Replace("\r\n", "\n"))
        {
            if (c == '\n') { Chord(0x10, 0x0D); Thread.Sleep(90); continue; }
            Send(Char(c, false), Char(c, true));
            Thread.Sleep(pauseMs);
        }
    }

    /// <summary>Presses keys together: modifiers down, key down/up, modifiers up.</summary>
    public static void Chord(params ushort[] vks)
    {
        foreach (var vk in vks) Send(Key(vk, false));
        Thread.Sleep(25);
        foreach (var vk in vks.Reverse()) Send(Key(vk, true));
    }

    // ── windows ─────────────────────────────────────────────────────────────

    public static string Title(IntPtr hWnd)
    {
        var sb = new StringBuilder(512);
        GetWindowText(hWnd, sb, sb.Capacity);
        return sb.ToString();
    }

    /// <summary>The program a window belongs to ("chrome"), or "" if it can't be read.</summary>
    public static string App(IntPtr hWnd)
    {
        GetWindowThreadProcessId(hWnd, out var pid);
        try { return Process.GetProcessById((int)pid).ProcessName; } catch { return ""; }
    }

    /// <summary>Windows you'd see on the taskbar: visible, titled, not tool windows, not hidden by Windows.</summary>
    public static List<(IntPtr Hwnd, string Title, string App)> Windows()
    {
        var list = new List<(IntPtr, string, string)>();
        EnumWindows((h, _) =>
        {
            if (!IsWindowVisible(h)) return true;
            var title = Title(h);
            if (title.Length == 0) return true;
            if ((GetWindowLong(h, -20) & 0x80) != 0) return true; // WS_EX_TOOLWINDOW
            if (DwmGetWindowAttribute(h, 14, out int cloaked, sizeof(int)) == 0 && cloaked != 0) return true;
            var app = App(h);
            if (app is "TextInputHost" or "ApplicationFrameHost" && title == "Windows Input Experience") return true;
            if (title == "Program Manager") return true;
            list.Add((h, title, app));
            return true;
        }, IntPtr.Zero);
        return list;
    }

    /// <summary>Brings a window to the front. Windows only allows this right after input, so tap Alt first.</summary>
    public static bool Focus(IntPtr hWnd)
    {
        if (IsIconic(hWnd)) ShowWindow(hWnd, 9); // SW_RESTORE
        if (GetForegroundWindow() == hWnd) return true;
        Send(Key(0x12, false), Key(0x12, true));
        SetForegroundWindow(hWnd);
        for (int i = 0; i < 10 && GetForegroundWindow() != hWnd; i++) Thread.Sleep(50);
        return GetForegroundWindow() == hWnd;
    }

    /// <summary>The lock screen (or a UAC prompt) is up: nothing can be seen or touched.</summary>
    public static bool Locked()
    {
        var d = OpenInputDesktop(0, false, 0x0100);
        if (d == IntPtr.Zero) return true;
        CloseDesktop(d);
        return App(GetForegroundWindow()).Equals("LockApp", StringComparison.OrdinalIgnoreCase);
    }

    // ── key names ───────────────────────────────────────────────────────────

    static readonly Dictionary<string, ushort> Keys = new(StringComparer.OrdinalIgnoreCase)
    {
        ["ctrl"] = 0x11, ["control"] = 0x11, ["shift"] = 0x10, ["alt"] = 0x12, ["win"] = 0x5B, ["windows"] = 0x5B,
        ["enter"] = 0x0D, ["return"] = 0x0D, ["tab"] = 0x09, ["esc"] = 0x1B, ["escape"] = 0x1B, ["space"] = 0x20,
        ["backspace"] = 0x08, ["delete"] = 0x2E, ["del"] = 0x2E, ["insert"] = 0x2D, ["home"] = 0x24, ["end"] = 0x23,
        ["pageup"] = 0x21, ["pagedown"] = 0x22, ["up"] = 0x26, ["down"] = 0x28, ["left"] = 0x25, ["right"] = 0x27,
        ["plus"] = 0xBB, ["minus"] = 0xBD, ["comma"] = 0xBC, ["period"] = 0xBE, ["slash"] = 0xBF,
    };

    /// <summary>"ctrl+shift+t" → key codes, or null if a name isn't known.</summary>
    public static ushort[]? ParseKeys(string combo)
    {
        var out_ = new List<ushort>();
        foreach (var raw in combo.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            if (Keys.TryGetValue(raw, out var vk)) out_.Add(vk);
            else if (raw.Length == 1 && char.IsLetterOrDigit(raw[0])) out_.Add(char.ToUpperInvariant(raw[0]));
            else if (raw.Length is 2 or 3 && (raw[0] is 'f' or 'F') && int.TryParse(raw[1..], out var n) && n is >= 1 and <= 12) out_.Add((ushort)(0x6F + n));
            else return null;
        }
        return out_.Count == 0 ? null : out_.ToArray();
    }
}
