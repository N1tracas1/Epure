using System.Security.Principal;
using System.Text;

namespace Epure.Core;

/// Élément de la corbeille : `$I…` décrit l’élément jeté, `$R…` est l’élément lui-même.
public sealed record RecycledItem(string InfoPath, string DataPath, string OriginalPath, long Size, DateTime Deleted);

/// Corbeille de Windows, lue directement : chaque disque a son dossier $Recycle.Bin, avec un sous-dossier par utilisateur.
public static class RecycleBin
{
    public static List<ScanItem> Scan(WinEnv env, ScanProgress progress)
    {
        var items = Items(env);
        return [.. items.Select((item, index) =>
        {
            progress.Report((double)index / Math.Max(items.Count, 1), () => L.F("Corbeille · {0}", Path.GetFileName(item.OriginalPath)));
            return new ScanItem
            {
                Id = item.DataPath, Path = item.DataPath, Name = Path.GetFileName(item.OriginalPath),
                Detail = L.F("Venait de {0}", env.Tilde(Path.GetDirectoryName(item.OriginalPath) ?? item.OriginalPath)),
                Size = item.Size, Kind = Page.Trash, Date = item.Deleted, Recycled = item,
            };
        }).OrderByDescending(i => i.Size)];
    }

    static string? UserSid(WinEnv env) =>
        env.IsFake || !OperatingSystem.IsWindows() ? Preview.Sid : WindowsIdentity.GetCurrent().User?.Value;

    public static List<RecycledItem> Items(WinEnv env)
    {
        if (UserSid(env) is not { } sid) return [];
        var items = new List<RecycledItem>();
        foreach (var drive in env.Drives)
        {
            var folder = Path.Combine(drive, "$Recycle.Bin", sid);
            if (!Directory.Exists(folder)) continue;
            IEnumerable<string> infos;
            try { infos = [.. Directory.EnumerateFiles(folder, "$I*")]; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { continue; }
            foreach (var info in infos)
            {
                var data = Path.Combine(folder, "$R" + Path.GetFileName(info)[2..]);
                if (!Shell.Exists(data)) continue;
                try { if (ParseInfo(File.ReadAllBytes(info), info, data) is { } item) items.Add(item); }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            }
        }
        return items;
    }

    /// Fichier $I : version (1 = Vista à 8, 2 = Windows 10 et plus), taille, date, puis chemin d’origine en UTF-16.
    public static RecycledItem? ParseInfo(byte[] data, string infoPath, string dataPath)
    {
        if (data.Length < 24) return null;
        var version = BitConverter.ToInt64(data, 0);
        var size = BitConverter.ToInt64(data, 8);
        var deleted = DateTime.FromFileTimeUtc(Math.Max(0, BitConverter.ToInt64(data, 16)));
        string path;
        if (version == 2 && data.Length >= 28)
        {
            var length = BitConverter.ToInt32(data, 24);
            if (length <= 0 || 28 + length * 2 > data.Length) return null;
            path = Encoding.Unicode.GetString(data, 28, length * 2);
        }
        else if (version == 1) path = Encoding.Unicode.GetString(data, 24, Math.Min(520, data.Length - 24));
        else return null;
        path = path.TrimEnd('\0');
        return path.Length == 0 ? null : new RecycledItem(infoPath, dataPath, path, size, deleted);
    }

    /// Remet un élément à son emplacement d’origine. Renvoie la raison d’un échec, ou nul.
    public static string? Restore(RecycledItem item)
    {
        if (Shell.Exists(item.OriginalPath)) return L.T("un élément du même nom existe déjà");
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(item.OriginalPath)!);
            if (Directory.Exists(item.DataPath)) Directory.Move(item.DataPath, item.OriginalPath);
            else File.Move(item.DataPath, item.OriginalPath);
            File.Delete(item.InfoPath);
            return null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return e.Message; }
    }

    /// Vide toutes les corbeilles (sans demande de Windows : Épure a déjà demandé confirmation).
    public static bool Empty() => WinEnv.Current.CanModify && OperatingSystem.IsWindows() && Native.EmptyRecycleBin();
}
