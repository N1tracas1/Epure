using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Epure.Core;
using Page = Epure.Core.Page;

namespace Epure.Tests;

/// Tests sans framework : chaque vérification ratée est affichée, le code de sortie compte les échecs.
static partial class Checks
{
    static int failures;

    static void Is(bool condition, string what)
    {
        if (condition) return;
        failures++;
        Console.WriteLine($"  ÉCHEC : {what}");
    }

    static void Equal<T>(T expected, T actual, string what) => Is(EqualityComparer<T>.Default.Equals(expected, actual), $"{what} : attendu « {expected} », obtenu « {actual} »");

    public static int Run()
    {
        L.Init("fr");
        var tests = new (string Name, Action Test)[]
        {
            ("Traductions", Translations),
            ("Téléchargements", Downloads),
            ("Dossiers de projet", BuildFolders),
            ("Historique", HistoryLog),
            ("Désinstalleurs du compte", UserUninstallers),
            ("Références après désinstallation", References),
            ("Noms d’apps", AppNames),
            ("Restes d’apps", Orphans),
            ("Dossiers laissés par une app", Leftovers),
            ("Fichiers de Windows", SystemFiles),
            ("Lignes de commande", CommandLines),
            ("Démarrage", StartupValues),
            ("Tâches, services et extensions", StartupSources),
            ("Corbeille", RecycleBinInfo),
            ("Doublons entre rubriques", Overlap),
            ("Carte du disque", DiskMapLayout),
            ("Sécurité", SecurityRules),
            ("Sauvegardes d’iPhone", BackupInfo),
            ("Arrière-plan", BackgroundRules),
            ("Optimisation", HealthChecks),
            ("Fichiers cachés", HiddenRules),
            ("Photos semblables", PhotoChecks),
            ("Boîte mail", MailChecks),
        };
        foreach (var (name, test) in tests)
        {
            var before = failures;
            try { test(); }
            catch (Exception e) { failures++; Console.WriteLine($"  ÉCHEC : exception {e}"); }
            Console.WriteLine($"{(failures == before ? "ok " : "!! ")} {name}");
        }
        Console.WriteLine(failures == 0 ? "Tout est bon." : $"{failures} échec(s).");
        return failures;
    }

    static string SourceFolder([CallerFilePath] string self = "") => Path.Combine(Path.GetDirectoryName(self)!, "..", "Epure");

    // MARK: Traductions

    [GeneratedRegex("""L\.[TF]\(\s*"((?:[^"\\]|\\.)*)"|L\.P\([^,]+,\s*"((?:[^"\\]|\\.)*)"\s*,\s*"((?:[^"\\]|\\.)*)"|\{l:T '([^']*)'\}""")]
    private static partial Regex Literal();

    [GeneratedRegex(@"\{\d+")]
    private static partial Regex Placeholder();

