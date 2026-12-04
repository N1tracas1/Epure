using System.Diagnostics;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.Versioning;
using System.Text.Json;
using Microsoft.Win32;

namespace Epure.Core;

/// Couleur d’un contrôle. L’état général d’Optimisation est celui du pire contrôle connu :
/// pas de note inventée, chaque couleur vient d’une règle affichée à côté.
public enum HealthLevel { Unknown, Ok, Warning, Problem }

public enum HealthCategory { Performance, Storage, Startup, System, Security, Network }

/// `Rule` : comment la couleur est choisie, affiché tel quel. `Advice` : quoi faire s’il n’est pas vert. `Page` : rubrique où agir.
public sealed record HealthCheck(string Id, HealthCategory Category, string Title, string Value, HealthLevel Level, string Rule, string? Advice = null, Page? Page = null);

/// Ce que Windows dit de lui-même. Null = pas pu le lire.
public sealed record SystemHealth(List<string>? Updates, string? DiskStatus, List<string> CrashedApps, int Shutdowns, List<string>? FailingDevices, int? BootSeconds, int? UptimeDays);

public sealed record PingResult(double? Ms, double Loss);

public sealed record NetworkHealth(string? Link, string? Gateway, bool Vpn, PingResult? Router, PingResult Internet, double? DnsMs, List<string> DnsServers, bool Proxy);

/// Entretien à la demande : chaque action part de son bouton, jamais toute seule (même nom que sur Mac).
public static class Maintenance
{
    /// Vide le cache DNS de Windows (sans droits d’administrateur). Faux si Windows a refusé.
    public static bool FlushDns() => Shell.Run("ipconfig.exe", "/flushdns", TimeSpan.FromSeconds(15)) is { Status: 0 };
}

/// Règles des contrôles : des fonctions pures, testées. Mêmes seuils que la version Mac (Sources/Epure/HealthChecks.swift).
public static class HealthRules
{
    public static string Title(this HealthCategory category) => category switch
    {
        HealthCategory.Performance => L.T("Performances"),
        HealthCategory.Storage => L.T("Stockage"),
        HealthCategory.Startup => L.T("Démarrage"),
        HealthCategory.System => L.T("Système"),
        HealthCategory.Security => L.T("Sécurité"),
        _ => L.T("Réseau"),
    };

    public static HealthCheck Disk(long free, long total)
    {
        var fraction = total > 0 ? (double)free / total : 0;
        var level = total <= 0 ? HealthLevel.Unknown : fraction < 0.05 ? HealthLevel.Problem : fraction < 0.15 ? HealthLevel.Warning : HealthLevel.Ok;
        return new("disk", HealthCategory.Storage, L.T("Espace libre"), L.F("{0} libres ({1} %)", Format.Bytes(free), (int)Math.Round(fraction * 100)), level,
            L.T("Vert : 15 % libre ou plus. Orange : moins de 15 %. Rouge : moins de 5 %."),
            L.T("Fais de la place : commence par l’analyse de l’accueil, puis les gros fichiers."), Page.Home);
    }

    /// `load` : charge mémoire de Windows, en %.
    public static HealthCheck Memory(int load) => new("memory", HealthCategory.Performance, L.T("Mémoire utilisée"), L.F("{0} %", load),
        load >= 90 ? HealthLevel.Problem : load >= 80 ? HealthLevel.Warning : HealthLevel.Ok,
        L.T("Vert : moins de 80 %. Orange : 80 % ou plus, Windows commence à se servir du disque. Rouge : 90 % ou plus."),
        L.T("Ferme les apps et les onglets dont tu ne te sers pas, surtout les plus gourmands en mémoire."), Page.Performance);

    /// `average` : moyenne du processeur sur la dernière minute, en %.
    public static HealthCheck Cpu(double average) => new("cpu", HealthCategory.Performance, L.T("Processeur"),
        L.F("{0} % en moyenne sur la dernière minute", (int)Math.Round(average)),
        average > 90 ? HealthLevel.Problem : average > 70 ? HealthLevel.Warning : HealthLevel.Ok,
        L.T("Vert : 70 % ou moins. Orange : plus de 70 %. Rouge : plus de 90 %."),
        L.T("Regarde quelle app occupe le processeur et quitte-la si tu n’en as pas besoin."), Page.Performance);

