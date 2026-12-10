using SkiaSharp;
using System.Text;

namespace Epure.Core;

/// Données de démonstration pour l’aperçu sur Mac (faux arbre Windows) : rien de réel n’est lu ni touché.
public static class Preview
{
    public const string Sid = "S-1-5-21-preview";

    public static List<InstalledApp> Apps(WinEnv env) =>
    [
        new() { Key = @"HKCU\Spotify", Name = "Spotify", Publisher = "Spotify AB", Version = "1.2.52", InstallLocation = Path.Combine(env.Roaming, "Spotify"),
            UninstallCommand = Path.Combine(env.Roaming, "Spotify", "Spotify.exe") + " /uninstall", EstimatedBytes = 310 * Mo, InstallDate = DateTime.Today.AddDays(-400) },
        new() { Key = @"HKLM64\VLC media player", Name = "VLC media player", Publisher = "VideoLAN", Version = "3.0.21", InstallLocation = Path.Combine(env.ProgramFiles[0], "VideoLAN", "VLC"),
            UninstallCommand = $"\"{Path.Combine(env.ProgramFiles[0], "VideoLAN", "VLC", "uninstall.exe")}\"", EstimatedBytes = 170 * Mo, InstallDate = DateTime.Today.AddDays(-90) },
        new() { Key = @"HKLM32\ZoomUMX", Name = "Zoom Workplace", Publisher = "Zoom Video Communications, Inc.", Version = "6.3.0",
            UninstallCommand = $"\"{Path.Combine(env.Roaming, "Zoom", "uninstall", "Installer.exe")}\" /uninstall", EstimatedBytes = 420 * Mo, InstallDate = DateTime.Today.AddDays(-30) },
        new() { Key = @"HKLM64\Notepad++", Name = "Notepad++ (64-bit x64)", Publisher = "Notepad++ Team", Version = "8.7",
            UninstallCommand = $"\"{Path.Combine(env.ProgramFiles[0], "Notepad++", "uninstall.exe")}\"", EstimatedBytes = 15 * Mo, InstallDate = DateTime.Today.AddDays(-700) },
    ];

    public static List<StartupEntry> Startup(WinEnv env) =>
    [
        new("Spotify", "\"" + Path.Combine(env.Roaming, "Spotify", "Spotify.exe") + "\" /minimized", Path.Combine(env.Roaming, "Spotify", "Spotify.exe"), StartupSource.UserRun, true, "Run", "Spotify"),
        new("Discord", Path.Combine(env.Local, "Discord", "Update.exe") + " --processStart Discord.exe", Path.Combine(env.Local, "Discord", "Update.exe"), StartupSource.UserRun, false, "Run", "Discord"),
        new("OneDrive", "\"" + Path.Combine(env.Local, "Microsoft", "OneDrive", "OneDrive.exe") + "\" /background", Path.Combine(env.Local, "Microsoft", "OneDrive", "OneDrive.exe"), StartupSource.UserRun, true, "Run", "OneDrive"),
        new("OldGameUpdater", Path.Combine(env.Local, "OldGame", "updater.exe"), Path.Combine(env.Local, "OldGame", "updater.exe"), StartupSource.UserRun, true, "Run", "OldGameUpdater"),
        new("svchost32", Path.Combine(env.Temp, "svchost32.exe"), Path.Combine(env.Temp, "svchost32.exe"), StartupSource.UserFolder, true, "StartupFolder", "svchost32.lnk"),
        new("SecurityHealth", Path.Combine(env.WindowsDir, "System32", "SecurityHealthSystray.exe"), Path.Combine(env.WindowsDir, "System32", "SecurityHealthSystray.exe"), StartupSource.AllUsers, true, "Run", "SecurityHealth"),
    ];

    public static List<StartupTask> Tasks(WinEnv env) =>
    [
        new(@"\GoogleUpdateTaskMachineUA", "GoogleUpdateTaskMachineUA", Path.Combine(env.ProgramFiles[1], "Google", "Update", "GoogleUpdate.exe"), TaskStart.Logon, true, true),
        new(@"\Adobe Acrobat Update Task", "Adobe Acrobat Update Task", Path.Combine(env.ProgramFiles[1], "Common Files", "Adobe", "ARM", "1.0", "AdobeARM.exe"), TaskStart.Logon, true, true),
        new(@"\CCleaner\CCleanerSkipUAC", "CCleanerSkipUAC", Path.Combine(env.ProgramFiles[0], "CCleaner", "CCleaner64.exe"), TaskStart.Boot, false, false),
    ];

