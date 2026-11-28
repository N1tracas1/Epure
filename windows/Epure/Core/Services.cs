using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using Microsoft.Win32;

namespace Epure.Core;

public enum ServiceStart { Auto, DelayedAuto, Manual, Disabled }

/// Service d’un autre éditeur qui démarre avec Windows. `ChangedByEpure` : Épure l’a passé en manuel
/// et sait le remettre exactement comme avant.
public sealed record ServiceEntry(string Name, string DisplayName, string Image, ServiceStart Start, bool Running, bool ChangedByEpure)
{
    public bool StartsWithWindows => Start is ServiceStart.Auto or ServiceStart.DelayedAuto;
}

/// Services qui démarrent avec Windows, comme « Masquer tous les services Microsoft » de msconfig.
/// Désactiver = passer en démarrage manuel (jamais « Désactivé ») : une app qui en a besoin peut toujours le lancer.
public static class Services
{
    const string ServicesPath = @"SYSTEM\CurrentControlSet\Services";
    /// Type d’origine (« Auto » ou « DelayedAuto ») des services qu’Épure a passés en manuel : propre à la machine.
    const string MarksPath = @"SOFTWARE\Epure\Services";
    const uint NoChange = 0xFFFFFFFF, QueryConfig = 0x1, ChangeConfig = 0x2, AutoStart = 2, DemandStart = 3;

    /// Fabricants de matériel : pilotes graphiques, son, pavé tactile, lecteur d’empreinte (connexion avec Windows Hello).
    static readonly string[] HardwareVendors = ["Intel", "Advanced Micro Devices", "AMD", "NVIDIA", "Realtek", "Synaptics", "ELAN", "Qualcomm", "MediaTek", "Broadcom", "Dolby", "Conexant", "Goodix", "Waves", "Cirrus Logic"];

    [SupportedOSPlatform("windows")]
    public static List<ServiceEntry> Read()
    {
        var windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        using var root = Registry.LocalMachine.OpenSubKey(ServicesPath);
        using var marks = Registry.LocalMachine.OpenSubKey(MarksPath);
        var all = Scm.Enumerate();
        var needed = Needed(root, all.Select(s => s.Name));
        var entries = new List<ServiceEntry>();
        foreach (var (name, display, type, running) in all)
        {
            if ((type & 0x40) != 0) continue; // service propre à chaque utilisateur : appartient à Windows
            using var key = root?.OpenSubKey(name);
            if (key is null) continue;
            ServiceStart? start = (key.GetValue("Start") as int?, key.GetValue("DelayedAutostart") as int?) switch
            {
                (2, 1) => ServiceStart.DelayedAuto, (2, _) => ServiceStart.Auto, (3, _) => ServiceStart.Manual, (4, _) => ServiceStart.Disabled, _ => null,
            };
            var changed = start == ServiceStart.Manual && marks?.GetValue(name) is string;
            if (!changed && start is not (ServiceStart.Auto or ServiceStart.DelayedAuto)) continue;
            if (key.GetValue("ImagePath") is not string imagePath || ImageFile(imagePath, windows) is not { } image) continue;
            // Services dont l’échec fait redémarrer Windows, ou chargés tôt avec un groupe : bas niveau.
            if ((key.GetValue("ErrorControl") as int? ?? 1) >= 2 || key.GetValue("Group") is string { Length: > 0 }) continue;
            if (needed.Contains(name) || InSafeBoot(name) || IsMicrosoftOrHardware(image, windows) || IsProtected(name)) continue;
            entries.Add(new ServiceEntry(name, display, image, start!.Value, running, changed));
        }
        if (entries.Count == 0) return entries;
        var security = SecurityProductFolders();
        return [.. entries.Where(e => !security.Any(folder => Scanner.IsSameOrInside(e.Image, folder)))];
    }

