import AppKit
import CoreServices
import CryptoKit
import Security
import Foundation

/// Fichier lié à une app (préférences, caches, données), décochable individuellement.
struct RelatedFile: Identifiable, Sendable {
    var id: String { url.path }
    let url: URL
    let size: Int64
}

struct ScanItem: Identifiable, Sendable {
    let id: String
    let url: URL
    let name: String
    let detail: String
    let size: Int64
    let kind: Page
    /// Date utile au tri : dernière ouverture pour une app, mise à la corbeille, sinon dernière modification.
    var date: Date? = nil
    /// Coché d’office : suppression sans risque.
    var recommended = false
    /// Fichiers liés déplacés avec l’élément principal, sauf ceux décochés.
    var related: [RelatedFile] = []
    /// Rubrique Démarrage : d’où vient l’élément, donc comment le retirer.
    var startup: StartupSource? = nil
}

enum StartupSource: Equatable, Sendable {
    /// ~/Library/LaunchAgents : arrêté puis mis à la corbeille.
    case userAgent
    /// « Ouvrir à la connexion » : retiré de la liste, l’app reste installée.
    case loginItem
    /// /Library/LaunchAgents et LaunchDaemons : installés avec un mot de passe administrateur, montrés sans y toucher.
    case allUsers
    /// Extension d’un navigateur : montrée sans y toucher, « Gérer… » ouvre le navigateur.
    case browserExtension(BrowserExtension)

    /// Montré sans case à cocher : Épure n’y touche pas.
    var readOnly: Bool {
        switch self {
        case .allUsers, .browserExtension: true
        case .userAgent, .loginItem: false
        }
    }
}

struct DiskScanReport: Sendable {
    let items: [ScanItem]
    /// Avertissements à montrer.
    let notes: [String]
    /// macOS interdit de lister la corbeille sans « Accès complet au disque ».
    let trashListingDenied: Bool
}

struct DiskSpace: Sendable {
    let free: Int64
    let total: Int64

    var used: Int64 { max(0, total - free) }
    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

struct ScanOptions: Sendable {
    var largeFileMegabytes = 512
    var duplicateMegabytes = 10
    /// Éléments qu’Épure a mis à la corbeille : chemin dans la corbeille → emplacement d’origine.
    var trackedTrash: [String: String] = [:]
    /// Identifiants des apps ouvertes : leurs caches ne sont pas cochés d’office.
    var runningBundleIDs: Set<String> = []

    var largeFileThreshold: Int64 { Int64(largeFileMegabytes) * 1_048_576 }
    var duplicateThreshold: Int64 { Int64(duplicateMegabytes) * 1_048_576 }
}

/// « 512 Mo », « 2 Go »…
func thresholdLabel(_ megabytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(megabytes) * 1_048_576, countStyle: .memory)
}

/// Relaie l’avancement du scan en limitant la fréquence des mises à jour.
/// Utilisé uniquement depuis la tâche de scan, d’où `@unchecked Sendable`.
final class ScanProgress: @unchecked Sendable {
    typealias Handler = @Sendable (_ fraction: Double?, _ message: String) -> Void

    private let handler: Handler
    private var lastReport = Date.distantPast
    private var base = 0.0
    private var span = 1.0

    init(_ handler: @escaping Handler) { self.handler = handler }

    /// L’analyse complète enchaîne plusieurs scans : chacun occupe une part de la barre.
    func beginPhase(_ index: Int, of count: Int) {
        base = Double(index) / Double(max(count, 1))
        span = 1 / Double(max(count, 1))
    }

    /// `fraction` nil : avancement inconnu (parcours d’un dossier en cours).
    func report(_ fraction: Double?, _ message: @autoclosure () -> String, force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastReport) >= 0.1 else { return }
        lastReport = now
        handler(fraction.map { base + min(max($0, 0), 1) * span }, message())
    }
}

enum DiskScanner {
    private struct SizeMeasurement {
        let bytes: Int64
        let complete: Bool
    }

    private struct FileEntry {
        let url: URL
        let size: Int64
        let modified: Date?
    }

    /// Ce que l’analyse n’a pas pu voir : signalé à l’écran au lieu de passer pour « rien trouvé ».
    private final class Issues {
        var unreadableFolders = 0
        var partialSizes = 0
        var cloudOnlyFiles = 0
    }

    private struct Context {
        let home: URL
        let manager: FileManager
        let options: ScanOptions
        let progress: ScanProgress
        let issues = Issues()

        func tilde(_ url: URL) -> String {
            let path = url.path
            return path.hasPrefix(home.path) ? "~" + path.dropFirst(home.path.count) : path
        }

        var userFolders: [URL] {
            ["Downloads", "Documents", "Desktop"].map { home.appendingPathComponent($0, isDirectory: true) }
        }

        var applicationFolders: [URL] {
            [URL(fileURLWithPath: "/Applications", isDirectory: true), home.appendingPathComponent("Applications", isDirectory: true)]
        }
    }

    private typealias Step = (Context, inout [String]) -> [ScanItem]

