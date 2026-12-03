using System.Security;
using System.Text.RegularExpressions;

namespace Epure.Core;

/// Petit fichier caché que Windows recrée, ou laissé par erreur (Mac, Office planté).
public enum HiddenJunk { Thumbnails, MacFinder, AppleDouble, OfficeOwner }

/// Rubrique Fichiers cachés : mêmes règles que la version Mac (DiskScanner.scanHidden).
public static partial class Scanner
{
    static readonly HashSet<string> ThumbnailNames = new(StringComparer.OrdinalIgnoreCase) { "Thumbs.db", "ehthumbs.db", "ehthumbs_vista.db" };
    static readonly HashSet<string> OfficeExtensions = new(StringComparer.OrdinalIgnoreCase) { ".doc", ".docx", ".docm", ".dot", ".dotx", ".xls", ".xlsx", ".xlsm", ".xlsb", ".ppt", ".pptx", ".pptm", ".rtf", ".odt" };
    static readonly byte[] AppleDoubleHeader = [0x00, 0x05, 0x16, 0x07];

    /// `header` : 4 premiers octets, lus seulement pour les noms « ._ ».
    public static HiddenJunk? HiddenKind(string name, long size, byte[]? header)
    {
        if (ThumbnailNames.Contains(name)) return HiddenJunk.Thumbnails;
        if (name == ".DS_Store") return HiddenJunk.MacFinder;
        if (name.StartsWith("._") && header is not null && header.AsSpan().SequenceEqual(AppleDoubleHeader)) return HiddenJunk.AppleDouble;
        // « ~$apport.docx » : fichier de verrou d’Office (162 octets), normalement effacé à la fermeture du document.
        if (name.StartsWith("~$") && size <= 4096 && OfficeExtensions.Contains(Path.GetExtension(name))) return HiddenJunk.OfficeOwner;
        return null;
    }

    [GeneratedRegex(@"\.(bak|backup|old)([.\-_].*)?$", RegexOptions.IgnoreCase)]
    private static partial Regex BackupSuffix();

    /// « .bashrc.bak », « .gitconfig.backup », « .profile.old.2 »…
    public static bool IsHiddenBackup(string name) => name.StartsWith('.') && BackupSuffix().IsMatch(name);

    /// Dossier caché d’un outil : proposé (non coché) quand l’outil n’est plus dans la liste des apps installées.
    static readonly (string Folder, string Tool)[] HiddenToolFolders =
    [
        (".android", "Android Studio"), (".vscode", "Visual Studio Code"), (".cursor", "Cursor"), (".ollama", "Ollama"),
        (".lmstudio", "LM Studio"), (".vagrant.d", "Vagrant"), (".minikube", "Minikube"),
    ];

    /// Jamais parcourus : données des apps, corbeilles, fichiers de Windows et dossiers énormes sans miniatures utiles.
    static readonly HashSet<string> HiddenSkippedFolders = new(StringComparer.OrdinalIgnoreCase)
    {
        "AppData", "$Recycle.Bin", "System Volume Information", "Windows", "Program Files", "Program Files (x86)", "ProgramData", "node_modules", ".git",
    };

