using System.Diagnostics;
using System.Globalization;
using System.Runtime.Versioning;
using System.Text.RegularExpressions;
using Microsoft.Win32;

namespace Epure.Core;

/// Une app de « Applications installées » (registre Uninstall).
public sealed record InstalledApp
{
    /// « HKLM64\{clé} » : pour vérifier après coup que la désinstallation a abouti.
    public required string Key { get; init; }
    public required string Name { get; init; }
    public string? Publisher { get; init; }
    public string? Version { get; init; }
    public string? InstallLocation { get; init; }
    public required string UninstallCommand { get; init; }
    public long EstimatedBytes { get; init; }
    public DateTime? InstallDate { get; init; }
}

/// Apps installées, ce qu’elles laissent dans les dossiers de données, et données d’apps disparues.
/// Correspondance exacte des noms de dossiers seulement : une app ne doit jamais pouvoir désigner
/// un dossier qui ne porte pas son nom (ni ~\Documents, ni le dossier d’un autre éditeur).
public static partial class Apps
{
    public static List<ScanItem> Scan(WinEnv env, ScanProgress progress, List<string> notes, Func<string, long> measure)
    {
        var apps = Installed(env);
        var found = new List<ScanItem>();
        for (var i = 0; i < apps.Count; i++)
        {
            var app = apps[i];
            progress.Report((double)i / apps.Count, () => L.F("Applications · {0}", app.Name));
            var others = apps.Where(o => o != app).ToList();
            var related = Leftovers(app, env, others).Select(p => new RelatedFile(p, measure(p))).OrderByDescending(f => f.Size).ToList();
            // Le dossier d’installation, s’il est proposé, est mesuré : la taille déclarée ferait double compte.
            var installed = related.Any(f => string.Equals(f.Path, SafeInstallLocation(app, env, others), StringComparison.OrdinalIgnoreCase));
            var size = (installed ? 0 : app.EstimatedBytes) + related.Sum(f => f.Size);
            var details = new[] { app.Publisher, app.Version is { } v ? L.F("version {0}", v) : null }.Where(s => s is not null);
            found.Add(new ScanItem
            {
                Id = app.Key, Path = app.InstallLocation ?? CommandLine.Split(app.UninstallCommand).File, Name = app.Name,
                Detail = string.Join(" · ", details) is { Length: > 0 } text ? text : L.T("Éditeur inconnu"),
                Size = size, Kind = Page.Apps, Date = app.InstallDate, Related = related, App = app,
            });
        }
        return [.. found.OrderByDescending(i => i.Size)];
    }

    /// Apps proposées à la désinstallation (ni composants de Windows ni mises à jour).
    public static List<InstalledApp> Installed(WinEnv env)
    {
        if (env.IsFake || !OperatingSystem.IsWindows()) return Preview.Apps(env);
        return ReadRegistry();
    }

    const string UninstallPath = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall";

    [SupportedOSPlatform("windows")]
    static readonly (RegistryHive Hive, RegistryView View, string Label)[] Hives =
    [
        (RegistryHive.LocalMachine, RegistryView.Registry64, "HKLM64"),
        (RegistryHive.LocalMachine, RegistryView.Registry32, "HKLM32"),
        (RegistryHive.CurrentUser, RegistryView.Default, "HKCU"),
    ];

