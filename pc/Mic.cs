using System.Runtime.InteropServices;

namespace Pasiphae.Pc;

/// <summary>
/// The PC's microphone, through Windows' plainest recording route (waveIn).
/// Asks for exactly what the recogniser wants: 16 kHz, mono, 16-bit. Windows'
/// audio engine converts from whatever the microphone really does, so this
/// works the same on any mic and any driver.
/// </summary>
sealed class Mic : IDisposable
{
    const int Rate = 16000, FrameBytes = 2560; // 80 ms, what the recogniser wants
    const int Buffers = 6;

    IntPtr _wave;
    readonly List<(GCHandle Data, GCHandle Header)> _buffers = [];
    readonly WaveInProc _callback; // kept alive while Windows holds it
    readonly Action<byte[]> _onFrame;
    volatile bool _running;

    public Mic(Action<byte[]> onFrame)
    {
        _onFrame = onFrame;
        _callback = OnMessage;
    }

    /// <summary>Opens the default microphone. Returns an error to show, or null.</summary>
    public string? Start()
    {
        var fmt = new WAVEFORMATEX { wFormatTag = 1, nChannels = 1, nSamplesPerSec = Rate, wBitsPerSample = 16, nBlockAlign = 2, nAvgBytesPerSec = Rate * 2 };
        int r = waveInOpen(out _wave, WAVE_MAPPER, ref fmt, _callback, IntPtr.Zero, CALLBACK_FUNCTION);
        if (r != 0) return r == 2 ? "No microphone found." : r == 4 ? "The microphone is busy in another app." : $"The microphone couldn't open (error {r}). Check Windows' microphone privacy settings.";
        for (int i = 0; i < Buffers; i++)
        {
            var data = GCHandle.Alloc(new byte[FrameBytes], GCHandleType.Pinned);
            var header = GCHandle.Alloc(new WAVEHDR { lpData = data.AddrOfPinnedObject(), dwBufferLength = FrameBytes }, GCHandleType.Pinned);
            _buffers.Add((data, header));
            waveInPrepareHeader(_wave, header.AddrOfPinnedObject(), Marshal.SizeOf<WAVEHDR>());
            waveInAddBuffer(_wave, header.AddrOfPinnedObject(), Marshal.SizeOf<WAVEHDR>());
        }
        _running = true;
        waveInStart(_wave);
        return null;
    }

    void OnMessage(IntPtr hwi, uint msg, IntPtr instance, IntPtr param1, IntPtr param2)
    {
        if (msg != WIM_DATA || !_running) return;
        var hdr = Marshal.PtrToStructure<WAVEHDR>(param1);
        if (hdr.dwBytesRecorded > 0)
        {
            var frame = new byte[hdr.dwBytesRecorded];
            Marshal.Copy(hdr.lpData, frame, 0, frame.Length);
            // Hand it on outside Windows' audio thread, then give the buffer back.
            ThreadPool.QueueUserWorkItem(_ => _onFrame(frame));
        }
        if (_running) waveInAddBuffer(hwi, param1, Marshal.SizeOf<WAVEHDR>());
    }

    public void Dispose()
    {
        if (_wave == IntPtr.Zero) return;
        _running = false;
        waveInReset(_wave);
        foreach (var (data, header) in _buffers)
        {
            waveInUnprepareHeader(_wave, header.AddrOfPinnedObject(), Marshal.SizeOf<WAVEHDR>());
            header.Free();
            data.Free();
        }
        _buffers.Clear();
        waveInClose(_wave);
        _wave = IntPtr.Zero;
    }

    delegate void WaveInProc(IntPtr hwi, uint msg, IntPtr instance, IntPtr param1, IntPtr param2);

    const uint WAVE_MAPPER = unchecked((uint)-1), CALLBACK_FUNCTION = 0x30000, WIM_DATA = 0x3C0;

    [StructLayout(LayoutKind.Sequential)]
    struct WAVEFORMATEX { public ushort wFormatTag, nChannels; public uint nSamplesPerSec, nAvgBytesPerSec; public ushort nBlockAlign, wBitsPerSample, cbSize; }

    [StructLayout(LayoutKind.Sequential)]
    struct WAVEHDR { public IntPtr lpData; public uint dwBufferLength, dwBytesRecorded; public IntPtr dwUser; public uint dwFlags, dwLoops; public IntPtr lpNext, reserved; }

    [DllImport("winmm.dll")] static extern int waveInOpen(out IntPtr hwi, uint device, ref WAVEFORMATEX fmt, WaveInProc callback, IntPtr instance, uint flags);
    [DllImport("winmm.dll")] static extern int waveInPrepareHeader(IntPtr hwi, IntPtr hdr, int size);
    [DllImport("winmm.dll")] static extern int waveInUnprepareHeader(IntPtr hwi, IntPtr hdr, int size);
    [DllImport("winmm.dll")] static extern int waveInAddBuffer(IntPtr hwi, IntPtr hdr, int size);
    [DllImport("winmm.dll")] static extern int waveInStart(IntPtr hwi);
    [DllImport("winmm.dll")] static extern int waveInReset(IntPtr hwi);
    [DllImport("winmm.dll")] static extern int waveInClose(IntPtr hwi);
}