    public static HealthCheck Startup(int count) => new("startup", HealthCategory.Startup, L.T("Programmes au démarrage"),
        L.P(count, "{0} élément", "{0} éléments"), count > 10 ? HealthLevel.Warning : HealthLevel.Ok,
        L.T("Vert : 10 ou moins. Orange : plus de 10. Chaque programme lancé à l’ouverture de session la ralentit un peu."),
        L.T("Désactive ceux dont tu ne te sers pas : ils restent installés."), Page.Startup);

    /// `names` : éléments de démarrage qui lancent un programme disparu.
    public static HealthCheck BrokenStartup(List<string> names) => new("brokenStartup", HealthCategory.Startup, L.T("Éléments de démarrage cassés"),
        names.Count == 0 ? L.T("Aucun") : string.Join(", ", names), names.Count == 0 ? HealthLevel.Ok : HealthLevel.Warning,
        L.T("Orange si un élément lance un programme qui n’existe plus (reste d’une app désinstallée)."),
        L.T("Retire-les depuis Démarrage : ils ne servent plus à rien."), Page.Startup);

    public static HealthCheck Protections(List<string> off, int unknown)
    {
        var level = off.Count > 0 ? HealthLevel.Warning : unknown > 0 ? HealthLevel.Unknown : HealthLevel.Ok;
        var value = off.Count > 0 ? L.F("Désactivé : {0}", string.Join(", ", off)) : unknown > 0 ? L.P(unknown, "{0} protection non vérifiée", "{0} protections non vérifiées") : L.T("Toutes actives");
        return new("protections", HealthCategory.Security, L.T("Protections du système"), value, level,
            L.T("Vert : toutes actives. Orange : au moins une désactivée."),
            L.T("Réactive-la depuis la page Sécurité, sauf si tu l’as coupée exprès."), Page.Security);
    }

    /// `titles` : null si la recherche a échoué (pas d’Internet…).
    public static HealthCheck Updates(List<string>? titles) => new("updates", HealthCategory.System, L.T("Mises à jour de Windows"),
        titles is null ? L.T("Recherche impossible (pas d’Internet ?)") : titles.Count == 0 ? L.T("Système à jour") : string.Join(", ", titles),
        titles is null ? HealthLevel.Unknown : titles.Count == 0 ? HealthLevel.Ok : HealthLevel.Warning,
        L.T("Vert : aucune en attente. Orange : au moins une. Elles corrigent souvent des failles de sécurité."),
        L.T("Installe-les depuis Paramètres → Windows Update."));

    /// État le plus grave des disques : "Healthy", "Warning", "Unhealthy", ou null.
    public static HealthCheck DiskHealth(string? status)
    {
        var level = status switch { "Healthy" => HealthLevel.Ok, "Warning" => HealthLevel.Warning, "Unhealthy" => HealthLevel.Problem, _ => HealthLevel.Unknown };
        var value = level switch
        {
            HealthLevel.Ok => L.T("Aucun défaut signalé"),
            HealthLevel.Warning => L.T("Le disque signale des signes d’usure"),
            HealthLevel.Problem => L.T("Le disque signale une panne prochaine"),
            _ => L.T("Non communiqué par le disque"),
        };
        return new("diskHealth", HealthCategory.System, L.T("Santé du disque"), value, level,
            L.T("État donné par le disque lui-même. Orange s’il s’use, rouge s’il annonce une panne."),
            L.T("Sauvegarde tes fichiers tout de suite (OneDrive ou disque externe), puis fais vérifier le PC."));
    }

    /// Plantages des 7 derniers jours : apps (une entrée par plantage) et arrêts brutaux de Windows.
    public static HealthCheck Crashes(List<string> apps, int shutdowns)
    {
        var level = shutdowns > 0 || apps.Count >= 10 ? HealthLevel.Problem : apps.Count >= 3 ? HealthLevel.Warning : HealthLevel.Ok;
        var parts = new List<string> { L.P(apps.Count, "{0} plantage d’app", "{0} plantages d’apps") };
        if (shutdowns > 0) parts.Add(L.P(shutdowns, "{0} arrêt brutal du PC", "{0} arrêts brutaux du PC"));
        if (apps.GroupBy(a => a, StringComparer.OrdinalIgnoreCase).OrderByDescending(g => g.Count()).FirstOrDefault() is { } top && top.Count() > 1)
            parts.Add(L.F("surtout {0} ({1})", top.Key, top.Count()));
        return new("crashes", HealthCategory.System, L.T("Plantages (7 derniers jours)"), string.Join(" · ", parts), level,
            L.T("Vert : moins de 3 plantages. Orange : 3 ou plus. Rouge : 10 ou plus, ou un arrêt brutal du PC."),
            L.T("Mets à jour l’app qui plante le plus, ou réinstalle-la. Des arrêts brutaux répétés viennent souvent d’un pilote, de l’alimentation ou de la surchauffe."));
    }

