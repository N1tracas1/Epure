using System.Numerics;
using SkiaSharp;

namespace Epure.Core;

/// Une photo ou une vidéo du dossier Images, réduite à ce qui sert au tri.
public sealed record PhotoInfo(string Path, DateTime Date, int Pixels, long Size, bool IsVideo = false);

/// Photos semblables entre elles ; `Keep` est celle qu’Épure propose de garder.
public sealed record PhotoGroup(List<PhotoInfo> Photos, string Keep);

public enum PhotoCategory { Similar, Screenshots, Videos }

/// Niveau de ressemblance demandé : change les groupes sans relancer l’analyse.
public enum Similarity { Identical, Close, Alike }

/// Règles de tri, comme sur Mac : fonctions pures, testées par Epure.Tests.
public static class PhotoRules
{
    /// Seules les photos prises à moins d’une minute d’écart sont comparées (rafales, prises répétées).
    public static readonly TimeSpan Gap = TimeSpan.FromSeconds(60);
    public const int Neighbours = 10;
    public static readonly TimeSpan ScreenshotAge = TimeSpan.FromDays(30);
    public const long HeavyVideo = 100_000_000;

    /// Bits différents tolérés entre deux empreintes de 64 bits. Mesuré sur des fonds d’écran d’Apple : même image
    /// éclaircie, floue ou réduite ≈ 1, cadrage décalé de 3 % ≈ 7, recadrée à 90 % ou décalée de 8 % ≈ 13-15,
    /// images différentes ≥ 24. ponytail: à revoir avec de vraies rafales de téléphone.
    public static int MaxBits(this Similarity similarity) => similarity switch
    {
        Similarity.Identical => 4,
        Similarity.Close => 10,
        _ => 16,
    };

    /// Paires à comparer, dans des dates triées : chaque photo avec ses 10 suivantes prises à moins d’une minute.
    public static List<(int A, int B)> CandidatePairs(IReadOnlyList<DateTime> dates)
    {
        var pairs = new List<(int, int)>();
        for (var i = 0; i < dates.Count; i++)
            for (var j = i + 1; j < Math.Min(i + 1 + Neighbours, dates.Count) && dates[j] - dates[i] <= Gap; j++)
                pairs.Add((i, j));
        return pairs;
    }

    /// Groupes reliés de proche en proche (au moins 2 photos), dans l’ordre des photos.
    public static List<List<int>> Groups(int count, IEnumerable<(int A, int B)> links)
    {
        var parent = Enumerable.Range(0, count).ToArray();
        int Root(int i)
        {
            while (parent[i] != i) i = parent[i] = parent[parent[i]];
            return i;
        }
        var linked = new SortedSet<int>();
        foreach (var (a, b) in links)
        {
            parent[Root(b)] = Root(a);
            linked.Add(a);
            linked.Add(b);
        }
        return [.. linked.GroupBy(Root).Select(g => g.ToList()).Where(g => g.Count > 1).OrderBy(g => g[0])];
    }

    /// Photo à garder : la plus nette, sinon la plus grande.
    public static string Best(IEnumerable<PhotoInfo> photos, IReadOnlyDictionary<string, double> sharpness) =>
        photos.MaxBy(p => (sharpness.GetValueOrDefault(p.Path), p.Pixels))!.Path;

    public static bool IsOldScreenshot(DateTime date, DateTime now) => now - date > ScreenshotAge;

    public static List<PhotoInfo> HeavyVideos(IEnumerable<PhotoInfo> videos) =>
        [.. videos.Where(v => v.Size >= HeavyVideo).OrderByDescending(v => v.Size)];

    /// Capture d’écran de Windows : dossier « Screenshots » (« Captures d’écran ») ou nom donné par l’outil Capture.
    public static bool IsScreenshot(string path)
    {
        string[] markers = ["screenshot", "capture d’écran", "capture d'écran", "captures d’écran", "captures d'écran"];
        var folder = System.IO.Path.GetFileName(System.IO.Path.GetDirectoryName(path) ?? "").ToLowerInvariant();
        var name = System.IO.Path.GetFileName(path).ToLowerInvariant();
        return markers.Any(m => folder.StartsWith(m) || name.StartsWith(m));
    }

    public static int Distance(ulong a, ulong b) => BitOperations.PopCount(a ^ b);
}

/// Ce que l’analyse a lu : de quoi refaire les groupes à n’importe quel niveau sans relire les photos.
public sealed class PhotoScan
{
    public sealed record Link(int A, int B, int Distance);

    public List<PhotoInfo> Photos { get; init; } = [];
    public List<Link> Links { get; init; } = [];
    public Dictionary<string, double> Sharpness { get; init; } = [];
    public List<PhotoInfo> Screenshots { get; init; } = [];
    public List<PhotoInfo> Videos { get; init; } = [];
}

