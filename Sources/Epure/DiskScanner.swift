import CoreServices
import CryptoKit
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
    /// Fichiers liés déplacés avec l’élément principal, sauf ceux décochés.
    var related: [RelatedFile] = []
}

struct DiskScanReport: Sendable {
    let lines: [String]
    let items: [ScanItem]
    let free: String
    let used: String
    let total: String
    let usedFraction: Double
}

struct ScanOptions: Sendable {
    var largeFileMegabytes = 512
    var duplicateMegabytes = 10

    var largeFileThreshold: Int64 { Int64(largeFileMegabytes) * 1_048_576 }
    var duplicateThreshold: Int64 { Int64(duplicateMegabytes) * 1_048_576 }
}

/// « 512 Mo », « 2 Go »…
func thresholdLabel(_ megabytes: Int) -> String {
    megabytes >= 1_024 && megabytes % 1_024 == 0 ? "\(megabytes / 1_024) Go" : "\(megabytes) Mo"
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

    /// L’aperçu enchaîne plusieurs scans : chacun occupe une part de la barre.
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

    private struct Context {
        let home: URL
        let manager: FileManager
        let formatter: ByteCountFormatter
        let options: ScanOptions
        let progress: ScanProgress

        func bytes(_ value: Int64) -> String { formatter.string(fromByteCount: value) }

        func tilde(_ url: URL) -> String {
            let path = url.path
            return path.hasPrefix(home.path) ? "~" + path.dropFirst(home.path.count) : path
        }

        var userFolders: [URL] {
            ["Downloads", "Documents", "Desktop"].map { home.appendingPathComponent($0, isDirectory: true) }
        }
    }

    private typealias Step = (Context, inout [String]) -> [ScanItem]

    static func run(_ page: Page, options: ScanOptions, progress: ScanProgress) -> DiskScanReport {
        let manager = FileManager.default
        let home = manager.homeDirectoryForCurrentUser
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        var lines: [String] = []
        var items: [ScanItem] = []
        var freeText = "—"
        var usedText = "—"
        var totalText = "—"
        var usedFraction = 0.0

        if let attributes = try? manager.attributesOfFileSystem(forPath: home.path),
           let free = attributes[.systemFreeSize] as? NSNumber,
           let total = attributes[.systemSize] as? NSNumber {
            let used = max(0, total.int64Value - free.int64Value)
            freeText = formatter.string(fromByteCount: free.int64Value)
            usedText = formatter.string(fromByteCount: used)
            totalText = formatter.string(fromByteCount: total.int64Value)
            usedFraction = total.int64Value > 0 ? Double(used) / Double(total.int64Value) : 0
            lines.append("STOCKAGE libre \(freeText) · utilisé \(usedText) · total \(totalText)")
        }

        let context = Context(home: home, manager: manager, formatter: formatter, options: options, progress: progress)
        let steps: [Step] = switch page {
        case .overview: [scanCaches, scanLargeFiles, scanTrash]
        case .junk: [scanCaches]
        case .largeFiles: [scanLargeFiles]
        case .apps: [scanApps]
        case .duplicates: [scanDuplicates]
        case .startup: [scanStartup]
        case .privacy: [scanBrowserCaches]
        case .trash: [scanTrash]
        case .tools: [scanMaintenance]
        }
        for (index, step) in steps.enumerated() {
            progress.beginPhase(index, of: steps.count)
            items += step(context, &lines)
        }

        return DiskScanReport(lines: lines, items: items, free: freeText, used: usedText, total: totalText, usedFraction: usedFraction)
    }

    private static func scanCaches(_ c: Context, _ lines: inout [String]) -> [ScanItem] {
        let roots = [c.home.appendingPathComponent("Library/Caches"), c.home.appendingPathComponent(".cache")]
        var directories: [URL] = []
        var partial = false
        for root in roots {
            guard let children = try? c.manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
                partial = true
                continue
            }
            directories += children.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        }
        var found: [ScanItem] = []
        var sum: Int64 = 0
        for (index, directory) in directories.enumerated() {
            c.progress.report(Double(index) / Double(directories.count), "Caches · \(directory.lastPathComponent)")
            let measured = measure(directory, manager: c.manager)
            sum += measured.bytes
            partial = partial || !measured.complete
            found.append(ScanItem(id: directory.path, url: directory, name: directory.lastPathComponent, detail: c.tilde(directory.deletingLastPathComponent()), size: measured.bytes, kind: .junk, date: modificationDate(directory)))
        }
        lines.append("CACHES \(c.bytes(sum)) repérés\(partial ? " · mesure partielle, accès système limité" : "")")
        if found.isEmpty { lines.append("Aucun cache lisible trouvé.") }
        return found.sorted { $0.size > $1.size }
    }

    private static func scanLargeFiles(_ c: Context, _ lines: inout [String]) -> [ScanItem] {
        let threshold = c.options.largeFileThreshold
        let found = regularFiles(in: c.userFolders, c).filter { $0.size >= threshold }.map { entry in
            ScanItem(id: entry.url.path, url: entry.url, name: entry.url.lastPathComponent, detail: c.tilde(entry.url.deletingLastPathComponent()), size: entry.size, kind: .largeFiles, date: entry.modified)
        }.sorted { $0.size > $1.size }
        lines.append("GROS FICHIERS \(found.count) fichiers d’au moins \(thresholdLabel(c.options.largeFileMegabytes))")
        for item in found.prefix(20) { lines.append("  \(c.bytes(item.size))  \(item.name)") }
        return found
    }

    private static func scanApps(_ c: Context, _ lines: inout [String]) -> [ScanItem] {
        let roots = [URL(fileURLWithPath: "/Applications", isDirectory: true), c.home.appendingPathComponent("Applications", isDirectory: true)]
        let library = c.home.appendingPathComponent("Library", isDirectory: true)
        let bundles = roots.flatMap { root in
            ((try? c.manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "app" }
        }
        var found: [ScanItem] = []
        for (index, app) in bundles.enumerated() {
            let name = app.deletingPathExtension().lastPathComponent
            c.progress.report(Double(index) / Double(bundles.count), "Applications · \(name)")
            let bundleID = Bundle(url: app)?.bundleIdentifier
            // Les apps Apple sont protégées par macOS : on ne les propose pas.
            if let bundleID, bundleID.hasPrefix("com.apple.") { continue }
            let related = leftovers(name: name, bundleID: bundleID, library: library, manager: c.manager)
                .map { RelatedFile(url: $0, size: measure($0, manager: c.manager).bytes) }
                .sorted { $0.size > $1.size }
            let appSize = measure(app, manager: c.manager).bytes
            let total = related.reduce(appSize) { $0 + $1.size }
            found.append(ScanItem(id: app.path, url: app, name: name, detail: c.tilde(app), size: total, kind: .apps, date: lastUsedDate(app), related: related))
        }
        found.sort { $0.size > $1.size }
        lines.append("APPLICATIONS \(found.count) apps tierces · l’app et ses fichiers associés cochés partent ensemble")
        for item in found.prefix(20) {
            lines.append("  \(c.bytes(item.size))  \(item.name)")
            for file in item.related { lines.append("      + \(c.tilde(file.url))  \(c.bytes(file.size))") }
        }
        return found
    }

    /// Emplacements standard où une app laisse ses données. Correspondance exacte uniquement.
    private static func leftovers(name: String, bundleID: String?, library: URL, manager: FileManager) -> [URL] {
        var relatives = ["Application Support/\(name)", "Logs/\(name)"]
        if let id = bundleID, !id.isEmpty {
            relatives += [
                "Application Support/\(id)", "Caches/\(id)", "Preferences/\(id).plist",
                "Containers/\(id)", "Saved Application State/\(id).savedState",
                "HTTPStorages/\(id)", "WebKit/\(id)", "Logs/\(id)"
            ]
        }
        return relatives
            .map { library.appendingPathComponent($0) }
            .filter { manager.fileExists(atPath: $0.path) }
    }

    private static func scanDuplicates(_ c: Context, _ lines: inout [String]) -> [ScanItem] {
        let candidates = regularFiles(in: c.userFolders, c).filter { $0.size >= c.options.duplicateThreshold }
        let groups = Dictionary(grouping: candidates, by: \.size).values.filter { $0.count > 1 }
        let toHash = groups.reduce(0) { $0 + $1.count }
        var hashed = 0
        var duplicates: [ScanItem] = []
        for group in groups {
            var byHash: [String: [FileEntry]] = [:]
            for entry in group {
                c.progress.report(Double(hashed) / Double(toHash), "Empreintes \(hashed + 1)/\(toHash) · \(entry.url.lastPathComponent)")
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
                    duplicates.append(ScanItem(id: entry.url.path, url: entry.url, name: entry.url.lastPathComponent, detail: "\(c.tilde(entry.url.deletingLastPathComponent())) · original conservé : \(original)", size: entry.size, kind: .duplicates, date: entry.modified))
                }
            }
        }
        duplicates.sort { $0.size > $1.size }
        lines.append("DOUBLONS \(duplicates.count) copies identiques confirmées par SHA-256")
        lines.append("Fichiers analysés à partir de \(thresholdLabel(c.options.duplicateMegabytes)) · le plus ancien de chaque groupe est conservé.")
        for item in duplicates.prefix(20) { lines.append("  \(c.bytes(item.size))  \(item.name)") }
        return duplicates
    }

    private static func scanStartup(_ c: Context, _ lines: inout [String]) -> [ScanItem] {
        let root = c.home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        let files = (try? c.manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let found = files.filter { $0.pathExtension == "plist" }.map { url in
            let size = ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return ScanItem(id: url.path, url: url, name: url.deletingPathExtension().lastPathComponent, detail: "Agent utilisateur · \(c.tilde(url))", size: Int64(size), kind: .startup, date: modificationDate(url))
        }
        lines.append("DÉMARRAGE \(found.count) agents utilisateur trouvés dans ~/Library/LaunchAgents")
        lines.append("Un agent mis à la corbeille est d’abord arrêté. Les agents système restent hors périmètre.")
        return found
    }

    private static func scanBrowserCaches(_ c: Context, _ lines: inout [String]) -> [ScanItem] {
        let paths = [
            "Library/Caches/BraveSoftware", "Library/Caches/com.brave.Browser",
            "Library/Caches/com.operasoftware.Opera", "Library/Caches/Opera",
            "Library/Caches/Google/Chrome", "Library/Caches/com.google.Chrome",
            "Library/Caches/Firefox"
        ]
        var found: [ScanItem] = []
        for (index, relative) in paths.enumerated() {
            let url = c.home.appendingPathComponent(relative, isDirectory: true)
            guard c.manager.fileExists(atPath: url.path) else { continue }
            c.progress.report(Double(index) / Double(paths.count), "Navigateurs · \(url.lastPathComponent)")
            let measured = measure(url, manager: c.manager)
            found.append(ScanItem(id: url.path, url: url, name: url.lastPathComponent, detail: "Cache temporaire du navigateur · \(c.tilde(url))", size: measured.bytes, kind: .privacy, date: modificationDate(url)))
        }
        found.sort { $0.size > $1.size }
        lines.append("CONFIDENTIALITÉ \(found.count) dossiers de cache navigateur trouvés")
        lines.append("Historique, cookies, mots de passe et sessions ne sont pas lus ni effacés.")
        for item in found { lines.append("  \(c.bytes(item.size))  \(item.name)") }
        return found
    }

    private static func scanTrash(_ c: Context, _ lines: inout [String]) -> [ScanItem] {
        let root = c.home.appendingPathComponent(".Trash", isDirectory: true)
        guard let children = try? c.manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.addedToDirectoryDateKey]) else {
            lines.append("CORBEILLE accès refusé par macOS")
            return []
        }
        let found = children.enumerated().map { index, url in
            c.progress.report(Double(index) / Double(children.count), "Corbeille · \(url.lastPathComponent)")
            let measured = measure(url, manager: c.manager)
            let added = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
            return ScanItem(id: url.path, url: url, name: url.lastPathComponent, detail: "Dans la corbeille · restaurable actuellement", size: measured.bytes, kind: .trash, date: added)
        }.sorted { $0.size > $1.size }
        let total = found.reduce(Int64(0)) { $0 + $1.size }
        lines.append("CORBEILLE \(found.count) éléments · \(c.bytes(total))")
        lines.append("Le vidage définitif sera proposé séparément avec confirmation.")
        return found
    }

    private static func scanMaintenance(_ c: Context, _ lines: inout [String]) -> [ScanItem] {
        let root = c.home.appendingPathComponent("Library/Logs", isDirectory: true)
        let cutoff = Date().addingTimeInterval(-30 * 24 * 60 * 60)
        let found = regularFiles(in: [root], c).filter { entry in
            guard let modified = entry.modified else { return false }
            return modified < cutoff && entry.size >= 20 * 1_048_576
        }.map { entry in
            ScanItem(id: entry.url.path, url: entry.url, name: entry.url.lastPathComponent, detail: "Journal de plus de 30 jours · \(c.tilde(entry.url.deletingLastPathComponent()))", size: entry.size, kind: .tools, date: entry.modified)
        }.sorted { $0.size > $1.size }
        lines.append("MAINTENANCE \(found.count) journaux anciens de plus de 20 Mo")
        lines.append("Les fichiers journaux sélectionnés seront déplacés vers la corbeille.")
        for item in found.prefix(20) { lines.append("  \(c.bytes(item.size))  \(item.name)") }
        return found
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
            guard let enumerator = c.manager.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in enumerator {
                c.progress.report(nil, "\(results.count) fichiers parcourus · \(c.tilde(url.deletingLastPathComponent()))")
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
