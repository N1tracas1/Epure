import CryptoKit
import Foundation

struct ScanItem: Identifiable, Sendable {
    let id: String
    let url: URL
    let name: String
    let detail: String
    let size: Int64
    let kind: Page
    /// Fichiers liés (préférences, caches d’une app…) déplacés avec l’élément principal.
    var extraURLs: [URL] = []
}

struct DiskScanReport: Sendable {
    let lines: [String]
    let items: [ScanItem]
    let free: String
    let used: String
    let total: String
    let usedFraction: Double
}

enum DiskScanner {
    private struct SizeMeasurement {
        let bytes: Int64
        let complete: Bool
    }

    static func run(_ page: Page) -> DiskScanReport {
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

        switch page {
        case .overview:
            scanCaches(home: home, manager: manager, formatter: formatter, lines: &lines, items: &items)
            scanLargeFiles(home: home, manager: manager, formatter: formatter, lines: &lines, items: &items)
            scanTrash(home: home, manager: manager, formatter: formatter, lines: &lines, items: &items)
        case .junk:
            scanCaches(home: home, manager: manager, formatter: formatter, lines: &lines, items: &items)
        case .largeFiles:
            scanLargeFiles(home: home, manager: manager, formatter: formatter, lines: &lines, items: &items)
        case .apps:
            scanApps(home: home, manager: manager, formatter: formatter, lines: &lines, items: &items)
        case .duplicates:
            scanDuplicates(home: home, manager: manager, formatter: formatter, lines: &lines, items: &items)
        case .startup:
            scanStartup(home: home, manager: manager, formatter: formatter, lines: &lines, items: &items)
        case .privacy:
            scanBrowserCaches(home: home, manager: manager, formatter: formatter, lines: &lines, items: &items)
        case .trash:
            scanTrash(home: home, manager: manager, formatter: formatter, lines: &lines, items: &items)
        case .tools:
            scanMaintenance(home: home, manager: manager, formatter: formatter, lines: &lines, items: &items)
        }

        return DiskScanReport(lines: lines, items: items, free: freeText, used: usedText, total: totalText, usedFraction: usedFraction)
    }