    /// Chaque texte français de l’interface a sa traduction anglaise, avec les mêmes valeurs {0}… ; aucune traduction orpheline.
    static void Translations()
    {
        var root = SourceFolder();
        var keys = new HashSet<string>();
        foreach (var file in Directory.EnumerateFiles(root, "*.*", SearchOption.AllDirectories)
                     .Where(f => (f.EndsWith(".cs") || f.EndsWith(".axaml")) && !f.Contains($"{Path.DirectorySeparatorChar}obj{Path.DirectorySeparatorChar}")))
            foreach (Match m in Literal().Matches(File.ReadAllText(file)))
                foreach (var g in m.Groups.Cast<Group>().Skip(1).Where(g => g.Success))
                    keys.Add(Regex.Unescape(g.Value));
        keys.UnionWith(Scanner.WindowsCaches.Select(c => c.Name));
        keys.UnionWith(Scanner.DeveloperFolders.Select(f => f.Reason).OfType<string>());

        var english = JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(Path.Combine(root, "Resources", "en.json")))!;
        var missing = keys.Where(k => !english.ContainsKey(k)).Order().ToList();
        Is(missing.Count == 0, $"{missing.Count} texte(s) sans traduction :\n    " + string.Join("\n    ", missing));
        var unused = english.Keys.Where(k => !keys.Contains(k)).Order().ToList();
        Is(unused.Count == 0, $"{unused.Count} traduction(s) inutilisée(s) :\n    " + string.Join("\n    ", unused));
        foreach (var (fr, en) in english)
        {
            var a = Placeholder().Matches(fr).Select(m => m.Value).Order();
            var b = Placeholder().Matches(en).Select(m => m.Value).Order();
            Is(a.SequenceEqual(b), $"valeurs différentes dans « {fr} » → « {en} »");
        }
    }

    // MARK: Règles d’analyse

    static void UserUninstallers()
    {
        InstalledApp App(string key) => new() { Key = key, Name = "X", UninstallCommand = "" };
        Is(Apps.MustNotRun(App(@"HKCU\Faux"), admin: true), "désinstalleur du compte refusé en administrateur");
        Is(!Apps.MustNotRun(App(@"HKCU\Faux"), admin: false), "désinstalleur du compte permis sans droits");
        Is(!Apps.MustNotRun(App(@"HKLM64\Vrai"), admin: true), "désinstalleur de la machine permis");
    }

    static void HistoryLog()
    {
        var file = Path.Combine(Path.GetTempPath(), $"epure-history-{Guid.NewGuid()}.json");
        try
        {
            Is(History.Load(file).Count == 0, "journal absent : vide");
            History.Append([new HistoryEntry(DateTime.Now, "a", 1)], file);
            History.Append([new HistoryEntry(DateTime.Now, "b", 2)], file);
            Is(History.Load(file).Select(e => e.Path).SequenceEqual(["b", "a"]), "les plus récents d’abord");
            History.Append(Enumerable.Range(0, History.Limit).Select(i => new HistoryEntry(DateTime.Now, $"{i}", 0)), file);
            Is(History.Load(file) is { Count: History.Limit } all && all[0].Path == "0", "journal plafonné");
        }
        finally { File.Delete(file); }
    }

    static void References()
    {
        var folder = Path.Combine(Path.GetTempPath(), $"epure-refs-{Guid.NewGuid()}");
        Directory.CreateDirectory(folder);
        try
        {
            var profile = Path.Combine(folder, "profile.ps1");
            File.WriteAllLines(profile, ["$x = 1", @"$env:Path += ';C:\Program Files\Docker\Docker\resources\bin'", "Import-Module posh-git"]);
            var own = Path.Combine(folder, "docker-config.json");
            File.WriteAllText(own, "docker");
            var docker = ConfigReferences.Terms(new InstalledApp { Key = "k", Name = "Docker Desktop", InstallLocation = @"C:\Program Files\Docker\Docker", UninstallCommand = "" });
            Is(ConfigReferences.Find(docker, [profile, own, Path.Combine(folder, "absent")], null).SequenceEqual([new ConfigHit(profile, 2)]), "ligne citant l’app, pas son propre fichier");
            Is(ConfigReferences.Find(docker, [], @"C:\Tools;C:\Program Files\Docker\Docker\bin") is [{ Line: 0 }], "PATH de l’utilisateur");
            Is(ConfigReferences.Terms(new InstalledApp { Key = "k", Name = "Arc", UninstallCommand = "" }).Count == 0, "nom trop court ignoré");
        }
        finally { Directory.Delete(folder, true); }
    }

    static void BuildFolders()
    {
        Equal("npm install", Scanner.RebuildCommand("node_modules", ["package.json", "src"]), "node_modules avec package.json");
        Equal("mvn package", Scanner.RebuildCommand("target", ["pom.xml"]), "target de Maven");
        Equal("cargo build", Scanner.RebuildCommand("target", ["Cargo.toml", "pom.xml"]), "target de Cargo d’abord");
        Equal("python -m venv", Scanner.RebuildCommand(".venv", ["requirements.txt"]), ".venv de Python");
        Equal("dotnet build", Scanner.RebuildCommand("obj", ["Epure.csproj"]), "obj d’un projet .NET");
        Equal(null, Scanner.RebuildCommand("build", ["Makefile", "main.c"]), "build sans Gradle gardé");
        Equal(null, Scanner.RebuildCommand("node_modules", []), "node_modules sans package.json gardé");
        Equal(null, Scanner.RebuildCommand("Documents", ["package.json"]), "dossier ordinaire gardé");
    }

    static void Downloads()
    {
        var now = new DateTime(2026, 6, 1);
        var none = new HashSet<string>();
        Equal(null, Scanner.DownloadVerdict("film.mp4.crdownload", false, none, now.AddYears(-1), now), "téléchargement en cours gardé");
        Equal(null, Scanner.DownloadVerdict("desktop.ini", false, none, now.AddYears(-1), now), "desktop.ini gardé");
        Equal(true, Scanner.DownloadVerdict("ChromeSetup.exe", false, none, now.AddDays(-3), now)?.Recommended, "installeur de 3 jours coché");
        Equal(false, Scanner.DownloadVerdict("ChromeSetup.exe", false, none, now.AddHours(-2), now)?.Recommended, "installeur tout juste téléchargé pas coché");
        Equal(null, Scanner.DownloadVerdict("putty.exe", false, none, now.AddDays(-10), now), "app portable récente gardée");
        Equal(true, Scanner.DownloadVerdict("photos.zip", false, new HashSet<string> { "photos" }, now, now)?.Recommended, "archive décompressée cochée");
        Equal(true, Scanner.DownloadVerdict("src.tar.gz", false, new HashSet<string> { "src" }, now, now)?.Recommended, "archive .tar.gz décompressée");
        Equal(false, Scanner.DownloadVerdict("vieux.pdf", false, none, now.AddDays(-100), now)?.Recommended, "vieux fichier proposé sans être coché");
        Equal(null, Scanner.DownloadVerdict("récent.pdf", false, none, now.AddDays(-10), now), "fichier récent gardé");
    }

    static void AppNames()
    {
        Equal("7-Zip", Apps.CleanName("7-Zip 24.08 (x64)"), "version et architecture retirées");
        Equal("Mozilla Firefox", Apps.CleanName("Mozilla Firefox (x64 fr)"), "parenthèses retirées");
        Equal("VLC media player", Apps.CleanName("VLC media player"), "nom simple intact");
        Equal("Notepad++", Apps.CleanName("Notepad++ v8.7"), "version « v8.7 » retirée");
    }

    static void Orphans()
    {
        var spotify = new InstalledApp { Key = "k", Name = "Spotify", Publisher = "Spotify AB", UninstallCommand = @"C:\Users\Moi\AppData\Roaming\Spotify\Spotify.exe /uninstall" };
        var tokens = Apps.Tokens([spotify], ["discord"]);
        Is(!Apps.IsOrphanFolder("Spotify", tokens), "dossier d’une app installée gardé");
        Is(!Apps.IsOrphanFolder("discord", tokens), "dossier d’un programme ouvert gardé");
        Is(!Apps.IsOrphanFolder("Microsoft", tokens), "dossier de Windows gardé");
        Is(!Apps.IsOrphanFolder("{3F2504E0-4F89}", tokens), "dossier à identifiant gardé");
        Is(!Apps.IsOrphanFolder(".config", tokens), "dossier caché gardé");
        Is(Apps.IsOrphanFolder("Skype", tokens), "dossier d’une app disparue proposé");
    }

    static void Leftovers()
    {
        var root = Directory.CreateTempSubdirectory("epure-tests-").FullName;
        var env = WinEnv.Fake(root);
        try
        {
            var install = Path.Combine(env.ProgramFiles[0], "VideoLAN", "VLC");
            var vlc = new InstalledApp { Key = "k1", Name = "VLC media player", Publisher = "VideoLAN", InstallLocation = install, UninstallCommand = "x" };
            foreach (var folder in new[] { install, Path.Combine(env.Roaming, "vlc"), Path.Combine(env.Local, "Shared") }) Directory.CreateDirectory(folder);
            var found = Apps.Leftovers(vlc, env, []);
            Is(found.Contains(install), "dossier d’installation proposé");
            Is(!found.Any(f => f.EndsWith("Shared")), "dossier sans rapport ignoré");

            Equal(install, Apps.SafeInstallLocation(vlc, env, []), "dossier au nom de l’app accepté");
            var plugin = new InstalledApp { Key = "k2", Name = "VLC plugin", InstallLocation = Path.Combine(install, "plugins"), UninstallCommand = "x" };
            Equal(null, Apps.SafeInstallLocation(vlc, env, [plugin]), "dossier contenant une autre app refusé");
            var outside = vlc with { InstallLocation = env.Documents };
            Equal(null, Apps.SafeInstallLocation(outside, env, []), "dossier hors de Program Files refusé");
            Equal(null, Apps.SafeInstallLocation(vlc with { InstallLocation = Path.Combine(env.ProgramFiles[0], "bin") }, env, []), "nom trop générique refusé");
            Equal(null, Apps.SafeInstallLocation(vlc with { InstallLocation = Path.Combine(env.ProgramFiles[0], "Lecteur") }, env, []), "dossier sans le nom de l’app refusé");
        }
        finally { Directory.Delete(root, true); }
    }

    static void SystemFiles()
    {
        var root = Directory.CreateTempSubdirectory("epure-tests-").FullName;
        var env = WinEnv.Fake(root);
        try
        {
            void Make(string path, int daysOld = 3)
            {
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                File.WriteAllBytes(path, new byte[100]);
                File.SetLastWriteTimeUtc(path, DateTime.UtcNow.AddDays(-daysOld));
            }
            Make(Path.Combine(WindowsFiles.Download(env), "kb1", "update.cab"));
            Make(Path.Combine(WindowsFiles.OldWindowsFolders(env)[0], "explorer.exe"));
            Make(Path.Combine(WindowsFiles.WindowsTemp(env), "old.tmp"), daysOld: 10);
            Make(Path.Combine(WindowsFiles.WindowsTemp(env), "week.tmp"), daysOld: 3);
            Make(Path.Combine(WindowsFiles.WindowsTemp(env), "new.tmp"), daysOld: 0);
            Make(Path.Combine(WindowsFiles.DumpLocations(env).Folders[0], "crash.dmp"));
            Make(WindowsFiles.DumpLocations(env).Files[0]);
            Make(WindowsFiles.HibernationFile(env));

            var items = Scanner.Run(Page.System, env, new ScanOptions(), ScanProgress.None).Items.ToDictionary(i => i.Id);
            Equal(5, items.Count, "éléments trouvés");
            Is(items.Values.All(i => i.Kind == Page.System), "tous dans la rubrique");
            Is(!items[WindowsFiles.OldWindows].Recommended && !items[WindowsFiles.Hibernation].Recommended, "ancien Windows et veille prolongée pas cochés");
            Is(items[WindowsFiles.Updates].Recommended && items[WindowsFiles.Dumps].Recommended, "mises à jour et vidages cochés");
            Equal(1, items[WindowsFiles.Temp].TrashPaths.Count(), "fichiers temporaires de moins d’une semaine gardés");
            Equal(200L, items[WindowsFiles.Dumps].Size, "vidages : dossier et MEMORY.DMP");

            // La suppression ne suit pas un lien vers un autre dossier.
            var outside = Path.Combine(root, "garder", "photo.jpg");
            Make(outside);
            var tree = Path.Combine(WindowsFiles.WindowsTemp(env), "dossier");
            Make(Path.Combine(tree, "a", "b.tmp"));
            Directory.CreateSymbolicLink(Path.Combine(tree, "lien"), Path.GetDirectoryName(outside)!);
            WindowsFiles.Delete(tree);
            Is(!Directory.Exists(tree), "dossier supprimé");
            Is(File.Exists(outside), "cible du lien intacte");
        }
        finally { Directory.Delete(root, true); }
    }

    static void CommandLines()
    {
        Equal((@"C:\Program Files\App\u.exe", "/S"), CommandLine.Split(@"""C:\Program Files\App\u.exe"" /S"), "chemin entre guillemets");
        Equal((@"C:\Program Files\App\u.exe", "/S /x"), CommandLine.Split(@"C:\Program Files\App\u.exe /S /x"), "chemin avec espaces sans guillemets");
        Equal(("MsiExec.exe", "/X{1234}"), CommandLine.Split("MsiExec.exe /X{1234}"), "MsiExec");
        Equal(("rundll32", "shell32.dll,Control_RunDLL"), CommandLine.Split("rundll32 shell32.dll,Control_RunDLL"), "sans extension");
    }

    static void StartupValues()
    {
        Is(Startup.IsEnabled(null), "absent = activé");
        Is(Startup.IsEnabled([2, 0, 0, 0]), "02 = activé");
        Is(!Startup.IsEnabled([3, 0, 0, 0]), "03 = désactivé");
        var now = new DateTime(2026, 6, 1, 0, 0, 0, DateTimeKind.Utc);
        Is(Startup.IsEnabled(Startup.ApprovalValue(true, now)), "valeur « activé » relue activée");
        var off = Startup.ApprovalValue(false, now);
        Is(!Startup.IsEnabled(off) && off.Length == 12 && BitConverter.ToInt64(off, 4) == now.ToFileTimeUtc(), "valeur « désactivé » avec sa date");

        // Raccourci minimal : en-tête, puis bloc LinkInfo avec un chemin local.
        var path = Encoding.Latin1.GetBytes(@"C:\Apps\Outil.exe" + "\0");
        var link = new byte[0x4C + 0x1C + path.Length + 1];
        BitConverter.GetBytes(0x4C).CopyTo(link, 0);
        BitConverter.GetBytes(0x2).CopyTo(link, 0x14);
        var info = 0x4C;
        BitConverter.GetBytes(0x1C + path.Length + 1).CopyTo(link, info);
        BitConverter.GetBytes(0x1C).CopyTo(link, info + 4);
        BitConverter.GetBytes(0x1).CopyTo(link, info + 8);
        BitConverter.GetBytes(0x1C).CopyTo(link, info + 0x10);
        BitConverter.GetBytes(0x1C + path.Length).CopyTo(link, info + 0x18);
        path.CopyTo(link, info + 0x1C);
        Equal(@"C:\Apps\Outil.exe", Startup.ParseShortcut(link), "cible du raccourci");
        Equal(null, Startup.ParseShortcut(new byte[10]), "fichier trop court");
    }

    static void StartupSources()
    {
        Is(StartupTasks.IsMicrosoftFolder(@"\Microsoft\Windows\Defrag") && StartupTasks.IsMicrosoftFolder(@"\microsoft"), "dossier Microsoft du Planificateur");
        Is(!StartupTasks.IsMicrosoftFolder(@"\MicrosoftEdgeUpdate"), "un autre dossier qui commence par Microsoft");
        Equal("OneDrive Standalone Update Task", StartupTasks.CleanName("OneDrive Standalone Update Task-S-1-5-21-111-222-333-1001"), "nom sans l’utilisateur");
        Is(StartupTasks.IsUpdater("GoogleUpdateTaskMachineUA", null) && StartupTasks.IsUpdater("Tâche", @"C:\App\AppUpdater.exe"), "tâche de mise à jour");
        Is(!StartupTasks.IsUpdater("CCleanerSkipUAC", @"C:\CCleaner\CCleaner64.exe"), "tâche ordinaire");
        var windows = Path.Combine(Path.GetTempPath(), "Windows"); // chemins de la machine qui lance les tests
        var image = Path.Combine(windows, "A B", "svc.exe");
        Equal(image, Services.ImageFile($"\"{image}\" -k netsvcs", windows), "service : chemin entre guillemets et arguments");
        Equal(Path.Combine(windows, @"System32\drivers\x.sys"), Services.ImageFile(@"\SystemRoot\System32\drivers\x.sys", windows), "service : \\SystemRoot");
        Equal(Path.Combine(windows, @"system32\x.exe"), Services.ImageFile(@"system32\x.exe", windows), "service : chemin relatif à Windows");

        Equal("Advanced Micro Devices, Inc.", Security.OrganizationOf(new System.Security.Cryptography.X509Certificates.X500DistinguishedName(
            "CN=Advanced Micro Devices Inc., O=\"Advanced Micro Devices, Inc.\", L=Santa Clara, C=US")), "organisation du signataire");
        Equal(null, Security.OrganizationOf(new System.Security.Cryptography.X509Certificates.X500DistinguishedName("CN=Inconnu")), "signataire sans organisation");

        JsonElement Entry(string json) => JsonDocument.Parse(json).RootElement;
        Is(BrowserExtensions.ChromiumEnabled(Entry("""{"disable_reasons":[]}""")), "liste vide = activée");
        Is(!BrowserExtensions.ChromiumEnabled(Entry("""{"disable_reasons":[1]}""")), "liste non vide = désactivée");
        Is(!BrowserExtensions.ChromiumEnabled(Entry("""{"disable_reasons":1}""")) && BrowserExtensions.ChromiumEnabled(Entry("""{"disable_reasons":0}""")), "ancien format numérique");
        Is(!BrowserExtensions.ChromiumEnabled(Entry("""{"state":0}""")) && BrowserExtensions.ChromiumEnabled(Entry("{}")), "ancien champ state");

        var root = Directory.CreateTempSubdirectory("epure-tests-").FullName;
        var env = WinEnv.Fake(root);
        try
        {
            Preview.Seed(env);
            var extensions = BrowserExtensions.Read(env).ToDictionary(e => e.Name);
            Equal(3, extensions.Count, "extensions lues (intégrées ignorées)");
            Is(extensions.TryGetValue("Google Docs", out var docs) && !docs.Enabled, "nom traduit par _locales, désactivée");
            Is(extensions.TryGetValue("uBlock Origin", out var ublock) && ublock.Enabled && ublock.Profile == "Personne 1"
                && ublock.ManagePage == "chrome://extensions/?id=cjpalhdlnbpafiamejdnhcphjbkeiagm", "Chrome : profil et page de gestion");
            Is(extensions.TryGetValue("Bitwarden", out var bitwarden) && bitwarden.Enabled && bitwarden.ManagePage == "about:addons", "Firefox");

            var items = Startup.Scan(env, []);
            foreach (var (kind, has) in new (string, Func<ScanItem, bool>)[] { ("programme", i => i.Startup is not null), ("tâche", i => i.ScheduledTask is not null), ("service", i => i.Service is not null), ("extension", i => i.Extension is not null) })
                Is(items.Any(has), $"le démarrage contient un(e) {kind}");
            Equal(items.Count, items.Select(i => i.Id).Distinct().Count(), "identifiants uniques");
        }
        finally { Directory.Delete(root, true); }
    }

    static void RecycleBinInfo()
    {
        const string original = @"C:\Users\Moi\Documents\lettre.docx";
        var deleted = new DateTime(2026, 5, 2, 10, 0, 0, DateTimeKind.Utc);
        var data = new byte[28 + (original.Length + 1) * 2];
        BitConverter.GetBytes(2L).CopyTo(data, 0);
        BitConverter.GetBytes(1234L).CopyTo(data, 8);
        BitConverter.GetBytes(deleted.ToFileTimeUtc()).CopyTo(data, 16);
        BitConverter.GetBytes(original.Length + 1).CopyTo(data, 24);
        Encoding.Unicode.GetBytes(original).CopyTo(data, 28);
        var item = RecycleBin.ParseInfo(data, "$I1", "$R1");
        Equal(original, item?.OriginalPath, "chemin d’origine (version 2)");
        Equal(1234L, item?.Size, "taille");
        Equal(deleted, item?.Deleted, "date de suppression");
        BitConverter.GetBytes(9L).CopyTo(data, 0);
        Equal(null, RecycleBin.ParseInfo(data, "$I1", "$R1"), "version inconnue ignorée");
    }

    static void Overlap()
    {
        var orphan = Path.Combine("AppData", "Local", "Ubisoft");
        ScanItem Item(string path, Page kind) => new() { Id = path, Path = path, Name = path, Detail = "", Size = 1, Kind = kind };
        var items = Scanner.WithoutOrphanContents([Item(orphan, Page.Orphans), Item(orphan, Page.Junk), Item(Path.Combine(orphan, "cache"), Page.LargeFiles), Item(orphan + "Connect", Page.Junk)]);
        Equal(2, items.Count, "contenu d’un reste d’app compté une seule fois");
        Is(items.Any(i => i.Path == orphan + "Connect"), "dossier voisin au nom proche gardé");
    }

    static void DiskMapLayout()
    {
        var rect = new Box(0, 0, 300, 200);
        double[] values = [50, 25, 15, 10];
        var boxes = DiskMap.Treemap(values, rect);
        Equal(values.Length, boxes.Length, "un bloc par valeur");
        for (var i = 0; i < values.Length; i++)
        {
            var b = boxes[i];
            Is(Math.Abs(b.Width * b.Height - values[i] / 100 * 300 * 200) < 1e-6, $"aire du bloc {i} proportionnelle");
            Is(b.X >= -1e-9 && b.Y >= -1e-9 && b.X + b.Width <= 300 + 1e-6 && b.Y + b.Height <= 200 + 1e-6, $"bloc {i} dans le cadre");
        }
    }

    static void SecurityRules()
    {
        var state = Security.ParseState("""{"av":{"name":"Microsoft Defender Antivirus","state":397568},"fw":[],"bitlocker":1,"hotfix":"2026-05-20"}""");
        Equal(1, state.Antivirus?.Count, "antivirus seul lu comme une liste");
        Is(state.Antivirus![0].Enabled && state.Antivirus[0].UpToDate, "Defender actif et à jour (0x061100)");
        Equal(1, state.BitLocker, "BitLocker");
        var list = Security.Build(state, true, (true, true), true, new DateTime(2026, 6, 1));
        Is(list.All(p => p.IsOn == true), "tout est activé");
        var late = Security.Build(state, false, (true, false), false, new DateTime(2026, 9, 1));
        Equal(false, late.Single(p => p.Id == "update").IsOn, "plus de deux mois sans mise à jour");
        Equal(false, late.Single(p => p.Id == "firewall").IsOn, "pare-feu coupé");
        Equal(false, late.Single(p => p.Id == "uac").IsOn, "UAC sans confirmation");
        Equal(null, Security.Build(Security.ParseState("pas du json"), null, null, true, DateTime.Now).Single(p => p.Id == "antivirus").IsOn, "état illisible = inconnu");

        Is(Security.IsHiddenCommand("powershell.exe -WindowStyle Hidden -enc SQBFAFgA"), "PowerShell encodé repéré");
        Is(Security.IsHiddenCommand(@"""pwsh.exe"" -EncodedCommand SQBFAFgA"), "pwsh -EncodedCommand repéré");
        Is(!Security.IsHiddenCommand("powershell.exe -ExecutionPolicy Bypass -File script.ps1"), "-ExecutionPolicy n’est pas une commande encodée");
        Is(!Security.IsHiddenCommand("cmd.exe /e:on /c start.bat"), "cmd /e:on ignoré");

        var env = WinEnv.Fake(Path.Combine(Path.GetTempPath(), "epure-faux"));
        Is(Security.IsSuspiciousPath(Path.Combine(env.Temp, "x.exe"), env), "programme dans Temp suspect");
        Is(Security.IsSuspiciousPath(Path.Combine(env.Downloads, "x.exe"), env), "programme dans Téléchargements suspect");
        Is(!Security.IsSuspiciousPath(Path.Combine(env.ProgramFiles[0], "App", "x.exe"), env), "Program Files normal");
        Is(!Security.IsSuspiciousPath(env.Temp + "2" + Path.DirectorySeparatorChar + "x.exe", env), "dossier voisin au nom proche normal");
    }

    static void BackupInfo()
    {
        var plist = Path.GetTempFileName();
        try
        {
            File.WriteAllText(plist, "<plist><dict><key>Device Name</key>\n<string>iPhone de L&#233;a</string><key>Last Backup Date</key><date>2026-04-03T08:00:00Z</date></dict></plist>");
            var (device, date) = Scanner.ReadBackupInfo(plist);
            Equal("iPhone de Léa", device, "nom de l’appareil");
            Equal(new DateTime(2026, 4, 3, 8, 0, 0, DateTimeKind.Utc), date?.ToUniversalTime(), "date de sauvegarde");
        }
        finally { File.Delete(plist); }
    }

    // MARK: Arrière-plan

    static void BackgroundRules()
    {
        var start = new DateTime(2026, 1, 31, 9, 0, 0);
        Equal(start.AddDays(1), new CleanupSchedule { Frequency = Frequency.Daily, LastRun = start }.NextRun, "chaque jour");
        Equal(start.AddDays(7), new CleanupSchedule { Frequency = Frequency.Weekly, LastRun = start }.NextRun, "chaque semaine");
        Equal(new DateTime(2026, 2, 28, 9, 0, 0), new CleanupSchedule { Frequency = Frequency.Monthly, LastRun = start }.NextRun, "chaque mois, fin février");

        const long Gb = 1_073_741_824;
        Is(Background.DiskLow(new DiskSpace(9 * Gb, 500 * Gb), 10), "9 Go libres sous le seuil de 10 Go");
        Is(!Background.DiskLow(new DiskSpace(10 * Gb, 500 * Gb), 10), "10 Go libres : pas d’alerte");
        Is(!Background.DiskLow(new DiskSpace(0, 0), 10), "disque inconnu : pas d’alerte");

        Is(Background.DailyDue(null, start), "première alerte");
        Is(!Background.DailyDue(start, start.AddHours(23)), "pas deux alertes le même jour");
        Is(Background.DailyDue(start, start.AddHours(24)), "alerte le lendemain");

        var xml = System.Xml.Linq.XDocument.Parse(Background.TaskXml(@"C:\Program Files\R&D <Épure>\Epure.exe", @"PC\Léa"));
        System.Xml.Linq.XNamespace ns = "http://schemas.microsoft.com/windows/2004/02/mit/task";
        Equal(@"C:\Program Files\R&D <Épure>\Epure.exe", xml.Descendants(ns + "Command").Single().Value, "chemin échappé puis relu");
        Equal(Background.Argument, xml.Descendants(ns + "Arguments").Single().Value, "argument de lancement");
        Equal("LeastPrivilege", xml.Descendants(ns + "RunLevel").Single().Value, "sans droits d’administrateur");
        Is(xml.Descendants(ns + "LogonTrigger").Any(), "à l’ouverture de session");

        Is(!Updates.Supported && Updates.CurrentVersion.Length > 0, "hors installation : pas de mise à jour, mais une version affichée");

        var settings = new Settings { RunInBackground = true, DiskAlertGigabytes = 20, LastDiskAlert = start, Schedules = [new CleanupSchedule { Page = Page.Junk, Frequency = Frequency.Weekly, LastRun = start }] };
        var back = JsonSerializer.Deserialize<Settings>(JsonSerializer.Serialize(settings))!;
        Is(back.RunInBackground && back.DiskAlertGigabytes == 20 && back.LastDiskAlert == start && back.LastUpdateCheck is null, "réglages relus");
        Is(back.Schedules is [{ Page: Page.Junk, Frequency: Frequency.Weekly }] && back.Schedules[0].NextRun == start.AddDays(7), "nettoyage programmé relu");
    }

    // MARK: Optimisation

    static void HealthChecks()
    {
        const long Gb = 1_073_741_824;
        Equal(HealthLevel.Ok, HealthRules.Disk(50 * Gb, 250 * Gb).Level, "20 % libres");
        Equal(HealthLevel.Warning, HealthRules.Disk(20 * Gb, 250 * Gb).Level, "8 % libres");
        Equal(HealthLevel.Problem, HealthRules.Disk(10 * Gb, 250 * Gb).Level, "4 % libres");
        Equal(HealthLevel.Unknown, HealthRules.Disk(0, 0).Level, "disque inconnu");
        Is(HealthRules.Cpu(70).Level == HealthLevel.Ok && HealthRules.Cpu(71).Level == HealthLevel.Warning && HealthRules.Cpu(95).Level == HealthLevel.Problem, "seuils du processeur");
        Is(HealthRules.Memory(79).Level == HealthLevel.Ok && HealthRules.Memory(80).Level == HealthLevel.Warning && HealthRules.Memory(90).Level == HealthLevel.Problem, "seuils de la mémoire");
        Is(HealthRules.Startup(10).Level == HealthLevel.Ok && HealthRules.Startup(11).Level == HealthLevel.Warning, "seuil du démarrage");
        Is(HealthRules.Protections([], 0).Level == HealthLevel.Ok && HealthRules.Protections(["BitLocker"], 0).Level == HealthLevel.Warning && HealthRules.Protections([], 1).Level == HealthLevel.Unknown, "protections");
        Is(HealthRules.Updates(null).Level == HealthLevel.Unknown && HealthRules.Updates([]).Level == HealthLevel.Ok && HealthRules.Updates(["KB1"]).Level == HealthLevel.Warning, "mises à jour");
        Is(HealthRules.DiskHealth("Healthy").Level == HealthLevel.Ok && HealthRules.DiskHealth("Unhealthy").Level == HealthLevel.Problem && HealthRules.DiskHealth(null).Level == HealthLevel.Unknown, "santé du disque");
        Is(HealthRules.Crashes(["a", "b"], 0).Level == HealthLevel.Ok && HealthRules.Crashes(["a", "a", "b"], 0).Level == HealthLevel.Warning && HealthRules.Crashes([], 1).Level == HealthLevel.Problem, "plantages");
        Is(HealthRules.Drivers(null).Level == HealthLevel.Unknown && HealthRules.Drivers([]).Level == HealthLevel.Ok && HealthRules.Drivers(["Wi-Fi"]).Level == HealthLevel.Warning, "pilotes");
        Is(HealthRules.BootTime(60).Level == HealthLevel.Ok && HealthRules.BootTime(61).Level == HealthLevel.Warning && HealthRules.BootTime(121).Level == HealthLevel.Problem, "durée du démarrage");
        Is(HealthRules.BrokenStartup([]).Level == HealthLevel.Ok && HealthRules.BrokenStartup(["Vieille app"]).Level == HealthLevel.Warning, "démarrage cassé");
        Is(HealthRules.Uptime(13).Level == HealthLevel.Ok && HealthRules.Uptime(14).Level == HealthLevel.Warning, "dernier redémarrage");
        Is(HealthRules.Connection(null, null, false).Level == HealthLevel.Problem && HealthRules.Connection("Wi-Fi", "192.168.1.1", false).Level == HealthLevel.Ok, "connexion");
        Is(HealthRules.Latency("internet", "", new(12, 0)).Level == HealthLevel.Ok && HealthRules.Latency("internet", "", new(80, 0)).Level == HealthLevel.Warning
           && HealthRules.Latency("internet", "", new(12, 10)).Level == HealthLevel.Warning && HealthRules.Latency("internet", "", new(12, 25)).Level == HealthLevel.Problem && HealthRules.Latency("internet", "", new(null, 100)).Level == HealthLevel.Problem, "temps de réponse");
        Is(HealthRules.Dns(30, []).Level == HealthLevel.Ok && HealthRules.Dns(200, []).Level == HealthLevel.Warning && HealthRules.Dns(null, []).Level == HealthLevel.Problem, "DNS");
        Is(HealthRules.Proxy(true).Level == HealthLevel.Warning && HealthRules.Proxy(false).Level == HealthLevel.Ok, "proxy");

        // État général : le pire contrôle connu ; les inconnus ne comptent pas.
        List<HealthCheck> checks = [HealthRules.Cpu(10), HealthRules.Updates(null), HealthRules.Startup(12), HealthRules.DiskHealth("Unhealthy")];
        Equal(HealthLevel.Problem, HealthRules.Overall(checks), "état général");
        Equal(HealthLevel.Unknown, HealthRules.Overall([HealthRules.Updates(null)]), "rien de connu");
        Equal("diskHealth,startup", string.Join(",", HealthRules.Recommendations(checks).Select(c => c.Id)), "recommandations, la plus grave d’abord");

        // Réponse du script PowerShell (un tableau d’un élément arrive comme une simple valeur).
        var system = HealthProbe.ParseSystem("""{"updates":"KB5050000","disks":["Healthy","Warning"],"crashes":["Teams.exe","Teams.exe"],"shutdowns":1,"devices":[],"boot":45210,"uptime":3}""");
        Is(system.Updates is ["KB5050000"] && system.DiskStatus == "Warning" && system.CrashedApps.Count == 2 && system.Shutdowns == 1, "lecture du script");
        Is(system.FailingDevices is [] && system.BootSeconds == 45 && system.UptimeDays == 3, "pilotes, démarrage, redémarrage");
        var empty = HealthProbe.ParseSystem("{}");
        Is(empty.Updates is null && empty.DiskStatus is null && empty.FailingDevices is null && empty.BootSeconds is null, "rien lu : inconnu, pas vert");
        Is(HealthProbe.ParseSystem("pas du JSON").Updates is null, "réponse illisible");
        Is(HealthProbe.IsVpn(System.Net.NetworkInformation.NetworkInterfaceType.Ethernet, "WireGuard VPN Tunnel") && !HealthProbe.IsVpn(System.Net.NetworkInformation.NetworkInterfaceType.Wireless80211, "Intel Wi-Fi 6"), "VPN reconnu");
    }

    // MARK: Fichiers cachés

    static void HiddenRules()
    {
        byte[] appleDouble = [0x00, 0x05, 0x16, 0x07];
        Equal(HiddenJunk.Thumbnails, Scanner.HiddenKind("thumbs.db", 3_000_000, null), "miniatures, quelle que soit la casse");
        Equal(HiddenJunk.MacFinder, Scanner.HiddenKind(".DS_Store", 6148, null), "réglages du Finder");
        Equal(HiddenJunk.AppleDouble, Scanner.HiddenKind("._IMG_2041.jpg", 4096, appleDouble), "fichier AppleDouble");
        Equal(null, Scanner.HiddenKind("._IMG_2041.jpg", 4096, [0xFF, 0xD8, 0xFF, 0xE0]), "« ._ » qui n’est pas un AppleDouble : gardé");
        Equal(HiddenJunk.OfficeOwner, Scanner.HiddenKind("~$apport.docx", 162, null), "verrou d’Office");
        Equal(null, Scanner.HiddenKind("~$apport.docx", 50_000, null), "vrai document nommé ~$ : gardé");
        Equal(null, Scanner.HiddenKind("~$notes.txt", 162, null), "~$ hors Office : gardé");
        Equal(null, Scanner.HiddenKind(".gitconfig", 200, null), "réglage : gardé");
        Is(Scanner.IsHiddenBackup(".gitconfig.bak") && Scanner.IsHiddenBackup(".bashrc.backup") && Scanner.IsHiddenBackup(".profile.OLD.2"), "sauvegardes cachées");
        Is(!Scanner.IsHiddenBackup(".gitconfig") && !Scanner.IsHiddenBackup("notes.bak") && !Scanner.IsHiddenBackup(".bakery"), "pas des sauvegardes");

        var root = Path.Combine(Path.GetTempPath(), "epure-hidden-" + Guid.NewGuid().ToString("N"));
        var env = WinEnv.Fake(root);
        try
        {
            Preview.Seed(env);
            var items = Scanner.Run(Page.Hidden, env, new ScanOptions(), new ScanProgress((_, _) => { })).Items;
            Is(items.Where(i => i.Recommended).Select(i => i.Id).Order().SequenceEqual(["hidden:AppleDouble", "hidden:MacFinder", "hidden:OfficeOwner", "hidden:Thumbnails"]), "cochés : miniatures, fichiers d’un Mac, vieux verrou d’Office");
            Is(items.Any(i => i.Name == ".gitconfig.bak" && !i.Recommended), "vieille sauvegarde proposée, non cochée");
            Is(items.Any(i => i.Name == ".android" && !i.Recommended), "dossier d’Android Studio désinstallé proposé, non coché");
            Is(!items.Any(i => i.Path.Contains(".gradle")), "dossiers de Développement pas en double");
        }
        finally { Directory.Delete(root, true); }
    }

    // MARK: Photos semblables

    static void PhotoChecks()
    {
        var t = new DateTime(2025, 7, 14, 18, 30, 0);
        DateTime[] dates = [t, t.AddSeconds(5), t.AddSeconds(50), t.AddMinutes(5), t.AddMinutes(5).AddSeconds(1)];
        Is(PhotoRules.CandidatePairs(dates).SequenceEqual([(0, 1), (0, 2), (1, 2), (3, 4)]), "paires à moins d’une minute");
        Is(PhotoRules.CandidatePairs([.. Enumerable.Range(0, 20).Select(i => t.AddSeconds(i))]).Count(p => p.A == 0) == PhotoRules.Neighbours, "10 voisines au plus");
        var groups = PhotoRules.Groups(6, [(0, 1), (1, 2), (4, 5)]);
        Is(groups.Count == 2 && groups[0].SequenceEqual([0, 1, 2]) && groups[1].SequenceEqual([4, 5]), "groupes reliés de proche en proche");
        var sharp = new PhotoInfo("nette.jpg", t, 100, 1);
        var big = new PhotoInfo("grande.jpg", t, 400, 1);
        Equal("nette.jpg", PhotoRules.Best([big, sharp], new Dictionary<string, double> { ["nette.jpg"] = 90, ["grande.jpg"] = 10 }), "la plus nette gardée");
        Equal("grande.jpg", PhotoRules.Best([sharp, big], new Dictionary<string, double>()), "sinon la plus grande");
        Is(PhotoRules.IsOldScreenshot(t, t.AddDays(31)) && !PhotoRules.IsOldScreenshot(t, t.AddDays(29)), "captures de plus de 30 jours");
        Is(PhotoRules.HeavyVideos([new("a.mp4", t, 0, 99_999_999, true), new("b.mp4", t, 0, 300_000_000, true), new("c.mp4", t, 0, 100_000_000, true)]).Select(v => v.Path).SequenceEqual(["b.mp4", "c.mp4"]), "vidéos de 100 Mo ou plus, les plus lourdes d’abord");
        Is(PhotoRules.IsScreenshot(@"C:\Users\Moi\Pictures\Screenshots\x.png".Replace('\\', Path.DirectorySeparatorChar)) && PhotoRules.IsScreenshot("Capture d’écran 2025-03-02.png") && !PhotoRules.IsScreenshot("IMG_2041.jpg"), "captures d’écran reconnues");
        Is(Similarity.Identical.MaxBits() < Similarity.Close.MaxBits() && Similarity.Close.MaxBits() < Similarity.Alike.MaxBits(), "niveaux de ressemblance ordonnés");

        // Analyse des photos de démonstration : la rafale forme un groupe, l’autre photo reste seule.
        var root = Path.Combine(Path.GetTempPath(), "epure-photos-" + Guid.NewGuid().ToString("N"));
        var env = WinEnv.Fake(root);
        try
        {
            Preview.Seed(env);
            var scan = PhotoLibrary.Read(env, (_, _) => { });
            var close = scan.Links.Where(l => l.Distance <= Similarity.Close.MaxBits()).Select(l => (l.A, l.B));
            var found = PhotoRules.Groups(scan.Photos.Count, close).Select(g => g.Select(i => Path.GetFileName(scan.Photos[i].Path)).ToList()).ToList();
            Is(found.Count == 1 && found[0].SequenceEqual(["IMG_2041.jpg", "IMG_2042.jpg", "IMG_2043.jpg"]), $"rafale regroupée : {string.Join(" | ", found.Select(g => string.Join(",", g)))}");
            Is(scan.Screenshots.Count == 1 && scan.Videos.Any(v => v.Path.EndsWith("Vacances 2024.mp4")), "vieille capture d’écran et vidéo lourde trouvées");
            Is(PhotoLibrary.Thumbnail(scan.Photos[0].Path, 300) is { Length: > 0 }, "vignette produite");
        }
        finally { Directory.Delete(root, true); }
    }

    // MARK: Boîte mail (mêmes cas que scripts/test-mail-rules.swift sur Mac)

    static void MailChecks()
    {
        var now = new DateTime(2027, 1, 15, 12, 0, 0);
        MailMessage M(string id, string sender, string subject, double daysAgo, long size = 10_000, bool read = true) => new(id, "s", sender, subject, now.AddDays(-daysAgo), size, read);
        List<MailMessage> messages =
        [
            M("1", "Promo <news@boutique.fr>", "Soldes", 2), M("2", "Promo <NEWS@boutique.fr>", "Soldes 2", 5), M("3", "news@boutique.fr", "Soldes 3", 9),
            M("4", "Ami <ami@exemple.fr>", "Photos", 3, 5_000_000), M("5", "Ami <ami@exemple.fr>", "Vieux", 400),
            M("6", "Banque <info@banque.fr>", "Relevé", 45, read: false), M("7", "Banque <info@banque.fr>", "Relevé", 10, read: false), M("8", "Banque <info@banque.fr>", "Relevé", 1),
        ];
        Equal("news@boutique.fr", MailRules.Address("Promo <NEWS@boutique.fr>"), "adresse extraite");
        Equal("news@boutique.fr", MailRules.Address(" news@boutique.fr "), "adresse seule");
        var candidates = MailRules.NewsletterCandidates(messages);
        Is(candidates.Count == 2 && candidates["news@boutique.fr"].Id == "1" && candidates["info@banque.fr"].Id == "8", "témoin : le plus récent des expéditeurs fréquents");

        var result = MailRules.Categorize(messages, new HashSet<string> { "news@boutique.fr" }, now);
        string Ids(MailCategory c) => string.Join(",", result[c].Select(m => m.Id).Order());
        Equal("1,2,3", Ids(MailCategory.Newsletters), "newsletters");
        Equal("6", Ids(MailCategory.UnreadOld), "non lus de plus de 30 jours");
        Equal("4", Ids(MailCategory.Large), "1 Mo ou plus");
        Equal("5", Ids(MailCategory.Old), "plus d’un an");
        Equal("6,7", Ids(MailCategory.Duplicates), "doublons : le plus récent gardé");

        Equal("https://x.fr/stop?u=1", MailRules.UnsubscribeUrl("<mailto:stop@x.fr>, <https://x.fr/stop?u=1>")?.AbsoluteUri, "lien https retenu");
        Is(MailRules.UnsubscribeUrl("<mailto:stop@x.fr>") is null, "jamais de désabonnement par e-mail");
        Is(MailRules.UnsubscribeUrl("<http://x.fr/stop>") is null, "http non chiffré refusé");
        Is(MailRules.UnsubscribeUrl("<https://banque.fr@piege.com/stop>") is null, "identifiants cachés refusés");
        Is(MailRules.UnsubscribeUrl("<https:///stop>") is null, "lien sans site refusé");

        const string headers = "Subject: Soldes\r\nList-Unsubscribe: <mailto:stop@x.fr>,\r\n <https://x.fr/stop>\r\nList-Id: x\r\n";
        Equal("<mailto:stop@x.fr>, <https://x.fr/stop>", MailRules.Header(headers, "list-unsubscribe"), "en-tête replié relu en entier");
        Is(MailRules.Header(headers, "List-Unsubscribe-Post") is null, "pas de confusion avec un autre en-tête");

        var demo = Outlook.Read(_ => { });
        Is(demo.Messages.Count > 0 && MailRules.Categorize(demo.Messages, demo.Newsletters, DateTime.Now).All(c => c.Value.Count > 0), "démo : chaque catégorie a des messages");
    }
}
