import Darwin
import Foundation

/// Couleur d’un contrôle. L’état général d’Optimisation est celui du pire contrôle connu :
/// pas de note inventée, chaque couleur vient d’une règle affichée à côté.
enum HealthLevel: Int, Comparable, Sendable {
    case unknown, ok, warning, problem

    static func < (a: HealthLevel, b: HealthLevel) -> Bool { a.rawValue < b.rawValue }
}

enum HealthCategory: String, CaseIterable, Sendable {
    case performance, storage, startup, system, security, network

    var title: String {
        switch self {
        case .performance: String(localized: "Performances")
        case .storage: String(localized: "Stockage")
        case .startup: String(localized: "Démarrage")
        case .system: String(localized: "Système")
        case .security: String(localized: "Sécurité")
        case .network: String(localized: "Réseau")
        }
    }

    var icon: String {
        switch self {
        case .performance: "gauge.with.dots.needle.67percent"
        case .storage: "internaldrive"
        case .startup: "power"
        case .system: "gearshape"
        case .security: "checkmark.shield"
        case .network: "network"
        }
    }
}

struct HealthCheck: Identifiable, Sendable {
    let id: String
    let category: HealthCategory
    let title: String
    let value: String
    let level: HealthLevel
    /// Comment la couleur est choisie, affiché tel quel.
    let rule: String
    /// Ce qu’on conseille quand le contrôle n’est pas vert.
    var advice: String?
    /// Rubrique d’Épure où agir, s’il y en a une.
    var page: Page?
}

/// Règles des contrôles : des fonctions pures, testées par scripts/test-health.swift.
/// Les mêmes seuils servent à la version Windows (windows/Epure/Core/Health.cs).
enum HealthRules {
    static func disk(free: Int64, total: Int64) -> HealthCheck {
        let fraction = total > 0 ? Double(free) / Double(total) : 0
        let level: HealthLevel = total <= 0 ? .unknown : fraction < 0.05 ? .problem : fraction < 0.15 ? .warning : .ok
        return HealthCheck(id: "disk", category: .storage, title: String(localized: "Espace libre"),
                           value: String(localized: "\(formatBytes(free)) libres (\(Int((fraction * 100).rounded())) %)"), level: level,
                           rule: String(localized: "Vert : 15 % libre ou plus. Orange : moins de 15 %. Rouge : moins de 5 %."),
                           advice: String(localized: "Fais de la place : commence par l’analyse de l’accueil, puis les gros fichiers."), page: .home)
    }

    static func memory(_ pressure: MemoryPressure) -> HealthCheck {
        let level: HealthLevel = switch pressure { case .normal: .ok; case .warning: .warning; case .critical: .problem }
        return HealthCheck(id: "memory", category: .performance, title: String(localized: "Pression mémoire"), value: pressure.text, level: level,
                           rule: String(localized: "La couleur de macOS lui-même (comme dans le Moniteur d’activité) : normale, sous tension ou critique."),
                           advice: String(localized: "Quitte les apps ouvertes dont tu ne te sers pas, surtout les plus gourmandes en mémoire."), page: .performance)
    }

    /// `average` : moyenne du processeur sur la dernière minute, en %.
    static func cpu(average: Double) -> HealthCheck {
        let level: HealthLevel = average > 90 ? .problem : average > 70 ? .warning : .ok
        return HealthCheck(id: "cpu", category: .performance, title: String(localized: "Processeur"),
                           value: String(localized: "\(Int(average.rounded())) % en moyenne sur la dernière minute"), level: level,
                           rule: String(localized: "Vert : 70 % ou moins. Orange : plus de 70 %. Rouge : plus de 90 %."),
                           advice: String(localized: "Regarde quelle app occupe le processeur et quitte-la si tu n’en as pas besoin."), page: .performance)
    }

    static func startup(count: Int) -> HealthCheck {
        HealthCheck(id: "startup", category: .startup, title: String(localized: "Programmes au démarrage"),
                    value: String(localized: "\(count) éléments"), level: count > 10 ? .warning : .ok,
                    rule: String(localized: "Vert : 10 ou moins. Orange : plus de 10. Chaque programme lancé à l’ouverture de session la ralentit un peu."),
                    advice: String(localized: "Retire ceux dont tu ne te sers pas : ils restent installés."), page: .startup)
    }

