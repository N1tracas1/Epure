import AppKit
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    enum Pending: Identifiable {
        case moveToTrash(Page)
        case cleanJunk
        case emptyTrash
        case quitApp(pid: Int32, name: String)

        var id: String {
            switch self {
            case .moveToTrash(let page): "trash-\(page.rawValue)"
            case .cleanJunk: "clean-junk"
            case .emptyTrash: "empty-trash"
            case .quitApp(let pid, _): "quit-\(pid)"
            }
        }

        var title: String {
            switch self {
            case .moveToTrash(.apps): "Désinstaller les applications sélectionnées ?"
            case .moveToTrash: "Mettre la sélection à la corbeille ?"
            case .cleanJunk: "Nettoyer les fichiers inutiles ?"
            case .emptyTrash: "Vider la corbeille ?"
            case .quitApp(_, let name): "Quitter \(name) ?"
            }
        }

        var confirmTitle: String {
            switch self {
            case .moveToTrash(.apps): "Désinstaller"
            case .moveToTrash, .cleanJunk: "Mettre à la corbeille"
            case .emptyTrash: "Vider la corbeille"
            case .quitApp: "Quitter"
            }
        }
    }

    struct Notice {
        let text: String
        var isError = false
        var offerEmptyTrash = false
    }

    @Published var page: Page = .home {
        didSet { if page != oldValue { scanIfNeeded(page) } }
    }
    @Published private(set) var results: [Page: [ScanItem]] = [:]
    @Published private(set) var scanningPage: Page?
    @Published private(set) var progressFraction: Double?
    @Published private(set) var progressMessage = ""
    @Published private(set) var disk: DiskSpace? = DiskScanner.diskSpace()
    @Published private(set) var homeScanned = false
    @Published var selections: [Page: Set<String>] = [:]
    @Published var excludedRelatedIDs: Set<String> = []
    @Published var expandedItemIDs: Set<String> = []
    @Published var pending: Pending?
    @Published var notice: Notice?

    private static let sortKey = "fr.epure.sort-order"
    private static let largeFileKey = "fr.epure.large-file-mb"
    private static let duplicateKey = "fr.epure.duplicate-mb"
    static let largeFilePresets = [100, 250, 512, 1_024, 2_048, 5_120]
    static let duplicatePresets = [1, 5, 10, 50, 100, 500]

    @Published var sortOrder = SortOrder(rawValue: UserDefaults.standard.string(forKey: AppModel.sortKey) ?? "") ?? .size {
        didSet { UserDefaults.standard.set(sortOrder.rawValue, forKey: Self.sortKey) }
    }
    @Published var largeFileMegabytes = UserDefaults.standard.object(forKey: AppModel.largeFileKey) as? Int ?? 512 {
        didSet {
            UserDefaults.standard.set(largeFileMegabytes, forKey: Self.largeFileKey)
            if largeFileMegabytes != oldValue, results[.largeFiles] != nil { scan(.largeFiles) }
        }
    }
    @Published var duplicateMegabytes = UserDefaults.standard.object(forKey: AppModel.duplicateKey) as? Int ?? 10 {
        didSet {
            UserDefaults.standard.set(duplicateMegabytes, forKey: Self.duplicateKey)
            if duplicateMegabytes != oldValue, results[.duplicates] != nil { scan(.duplicates) }
        }
    }

    var isScanning: Bool { scanningPage != nil }

    // MARK: - Analyse

    func scanIfNeeded(_ target: Page) {
        guard target != .home, target != .performance, results[target] == nil, !isScanning else { return }
        scan(target)
    }

    func scan(_ target: Page) {
        guard !isScanning else { return }
        scanningPage = target
        progressFraction = nil
        progressMessage = "Préparation…"
        expandedItemIDs.removeAll()
        let options = ScanOptions(largeFileMegabytes: largeFileMegabytes, duplicateMegabytes: duplicateMegabytes)
        let progress = ScanProgress { fraction, message in
            Task { @MainActor in
                // Une mise à jour tardive ne doit pas réafficher la progression après la fin.
                guard self.isScanning else { return }
                self.progressFraction = fraction
                self.progressMessage = message
            }
        }
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                DiskScanner.run(target, options: options, progress: progress)
            }.value
            let pages: [Page] = target == .home ? [.junk, .largeFiles, .trash] : [target]
            for page in pages {
                let found = report.items.filter { $0.kind == page }
                results[page] = found
                selections[page] = Set(found.filter(\.recommended).map(\.id))
            }
            if target == .home { homeScanned = true }
            disk = DiskScanner.diskSpace()
            scanningPage = nil
            if let note = report.notes.first { notice = Notice(text: note, isError: true) }
        }
    }

    // MARK: - Résultats

    func items(for page: Page) -> [ScanItem] {
        let found = results[page] ?? []
        switch sortOrder {
        case .size:
            return found.sorted { effectiveSize($0) > effectiveSize($1) }
        case .name:
            return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .date:
            // Les plus anciens d’abord : ce sont les meilleurs candidats au ménage.
            return found.sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
        }
    }

    func totalSize(_ page: Page) -> Int64 {
        (results[page] ?? []).reduce(0) { $0 + $1.size }
    }

    func badge(for page: Page) -> Text? {
        guard page != .home, page != .performance, let found = results[page], !found.isEmpty else { return nil }
        return page == .apps || page == .startup ? Text("\(found.count)") : Text(formatBytes(totalSize(page)))
    }

    // MARK: - Sélection

    func isSelected(_ item: ScanItem) -> Bool { selections[item.kind, default: []].contains(item.id) }

    func toggle(_ item: ScanItem) {
        if isSelected(item) { selections[item.kind, default: []].remove(item.id) }
        else { selections[item.kind, default: []].insert(item.id) }
    }

    func selectedItems(_ page: Page) -> [ScanItem] {
        (results[page] ?? []).filter(isSelected)
    }

    func selectedSize(_ page: Page) -> Int64 {
        selectedItems(page).reduce(0) { $0 + effectiveSize($1) }
    }

    func allSelected(_ page: Page) -> Bool {
        let found = results[page] ?? []
        return !found.isEmpty && selections[page, default: []].count == found.count
    }

    func toggleAll(_ page: Page) {
        selections[page] = allSelected(page) ? [] : Set((results[page] ?? []).map(\.id))
    }

    func includedRelated(_ item: ScanItem) -> [RelatedFile] {
        item.related.filter { !excludedRelatedIDs.contains($0.id) }
    }

    /// Taille réellement libérée : les fichiers associés décochés ne comptent pas.
    func effectiveSize(_ item: ScanItem) -> Int64 {
        item.size - item.related.filter { excludedRelatedIDs.contains($0.id) }.reduce(0) { $0 + $1.size }
    }

    func toggleRelated(_ file: RelatedFile) {
        if excludedRelatedIDs.contains(file.id) { excludedRelatedIDs.remove(file.id) }
        else { excludedRelatedIDs.insert(file.id) }
    }

    func toggleExpanded(_ item: ScanItem) {
        if expandedItemIDs.contains(item.id) { expandedItemIDs.remove(item.id) }
        else { expandedItemIDs.insert(item.id) }
    }

    func dateLabel(_ item: ScanItem) -> String {
        guard let date = item.date else { return item.kind == .apps ? "Jamais ouverte ou date inconnue" : "" }
        let text = date.formatted(date: .abbreviated, time: .omitted)
        return switch item.kind {
        case .apps: "Ouverte le \(text)"
        case .trash: "Jetée le \(text)"
        default: "Modifiée le \(text)"
        }
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openTrash() {
        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))
    }

    // MARK: - Actions

    func message(for pending: Pending) -> String {
        switch pending {
        case .moveToTrash(let page):
            var parts = ["\(selectedItems(page).count) élément(s), \(formatBytes(selectedSize(page))). Tu pourras les récupérer dans la corbeille tant qu’elle n’est pas vidée."]
            let relatedCount = selectedItems(page).reduce(0) { $0 + includedRelated($1).count }
            if relatedCount > 0 { parts.append("\(relatedCount) fichier(s) lié(s) aux apps partent avec elles.") }
            if page == .startup { parts.append("Ces programmes seront aussi arrêtés tout de suite.") }
            return parts.joined(separator: " ")
        case .cleanJunk:
            return "\(selectedItems(.junk).count) dossier(s) de fichiers temporaires, \(formatBytes(selectedSize(.junk))). Les apps les recréeront si besoin."
        case .emptyTrash:
            let size = results[.trash] == nil ? "" : " (\(formatBytes(totalSize(.trash))))"
            return "Tout ce qui est dans la corbeille\(size) sera supprimé définitivement. Cette action est irréversible."
        case .quitApp(_, let name):
            return "\(name) va se fermer normalement. S’il y a un document non enregistré, l’app te demandera quoi faire."
        }
    }

    func confirm(_ pending: Pending) {
        switch pending {
        case .moveToTrash(let page): moveSelectionToTrash(page)
        case .cleanJunk: moveSelectionToTrash(.junk)
        case .emptyTrash: emptyTrash()
        case .quitApp(let pid, let name):
            if NSRunningApplication(processIdentifier: pid)?.terminate() == true {
                notice = Notice(text: "Demande de fermeture envoyée à \(name).")
            } else {
                notice = Notice(text: "\(name) n’a pas pu être quittée.", isError: true)
            }
        }
    }

    private func moveSelectionToTrash(_ page: Page) {
        let chosen = selectedItems(page)
        guard !chosen.isEmpty else { return }
        let agents = page == .startup ? chosen.map(\.url) : []
        let urls = chosen.flatMap { [$0.url] + includedRelated($0).map(\.url) }
        let sizes = Dictionary(uniqueKeysWithValues: chosen.map { ($0.id, effectiveSize($0)) })
        Task {
            // Un programme encore chargé continuerait de tourner jusqu’à la fin de session.
            if !agents.isEmpty {
                _ = await Task.detached(priority: .userInitiated) { agents.map(Self.unloadLaunchAgent) }.value
            }
            NSWorkspace.shared.recycle(urls) { movedURLs, error in
                Task { @MainActor in
                    let moved = Set(movedURLs.keys.map(\.path))
                    let removed = chosen.filter { moved.contains($0.url.path) }
                    let removedIDs = Set(removed.map(\.id))
                    self.results[page]?.removeAll { removedIDs.contains($0.id) }
                    self.selections[page, default: []].subtract(removedIDs)
                    self.results[.trash] = nil
                    let freed = removed.reduce(Int64(0)) { $0 + (sizes[$1.id] ?? 0) }
                    if let error, removed.count < chosen.count {
                        self.notice = Notice(text: "\(chosen.count - removed.count) élément(s) n’ont pas pu être déplacés : \(error.localizedDescription)", isError: true)
                    } else if !removed.isEmpty {
                        self.notice = Notice(text: "\(formatBytes(freed)) mis à la corbeille. Vide-la pour récupérer l’espace.", offerEmptyTrash: true)
                    }
                }
            }
        }
    }

    /// Décharge un agent utilisateur via launchctl. Renvoie vrai s’il était chargé et a été arrêté.
    nonisolated private static func unloadLaunchAgent(_ plist: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootout", "gui/\(getuid())", plist.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func emptyTrash() {
        let manager = FileManager.default
        let trash = manager.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
        guard let contents = try? manager.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil) else {
            notice = Notice(text: "macOS refuse l’accès à la corbeille. Vide-la depuis le Finder.", isError: true)
            return
        }
        let before = disk?.free ?? 0
        var failures = 0
        for item in contents {
            do { try manager.removeItem(at: item) } catch { failures += 1 }
        }
        results[.trash] = (results[.trash] ?? []).filter { manager.fileExists(atPath: $0.url.path) }
        disk = DiskScanner.diskSpace()
        if failures > 0 {
            notice = Notice(text: "\(failures) élément(s) n’ont pas pu être supprimés : ils sont protégés ou en cours d’utilisation.", isError: true)
        } else {
            let freed = max(0, (disk?.free ?? 0) - before)
            notice = Notice(text: freed > 0 ? "Corbeille vidée : \(formatBytes(freed)) récupérés." : "Corbeille vidée.")
        }
    }
}
