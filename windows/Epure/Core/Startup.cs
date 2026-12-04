using System.Runtime.Versioning;
using System.Text;
using Microsoft.Win32;

namespace Epure.Core;

public enum StartupSource
{
    /// Clé Run de l’utilisateur.
    UserRun,
    /// Raccourci du dossier Démarrage de l’utilisateur.
    UserFolder,
    /// Installé pour tous les utilisateurs (HKLM, dossier Démarrage commun) : l’interrupteur est dans HKLM.
    AllUsers,
}

/// Programme lancé à l’ouverture de session.
/// `ApprovedKey` et `ValueName` désignent son interrupteur dans StartupApproved, celui du Gestionnaire des tâches.
public sealed record StartupEntry(string Name, string Command, string? Target, StartupSource Source, bool Enabled, string ApprovedKey, string ValueName);

public static class Startup
{
    const string RunPath = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Run";
    const string ApprovedPath = @"SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved";

    /// Programmes, puis tâches planifiées, services et extensions de navigateur. Une source illisible n’empêche pas les autres.
    public static List<ScanItem> Scan(WinEnv env, List<string> notes)
    {
        var preview = env.IsFake || !OperatingSystem.IsWindows();
        var items = Entries(env)
            .OrderBy(e => e.Source == StartupSource.AllUsers).ThenBy(e => !e.Enabled).ThenBy(e => e.Name, StringComparer.CurrentCultureIgnoreCase)
            .Select(e => Item(e, env)).ToList();
        void Add(Func<IEnumerable<ScanItem>> read, string failure)
        {
            try { items.AddRange(read().OrderBy(i => i.Name, StringComparer.CurrentCultureIgnoreCase)); }
            catch (Exception) { notes.Add(failure); } // COM, registre ou fichier illisible : on le dit, on continue
        }
        Add(() => (preview ? Preview.Tasks(env) : OperatingSystem.IsWindows() ? StartupTasks.Read() : []).Select(t => Item(t, env)),
            L.T("Les tâches planifiées n’ont pas pu être lues."));
        Add(() => (preview ? Preview.Services(env) : OperatingSystem.IsWindows() ? Services.Read() : []).Select(s => Item(s, env)),
            L.T("Les services n’ont pas pu être lus."));
        Add(() => BrowserExtensions.Read(env).Select(e => Item(e, env)), L.T("Les extensions des navigateurs n’ont pas pu être lues."));
        return items;
    }

    static string Missing(string place) => L.F("Programme introuvable (reste d’une app désinstallée) · {0}", place);
    static bool Gone(string? target) => target is { } t && !Shell.Exists(t);

    /// Élément qui lance un programme disparu (reste d’une app désinstallée).
    public static bool IsBroken(ScanItem item) => Gone(item.Startup?.Target ?? item.ScheduledTask?.Target);

    static ScanItem Item(StartupTask task, WinEnv env)
    {
        var place = task.Target is { } target ? env.Tilde(target) : task.Path;
        var kind = task.IsUpdater ? L.T("Tâche de mise à jour") : L.T("Tâche planifiée");
        var when = task.When == TaskStart.Boot ? L.T("au démarrage de Windows") : L.T("à l’ouverture de session");
        return new ScanItem
        {
            Id = $"task:{task.Path}", Path = task.Target ?? "", Name = task.Name, Kind = Page.Startup, ScheduledTask = task,
            Detail = Gone(task.Target) ? Missing(place) : L.F("{0}, {1} · {2}", kind, when, place),
        };
    }

    static ScanItem Item(ServiceEntry service, WinEnv env)
    {
        var state = service.ChangedByEpure ? L.T("passé en manuel par Épure") : service.Running ? L.T("en cours") : L.T("arrêté");
        return new ScanItem
        {
            Id = $"service:{service.Name}", Path = service.Image, Name = service.DisplayName, Kind = Page.Startup, Service = service,
            Detail = L.F("Service, {0} · {1}", state, env.Tilde(service.Image)),
        };
    }