    static List<ScanItem> HiddenFiles(Context c, List<string> notes)
    {
        // Dossier personnel, puis les autres disques (clés USB, disque D:…) en entier.
        var system = Path.GetPathRoot(c.Env.Home);
        var otherDrives = c.Env.IsFake ? [] : DriveInfo.GetDrives()
            .Where(d => d.IsReady && d.DriveType is DriveType.Removable or DriveType.Fixed && !d.RootDirectory.FullName.Equals(system, StringComparison.OrdinalIgnoreCase))
            .Select(d => d.RootDirectory.FullName);
        var groups = new Dictionary<HiddenJunk, List<FileEntry>>();
        var stack = new Stack<string>(otherDrives.Prepend(c.Env.Home).Where(Directory.Exists));
        var dayAgo = DateTime.UtcNow - Day;
        while (stack.TryPop(out var folder))
        {
            try
            {
                foreach (var entry in new DirectoryInfo(folder).EnumerateFileSystemInfos("*", Shallow))
                {
                    if (entry is DirectoryInfo directory)
                    {
                        if (!directory.Attributes.HasFlag(FileAttributes.ReparsePoint) && !HiddenSkippedFolders.Contains(directory.Name)) stack.Push(directory.FullName);
                    }
                    else if (entry is FileInfo file && !IsCloudOnly(file.Attributes) && HiddenKind(file.Name, file.Length, file.Name.StartsWith("._") ? Header(file.FullName) : null) is { } kind)
                    {
                        // Verrou d’Office : seulement s’il est vieux d’un jour et que plus rien ne le tient ouvert.
                        if (kind == HiddenJunk.OfficeOwner && (file.LastWriteTimeUtc > dayAgo || IsLocked(file.FullName))) continue;
                        if (!groups.TryGetValue(kind, out var list)) groups[kind] = list = [];
                        list.Add(new FileEntry(file.FullName, file.Length, file.LastWriteTimeUtc, file.CreationTimeUtc));
                    }
                }
                c.Progress.Report(null, () => L.F("Fichiers cachés · {0}", c.Env.Tilde(folder)));
            }
            catch (Exception e) when (e is UnauthorizedAccessException or IOException or SecurityException) { c.Issues.Unreadable++; }
        }

        var found = new List<ScanItem>();
        foreach (var (kind, files) in groups)
        {
            var sorted = files.OrderByDescending(f => f.Size).ToList();
            var (name, reason) = kind switch
            {
                HiddenJunk.Thumbnails => (L.T("Miniatures de l’Explorateur (Thumbs.db)"), L.T("recréées si besoin par l’Explorateur")),
                HiddenJunk.MacFinder => (L.T("Réglages d’affichage d’un Mac (.DS_Store)"), L.T("inutiles sur un PC")),
                HiddenJunk.AppleDouble => (L.T("Fichiers « ._ » laissés par un Mac"), L.T("inutiles sur un PC")),
                _ => (L.T("Verrous d’Office restés après une fermeture (~$)"), L.T("aucun document ne les utilise")),
            };
            found.Add(new ScanItem
            {
                Id = "hidden:" + kind, Path = sorted[0].Path, Name = name, Detail = L.P(sorted.Count, "{0} fichier · ", "{0} fichiers · ") + reason,
                Size = sorted.Sum(f => f.Size), Kind = Page.Hidden, Date = sorted.Max(f => f.Modified), Recommended = true,
                Related = [.. sorted.Skip(1).Select(f => new RelatedFile(f.Path, f.Size))],
            });
        }

        // Dans le dossier personnel : vieilles sauvegardes et dossiers d’outils disparus, à vérifier.
        var cutoff = DateTime.UtcNow.AddDays(-30);
        foreach (var path in Children(c.Env.Home, c).Where(p => IsHiddenBackup(Path.GetFileName(p))))
        {
            var modified = LatestModification(path);
            if (modified >= cutoff) continue;
            found.Add(new ScanItem { Id = path, Path = path, Name = Path.GetFileName(path), Detail = L.T("Vieille copie de sauvegarde · vérifie que l’original fonctionne"), Size = Measure(path, c), Kind = Page.Hidden, Date = modified });
        }
        var installed = Apps.Installed(c.Env);
        // Liste des apps illisible : on ne devine pas ce qui est désinstallé.
        if (installed.Count > 0)
        {
            foreach (var (folder, tool) in HiddenToolFolders)
            {
                var path = Path.Combine(c.Env.Home, folder);
                if (!Directory.Exists(path) || installed.Any(a => a.Name.Contains(tool, StringComparison.OrdinalIgnoreCase))) continue;
                var lastUse = LatestModification(path);
                var size = Measure(path, c);
                if (lastUse >= cutoff || size == 0) continue;
                found.Add(new ScanItem { Id = path, Path = path, Name = folder, Detail = L.F("{0} n’est plus installé · données et réglages de l’outil", tool), Size = size, Kind = Page.Hidden, Date = lastUse });
            }
        }
        return [.. found.OrderByDescending(i => i.Size)];
    }

    static byte[]? Header(string path)
    {
        try
        {
            using var stream = File.OpenRead(path);
            var buffer = new byte[4];
            return stream.ReadAtLeast(buffer, 4, throwOnEndOfStream: false) == 4 ? buffer : null;
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException) { return null; }
    }

    static bool IsLocked(string path)
    {
        try { using var _ = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.None); return false; }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException) { return true; }
    }
}