    static func diskSpace() -> DiskSpace? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        // La capacité « disponible pour usage important » inclut l’espace purgeable, comme le Finder.
        if let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
           let free = values.volumeAvailableCapacityForImportantUsage,
           let total = values.volumeTotalCapacity {
            return DiskSpace(free: free, total: Int64(total))
        }
        guard let attributes = try? FileManager.default.attributesOfFileSystem(forPath: home.path),
              let free = attributes[.systemFreeSize] as? NSNumber,
              let total = attributes[.systemSize] as? NSNumber else { return nil }
        return DiskSpace(free: free.int64Value, total: total.int64Value)
    }

    static func run(_ page: Page, options: ScanOptions, progress: ScanProgress) -> DiskScanReport {
        let manager = FileManager.default
        let context = Context(home: manager.homeDirectoryForCurrentUser, manager: manager, options: options, progress: progress)
        let steps: [Step] = switch page {
        case .home: [scanCaches, scanOldLogs, scanLargeFiles, scanPhoneBackups, scanDeviceFirmware, scanDownloads, scanDeveloper, scanOrphans, scanTrash]
        case .junk: [scanCaches, scanOldLogs]
        case .largeFiles: [scanLargeFiles, scanPhoneBackups, scanDeviceFirmware, scanLocalSnapshots]
        case .duplicates: [scanDuplicates]
        case .downloads: [scanDownloads]
        case .developer: [scanDeveloper]
        case .hidden: [scanHidden]
        case .apps: [scanApps]
        case .orphans: [scanOrphans]
        case .startup: [scanStartup]
        case .trash: [scanTrash]
        case .optimization, .diskMap, .performance, .security, .automation, .mail, .photos: []
        }
        var items: [ScanItem] = []
        var notes: [String] = []
        for (index, step) in steps.enumerated() {
            progress.beginPhase(index, of: steps.count)
            items += step(context, &notes)
        }
        let issues = context.issues
        if issues.unreadableFolders > 0 {
            notes.append(String(localized: "\(issues.unreadableFolders) dossier(s) illisible(s) : macOS en a refusé l’accès. Donne l’« Accès complet au disque » à Épure pour tout analyser."))
        }
        if issues.partialSizes > 0 {
            notes.append(String(localized: "Certaines tailles sont sous-estimées : \(issues.partialSizes) élément(s) contiennent des fichiers protégés."))
        }
        if issues.cloudOnlyFiles > 0 {
            notes.append(String(localized: "\(issues.cloudOnlyFiles) fichier(s) stocké(s) seulement dans iCloud n’ont pas été comparés, pour ne pas les télécharger."))
        }
        return DiskScanReport(items: items, notes: notes, trashListingDenied: !hasFullDiskAccess())
    }

    private static func scanCaches(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        let roots = [c.home.appendingPathComponent("Library/Caches"), c.home.appendingPathComponent(".cache")]
        var directories: [URL] = []
        for root in roots {
            guard let children = try? c.manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
                if c.manager.fileExists(atPath: root.path) { c.issues.unreadableFolders += 1 }
                continue
            }
            // Les dossiers verrouillés par macOS (CloudKit, Safari…) ne peuvent pas être nettoyés : on les ignore.
            directories += children.filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && c.manager.isWritableFile(atPath: $0.path)
            }
        }
        let developerRoot = c.home.appendingPathComponent(".cache").path
        var found: [ScanItem] = []
        for (index, directory) in directories.enumerated() {
            c.progress.report(Double(index) / Double(directories.count), String(localized: "Fichiers temporaires · \(directory.lastPathComponent)"))
            let measured = measure(directory, c)
            guard measured.bytes > 0 else { continue }
            let folder = directory.lastPathComponent
            // ~/.cache contient des outils et modèles (Hugging Face, uv…) longs à retélécharger.
            let isDeveloper = directory.path.hasPrefix(developerRoot)
            let owner = knownCacheOwners[folder] ?? folder
            let isRunning = c.options.runningBundleIDs.contains(owner)
            let detail = isDeveloper
                ? String(localized: "Outils de développement, retéléchargés au besoin · \(c.tilde(directory))")
                : isRunning ? String(localized: "App ouverte : quitte-la avant de nettoyer · \(c.tilde(directory))")
                : String(localized: "Fichiers temporaires · \(c.tilde(directory))")
            found.append(ScanItem(
                id: directory.path, url: directory, name: friendlyName(forFolder: owner),
                detail: detail, size: measured.bytes, kind: .junk,
                date: modificationDate(directory),
                // Cochés d’office : caches d’apps tierces fermées uniquement.
                recommended: !isDeveloper && !isRunning && !folder.hasPrefix("com.apple.")
            ))
        }
        found += otherAppCaches(c)
        return found.sorted { $0.size > $1.size }
    }

    /// Caches rangés hors de ~/Library/Caches (apps en bac à sable, Electron) : (dossiers depuis ~, nom, identifiant de l’app).
    private static let otherCacheFolders: [(paths: [String], name: String, bundleID: String)] = [
        (["Library/Containers/com.utmapp.UTM/Data/Library/Caches", "Library/Containers/com.utmapp.UTM/Data/tmp"], "UTM", "com.utmapp.UTM"),
        (["Library/Containers/com.microsoft.teams2/Data/Library/Caches"], "Microsoft Teams", "com.microsoft.teams2"),
        (["Library/Application Support/Microsoft/Teams/Cache", "Library/Application Support/Microsoft/Teams/Code Cache",
          "Library/Application Support/Microsoft/Teams/GPUCache", "Library/Application Support/Microsoft/Teams/Service Worker/CacheStorage"],
         String(localized: "Microsoft Teams (classique)"), "com.microsoft.teams")
    ]

    /// Un élément par app : le plus gros dossier, les autres en fichiers associés.
    private static func otherAppCaches(_ c: Context) -> [ScanItem] {
        otherCacheFolders.compactMap { entry in
            let folders = entry.paths.map { c.home.appendingPathComponent($0, isDirectory: true) }
                .filter { c.manager.fileExists(atPath: $0.path) }
                .map { (url: $0, size: measure($0, c).bytes) }.filter { $0.size > 0 }
                .sorted { $0.size > $1.size }
            guard let main = folders.first else { return nil }
            c.progress.report(nil, String(localized: "Fichiers temporaires · \(entry.name)"))
            let isRunning = c.options.runningBundleIDs.contains(entry.bundleID)
            return ScanItem(
                id: main.url.path, url: main.url, name: entry.name,
                detail: isRunning ? String(localized: "App ouverte : quitte-la avant de nettoyer · \(c.tilde(main.url))") : String(localized: "Fichiers temporaires · \(c.tilde(main.url))"),
                size: folders.reduce(0) { $0 + $1.size }, kind: .junk, date: modificationDate(main.url), recommended: !isRunning,
                related: folders.dropFirst().map { RelatedFile(url: $0.url, size: $0.size) }
            )
        }
    }

    /// Dossiers de cache qui ne portent pas l’identifiant de leur app.
    private static let knownCacheOwners = [
        "BraveSoftware": "com.brave.Browser",
        "Google": "com.google.Chrome",
        "Firefox": "org.mozilla.firefox",
        "Mozilla": "org.mozilla.firefox",
        "Microsoft Edge": "com.microsoft.edgemac",
        "Opera": "com.operasoftware.Opera",
        "Steam": "com.valvesoftware.steam",
        "Parallels": "com.parallels.desktop.console",
        "OneDrive": "com.microsoft.OneDrive",
        "Adobe": "com.adobe.Acrobat.Pro",
        "Acrobat": "com.adobe.Acrobat.Pro",
        "Codex": "com.openai.codex"
    ]

    /// « com.spotify.client » → « Spotify », si l’app est installée.
    private static func friendlyName(forFolder folder: String) -> String {
        guard folder.contains("."), let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: folder) else { return folder }
        let name = FileManager.default.displayName(atPath: app.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    private static func scanOldLogs(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        let root = c.home.appendingPathComponent("Library/Logs", isDirectory: true)
        let cutoff = Date().addingTimeInterval(-30 * 24 * 60 * 60)
        return regularFiles(in: [root], c).filter { entry in
            guard let modified = entry.modified else { return false }
            return modified < cutoff && entry.size >= 20 * 1_048_576
        }.map { entry in
            ScanItem(id: entry.url.path, url: entry.url, name: entry.url.lastPathComponent, detail: String(localized: "Ancien journal d’activité · \(c.tilde(entry.url.deletingLastPathComponent()))"), size: entry.size, kind: .junk, date: entry.modified, recommended: true)
        }
    }

    private static func scanLargeFiles(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        let threshold = c.options.largeFileThreshold
        return regularFiles(in: c.userFolders, c).filter { $0.size >= threshold }.map { entry in
            ScanItem(id: entry.url.path, url: entry.url, name: entry.url.lastPathComponent, detail: c.tilde(entry.url.deletingLastPathComponent()), size: entry.size, kind: .largeFiles, date: entry.modified)
        }.sorted { $0.size > $1.size }
    }

    /// Sauvegardes d’iPhone et d’iPad faites par le Finder : souvent plusieurs Go, parfois d’un appareil revendu.
    private static func scanPhoneBackups(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        let root = c.home.appendingPathComponent("Library/Application Support/MobileSync/Backup", isDirectory: true)
        guard c.manager.fileExists(atPath: root.path) else { return [] }
        guard let backups = try? c.manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else {
            notes.append(String(localized: "Les sauvegardes d’iPhone et d’iPad ne sont visibles qu’avec l’« Accès complet au disque »."))
            return []
        }
        return backups.compactMap { folder in
            c.progress.report(nil, String(localized: "Sauvegardes d’iPhone · \(folder.lastPathComponent)"))
            let info = NSDictionary(contentsOf: folder.appendingPathComponent("Info.plist"))
            let device = info?["Device Name"] as? String ?? String(localized: "appareil inconnu")
            let measured = measure(folder, c)
            guard measured.bytes > 0 else { return nil }
            return ScanItem(
                id: folder.path, url: folder, name: String(localized: "Sauvegarde de \(device)"),
                detail: String(localized: "Sauvegarde d’iPhone ou d’iPad · garde la plus récente de chaque appareil que tu utilises encore"),
                size: measured.bytes, kind: .largeFiles,
                date: info?["Last Backup Date"] as? Date ?? modificationDate(folder)
            )
        }
    }

    /// Systèmes d’iPhone et d’iPad (.ipsw) gardés après une mise à jour par le Finder : plusieurs Go chacun.
    private static func scanDeviceFirmware(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        let roots = ["iPhone", "iPad", "iPod"].map { c.home.appendingPathComponent("Library/iTunes/\($0) Software Updates", isDirectory: true) }
        return regularFiles(in: roots, c).filter { $0.url.pathExtension.lowercased() == "ipsw" }.map { entry in
            ScanItem(id: entry.url.path, url: entry.url, name: entry.url.lastPathComponent,
                     detail: String(localized: "Système d’iPhone ou d’iPad déjà installé · le Finder le retélécharge au besoin"),
                     size: entry.size, kind: .largeFiles, date: entry.modified, recommended: true)
        }
    }

    /// Instantanés locaux : signalés seulement, macOS les efface seul quand la place manque.
    private static func scanLocalSnapshots(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        guard let output = try? runTool("/usr/bin/tmutil", ["listlocalsnapshots", "/"]).output else { return [] }
        let counts = localSnapshotCounts(output)
        if counts.timeMachine > 0 {
            notes.append(String(localized: "\(counts.timeMachine) instantané(s) local(aux) de Time Machine retiennent de la place sur le disque. macOS les efface seul au bout de 24 heures ou quand la place manque : Épure n’y touche pas."))
        }
        if counts.other > 0 {
            notes.append(String(localized: "\(counts.other) instantané(s) d’un autre logiciel de sauvegarde retiennent de la place sur le disque : gère-les depuis ce logiciel."))
        }
        return []
    }

    /// Compte les instantanés listés par tmutil. Les autres instantanés d’Apple (préparation des mises à jour) sont passagers et ignorés.
    /// Règle pure, testée dans scripts/test-disk-rules.swift.
    static func localSnapshotCounts(_ output: String) -> (timeMachine: Int, other: Int) {
        let names = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.contains(" ") && $0.contains(".") }
        return (names.filter { $0.hasPrefix("com.apple.TimeMachine.") }.count, names.filter { !$0.hasPrefix("com.apple.") }.count)
    }

    /// Pourquoi un élément de Téléchargements peut partir, ou nil s’il faut le garder.
    /// Règle pure (sans disque) pour pouvoir être testée : voir scripts/test-disk-rules.swift.
    static func downloadVerdict(name: String, isDirectory: Bool, siblings: Set<String>, lastUsed: Date?, now: Date = Date()) -> (reason: String, recommended: Bool)? {
        let lower = name.lowercased()
        // Téléchargements en cours (Safari, Chrome, Firefox) : surtout ne pas y toucher.
        if name.hasPrefix(".") || ["download", "crdownload", "part"].contains((lower as NSString).pathExtension) { return nil }
        let day: TimeInterval = 24 * 60 * 60
        let age = lastUsed.map { now.timeIntervalSince($0) } ?? .infinity
        if !isDirectory {
            let ext = (lower as NSString).pathExtension
            if ["dmg", "pkg", "mpkg", "xip", "iso"].contains(ext) {
                // Coché d’office après 2 jours : le temps de finir l’installation.
                return (String(localized: "Installeur : inutile une fois l’app installée"), age > 2 * day)
            }
            if ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz"].contains(ext) {
                var base = (name as NSString).deletingPathExtension
                if (base.lowercased() as NSString).pathExtension == "tar" { base = (base as NSString).deletingPathExtension }
                if siblings.contains(base) {
                    return (String(localized: "Archive déjà décompressée à côté"), true)
                }
            }
        }
        if age > 90 * day {
            return (String(localized: "Pas rouvert depuis plus de 3 mois"), false)
        }
        return nil
    }

    private static func scanDownloads(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        let root = c.home.appendingPathComponent("Downloads", isDirectory: true)
        guard let children = try? c.manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .addedToDirectoryDateKey]) else {
            if c.manager.fileExists(atPath: root.path) { c.issues.unreadableFolders += 1 }
            return []
        }
        let siblings = Set(children.map(\.lastPathComponent))
        var found: [ScanItem] = []
        for (index, url) in children.enumerated() {
            c.progress.report(Double(index) / Double(children.count), String(localized: "Téléchargements · \(url.lastPathComponent)"))
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .addedToDirectoryDateKey])
            let isFolder = values?.isDirectory == true && values?.isPackage != true
            let lastUsed = lastUsedDate(url) ?? values?.addedToDirectoryDate ?? modificationDate(url)
            guard let verdict = downloadVerdict(name: url.lastPathComponent, isDirectory: isFolder, siblings: siblings, lastUsed: lastUsed) else { continue }
            let measured = measure(url, c)
            guard measured.bytes > 0 else { continue }
            found.append(ScanItem(id: url.path, url: url, name: url.lastPathComponent, detail: verdict.reason, size: measured.bytes, kind: .downloads, date: lastUsed, recommended: verdict.recommended))
        }
        return found.sorted { $0.size > $1.size }
    }

    /// Dossiers de travail d’outils de développement : (chemin depuis ~, nom, explication, coché d’office).
    private static let developerFolders: [(path: String, name: String, reason: String, recommended: Bool)] = [
        ("Library/Developer/Xcode/DerivedData", "Xcode DerivedData", String(localized: "Fichiers de compilation de Xcode, recréés à la prochaine compilation"), true),
        ("Library/Developer/Xcode/iOS DeviceSupport", "iOS DeviceSupport", String(localized: "Symboles d’appareils, recréés à la prochaine connexion"), true),
        ("Library/Developer/Xcode/watchOS DeviceSupport", "watchOS DeviceSupport", String(localized: "Symboles d’appareils, recréés à la prochaine connexion"), true),
        ("Library/Developer/Xcode/tvOS DeviceSupport", "tvOS DeviceSupport", String(localized: "Symboles d’appareils, recréés à la prochaine connexion"), true),
        ("Library/Developer/Xcode/visionOS DeviceSupport", "visionOS DeviceSupport", String(localized: "Symboles d’appareils, recréés à la prochaine connexion"), true),
        ("Library/Developer/Xcode/UserData/Previews", "SwiftUI Previews", String(localized: "Aperçus SwiftUI, recréés à l’ouverture"), true),
        ("Library/Developer/CoreSimulator/Caches", String(localized: "Simulateurs"), String(localized: "Caches des simulateurs, recréés au besoin"), true),
        ("Library/Developer/Xcode/Archives", String(localized: "Archives Xcode"), String(localized: "Archives d’apps publiées : servent à lire les rapports de plantage"), false),
        ("Library/pnpm/store", "pnpm", String(localized: "Paquets de pnpm, retéléchargés au besoin"), true),
        (".m2/repository", "Maven", String(localized: "Bibliothèques Maven, retéléchargées à la prochaine compilation"), false),
        (".nuget/packages", "NuGet", String(localized: "Paquets NuGet, retéléchargés à la prochaine compilation"), false),
        (".pub-cache", "Dart Pub", String(localized: "Paquets Dart et Flutter, retéléchargés à la prochaine compilation"), false),
        (".gradle/wrapper/dists", "Gradle Wrapper", String(localized: "Versions de Gradle téléchargées, retéléchargées au besoin"), false)
    ] + downloadCaches.map { ($0.path, $0.name, String(localized: "Cache de \($0.name), retéléchargé au besoin"), true) }

    /// Caches de téléchargement d’outils, sans rien d’autre dedans : (chemin depuis ~, nom de l’outil).
    /// Ceux de ~/.cache et ~/Library/Caches sont déjà dans Fichiers inutiles.
    private static let downloadCaches: [(path: String, name: String)] = [
        (".npm/_cacache", "npm"), (".gradle/caches", "Gradle"), (".cargo/registry/cache", "Cargo"), (".rustup/downloads", "Rustup"),
        (".bun/install/cache", "Bun"), (".android/cache", "Android SDK"), (".android/build-cache", "Android Gradle"),
        (".docker/buildx/cache", "Docker BuildX"), (".bundle/cache", "Bundler"), (".gem/specs", "RubyGems"), (".composer/cache", "Composer"),
        (".hex/cache", "Hex"), (".opam/download-cache", "opam"), (".pyenv/cache", "pyenv"), (".rbenv/cache", "rbenv"),
        (".node-gyp", "node-gyp"), (".kube/cache", "Kubernetes"), (".sonar/cache", "SonarQube"), (".turbo/cache", "Turborepo"),
        (".expo/versions-cache", "Expo")
    ]

    /// Dossiers personnels où l’on ne cherche pas de projets (médias, machines virtuelles, synchronisation).
    private static let skippedHomeFolders: Set<String> = ["Library", "Applications", "Movies", "Music", "Pictures", "Public", "OneDrive", "Parallels", "VirtualBox VMs", "Applications (Parallels)"]

    private static func scanDeveloper(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        var found: [ScanItem] = []
        for (index, folder) in developerFolders.enumerated() {
            let url = c.home.appendingPathComponent(folder.path, isDirectory: true)
            guard c.manager.fileExists(atPath: url.path) else { continue }
            c.progress.report(Double(index) / Double(developerFolders.count + 1), String(localized: "Outils de développement · \(url.lastPathComponent)"))
            let measured = measure(url, c)
            guard measured.bytes > 0 else { continue }
            found.append(ScanItem(id: url.path, url: url, name: folder.name, detail: "\(folder.reason) · \(c.tilde(url))", size: measured.bytes, kind: .developer, date: modificationDate(url), recommended: folder.recommended))
        }
        found += staleBuildFolders(c)
        return found.sorted { $0.size > $1.size }
    }

    /// Dossiers recréés par un outil de projet : nom du dossier → (fichiers qui le prouvent, commande qui le recrée).
    /// Un marqueur commençant par « . » est une extension (« .csproj »).
    static let buildFolders: [String: [(markers: [String], command: String)]] = {
        let node = [(markers: ["package.json"], command: "npm run build")]
        let gradle = [(markers: ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"], command: "gradle build")]
        let python = [(markers: ["pyproject.toml", "requirements.txt", "setup.py", "Pipfile"], command: "python -m venv")]
        return [
            "node_modules": [(["package.json"], "npm install")],
            ".next": node, ".nuxt": node, ".svelte-kit": node, ".parcel-cache": node,
            "target": [(["Cargo.toml"], "cargo build"), (["pom.xml"], "mvn package")],
            "build": gradle, ".gradle": gradle, ".venv": python, "venv": python,
            "Pods": [(["Podfile"], "pod install")],
            ".dart_tool": [(["pubspec.yaml"], "flutter pub get")],
            "obj": [([".csproj", ".fsproj"], "dotnet build")]
        ]
    }()

    /// Commande qui recrée ce dossier de projet, ou nil s’il n’est pas prouvé recréable (un « build » sans Gradle reste).
    /// Règle pure, testée dans scripts/test-disk-rules.swift.
    static func rebuildCommand(folder: String, siblings: Set<String>) -> String? {
        buildFolders[folder]?.first { rule in
            rule.markers.contains { marker in marker.hasPrefix(".") ? siblings.contains { $0.hasSuffix(marker) } : siblings.contains(marker) }
        }?.command
    }

    /// Dossiers recréables (node_modules, target, .venv…) de projets sans modification depuis 30 jours.
    private static func staleBuildFolders(_ c: Context) -> [ScanItem] {
        let roots = ((try? c.manager.contentsOfDirectory(at: c.home, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
            .filter { !skippedHomeFolders.contains($0.lastPathComponent) && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        let cutoff = Date().addingTimeInterval(-30 * 24 * 60 * 60)
        var found: [ScanItem] = []
        for root in roots {
            // Pas de compteur d’erreurs ici : un dossier illisible ne cache pas un dossier de projet à nous.
            // Pas de .skipsHiddenFiles : .venv, .next ou .gradle sont cachés ; les autres dossiers cachés (.git…) sont sautés plus bas.
            guard let enumerator = c.manager.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsPackageDescendants]) else { continue }
            for case let url as URL in enumerator {
                guard enumerator.level <= 6 else { enumerator.skipDescendants(); continue }
                let name = url.lastPathComponent
                guard buildFolders[name] != nil else {
                    if name.hasPrefix("."), (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { enumerator.skipDescendants() }
                    continue
                }
                let project = url.deletingLastPathComponent()
                let children = (try? c.manager.contentsOfDirectory(at: project, includingPropertiesForKeys: nil)) ?? []
                guard let command = rebuildCommand(folder: name, siblings: Set(children.map(\.lastPathComponent))) else { continue }
                enumerator.skipDescendants()
                c.progress.report(nil, String(localized: "Outils de développement · \(c.tilde(project))"))
                // Dernier travail : le fichier ou dossier le plus récemment modifié à la racine du projet.
                guard let lastWork = children.compactMap(modificationDate).max(), lastWork < cutoff else { continue }
                let measured = measure(url, c)
                guard measured.bytes > 0 else { continue }
                found.append(ScanItem(id: url.path, url: url, name: String(localized: "\(name) de \(project.lastPathComponent)"), detail: String(localized: "Projet inactif, « \(command) » recrée ce dossier · \(c.tilde(project))"), size: measured.bytes, kind: .developer, date: lastWork))
            }
        }
        return found
    }

    // MARK: Fichiers cachés

    /// Petit fichier caché que macOS recrée, ou qu’un Mac laisse inutilement sur un disque.
    enum HiddenJunk: String, CaseIterable { case finder, appleDouble, shellCache }

    /// `header` : 4 premiers octets, lus seulement pour les noms « ._ » (en-tête AppleDouble 00 05 16 07).
    static func hiddenJunk(name: String, header: Data?) -> HiddenJunk? {
        if name == ".DS_Store" { return .finder }
        if name.hasPrefix(".zcompdump") { return .shellCache }
        if name.hasPrefix("._"), header == Data([0x00, 0x05, 0x16, 0x07]) { return .appleDouble }
        return nil
    }

    /// « .zshrc.bak », « .claude.json.backup », « .profile.old.2 »…
    static func isHiddenBackup(_ name: String) -> Bool {
        name.hasPrefix(".") && name.range(of: #"\.(bak|backup|old)([.\-_].*)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Dossier caché d’un outil : proposé (non coché) quand ni l’app ni la commande ne sont plus sur le Mac.
    private static let hiddenToolFolders: [(folder: String, tool: String, bundleIDs: [String], commands: [String])] = [
        (".android", "Android Studio", ["com.google.android.studio"], ["adb"]),
        (".vscode", "Visual Studio Code", ["com.microsoft.VSCode"], ["code"]),
        (".cursor", "Cursor", ["com.todesktop.230313mzl4w4u92"], ["cursor"]),
        (".ollama", "Ollama", ["com.electron.ollama"], ["ollama"]),
        (".lmstudio", "LM Studio", ["ai.elementlabs.lmstudio"], ["lms"]),
        (".colima", "Colima", [], ["colima"]),
        (".vagrant.d", "Vagrant", [], ["vagrant"]),
        (".minikube", "Minikube", [], ["minikube"]),
        (".eclipse", "Eclipse", ["org.eclipse.platform.ide", "org.eclipse.sdk.ide"], ["eclipse"]),
        (".zoomus", "Zoom", ["us.zoom.xos"], [])
    ]

    /// Jamais parcourus : réglages et données de macOS, corbeilles, index et dossiers énormes sans .DS_Store utile.
    private static let hiddenSkippedFolders: Set<String> = ["Library", ".Trash", ".Trashes", ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100", "node_modules", ".git"]

    private static func scanHidden(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        let volumes = (c.manager.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsRootFileSystemKey], options: [.skipHiddenVolumes]) ?? [])
            .filter { $0.path.hasPrefix("/Volumes/") && (try? $0.resourceValues(forKeys: [.volumeIsRootFileSystemKey]).volumeIsRootFileSystem) != true }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var groups: [HiddenJunk: [FileEntry]] = [:]
        for root in [c.home] + volumes {
            let issues = c.issues
            guard let enumerator = c.manager.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsPackageDescendants],
                                                        errorHandler: { _, _ in issues.unreadableFolders += 1; return true }) else { continue }
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: keys) else { continue }
                let name = url.lastPathComponent
                if values.isDirectory == true {
                    if hiddenSkippedFolders.contains(name) { enumerator.skipDescendants() }
                    c.progress.report(nil, String(localized: "Fichiers cachés · \(c.tilde(url))"))
                    continue
                }
                guard name.hasPrefix("."), values.isRegularFile == true else { continue }
                let header = name.hasPrefix("._") ? (try? FileHandle(forReadingFrom: url)).flatMap { handle in
                    defer { try? handle.close() }
                    return try? handle.read(upToCount: 4)
                } : nil
                guard let kind = hiddenJunk(name: name, header: header) else { continue }
                groups[kind, default: []].append(FileEntry(url: url, size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate))
            }
        }

        var found: [ScanItem] = []
        for kind in HiddenJunk.allCases {
            guard let files = groups[kind]?.sorted(by: { $0.size > $1.size }), let main = files.first else { continue }
            let (name, reason) = switch kind {
            case .finder: (String(localized: "Réglages d’affichage du Finder (.DS_Store)"), String(localized: "recréés par le Finder, qui oublie seulement la disposition des icônes"))
            case .appleDouble: (String(localized: "Fichiers « ._ » laissés par un Mac"), String(localized: "inutiles sur une clé USB ou un disque externe"))
            case .shellCache: (String(localized: "Cache du terminal (.zcompdump)"), String(localized: "recréé à l’ouverture du terminal"))
            }
            found.append(ScanItem(
                id: "hidden:" + kind.rawValue, url: main.url, name: name, detail: String(localized: "\(files.count) fichier(s) · \(reason)"),
                size: files.reduce(0) { $0 + $1.size }, kind: .hidden, date: files.compactMap(\.modified).max(), recommended: true,
                related: files.dropFirst().map { RelatedFile(url: $0.url, size: $0.size) }
            ))
        }

        // Dans le dossier personnel : vieilles sauvegardes et dossiers d’outils disparus, à vérifier.
        let cutoff = Date().addingTimeInterval(-30 * 24 * 60 * 60)
        let names = (try? c.manager.contentsOfDirectory(atPath: c.home.path)) ?? []
        for name in names where isHiddenBackup(name) {
            let url = c.home.appendingPathComponent(name)
            guard let modified = latestModification(url, c.manager), modified < cutoff else { continue }
            found.append(ScanItem(id: url.path, url: url, name: name, detail: String(localized: "Vieille copie de sauvegarde · vérifie que l’original fonctionne"),
                                  size: measure(url, c).bytes, kind: .hidden, date: modified))
        }
        let commandFolders = ["/opt/homebrew/bin", "/usr/local/bin", c.home.appendingPathComponent(".local/bin").path]
        for tool in hiddenToolFolders where names.contains(tool.folder) {
            let installed = tool.bundleIDs.contains { isAppPresent($0, running: c.options.runningBundleIDs) }
                || tool.commands.contains { command in commandFolders.contains { c.manager.isExecutableFile(atPath: $0 + "/" + command) } }
            let url = c.home.appendingPathComponent(tool.folder, isDirectory: true)
            guard !installed, let lastUse = latestModification(url, c.manager), lastUse < cutoff else { continue }
            let measured = measure(url, c)
            guard measured.bytes > 0 else { continue }
            found.append(ScanItem(id: url.path, url: url, name: tool.folder, detail: String(localized: "\(tool.tool) n’est plus installé · données et réglages de l’outil"),
                                  size: measured.bytes, kind: .hidden, date: lastUse))
        }
        return found.sorted { $0.size > $1.size }
    }

    private static func scanApps(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        let installed = installedApps(c)
        let apps = installed.filter { !isAppleApp($0) }
        let shared = sharedGroups(installed, c.manager)
        let includeProtected = hasFullDiskAccess()
        var skippedProtected = false
        let found = apps.enumerated().map { index, app in
            c.progress.report(Double(index) / Double(apps.count), String(localized: "Applications · \(app.deletingPathExtension().lastPathComponent)"))
            return appItem(app, c, sharedGroups: shared, includeProtected: includeProtected, skippedProtected: &skippedProtected)
        }
        if skippedProtected {
            notes.append(String(localized: "Les données protégées de certaines apps (dossiers Containers) ne sont pas proposées. Donne l’« Accès complet au disque » à Épure pour les inclure."))
        }
        return found.sorted { $0.size > $1.size }
    }

    /// Une app choisie à la main (glissée ou via « Choisir une app… »). Nil pour une app de macOS.
    static func inspectApp(_ app: URL) -> ScanItem? {
        guard app.pathExtension == "app", !isAppleApp(app) else { return nil }
        let manager = FileManager.default
        let c = Context(home: manager.homeDirectoryForCurrentUser, manager: manager, options: ScanOptions(), progress: ScanProgress { _, _ in })
        let others = installedApps(c).filter { $0.standardizedFileURL != app.standardizedFileURL }
        var skipped = false
        return appItem(app, c, sharedGroups: sharedGroups(others + [app], manager), includeProtected: hasFullDiskAccess(), skippedProtected: &skipped)
    }

    private static func appItem(_ app: URL, _ c: Context, sharedGroups: Set<String>, includeProtected: Bool, skippedProtected: inout Bool) -> ScanItem {
        let footprint = AppFootprint.find(
            app: app, library: c.home.appendingPathComponent("Library", isDirectory: true),
            systemLibrary: URL(fileURLWithPath: "/Library", isDirectory: true),
            includeProtected: includeProtected, sharedGroups: sharedGroups, manager: c.manager
        )
        skippedProtected = skippedProtected || footprint.skippedProtected
        let related = footprint.files.map { RelatedFile(url: $0, size: measure($0, c).bytes) }.sorted { $0.size > $1.size }
        let total = related.reduce(measure(app, c).bytes) { $0 + $1.size }
        return ScanItem(id: app.path, url: app, name: app.deletingPathExtension().lastPathComponent, detail: c.tilde(app), size: total, kind: .apps, date: lastUsedDate(app), related: related)
    }

    /// Apps de /Applications et ~/Applications, y compris celles rangées dans un dossier (« Microsoft Office/… »).
    private static func installedApps(_ c: Context) -> [URL] {
        c.applicationFolders.flatMap { root -> [URL] in
            guard let children = try? c.manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
                if c.manager.fileExists(atPath: root.path) { c.issues.unreadableFolders += 1 }
                return []
            }
            return children.flatMap { child -> [URL] in
                if child.pathExtension == "app" { return [child] }
                guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return [] }
                return ((try? c.manager.contentsOfDirectory(at: child, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "app" }
            }
        }
    }

    /// Groupes d’apps déclarés par plusieurs apps : leur dossier partagé sert encore aux autres.
    private static func sharedGroups(_ apps: [URL], _ manager: FileManager) -> Set<String> {
        var counts: [String: Int] = [:]
        for app in apps { for group in AppFootprint.groups(of: app, manager: manager) { counts[group, default: 0] += 1 } }
        return Set(counts.filter { $0.value > 1 }.keys)
    }

    /// Les apps Apple sont protégées par macOS : on ne les propose pas. On vérifie la signature,
    /// pas seulement l’identifiant déclaré, qu’une autre app pourrait imiter pour se cacher.
    private static func isAppleApp(_ app: URL) -> Bool {
        guard let id = Bundle(url: app)?.bundleIdentifier, id.hasPrefix("com.apple.") else { return false }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), requirement) == errSecSuccess
    }

    /// Dossiers de ~/Library où les apps rangent des données nommées d’après leur identifiant.
    /// Caches (rubrique Fichiers inutiles) et Containers (protégés par macOS) n’y sont pas.
    private static let orphanFolders = ["Application Support", "Preferences", "Saved Application State", "HTTPStorages", "WebKit", "Logs"]

    /// Identifiant d’app tiré d’un élément de ~/Library (« com.spotify.client.plist » → « com.spotify.client »),
    /// ou nil si ce n’est pas un identifiant d’app tierce.
    static func bundleID(fromLibraryItem name: String) -> String? {
        var id = name
        for suffix in [".plist", ".savedState", ".binarycookies"] where id.hasSuffix(suffix) {
            id = String(id.dropLast(suffix.count))
        }
        guard id.range(of: #"^[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9_-]+){2,}$"#, options: .regularExpression) != nil else { return nil }
        let lower = id.lowercased()
        return ["com.apple.", "group.", "systemgroup."].contains(where: lower.hasPrefix) ? nil : id
    }

    /// Nom lisible deviné d’un identifiant : « com.spotify.client » → « Spotify ».
    static func appName(fromBundleID id: String) -> String {
        let generic: Set = ["app", "mac", "macos", "osx", "client", "desktop", "helper", "agent"]
        let parts = id.split(separator: ".").dropFirst().map(String.init)
        let pick = parts.last { !generic.contains($0.lowercased()) } ?? parts.last ?? id
        return pick.prefix(1).uppercased() + pick.dropFirst()
    }

    /// Données d’apps qui ne sont plus installées, regroupées par app.
    private static func scanOrphans(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        let library = c.home.appendingPathComponent("Library", isDirectory: true)
        var filesByID: [String: [URL]] = [:]
        for folder in orphanFolders {
            let root = library.appendingPathComponent(folder, isDirectory: true)
            guard let names = try? c.manager.contentsOfDirectory(atPath: root.path) else {
                if c.manager.fileExists(atPath: root.path) { c.issues.unreadableFolders += 1 }
                continue
            }
            for name in names {
                if let id = bundleID(fromLibraryItem: name) { filesByID[id, default: []].append(root.appendingPathComponent(name)) }
            }
        }
        let cutoff = Date().addingTimeInterval(-30 * 24 * 60 * 60)
        let vendors = installedVendors(c)
        var found: [ScanItem] = []
        for (index, (id, urls)) in filesByID.sorted(by: { $0.key < $1.key }).enumerated() {
            c.progress.report(Double(index) / Double(filesByID.count), String(localized: "Restes d’apps · \(id)"))
            guard !isAppPresent(id, running: c.options.runningBundleIDs) else { continue }
            // Modifié il y a moins de 30 jours : un outil ou un assistant s’en sert encore.
            let lastUse = urls.compactMap { latestModification($0, c.manager) }.max()
            guard let lastUse, lastUse < cutoff else { continue }
            let files = urls.map { RelatedFile(url: $0, size: measure($0, c).bytes) }.sorted { $0.size > $1.size }
            let total = files.reduce(Int64(0)) { $0 + $1.size }
            guard total > 0, let main = files.first else { continue }
            found.append(ScanItem(
                id: "orphan:" + id, url: main.url, name: appName(fromBundleID: id),
                // Même éditeur qu’une app installée (Adobe, Microsoft…) : peut-être un de ses outils.
                detail: vendors.contains(vendor(of: id))
                    ? String(localized: "Même éditeur qu’une app installée, vérifie avant de jeter · \(id)")
                    : String(localized: "App introuvable sur ce Mac · \(id)"),
                size: total, kind: .orphans, date: lastUse, related: Array(files.dropFirst())
            ))
        }
        return found.sorted { $0.size > $1.size }
    }

    /// L’app (ou celle dont c’est un assistant : « com.x.app.helper » → « com.x.app ») est installée
    /// n’importe où sur le Mac, ou en cours d’exécution.
    private static func isAppPresent(_ id: String, running: Set<String>) -> Bool {
        var parts = id.split(separator: ".")
        while parts.count >= 3 {
            let candidate = parts.joined(separator: ".")
            if running.contains(candidate) || NSWorkspace.shared.urlForApplication(withBundleIdentifier: candidate) != nil { return true }
            parts.removeLast()
        }
        return false
    }

    /// « com.adobe.Acrobat.Pro » → « com.adobe ».
    private static func vendor(of id: String) -> String {
        id.lowercased().split(separator: ".").prefix(2).joined(separator: ".")
    }

    private static func installedVendors(_ c: Context) -> Set<String> {
        Set(installedApps(c).compactMap { Bundle(url: $0)?.bundleIdentifier.map(vendor) })
    }

    /// Date de la dernière modification d’un fichier, ou du plus récent fichier d’un dossier.
    private static func latestModification(_ url: URL, _ manager: FileManager) -> Date? {
        var latest = modificationDate(url)
        guard let enumerator = manager.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey], options: [], errorHandler: { _, _ in true }) else { return latest }
        for case let file as URL in enumerator {
            if let date = modificationDate(file), date > (latest ?? .distantPast) { latest = date }
        }
        return latest
    }

    private static func scanDuplicates(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        var seenFiles: Set<String> = []
        let candidates = regularFiles(in: c.userFolders, c).filter { entry in
            guard entry.size >= c.options.duplicateThreshold else { return false }
            // Fichier stocké seulement dans iCloud : le lire le téléchargerait (parfois des Go).
            if let values = try? entry.url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
               values.isUbiquitousItem == true, values.ubiquitousItemDownloadingStatus != .current {
                c.issues.cloudOnlyFiles += 1
                return false
            }
            // Deux noms pour le même fichier physique (lien) : ce n’est pas une copie, rien à libérer.
            if let attributes = try? c.manager.attributesOfItem(atPath: entry.url.path),
               let file = attributes[.systemFileNumber], let volume = attributes[.systemNumber] {
                return seenFiles.insert("\(volume)-\(file)").inserted
            }
            return true
        }
        let groups = Dictionary(grouping: candidates, by: \.size).values.filter { $0.count > 1 }
        let toHash = groups.reduce(0) { $0 + $1.count }
        var hashed = 0
        var duplicates: [ScanItem] = []
        for group in groups {
            var byHash: [String: [FileEntry]] = [:]
            for entry in group {
                c.progress.report(Double(hashed) / Double(toHash), String(localized: "Comparaison \(hashed + 1) sur \(toHash) · \(entry.url.lastPathComponent)"))
                hashed += 1
                guard let hash = sha256(entry.url) else { continue }
                byHash[hash, default: []].append(entry)
            }
            for entries in byHash.values where entries.count > 1 {
                // On conserve le fichier le plus ancien ; à égalité, celui au chemin le plus court.
                let ordered = entries.sorted { a, b in
                    let dateA = creationDate(a.url), dateB = creationDate(b.url)
                    if dateA != dateB { return dateA < dateB }
                    return a.url.path.count < b.url.path.count
                }
                let original = c.tilde(ordered[0].url)
                for entry in ordered.dropFirst() {
                    duplicates.append(ScanItem(id: entry.url.path, url: entry.url, name: entry.url.lastPathComponent, detail: String(localized: "Copie de \(original)"), size: entry.size, kind: .duplicates, date: entry.modified))
                }
            }
        }
        return duplicates.sorted { $0.size > $1.size }
    }

    private static func scanStartup(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        var items: [ScanItem] = []
        switch LoginItems.list() {
        case .success(let entries):
            items += entries.map { entry in
                let url = URL(fileURLWithPath: entry.path.isEmpty ? "/Applications/\(entry.name).app" : entry.path)
                let place = entry.path.isEmpty ? String(localized: "App introuvable") : c.tilde(url)
                return ScanItem(id: "login:\(entry.name)", url: url, name: entry.name, detail: String(localized: "S’ouvre à la connexion · \(place)"), size: 0, kind: .startup, startup: .loginItem)
            }
        case .failure(.noPermission):
            notes.append(String(localized: "Pour voir les apps ouvertes à la connexion, autorise Épure à piloter « Événements Système » dans Réglages Système → Confidentialité → Automatisation."))
        case .failure(.other):
            notes.append(String(localized: "La liste des apps ouvertes à la connexion n’a pas pu être lue."))
        }
        let folders: [(URL, StartupSource)] = [
            (c.home.appendingPathComponent("Library/LaunchAgents", isDirectory: true), .userAgent),
            (URL(fileURLWithPath: "/Library/LaunchAgents", isDirectory: true), .allUsers),
            (URL(fileURLWithPath: "/Library/LaunchDaemons", isDirectory: true), .allUsers),
        ]
        for (root, source) in folders {
            let files: [URL]
            do {
                files = try c.manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])
            } catch {
                if c.manager.fileExists(atPath: root.path) { c.issues.unreadableFolders += 1 }
                continue
            }
            items += files.filter { $0.pathExtension == "plist" }.map { url in
                let size = ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                var detail = source == .allUsers ? String(localized: "Pour tous les utilisateurs · \(url.deletingLastPathComponent().path)") : c.tilde(url)
                if let program = AppFootprint.launchProgram(url), !c.manager.fileExists(atPath: program) { detail = String(localized: "Programme introuvable · \(detail)") }
                return ScanItem(id: url.path, url: url, name: url.deletingPathExtension().lastPathComponent, detail: detail, size: Int64(size), kind: .startup, date: modificationDate(url), startup: source)
            }
        }
        let applicationSupport = c.home.appendingPathComponent("Library/Application Support", isDirectory: true)
        items += BrowserExtensions.read(applicationSupport: applicationSupport).map { ext in
            var parts = [String(localized: "Extension de \(ext.browser)")]
            if !ext.profile.isEmpty { parts.append(String(localized: "profil \(ext.profile)")) }
            if ext.policy { parts.append(String(localized: "imposée par un profil de gestion")) }
            else if ext.unpacked { parts.append(String(localized: "installée à la main")) }
            if !ext.enabled { parts.append(String(localized: "désactivée")) }
            return ScanItem(id: "extension:\(ext.browser):\(ext.profile):\(ext.id)", url: URL(fileURLWithPath: ext.folder), name: ext.name,
                            detail: parts.joined(separator: " · "), size: 0, kind: .startup, startup: .browserExtension(ext))
        }
        return items
    }

    private static func scanTrash(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        let root = c.home.appendingPathComponent(".Trash", isDirectory: true)
        // Sans « Accès complet au disque », macOS cache la liste : on montre ce qu’Épure y a mis.
        let children = (try? c.manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil))
            ?? c.options.trackedTrash.keys.map { URL(fileURLWithPath: $0) }.filter { c.manager.fileExists(atPath: $0.path) }
        return children.enumerated().map { index, url in
            c.progress.report(Double(index) / Double(max(children.count, 1)), String(localized: "Corbeille · \(url.lastPathComponent)"))
            let measured = measure(url, c)
            let added = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
            let origin = c.options.trackedTrash[url.path].map { String(localized: "Venait de \(c.tilde(URL(fileURLWithPath: $0).deletingLastPathComponent()))") }
            return ScanItem(id: url.path, url: url, name: url.lastPathComponent, detail: origin ?? String(localized: "Dans la corbeille"), size: measured.bytes, kind: .trash, date: added)
        }.sorted { $0.size > $1.size }
    }

    /// Taille d’un fichier ou d’un dossier ; un dossier en partie illisible compte dans les tailles sous-estimées.
    private static func measure(_ url: URL, _ c: Context) -> SizeMeasurement {
        // Un fichier isolé (ex. un .plist de préférences) : sa taille suffit, rien à parcourir.
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]), values.isDirectory == false {
            return SizeMeasurement(bytes: Int64(values.fileSize ?? 0), complete: true)
        }
        var complete = true
        defer { if !complete { c.issues.partialSizes += 1 } }
        guard let enumerator = c.manager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [],
            errorHandler: { _, _ in complete = false; return true }
        ) else {
            complete = false
            return SizeMeasurement(bytes: Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), complete: false)
        }
        var total: Int64 = 0
        while let fileURL = enumerator.nextObject() as? URL {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return SizeMeasurement(bytes: total, complete: complete)
    }

    private static func regularFiles(in roots: [URL], _ c: Context) -> [FileEntry] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var results: [FileEntry] = []
        for root in roots where c.manager.fileExists(atPath: root.path) {
            let issues = c.issues
            guard let enumerator = c.manager.enumerator(
                at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in issues.unreadableFolders += 1; return true }
            ) else {
                c.issues.unreadableFolders += 1
                continue
            }
            for case let url as URL in enumerator {
                c.progress.report(nil, String(localized: "\(results.count) fichiers parcourus · \(c.tilde(url.deletingLastPathComponent()))"))
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                results.append(FileEntry(url: url, size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate))
            }
        }
        return results
    }

    private static func modificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func creationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantFuture
    }

    /// Dernière ouverture selon Spotlight ; nil si macOS ne l’a pas enregistrée.
    private static func lastUsedDate(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    private static func sha256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            do {
                guard let data = try handle.read(upToCount: 1_048_576), !data.isEmpty else { break }
                hash.update(data: data)
            } catch {
                return nil
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
