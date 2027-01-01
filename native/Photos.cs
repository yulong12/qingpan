using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Numerics;
namespace Qing;

static class Photos
{
    public static bool Image(string name) => Path.GetExtension(name).ToLowerInvariant() is ".jpg" or ".jpeg" or ".png" or ".gif" or ".webp" or ".bmp" or ".heic" or ".heif" or ".avif";
    public static BitmapSource Decode(string path, int width = 320)
    {
        using var source = File.OpenRead(path);
        var b = new BitmapImage(); b.BeginInit(); b.CacheOption = BitmapCacheOption.OnLoad; b.DecodePixelWidth = width; b.StreamSource = source; b.EndInit(); b.Freeze(); return b;
    }
    public static byte[] Jpeg(string path, int width)
    {
        var encoder = new JpegBitmapEncoder { QualityLevel = 86 }; encoder.Frames.Add(BitmapFrame.Create(Decode(path, width)));
        using var s = new MemoryStream(); encoder.Save(s); return s.ToArray();
    }
    static ulong Fingerprint(string file)
    {
        var raw = Decode(file, 72);
        var scaled = new TransformedBitmap(raw, new ScaleTransform(9d / raw.PixelWidth, 8d / raw.PixelHeight));
        var gray = new FormatConvertedBitmap(scaled, PixelFormats.Gray8, null, 0);
        byte[] pixels = new byte[72]; gray.CopyPixels(pixels, 9, 0); ulong bits = 0;
        for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) { int k = y * 9 + x; bits = (bits << 1) | (pixels[k] > pixels[k + 1] ? 1UL : 0); }
        return bits;
    }
    static string? Place(string file)
    {
        using var f = File.OpenRead(file);
        var frame = BitmapFrame.Create(f, BitmapCreateOptions.DelayCreation, BitmapCacheOption.None);
        if (frame.Metadata is not BitmapMetadata meta) return null;
        object? Tag(int n) => meta.GetQuery("/app1/ifd/gps/{ushort=" + n + "}");
        double Value(int n)
        {
            var parts = (ulong[])Tag(n)!;
            double D(ulong a) => (double)(uint)a / (a >> 32);
            var angle = D(parts[0]) + D(parts[1]) / 60 + D(parts[2]) / 3600;
            return Tag(n - 1)?.ToString() is "S" or "W" ? -angle : angle;
        }
        if (Tag(2) == null || Tag(4) == null) return null;
        return FormattableString.Invariant($"{Value(2):F2}°, {Value(4):F2}°");
    }
    internal record Groups(List<string[]> Duplicates, List<List<string>> Similar, List<object[]> Places);
    public static Groups Analyze(string root)
    {
        Dictionary<string, List<string>> exact = [], locations = [];
        List<(ulong bits, List<string> paths)> clusters = [];
        foreach (var file in Walk(root).Where(f => Image(f) && File.Exists(f)))
        {
            var p = Rel(root, file);
            try
            {
                var digest = Digest(file);
                if (!exact.TryGetValue(digest, out var group)) exact[digest] = group = [];
                group.Add(p);
                try { if (Place(file) is string area) { if (!locations.ContainsKey(area)) locations[area] = []; locations[area].Add(p); } } catch (Exception ex) when (ex is not OutOfMemoryException) { }
                if (group.Count > 1) continue;
                var bits = Fingerprint(file);
                var match = clusters.FirstOrDefault(x => BitOperations.PopCount(x.bits ^ bits) <= 6);
                if (match.paths != null) match.paths.Add(p); else clusters.Add((bits, [p]));
            }
            catch (Exception ex) when (ex is not OutOfMemoryException) { continue; }
        }
        return new(exact.Values.Where(g => g.Count > 1).Select(g => g.ToArray()).ToList(), clusters.Where(x => x.paths.Count > 1).Select(x => x.paths).ToList(), locations.Select(x => new object[] { x.Key, x.Value }).ToList());
    }
}