    public static List<ServiceEntry> Services(WinEnv env) =>
    [
        new("AdobeARMservice", "Adobe Acrobat Update Service", Path.Combine(env.ProgramFiles[1], "Common Files", "Adobe", "ARM", "1.0", "armsvc.exe"), ServiceStart.Auto, true, false),
        new("Steam Client Service", "Steam Client Service", Path.Combine(env.ProgramFiles[1], "Common Files", "Steam", "steamservice.exe"), ServiceStart.Manual, false, true),
    ];

    /// Antivirus actif et à jour, chiffrement désactivé : une protection à activer.
    public static List<Protection> Protections() => Security.Build(
        new Security.SystemState([new("Microsoft Defender Antivirus", 0x061100)], [], 2, DateTime.Today.AddDays(-9)),
        true, (true, true), true, DateTime.Now);

    /// Une mise à jour en attente et 14 jours sans redémarrer : deux points orange.
    public static SystemHealth SystemHealth() =>
        new(["Mise à jour cumulative pour Windows 11 (KB5050000)"], "Healthy", ["Teams.exe", "Teams.exe"], 0, [], 45, 14);

    public static NetworkHealth NetworkHealth() =>
        new("Wi-Fi", "192.168.1.1", false, new PingResult(4, 0), new PingResult(18, 0), 23, ["192.168.1.1"], false);

    const long Mo = 1_048_576;

    /// Crée le faux arbre de démonstration la première fois. Fichiers creux : ils n’occupent presque rien sur le disque.
    public static void Seed(WinEnv env)
    {
        var fresh = !Directory.Exists(env.Home);
        SeedPhotos(env);
        if (!fresh) return;
        var now = DateTime.UtcNow;
        void Make(string path, long size, int daysOld, byte[]? content = null)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            using (var stream = File.Create(path))
            {
                if (content is not null) stream.Write(content);
                else stream.SetLength(size);
            }
            File.SetLastWriteTimeUtc(path, now.AddDays(-daysOld));
            File.SetLastAccessTimeUtc(path, now.AddDays(-daysOld));
        }
        string At(string root, string relative) => Path.Combine(root, Scanner.Native(relative));

        // Fichiers inutiles
        Make(At(env.Temp, @"setup_log_4821.tmp"), 42 * Mo, 3);
        Make(At(env.Temp, @"chrome_installer\unpack.bin"), 120 * Mo, 6);
        Make(At(env.Local, @"CrashDumps\Discord.exe.8812.dmp"), 85 * Mo, 20);
        Make(At(env.Local, @"D3DSCache\4f1a\shader.idx"), 64 * Mo, 2);
        Make(At(env.Local, @"Google\Chrome\User Data\Default\Cache\Cache_Data\data_1"), 310 * Mo, 1);
        Make(At(env.Local, @"Google\Chrome\User Data\Default\Code Cache\js\index"), 48 * Mo, 1);
        Make(At(env.Roaming, @"discord\Cache\Cache_Data\data_2"), 130 * Mo, 2);
        Make(At(env.Roaming, @"Zoom\logs\zoom_memlog.log"), 36 * Mo, 75);

        // Fichiers de Windows
        Make(Path.Combine(WindowsFiles.Download(env), "a1f3", "windows11.0-kb5044284-x64.cab"), 1_420 * Mo, 25);
        Make(Path.Combine(WindowsFiles.OldWindowsFolders(env)[0], "Windows", "explorer.bin"), 9_600 * Mo, 60);
        Make(Path.Combine(WindowsFiles.WindowsTemp(env), "MpCmdRun.log"), 18 * Mo, 9);
        Make(WindowsFiles.DumpLocations(env).Files[0], 820 * Mo, 45);
        Make(WindowsFiles.HibernationFile(env), 6_400 * Mo, 0);

