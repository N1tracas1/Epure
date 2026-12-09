using System.Runtime.Versioning;
using Microsoft.Win32;

namespace Epure.Core;

/// Fichiers de Windows lui-même. Ils ne passent pas par la corbeille : leur nettoyage est définitif.
public static class WindowsFiles
{
    public const string Updates = "system:updates", OldWindows = "system:old", Temp = "system:temp", Dumps = "system:dumps", Hibernation = "system:hibernate";

    /// Disque de Windows (« C:\ »).
    static string SystemRoot(WinEnv env) => Path.GetDirectoryName(env.WindowsDir)!;

    public static string Download(WinEnv env) => Path.Combine(env.WindowsDir, "SoftwareDistribution", "Download");

    public static string WindowsTemp(WinEnv env) => Path.Combine(env.WindowsDir, "Temp");

    public static string[] OldWindowsFolders(WinEnv env) => [.. new[] { "Windows.old", "$Windows.~BT", "$Windows.~WS" }.Select(n => Path.Combine(SystemRoot(env), n))];

    public static string HibernationFile(WinEnv env) => Path.Combine(SystemRoot(env), "hiberfil.sys");

    /// Rapports d’erreurs et vidages mémoire : dossiers vidés, fichiers supprimés.
    public static (string[] Folders, string[] Files) DumpLocations(WinEnv env) =>
    (
        [Path.Combine(env.WindowsDir, "Minidump"), Path.Combine(env.WindowsDir, "LiveKernelReports"),
         Path.Combine(env.ProgramData, "Microsoft", "Windows", "WER", "ReportArchive"), Path.Combine(env.ProgramData, "Microsoft", "Windows", "WER", "ReportQueue")],
        [Path.Combine(env.WindowsDir, "MEMORY.DMP")]
    );

    /// Vide un élément de la rubrique. Les fichiers verrouillés sont laissés en place.
    public static void Clean(ScanItem item)
    {
        if (!OperatingSystem.IsWindows()) return;
        switch (item.Id)
        {
            case Updates:
                // Windows Update garde ses fichiers ouverts : on l’arrête le temps du nettoyage.
                var stopped = new[] { "wuauserv", "bits" }.Where(s => Shell.Run("net.exe", $"stop {s} /y", TimeSpan.FromMinutes(2))?.Status == 0).ToList();
                foreach (var path in item.TrashPaths) Delete(path);
                foreach (var service in stopped) Shell.Run("net.exe", $"start {service}", TimeSpan.FromMinutes(2));
                break;
            case OldWindows:
                // Ces dossiers appartiennent au système : seul l’outil de Windows sait les retirer.
                RunDiskCleanup(["Previous Installations", "Temporary Setup Files"]);
                break;
            // Dossiers où tout programme peut écrire : une jonction posée pendant le nettoyage ferait supprimer ailleurs.
            // L’outil de Windows s’en charge, avec ses propres protections.
            case Temp:
                RunDiskCleanup(["Temporary Files"]);
                break;
            case Dumps:
                RunDiskCleanup(["System error memory dump files", "System error minidump files", "Windows Error Reporting Files",
                    "Windows Error Reporting Archive Files", "Windows Error Reporting Queue Files",
                    "Windows Error Reporting System Archive Files", "Windows Error Reporting System Queue Files"]);
                break;
            case Hibernation:
                Shell.Run("powercfg.exe", "/hibernate off", TimeSpan.FromMinutes(1));
                break;
        }
    }

    /// Supprime un fichier ou un dossier, fichier par fichier, sans suivre les jonctions.
    public static void Delete(string path)
    {
        try
        {
            var info = new DirectoryInfo(path);
            if (!info.Exists) { File.Delete(path); return; }
            if (!info.Attributes.HasFlag(FileAttributes.ReparsePoint))
            {
                foreach (var entry in info.EnumerateFileSystemInfos())
                {
                    if (entry is DirectoryInfo) Delete(entry.FullName);
                    else
                    {
                        try { entry.Attributes = FileAttributes.Normal; entry.Delete(); }
                        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
                    }
                }
            }
            info.Delete();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    const string VolumeCaches = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches";
    const string Flag = "StateFlags0777";

    /// Nettoyage de disque de Windows (cleanmgr) limité aux catégories données, sans question.
    [SupportedOSPlatform("windows")]
    static void RunDiskCleanup(string[] categories)
    {
        using var root = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64).OpenSubKey(VolumeCaches, writable: true);
        if (root is null) return;
        void SetFlags(bool on)
        {
            foreach (var name in root.GetSubKeyNames())
            {
                using var key = root.OpenSubKey(name, writable: true);
                if (on && categories.Contains(name)) key?.SetValue(Flag, 2, RegistryValueKind.DWord);
                else key?.DeleteValue(Flag, throwOnMissingValue: false);
            }
        }
        SetFlags(true);
        try { Shell.Run("cleanmgr.exe", "/sagerun:777", TimeSpan.FromHours(1)); }
        finally { SetFlags(false); }
    }
}

public static partial class Scanner
{
    static List<ScanItem> SystemFiles(Context c, List<string> notes)
    {
        var env = c.Env;
        var found = new List<ScanItem>();
        void Add(string id, string path, string name, string detail, List<string> contents, bool recommended)
        {
            if (contents.Count > 0) found.Add(Contents(c, id, path, name, detail, contents, recommended, Page.System));
        }

        var download = WindowsFiles.Download(env);
        Add(WindowsFiles.Updates, download, L.T("Mises à jour téléchargées"), L.T("Déjà installées, Windows les retélécharge au besoin"), Children(download, c), true);

        var old = WindowsFiles.OldWindowsFolders(env).Where(Directory.Exists).ToList();
        Add(WindowsFiles.OldWindows, old.FirstOrDefault() ?? "", L.T("Ancienne version de Windows"),
            L.T("Sert à revenir en arrière après une mise à niveau : après le nettoyage, ce retour ne sera plus possible"), old, false);

        var temp = WindowsFiles.WindowsTemp(env);
        // Même règle que l’outil de nettoyage de Windows, qui s’en charge : plus d’une semaine.
        var cutoff = DateTime.UtcNow - 7 * Day;
        Add(WindowsFiles.Temp, temp, L.T("Fichiers temporaires de Windows"), L.T("Plus d’une semaine, recréés au besoin"), [.. Children(temp, c).Where(p => LastWrite(p) < cutoff)], true);

        var (folders, files) = WindowsFiles.DumpLocations(env);
        Add(WindowsFiles.Dumps, folders[0], L.T("Rapports d’erreurs et vidages mémoire"), L.T("Enregistrés après un plantage, utiles seulement pour un dépannage"),
            [.. folders.SelectMany(f => Children(f, c)), .. files.Where(File.Exists)], true);

        var hiberfil = WindowsFiles.HibernationFile(env);
        Add(WindowsFiles.Hibernation, hiberfil, L.T("Veille prolongée"),
            L.T("Fichier réservé à la veille prolongée et au démarrage rapide : les désactiver le supprime (« powercfg /h on » pour les remettre)"),
            File.Exists(hiberfil) ? [hiberfil] : [], false);

        return [.. found.Where(i => i.Size > 0).OrderByDescending(i => i.Size)];
    }
}