    /// `names` : éléments de démarrage qui lancent un programme disparu.
    static func brokenStartup(_ names: [String]) -> HealthCheck {
        HealthCheck(id: "brokenStartup", category: .startup, title: String(localized: "Éléments de démarrage cassés"),
                    value: names.isEmpty ? String(localized: "Aucun") : names.joined(separator: ", "), level: names.isEmpty ? .ok : .warning,
                    rule: String(localized: "Orange si un élément lance un programme qui n’existe plus (reste d’une app désinstallée)."),
                    advice: String(localized: "Retire-les depuis Démarrage : ils ne servent plus à rien."), page: .startup)
    }

    static func protections(off: [String], unknown: Int) -> HealthCheck {
        let level: HealthLevel = !off.isEmpty ? .warning : unknown > 0 ? .unknown : .ok
        let value = off.isEmpty ? (unknown > 0 ? String(localized: "\(unknown) protections non vérifiées") : String(localized: "Toutes actives"))
                                : String(localized: "Désactivé : \(off.joined(separator: ", "))")
        return HealthCheck(id: "protections", category: .security, title: String(localized: "Protections du système"), value: value, level: level,
                           rule: String(localized: "Vert : toutes actives. Orange : au moins une désactivée."),
                           advice: String(localized: "Réactive-la depuis la page Sécurité, sauf si tu l’as coupée exprès."), page: .security)
    }

    /// `titles` : nil si la recherche a échoué (pas d’Internet…).
    static func updates(_ titles: [String]?) -> HealthCheck {
        let level: HealthLevel = titles.map { $0.isEmpty ? .ok : .warning } ?? .unknown
        let value = titles.map { $0.isEmpty ? String(localized: "Système à jour") : $0.joined(separator: ", ") } ?? String(localized: "Recherche impossible (pas d’Internet ?)")
        return HealthCheck(id: "updates", category: .system, title: String(localized: "Mises à jour du système"), value: value, level: level,
                           rule: String(localized: "Vert : aucune en attente. Orange : au moins une. Elles corrigent souvent des failles de sécurité."),
                           advice: String(localized: "Installe-les depuis Réglages Système → Général → Mise à jour de logiciels."))
    }

    /// État SMART du disque interne : "Verified", "Failing", ou autre chose (inconnu).
    static func diskHealth(_ status: String?) -> HealthCheck {
        let level: HealthLevel = switch status { case "Verified": .ok; case "Failing": .problem; default: .unknown }
        let value = switch level {
        case .ok: String(localized: "Aucun défaut signalé")
        case .problem: String(localized: "Le disque signale une panne prochaine")
        default: String(localized: "Non communiqué par le disque")
        }
        return HealthCheck(id: "diskHealth", category: .system, title: String(localized: "Santé du disque"), value: value, level: level,
                           rule: String(localized: "État SMART donné par le disque lui-même. Rouge s’il annonce une panne."),
                           advice: String(localized: "Sauvegarde tes fichiers tout de suite (Time Machine), puis fais vérifier le Mac."))
    }

    /// Plantages des 7 derniers jours : apps (une entrée par plantage) et arrêts brutaux du système.
    static func crashes(apps: [String], panics: Int) -> HealthCheck {
        let level: HealthLevel = panics > 0 || apps.count >= 10 ? .problem : apps.count >= 3 ? .warning : .ok
        var parts = [String(localized: "\(apps.count) plantages d’apps")]
        if panics > 0 { parts.append(String(localized: "\(panics) arrêts brutaux du Mac")) }
        let frequent = Dictionary(apps.map { ($0, 1) }, uniquingKeysWith: +).sorted { $0.value > $1.value }.first
        if let frequent, frequent.value > 1 { parts.append(String(localized: "surtout \(frequent.key) (\(frequent.value))")) }
        return HealthCheck(id: "crashes", category: .system, title: String(localized: "Plantages (7 derniers jours)"), value: parts.joined(separator: " · "), level: level,
                           rule: String(localized: "Vert : moins de 3 plantages. Orange : 3 ou plus. Rouge : 10 ou plus, ou un arrêt brutal du Mac."),
                           advice: String(localized: "Mets à jour l’app qui plante le plus, ou réinstalle-la. Des arrêts brutaux répétés viennent souvent d’un accessoire ou d’un pilote tiers."))
    }