        // Gros fichiers, doublons, téléchargements
        Make(At(env.Videos, @"Vacances 2024.mp4"), 1_850 * Mo, 200);
        Make(At(env.Documents, @"Sauvegarde téléphone.zip"), 720 * Mo, 400);
        var report = new byte[11 * Mo];
        new Random(1).NextBytes(report);
        Make(At(env.Documents, @"Rapport annuel.pdf"), 0, 120, report);
        Make(At(env.Desktop, @"Rapport annuel (copie).pdf"), 0, 60, report);
        Make(At(env.Downloads, @"VLC-3.0.21-win64.exe"), 42 * Mo, 90);
        Make(At(env.Downloads, @"ChromeSetup.exe"), 2 * Mo, 5);
        Make(At(env.Downloads, @"Photos mariage.zip"), 540 * Mo, 40);
        Make(At(env.Downloads, @"Photos mariage\IMG_0001.jpg"), 6 * Mo, 40);
        Make(At(env.Downloads, @"Facture EDF mars.pdf"), 1 * Mo, 240);

        // Développement
        Make(At(env.Local, @"npm-cache\_cacache\content-v2\sha512\aa"), 460 * Mo, 10);
        Make(At(env.Home, @".gradle\caches\modules-2\files.bin"), 930 * Mo, 15);
        Make(At(env.Home, @"Projets\vieux-site\package.json"), 0, 200, Encoding.UTF8.GetBytes("{}"));
        Make(At(env.Home, @"Projets\vieux-site\node_modules\react\index.js"), 210 * Mo, 200);
        Make(At(env.Home, @"Projets\calcul-rust\Cargo.toml"), 0, 120, Encoding.UTF8.GetBytes("[package]"));
        Make(At(env.Home, @"Projets\calcul-rust\target\debug\calcul.exe"), 1300 * Mo, 120);
        Make(At(env.Home, @".rustup\downloads\rust-std.tar.xz"), 280 * Mo, 60);

        // Système d’iPhone gardé par iTunes
        Make(At(env.Roaming, @"Apple Computer\iTunes\iPhone Software Updates\iPhone15,2_18.1_Restore.ipsw"), 7400 * Mo, 70);

        // Fichiers cachés : miniatures, fichiers d’un Mac, verrou d’Office, vieille sauvegarde, outil désinstallé
        Make(At(env.Home, @"Pictures\Vacances\Thumbs.db"), 3 * Mo, 30);
        Make(At(env.Desktop, @".DS_Store"), 0, 90, new byte[6148]);
        Make(At(env.Documents, @"Photos de Léa\._IMG_2041.jpg"), 0, 90, [0x00, 0x05, 0x16, 0x07, 0, 2, 0, 0]);
        Make(At(env.Documents, @"~$apport.docx"), 0, 12, new byte[162]);
        Make(At(env.Home, @".gitconfig.bak"), 0, 200, Encoding.UTF8.GetBytes("[user]"));
        Make(At(env.Home, @".android\avd\Pixel_7.avd\userdata.img"), 2_048 * Mo, 300);

        // Apps installées, leurs restes, apps disparues
        Make(At(env.Roaming, @"Spotify\Spotify.exe"), 30 * Mo, 30);
        Make(At(env.Local, @"Spotify\Storage\cache.bnk"), 650 * Mo, 3);
        Make(At(env.Roaming, @"Zoom\data\zoomus.enc.db"), 20 * Mo, 30);
        Make(At(env.ProgramFiles[0], @"VideoLAN\VLC\vlc.exe"), 1 * Mo, 90);
        Make(At(env.Local, @"Discord\Update.exe"), 2 * Mo, 30);
        Make(At(env.Local, @"Microsoft\OneDrive\OneDrive.exe"), 40 * Mo, 30);
        Make(At(env.Roaming, @"Skype\main.db"), 180 * Mo, 500);
        Make(At(env.Local, @"Ubisoft Game Launcher\cache\assets.bin"), 260 * Mo, 300);
        Make(At(env.Temp, @"svchost32.exe"), 1 * Mo, 12);
        Make(At(env.WindowsDir, @"System32\SecurityHealthSystray.exe"), 1 * Mo, 300);

