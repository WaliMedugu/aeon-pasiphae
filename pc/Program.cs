using System.Text.Json.Nodes;

namespace Pasiphae.Pc;

static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        ApplicationConfiguration.Initialize();

        // "Pasiphae.exe --run call.json out.json": run one tool call here without the
        // relay (for testing). Same code path and safety rules as a real call.
        int run = Array.IndexOf(args, "--run");
        if (run >= 0 && args.Length > run + 2)
        {
            var call = JsonNode.Parse(File.ReadAllText(args[run + 1])) as JsonObject ?? [];
            Application.Run(new Tray(call, args[run + 2]));
            return 0;
        }

        // "PasiphaeEngine.exe --mic out.txt": listen 3 s and write how loud it was (a mic check).
        int mi = Array.IndexOf(args, "--mic");
        if (mi >= 0 && args.Length > mi + 1)
        {
            var levels = new List<double>();
            using var mic = new Mic(f =>
            {
                double sum = 0;
                for (int i = 0; i + 1 < f.Length; i += 2) { double v = BitConverter.ToInt16(f, i) / 32768.0; sum += v * v; }
                lock (levels) levels.Add(10 * Math.Log10(sum / Math.Max(1, f.Length / 2) + 1e-12));
            });
            var err = mic.Start();
            Thread.Sleep(3000);
            File.WriteAllText(args[mi + 1], err ?? $"frames {levels.Count}, dB: {string.Join(" ", levels.Select(l => (int)l))}");
            return 0;
        }

        // "PasiphaeEngine.exe --demo": show the halo, a click ripple and the island
        // around whatever window is in front, for five seconds. Touches nothing.
        if (args.Contains("--demo"))
        {
            var ctx = new ApplicationContext();
            var overlay = new Overlay(() => { });
            var front = Native.GetForegroundWindow();
            overlay.Acting(front, "Showing the halo…", 1, 3);
            // Something to scan and lock onto: the real window if it can be read, else a made-up layout.
            var rects = new List<Rectangle>();
            Native.GetWindowRect(front, out var fr);
            var fb = Rectangle.FromLTRB(fr.Left, fr.Top, fr.Right, fr.Bottom);
            try
            {
                using var reader = new ScreenReader();
                var snap = reader.Read();
                if (!snap.Blocked) rects = snap.Items.Select(i => i.Rect).ToList();
            }
            catch { }
            if (rects.Count < 6)
            {
                var rnd = new Random(7);
                for (int i = 0; i < 46; i++)
                {
                    int rw = rnd.Next(70, 320), rh = rnd.Next(26, 64);
                    rects.Add(new Rectangle(fb.Left + rnd.Next(30, Math.Max(40, fb.Width - rw - 30)), fb.Top + rnd.Next(60, Math.Max(70, fb.Height - rh - 30)), rw, rh));
                }
            }
            overlay.Scan(fb, rects);
            if (Native.GetWindowRect(front, out var lr)) overlay.Look(Rectangle.FromLTRB(lr.Left, lr.Top, lr.Right, lr.Bottom));
            var t = new System.Windows.Forms.Timer { Interval = 900 };
            int n = 0;
            t.Tick += (_, _) =>
            {
                n++;
                if (n is 1 or 2 && Native.GetWindowRect(front, out var r))
                {
                    int x = (r.Left + r.Right) / 2 + (n - 1) * 160, y = (r.Top + r.Bottom) / 2;
                    overlay.Acting(front, n == 1 ? "Clicking “Send”…" : "Clicking “Search”…", n + 1, 3);
                    overlay.Lock(new Rectangle(x - 60, y - 18, 120, 36), n == 1 ? "BUTTON  Send" : "EDIT  Search");
                    overlay.Aim(x, y);
                    var later = new System.Windows.Forms.Timer { Interval = 230 };
                    later.Tick += (_, _) => { later.Stop(); overlay.Ripple(x, y); };
                    later.Start();
                }
                if (n == 4) overlay.Finished(true, "Done");
                if (n == 7) ctx.ExitThread();
            };
            t.Start();
            Application.Run(ctx);
            return 0;
        }

        using var once = new Mutex(true, "Pasiphae.Pc.single-instance", out bool first);
        if (!first)
        {
            MessageBox.Show("Pasiphae is already running. Look for its icon by the clock.", "Pasiphae");
            return 0;
        }
        Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
        Application.ThreadException += (_, e) => Store.Audit("error", "Pasiphae", false, e.Exception.Message);
        Application.Run(new Tray());
        return 0;
    }
}