    static func uptime(days: Int) -> HealthCheck {
        HealthCheck(id: "uptime", category: .system, title: String(localized: "Dernier redémarrage"),
                    value: String(localized: "Il y a \(days) jours"), level: days >= 14 ? .warning : .ok,
                    rule: String(localized: "Vert : moins de 14 jours. Orange : 14 jours ou plus. Redémarrer installe les mises à jour en attente et repart d’une mémoire propre."),
                    advice: String(localized: "Redémarre quand ça t’arrange."))
    }

    /// `link` : « Wi-Fi », « Ethernet »… ; nil sans connexion.
    static func connection(link: String?, gateway: String?, vpn: Bool) -> HealthCheck {
        let level: HealthLevel = link == nil || gateway == nil ? .problem : .ok
        var value = link.map { String(localized: "\($0), routeur \(gateway ?? "?")") } ?? String(localized: "Aucune connexion")
        if vpn { value += String(localized: " · VPN actif") }
        return HealthCheck(id: "connection", category: .network, title: String(localized: "Connexion"), value: value, level: level,
                           rule: String(localized: "Rouge s’il n’y a ni réseau ni routeur."),
                           advice: String(localized: "Vérifie le Wi-Fi ou le câble, puis redémarre la box."))
    }

    /// `ms` : temps de réponse moyen ; nil si aucune réponse.
    static func latency(id: String, title: String, ms: Double?, loss: Double) -> HealthCheck {
        let level: HealthLevel = if let ms { loss >= 20 ? .problem : ms > 50 || loss > 0 ? .warning : .ok } else { .problem }
        let value = ms.map { String(localized: "\(Int($0.rounded())) ms, \(Int(loss.rounded())) % de paquets perdus") } ?? String(localized: "Pas de réponse")
        return HealthCheck(id: id, category: .network, title: title, value: value, level: level,
                           rule: String(localized: "Vert : 50 ms ou moins, sans perte. Orange : plus de 50 ms ou quelques pertes. Rouge : pas de réponse ou 20 % de pertes."),
                           advice: id == "router"
                               ? String(localized: "Le Wi-Fi est lent ou instable : rapproche-toi de la box ou branche un câble.")
                               : String(localized: "Le routeur répond bien mais pas Internet : le souci vient sans doute de la box ou du fournisseur d’accès."))
    }

    static func dns(ms: Double?, servers: [String]) -> HealthCheck {
        let level: HealthLevel = if let ms { ms > 500 ? .problem : ms > 100 ? .warning : .ok } else { .problem }
        let list = servers.isEmpty ? "" : " · " + servers.prefix(2).joined(separator: ", ")
        let value = (ms.map { String(localized: "Réponse en \(Int($0.rounded())) ms") } ?? String(localized: "Échec de la résolution des noms")) + list
        return HealthCheck(id: "dns", category: .network, title: String(localized: "Résolution des noms (DNS)"), value: value, level: level,
                           rule: String(localized: "Vert : 100 ms ou moins. Orange : plus de 100 ms. Rouge : plus de 500 ms ou échec."),
                           advice: String(localized: "Redémarre la box ; si ça persiste, essaie un autre serveur DNS dans les réglages réseau."))
    }

    static func proxy(_ enabled: Bool) -> HealthCheck {
        HealthCheck(id: "proxy", category: .network, title: String(localized: "Proxy"),
                    value: enabled ? String(localized: "Configuré") : String(localized: "Aucun"), level: enabled ? .warning : .ok,
                    rule: String(localized: "Orange si un proxy est configuré : utile en entreprise, suspect sinon."),
                    advice: String(localized: "Si tu ne l’as pas mis toi-même, retire-le dans les réglages réseau."))
    }

    /// Pire contrôle connu ; inconnu s’il n’y a rien de connu.
    static func overall(_ checks: [HealthCheck]) -> HealthLevel {
        checks.map(\.level).filter { $0 != .unknown }.max() ?? .unknown
    }

    /// Recommandations : contrôles orange ou rouge, les plus graves d’abord.
    static func recommendations(_ checks: [HealthCheck]) -> [HealthCheck] {
        checks.filter { $0.level >= .warning }.sorted { $0.level > $1.level }
    }
}

/// Entretien à la demande : chaque action part de son bouton, jamais toute seule.
enum MaintenanceAction: String, CaseIterable, Identifiable, Sendable {
    case quickLook, dns, dsStore

    var id: Self { self }