        // Extensions de navigateur : Chrome (nom traduit par _locales, une désactivée, une intégrée ignorée) et Firefox
        byte[] Json(string text) => Encoding.UTF8.GetBytes(text);
        var chrome = At(env.Local, @"Google\Chrome\User Data");
        Make(Path.Combine(chrome, "Local State"), 0, 1, Json("""{"profile":{"info_cache":{"Default":{"name":"Personne 1"}}}}"""));
        Make(Path.Combine(chrome, "Default", "Secure Preferences"), 0, 1, Json("""
            {"extensions":{"settings":{
              "cjpalhdlnbpafiamejdnhcphjbkeiagm":{"path":"cjpalhdlnbpafiamejdnhcphjbkeiagm\\1.62.0_0","location":1,"disable_reasons":[],"manifest":{"name":"uBlock Origin"}},
              "aohghmighlieiainnegkcijnfilokake":{"path":"aohghmighlieiainnegkcijnfilokake\\0.10_0","location":1,"disable_reasons":[1],"manifest":{"name":"__MSG_appName__","default_locale":"en"}},
              "nmmhkkegccagdldgiimedpiccmgmieda":{"path":"nmmhkkegccagdldgiimedpiccmgmieda\\1.0.0.6_0","location":10,"manifest":{"name":"Chrome Web Store Payments"}}
            }}}
            """));
        Make(Path.Combine(chrome, "Default", "Extensions", "aohghmighlieiainnegkcijnfilokake", "0.10_0", "_locales", "en", "messages.json"), 0, 30,
            Json("""{"appName":{"message":"Google Docs"}}"""));
        var firefox = At(env.Roaming, @"Mozilla\Firefox");
        Make(Path.Combine(firefox, "profiles.ini"), 0, 30, Json("[General]\nStartWithLastProfile=1\n\n[Profile0]\nName=default-release\nIsRelative=1\nPath=Profiles/x7k2.default-release\n"));
        Make(Path.Combine(firefox, "Profiles", "x7k2.default-release", "extensions.json"), 0, 1, Json("""
            {"addons":[
              {"id":"{446900e4-71c2-419f-a6a7-df9c091e268b}","type":"extension","location":"app-profile","active":true,"defaultLocale":{"name":"Bitwarden"}},
              {"id":"formautofill@mozilla.org","type":"extension","location":"app-builtin","active":true,"defaultLocale":{"name":"Form Autofill"}}
            ]}
            """));

        // Corbeille : un document jeté il y a deux jours
        var bin = Path.Combine(env.Drives[0], "$Recycle.Bin", Sid);
        var original = Path.Combine(env.Documents, "Brouillon lettre.docx");
        Make(Path.Combine(bin, "$RK3J9QF.docx"), 2 * Mo, 2);
        var info = new List<byte>();
        info.AddRange(BitConverter.GetBytes(2L));
        info.AddRange(BitConverter.GetBytes(2 * Mo));
        info.AddRange(BitConverter.GetBytes(now.AddDays(-2).ToFileTimeUtc()));
        info.AddRange(BitConverter.GetBytes(original.Length + 1));
        info.AddRange(Encoding.Unicode.GetBytes(original + "\0"));
        Make(Path.Combine(bin, "$IK3J9QF.docx"), 0, 2, [.. info]);