/// Lecture des dossiers Images et Vidéos. Rien n’est modifié ; les fichiers OneDrive « à la demande »
/// ne sont pas ouverts (les lire les téléchargerait).
public static class PhotoLibrary
{
    static readonly HashSet<string> ImageTypes = new(StringComparer.OrdinalIgnoreCase) { ".jpg", ".jpeg", ".png", ".webp", ".heic", ".bmp", ".gif" };
    static readonly HashSet<string> VideoTypes = new(StringComparer.OrdinalIgnoreCase) { ".mp4", ".mov", ".m4v", ".avi", ".mkv", ".wmv", ".3gp" };
    /// FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS : contenu resté dans le nuage.
    const FileAttributes OnlineOnly = (FileAttributes)0x400000 | FileAttributes.Offline;

    public static PhotoScan Read(WinEnv env, Action<int, int> progress)
    {
        var now = DateTime.Now;
        var images = new List<PhotoInfo>();
        var videos = new List<PhotoInfo>();
        foreach (var file in Files(env.Pictures).Concat(Files(env.Videos)).DistinctBy(f => f.FullName, StringComparer.OrdinalIgnoreCase))
        {
            var extension = file.Extension;
            if (VideoTypes.Contains(extension)) videos.Add(new PhotoInfo(file.FullName, file.LastWriteTime, 0, file.Length, IsVideo: true));
            else if (ImageTypes.Contains(extension) && file.FullName.StartsWith(env.Pictures, StringComparison.OrdinalIgnoreCase))
                images.Add(new PhotoInfo(file.FullName, (file.Attributes & OnlineOnly) == 0 ? TakenAt(file.FullName) ?? file.LastWriteTime : file.LastWriteTime, 0, file.Length));
        }

        var screenshots = images.Where(p => PhotoRules.IsScreenshot(p.Path) && PhotoRules.IsOldScreenshot(p.Date, now)).OrderBy(p => p.Date).ToList();
        var photos = images.Where(p => !PhotoRules.IsScreenshot(p.Path)).OrderBy(p => p.Date).ToList();

        var pairs = PhotoRules.CandidatePairs(photos.Select(p => p.Date).ToList());
        var needed = pairs.SelectMany(p => new[] { p.A, p.B }).Distinct().Order().ToList();
        var prints = new Dictionary<int, ulong>();
        var sharpness = new Dictionary<string, double>();
        for (var done = 0; done < needed.Count; done++)
        {
            if (done % 20 == 0) progress(done, needed.Count);
            var index = needed[done];
            if ((File.GetAttributes(photos[index].Path) & OnlineOnly) != 0 || Fingerprint(photos[index].Path) is not { } print) continue;
            prints[index] = print.Hash;
            sharpness[photos[index].Path] = print.Sharpness;
            photos[index] = photos[index] with { Pixels = print.Pixels };
        }
        var widest = Enum.GetValues<Similarity>().Max(s => s.MaxBits());
        var links = pairs
            .Where(p => prints.ContainsKey(p.A) && prints.ContainsKey(p.B))
            .Select(p => new PhotoScan.Link(p.A, p.B, PhotoRules.Distance(prints[p.A], prints[p.B])))
            .Where(l => l.Distance <= widest)
            .ToList();
        return new PhotoScan { Photos = photos, Links = links, Sharpness = sharpness, Screenshots = screenshots, Videos = PhotoRules.HeavyVideos(videos) };
    }