    static ScanItem Item(BrowserExtension extension, WinEnv env)
    {
        var parts = new List<string> { L.F("Extension de {0}", extension.Browser) };
        if (extension.Profile.Length > 0) parts.Add(L.F("profil {0}", extension.Profile));
        if (extension.Policy) parts.Add(L.T("imposée par une stratégie"));
        else if (extension.Unpacked) parts.Add(L.T("installée à la main"));
        return new ScanItem
        {
            Id = $"extension:{extension.Browser}:{extension.Profile}:{extension.Id}", Path = extension.Folder, Name = extension.Name,
            Kind = Page.Startup, Extension = extension, Detail = string.Join(" · ", parts),
        };
    }

    public static List<StartupEntry> Entries(WinEnv env) =>
        env.IsFake || !OperatingSystem.IsWindows() ? Preview.Startup(env) : Read(env);

    static ScanItem Item(StartupEntry entry, WinEnv env)
    {
        var place = entry.Target is { } target ? env.Tilde(target) : entry.Command;
        var detail = Gone(entry.Target) ? Missing(place)
            : entry.Source == StartupSource.AllUsers ? L.F("Pour tous les utilisateurs · {0}", place)
            : entry.Enabled ? L.F("S’ouvre à la connexion · {0}", place)
            : L.F("Désactivé · {0}", place);
        return new ScanItem
        {
            Id = $"startup:{entry.Source}:{entry.ApprovedKey}:{entry.ValueName}", Path = entry.Target ?? "", Name = entry.Name,
            Detail = detail, Kind = Page.Startup, Startup = entry,
        };
    }

    [SupportedOSPlatform("windows")]
    static List<StartupEntry> Read(WinEnv env)
    {
        var entries = new List<StartupEntry>();
        void FromRun(RegistryHive hive, RegistryView view, StartupSource source, string approvedKey)
        {
            using var root = RegistryKey.OpenBaseKey(hive, view);
            using var run = root.OpenSubKey(RunPath);
            using var approvedRoot = ApprovedRoot(hive);
            using var approved = approvedRoot.OpenSubKey($@"{ApprovedPath}\{approvedKey}");
            foreach (var name in run?.GetValueNames() ?? [])
            {
                if (run!.GetValue(name) is not string command || command.Length == 0) continue;
                entries.Add(new StartupEntry(name, command, Target(command), source, IsEnabled(approved?.GetValue(name) as byte[]), approvedKey, name));
            }
        }
        FromRun(RegistryHive.CurrentUser, RegistryView.Default, StartupSource.UserRun, "Run");
        FromRun(RegistryHive.LocalMachine, RegistryView.Registry64, StartupSource.AllUsers, "Run");
        if (Environment.Is64BitOperatingSystem) FromRun(RegistryHive.LocalMachine, RegistryView.Registry32, StartupSource.AllUsers, "Run32");

        var folders = new[]
        {
            (Path.Combine(env.Roaming, @"Microsoft\Windows\Start Menu\Programs\Startup"), StartupSource.UserFolder, RegistryHive.CurrentUser),
            (Path.Combine(env.ProgramData, @"Microsoft\Windows\Start Menu\Programs\StartUp"), StartupSource.AllUsers, RegistryHive.LocalMachine),
        };
        foreach (var (folder, source, hive) in folders)
        {
            if (!Directory.Exists(folder)) continue;
            using var approvedRoot = ApprovedRoot(hive);
            using var approved = approvedRoot.OpenSubKey($@"{ApprovedPath}\StartupFolder");
            foreach (var file in Directory.EnumerateFiles(folder).Where(f => !Path.GetFileName(f).Equals("desktop.ini", StringComparison.OrdinalIgnoreCase)))
            {
                var name = Path.GetFileName(file);
                var target = file.EndsWith(".lnk", StringComparison.OrdinalIgnoreCase) ? ShortcutTarget(file) : file;
                entries.Add(new StartupEntry(Path.GetFileNameWithoutExtension(file), file, target, source, IsEnabled(approved?.GetValue(name) as byte[]), "StartupFolder", name));
            }
        }
        return entries;
    }