        // Les dossiers prennent la date de leur contenu le plus récent, comme s’ils avaient vieilli avec lui.
        DateTime Age(string folder)
        {
            var latest = DateTime.MinValue;
            foreach (var child in Directory.EnumerateDirectories(folder)) latest = Max(latest, Age(child));
            foreach (var file in Directory.EnumerateFiles(folder)) latest = Max(latest, File.GetLastWriteTimeUtc(file));
            if (latest > DateTime.MinValue) Directory.SetLastWriteTimeUtc(folder, latest);
            return latest;
        }
        Age(Path.GetDirectoryName(env.Drives[0])!);
    }

    static DateTime Max(DateTime a, DateTime b) => a > b ? a : b;

    /// Photos semblables : une rafale de trois vues presque identiques, une autre photo, une vieille capture d’écran.
    /// Vraies images (dessinées ici) : l’analyse doit pouvoir les décoder.
    static void SeedPhotos(WinEnv env)
    {
        var burst = Path.Combine(env.Pictures, "Pellicule");
        if (Directory.Exists(burst)) return;
        Directory.CreateDirectory(burst);
        var taken = new DateTime(2025, 7, 14, 18, 30, 0, DateTimeKind.Local);
        void Draw(string path, DateTime date, SKColor sky, float shift, bool other = false)
        {
            using var bitmap = new SKBitmap(1200, 900);
            using (var canvas = new SKCanvas(bitmap))
            {
                using var gradient = new SKPaint { Shader = SKShader.CreateLinearGradient(new SKPoint(0, 0), new SKPoint(0, 900), [sky, SKColors.White], SKShaderTileMode.Clamp) };
                canvas.DrawRect(0, 0, 1200, 900, gradient);
                canvas.Translate(-shift, 0);
                using var paint = new SKPaint { IsAntialias = true };
                paint.Color = other ? new SKColor(0xD9, 0x4F, 0x2B) : new SKColor(0xFF, 0xC8, 0x3D);
                canvas.DrawCircle(other ? 300 : 860, 260, 110, paint);
                paint.Color = other ? new SKColor(0x2E, 0x4A, 0x7A) : new SKColor(0x2F, 0x7D, 0x4A);
                using var hills = new SKPath();
                hills.MoveTo(0, 900);
                hills.LineTo(0, other ? 420 : 620);
                hills.CubicTo(300, other ? 700 : 480, 700, other ? 380 : 700, 1300, other ? 640 : 520);
                hills.LineTo(1300, 900);
                hills.Close();
                canvas.DrawPath(hills, paint);
                // L’autre photo : des immeubles en contre-jour, pour qu’elle ne ressemble pas à la rafale.
                paint.Color = new SKColor(0x22, 0x22, 0x2A);
                for (var x = 0; other && x < 1200; x += 170) canvas.DrawRect(x, 300 + x % 3 * 90, 110, 600, paint);
            }
            using (var file = File.Create(path)) bitmap.Encode(file, path.EndsWith(".png") ? SKEncodedImageFormat.Png : SKEncodedImageFormat.Jpeg, 88);
            File.SetLastWriteTime(path, date);
        }
        Draw(Path.Combine(burst, "IMG_2041.jpg"), taken, new SKColor(0x6F, 0xB6, 0xF0), 0);
        Draw(Path.Combine(burst, "IMG_2042.jpg"), taken.AddSeconds(2), new SKColor(0x70, 0xB8, 0xF2), 18);
        Draw(Path.Combine(burst, "IMG_2043.jpg"), taken.AddSeconds(5), new SKColor(0x6C, 0xB2, 0xEC), 36);
        Draw(Path.Combine(burst, "IMG_2044.jpg"), taken.AddSeconds(30), new SKColor(0xF4, 0xA2, 0x6B), 0, other: true);
        var screenshots = Path.Combine(env.Pictures, "Screenshots");
        Directory.CreateDirectory(screenshots);
        Draw(Path.Combine(screenshots, "Capture d’écran 2025-03-02 101500.png"), DateTime.Now.AddDays(-90), new SKColor(0xE8, 0xE8, 0xE8), 0, other: true);
    }

    /// Boîte de réception de démonstration (hors Windows) : une newsletter, de vieux non lus, une grosse pièce jointe, des doublons.
    public static MailScan Mail()
    {
        var now = DateTime.Now;
        var messages = new List<MailMessage>();
        void Add(string sender, string subject, double daysAgo, long size = 40_000, bool read = true) =>
            messages.Add(new($"demo{messages.Count}", "demo", sender, subject, now.AddDays(-daysAgo), size, read));
        for (var i = 0; i < 6; i++) Add("La Boutique <news@boutique.example>", $"Les nouveautés de la semaine n°{40 - i}", 3 + 7 * i, read: i > 1);
        for (var i = 0; i < 3; i++) Add("Le Journal <lettre@journal.example>", "Votre lettre du matin", 1 + i);
        Add("Banque <info@banque.example>", "Votre relevé est disponible", 45, read: false);
        Add("Banque <info@banque.example>", "Votre relevé est disponible", 75, read: false);
        Add("Léa <lea@exemple.example>", "Photos des vacances", 20, 18_400_000);
        Add("Service client <support@vendeur.example>", "Votre facture", 420, 220_000);
        return new MailScan(messages, ["news@boutique.example", "lettre@journal.example"],
            new() { ["news@boutique.example"] = new Uri("https://boutique.example/desinscription") });
    }
}