    private static func scanCaches(home: URL, manager: FileManager, formatter: ByteCountFormatter, lines: inout [String], items: inout [ScanItem]) {
        let roots = [home.appendingPathComponent("Library/Caches"), home.appendingPathComponent(".cache")]
        var found: [ScanItem] = []
        var sum: Int64 = 0
        var partial = false
        for root in roots {
            guard let children = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
                partial = true
                continue
            }
            for child in children {
                guard let values = try? child.resourceValues(forKeys: [.isDirectoryKey]), values.isDirectory == true else { continue }
                let measured = measure(child, manager: manager)
                sum += measured.bytes
                partial = partial || !measured.complete
                found.append(ScanItem(id: child.path, url: child, name: child.lastPathComponent, detail: child.deletingLastPathComponent().path, size: measured.bytes, kind: .junk))
            }
        }
        items += found.sorted { $0.size > $1.size }
        lines.append("CACHES \(formatter.string(fromByteCount: sum)) repérés\(partial ? " · mesure partielle, accès système limité" : "")")
        if found.isEmpty { lines.append("Aucun cache lisible trouvé.") }
    }

    private static func scanLargeFiles(home: URL, manager: FileManager, formatter: ByteCountFormatter, lines: inout [String], items: inout [ScanItem]) {
        let roots = ["Downloads", "Documents", "Desktop"].map { home.appendingPathComponent($0, isDirectory: true) }
        let threshold: Int64 = 512 * 1_024 * 1_024
        let found = regularFiles(in: roots, manager: manager).compactMap { url, size -> ScanItem? in
            guard size >= threshold else { return nil }
            return ScanItem(id: url.path, url: url, name: url.lastPathComponent, detail: url.deletingLastPathComponent().path, size: size, kind: .largeFiles)
        }.sorted { $0.size > $1.size }
        items += found
        lines.append("GROS FICHIERS \(found.count) fichiers de plus de 512 Mo")
        for item in found.prefix(20) { lines.append("  \(formatter.string(fromByteCount: item.size))  \(item.name)") }
    }

    private static func scanApps(home: URL, manager: FileManager, formatter: ByteCountFormatter, lines: inout [String], items: inout [ScanItem]) {
        let roots = [URL(fileURLWithPath: "/Applications", isDirectory: true), home.appendingPathComponent("Applications", isDirectory: true)]
        let library = home.appendingPathComponent("Library", isDirectory: true)
        var found: [ScanItem] = []
        for root in roots {
            guard let apps = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey]) else { continue }
            for app in apps where app.pathExtension == "app" {
                let bundleID = Bundle(url: app)?.bundleIdentifier
                // Les apps Apple sont protégées par macOS : on ne les propose pas.
                if let bundleID, bundleID.hasPrefix("com.apple.") { continue }
                let name = app.deletingPathExtension().lastPathComponent
                let related = leftovers(name: name, bundleID: bundleID, library: library, manager: manager)
                let appSize = measure(app, manager: manager).bytes
                let relatedSize = related.reduce(Int64(0)) { $0 + measure($1, manager: manager).bytes }
                let detail = related.isEmpty
                    ? app.path
                    : "\(app.path) · + \(related.count) élément(s) associé(s), \(formatter.string(fromByteCount: relatedSize))"
                found.append(ScanItem(id: app.path, url: app, name: name, detail: detail, size: appSize + relatedSize, kind: .apps, extraURLs: related))
            }
        }
        found.sort { $0.size > $1.size }
        items += found
        lines.append("APPLICATIONS \(found.count) apps détectées · l’app et ses fichiers associés dans ~/Library partent ensemble")
        for item in found.prefix(20) {
            lines.append("  \(formatter.string(fromByteCount: item.size))  \(item.name)")
            for url in item.extraURLs { lines.append("      + \(url.path.replacingOccurrences(of: home.path, with: "~"))") }
        }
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

    private static func scanDuplicates(home: URL, manager: FileManager, formatter: ByteCountFormatter, lines: inout [String], items: inout [ScanItem]) {
        let roots = ["Downloads", "Documents", "Desktop"].map { home.appendingPathComponent($0, isDirectory: true) }
        let candidates = regularFiles(in: roots, manager: manager).filter { $0.size >= 10 * 1_024 * 1_024 }
        let groups = Dictionary(grouping: candidates, by: \.size).values.filter { $0.count > 1 }
        var duplicates: [ScanItem] = []
        for group in groups {
            var byHash: [String: [URL]] = [:]
            for (url, _) in group {
                guard let hash = sha256(url) else { continue }
                byHash[hash, default: []].append(url)
            }
            for urls in byHash.values where urls.count > 1 {
                // On conserve le fichier le plus ancien ; à égalité, celui au chemin le plus court.
                let ordered = urls.sorted { a, b in
                    let dateA = creationDate(a), dateB = creationDate(b)
                    if dateA != dateB { return dateA < dateB }
                    return a.path.count < b.path.count
                }
                let original = ordered[0].path.replacingOccurrences(of: home.path, with: "~")
                for url in ordered.dropFirst() {
                    let size = group.first(where: { $0.url == url })?.size ?? 0
                    duplicates.append(ScanItem(id: url.path, url: url, name: url.lastPathComponent, detail: "\(url.deletingLastPathComponent().path) · original conservé : \(original)", size: size, kind: .duplicates))
                }
            }
        }
        duplicates.sort { $0.size > $1.size }
        items += duplicates
        lines.append("DOUBLONS \(duplicates.count) copies identiques confirmées par SHA-256")
        lines.append("Fichiers analysés à partir de 10 Mo · le plus ancien de chaque groupe est conservé.")
        for item in duplicates.prefix(20) { lines.append("  \(formatter.string(fromByteCount: item.size))  \(item.name)") }
    }

    private static func creationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantFuture
    }

    private static func scanStartup(home: URL, manager: FileManager, formatter: ByteCountFormatter, lines: inout [String], items: inout [ScanItem]) {
        let root = home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        let files = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let found = files.filter { $0.pathExtension == "plist" }.map { url in
            let size = ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return ScanItem(id: url.path, url: url, name: url.deletingPathExtension().lastPathComponent, detail: "Agent utilisateur · \(url.path)", size: Int64(size), kind: .startup)
        }
        items += found
        lines.append("DÉMARRAGE \(found.count) agents utilisateur trouvés dans ~/Library/LaunchAgents")
        lines.append("Un agent mis à la corbeille est d’abord arrêté. Les agents système restent hors périmètre.")
    }

    private static func scanBrowserCaches(home: URL, manager: FileManager, formatter: ByteCountFormatter, lines: inout [String], items: inout [ScanItem]) {
        let paths = [
            "Library/Caches/BraveSoftware", "Library/Caches/com.brave.Browser",
            "Library/Caches/com.operasoftware.Opera", "Library/Caches/Opera",
            "Library/Caches/Google/Chrome", "Library/Caches/com.google.Chrome",
            "Library/Caches/Firefox"
        ]
        var found: [ScanItem] = []
        for relative in paths {
            let url = home.appendingPathComponent(relative, isDirectory: true)
            guard manager.fileExists(atPath: url.path) else { continue }
            let measured = measure(url, manager: manager)
            found.append(ScanItem(id: url.path, url: url, name: url.lastPathComponent, detail: "Cache temporaire du navigateur · \(url.path)", size: measured.bytes, kind: .privacy))
        }
        found.sort { $0.size > $1.size }
        items += found
        lines.append("CONFIDENTIALITÉ \(found.count) dossiers de cache navigateur trouvés")
        lines.append("Historique, cookies, mots de passe et sessions ne sont pas lus ni effacés.")
        for item in found { lines.append("  \(formatter.string(fromByteCount: item.size))  \(item.name)") }
    }

    private static func scanTrash(home: URL, manager: FileManager, formatter: ByteCountFormatter, lines: inout [String], items: inout [ScanItem]) {
        let root = home.appendingPathComponent(".Trash", isDirectory: true)
        guard let children = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
            lines.append("CORBEILLE accès refusé par macOS")
            return
        }
        let found = children.map { url in
            let measured = measure(url, manager: manager)
            return ScanItem(id: url.path, url: url, name: url.lastPathComponent, detail: "Dans la corbeille · restaurable actuellement", size: measured.bytes, kind: .trash)
        }.sorted { $0.size > $1.size }
        items += found
        let total = found.reduce(Int64(0)) { $0 + $1.size }
        lines.append("CORBEILLE \(found.count) éléments · \(formatter.string(fromByteCount: total))")
        lines.append("Le vidage définitif sera proposé séparément avec confirmation.")
    }

    private static func scanMaintenance(home: URL, manager: FileManager, formatter: ByteCountFormatter, lines: inout [String], items: inout [ScanItem]) {
        let root = home.appendingPathComponent("Library/Logs", isDirectory: true)
        let cutoff = Date().addingTimeInterval(-30 * 24 * 60 * 60)
        let files = regularFiles(in: [root], manager: manager)
        var found: [ScanItem] = []
        for (url, size) in files {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                  let modified = values.contentModificationDate, modified < cutoff, size >= 20 * 1_024 * 1_024 else { continue }
            found.append(ScanItem(id: url.path, url: url, name: url.lastPathComponent, detail: "Journal de plus de 30 jours · \(url.deletingLastPathComponent().path)", size: size, kind: .tools))
        }
        found.sort { $0.size > $1.size }
        items += found
        lines.append("MAINTENANCE \(found.count) journaux anciens de plus de 20 Mo")
        lines.append("Les fichiers journaux sélectionnés seront déplacés vers la corbeille.")
        for item in found.prefix(20) { lines.append("  \(formatter.string(fromByteCount: item.size))  \(item.name)") }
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
        return SizeMeasurement(bytes: total, complete: complete)
    }

    private static func regularFiles(in roots: [URL], manager: FileManager) -> [(url: URL, size: Int64)] {
        var results: [(URL, Int64)] = []
        for root in roots where manager.fileExists(atPath: root.path) {
            guard let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else { continue }
                results.append((url, Int64(values.fileSize ?? 0)))
            }
        }
        return results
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
