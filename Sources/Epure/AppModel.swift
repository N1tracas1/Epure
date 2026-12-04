import AppKit
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    enum Pending: Identifiable {
        case moveToTrash(Page)
        case cleanJunk
        case emptyTrash
        case quitApp(pid: Int32, name: String)
        /// Seulement proposé quand « Quitter » n’a pas suffi au bout de 5 secondes.
        case forceQuit(pid: Int32, name: String)

        var id: String {
            switch self {
            case .moveToTrash(let page): "trash-\(page.rawValue)"
            case .cleanJunk: "clean-junk"
            case .emptyTrash: "empty-trash"
            case .quitApp(let pid, _): "quit-\(pid)"
            case .forceQuit(let pid, _): "force-\(pid)"
            }
        }

        var title: String {
            switch self {
            case .moveToTrash(.apps): String(localized: "Désinstaller les applications sélectionnées ?")
            case .moveToTrash(.startup): String(localized: "Retirer la sélection du démarrage ?")
            case .moveToTrash: String(localized: "Mettre la sélection à la corbeille ?")
            case .cleanJunk: String(localized: "Nettoyer les fichiers inutiles ?")
            case .emptyTrash: String(localized: "Vider la corbeille ?")
            case .quitApp(_, let name): String(localized: "Quitter \(name) ?")
            case .forceQuit(_, let name): String(localized: "Forcer l’arrêt de \(name) ?")
            }
        }

        var confirmTitle: String {
            switch self {
            case .moveToTrash(.apps): String(localized: "Désinstaller")
            case .moveToTrash(.startup): String(localized: "Retirer")
            case .moveToTrash, .cleanJunk: String(localized: "Mettre à la corbeille")
            case .emptyTrash: String(localized: "Vider la corbeille")
            case .quitApp: String(localized: "Quitter")
            case .forceQuit: String(localized: "Forcer l’arrêt")
            }
        }
    }

    enum NoticeAction {
        case emptyTrash, openAutomationSettings, openLoginItemsSettings
        /// Aller à une rubrique (nettoyage programmé prêt, disque presque plein).
        case show(Page)

        var title: String {
            switch self {
            case .emptyTrash: String(localized: "Vider la corbeille")
            case .openAutomationSettings, .openLoginItemsSettings: String(localized: "Ouvrir les Réglages")
            case .show: String(localized: "Voir")
            }
        }
    }

    struct Notice {
        let text: String
        var isError = false
        var action: NoticeAction?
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
    @Published private(set) var trashListingDenied = false
    @Published private(set) var isEmptyingTrash = false
    /// Ce que l’analyse n’a pas pu voir, par rubrique (dossiers illisibles…).
    @Published private(set) var notes: [Page: [String]] = [:]
    @Published var selections: [Page: Set<String>] = [:]
    @Published var excludedRelatedIDs: Set<String> = []
    @Published var expandedItemIDs: Set<String> = []
    @Published var pending: Pending?
    @Published var notice: Notice?

    /// Ce qu’Épure a mis à la corbeille, avec l’identité physique du fichier : on ne remet en place
    /// que le même fichier, pas un homonyme jeté plus tard depuis le Finder.
    struct TrashRecord: Codable {
        let origin: String
        let fileNumber: UInt64
        let size: Int64
    }

    private static let trashedKey = "fr.epure.trashed.v2"
    /// Chemin dans la corbeille → enregistrement.
    private var trashed: [String: TrashRecord] = AppModel.loadTrashed() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(trashed), forKey: Self.trashedKey) }
    }

    private static func loadTrashed() -> [String: TrashRecord] {
        // L’ancien format ne mémorisait pas l’identité des fichiers : on l’abandonne.
        UserDefaults.standard.removeObject(forKey: "fr.epure.trashed")
        guard let data = UserDefaults.standard.data(forKey: trashedKey) else { return [:] }
        return (try? JSONDecoder().decode([String: TrashRecord].self, from: data)) ?? [:]
    }

    nonisolated private static func identity(of path: String) -> (fileNumber: UInt64, size: Int64)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let number = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
        return (number, (attributes[.size] as? NSNumber)?.int64Value ?? 0)
    }

    /// Les enregistrements dont le fichier est toujours là, et toujours le même.
    private var validTrashed: [String: TrashRecord] {
        trashed.filter { path, record in
            guard let current = Self.identity(of: path) else { return false }
            return current.fileNumber == record.fileNumber && current.size == record.size
        }
    }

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
            if largeFileMegabytes != oldValue { rescanAfterThresholdChange(.largeFiles) }
        }
    }
    @Published var duplicateMegabytes = UserDefaults.standard.object(forKey: AppModel.duplicateKey) as? Int ?? 10 {
        didSet {
            UserDefaults.standard.set(duplicateMegabytes, forKey: Self.duplicateKey)
            if duplicateMegabytes != oldValue { rescanAfterThresholdChange(.duplicates) }
        }
    }

    var isScanning: Bool { scanningPage != nil }
    /// Une analyse, un vidage ou une confirmation en cours : l’arrière-plan attend.
    var isBusy: Bool { isScanning || isEmptyingTrash || pending != nil }

    /// Résultats obtenus avec l’ancien seuil : on relance, ou on les oublie si une analyse tourne déjà.
    private func rescanAfterThresholdChange(_ page: Page) {
        guard results[page] != nil else { return }
        if isScanning { results[page] = nil } else { scan(page) }
    }

    // MARK: - Analyse

    func scanIfNeeded(_ target: Page) {
        guard target.scansDisk, results[target] == nil, !isScanning else { return }
        scan(target)
    }

    /// Renvoie la tâche d’analyse, pour qui veut attendre la fin (nettoyages programmés).
    @discardableResult
    func scan(_ target: Page) -> Task<Void, Never>? {
        guard !isScanning else { return nil }
        scanningPage = target
        progressFraction = nil
        progressMessage = String(localized: "Préparation…")
        expandedItemIDs.removeAll()
        trashed = validTrashed
        let options = ScanOptions(
            largeFileMegabytes: largeFileMegabytes,
            duplicateMegabytes: duplicateMegabytes,
            trackedTrash: trashed.mapValues(\.origin),
            runningBundleIDs: Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        )
        let progress = ScanProgress { fraction, message in
            Task { @MainActor in
                // Une mise à jour tardive ne doit pas réafficher la progression après la fin.
                guard self.isScanning else { return }
                self.progressFraction = fraction
                self.progressMessage = message
            }
        }
        return Task {
            let report = await Task.detached(priority: .userInitiated) {
                DiskScanner.run(target, options: options, progress: progress)
            }.value
            let pages: [Page] = target == .home ? Page.homeScan : [target]
            for page in pages {
                let found = report.items.filter { $0.kind == page }
                results[page] = found
                selections[page] = Set(found.filter(\.recommended).map(\.id))
                notes[page] = report.notes
            }
            if target == .home { homeScanned = true }
            trashListingDenied = report.trashListingDenied
            disk = DiskScanner.diskSpace()
            scanningPage = nil
        }
    }

    // MARK: - Résultats

    func items(for page: Page) -> [ScanItem] {
        let found = results[page] ?? []
        // Démarrage : ordre de l’analyse, ce qu’on peut retirer d’abord (les tailles n’y veulent rien dire).
        if page == .startup { return found }
        switch sortOrder {
        case .size:
            let sizes = Dictionary(found.map { ($0.id, effectiveSize($0)) }, uniquingKeysWith: { first, _ in first })
            return found.sorted { sizes[$0.id, default: 0] > sizes[$1.id, default: 0] }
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
        guard page.scansDisk, let found = results[page], !found.isEmpty else { return nil }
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

    /// Corbeille : seulement ce qu’Épure peut remettre en place. Démarrage : pas ce qui est installé pour tous les utilisateurs
    /// ni les extensions des navigateurs.
    func canSelect(_ item: ScanItem) -> Bool {
        item.kind == .trash ? canRestore(item) : item.startup?.readOnly != true
    }

    func allSelected(_ page: Page) -> Bool {
        let selectable = (results[page] ?? []).filter(canSelect)
        return !selectable.isEmpty && selections[page, default: []].count == selectable.count
    }

    func toggleAll(_ page: Page) {
        selections[page] = allSelected(page) ? [] : Set((results[page] ?? []).filter(canSelect).map(\.id))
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
        guard let date = item.date else { return item.kind == .apps ? String(localized: "Jamais ouverte ou date inconnue") : "" }
        let text = date.formatted(date: .abbreviated, time: .omitted)
        return switch item.kind {
        case .apps: String(localized: "Ouverte le \(text)")
        case .trash: String(localized: "Jetée le \(text)")
        case .downloads, .orphans: String(localized: "Utilisé le \(text)")
        default: String(localized: "Modifiée le \(text)")
        }
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openTrash() {
        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))
    }

    func perform(_ action: NoticeAction) {
        notice = nil
        switch action {
        case .emptyTrash: pending = .emptyTrash
        case .openAutomationSettings: openSystemSettings("com.apple.preference.security?Privacy_Automation")
        case .openLoginItemsSettings: openLoginItemsSettings()
        case .show(let target): page = target
        }
    }

    func openFullDiskAccessSettings() {
        openSystemSettings("com.apple.preference.security?Privacy_AllFiles")
    }

    /// Ajoute à la liste des apps glissées ou choisies à la main (même hors de /Applications), cochées et dépliées.
    func addApps(_ urls: [URL]) {
        let apps = urls.filter { $0.pathExtension == "app" }
        guard !apps.isEmpty, !isScanning else { return }
        scanningPage = .apps
        progressFraction = nil
        progressMessage = String(localized: "Recherche des fichiers de \(apps.map { $0.deletingPathExtension().lastPathComponent }.joined(separator: ", "))…")
        Task {
            let inspected = await Task.detached(priority: .userInitiated) { apps.map { ($0, DiskScanner.inspectApp($0)) } }.value
            var list = results[.apps] ?? []
            var refused: [String] = []
            for (url, item) in inspected {
                guard let item else { refused.append(url.deletingPathExtension().lastPathComponent); continue }
                list.removeAll { $0.id == item.id }
                list.append(item)
                selections[.apps, default: []].insert(item.id)
                if !item.related.isEmpty { expandedItemIDs.insert(item.id) }
            }
            results[.apps] = list
            scanningPage = nil
            if !refused.isEmpty {
                notice = Notice(text: String(localized: "Apps de macOS, qu’Épure ne désinstalle pas : \(refused.joined(separator: ", "))."), isError: true)
            }
        }
    }

    /// Les navigateurs n’ouvrent pas leurs pages internes depuis une autre app : l’adresse est copiée, il reste à la coller.
    func manage(_ browserExtension: BrowserExtension) {
        let name = browserExtension.browser
        notice = Notice(text: BrowserExtensions.manage(browserExtension)
            ? String(localized: "Adresse copiée : colle-la (⌘V) dans la barre d’adresse de \(name) pour gérer l’extension.")
            : String(localized: "Adresse copiée : ouvre \(name), puis colle-la (⌘V) dans sa barre d’adresse pour gérer l’extension."))
    }

    func openLoginItemsSettings() {
        openSystemSettings("com.apple.LoginItems-Settings.extension")
    }

    func canRestore(_ item: ScanItem) -> Bool { validTrashed[item.url.path] != nil }

    /// Remet les éléments sélectionnés de la corbeille à leur emplacement d’origine.
    func restoreSelection() {
        let manager = FileManager.default
        let home = manager.homeDirectoryForCurrentUser.standardizedFileURL.path + "/"
        let records = validTrashed
        var restored = 0
        var failures: [String] = []
        for item in selectedItems(.trash) {
            guard let origin = records[item.url.path]?.origin else {
                failures.append(String(localized: "\(item.name) (ce n’est plus le fichier qu’Épure a jeté)"))
                continue
            }
            let destination = URL(fileURLWithPath: origin).standardizedFileURL
            guard destination.path.hasPrefix(home) else {
                failures.append(String(localized: "\(item.name) (emplacement d’origine hors de ton dossier personnel)"))
                continue
            }
            do {
                guard !manager.fileExists(atPath: destination.path) else {
                    failures.append(String(localized: "\(item.name) (un élément du même nom existe déjà)"))
                    continue
                }
                try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.moveItem(at: item.url, to: destination)
                trashed[item.url.path] = nil
                results[.trash]?.removeAll { $0.id == item.id }
                selections[.trash, default: []].remove(item.id)
                restored += 1
            } catch {
                failures.append("\(item.name) (\(error.localizedDescription))")
            }
        }
        // Les listes d’où venaient ces éléments ne sont plus à jour.
        for page in Page.allCases where page != .trash { results[page] = nil }
        homeScanned = false
        if failures.isEmpty {
            notice = Notice(text: String(localized: "\(restored) élément(s) remis à leur place."))
        } else {
            let done = restored > 0 ? String(localized: "\(restored) élément(s) remis à leur place.") + " " : ""
            notice = Notice(text: done + String(localized: "Impossible de remettre : \(failures.joined(separator: ", "))."), isError: true)
        }
    }

    // MARK: - Actions

    func message(for pending: Pending) -> String {
        switch pending {
        case .moveToTrash(.startup):
            let chosen = selectedItems(.startup)
            let logins = chosen.filter { $0.startup == .loginItem }.count
            var parts: [String] = []
            if logins > 0 { parts.append(String(localized: "\(logins) app(s) ne s’ouvriront plus à la connexion. Elles restent installées.")) }
            if chosen.count > logins { parts.append(String(localized: "\(chosen.count - logins) programme(s) seront arrêtés et mis à la corbeille. Tu pourras les récupérer tant qu’elle n’est pas vidée.")) }
            return parts.joined(separator: " ")
        case .moveToTrash(let page):
            var parts = [String(localized: "\(selectedItems(page).count) élément(s), \(formatBytes(selectedSize(page))). Tu pourras les récupérer dans la corbeille tant qu’elle n’est pas vidée.")]
            let relatedCount = selectedItems(page).reduce(0) { $0 + includedRelated($1).count }
            if relatedCount > 0 { parts.append(String(localized: "\(relatedCount) fichier(s) lié(s) aux apps partent avec elles.")) }
            if page == .apps {
                let paths = Set(selectedItems(page).map(\.url.standardizedFileURL.path))
                if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL.map { paths.contains($0.standardizedFileURL.path) } ?? false }) {
                    parts.append(String(localized: "Les apps ouvertes seront d’abord quittées."))
                }
                if selectedItems(page).contains(where: { includedRelated($0).contains { $0.url.path.hasPrefix("/Library/") } }) {
                    parts.append(String(localized: "Certains fichiers sont partagés par tous les utilisateurs : macOS te demandera ton mot de passe administrateur."))
                }
            }
            return parts.joined(separator: " ")
        case .cleanJunk:
            return String(localized: "\(selectedItems(.junk).count) dossier(s) de fichiers temporaires, \(formatBytes(selectedSize(.junk))). Les apps les recréeront si besoin.")
        case .emptyTrash:
            if trashListingDenied {
                return String(localized: "Toute la corbeille sera vidée par le Finder, y compris ce qu’Épure ne peut pas afficher. Cette action est irréversible. La première fois, macOS te demandera d’autoriser Épure à piloter le Finder.")
            }
            let size = results[.trash] == nil ? "" : String(localized: " (\(formatBytes(totalSize(.trash))))")
            return String(localized: "Tout ce qui est dans la corbeille\(size) sera supprimé définitivement. Cette action est irréversible.")
        case .quitApp(_, let name):
            return String(localized: "\(name) va se fermer normalement. S’il y a un document non enregistré, l’app te demandera quoi faire.")
        case .forceQuit(_, let name):
            return String(localized: "\(name) va s’arrêter immédiatement, sans pouvoir enregistrer : ce qui n’est pas enregistré sera perdu.")
        }
    }

    /// Apps qui n’ont pas quitté 5 secondes après « Quitter » : on peut alors forcer leur arrêt.
    @Published private(set) var stuckPIDs: Set<Int32> = []

    /// La même app qu’au moment de la confirmation (un numéro de processus peut être réattribué), et jamais macOS ni Épure.
    private static func endable(_ pid: Int32, _ name: String) -> NSRunningApplication? {
        guard let app = NSRunningApplication(processIdentifier: pid), app.localizedName == name,
              EndTask.canEnd(pid: pid, bundlePath: app.bundleURL?.path, ownPID: ProcessInfo.processInfo.processIdentifier) else { return nil }
        return app
    }

    private func quit(pid: Int32, name: String) {
        guard let app = Self.endable(pid, name), app.terminate() else {
            notice = Notice(text: String(localized: "\(name) n’a pas pu être quittée."), isError: true)
            return
        }
        notice = Notice(text: String(localized: "Demande de fermeture envoyée à \(name)."))
        Task {
            if await EndTask.waitGone([app], seconds: 5) {
                stuckPIDs.remove(pid)
                notice = Notice(text: String(localized: "\(name) est fermée."))
            } else {
                stuckPIDs.insert(pid)
                notice = Notice(text: String(localized: "\(name) est toujours ouverte : elle attend peut-être une réponse dans sa fenêtre. Réponds-y, ou force son arrêt."), isError: true)
            }
        }
    }

    private func forceQuit(pid: Int32, name: String) {
        guard let app = Self.endable(pid, name) else {
            stuckPIDs.remove(pid)
            notice = Notice(text: String(localized: "\(name) est fermée."))
            return
        }
        app.forceTerminate()
        Task {
            if await EndTask.waitGone([app], seconds: 2) {
                stuckPIDs.remove(pid)
                notice = Notice(text: String(localized: "\(name) est arrêtée."))
            } else {
                notice = Notice(text: String(localized: "\(name) ne s’est pas encore arrêtée. Réessaie dans un instant."), isError: true)
            }
        }
    }

    func confirm(_ pending: Pending) {
        switch pending {
        case .moveToTrash(let page): moveSelectionToTrash(page)
        case .cleanJunk: moveSelectionToTrash(.junk)
        case .emptyTrash: emptyTrash()
        case .quitApp(let pid, let name): quit(pid: pid, name: name)
        case .forceQuit(let pid, let name): forceQuit(pid: pid, name: name)
        }
    }

    private func moveSelectionToTrash(_ page: Page) {
        let selected = selectedItems(page)
        guard !selected.isEmpty else { return }
        // Une app ouverte à la connexion est seulement retirée de la liste, jamais mise à la corbeille.
        let logins = selected.filter { $0.startup == .loginItem }
        let related = Dictionary(selected.map { ($0.id, includedRelated($0)) }, uniquingKeysWith: { first, _ in first })
        Task {
            var reports: [Notice] = []
            if !logins.isEmpty { reports.append(await removeLoginItems(logins)) }
            // Une app ouverte ne doit pas partir à la corbeille en plein travail : on la quitte d’abord.
            let stillOpen = page == .apps ? await quitApps(selected) : []
            if !stillOpen.isEmpty {
                let names = selected.filter { stillOpen.contains($0.id) }.map(\.name).joined(separator: ", ")
                reports.append(Notice(text: String(localized: "Pas désinstallé (encore ouvert) : \(names). Quitte l’app puis réessaie."), isError: true))
            }
            let chosen = selected.filter { $0.startup != .loginItem && !stillOpen.contains($0.id) }
            guard !chosen.isEmpty else { notice = Self.merge(reports); return }
            let urls = chosen.flatMap { [$0.url] + (related[$0.id] ?? []).map(\.url) }
            // Lu avant la corbeille : l’identifiant vient de l’app elle-même.
            let appTerms = page == .apps ? Dictionary(chosen.map { ($0.url.path, ConfigReferences.terms(app: $0.url, name: $0.name, bundleID: Bundle(url: $0.url)?.bundleIdentifier)) },
                                                      uniquingKeysWith: { first, _ in first }) : [:]
            // Programmes en arrière-plan de l’utilisateur : ceux de la rubrique Démarrage, ou livrés avec une app.
            let userAgents = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents").path + "/"
            let agents = page == .startup ? chosen.map(\.url) : urls.filter { $0.path.hasPrefix(userAgents) }
            if page == .apps {
                let apps = chosen.map(\.url)
                await Task.detached(priority: .userInitiated) { Self.removeLoginItems(of: apps) }.value
            }
            // Un programme encore chargé continuerait de tourner jusqu’à la fin de session.
            var stillRunning = 0
            if !agents.isEmpty {
                let stopped = await Task.detached(priority: .userInitiated) { agents.map(Self.unloadLaunchAgent) }.value
                stillRunning = stopped.filter { !$0 }.count
            }
            var (moved, errorText) = await Self.recycle(urls)
            var movedPaths = Set(moved.keys.map(\.path))
            var automationDenied = false
            let failed = urls.filter { !movedPaths.contains($0.path) }
            if !failed.isEmpty {
                // Apps installées par un installeur ou l’App Store : seul le Finder peut les retirer
                // (il demande le mot de passe administrateur si besoin).
                let fallback = await Task.detached(priority: .userInitiated) { Self.finderDelete(failed) }.value
                moved.merge(fallback.moved) { current, _ in current }
                movedPaths = Set(moved.keys.map(\.path))
                automationDenied = fallback.automationDenied
                errorText = fallback.error ?? errorText
            }

            // Mémorise ce qui a été jeté, avec l’identité du fichier (une seule écriture des préférences).
            var records = trashed
            for (origin, inTrash) in moved {
                if let identity = Self.identity(of: inTrash.path) {
                    records[inTrash.path] = TrashRecord(origin: origin.path, fileNumber: identity.fileNumber, size: identity.size)
                }
            }
            trashed = records

            // Journal : chaque élément réellement déplacé, avec sa taille.
            let sizes = Dictionary(chosen.flatMap { item in
                [(item.url.path, item.size - item.related.reduce(0) { $0 + $1.size })] + (related[item.id] ?? []).map { ($0.url.path, $0.size) }
            }, uniquingKeysWith: { first, _ in first })
            let now = Date()
            let entries = moved.keys.map { HistoryEntry(date: now, path: $0.path, size: sizes[$0.path] ?? 0) }
            Task.detached(priority: .utility) { History.append(entries) }

            // Bilan à partir de ce qui a réellement bougé, fichiers liés compris.
            let removed = chosen.filter { movedPaths.contains($0.url.path) }
            let leftBehind = removed.flatMap { item in (related[item.id] ?? []).filter { !movedPaths.contains($0.url.path) } }
            let freed = removed.reduce(Int64(0)) { $0 + effectiveSize($1) } - leftBehind.reduce(Int64(0)) { $0 + $1.size }
            forget(movedPaths)

            var parts: [String] = []
            if automationDenied {
                parts.append(String(localized: "Certains éléments sont protégés : Épure a besoin du Finder pour les retirer. Active « Finder » pour Épure dans Réglages Système → Confidentialité → Automatisation, puis réessaie."))
            } else if removed.count < chosen.count {
                let names = chosen.filter { !movedPaths.contains($0.url.path) }.map(\.name)
                let list = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? "…" : "")
                let reason = errorText.map { " : \($0)" } ?? ""
                parts.append(String(localized: "\(names.count) élément(s) protégés par macOS n’ont pas pu être déplacés (\(list))\(reason)"))
            }
            if !leftBehind.isEmpty {
                parts.append(String(localized: "\(leftBehind.count) fichier(s) lié(s) aux apps n’ont pas pu être déplacés : ils restent sur le Mac."))
            }
            if stillRunning > 0 {
                parts.append(String(localized: "\(stillRunning) programme(s) n’ont pas pu être arrêtés : ils tourneront jusqu’à la prochaine session."))
            }
            let terms = removed.flatMap { appTerms[$0.url.path] ?? [] }
            if !terms.isEmpty {
                let home = FileManager.default.homeDirectoryForCurrentUser
                let hits = await Task.detached(priority: .utility) { ConfigReferences.find(terms, in: ConfigReferences.files(home: home)) }.value
                if !hits.isEmpty {
                    parts.append(String(localized: "Encore cité dans tes réglages : \(ConfigReferences.summary(hits, home: home.path)). Épure n’y touche pas : vérifie ces lignes toi-même."))
                }
            }
            if parts.isEmpty {
                notice = Notice(text: String(localized: "\(formatBytes(freed)) mis à la corbeille. Vide-la pour récupérer l’espace."), action: .emptyTrash)
            } else {
                let done = removed.isEmpty ? [] : [String(localized: "\(formatBytes(freed)) mis à la corbeille.")]
                notice = Notice(text: (done + parts).joined(separator: " "), isError: true, action: automationDenied ? .openAutomationSettings : nil)
            }
            notice = Self.merge(reports + [notice].compactMap { $0 })
        }
    }

    private static func merge(_ notices: [Notice]) -> Notice? {
        guard !notices.isEmpty else { return nil }
        return Notice(text: notices.map(\.text).joined(separator: " "), isError: notices.contains(where: \.isError), action: notices.compactMap(\.action).last)
    }

    /// Quitte les apps à désinstaller qui sont ouvertes. Renvoie les identifiants de celles encore ouvertes après 5 secondes
    /// (document non enregistré, par exemple).
    private func quitApps(_ items: [ScanItem]) async -> Set<String> {
        let byPath = Dictionary(items.map { ($0.url.standardizedFileURL.path, $0.id) }, uniquingKeysWith: { first, _ in first })
        let running = NSWorkspace.shared.runningApplications.filter { app in app.bundleURL.map { byPath[$0.standardizedFileURL.path] != nil } ?? false }
        guard !running.isEmpty else { return [] }
        running.forEach { $0.terminate() }
        _ = await EndTask.waitGone(running, seconds: 5)
        return Set(running.filter { !$0.isTerminated }.compactMap { $0.bundleURL.flatMap { byPath[$0.standardizedFileURL.path] } })
    }

    /// Une app désinstallée ne doit plus figurer dans « Ouvrir à la connexion ». Sans autorisation, on n’insiste pas :
    /// l’élément restant n’ouvre plus rien et la rubrique Démarrage le montrera.
    nonisolated private static func removeLoginItems(of apps: [URL]) {
        guard case .success(let entries) = LoginItems.list() else { return }
        let paths = apps.map(\.standardizedFileURL.path)
        let names = entries.filter { entry in
            let path = URL(fileURLWithPath: entry.path).standardizedFileURL.path
            return !entry.path.isEmpty && paths.contains { path == $0 || path.hasPrefix($0 + "/") }
        }.map(\.name)
        if !names.isEmpty { _ = LoginItems.remove(names) }
    }

    private func removeLoginItems(_ items: [ScanItem]) async -> Notice {
        let names = items.map(\.name)
        let outcome = await Task.detached(priority: .userInitiated) { LoginItems.remove(names) }.value
        let remaining: Set<String>
        switch outcome {
        case .success(let names): remaining = names
        case .failure(.noPermission):
            return Notice(text: String(localized: "Épure n’a pas l’autorisation de piloter « Événements Système ». Active-la dans Réglages Système → Confidentialité → Automatisation, puis réessaie."), isError: true, action: .openAutomationSettings)
        case .failure(.other):
            return Notice(text: String(localized: "Épure n’a pas pu vérifier la liste des apps ouvertes à la connexion. Regarde dans les Réglages Système."), isError: true, action: .openLoginItemsSettings)
        }
        let removed = Set(items.filter { !remaining.contains($0.name) }.map(\.id))
        results[.startup]?.removeAll { removed.contains($0.id) }
        selections[.startup, default: []].subtract(removed)
        if remaining.isEmpty {
            return Notice(text: String(localized: "\(removed.count) app(s) ne s’ouvriront plus à la connexion."))
        }
        return Notice(text: String(localized: "Toujours ouvertes à la connexion : \(remaining.sorted().joined(separator: ", ")). Retire-les dans les Réglages Système."), isError: true, action: .openLoginItemsSettings)
    }

    /// Retire des chemins de toutes les rubriques : un fichier jeté depuis « Gros fichiers »
    /// ne doit plus apparaître dans « Doublons » ni dans le cache d’une app.
    private func forget(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        for page in Array(results.keys) where page != .trash {
            let gone = Set((results[page] ?? []).filter { paths.contains($0.url.path) }.map(\.id))
            results[page]?.removeAll { gone.contains($0.id) }
            selections[page, default: []].subtract(gone)
        }
        results[.trash] = nil
        disk = DiskScanner.diskSpace()
    }

    private static func recycle(_ urls: [URL]) async -> (moved: [URL: URL], error: String?) {
        await withCheckedContinuation { continuation in
            NSWorkspace.shared.recycle(urls) { moved, error in
                continuation.resume(returning: (moved, error?.localizedDescription))
            }
        }
    }

    /// Met des éléments à la corbeille via le Finder. Renvoie les emplacements obtenus dans la corbeille,
    /// si l’autorisation a été refusée, et la première erreur rencontrée.
    nonisolated private static func finderDelete(_ urls: [URL]) -> (moved: [URL: URL], automationDenied: Bool, error: String?) {
        let script = """
        on run argv
            set output to ""
            repeat with itemPath in argv
                try
                    tell application "Finder" to set trashed to (delete (POSIX file (itemPath as text)) as alias)
                    set output to output & "OK" & (POSIX path of trashed) & linefeed
                on error errorMessage number errorNumber
                    set output to output & "ERR" & errorNumber & " " & errorMessage & linefeed
                end try
            end repeat
            return output
        end run
        """
        let result: ToolResult
        do { result = try runTool("/usr/bin/osascript", ["-e", script] + urls.map(\.path)) } catch { return ([:], false, error.localizedDescription) }
        if result.status != 0 {
            return ([:], result.errors.contains("-1743"), result.errors.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // Une ligne par élément, dans l’ordre des arguments.
        let lines = result.output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var moved: [URL: URL] = [:]
        var denied = false
        var firstError: String?
        for (url, line) in zip(urls, lines) {
            if line.hasPrefix("OK/") {
                let path = String(line.dropFirst(2))
                moved[url] = URL(fileURLWithPath: path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path)
            } else if line.hasPrefix("ERR") {
                denied = denied || line.hasPrefix("ERR-1743")
                firstError = firstError ?? String(line.drop { $0 != " " }).trimmingCharacters(in: .whitespaces)
            }
        }
        return (moved, denied, firstError)
    }

    /// Décharge un agent utilisateur via launchctl. Renvoie vrai s’il était chargé et a été arrêté.
    nonisolated private static func unloadLaunchAgent(_ plist: URL) -> Bool {
        (try? runTool("/bin/launchctl", ["bootout", "gui/\(getuid())", plist.path]))?.status == 0
    }

    private func emptyTrash() {
        guard !isEmptyingTrash else { return }
        isEmptyingTrash = true
        let before = DiskScanner.diskSpace()?.free ?? disk?.free ?? 0
        let listingDenied = trashListingDenied
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> (failures: Int, automationDenied: Bool) in
                let manager = FileManager.default
                let trash = manager.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
                if !listingDenied, let contents = try? manager.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil) {
                    var failures = 0
                    for item in contents {
                        do { try manager.removeItem(at: item) } catch { failures += 1 }
                    }
                    return (failures, false)
                }
                // Corbeille illisible pour Épure : on demande au Finder de la vider.
                let status = Self.runFinderEmptyTrash()
                return (status == 0 ? 0 : 1, status == -1743)
            }.value

            isEmptyingTrash = false
            disk = DiskScanner.diskSpace()
            if outcome.automationDenied {
                notice = Notice(text: String(localized: "Épure n’a pas l’autorisation de piloter le Finder pour vider la corbeille. Active « Finder » pour Épure dans Réglages Système → Confidentialité → Automatisation."), isError: true, action: .openAutomationSettings)
                return
            }
            let manager = FileManager.default
            trashed = validTrashed
            results[.trash] = (results[.trash] ?? []).filter { manager.fileExists(atPath: $0.url.path) }
            selections[.trash] = []
            if outcome.failures > 0 {
                notice = Notice(text: listingDenied ? String(localized: "Le Finder n’a pas pu vider la corbeille. Essaie depuis le Dock (clic droit sur la corbeille).") : String(localized: "\(outcome.failures) élément(s) n’ont pas pu être supprimés : ils sont protégés ou en cours d’utilisation."), isError: true)
            } else {
                let freed = max(0, (disk?.free ?? 0) - before)
                notice = Notice(text: freed > 0 ? String(localized: "Corbeille vidée : \(formatBytes(freed)) récupérés.") : String(localized: "Corbeille vidée."))
            }
        }
    }

    /// Demande au Finder de vider la corbeille. Renvoie le code d’erreur AppleScript (0 si réussi, -1743 si non autorisé).
    nonisolated private static func runFinderEmptyTrash() -> Int {
        guard let result = try? runTool("/usr/bin/osascript", ["-e", "tell application \"Finder\" to empty trash"]) else { return -1 }
        if result.status == 0 { return 0 }
        return result.errors.contains("-1743") ? -1743 : -1
    }
}