    var title: String {
        switch self {
        case .quickLook: String(localized: "Vider le cache des aperçus")
        case .dns: String(localized: "Vider le cache DNS")
        case .dsStore: String(localized: "Pas de .DS_Store sur les disques réseau et USB")
        }
    }

    var detail: String {
        switch self {
        case .quickLook: String(localized: "Utile si Coup d’œil ou le Finder montre des vignettes fausses ou vides. Elles se recréent au fil des aperçus.")
        case .dns: String(localized: "Utile si un site a changé d’adresse ou ne s’ouvre plus. macOS demande ton mot de passe.")
        case .dsStore: String(localized: "Le Finder arrête de laisser ses fichiers .DS_Store sur les clés, disques externes et partages. Prend effet à la prochaine ouverture de session ; « Rétablir » remet le réglage d’origine.")
        }
    }

    var icon: String {
        switch self {
        case .quickLook: "eye"
        case .dns: "network"
        case .dsStore: "externaldrive"
        }
    }
}

enum Maintenance {
    private static var finder: CFString { "com.apple.desktopservices" as CFString }
    private static let dsStoreKeys = ["DSDontWriteNetworkStores", "DSDontWriteUSBStores"]

    /// Vrai si le Finder n’écrit plus de .DS_Store sur les disques réseau et USB.
    static func dsStoreBlocked() -> Bool {
        dsStoreKeys.allSatisfy { CFPreferencesCopyAppValue($0 as CFString, finder) as? Bool == true }
    }

    /// Lance l’action ; `false` si elle a échoué ou si le mot de passe a été refusé.
    static func apply(_ action: MaintenanceAction) -> Bool {
        switch action {
        case .quickLook:
            return (try? runTool("/usr/bin/qlmanage", ["-r", "cache"]))?.status == 0
        case .dns:
            let script = "do shell script \"/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder\" with administrator privileges"
            return (try? runTool("/usr/bin/osascript", ["-e", script]))?.status == 0
        case .dsStore:
            // Réversible : bloqué → on retire nos clés, ce qui rend le réglage d’origine.
            let value: CFPropertyList? = dsStoreBlocked() ? nil : kCFBooleanTrue
            for key in dsStoreKeys { CFPreferencesSetAppValue(key as CFString, value, finder) }
            return CFPreferencesAppSynchronize(finder)
        }
    }
}

/// Mesures du système pour Optimisation. Lecture seule ; à appeler hors du fil principal.
enum HealthProbe {
    /// Titres des mises à jour de macOS en attente ; nil si la recherche échoue.
    static func pendingUpdates() -> [String]? {
        guard let result = try? runTool("/usr/sbin/softwareupdate", ["--list"]), result.status == 0 else { return nil }
        return parseUpdates(result.output + result.errors)
    }

    static func parseUpdates(_ text: String) -> [String]? {
        if text.contains("No new software available") { return [] }
        let titles = text.components(separatedBy: "\n").compactMap { line -> String? in
            guard let range = line.range(of: "Title: ") else { return nil }
            return String(line[range.upperBound...].prefix { $0 != "," })
        }
        return titles.isEmpty ? nil : titles
    }

    static func smartStatus() -> String? {
        guard let result = try? runTool("/usr/sbin/diskutil", ["info", "/"]) else { return nil }
        return value(of: "SMART Status:", in: result.output)
    }

