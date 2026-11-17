using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Pasiphae.Pc;

/// <summary>
/// Makes the summon screen appear the instant you press the hotkey.
/// Starting a program takes a couple of seconds, so the summon screen is kept
/// loaded but hidden. It waits on the engine ("tell me when I'm wanted"); the
/// hotkey answers that wait, the screen draws itself, and the engine puts it
/// in front. Hidden, it does nothing: no microphone, no drawing.
/// </summary>
sealed class Summoner(string exe)
{
    const string Title = "Pasiphae Summon";

    readonly object _lock = new();
    TaskCompletionSource<string?>? _waiter; // the hidden screen, waiting to be wanted
    string? _pending;                        // wanted before the screen was ready to hear it
    bool _wanted;
    Rectangle _screen;
    Process? _process;
    long _lastTrigger;

    /// <summary>Loads the hidden screen so the first press is as fast as the rest.</summary>
    public void Warm()
    {
        lock (_lock)
        {
            if (!File.Exists(exe) || (_process is { HasExited: false })) return;
            try
            {
                var start = new ProcessStartInfo(exe) { UseShellExecute = false };
                start.ArgumentList.Add("--summon");
                _process = Process.Start(start);
            }
            catch { }
        }
    }

    /// <summary>The hotkey was pressed.</summary>
    public void Trigger()
    {
        if (Environment.TickCount64 - _lastTrigger < 500) return; // a held key
        _lastTrigger = Environment.TickCount64;
        // Already up? Then the same key puts it away, like a toggle.
        var hwnd = FindWindow(null, Title);
        if (hwnd != IntPtr.Zero && Native.IsWindowVisible(hwnd)) { Native.ShowWindow(hwnd, 0); return; }

        _screen = Screen.FromHandle(Native.GetForegroundWindow()).Bounds;
        var backdrop = Backdrop.Capture(_screen);
        lock (_lock)
        {
            if (_waiter != null) { _waiter.TrySetResult(backdrop ?? ""); _waiter = null; }
            else { _pending = backdrop ?? ""; _wanted = true; }
        }
        Warm();
    }

    /// <summary>The hidden screen asks: "am I wanted?" Answers when the hotkey is pressed (or after 25 s, to ask again).</summary>
    public async Task<string?> Next()
    {
        Task<string?> wait;
        lock (_lock)
        {
            if (_wanted) { _wanted = false; var p = _pending; _pending = null; return p; }
            _waiter?.TrySetResult(null);
            _waiter = new TaskCompletionSource<string?>(TaskCreationOptions.RunContinuationsAsynchronously);
            wait = _waiter.Task;
        }
        var done = await Task.WhenAny(wait, Task.Delay(25_000));
        return done == wait ? await wait : null;
    }

    /// <summary>The screen has drawn itself: put it over the monitor you're on, in front, with the keyboard.</summary>
    public void Show()
    {
        var hwnd = FindWindow(null, Title);
        if (hwnd == IntPtr.Zero) return;
        SetWindowPos(hwnd, new IntPtr(-1), _screen.X, _screen.Y, _screen.Width, _screen.Height, 0x0040); // topmost, show
        Native.Focus(hwnd);
    }

    public void Stop()
    {
        try { if (_process is { HasExited: false }) _process.Kill(); } catch { }
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindow(string? cls, string title);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int w, int h, uint flags);
}
