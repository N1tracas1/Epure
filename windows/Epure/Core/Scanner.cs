using System.Globalization;
using System.Security;
using System.Security.Cryptography;
using System.Text.RegularExpressions;

namespace Epure.Core;

/// Analyses du disque. Chaque rubrique enchaîne une ou plusieurs étapes.
public static partial class Scanner
{
    /// Ce que l’analyse n’a pas pu voir : signalé à l’écran au lieu de passer pour « rien trouvé ».
    sealed class Issues { public int Unreadable, Partial, CloudOnly; }

    sealed record Context(WinEnv Env, ScanOptions Options, ScanProgress Progress)
    {
        public Issues Issues { get; } = new();

        /// Dossiers personnels (sans doublon : Documents peut se trouver dans OneDrive, par exemple).
        public string[] UserFolders => [.. new[] { Env.Downloads, Env.Documents, Env.Desktop, Env.Videos }
            .Where(Directory.Exists).Distinct(StringComparer.OrdinalIgnoreCase)];
    }

    delegate List<ScanItem> Step(Context c, List<string> notes);

    sealed record FileEntry(string Path, long Size, DateTime Modified, DateTime Created);

    static readonly TimeSpan Day = TimeSpan.FromDays(1);

    public static ScanReport Run(Page page, WinEnv env, ScanOptions options, ScanProgress progress)
    {
        Step[] steps = page switch
        {
            Page.Home => [Junk, SystemFiles, LargeFiles, PhoneBackups, DeviceFirmware, Downloads, Developer, Orphans, Trash],
            Page.Junk => [Junk],
            Page.System => [SystemFiles],
            Page.LargeFiles => [LargeFiles, PhoneBackups, DeviceFirmware, RestorePoints],
            Page.Duplicates => [Duplicates],
            Page.Downloads => [Downloads],
            Page.Developer => [Developer],
            Page.Hidden => [HiddenFiles],
            Page.Apps => [Applications],
            Page.Orphans => [Orphans],
            Page.Startup => [StartupPrograms],
            Page.Trash => [Trash],
            _ => [],
        };
        var c = new Context(env, options, progress);
        var items = new List<ScanItem>();
        var notes = new List<string>();
        for (var i = 0; i < steps.Length; i++)
        {
            progress.BeginPhase(i, steps.Length);
            items.AddRange(steps[i](c, notes));
        }
        items = WithoutOrphanContents(items);
        if (c.Issues.Unreadable > 0)
            notes.Add(L.P(c.Issues.Unreadable, "{0} dossier illisible : Windows en a refusé l’accès.", "{0} dossiers illisibles : Windows en a refusé l’accès."));
        if (c.Issues.Partial > 0)
            notes.Add(L.P(c.Issues.Partial, "Certaines tailles sont sous-estimées : {0} élément contient des fichiers protégés.", "Certaines tailles sont sous-estimées : {0} éléments contiennent des fichiers protégés."));
        if (c.Issues.CloudOnly > 0)
            notes.Add(L.P(c.Issues.CloudOnly, "{0} fichier stocké seulement dans OneDrive n’a pas été comparé, pour ne pas le télécharger.", "{0} fichiers stockés seulement dans OneDrive n’ont pas été comparés, pour ne pas les télécharger."));
        return new ScanReport(items, notes);
    }

    /// Un reste d’app emporte tout son dossier : ce qui s’y trouve déjà (ses caches…) n’est pas compté une deuxième fois.
    public static List<ScanItem> WithoutOrphanContents(List<ScanItem> items)
    {
        var orphans = items.Where(i => i.Kind == Page.Orphans).SelectMany(i => i.Related.Select(r => r.Path).Prepend(i.Path)).ToList();
        return orphans.Count == 0 ? items
            : [.. items.Where(i => i.Kind == Page.Orphans || !orphans.Any(o => IsSameOrInside(i.Path, o)))];
    }

    internal static bool IsSameOrInside(string path, string folder) =>
        path.Equals(folder, StringComparison.OrdinalIgnoreCase)
        || path.StartsWith(folder.TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase);

    // MARK: - Fichiers inutiles

