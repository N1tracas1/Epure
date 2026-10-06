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
        case .home: [scanCaches, scanOldLogs, scanLargeFiles, scanTrash]
        case .junk: [scanCaches, scanOldLogs]
        case .largeFiles: [scanLargeFiles]
        case .duplicates: [scanDuplicates]
        case .apps: [scanApps]
        case .startup: [scanStartup]
        case .trash: [scanTrash]
        case .performance, .security, .mail: []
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
        let trashRoot = context.home.appendingPathComponent(".Trash", isDirectory: true)
        let denied = (try? manager.contentsOfDirectory(atPath: trashRoot.path)) == nil
        return DiskScanReport(items: items, notes: notes, trashListingDenied: denied)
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
        return found.sorted { $0.size > $1.size }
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

    private static func scanApps(_ c: Context, _ notes: inout [String]) -> [ScanItem] {
        let roots = [URL(fileURLWithPath: "/Applications", isDirectory: true), c.home.appendingPathComponent("Applications", isDirectory: true)]
        let library = c.home.appendingPathComponent("Library", isDirectory: true)
        let bundles = roots.flatMap { root -> [URL] in
            guard let children = try? c.manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
                if c.manager.fileExists(atPath: root.path) { c.issues.unreadableFolders += 1 }
                return []
            }
            return children.filter { $0.pathExtension == "app" }
        }
        var found: [ScanItem] = []
        for (index, app) in bundles.enumerated() {
            let name = app.deletingPathExtension().lastPathComponent
            c.progress.report(Double(index) / Double(bundles.count), String(localized: "Applications · \(name)"))
            let bundleID = Bundle(url: app)?.bundleIdentifier
            // Les apps Apple sont protégées par macOS : on ne les propose pas. On vérifie la signature,
            // pas seulement l’identifiant déclaré, qu’une autre app pourrait imiter pour se cacher.
            if let bundleID, bundleID.hasPrefix("com.apple."), isSignedByApple(app) { continue }
            let related = leftovers(name: name, bundleID: bundleID, library: library, manager: c.manager)
                .map { RelatedFile(url: $0, size: measure($0, c).bytes) }
                .sorted { $0.size > $1.size }
            let appSize = measure(app, c).bytes
            let total = related.reduce(appSize) { $0 + $1.size }
            found.append(ScanItem(id: app.path, url: app, name: name, detail: c.tilde(app), size: total, kind: .apps, date: lastUsedDate(app), related: related))
        }
        return found.sorted { $0.size > $1.size }
    }

    /// Emplacements standard où une app laisse ses données. Correspondance exacte uniquement.
    /// Le nom et l’identifiant viennent de l’app elle-même : on refuse tout ce qui pourrait sortir du dossier
    /// prévu (« .. », « / »), sinon une app piégée pourrait désigner ~/Documents comme « fichier lié ».
    static func leftovers(name: String, bundleID: String?, library: URL, manager: FileManager) -> [URL] {
        var candidates: [(folder: String, item: String)] = []
        if isSafeComponent(name) {
            candidates += [("Application Support", name), ("Logs", name)]
        }
        if let id = bundleID, id.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil, !id.contains("..") {
            candidates += [
                ("Application Support", id), ("Caches", id), ("Preferences", "\(id).plist"),
                ("Containers", id), ("Saved Application State", "\(id).savedState"),
                ("HTTPStorages", id), ("WebKit", id), ("Logs", id)
            ]
        }
        return candidates.compactMap { candidate -> URL? in
            let parent = library.appendingPathComponent(candidate.folder, isDirectory: true).standardizedFileURL
            let url = parent.appendingPathComponent(candidate.item).standardizedFileURL
            guard url.deletingLastPathComponent().path == parent.path, manager.fileExists(atPath: url.path) else { return nil }
            return url
        }
    }

    private static func isSafeComponent(_ text: String) -> Bool {
        !text.isEmpty && !text.hasPrefix(".") && !text.contains("/") && !text.contains("..")
    }

    private static func isSignedByApple(_ app: URL) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), requirement) == errSecSuccess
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
        let root = c.home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        let files: [URL]
        do {
            files = try c.manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])
        } catch {
            if c.manager.fileExists(atPath: root.path) { c.issues.unreadableFolders += 1 }
            files = []
        }
        return files.filter { $0.pathExtension == "plist" }.map { url in
            let size = ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return ScanItem(id: url.path, url: url, name: url.deletingPathExtension().lastPathComponent, detail: c.tilde(url), size: Int64(size), kind: .startup, date: modificationDate(url))
        }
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

    private static func measure(_ url: URL, _ c: Context) -> SizeMeasurement {
        let result = measure(url, manager: c.manager)
        if !result.complete { c.issues.partialSizes += 1 }
        return result
    }

    private static func measure(_ url: URL, manager: FileManager) -> SizeMeasurement {
        var complete = true
        guard let enumerator = manager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [],
            errorHandler: { _, _ in complete = false; return true }
        ) else {
            let size = ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return SizeMeasurement(bytes: Int64(size), complete: false)
        }
        var total: Int64 = 0
        while let fileURL = enumerator.nextObject() as? URL {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        // Un fichier isolé (ex. un .plist de préférences) n’a pas de contenu à énumérer.
        if total == 0, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            total = Int64(size)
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
    private static func lastUsedDate(_ app: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, app as CFURL) else { return nil }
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