    /// Appareils en erreur dans le Gestionnaire de périphériques (hors appareils désactivés exprès) ; null si illisible.
    public static HealthCheck Drivers(List<string>? failing) => new("drivers", HealthCategory.System, L.T("Pilotes"),
        failing is null ? L.T("Non vérifié") : failing.Count == 0 ? L.T("Aucun appareil en erreur") : string.Join(", ", failing),
        failing is null ? HealthLevel.Unknown : failing.Count == 0 ? HealthLevel.Ok : HealthLevel.Warning,
        L.T("Vert : aucun appareil en erreur. Orange : au moins un."),
        L.T("Cherche une mise à jour dans Windows Update (options avancées → mises à jour facultatives) ou sur le site du fabricant du PC. Évite les logiciels « de mise à jour de pilotes »."));

    public static HealthCheck BootTime(int seconds) => new("boot", HealthCategory.Startup, L.T("Durée du dernier démarrage"), L.F("{0} s", seconds),
        seconds > 120 ? HealthLevel.Problem : seconds > 60 ? HealthLevel.Warning : HealthLevel.Ok,
        L.T("Mesurée par Windows. Vert : 60 s ou moins. Orange : plus de 60 s. Rouge : plus de 2 minutes."),
        L.T("Désactive les programmes inutiles au démarrage."), Page.Startup);

    public static HealthCheck Uptime(int days) => new("uptime", HealthCategory.System, L.T("Dernier redémarrage"), L.P(days, "Il y a {0} jour", "Il y a {0} jours"),
        days >= 14 ? HealthLevel.Warning : HealthLevel.Ok,
        L.T("Vert : moins de 14 jours. Orange : 14 jours ou plus. Avec le démarrage rapide, « Arrêter » ne remet pas Windows à zéro : seul « Redémarrer » le fait."),
        L.T("Choisis « Redémarrer » quand ça t’arrange : les mises à jour en attente s’installent et la mémoire repart propre."));

    public static HealthCheck Connection(string? link, string? gateway, bool vpn)
    {
        var value = link is null ? L.T("Aucune connexion") : L.F("{0}, routeur {1}", link, gateway ?? "?");
        if (vpn) value += L.T(" · VPN actif");
        return new("connection", HealthCategory.Network, L.T("Connexion"), value, link is null || gateway is null ? HealthLevel.Problem : HealthLevel.Ok,
            L.T("Rouge s’il n’y a ni réseau ni routeur."), L.T("Vérifie le Wi-Fi ou le câble, puis redémarre la box."));
    }

    public static HealthCheck Latency(string id, string title, PingResult ping)
    {
        var level = ping.Ms is not { } ms || ping.Loss >= 20 ? HealthLevel.Problem : ms > 50 || ping.Loss > 0 ? HealthLevel.Warning : HealthLevel.Ok;
        var value = ping.Ms is { } m ? L.F("{0} ms, {1} % de paquets perdus", (int)Math.Round(m), (int)Math.Round(ping.Loss)) : L.T("Pas de réponse");
        return new(id, HealthCategory.Network, title, value, level,
            L.T("Vert : 50 ms ou moins, sans perte. Orange : plus de 50 ms ou quelques pertes. Rouge : pas de réponse ou 20 % de pertes."),
            id == "router" ? L.T("Le Wi-Fi est lent ou instable : rapproche-toi de la box ou branche un câble.")
                           : L.T("Le routeur répond bien mais pas Internet : le souci vient sans doute de la box ou du fournisseur d’accès."));
    }