    /// Dossiers de cache des navigateurs et des apps (Electron, Chromium) : recréés à l’ouverture.
    static readonly HashSet<string> CacheFolderNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "GrShaderCache", "ShaderCache", "cache2", "startupCache",
    };

    /// Navigateurs : dossier dans %LOCALAPPDATA%, nom affiché, programme.
    static readonly (string Path, string Name, string Process)[] Browsers =
    [
        (@"Google\Chrome\User Data", "Google Chrome", "chrome"),
        (@"Microsoft\Edge\User Data", "Microsoft Edge", "msedge"),
        (@"BraveSoftware\Brave-Browser\User Data", "Brave", "brave"),
        (@"Vivaldi\User Data", "Vivaldi", "vivaldi"),
        (@"Opera Software\Opera Stable", "Opera", "opera"),
        (@"Opera Software\Opera GX Stable", "Opera GX", "opera"),
        (@"Mozilla\Firefox\Profiles", "Firefox", "firefox"),
    ];

    /// Caches de Windows dans %LOCALAPPDATA% : on vide leur contenu, le dossier reste.
    internal static readonly (string[] Paths, string Name)[] WindowsCaches =
    [
        ([@"CrashDumps"], "Rapports de plantage des apps"),
        ([@"Microsoft\Windows\WER\ReportArchive", @"Microsoft\Windows\WER\ReportQueue"], "Rapports d’erreurs de Windows"),
        ([@"D3DSCache", @"NVIDIA\DXCache", @"NVIDIA\GLCache", @"AMD\DxCache", @"AMD\DxcCache", @"AMD\GLCache", @"AMD\VkCache", @"Intel\ShaderCache"], "Cache graphique (DirectX et carte vidéo)"),
        ([@"Microsoft\Windows\INetCache"], "Cache Internet de Windows"),
    ];

    /// Dossiers d’apps où l’on ne cherche pas de caches génériques (gérés à part, ou propres à Windows).
    static readonly HashSet<string> SkippedAppFolders = new(StringComparer.OrdinalIgnoreCase) { "Packages", "Temp", "Microsoft", "Google", "BraveSoftware", "Vivaldi", "Opera Software", "Mozilla", "NVIDIA", "AMD", "Intel" };

    static List<ScanItem> Junk(Context c, List<string> notes)
    {
        var found = new List<ScanItem>();
        var env = c.Env;

        // Fichiers temporaires de plus d’un jour : ceux d’aujourd’hui servent peut-être encore.
        var cutoff = DateTime.UtcNow - Day;
        var temp = Children(env.Temp, c).Where(path => LastWrite(path) < cutoff).ToList();
        if (temp.Count > 0)
            found.Add(Contents(c, "junk:temp", env.Temp, L.T("Fichiers temporaires"), L.F("Plus d’un jour, recréés au besoin · {0}", env.Tilde(env.Temp)), temp, recommended: true));

        foreach (var (paths, name) in WindowsCaches)
        {
            var folders = paths.Select(p => Path.Combine(env.Local, Native(p))).ToList();
            var contents = folders.SelectMany(p => Children(p, c)).ToList();
            if (contents.Count > 0)
                found.Add(Contents(c, "junk:" + name, folders[0], L.T(name), L.F("Recréé par Windows au besoin · {0}", env.Tilde(folders[0])), contents, recommended: true));
        }

        foreach (var (relative, name, process) in Browsers)
        {
            var root = Path.Combine(env.Local, Native(relative));
            if (!Directory.Exists(root)) continue;
            c.Progress.Report(null, () => L.F("Fichiers temporaires · {0}", name));
            // Le dossier du navigateur et chacun de ses profils (Default, Profile 1…).
            var caches = Subfolders(root).Prepend(root).SelectMany(Subfolders).Where(p => CacheFolderNames.Contains(Path.GetFileName(p))).ToList();
            if (caches.Count == 0) continue;
            var open = c.Options.RunningProcesses.Contains(process);
            var detail = open ? L.F("Navigateur ouvert : ferme-le avant de nettoyer · {0}", env.Tilde(root)) : L.F("Cache du navigateur · {0}", env.Tilde(root));
            found.Add(Contents(c, "junk:browser:" + name, root, name, detail, caches, recommended: !open));
        }

        // Caches des autres apps : %APPDATA%\<App>\Cache, %LOCALAPPDATA%\<Éditeur>\<App>\GPUCache…
        foreach (var bas in new[] { env.Roaming, env.Local })
        {
            foreach (var app in Subfolders(bas).Where(p => !SkippedAppFolders.Contains(Path.GetFileName(p))).SelectMany(p => Subfolders(p).Prepend(p)))
            {
                var caches = Subfolders(app).Where(p => CacheFolderNames.Contains(Path.GetFileName(p))).ToList();
                if (caches.Count == 0) continue;
                c.Progress.Report(null, () => L.F("Fichiers temporaires · {0}", Path.GetFileName(app)));
                var name = AppFolderName(app, bas);
                var open = IsRunning(name, c.Options.RunningProcesses);
                var detail = open ? L.F("App ouverte : quitte-la avant de nettoyer · {0}", env.Tilde(app)) : L.F("Fichiers temporaires · {0}", env.Tilde(app));
                found.Add(Contents(c, "junk:app:" + app, app, name, detail, caches, recommended: !open));
            }
        }

        found.AddRange(OldLogs(c));
        return [.. found.Where(i => i.Size > 0).OrderByDescending(i => i.Size)];
    }

    /// « Discord », ou « Microsoft Teams » pour %APPDATA%\Microsoft\Teams.
    static string AppFolderName(string folder, string bas)
    {
        var parent = Path.GetDirectoryName(folder)!;
        return string.Equals(parent, bas, StringComparison.OrdinalIgnoreCase) ? Path.GetFileName(folder) : $"{Path.GetFileName(parent)} {Path.GetFileName(folder)}";
    }

    /// Une app est ouverte si l’un de ses mots désigne un programme en cours (« Microsoft Teams » → teams).
    public static bool IsRunning(string appName, IReadOnlySet<string> processes)
    {
        var whole = Normalize(appName);
        return processes.Contains(whole) || appName.Split(' ', StringSplitOptions.RemoveEmptyEntries)
            .Select(Normalize).Any(word => word.Length >= 4 && processes.Contains(word));
    }

    /// Minuscules, lettres et chiffres seulement : « Microsoft Teams » → « microsoftteams ».
    public static string Normalize(string text) => new([.. text.ToLowerInvariant().Where(char.IsLetterOrDigit)]);

    static ScanItem Contents(Context c, string id, string path, string name, string detail, List<string> contents, bool recommended, Page kind = Page.Junk)
    {
        long total = 0;
        foreach (var item in contents) total += Measure(item, c);
        return new ScanItem
        {
            Id = id, Path = path, Name = name, Detail = detail, Size = total, Kind = kind,
            Date = contents.Select(LastWrite).DefaultIfEmpty().Max(), Recommended = recommended, Contents = contents,
        };
    }

    /// Journaux d’activité de plus de 20 Mo, pas modifiés depuis 30 jours.
    static IEnumerable<ScanItem> OldLogs(Context c)
    {
        var cutoff = DateTime.UtcNow - 30 * Day;
        return Files([c.Env.Local, c.Env.Roaming], c, skip: ["Packages", "Temp", "INetCache"])
            .Where(f => f.Size >= 20 * 1_048_576L && f.Modified < cutoff && f.Path.EndsWith(".log", StringComparison.OrdinalIgnoreCase))
            .Select(f => new ScanItem
            {
                Id = f.Path, Path = f.Path, Name = Path.GetFileName(f.Path), Detail = L.F("Ancien journal d’activité · {0}", c.Env.Tilde(Path.GetDirectoryName(f.Path)!)),
                Size = f.Size, Kind = Page.Junk, Date = f.Modified, Recommended = true,
            });
    }

    // MARK: - Gros fichiers

    static List<ScanItem> LargeFiles(Context c, List<string> notes) =>
        [.. Files(c.UserFolders, c).Where(f => f.Size >= c.Options.LargeFileThreshold).OrderByDescending(f => f.Size).Select(f => new ScanItem
        {
            Id = f.Path, Path = f.Path, Name = Path.GetFileName(f.Path), Detail = c.Env.Tilde(Path.GetDirectoryName(f.Path)!),
            Size = f.Size, Kind = Page.LargeFiles, Date = f.Modified,
        })];

    /// Sauvegardes d’iPhone et d’iPad faites par iTunes ou l’app Appareils Apple : souvent plusieurs Go.
    static List<ScanItem> PhoneBackups(Context c, List<string> notes)
    {
        var roots = new[] { Path.Combine(c.Env.Roaming, "Apple Computer", "MobileSync", "Backup"), Path.Combine(c.Env.Home, "Apple", "MobileSync", "Backup") };
        var found = new List<ScanItem>();
        foreach (var folder in roots.SelectMany(Subfolders))
        {
            c.Progress.Report(null, () => L.F("Sauvegardes d’iPhone · {0}", Path.GetFileName(folder)));
            var info = ReadBackupInfo(Path.Combine(folder, "Info.plist"));
            var size = Measure(folder, c);
            if (size == 0) continue;
            found.Add(new ScanItem
            {
                Id = folder, Path = folder, Name = L.F("Sauvegarde de {0}", info.Device ?? L.T("appareil inconnu")),
                Detail = L.T("Sauvegarde d’iPhone ou d’iPad · garde la plus récente de chaque appareil que tu utilises encore"),
                Size = size, Kind = Page.LargeFiles, Date = info.Date ?? LastWrite(folder),
            });
        }
        return found;
    }

    /// Systèmes d’iPhone et d’iPad (.ipsw) gardés par iTunes après une mise à jour : plusieurs Go chacun.
    static List<ScanItem> DeviceFirmware(Context c, List<string> notes)
    {
        var roots = new[] { "iPhone", "iPad", "iPod" }.Select(d => Path.Combine(c.Env.Roaming, "Apple Computer", "iTunes", $"{d} Software Updates")).ToList();
        return [.. Files(roots, c).Where(f => f.Path.EndsWith(".ipsw", StringComparison.OrdinalIgnoreCase)).Select(f => new ScanItem
        {
            Id = f.Path, Path = f.Path, Name = Path.GetFileName(f.Path), Detail = L.T("Système d’iPhone ou d’iPad déjà installé · iTunes le retélécharge au besoin"),
            Size = f.Size, Kind = Page.LargeFiles, Date = f.Modified, Recommended = true,
        })];
    }

    /// Points de restauration : signalés seulement, Windows les efface seul quand leur place est pleine.
    static List<ScanItem> RestorePoints(Context c, List<string> notes)
    {
        if (!c.Env.CanModify) return [];
        var output = Shell.PowerShell("(Get-CimInstance Win32_ShadowStorage -ErrorAction SilentlyContinue | Measure-Object UsedSpace -Sum).Sum", TimeSpan.FromSeconds(20))?.Output.Trim();
        if (long.TryParse(output, out var used) && used > 0)
            notes.Add(L.F("Les points de restauration de Windows occupent {0}. Windows les efface seul quand leur place est pleine : Épure n’y touche pas.", Format.Bytes(used)));
        return [];
    }

    /// Nom de l’appareil et date dans l’Info.plist d’une sauvegarde (format XML).
    public static (string? Device, DateTime? Date) ReadBackupInfo(string plist)
    {
        string text;
        try { text = File.ReadAllText(plist); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return (null, null); }
        string? Value(string key, string type) => Regex.Match(text, $@"<key>{Regex.Escape(key)}</key>\s*<{type}>([^<]*)</{type}>") is { Success: true } m ? m.Groups[1].Value : null;
        var date = DateTime.TryParse(Value("Last Backup Date", "date"), CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal, out var d) ? d : (DateTime?)null;
        return (Value("Device Name", "string") is { } name ? System.Net.WebUtility.HtmlDecode(name) : null, date);
    }

    // MARK: - Téléchargements

    static readonly HashSet<string> PartialExtensions = ["crdownload", "part", "partial", "download", "opdownload", "tmp"];
    static readonly HashSet<string> InstallerExtensions = ["msi", "msix", "msixbundle", "appx", "appxbundle", "iso"];
    static readonly HashSet<string> ArchiveExtensions = ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz"];

    [GeneratedRegex("setup|install|update|x64|x86|win64|win32|amd64|arm64")]
    private static partial Regex InstallerName();

    /// Pourquoi un élément de Téléchargements peut partir, ou nul s’il faut le garder.
    /// Règle pure (sans disque) pour pouvoir être testée : voir Epure.Tests.
    public static (string Reason, bool Recommended)? DownloadVerdict(string name, bool isDirectory, ISet<string> siblings, DateTime? lastUsed, DateTime now)
    {
        var lower = name.ToLowerInvariant();
        var extension = Path.GetExtension(lower).TrimStart('.');
        // Téléchargements en cours (Chrome, Edge, Firefox) : surtout ne pas y toucher.
        if (name.StartsWith('.') || lower == "desktop.ini" || PartialExtensions.Contains(extension)) return null;
        var age = lastUsed is { } used ? now - used : TimeSpan.MaxValue;
        if (!isDirectory)
        {
            // Un .exe peut être une app portable lancée d’ici : seuls les noms d’installeur comptent.
            if (InstallerExtensions.Contains(extension) || extension == "exe" && InstallerName().IsMatch(lower))
                return (L.T("Installeur : inutile une fois l’app installée"), age > 2 * Day); // le temps de finir l’installation
            if (ArchiveExtensions.Contains(extension))
            {
                var stem = Path.GetFileNameWithoutExtension(name);
                if (Path.GetExtension(stem).Equals(".tar", StringComparison.OrdinalIgnoreCase)) stem = Path.GetFileNameWithoutExtension(stem);
                if (siblings.Contains(stem)) return (L.T("Archive déjà décompressée à côté"), true);
            }
        }
        if (age > 90 * Day) return (L.T("Pas rouvert depuis plus de 3 mois"), false);
        return null;
    }

    static List<ScanItem> Downloads(Context c, List<string> notes)
    {
        var children = Children(c.Env.Downloads, c);
        var siblings = new HashSet<string>(children.Select(p => Path.GetFileName(p)), StringComparer.OrdinalIgnoreCase);
        var found = new List<ScanItem>();
        for (var i = 0; i < children.Count; i++)
        {
            var path = children[i];
            c.Progress.Report((double)i / children.Count, () => L.F("Téléchargements · {0}", Path.GetFileName(path)));
            var isFolder = Directory.Exists(path);
            // Windows ne note pas vraiment la dernière ouverture : on prend la plus récente des dates connues.
            var used = LastUse(path);
            if (DownloadVerdict(Path.GetFileName(path), isFolder, siblings, used, DateTime.UtcNow) is not { } verdict) continue;
            var size = Measure(path, c);
            if (size == 0) continue;
            found.Add(new ScanItem { Id = path, Path = path, Name = Path.GetFileName(path), Detail = verdict.Reason, Size = size, Kind = Page.Downloads, Date = used, Recommended = verdict.Recommended });
        }
        return [.. found.OrderByDescending(i => i.Size)];
    }

    // MARK: - Développement

    internal enum Base { Home, Local }

    /// Dossiers de travail d’outils de développement : (base, chemin, nom, explication, coché d’office).
    /// Sans explication : simple cache de téléchargement, « Cache de … » et coché d’office.
    internal static readonly (Base Base, string Path, string Name, string? Reason, bool Recommended)[] DeveloperFolders =
    [
        (Base.Local, @"pnpm\store", "pnpm", "Paquets de pnpm, retéléchargés au besoin", true),
        (Base.Local, @"go-build", "Go", "Fichiers de compilation de Go, recréés à la prochaine compilation", true),
        (Base.Local, @"Microsoft\vscode-cpptools\ipch", "IntelliSense C++", "Index de Visual Studio Code, recréé à l’ouverture", true),
        (Base.Home, @".nuget\packages", "NuGet", "Paquets NuGet, retéléchargés à la prochaine compilation", true),
        (Base.Home, @".m2\repository", "Maven", "Bibliothèques Maven, retéléchargées à la prochaine compilation", false),
        (Base.Local, @"Pub\Cache", "Dart Pub", "Paquets Dart et Flutter, retéléchargés à la prochaine compilation", false),
        (Base.Home, @".gradle\wrapper\dists", "Gradle Wrapper", "Versions de Gradle téléchargées, retéléchargées au besoin", false),
        (Base.Local, @"npm-cache\_cacache", "npm", null, true),
        (Base.Local, @"Yarn\Cache", "Yarn", null, true),
        (Base.Local, @"pip\Cache", "pip", null, true),
        (Base.Local, @"NuGet\v3-cache", "NuGet (HTTP)", null, true),
        (Base.Local, @"node-gyp\Cache", "node-gyp", null, true),
        (Base.Local, @"Composer", "Composer", null, true),
        (Base.Home, @".gradle\caches", "Gradle", null, true),
        (Base.Home, @".cargo\registry\cache", "Cargo", null, true),
        (Base.Home, @".rustup\downloads", "Rustup", null, true),
        (Base.Home, @".bun\install\cache", "Bun", null, true),
        (Base.Home, @".android\cache", "Android SDK", null, true),
        (Base.Home, @".android\build-cache", "Android Gradle", null, true),
        (Base.Home, @".docker\buildx\cache", "Docker BuildX", null, true),
        (Base.Home, @".kube\cache", "Kubernetes", null, true),
        (Base.Home, @".sonar\cache", "SonarQube", null, true),
        (Base.Home, @".expo\versions-cache", "Expo", null, true),
    ];

    /// Dossiers personnels où l’on ne cherche pas de projets (médias, données d’apps, synchronisation).
    static readonly HashSet<string> SkippedHomeFolders = new(StringComparer.OrdinalIgnoreCase)
        { "AppData", "Music", "Pictures", "Videos", "Saved Games", "Searches", "Links", "Contacts", "Favorites", "3D Objects", "Apple" };

    static List<ScanItem> Developer(Context c, List<string> notes)
    {
        var found = new List<ScanItem>();
        for (var i = 0; i < DeveloperFolders.Length; i++)
        {
            var folder = DeveloperFolders[i];
            var path = Path.Combine(folder.Base == Base.Home ? c.Env.Home : c.Env.Local, Native(folder.Path));
            if (!Directory.Exists(path)) continue;
            c.Progress.Report((double)i / (DeveloperFolders.Length + 1), () => L.F("Outils de développement · {0}", folder.Name));
            var size = Measure(path, c);
            if (size == 0) continue;
            found.Add(new ScanItem { Id = path, Path = path, Name = folder.Name, Detail = $"{(folder.Reason is { } reason ? L.T(reason) : L.F("Cache de {0}, retéléchargé au besoin", folder.Name))} · {c.Env.Tilde(path)}", Size = size, Kind = Page.Developer, Date = LastWrite(path), Recommended = folder.Recommended });
        }
        found.AddRange(StaleBuildFolders(c));
        return [.. found.OrderByDescending(i => i.Size)];
    }

    /// Les chemins des listes sont écrits à la Windows ; sur Mac (aperçu), on adapte le séparateur.
    public static string Native(string path) => path.Replace('\\', System.IO.Path.DirectorySeparatorChar);

    /// Dossiers recréés par un outil de projet : nom du dossier → (fichiers qui le prouvent, commande qui le recrée).
    /// Un marqueur commençant par « . » est une extension (« .csproj »). Même table que la version Mac.
    static readonly Dictionary<string, (string[] Markers, string Command)[]> BuildFolders = BuildFolderTable();

    static Dictionary<string, (string[] Markers, string Command)[]> BuildFolderTable()
    {
        (string[], string)[] node = [(["package.json"], "npm run build")];
        (string[], string)[] gradle = [(["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"], "gradle build")];
        (string[], string)[] python = [(["pyproject.toml", "requirements.txt", "setup.py", "Pipfile"], "python -m venv")];
        return new(StringComparer.OrdinalIgnoreCase)
        {
            ["node_modules"] = [(["package.json"], "npm install")],
            [".next"] = node, [".nuxt"] = node, [".svelte-kit"] = node, [".parcel-cache"] = node,
            ["target"] = [(["Cargo.toml"], "cargo build"), (["pom.xml"], "mvn package")],
            ["build"] = gradle, [".gradle"] = gradle, [".venv"] = python, ["venv"] = python,
            ["Pods"] = [(["Podfile"], "pod install")],
            [".dart_tool"] = [(["pubspec.yaml"], "flutter pub get")],
            ["obj"] = [([".csproj", ".fsproj", ".vbproj"], "dotnet build")],
        };
    }

    /// Commande qui recrée ce dossier de projet, ou null s’il n’est pas prouvé recréable (un « build » sans Gradle reste).
    public static string? RebuildCommand(string folder, ICollection<string> siblings) =>
        BuildFolders.TryGetValue(folder, out var rules)
            ? rules.FirstOrDefault(r => r.Markers.Any(m => m.StartsWith('.')
                ? siblings.Any(s => s.EndsWith(m, StringComparison.OrdinalIgnoreCase))
                : siblings.Contains(m, StringComparer.OrdinalIgnoreCase))).Command
            : null;

    /// Dossiers recréables (node_modules, target, .venv…) de projets sans modification depuis 30 jours.
    static IEnumerable<ScanItem> StaleBuildFolders(Context c)
    {
        var cutoff = DateTime.UtcNow - 30 * Day;
        static bool Skipped(string name) => SkippedHomeFolders.Contains(name) || name.StartsWith('.') || name.StartsWith("OneDrive", StringComparison.OrdinalIgnoreCase);
        var stack = new Stack<(string Path, int Depth)>(Subfolders(c.Env.Home).Where(p => !Skipped(Path.GetFileName(p))).Select(p => (p, 1)));
        while (stack.TryPop(out var entry))
        {
            var name = Path.GetFileName(entry.Path);
            if (BuildFolders.ContainsKey(name))
            {
                var project = Path.GetDirectoryName(entry.Path)!;
                var children = Children(project, c);
                if (RebuildCommand(name, [.. children.Select(Path.GetFileName)!]) is { } command)
                {
                    c.Progress.Report(null, () => L.F("Outils de développement · {0}", c.Env.Tilde(project)));
                    // Dernier travail : le fichier ou dossier le plus récemment modifié à la racine du projet.
                    var lastWork = children.Select(LastWrite).DefaultIfEmpty().Max();
                    if (lastWork >= cutoff) continue;
                    var size = Measure(entry.Path, c);
                    if (size == 0) continue;
                    yield return new ScanItem
                    {
                        Id = entry.Path, Path = entry.Path, Name = L.F("{0} de {1}", name, Path.GetFileName(project)),
                        Detail = L.F("Projet inactif, « {0} » recrée ce dossier · {1}", command, c.Env.Tilde(project)), Size = size, Kind = Page.Developer, Date = lastWork,
                    };
                    continue;
                }
            }
            if (entry.Depth >= 6) continue;
            // Pas de compteur d’erreurs ici : un dossier illisible ne cache pas un dossier de projet à nous.
            // Les dossiers cachés (.git…) sont sautés, sauf ceux qu’un outil recrée (.venv, .next…).
            foreach (var child in Subfolders(entry.Path).Where(p => Path.GetFileName(p) is var n && (!n.StartsWith('.') || BuildFolders.ContainsKey(n)))) stack.Push((child, entry.Depth + 1));
        }
    }

    // MARK: - Doublons

    static List<ScanItem> Duplicates(Context c, List<string> notes)
    {
        var candidates = Files(c.UserFolders, c, countCloudOnly: true).Where(f => f.Size >= c.Options.DuplicateThreshold).ToList();
        var groups = candidates.GroupBy(f => f.Size).Where(g => g.Count() > 1).ToList();
        var toHash = groups.Sum(g => g.Count());
        var hashed = 0;
        var duplicates = new List<ScanItem>();
        foreach (var group in groups)
        {
            var byHash = new Dictionary<string, List<FileEntry>>();
            foreach (var entry in group)
            {
                c.Progress.Report((double)hashed / toHash, () => L.F("Comparaison {0} sur {1} · {2}", hashed + 1, toHash, Path.GetFileName(entry.Path)));
                hashed++;
                if (Hash(entry.Path) is not { } hash) continue;
                if (!byHash.TryGetValue(hash, out var list)) byHash[hash] = list = [];
                list.Add(entry);
            }
            foreach (var entries in byHash.Values.Where(e => e.Count > 1))
            {
                // On conserve le fichier le plus ancien ; à égalité, celui au chemin le plus court.
                var ordered = entries.OrderBy(e => e.Created).ThenBy(e => e.Path.Length).ToList();
                var original = c.Env.Tilde(ordered[0].Path);
                duplicates.AddRange(ordered.Skip(1).Select(e => new ScanItem
                {
                    Id = e.Path, Path = e.Path, Name = Path.GetFileName(e.Path), Detail = L.F("Copie de {0}", original), Size = e.Size, Kind = Page.Duplicates, Date = e.Modified,
                }));
            }
        }
        // ponytail: pas de détection des liens physiques (rares dans les dossiers personnels de Windows), à ajouter si un faux doublon est signalé.
        return [.. duplicates.OrderByDescending(i => i.Size)];
    }

    static string? Hash(string path)
    {
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 1_048_576);
            return Convert.ToHexString(SHA256.HashData(stream));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    // MARK: - Rubriques à part (apps, démarrage, corbeille)

    static List<ScanItem> Applications(Context c, List<string> notes) => Apps.Scan(c.Env, c.Progress, notes, path => Measure(path, c));
    static List<ScanItem> Orphans(Context c, List<string> notes) => Apps.ScanOrphans(c.Env, c.Options.RunningProcesses, c.Progress, path => Measure(path, c));
    static List<ScanItem> StartupPrograms(Context c, List<string> notes) => Startup.Scan(c.Env, notes);
    static List<ScanItem> Trash(Context c, List<string> notes) => RecycleBin.Scan(c.Env, c.Progress);

    // MARK: - Mesure et parcours

    internal static readonly EnumerationOptions Shallow = new() { IgnoreInaccessible = false, RecurseSubdirectories = false, AttributesToSkip = 0 };

    /// Fichier disponible seulement dans le cloud (OneDrive) : il n’occupe pas de place, le lire le téléchargerait.
    public static bool IsCloudOnly(FileAttributes attributes) =>
        (attributes & (FileAttributes.Offline | (FileAttributes)0x40000 | (FileAttributes)0x400000)) != 0;

    static long Measure(string path, Context c)
    {
        var (bytes, complete) = Measure(path);
        if (!complete) c.Issues.Partial++;
        return bytes;
    }

    /// Place occupée par un fichier ou un dossier. Les jonctions (« Application Data »…) ne sont pas suivies :
    /// elles mènent ailleurs, parfois en boucle.
    public static (long Bytes, bool Complete) Measure(string path)
    {
        var file = new FileInfo(path);
        if (file.Exists) return (IsCloudOnly(file.Attributes) ? 0 : file.Length, true);
        if (!Directory.Exists(path)) return (0, true);
        long total = 0;
        var complete = true;
        var stack = new Stack<string>([path]);
        while (stack.TryPop(out var folder))
        {
            try
            {
                foreach (var entry in new DirectoryInfo(folder).EnumerateFileSystemInfos("*", Shallow))
                {
                    if (entry is DirectoryInfo directory) { if (!directory.Attributes.HasFlag(FileAttributes.ReparsePoint)) stack.Push(directory.FullName); }
                    else if (entry is FileInfo f && !IsCloudOnly(f.Attributes)) total += f.Length;
                }
            }
            catch (Exception e) when (e is UnauthorizedAccessException or IOException or SecurityException) { complete = false; }
        }
        return (total, complete);
    }

    /// Fichiers ordinaires des dossiers donnés (ni cachés, ni système), sous-dossiers compris.
    static List<FileEntry> Files(IEnumerable<string> roots, Context c, string[]? skip = null, bool countCloudOnly = false)
    {
        var results = new List<FileEntry>();
        var skipped = new HashSet<string>(skip ?? [], StringComparer.OrdinalIgnoreCase);
        var stack = new Stack<string>(roots.Where(Directory.Exists));
        while (stack.TryPop(out var folder))
        {
            try
            {
                foreach (var entry in new DirectoryInfo(folder).EnumerateFileSystemInfos("*", Shallow))
                {
                    if ((entry.Attributes & (FileAttributes.Hidden | FileAttributes.System)) != 0 || entry.Name.StartsWith('.')) continue;
                    if (entry is DirectoryInfo directory)
                    {
                        if (!directory.Attributes.HasFlag(FileAttributes.ReparsePoint) && !skipped.Contains(directory.Name)) stack.Push(directory.FullName);
                    }
                    else if (entry is FileInfo file)
                    {
                        if (IsCloudOnly(file.Attributes)) { if (countCloudOnly) c.Issues.CloudOnly++; continue; }
                        results.Add(new FileEntry(file.FullName, file.Length, file.LastWriteTimeUtc, file.CreationTimeUtc));
                    }
                }
                c.Progress.Report(null, () => L.F("{0} fichiers parcourus · {1}", results.Count, c.Env.Tilde(folder)));
            }
            catch (Exception e) when (e is UnauthorizedAccessException or IOException or SecurityException) { c.Issues.Unreadable++; }
        }
        return results;
    }

    /// Éléments directement dans un dossier ; un dossier existant mais illisible est signalé.
    static List<string> Children(string folder, Context c)
    {
        if (!Directory.Exists(folder)) return [];
        try { return [.. Directory.EnumerateFileSystemEntries(folder)]; }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or SecurityException) { c.Issues.Unreadable++; return []; }
    }

    /// Sous-dossiers (sans les jonctions), ou rien si le dossier est absent ou illisible.
    public static IEnumerable<string> Subfolders(string folder)
    {
        if (!Directory.Exists(folder)) return [];
        try
        {
            return [.. new DirectoryInfo(folder).EnumerateDirectories("*", Shallow)
                .Where(d => !d.Attributes.HasFlag(FileAttributes.ReparsePoint)).Select(d => d.FullName)];
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or SecurityException) { return []; }
    }

    public static DateTime LastWrite(string path)
    {
        try { return File.Exists(path) ? File.GetLastWriteTimeUtc(path) : Directory.GetLastWriteTimeUtc(path); }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException) { return DateTime.MinValue; }
    }

    /// La plus récente des dates connues (création = téléchargement, modification, dernier accès).
    static DateTime? LastUse(string path)
    {
        try
        {
            FileSystemInfo info = File.Exists(path) ? new FileInfo(path) : new DirectoryInfo(path);
            return new[] { info.CreationTimeUtc, info.LastWriteTimeUtc, info.LastAccessTimeUtc }.Max();
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException) { return null; }
    }

    /// Date de la dernière modification d’un fichier, ou du plus récent fichier d’un dossier.
    public static DateTime LatestModification(string path)
    {
        var latest = LastWrite(path);
        if (!Directory.Exists(path)) return latest;
        try
        {
            foreach (var file in new DirectoryInfo(path).EnumerateFiles("*", new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.ReparsePoint }))
                if (file.LastWriteTimeUtc > latest) latest = file.LastWriteTimeUtc;
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException) { }
        return latest;
    }
}