    [SupportedOSPlatform("windows")]
    static List<InstalledApp> ReadRegistry()
    {
        var apps = new List<InstalledApp>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var (hive, view, label) in Hives)
        {
            using var root = RegistryKey.OpenBaseKey(hive, view);
            using var uninstall = root.OpenSubKey(UninstallPath);
            if (uninstall is null) continue;
            foreach (var name in uninstall.GetSubKeyNames())
            {
                using var key = uninstall.OpenSubKey(name);
                // Sur un Windows 32 bits, les deux vues sont la même : on ne garde qu’un exemplaire.
                if (key is not null && Parse(name, label, n => key.GetValue(n)) is { } app && seen.Add(app.Name + "|" + app.Version)) apps.Add(app);
            }
        }
        return apps;
    }

    [GeneratedRegex(@"^(Microsoft (Visual C\+\+|\.NET|ASP\.NET|Windows Desktop Runtime|Update Health Tools|Edge|GameInput)|Windows (Software Development Kit|SDK|PC Health Check))", RegexOptions.IgnoreCase)]
    private static partial Regex SharedComponent();

    /// Une entrée du registre, ou nul si elle ne doit pas être proposée.
    public static InstalledApp? Parse(string keyName, string hive, Func<string, object?> value)
    {
        string? Text(string name) => (value(name) as string)?.Trim() is { Length: > 0 } s ? s : null;
        int Number(string name) => value(name) is int i ? i : 0;
        var name = Text("DisplayName");
        if (name is null || Number("SystemComponent") == 1 || Text("ParentKeyName") is not null) return null;
        if (Text("ReleaseType") is { } release && (release.Contains("Update", StringComparison.OrdinalIgnoreCase) || release.Contains("Hotfix", StringComparison.OrdinalIgnoreCase))) return null;
        // Bibliothèques partagées par d’autres programmes (Visual C++, .NET…) et morceaux de Windows : pas proposés.
        if (SharedComponent().IsMatch(name)) return null;
        var command = Number("WindowsInstaller") == 1 && Guid.TryParse(keyName, out _) ? $"MsiExec.exe /X{keyName}" : Text("UninstallString");
        if (command is null) return null;
        DateTime? date = DateTime.TryParseExact(Text("InstallDate"), "yyyyMMdd", CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out var d) ? d.ToUniversalTime() : null;
        return new InstalledApp
        {
            Key = $@"{hive}\{keyName}", Name = name, Publisher = Text("Publisher"), Version = Text("DisplayVersion"),
            InstallLocation = Text("InstallLocation")?.Trim('"').TrimEnd('\\') is { Length: > 0 } location ? location : null,
            UninstallCommand = command, EstimatedBytes = Number("EstimatedSize") * 1024L, InstallDate = date,
        };
    }

    /// L’app figure-t-elle encore dans le registre ?
    public static bool IsInstalled(InstalledApp app) => OperatingSystem.IsWindows() && KeyExists(app);

    [SupportedOSPlatform("windows")]
    static bool KeyExists(InstalledApp app)
    {
        var slash = app.Key.IndexOf('\\');
        var label = app.Key[..slash];
        var (hive, view, _) = Hives.First(h => h.Label == label);
        using var root = RegistryKey.OpenBaseKey(hive, view);
        using var key = root.OpenSubKey($@"{UninstallPath}\{app.Key[(slash + 1)..]}");
        return key is not null;
    }

    /// Lance le désinstalleur de l’app (Windows demande l’autorisation s’il en faut une) et attend qu’elle
    /// ait quitté le registre. Beaucoup de désinstalleurs passent la main à une copie d’eux-mêmes et se ferment
    /// aussitôt : on attend tant qu’un programme lancé depuis le dossier temporaire tourne encore.
    /// Un désinstalleur déclaré pour le seul compte (HKCU) a pu être écrit par n’importe quel programme de la session :
    /// il ne tourne jamais avec les droits d’administrateur.
    public static bool MustNotRun(InstalledApp app, bool admin) => admin && app.Key.StartsWith("HKCU", StringComparison.OrdinalIgnoreCase);

    public static async Task<bool> Uninstall(InstalledApp app, WinEnv env, CancellationToken cancel)
    {
        if (!env.CanModify || MustNotRun(app, Environment.IsPrivilegedProcess)) return false;
        var (file, arguments) = CommandLine.Split(Environment.ExpandEnvironmentVariables(app.UninstallCommand));
        var started = DateTime.Now;
        using var process = Shell.Start(file, arguments, shellExecute: true);
        if (process is null) return false;
        var quietSince = (DateTime?)null;
        try
        {
            while (!cancel.IsCancellationRequested)
            {
                await Task.Delay(1000, cancel);
                if (!IsInstalled(app)) return true;
                var busy = !process.HasExited || HelperRunning(started, env.Temp);
                if (busy) { quietSince = null; continue; }
                quietSince ??= DateTime.UtcNow;
                if (DateTime.UtcNow - quietSince > TimeSpan.FromSeconds(5)) break;
            }
        }
        catch (OperationCanceledException) { }
        return !IsInstalled(app);
    }

    static bool HelperRunning(DateTime since, string temp) => Process.GetProcesses().Any(p =>
    {
        try { return p.StartTime > since && p.MainModule?.FileName.StartsWith(temp, StringComparison.OrdinalIgnoreCase) == true; }
        catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception) { return false; }
        finally { p.Dispose(); }
    });

    // MARK: - Fichiers laissés par une app

    /// Noms qu’une app ne peut pas revendiquer seule : dossiers partagés ou propres à Windows.
    static readonly HashSet<string> GenericNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "Microsoft", "Windows", "Common Files", "Programs", "Packages", "Temp", "Google", "Adobe", "Intel", "NVIDIA", "AMD", "Apple",
        "Default", "User Data", "Cache", "Data", "Program Files", "ProgramData", "Application Data", "Local", "Roaming", "LocalLow", "Mozilla",
        "bin", "app", "x64", "x86", "Tools", "Common",
    };

    public static bool IsSafeComponent(string name) =>
        name.Length >= 2 && name.Trim() == name && !name.Contains('/') && !name.Contains('\\') && !name.Contains("..") && name.IndexOfAny(Path.GetInvalidFileNameChars()) < 0 && !name.Contains(':');

    static bool IsSafeName(string name) => name.Length >= 3 && IsSafeComponent(name) && !GenericNames.Contains(name);

    [GeneratedRegex(@"\s*\(.*?\)")]
    private static partial Regex Parentheses();

    [GeneratedRegex(@"\s+(v|version\s*)?\d+([.\-]\d+)*\b.*$", RegexOptions.IgnoreCase)]
    private static partial Regex TrailingVersion();

    /// « 7-Zip 24.08 (x64) » → « 7-Zip », « Mozilla Firefox (x64 fr) » → « Mozilla Firefox ».
    public static string CleanName(string name) => TrailingVersion().Replace(Parentheses().Replace(name, ""), "").Trim(' ', '-');

    [GeneratedRegex(@"[,.]?\s+(Inc|Corporation|Corp|Ltd|LLC|GmbH|S\.?A\.?S?|AB|B\.?V|Co|Limited|Software|Technologies)\.?$", RegexOptions.IgnoreCase)]
    private static partial Regex CompanySuffix();

    /// « Mozilla Corporation » → « Mozilla » ; « Spotify AB » → « Spotify ».
    static IEnumerable<string> PublisherFolders(string? publisher)
    {
        if (publisher is null) yield break;
        var clean = publisher.Trim();
        for (var previous = ""; previous != clean;) { previous = clean; clean = CompanySuffix().Replace(clean, "").Trim(); }
        if (IsSafeComponent(clean)) yield return clean;
        var first = clean.Split(' ')[0];
        if (first != clean && first.Length >= 3 && IsSafeComponent(first)) yield return first;
    }

    static IEnumerable<string> FolderNames(InstalledApp app)
    {
        var names = new[] { CleanName(app.Name), app.InstallLocation is { } location ? Path.GetFileName(location) : "" };
        return names.Where(IsSafeName).Distinct(StringComparer.OrdinalIgnoreCase);
    }

    /// Dossiers de données qui porteraient le nom de l’app : %APPDATA%\Nom, %LOCALAPPDATA%\Éditeur\Nom…
    static IEnumerable<string> Candidates(InstalledApp app, WinEnv env)
    {
        var publishers = PublisherFolders(app.Publisher).ToList();
        foreach (var root in new[] { env.Roaming, env.Local, env.ProgramData })
            foreach (var name in FolderNames(app))
            {
                yield return Path.Combine(root, name);
                foreach (var publisher in publishers.Where(p => !p.Equals(name, StringComparison.OrdinalIgnoreCase)))
                {
                    yield return Path.Combine(root, publisher, name);
                    // « Mozilla Firefox » de l’éditeur « Mozilla » range ses données dans Mozilla\Firefox.
                    if (name.StartsWith(publisher + " ", StringComparison.OrdinalIgnoreCase) && name[(publisher.Length + 1)..] is var rest && IsSafeName(rest))
                        yield return Path.Combine(root, publisher, rest);
                }
            }
    }

    /// Ce que l’app a laissé et qui existe : son dossier d’installation (s’il reste après la désinstallation)
    /// et ses dossiers de données. Un dossier qu’une autre app installée pourrait revendiquer n’est jamais proposé.
    public static List<string> Leftovers(InstalledApp app, WinEnv env, IReadOnlyCollection<InstalledApp> others)
    {
        var theirs = new HashSet<string>(others.SelectMany(o => Candidates(o, env)), StringComparer.OrdinalIgnoreCase);
        var found = Candidates(app, env).Where(p => !theirs.Contains(p) && Directory.Exists(p)).ToList();
        if (SafeInstallLocation(app, env, others) is { } location && Directory.Exists(location)) found.Insert(0, location);
        return [.. found.Distinct(StringComparer.OrdinalIgnoreCase)];
    }

    /// Dossier d’installation, s’il est bien dans Program Files (ou %LOCALAPPDATA%\Programs), porte le nom
    /// de l’app ou de son éditeur et ne contient ni ne fait partie de celui d’une autre app.
    public static string? SafeInstallLocation(InstalledApp app, WinEnv env, IReadOnlyCollection<InstalledApp> others)
    {
        if (Full(app.InstallLocation) is not { } location) return null;
        var separator = Path.DirectorySeparatorChar;
        if (!env.ProgramFiles.Any(root => location.StartsWith(root.TrimEnd(separator) + separator, StringComparison.OrdinalIgnoreCase))) return null;
        if (!IsSafeName(Path.GetFileName(location))) return null;
        // Le dossier doit porter le nom de l’app ou de son éditeur : « VideoLAN\VLC » oui, « bin » non.
        var folder = Scanner.Normalize(Path.GetFileName(location));
        if (folder.Length < 3 || !Scanner.Normalize($"{app.Name} {app.Publisher}").Contains(folder)) return null;
        foreach (var other in others.Select(o => Full(o.InstallLocation)).OfType<string>())
            if (other.Equals(location, StringComparison.OrdinalIgnoreCase) || other.StartsWith(location + separator, StringComparison.OrdinalIgnoreCase) || location.StartsWith(other + separator, StringComparison.OrdinalIgnoreCase))
                return null;
        return location;
    }

    static string? Full(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) return null;
        try { return Path.TrimEndingDirectorySeparator(Path.GetFullPath(path)); }
        catch (Exception e) when (e is ArgumentException or NotSupportedException or PathTooLongException) { return null; }
    }

    // MARK: - Restes d’apps disparues

    /// Dossiers de données de Windows, des pilotes et des outils partagés : jamais proposés.
    static readonly HashSet<string> KeptFolders =
    [
        "microsoft", "windows", "packages", "temp", "tmp", "comms", "connecteddevicesplatform", "d3dscache", "crashdumps", "programs", "publishers",
        "virtualstore", "packagecache", "placeholdertilelogofolder", "applicationdata", "history", "nvidia", "nvidiacorporation", "amd", "ati", "intel",
        "realtek", "dell", "hp", "lenovo", "asus", "acer", "msi", "ssh", "usoprivate", "usoshared", "windowsholographicdevices", "isolatedstorage",
        "diagnostics", "epure", "npmcache", "npm", "pip", "yarn", "gobuild", "pnpm", "nuget", "squirreltemp", "google", "adobe", "apple", "applecomputer",
        "sun", "java", "oracle", "mozilla", "peerdistrepub", "softwaredistribution", "templates", "desktop", "documents", "startmenu", "favorites",
    ];

    /// Mots trop courants pour rattacher un dossier à une app.
    static readonly HashSet<string> GenericWords =
    [
        "microsoft", "corporation", "software", "systems", "technologies", "update", "edition", "version", "runtime", "driver", "drivers", "tools",
        "service", "services", "windows", "limited", "company", "group", "games", "game", "player", "desktop", "client", "64bit", "32bit",
    ];

    /// Noms (normalisés) sous lesquels une app installée ou un programme ouvert peut ranger ses données.
    public static HashSet<string> Tokens(IEnumerable<InstalledApp> apps, IEnumerable<string> processes)
    {
        var tokens = new HashSet<string>(processes.Select(Scanner.Normalize).Where(t => t.Length >= 3));
        foreach (var app in apps)
        {
            var words = $"{app.Name} {app.Publisher}".Split(' ', '-', '_', '.', ',', '(', ')').Select(Scanner.Normalize).Where(w => w.Length >= 4 && !GenericWords.Contains(w));
            var folders = new[] { app.InstallLocation, Path.GetDirectoryName(app.InstallLocation ?? ""), Path.GetDirectoryName(CommandLine.Split(app.UninstallCommand).File) }
                .Where(p => !string.IsNullOrEmpty(p)).Select(p => Scanner.Normalize(Path.GetFileName(p!)));
            foreach (var token in words.Concat(folders).Append(Scanner.Normalize(app.Name)).Append(Scanner.Normalize(CleanName(app.Name))))
                if (token.Length >= 3) tokens.Add(token);
        }
        return tokens;
    }

    /// Un dossier de données appartient-il à une app disparue ? Rapprochement large, par prudence :
    /// le moindre lien avec une app installée ou ouverte le fait garder.
    public static bool IsOrphanFolder(string folderName, IReadOnlySet<string> tokens)
    {
        if (folderName.StartsWith('{') || folderName.StartsWith('.')) return false;
        var name = Scanner.Normalize(folderName);
        if (name.Length < 3 || KeptFolders.Contains(name) || new[] { "regid", "microsoft", "windows", "nvidia", "intel", "package" }.Any(name.StartsWith)) return false;
        return !tokens.Any(t => t == name || t.Length >= 4 && name.Contains(t) || name.Length >= 4 && t.Contains(name));
    }

    public static List<ScanItem> ScanOrphans(WinEnv env, IReadOnlySet<string> running, ScanProgress progress, Func<string, long> measure)
    {
        var tokens = Tokens(Installed(env), running);
        var groups = new SortedDictionary<string, List<string>>();
        foreach (var root in new[] { env.Roaming, env.Local, env.ProgramData })
            foreach (var folder in Scanner.Subfolders(root).Where(f => IsOrphanFolder(Path.GetFileName(f), tokens)))
            {
                var key = Scanner.Normalize(Path.GetFileName(folder));
                if (!groups.TryGetValue(key, out var list)) groups[key] = list = [];
                list.Add(folder);
            }
        // Modifié il y a moins de 3 mois : un outil s’en sert sans doute encore.
        var cutoff = DateTime.UtcNow - TimeSpan.FromDays(90);
        var found = new List<ScanItem>();
        var index = 0;
        foreach (var (key, folders) in groups)
        {
            progress.Report((double)index++ / groups.Count, () => L.F("Restes d’apps · {0}", Path.GetFileName(folders[0])));
            var lastUse = folders.Max(Scanner.LatestModification);
            if (lastUse >= cutoff) continue;
            var files = folders.Select(f => new RelatedFile(f, measure(f))).OrderByDescending(f => f.Size).ToList();
            if (files.Sum(f => f.Size) is var total && total == 0) continue;
            found.Add(new ScanItem
            {
                Id = "orphan:" + key, Path = files[0].Path, Name = Path.GetFileName(files[0].Path),
                Detail = L.F("App introuvable sur ce PC · {0}", env.Tilde(files[0].Path)), Size = total, Kind = Page.Orphans, Date = lastUse, Related = files.Skip(1).ToList(),
            });
        }
        return [.. found.OrderByDescending(i => i.Size)];
    }
}

/// Lignes de commande du registre (désinstalleurs, programmes au démarrage).
public static class CommandLine
{
    /// Sépare le programme de ses arguments : « "C:\A B\x.exe" /S », mais aussi « C:\A B\x.exe /S » sans guillemets.
    public static (string File, string Arguments) Split(string command)
    {
        command = command.Trim();
        if (command.StartsWith('"'))
        {
            var end = command.IndexOf('"', 1);
            return end < 0 ? (command.Trim('"'), "") : (command[1..end], command[(end + 1)..].Trim());
        }
        foreach (var extension in new[] { ".exe", ".com", ".bat", ".cmd", ".lnk" })
        {
            var at = command.IndexOf(extension, StringComparison.OrdinalIgnoreCase);
            if (at > 0 && (at + extension.Length == command.Length || command[at + extension.Length] == ' '))
                return (command[..(at + extension.Length)], command[(at + extension.Length)..].Trim());
        }
        var space = command.IndexOf(' ');
        return space < 0 ? (command, "") : (command[..space], command[(space + 1)..].Trim());
    }
}