    public static HealthCheck Dns(double? ms, List<string> servers)
    {
        var level = ms is not { } t || t > 500 ? HealthLevel.Problem : t > 100 ? HealthLevel.Warning : HealthLevel.Ok;
        var value = (ms is { } v ? L.F("Réponse en {0} ms", (int)Math.Round(v)) : L.T("Échec de la résolution des noms")) + (servers.Count > 0 ? " · " + string.Join(", ", servers.Take(2)) : "");
        return new("dns", HealthCategory.Network, L.T("Résolution des noms (DNS)"), value, level,
            L.T("Vert : 100 ms ou moins. Orange : plus de 100 ms. Rouge : plus de 500 ms ou échec."),
            L.T("Redémarre la box ; si ça persiste, essaie un autre serveur DNS dans les paramètres réseau."));
    }

    public static HealthCheck Proxy(bool enabled) => new("proxy", HealthCategory.Network, L.T("Proxy"),
        enabled ? L.T("Configuré") : L.T("Aucun"), enabled ? HealthLevel.Warning : HealthLevel.Ok,
        L.T("Orange si un proxy est configuré : utile en entreprise, suspect sinon."),
        L.T("Si tu ne l’as pas mis toi-même, retire-le dans Paramètres → Réseau et Internet → Proxy."));

    public static List<HealthCheck> System(SystemHealth system)
    {
        List<HealthCheck> checks = [Updates(system.Updates), DiskHealth(system.DiskStatus), Crashes(system.CrashedApps, system.Shutdowns), Drivers(system.FailingDevices)];
        if (system.UptimeDays is { } days) checks.Add(Uptime(days));
        if (system.BootSeconds is { } seconds) checks.Add(BootTime(seconds));
        return checks;
    }

    public static List<HealthCheck> Network(NetworkHealth network)
    {
        List<HealthCheck> checks = [Connection(network.Link, network.Gateway, network.Vpn)];
        if (network.Router is { } router) checks.Add(Latency("router", L.T("Temps de réponse du routeur"), router));
        checks.Add(Latency("internet", L.T("Temps de réponse d’Internet"), network.Internet));
        checks.Add(Dns(network.DnsMs, network.DnsServers));
        checks.Add(Proxy(network.Proxy));
        return checks;
    }

    /// Pire contrôle connu ; inconnu s’il n’y a rien de connu.
    public static HealthLevel Overall(IEnumerable<HealthCheck> checks) =>
        checks.Select(c => c.Level).Where(l => l != HealthLevel.Unknown).DefaultIfEmpty(HealthLevel.Unknown).Max();

    /// Recommandations : contrôles orange ou rouge, les plus graves d’abord.
    public static List<HealthCheck> Recommendations(IEnumerable<HealthCheck> checks) =>
        [.. checks.Where(c => c.Level >= HealthLevel.Warning).OrderByDescending(c => c.Level)];
}

/// Mesures du système pour Optimisation. Lecture seule ; sur Mac (aperçu), des exemples.
public static class HealthProbe
{
    const string SystemScript = """
        $r = @{}
        $since = (Get-Date).AddDays(-7)
        try { $s = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher(); $r.updates = @($s.Search("IsInstalled=0 and IsHidden=0 and Type='Software'").Updates | ForEach-Object { $_.Title }) } catch { }
        try { $r.disks = @(Get-PhysicalDisk -ErrorAction Stop | ForEach-Object { [string]$_.HealthStatus }) } catch { }
        try { $r.crashes = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000; StartTime = $since } -ErrorAction Stop | ForEach-Object { [string]$_.Properties[0].Value }) } catch { }
        try { $r.shutdowns = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $since } -ErrorAction Stop).Count } catch { }
        try { $r.devices = @(Get-CimInstance Win32_PnPEntity -ErrorAction Stop | Where-Object { $_.ConfigManagerErrorCode -notin 0, 22 } | ForEach-Object { [string]$_.Name }) } catch { }
        try { $e = Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 100 } -MaxEvents 1 -ErrorAction Stop; $r.boot = [int](([xml]$e.ToXml()).Event.EventData.Data | Where-Object Name -eq 'BootTime').'#text' } catch { }
        try { $r.uptime = [int]((Get-Date) - (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime).TotalDays } catch { }
        $r | ConvertTo-Json -Depth 3 -Compress
        """;

    public static SystemHealth System(WinEnv env)
    {
        if (env.IsFake || !OperatingSystem.IsWindows()) return Preview.SystemHealth();
        // La recherche de Windows Update peut prendre une à deux minutes.
        var output = Shell.PowerShell(SystemScript, TimeSpan.FromMinutes(3))?.Output.Trim();
        return ParseSystem(string.IsNullOrEmpty(output) ? "{}" : output);
    }