    static IEnumerable<FileInfo> Files(string root)
    {
        if (!Directory.Exists(root)) return [];
        var options = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.Hidden | FileAttributes.System };
        return new DirectoryInfo(root).EnumerateFiles("*", options);
    }

    public sealed record Print(ulong Hash, double Sharpness, int Pixels);

    /// Empreinte « dHash » (64 bits : chaque pixel plus clair ou non que son voisin, sur l’image réduite à 9 × 8)
    /// et netteté (variance du laplacien sur 64 × 64).
    public static Print? Fingerprint(string path)
    {
        using var small = Decode(path, 64, out var pixels);
        if (small is null) return null;
        using var tiny = small.Resize(new SKImageInfo(9, 8), new SKSamplingOptions(SKFilterMode.Linear));
        using var square = small.Resize(new SKImageInfo(64, 64), new SKSamplingOptions(SKFilterMode.Linear));
        if (tiny is null || square is null) return null;
        ulong hash = 0;
        for (var y = 0; y < 8; y++)
            for (var x = 0; x < 8; x++)
                hash = (hash << 1) | (Gray(tiny, x, y) > Gray(tiny, x + 1, y) ? 1UL : 0);
        double sum = 0, squares = 0;
        for (var y = 1; y < 63; y++)
            for (var x = 1; x < 63; x++)
            {
                var laplacian = 4 * Gray(square, x, y) - Gray(square, x - 1, y) - Gray(square, x + 1, y) - Gray(square, x, y - 1) - Gray(square, x, y + 1);
                sum += laplacian;
                squares += laplacian * laplacian;
            }
        const int count = 62 * 62;
        return new Print(hash, squares / count - sum / count * (sum / count), pixels);
    }

    static double Gray(SKBitmap bitmap, int x, int y)
    {
        var color = bitmap.GetPixel(x, y);
        return 0.299 * color.Red + 0.587 * color.Green + 0.114 * color.Blue;
    }

    /// Vignette (JPEG en mémoire) pour l’affichage, d’au moins `side` pixels de côté.
    public static MemoryStream? Thumbnail(string path, int side)
    {
        using var image = Decode(path, side, out _);
        if (image is null) return null;
        var stream = new MemoryStream();
        image.Encode(stream, SKEncodedImageFormat.Jpeg, 85);
        stream.Position = 0;
        return stream;
    }

    /// Image décodée avec au moins `side` pixels sur son petit côté, droite (orientation de l’appareil photo appliquée).
    /// Le JPEG est décodé directement en petit : rapide.
    static SKBitmap? Decode(string path, int side, out int pixels)
    {
        pixels = 0;
        try
        {
            using var codec = SKCodec.Create(path);
            if (codec is null) return null;
            pixels = codec.Info.Width * codec.Info.Height;
            var scaled = codec.GetScaledDimensions(Math.Min(1f, (float)side / Math.Max(1, Math.Min(codec.Info.Width, codec.Info.Height))));
            var info = new SKImageInfo(scaled.Width, scaled.Height, SKColorType.Rgba8888, SKAlphaType.Premul);
            var bitmap = new SKBitmap(info);
            if (codec.GetPixels(info, bitmap.GetPixels()) is not (SKCodecResult.Success or SKCodecResult.IncompleteInput)) { bitmap.Dispose(); return null; }
            return Upright(bitmap, codec.EncodedOrigin);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException) { return null; }
    }

    /// Redresse les photos prises de côté ou à l’envers (libère `bitmap` s’il faut le tourner).
    /// ponytail: les orientations « miroir » (rares) restent telles quelles.
    static SKBitmap Upright(SKBitmap bitmap, SKEncodedOrigin origin)
    {
        var degrees = origin switch { SKEncodedOrigin.RightTop => 90, SKEncodedOrigin.BottomRight => 180, SKEncodedOrigin.LeftBottom => 270, _ => 0 };
        if (degrees == 0) return bitmap;
        var swap = degrees != 180;
        var rotated = new SKBitmap(new SKImageInfo(swap ? bitmap.Height : bitmap.Width, swap ? bitmap.Width : bitmap.Height, bitmap.ColorType, bitmap.AlphaType));
        using (var canvas = new SKCanvas(rotated))
        {
            canvas.Translate(rotated.Width / 2f, rotated.Height / 2f);
            canvas.RotateDegrees(degrees);
            canvas.Translate(-bitmap.Width / 2f, -bitmap.Height / 2f);
            canvas.DrawBitmap(bitmap, 0, 0);
        }
        bitmap.Dispose();
        return rotated;
    }

    /// Date de prise de vue écrite par l’appareil (EXIF DateTimeOriginal) dans un JPEG ; null sinon.
    public static DateTime? TakenAt(string path)
    {
        try
        {
            using var file = File.OpenRead(path);
            var head = new byte[64 * 1024];
            var length = file.Read(head, 0, head.Length);
            // JPEG : segments FFxx jusqu’au bloc APP1 « Exif ».
            if (length < 4 || head[0] != 0xFF || head[1] != 0xD8) return null;
            for (var at = 2; at + 10 < length && head[at] == 0xFF;)
            {
                var size = head[at + 2] << 8 | head[at + 3];
                if (head[at + 1] == 0xE1 && head.AsSpan(at + 4, 4).SequenceEqual("Exif"u8))
                    return ExifDate(head.AsSpan(at + 10, Math.Max(0, Math.Min(size - 8, length - at - 10))));
                at += 2 + size;
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        return null;
    }

    /// Bloc TIFF : IFD0 → sous-bloc Exif (0x8769) → DateTimeOriginal (0x9003), « AAAA:MM:JJ HH:MM:SS ».
    static DateTime? ExifDate(ReadOnlySpan<byte> tiff)
    {
        if (tiff.Length < 8) return null;
        var little = tiff[0] == (byte)'I';
        int U16(ReadOnlySpan<byte> t, int at) => at < 0 || at + 2 > t.Length ? 0 : little ? t[at] | t[at + 1] << 8 : t[at] << 8 | t[at + 1];
        int U32(ReadOnlySpan<byte> t, int at) => at < 0 || at + 4 > t.Length ? 0 : little ? t[at] | t[at + 1] << 8 | t[at + 2] << 16 | t[at + 3] << 24 : t[at] << 24 | t[at + 1] << 16 | t[at + 2] << 8 | t[at + 3];
        int Find(ReadOnlySpan<byte> t, int ifd, int tag)
        {
            for (var i = 0; i < U16(t, ifd); i++)
            {
                var entry = ifd + 2 + i * 12;
                if (U16(t, entry) == tag) return U32(t, entry + 8);
            }
            return 0;
        }
        var exif = Find(tiff, U32(tiff, 4), 0x8769);
        var at = exif > 0 ? Find(tiff, exif, 0x9003) : 0;
        if (at <= 0 || at + 19 > tiff.Length) return null;
        var text = System.Text.Encoding.ASCII.GetString(tiff.Slice(at, 19));
        return DateTime.TryParseExact(text, "yyyy:MM:dd HH:mm:ss", null, System.Globalization.DateTimeStyles.None, out var date) ? date : null;
    }
}
