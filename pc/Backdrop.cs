using System.Drawing.Drawing2D;
using System.Drawing.Imaging;

namespace Pasiphae.Pc;

/// <summary>
/// The summon screen's frosted-glass look. As the hotkey is pressed, this takes
/// a picture of the screen you're on and makes a second, softly blurred copy.
/// The summon screen shows the first and melts it into the second, so your
/// desktop appears to fall out of focus behind Pasiphae.
/// The two pictures live in your own AppData folder for a few seconds and are
/// deleted the next time (and when the engine starts).
/// </summary>
static class Backdrop
{
    static readonly string Dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Pasiphae", "summon");

    public static void Clear()
    {
        try { if (Directory.Exists(Dir)) Directory.Delete(Dir, true); } catch { }
    }

    /// <summary>Returns the folder holding sharp.jpg and soft.jpg, or null if the screen couldn't be captured.</summary>
    public static string? Capture(Rectangle screen)
    {
        try
        {
            Clear();
            Directory.CreateDirectory(Dir);
            using var sharp = new Bitmap(screen.Width, screen.Height, PixelFormat.Format24bppRgb);
            using (var g = Graphics.FromImage(sharp)) g.CopyFromScreen(screen.Location, Point.Empty, screen.Size);

            // A cheap, good-looking blur: shrink it a lot, shrink that again, then
            // stretch it back up smoothly. Three smooth resizes behave like a wide blur.
            using var small = Resize(sharp, screen.Width / 6, screen.Height / 6);
            using var tiny = Resize(small, screen.Width / 28, screen.Height / 28);
            using var mid = Resize(tiny, screen.Width / 6, screen.Height / 6);
            using var soft = Resize(mid, screen.Width / 2, screen.Height / 2);

            Save(sharp, Path.Combine(Dir, "sharp.jpg"), 88);
            Save(soft, Path.Combine(Dir, "soft.jpg"), 90);
            return Dir;
        }
        catch { return null; }
    }

    static Bitmap Resize(Bitmap src, int w, int h)
    {
        var dst = new Bitmap(Math.Max(1, w), Math.Max(1, h), PixelFormat.Format24bppRgb);
        using var g = Graphics.FromImage(dst);
        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
        using var wrap = new ImageAttributes();
        wrap.SetWrapMode(WrapMode.TileFlipXY); // no dark fringe at the edges
        g.DrawImage(src, new Rectangle(0, 0, dst.Width, dst.Height), 0, 0, src.Width, src.Height, GraphicsUnit.Pixel, wrap);
        return dst;
    }

    static void Save(Bitmap bmp, string path, long quality)
    {
        var jpeg = ImageCodecInfo.GetImageEncoders().First(c => c.FormatID == ImageFormat.Jpeg.Guid);
        using var ep = new EncoderParameters(1);
        ep.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, quality);
        bmp.Save(path, jpeg, ep);
    }
}