    /// Lit la réponse JSON du script (un tableau d’un seul élément peut arriver comme une simple valeur).
    public static SystemHealth ParseSystem(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            List<string>? Strings(string name) => !root.TryGetProperty(name, out var value) ? null
                : value.ValueKind == JsonValueKind.Array ? [.. value.EnumerateArray().Select(v => v.ToString())]
                : value.ValueKind == JsonValueKind.Null ? [] : [value.ToString()];
            int? Number(string name) => root.TryGetProperty(name, out var v) && v.TryGetInt32(out var n) ? n : null;
            var disks = Strings("disks");
            var worst = disks is null or [] ? null : disks.Contains("Unhealthy") ? "Unhealthy" : disks.Contains("Warning") ? "Warning" : disks.All(d => d == "Healthy") ? "Healthy" : null;
            return new SystemHealth(Strings("updates"), worst, Strings("crashes") ?? [], Number("shutdowns") ?? 0, Strings("devices"), Number("boot") / 1000, Number("uptime"));
        }
        catch (JsonException) { return new SystemHealth(null, null, [], 0, null, null, null); }
    }

    public static async Task<NetworkHealth> Network(WinEnv env)
    {
        if (env.IsFake || !OperatingSystem.IsWindows()) return Preview.NetworkHealth();
        var active = NetworkInterface.GetAllNetworkInterfaces()
            .Where(n => n.OperationalStatus == OperationalStatus.Up && n.NetworkInterfaceType != NetworkInterfaceType.Loopback)
            .Select(n => (Interface: n, Properties: n.GetIPProperties()))
            .FirstOrDefault(n => n.Properties.GatewayAddresses.Any(g => !g.Address.Equals(IPAddress.Any) && !g.Address.Equals(IPAddress.IPv6Any)));
        var gateway = active.Properties?.GatewayAddresses.Select(g => g.Address).FirstOrDefault(a => a.AddressFamily == AddressFamily.InterNetwork)
                      ?? active.Properties?.GatewayAddresses.FirstOrDefault()?.Address;
        var vpn = active.Interface is { } i && IsVpn(i.NetworkInterfaceType, i.Description);
        var link = active.Interface is not { } n ? null : vpn ? "VPN" : n.NetworkInterfaceType == NetworkInterfaceType.Wireless80211 ? "Wi-Fi" : n.NetworkInterfaceType == NetworkInterfaceType.Ethernet ? "Ethernet" : n.Name;
        var servers = active.Properties?.DnsAddresses.Select(a => a.ToString()).Distinct().ToList() ?? [];
        var router = gateway is null ? null : Ping(gateway.ToString());
        var internet = Ping("1.1.1.1");
        var dns = ResolveTime("www.microsoft.com");
        return new NetworkHealth(link, gateway?.ToString(), vpn, router is null ? null : await router, await internet, await dns, servers, ProxyEnabled());
    }

    public static bool IsVpn(NetworkInterfaceType type, string description) =>
        type is NetworkInterfaceType.Ppp or NetworkInterfaceType.Tunnel || description.Contains("VPN", StringComparison.OrdinalIgnoreCase);

    /// Temps de réponse moyen et pertes de 4 pings.
    static async Task<PingResult> Ping(string host)
    {
        using var ping = new Ping();
        var times = new List<long>();
        for (var i = 0; i < 4; i++)
        {
            try { if (await ping.SendPingAsync(host, 2000) is { Status: IPStatus.Success } reply) times.Add(reply.RoundtripTime); }
            catch (PingException) { }
        }
        return new PingResult(times.Count > 0 ? times.Average() : null, (4 - times.Count) * 25);
    }

    /// Durée (ms) de la résolution d’un nom ; null en cas d’échec ou au-delà de 5 s.
    static async Task<double?> ResolveTime(string host)
    {
        var watch = Stopwatch.StartNew();
        try
        {
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
            await global::System.Net.Dns.GetHostAddressesAsync(host, timeout.Token);
            return watch.Elapsed.TotalMilliseconds;
        }
        catch (Exception e) when (e is SocketException or OperationCanceledException) { return null; }
    }

    [SupportedOSPlatform("windows")]
    static bool ProxyEnabled()
    {
        using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Internet Settings");
        return key?.GetValue("ProxyEnable") is int and not 0 || key?.GetValue("AutoConfigURL") is string { Length: > 0 };
    }
}