    /// Fichier lancé par un ImagePath : « "C:\A B\x.exe" -k », \SystemRoot\…, \??\C:\…, system32\… relatif.
    public static string? ImageFile(string imagePath, string windows)
    {
        var file = CommandLine.Split(Environment.ExpandEnvironmentVariables(imagePath)).File;
        if (file.StartsWith(@"\??\", StringComparison.Ordinal)) file = file[4..];
        if (file.StartsWith(@"\SystemRoot\", StringComparison.OrdinalIgnoreCase)) file = Path.Combine(windows, file[12..]);
        else if (!Path.IsPathRooted(file)) file = Path.Combine(windows, file);
        return file.Length > 0 ? file : null;
    }

    /// Passe en démarrage manuel sans arrêter le service : effet au prochain démarrage de Windows.
    /// Le type est relu au moment du changement : la liste affichée peut dater d’avant une réactivation.
    public static bool SetManual(string name)
    {
        if (!OperatingSystem.IsWindows() || !WinEnv.Current.CanModify) return false;
        try
        {
            using (var key = Registry.LocalMachine.OpenSubKey($@"{ServicesPath}\{name}"))
            {
                if (key?.GetValue("Start") as int? != 2) return false; // plus en démarrage automatique
                var current = key.GetValue("DelayedAutostart") as int? == 1 ? ServiceStart.DelayedAuto : ServiceStart.Auto;
                using var marks = Registry.LocalMachine.CreateSubKey(MarksPath);
                marks.SetValue(name, current.ToString());
            }
            if (Apply(name, DemandStart, null)) return true;
            using (var marks = Registry.LocalMachine.CreateSubKey(MarksPath)) marks.DeleteValue(name, false);
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException) { }
        return false;
    }

    /// Remet exactement le type noté avant le changement, démarrage différé compris.
    public static bool Restore(string name)
    {
        if (!OperatingSystem.IsWindows() || !WinEnv.Current.CanModify) return false;
        try
        {
            using var marks = Registry.LocalMachine.CreateSubKey(MarksPath);
            if (!Enum.TryParse<ServiceStart>(marks.GetValue(name) as string, out var original)) return false;
            if (!Apply(name, AutoStart, original == ServiceStart.DelayedAuto)) return false;
            marks.DeleteValue(name, false);
            return true;
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException) { return false; }
    }

    /// Le drapeau « différé » est toujours écrit : il reste dans le registre quand le service est manuel.
    [SupportedOSPlatform("windows")]
    static bool Apply(string name, uint start, bool? delayed) => Scm.With(name, QueryConfig | ChangeConfig, service =>
    {
        if (!Scm.ChangeServiceConfigW(service, NoChange, start, NoChange, null, null, 0, null, null, null, null)) return false;
        var flag = delayed == true ? 1 : 0;
        return delayed is null || Scm.ChangeServiceConfig2W(service, 3 /* démarrage différé */, ref flag);
    }) ?? false;

    /// Antivirus protégé, ou service qu’on ne peut même pas interroger : rien n’est proposé.
    [SupportedOSPlatform("windows")]
    static bool IsProtected(string name) =>
        Scm.With(name, QueryConfig, service => !Scm.QueryServiceConfig2W(service, 12 /* lancement protégé */, out var level, 4, out _) || level != 0) ?? true;

    [SupportedOSPlatform("windows")]
    static bool IsMicrosoftOrHardware(string image, string windows)
    {
        // Tout ce qui est dans Windows (svchost et ses services, fichiers signés par catalogue) appartient à Windows.
        if (Scanner.IsSameOrInside(image, windows) || !File.Exists(image)) return true;
        // Le signataire vérifié, jamais l’éditeur déclaré : un faux « NVIDIA » non signé reste visible.
        if (Signature.Organization(image) is not { } signer) return false;
        return signer == "Microsoft Corporation" || HardwareVendors.Any(v => signer.Equals(v, StringComparison.OrdinalIgnoreCase)
            || signer.StartsWith(v + " ", StringComparison.OrdinalIgnoreCase) || signer.StartsWith(v + ",", StringComparison.OrdinalIgnoreCase));
    }

    /// Services dont un service automatique dépend (ils démarreraient quand même), et fournisseurs réseau utilisés à la connexion.
    [SupportedOSPlatform("windows")]
    static HashSet<string> Needed(RegistryKey? root, IEnumerable<string> names)
    {
        var needed = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var name in names)
        {
            using var key = root?.OpenSubKey(name);
            if (key?.GetValue("Start") as int? == 2 && key.GetValue("DependOnService") is string[] dependencies) needed.UnionWith(dependencies);
        }
        using var order = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\NetworkProvider\Order");
        if (order?.GetValue("ProviderOrder") is string providers) needed.UnionWith(providers.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries));
        return needed;
    }

    /// Nécessaires même en mode sans échec.
    [SupportedOSPlatform("windows")]
    static bool InSafeBoot(string name) => new[] { "Minimal", "Network" }.Any(mode =>
    {
        using var key = Registry.LocalMachine.OpenSubKey($@"SYSTEM\CurrentControlSet\Control\SafeBoot\{mode}\{name}");
        return key is not null;
    });

    /// Dossiers des antivirus et pare-feu déclarés au Centre de sécurité : leurs services ne sont jamais proposés.
    static List<string> SecurityProductFolders()
    {
        const string script = """
            foreach ($c in 'AntiVirusProduct', 'FirewallProduct') {
              try { Get-CimInstance -Namespace root/SecurityCenter2 -ClassName $c -ErrorAction Stop | ForEach-Object { $_.pathToSignedProductExe; $_.pathToSignedReportingExe } } catch { }
            }
            """;
        var output = Shell.PowerShell(script, TimeSpan.FromSeconds(20))?.Output ?? "";
        return [.. output.Split('\n', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
            .Select(line => Environment.ExpandEnvironmentVariables(line.Trim('"'))).Where(Path.IsPathRooted)
            .Select(path => Path.GetDirectoryName(path)!).Where(folder => folder.Length > 3).Distinct(StringComparer.OrdinalIgnoreCase)];
    }

    [SupportedOSPlatform("windows")]
    static class Scm
    {
        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern nint OpenSCManagerW(string? machine, string? database, uint access);
        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern nint OpenServiceW(nint manager, string name, uint access);
        [DllImport("advapi32.dll", SetLastError = true)] static extern bool CloseServiceHandle(nint handle);
        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool EnumServicesStatusExW(nint manager, int level, uint type, uint state, nint buffer, int size, out int needed, out int returned, ref int resume, string? group);
        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool ChangeServiceConfigW(nint service, uint type, uint start, uint error, string? path, string? group, nint tag, string? dependencies, string? account, string? password, string? display);
        [DllImport("advapi32.dll", SetLastError = true)] public static extern bool ChangeServiceConfig2W(nint service, uint level, ref int info);
        [DllImport("advapi32.dll", SetLastError = true)] public static extern bool QueryServiceConfig2W(nint service, uint level, out int info, int size, out int needed);

        [StructLayout(LayoutKind.Sequential)]
        struct EnumStatus { public nint Name, Display; public uint Type, State, Controls, Exit, SpecificExit, CheckPoint, WaitHint, ProcessId, Flags; }

        public static T? With<T>(string name, uint access, Func<nint, T> action) where T : struct
        {
            var manager = OpenSCManagerW(null, null, 0x1 /* connexion */);
            if (manager == 0) return null;
            try
            {
                var service = OpenServiceW(manager, name, access);
                if (service == 0) return null;
                try { return action(service); }
                finally { CloseServiceHandle(service); }
            }
            finally { CloseServiceHandle(manager); }
        }

        /// Services Win32 seulement (pas les pilotes), nom affiché déjà traduit par Windows.
        public static List<(string Name, string Display, uint Type, bool Running)> Enumerate()
        {
            var list = new List<(string, string, uint, bool)>();
            var manager = OpenSCManagerW(null, null, 0x1 | 0x4 /* connexion, énumération */);
            if (manager == 0) return list;
            const int size = 256 * 1024; // plafond d’un appel
            var buffer = Marshal.AllocHGlobal(size);
            try
            {
                var resume = 0;
                bool more;
                do
                {
                    var ok = EnumServicesStatusExW(manager, 0, 0x30, 3, buffer, size, out _, out var count, ref resume, null);
                    more = !ok && Marshal.GetLastPInvokeError() == 234; // la suite arrive avec `resume`
                    if (!ok && !more) break;
                    for (var i = 0; i < count; i++)
                    {
                        var status = Marshal.PtrToStructure<EnumStatus>(buffer + i * Marshal.SizeOf<EnumStatus>());
                        list.Add((Marshal.PtrToStringUni(status.Name)!, Marshal.PtrToStringUni(status.Display) ?? "", status.Type, status.State == 4));
                    }
                } while (more);
            }
            finally
            {
                Marshal.FreeHGlobal(buffer);
                CloseServiceHandle(manager);
            }
            return list;
        }
    }
}
