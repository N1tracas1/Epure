using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text.Json;
using Microsoft.Win32;

namespace Epure.Core;

/// Une protection de Windows et son état. `IsOn` nul : l’état n’a pas pu être lu.
/// `Settings` : page de Windows à ouvrir pour l’activer (c’est l’utilisateur qui l’active).
public sealed record Protection(string Id, string Title, string Explanation, bool? IsOn, string Detail, string? Settings);

/// Programme au démarrage dont l’origine pose question.
public sealed record AuditFinding(string Id, string Name, string Location, string Reason, bool Danger, string RevealPath);

public sealed record AuditReport(int Checked, List<AuditFinding> Findings, int Unverifiable);

public enum DefenderOutcome { Clean, Threats, Failed, Cancelled }

public sealed record DefenderResult(DefenderOutcome Outcome, string Message);

public static class Security
{
    /// Organisation (O=) d’un nom de certificat : « Advanced Micro Devices, Inc. ».
    public static string? OrganizationOf(X500DistinguishedName subject) =>
        subject.EnumerateRelativeDistinguishedNames().FirstOrDefault(r => !r.HasMultipleElements && r.GetSingleElementType().Value == "2.5.4.10")?.GetSingleElementValue();

    // MARK: Protections

    public static List<Protection> Protections(WinEnv env) =>
        env.IsFake || !OperatingSystem.IsWindows() ? Preview.Protections() : ReadProtections();

    const string StateScript = """
        $r = @{}
        try { $r.av = @(Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction Stop | ForEach-Object { @{ name = $_.displayName; state = [int]$_.productState } }) } catch { }
        try { $r.fw = @(Get-CimInstance -Namespace root/SecurityCenter2 -ClassName FirewallProduct -ErrorAction Stop | ForEach-Object { @{ name = $_.displayName; state = [int]$_.productState } }) } catch { }
        try { $r.bitlocker = [int](New-Object -ComObject Shell.Application).NameSpace("$env:SystemDrive\").Self.ExtendedProperty('System.Volume.BitLockerProtection') } catch { }
        try { $h = Get-HotFix -ErrorAction Stop | Where-Object InstalledOn | Sort-Object InstalledOn -Descending | Select-Object -First 1; if ($h) { $r.hotfix = $h.InstalledOn.ToString('yyyy-MM-dd') } } catch { }
        $r | ConvertTo-Json -Depth 3 -Compress
        """;

    /// Produit de sécurité déclaré au Centre de sécurité (antivirus ou pare-feu d’un éditeur).
    public sealed record Product(string Name, int State)
    {
        /// productState : 0xTTEESS, EE = 0x10 ou 0x11 si actif, SS = 0x00 si les signatures sont à jour.
        public bool Enabled => ((State >> 12) & 0xF) == 1;
        public bool UpToDate => ((State >> 4) & 0xF) == 0;
    }

    public sealed record SystemState(List<Product>? Antivirus, List<Product> Firewalls, int? BitLocker, DateTime? LastUpdate);