    /// Plantages des `days` derniers jours, d’après les rapports de diagnostic de macOS.
    static func recentCrashes(days: Int = 7, folders: [URL] = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports"),
        URL(fileURLWithPath: "/Library/Logs/DiagnosticReports"),
    ]) -> (apps: [String], panics: Int) {
        let since = Date().addingTimeInterval(-Double(days) * 86_400)
        var apps: [String] = [], panics = 0
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files {
                guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date >= since else { continue }
                if file.pathExtension == "panic" { panics += 1; continue }
                guard file.pathExtension == "ips", let handle = try? FileHandle(forReadingFrom: file) else { continue }
                let head = String(decoding: (try? handle.read(upToCount: 2_048)) ?? Data(), as: UTF8.self)
                try? handle.close()
                switch crashKind(head) {
                case .app(let name): apps.append(name)
                case .panic: panics += 1
                case nil: break
                }
            }
        }
        return (apps, panics)
    }

    enum CrashKind: Equatable { case app(String), panic }

    /// La première ligne d’un rapport .ips est un en-tête JSON : bug_type 309 = plantage d’app, 210 = arrêt brutal du système.
    static func crashKind(_ text: String) -> CrashKind? {
        guard let line = text.split(separator: "\n").first,
              let header = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
        switch header["bug_type"] as? String {
        case "309": return .app((header["app_name"] as? String) ?? (header["name"] as? String) ?? "?")
        case "210": return .panic
        default: return nil
        }
    }

    /// Élément de démarrage qui lance un programme disparu : app d’ouverture supprimée, ou .plist dont le programme n’existe plus.
    static func isBroken(_ item: ScanItem, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        switch item.startup {
        case .loginItem: !exists(item.url.path)
        case .userAgent, .allUsers: AppFootprint.launchProgram(item.url).map { !exists($0) } ?? false
        default: false
        }
    }

    static func uptimeDays() -> Int {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else { return 0 }
        return Int(Date().timeIntervalSince1970 - Double(boot.tv_sec)) / 86_400
    }

    struct Route: Sendable { let gateway: String?; let interface: String? }

    static func defaultRoute() -> Route {
        guard let result = try? runTool("/sbin/route", ["-n", "get", "default"]) else { return Route(gateway: nil, interface: nil) }
        return Route(gateway: value(of: "gateway:", in: result.output), interface: value(of: "interface:", in: result.output))
    }

    /// Nom lisible d’une interface (en0 → « Wi-Fi »), d’après la liste des ports réseau du Mac.
    static func linkName(_ interface: String) -> String {
        if isVPN(interface) { return "VPN" }
        guard let result = try? runTool("/usr/sbin/networksetup", ["-listallhardwareports"]) else { return interface }
        let lines = result.output.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() where line == "Device: \(interface)" && index > 0 {
            if let port = value(of: "Hardware Port:", in: lines[index - 1]) { return port }
        }
        return interface
    }

    static func isVPN(_ interface: String) -> Bool { ["utun", "ipsec", "ppp"].contains { interface.hasPrefix($0) } }

    static func dnsServers() -> [String] {
        guard let result = try? runTool("/usr/sbin/scutil", ["--dns"]) else { return [] }
        var seen: [String] = []
        for line in result.output.components(separatedBy: "\n") where line.contains("nameserver[") {
            if let server = line.components(separatedBy: " : ").last?.trimmingCharacters(in: .whitespaces), !seen.contains(server) { seen.append(server) }
        }
        return seen
    }

    static func proxyEnabled() -> Bool {
        guard let result = try? runTool("/usr/sbin/scutil", ["--proxy"]) else { return false }
        return ["HTTPEnable : 1", "HTTPSEnable : 1", "SOCKSEnable : 1", "ProxyAutoConfigEnable : 1"].contains { result.output.contains($0) }
    }

    /// Temps de réponse moyen (ms) et pertes (%) de 4 pings ; ms nil si aucune réponse.
    static func ping(_ host: String) -> (ms: Double?, loss: Double) {
        guard let result = try? runTool("/sbin/ping", ["-c", "4", "-q", "-t", "6", host]) else { return (nil, 100) }
        return parsePing(result.output)
    }

    static func parsePing(_ text: String) -> (ms: Double?, loss: Double) {
        let loss = text.components(separatedBy: "\n").first { $0.contains("packet loss") }
            .flatMap { $0.components(separatedBy: ", ").first { $0.contains("packet loss") } }
            .flatMap { Double($0.prefix { $0 != "%" }) } ?? 100
        let average = text.components(separatedBy: "\n").first { $0.contains("min/avg/max") }
            .flatMap { $0.components(separatedBy: " = ").last?.components(separatedBy: "/").dropFirst().first }
            .flatMap(Double.init)
        return (loss >= 100 ? nil : average, loss)
    }

    /// Durée (ms) de la résolution d’un nom ; nil en cas d’échec.
    static func resolveTime(_ host: String) -> Double? {
        let start = Date()
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, nil, &result) == 0 else { return nil }
        freeaddrinfo(result)
        return Date().timeIntervalSince(start) * 1_000
    }

    /// Valeur après « clé » sur la première ligne qui la contient.
    private static func value(of key: String, in text: String) -> String? {
        guard let line = text.components(separatedBy: "\n").first(where: { $0.contains(key) }),
              let range = line.range(of: key) else { return nil }
        let value = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }
}
