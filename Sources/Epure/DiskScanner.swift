import CryptoKit
import Foundation

struct ScanItem: Identifiable, Sendable {
    let id: String
    let url: URL
    let name: String
    let detail: String
    let size: Int64
    let kind: Page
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
                items.append(ScanItem(id: child.path, url: child, name: child.lastPathComponent, detail: child.deletingLastPathComponent().path, size: measured.bytes, kind: .junk))
            }
        }
        items.sort { $0.size > $1.size }
        lines.append("CACHES \(formatter.string(fromByteCount: sum)) repérés\(partial ? " · mesure partielle, accès système limité" : "")")
        if items.isEmpty { lines.append("Aucun cache lisible trouvé.") }
    }

    private static func scanLargeFiles(home: URL, manager: FileManager, formatter: ByteCountFormatter, lines: inout [String], items: inout [ScanItem]) {
        let roots = ["Downloads", "Documents", "Desktop"].map { home.appendingPathComponent($0, isDirectory: true) }
        let threshold: Int64 = 512 * 1_024 * 1_024
        items = regularFiles(in: roots, manager: manager).compactMap { url, size in
            guard size >= threshold else { return nil }
            return ScanItem(id: url.path, url: url, name: url.lastPathComponent, detail: url.deletingLastPathComponent().path, size: size, kind: .largeFiles)
        }.sorted { $0.size > $1.size }
        lines.append("GROS FICHIERS \(items.count) fichiers de plus de 512 Mo")
        for item in items.prefix(20) { lines.append("  \(formatter.string(fromByteCount: item.size))  \(item.name)") }
    }

    private static func scanApps(home: URL, manager: FileManager, formatter: ByteCountFormatter, lines: inout [String], items: inout [ScanItem]) {
        let roots = [URL(fileURLWithPath: "/Applications", isDirectory: true), home.appendingPathComponent("Applications", isDirectory: true)]
        for root in roots {
            guard let apps = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey]) else { continue }
            for app in apps where app.pathExtension == "app" {
                let measured = measure(app, manager: manager)
                items.append(ScanItem(id: app.path, url: app, name: app.deletingPathExtension().lastPathComponent, detail: app.path, size: measured.bytes, kind: .apps))
            }
        }
        items.sort { $0.size > $1.size }
        lines.append("APPLICATIONS \(items.count) apps détectées · seuls les bundles app seront sélectionnés")
        for item in items.prefix(20) { lines.append("  \(formatter.string(fromByteCount: item.size))  \(item.name)") }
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
                let ordered = urls.sorted { $0.path < $1.path }
                for url in ordered.dropFirst() {
                    let size = group.first(where: { $0.url == url })?.size ?? 0
                    let original = ordered[0].lastPathComponent
                    duplicates.append(ScanItem(id: url.path, url: url, name: url.lastPathComponent, detail: "Doublon de \(original) · \(url.deletingLastPathComponent().path)", size: size, kind: .duplicates))
                }
            }
        }
        items = duplicates.sorted { $0.size > $1.size }
        lines.append("DOUBLONS \(items.count) copies identiques confirmées par SHA-256")
        lines.append("Fichiers analysés à partir de 10 Mo · une copie de chaque groupe est conservée.")
        for item in items.prefix(20) { lines.append("  \(formatter.string(fromByteCount: item.size))  \(item.name)") }
    }

    private static func scanStartup(home: URL, manager: FileManager, formatter: ByteCountFormatter, lines: inout [String], items: inout [ScanItem]) {
        let root = home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        let files = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        items = files.filter { $0.pathExtension == "plist" }.map { url in
            let size = ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return ScanItem(id: url.path, url: url, name: url.deletingPathExtension().lastPathComponent, detail: "Agent utilisateur · \(url.path)", size: Int64(size), kind: .startup)
        }
        lines.append("DÉMARRAGE \(items.count) agents utilisateur trouvés dans ~/Library/LaunchAgents")
        lines.append("Les agents système et éléments gérés par macOS restent hors périmètre.")
    }

    private static func scanBrowserCaches(home: URL, manager: FileManager, formatter: ByteCountFormatter, lines: inout [String], items: inout [ScanItem]) {
        let paths = [
            "Library/Caches/BraveSoftware", "Library/Caches/com.brave.Browser",
            "Library/Caches/com.operasoftware.Opera", "Library/Caches/Opera",
            "Library/Caches/Google/Chrome", "Library/Caches/com.google.Chrome",
            "Library/Caches/Firefox"
        ]
        for relative in paths {
            let url = home.appendingPathComponent(relative, isDirectory: true)
            guard manager.fileExists(atPath: url.path) else { continue }
            let measured = measure(url, manager: manager)
            items.append(ScanItem(id: url.path, url: url, name: url.lastPathComponent, detail: "Cache temporaire du navigateur · \(url.path)", size: measured.bytes, kind: .privacy))
        }
        items.sort { $0.size > $1.size }
        lines.append("CONFIDENTIALITÉ \(items.count) dossiers de cache navigateur trouvés")
        lines.append("Historique, cookies, mots de passe et sessions ne sont pas lus ni effacés.")
        for item in items { lines.append("  \(formatter.string(fromByteCount: item.size))  \(item.name)") }
    }

    private static func scanTrash(home: URL, manager: FileManager, formatter: ByteCountFormatter, lines: inout [String], items: inout [ScanItem]) {
        let root = home.appendingPathComponent(".Trash", isDirectory: true)
        guard let children = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
            lines.append("CORBEILLE accès refusé par macOS")
            return
        }
        items = children.map { url in
            let measured = measure(url, manager: manager)
            return ScanItem(id: url.path, url: url, name: url.lastPathComponent, detail: "Dans la corbeille · restaurable actuellement", size: measured.bytes, kind: .trash)
        }.sorted { $0.size > $1.size }
        let total = items.reduce(Int64(0)) { $0 + $1.size }
        lines.append("CORBEILLE \(items.count) éléments · \(formatter.string(fromByteCount: total))")
        lines.append("Le vidage définitif sera proposé séparément avec confirmation.")
    }

    private static func scanMaintenance(home: URL, manager: FileManager, formatter: ByteCountFormatter, lines: inout [String], items: inout [ScanItem]) {
        let root = home.appendingPathComponent("Library/Logs", isDirectory: true)
        let cutoff = Date().addingTimeInterval(-30 * 24 * 60 * 60)
        let files = regularFiles(in: [root], manager: manager)
        for (url, size) in files {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                  let modified = values.contentModificationDate, modified < cutoff, size >= 20 * 1_024 * 1_024 else { continue }
            items.append(ScanItem(id: url.path, url: url, name: url.lastPathComponent, detail: "Journal de plus de 30 jours · \(url.deletingLastPathComponent().path)", size: size, kind: .tools))
        }
        items.sort { $0.size > $1.size }
        lines.append("MAINTENANCE \(items.count) journaux anciens de plus de 20 Mo")
        lines.append("Les fichiers journaux sélectionnés seront déplacés vers la corbeille.")
        for item in items.prefix(20) { lines.append("  \(formatter.string(fromByteCount: item.size))  \(item.name)") }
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