    /// Lit la réponse JSON du script (un tableau d’un seul élément peut arriver comme un objet).
    public static SystemState ParseState(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            List<Product>? Products(string name)
            {
                if (!root.TryGetProperty(name, out var value)) return null;
                var items = value.ValueKind == JsonValueKind.Array ? value.EnumerateArray().ToList() : [value];
                return [.. items.Where(i => i.ValueKind == JsonValueKind.Object).Select(i => new Product(
                    i.TryGetProperty("name", out var n) ? n.GetString() ?? "" : "",
                    i.TryGetProperty("state", out var s) && s.TryGetInt32(out var state) ? state : 0))];
            }
            int? bitlocker = root.TryGetProperty("bitlocker", out var b) && b.TryGetInt32(out var bl) ? bl : null;
            DateTime? update = root.TryGetProperty("hotfix", out var h) && DateTime.TryParse(h.GetString(), out var date) ? date : null;
            return new SystemState(Products("av"), Products("fw") ?? [], bitlocker, update);
        }
        catch (JsonException) { return new SystemState(null, [], null, null); }
    }

    [SupportedOSPlatform("windows")]
    static List<Protection> ReadProtections()
    {
        var output = Shell.PowerShell(StateScript, TimeSpan.FromSeconds(30))?.Output.Trim();
        var state = string.IsNullOrEmpty(output) ? new SystemState(null, [], null, null) : ParseState(output);
        return Build(state, WindowsFirewallOn(), UacState(), SmartScreenOn(), DateTime.Now);
    }

    /// Assemble la liste à partir des états lus : séparé de la lecture pour être testé.
    public static List<Protection> Build(SystemState state, bool? windowsFirewall, (bool On, bool Prompts)? uac, bool smartScreen, DateTime now)
    {
        var list = new List<Protection>();

        bool? avOn = null;
        string avDetail = L.T("Indisponible");
        if (state.Antivirus is { Count: > 0 } products)
        {
            var active = products.Where(p => p.Enabled).ToList();
            avOn = active.Count > 0 && active.Any(p => p.UpToDate);
            avDetail = active.Count == 0 ? L.T("Désactivé")
                : active.Any(p => p.UpToDate) ? string.Join(", ", active.Select(p => p.Name))
                : L.F("{0} · signatures pas à jour", string.Join(", ", active.Select(p => p.Name)));
        }
        list.Add(new("antivirus", L.T("Antivirus"), L.T("Surveille en permanence les fichiers que tu ouvres et télécharges."), avOn, avDetail, "windowsdefender://threat"));

        var otherFirewall = state.Firewalls.FirstOrDefault(p => p.Enabled);
        bool? firewallOn = otherFirewall is not null ? true : windowsFirewall;
        var firewallDetail = otherFirewall?.Name ?? (windowsFirewall switch { true => L.T("Actif"), false => L.T("Désactivé"), _ => L.T("Indisponible") });
        list.Add(new("firewall", L.T("Pare-feu"), L.T("Bloque les connexions entrantes non désirées, utile sur les Wi-Fi publics."), firewallOn, firewallDetail, "windowsdefender://network"));

        bool? updated = state.LastUpdate is { } last ? (now - last).TotalDays <= 60 : null;
        var updateDetail = state.LastUpdate is { } d ? L.F("Dernière mise à jour installée le {0}", Format.Date(d)) : L.T("Indisponible");
        list.Add(new("update", L.T("Windows Update"), L.T("Installe les correctifs de sécurité de Microsoft. Plus de deux mois sans mise à jour, c’est trop."), updated, updateDetail, "ms-settings:windowsupdate"));

        var uacDetail = uac switch
        {
            null => L.T("Indisponible"),
            { On: false } => L.T("Désactivé"),
            { Prompts: false } => L.T("Ne demande plus de confirmation"),
            _ => L.T("Actif"),
        };
        list.Add(new("uac", L.T("Contrôle de compte d’utilisateur"), L.T("Demande ton accord avant qu’un programme modifie Windows."), uac is { } u ? u.On && u.Prompts : null, uacDetail, "UserAccountControlSettings.exe"));

        list.Add(new("smartscreen", "SmartScreen", L.T("Prévient avant d’ouvrir une app ou un fichier téléchargé inconnu ou dangereux."), smartScreen, smartScreen ? L.T("Actif") : L.T("Désactivé"), "windowsdefender://appbrowser"));

        var (encrypted, encryptionDetail) = state.BitLocker switch
        {
            1 or 6 => ((bool?)true, L.T("Activé")),
            3 => (true, L.T("Chiffrement en cours")),
            5 => (false, L.T("En pause")),
            8 => (false, L.T("En attente d’activation")),
            2 or 4 => (false, L.T("Désactivé")),
            _ => (null, L.T("Indisponible sur cette édition de Windows")),
        };
        list.Add(new("bitlocker", L.T("Chiffrement du disque (BitLocker)"), L.T("Chiffre ton disque : en cas de vol, tes données restent illisibles."), encrypted, encryptionDetail, "ms-settings:deviceencryption"));

        return list;
    }

    [SupportedOSPlatform("windows")]
    static bool? WindowsFirewallOn()
    {
        const string root = @"SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy";
        try
        {
            // Réseaux privés et publics : ceux d’un particulier (le profil « domaine » sert en entreprise).
            var profiles = new[] { "StandardProfile", "PublicProfile" }
                .Select(p => Registry.LocalMachine.OpenSubKey($@"{root}\{p}")?.GetValue("EnableFirewall") as int?).ToList();
            return profiles.All(p => p is null) ? null : profiles.All(p => p != 0);
        }
        catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException) { return null; }
    }

    [SupportedOSPlatform("windows")]
    static (bool On, bool Prompts)? UacState()
    {
        try
        {
            using var key = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System");
            if (key is null) return null;
            // Valeurs absentes : réglage d’usine (activé, avec confirmation).
            return ((key.GetValue("EnableLUA") as int? ?? 1) != 0, (key.GetValue("ConsentPromptBehaviorAdmin") as int? ?? 5) != 0);
        }
        catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException) { return null; }
    }

    [SupportedOSPlatform("windows")]
    static bool SmartScreenOn()
    {
        try
        {
            if (Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Policies\Microsoft\Windows\System")?.GetValue("EnableSmartScreen") is int policy && policy == 0) return false;
            var value = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer")?.GetValue("SmartScreenEnabled") as string;
            return !string.Equals(value, "Off", StringComparison.OrdinalIgnoreCase);
        }
        catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException) { return true; }
    }

    // MARK: Programmes au démarrage

    static readonly string[] Interpreters = ["cmd", "powershell", "pwsh", "wscript", "cscript", "mshta", "rundll32", "regsvr32"];

    /// Vérifie ce qui se lance à l’ouverture de session : programme disparu, caché dans un dossier temporaire,
    /// script ou signature numérique absente ou invalide.
    // ponytail: clés Run et dossiers Démarrage seulement ; ajouter les tâches planifiées et les services si besoin.
    public static AuditReport Audit(WinEnv env, ScanProgress progress)
    {
        var entries = Startup.Entries(env);
        var findings = new List<AuditFinding>();
        var unverifiable = 0;
        foreach (var (entry, index) in entries.Select((e, i) => (e, i)))
        {
            progress.Report((double)index / Math.Max(entries.Count, 1), () => L.F("Démarrage · {0}", entry.Name));
            var location = entry.Target is { } t ? env.Tilde(t) : entry.Command;
            AuditFinding Finding(string reason, bool danger) =>
                new($"{entry.Source}:{entry.ApprovedKey}:{entry.ValueName}", entry.Name, location, reason, danger, entry.Target ?? "");

            if (entry.Target is not { } target) { unverifiable++; continue; }
            var program = Path.GetFileNameWithoutExtension(target).ToLowerInvariant();
            if (!Shell.Exists(target))
                findings.Add(Finding(L.T("Lance un programme qui n’existe plus (reste d’une app désinstallée)"), false));
            else if (IsSuspiciousPath(target, env))
                findings.Add(Finding(L.T("Lance un programme placé dans un dossier temporaire ou public"), true));
            else if (Interpreters.Contains(program))
                findings.Add(IsHiddenCommand(entry.Command)
                    ? Finding(L.T("Lance une commande PowerShell masquée : technique courante des logiciels malveillants"), true)
                    : Finding(L.F("Lance un script ({0}) : vérifie que tu le connais", entry.Command), program == "mshta"));
            else if (!target.StartsWith(env.WindowsDir, StringComparison.OrdinalIgnoreCase))
            {
                switch (OperatingSystem.IsWindows() ? Signature.Check(target) : SignatureCheck.Fine)
                {
                    case SignatureCheck.Unsigned: findings.Add(Finding(L.T("Programme non signé : son auteur est inconnu"), false)); break;
                    case SignatureCheck.Untrusted: findings.Add(Finding(L.T("Programme signé par un auteur que Windows ne reconnaît pas"), false)); break;
                    case SignatureCheck.Invalid: findings.Add(Finding(L.T("Programme dont la signature est invalide : il a peut-être été modifié"), true)); break;
                    case SignatureCheck.Unreadable: unverifiable++; break;
                }
            }
        }
        var ordered = findings.OrderBy(f => !f.Danger).ThenBy(f => f.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
        return new AuditReport(entries.Count - unverifiable, ordered, unverifiable);
    }

    public static bool IsSuspiciousPath(string path, WinEnv env)
    {
        string[] risky = [env.Temp, Path.Combine(Path.GetDirectoryName(env.Home) ?? env.Home, "Public"), env.Downloads];
        return risky.Any(folder => Scanner.IsSameOrInside(path, folder))
            || path.Contains(@"\$Recycle.Bin\", StringComparison.OrdinalIgnoreCase);
    }

    /// PowerShell lancé avec une commande encodée en base 64 (-e, -enc, -EncodedCommand…) : illisible sans la décoder.
    public static bool IsHiddenCommand(string command)
    {
        var parts = CommandLine.Split(command);
        if (Path.GetFileNameWithoutExtension(parts.File).ToLowerInvariant() is not ("powershell" or "pwsh")) return false;
        return parts.Arguments.Split(' ', StringSplitOptions.RemoveEmptyEntries).Any(part =>
        {
            if (part[0] is not ('-' or '/')) return false;
            var flag = part[1..].ToLowerInvariant();
            return flag is "e" or "ec" || (flag.Length >= 2 && "encodedcommand".StartsWith(flag, StringComparison.Ordinal));
        });
    }

    // MARK: Microsoft Defender

    /// Analyse avec Microsoft Defender : rapide (tout le PC, endroits sensibles) ou d’un dossier.
    /// Defender met lui-même en quarantaine ce qu’il trouve, récupérable depuis Sécurité Windows.
    public static async Task<DefenderResult> DefenderScan(string? folder, CancellationToken token)
    {
        if (!WinEnv.Current.CanModify || !OperatingSystem.IsWindows())
            return new(DefenderOutcome.Failed, L.T("Microsoft Defender n’est disponible que sur Windows."));
        var tool = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Windows Defender", "MpCmdRun.exe");
        if (!File.Exists(tool)) return new(DefenderOutcome.Failed, L.T("Microsoft Defender est introuvable sur ce PC."));

        var start = new ProcessStartInfo(tool) { RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true };
        foreach (var argument in folder is null ? ["-Scan", "-ScanType", "1"] : new[] { "-Scan", "-ScanType", "3", "-File", folder }) start.ArgumentList.Add(argument);
        try
        {
            using var process = Process.Start(start);
            if (process is null) return new(DefenderOutcome.Failed, L.T("Microsoft Defender n’a pas pu être lancé."));
            var output = process.StandardOutput.ReadToEndAsync(CancellationToken.None);
            try { await process.WaitForExitAsync(token); }
            catch (OperationCanceledException) { process.Kill(true); return new(DefenderOutcome.Cancelled, L.T("Analyse arrêtée.")); }
            return process.ExitCode switch
            {
                0 => new(DefenderOutcome.Clean, L.T("Aucune menace trouvée.")),
                2 => new(DefenderOutcome.Threats, L.T("Defender a trouvé des menaces et les a mises en quarantaine. Ouvre l’historique de protection pour les voir.")),
                _ => new(DefenderOutcome.Failed, LastLine(await output) ?? L.T("Microsoft Defender n’a pas pu terminer l’analyse. Un autre antivirus est peut-être actif.")),
            };
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { return new(DefenderOutcome.Failed, e.Message); }
    }

    static string? LastLine(string text) =>
        text.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).LastOrDefault();
}

public enum SignatureCheck { Fine, Unsigned, Untrusted, Invalid, Unreadable }

/// Signature Authenticode d’un fichier, vérifiée hors ligne (pas de contrôle de révocation sur Internet).
[SupportedOSPlatform("windows")]
static class Signature
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct WINTRUST_FILE_INFO
    {
        public uint cbStruct;
        public string pcwszFilePath;
        public IntPtr hFile;
        public IntPtr pgKnownSubject;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct WINTRUST_DATA
    {
        public uint cbStruct;
        public IntPtr pPolicyCallbackData, pSIPClientData;
        public uint dwUIChoice, fdwRevocationChecks, dwUnionChoice;
        public IntPtr pFile;
        public uint dwStateAction;
        public IntPtr hWVTStateData, pwszURLReference;
        public uint dwProvFlags, dwUIContext;
        public IntPtr pSignatureSettings;
    }

    [DllImport("wintrust.dll", CharSet = CharSet.Unicode)]
    static extern int WinVerifyTrust(IntPtr hwnd, [MarshalAs(UnmanagedType.LPStruct)] Guid action, ref WINTRUST_DATA data);

    static readonly Guid GenericVerifyV2 = new("00AAC56B-CD44-11d0-8CC2-00C04FC295EE");
    const uint WTD_UI_NONE = 2, WTD_REVOKE_NONE = 0, WTD_CHOICE_FILE = 1, WTD_STATEACTION_VERIFY = 1, WTD_STATEACTION_CLOSE = 2, WTD_CACHE_ONLY_URL_RETRIEVAL = 0x1000;
    const int TRUST_E_NOSIGNATURE = unchecked((int)0x800B0100), TRUST_E_SUBJECT_FORM_UNKNOWN = unchecked((int)0x800B0003),
        CERT_E_UNTRUSTEDROOT = unchecked((int)0x800B0109), CERT_E_CHAINING = unchecked((int)0x800B010A),
        TRUST_E_BAD_DIGEST = unchecked((int)0x80096010), TRUST_E_EXPLICIT_DISTRUST = unchecked((int)0x800B0111), CERT_E_REVOKED = unchecked((int)0x800B010C);

    public static SignatureCheck Check(string path)
    {
        var file = new WINTRUST_FILE_INFO { cbStruct = (uint)Marshal.SizeOf<WINTRUST_FILE_INFO>(), pcwszFilePath = path };
        var pointer = Marshal.AllocHGlobal(Marshal.SizeOf<WINTRUST_FILE_INFO>());
        try
        {
            Marshal.StructureToPtr(file, pointer, false);
            var data = new WINTRUST_DATA
            {
                cbStruct = (uint)Marshal.SizeOf<WINTRUST_DATA>(), dwUIChoice = WTD_UI_NONE, fdwRevocationChecks = WTD_REVOKE_NONE,
                dwUnionChoice = WTD_CHOICE_FILE, pFile = pointer, dwStateAction = WTD_STATEACTION_VERIFY, dwProvFlags = WTD_CACHE_ONLY_URL_RETRIEVAL,
            };
            var result = WinVerifyTrust(new IntPtr(-1), GenericVerifyV2, ref data);
            data.dwStateAction = WTD_STATEACTION_CLOSE;
            WinVerifyTrust(new IntPtr(-1), GenericVerifyV2, ref data);
            return result switch
            {
                0 => SignatureCheck.Fine,
                TRUST_E_NOSIGNATURE or TRUST_E_SUBJECT_FORM_UNKNOWN => SignatureCheck.Unsigned,
                CERT_E_UNTRUSTEDROOT or CERT_E_CHAINING => SignatureCheck.Untrusted,
                TRUST_E_BAD_DIGEST or TRUST_E_EXPLICIT_DISTRUST or CERT_E_REVOKED => SignatureCheck.Invalid,
                _ => SignatureCheck.Unreadable,
            };
        }
        finally
        {
            Marshal.DestroyStructure<WINTRUST_FILE_INFO>(pointer);
            Marshal.FreeHGlobal(pointer);
        }
    }

    /// Organisation (O=) du certificat qui a signé le fichier, si sa signature est valide : on ne se fie jamais
    /// à l’éditeur déclaré dans le fichier. Nul pour un fichier signé par catalogue (la plupart de ceux de Windows).
    public static string? Organization(string path)
    {
        if (!File.Exists(path) || Check(path) != SignatureCheck.Fine) return null;
#pragma warning disable SYSLIB0057 // seul moyen de la bibliothèque standard pour lire le signataire Authenticode
        try { return Security.OrganizationOf(new X509Certificate2(X509Certificate.CreateFromSignedFile(path)).SubjectName); }
        catch (CryptographicException) { return null; }
#pragma warning restore SYSLIB0057
    }
}