    /// Interrupteurs du Gestionnaire des tâches : toujours dans la vue 64 bits, même pour Run32.
    [SupportedOSPlatform("windows")]
    static RegistryKey ApprovedRoot(RegistryHive hive) => RegistryKey.OpenBaseKey(hive, RegistryView.Registry64);

    /// Active ou désactive un programme, comme le Gestionnaire des tâches. Ceux de tous les utilisateurs
    /// demandent les droits d’administrateur, qu’Épure obtient au lancement.
    /// Rien n’est supprimé : il reste dans la liste et se réactive d’un clic.
    public static bool SetEnabled(StartupEntry entry, bool enabled)
    {
        if (!WinEnv.Current.CanModify || !OperatingSystem.IsWindows()) return false;
        try
        {
            using var root = ApprovedRoot(entry.Source == StartupSource.AllUsers ? RegistryHive.LocalMachine : RegistryHive.CurrentUser);
            using var key = root.CreateSubKey($@"{ApprovedPath}\{entry.ApprovedKey}");
            key.SetValue(entry.ValueName, ApprovalValue(enabled, DateTime.UtcNow), RegistryValueKind.Binary);
            return IsEnabled(key.GetValue(entry.ValueName) as byte[]) == enabled;
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException) { return false; }
    }

    /// Interrupteur de StartupApproved : premier octet pair = activé (absent = activé).
    public static bool IsEnabled(byte[]? value) => value is not { Length: > 0 } || (value[0] & 1) == 0;

    /// 12 octets : 02 (activé) ou 03 (désactivé), puis la date de désactivation.
    public static byte[] ApprovalValue(bool enabled, DateTime now)
    {
        var value = new byte[12];
        value[0] = enabled ? (byte)2 : (byte)3;
        if (!enabled) BitConverter.GetBytes(now.ToFileTimeUtc()).CopyTo(value, 4);
        return value;
    }

    /// Programme lancé par une ligne de commande de la clé Run (variables d’environnement développées).
    public static string? Target(string command)
    {
        var file = CommandLine.Split(Environment.ExpandEnvironmentVariables(command)).File;
        return file.Length > 0 && Path.IsPathRooted(file) ? file : null;
    }

    static string? ShortcutTarget(string shortcut)
    {
        try { return ParseShortcut(File.ReadAllBytes(shortcut)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    /// Cible d’un raccourci .lnk (format MS-SHLLINK : bloc LinkInfo, chemin local).
    public static string? ParseShortcut(byte[] data)
    {
        if (data.Length < 0x4C || BitConverter.ToInt32(data, 0) != 0x4C) return null;
        var flags = BitConverter.ToInt32(data, 0x14);
        var offset = 0x4C;
        if ((flags & 0x1) != 0) offset += 2 + BitConverter.ToUInt16(data, offset); // liste d’identifiants du Shell
        if ((flags & 0x2) == 0 || offset + 0x1C > data.Length) return null;
        var info = offset;
        var headerSize = BitConverter.ToInt32(data, info + 4);
        var infoFlags = BitConverter.ToInt32(data, info + 8);
        if ((infoFlags & 0x1) == 0) return null; // cible sur un partage réseau : pas de chemin local
        string Ansi(int at) { var end = Array.IndexOf(data, (byte)0, at); return Encoding.Latin1.GetString(data, at, (end < 0 ? data.Length : end) - at); }
        string Unicode(int at) { var end = at; while (end + 1 < data.Length && (data[end] | data[end + 1]) != 0) end += 2; return Encoding.Unicode.GetString(data, at, end - at); }
        var path = headerSize >= 0x24 && BitConverter.ToInt32(data, info + 0x1C) is var unicode && unicode > 0
            ? Unicode(info + unicode) : Ansi(info + BitConverter.ToInt32(data, info + 0x10));
        var suffix = Ansi(info + BitConverter.ToInt32(data, info + 0x18));
        return path.Length == 0 ? null : path + suffix;
    }
}
