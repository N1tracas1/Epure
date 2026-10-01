import AppKit
import SwiftUI

@main
struct EpureApp: App {
    var body: some Scene {
        WindowGroup {
            DashboardView()
                .frame(minWidth: 960, minHeight: 680)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
    }
}

enum Palette {
    static let background = Color(red: 0.025, green: 0.045, blue: 0.035)
    static let panel = Color(red: 0.045, green: 0.075, blue: 0.055)
    static let panelHighlight = Color(red: 0.075, green: 0.12, blue: 0.085)
    static let text = Color(red: 0.88, green: 0.93, blue: 0.88)
    static let mint = Color(red: 0.35, green: 0.95, blue: 0.48)
    static let muted = Color(red: 0.55, green: 0.67, blue: 0.57)
    static let amber = Color(red: 0.96, green: 0.72, blue: 0.31)
    static let line = Color(red: 0.16, green: 0.27, blue: 0.18)
}

enum Page: String, CaseIterable, Identifiable, Sendable {
    case overview = "APERÇU"
    case junk = "CACHES"
    case largeFiles = "GROS FICHIERS"
    case apps = "DÉSINSTALLATEUR"
    case duplicates = "DOUBLONS"
    case startup = "DÉMARRAGE"
    case privacy = "CONFIDENTIALITÉ"
    case trash = "CORBEILLE"
    case tools = "MAINTENANCE"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .overview: "terminal"
        case .junk: "shippingbox"
        case .largeFiles: "doc.zipper"
        case .apps: "app.dashed"
        case .duplicates: "doc.on.doc"
        case .startup: "power"
        case .privacy: "hand.raised"
        case .trash: "trash"
        case .tools: "wrench.and.screwdriver"
        }
    }

    var command: String {
        switch self {
        case .overview: "status"
        case .junk: "scan caches"
        case .largeFiles: "scan large-files"
        case .apps: "apps list"
        case .duplicates: "scan duplicates"
        case .startup: "startup list"
        case .privacy: "privacy check"
        case .trash: "trash inspect"
        case .tools: "maintenance"
        }
    }

    var summary: String {
        switch self {
        case .overview: "État général et catégories détectables"
        case .junk: "Repérage des caches régénérables"
        case .largeFiles: "Fichiers volumineux à examiner"
        case .apps: "Applications et fichiers associés"
        case .duplicates: "Recherche de fichiers en double"
        case .startup: "Éléments lancés à l’ouverture de session"
        case .privacy: "Données locales des navigateurs"
        case .trash: "Contenu de la corbeille avant vidage"
        case .tools: "Tâches de maintenance disponibles"
        }
    }
}

private struct Finding: Identifiable {
    let page: Page
    var id: Page { page }
    let name: String
    let detail: String
    let size: String
    let icon: String
    let tint: Color
}

private struct LogLine: Identifiable {
    let id = UUID()
    let tag: String
    let message: String
    var color: Color = Palette.muted
}

@MainActor
private final class DashboardModel: ObservableObject {
    @Published var isScanning = false
    @Published var hasScanned = false
    @Published var selectedPage: Page = .overview
    @Published var status = "Prêt à analyser"
    @Published var commandInput = ""
    @Published var diskReport: DiskScanReport?
    @Published var scanItems: [ScanItem] = []
    @Published var selectedItemIDs: Set<String> = []
    @Published var showCleanupConfirmation = false
    @Published var showEmptyTrashConfirmation = false
    @Published var log: [LogLine] = [
        LogLine(tag: "INFO", message: "épure shell v0.4 — session locale ouverte", color: Palette.mint),
        LogLine(tag: "INFO", message: "scans en lecture seule · suppression uniquement après sélection et confirmation"),
        LogLine(tag: "READY", message: "saisir une commande ou choisir un module", color: Palette.mint)
    ]

    var findings: [Finding] {
        [
            Finding(page: .junk, name: "Caches utilisateur", detail: "~/Library/Caches et ~/.cache", size: overviewSummary(.junk), icon: "shippingbox", tint: Palette.mint),
            Finding(page: .largeFiles, name: "Gros fichiers", detail: "Téléchargements, Documents et Bureau", size: overviewSummary(.largeFiles), icon: "doc.zipper", tint: Palette.amber),
            Finding(page: .trash, name: "Éléments de corbeille", detail: "À vérifier avant suppression définitive", size: overviewSummary(.trash), icon: "trash", tint: Palette.muted)
        ]
    }

    private func overviewSummary(_ kind: Page) -> String {
        if isScanning { return "Analyse…" }
        guard hasScanned, selectedPage == .overview else { return "À scanner" }
        let matching = scanItems.filter { $0.kind == kind }
        guard !matching.isEmpty else { return "Rien" }
        let size = matching.reduce(Int64(0)) { $0 + $1.size }
        return "\(matching.count) · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
    }

    /// Les éléments de la corbeille ne sont listés que dans le module Corbeille.
    var displayedItems: [ScanItem] {
        selectedPage == .trash ? scanItems : scanItems.filter { $0.kind != .trash }
    }

    func isSelectable(_ item: ScanItem) -> Bool { item.kind != .trash }

    func selectAll() { selectedItemIDs = Set(displayedItems.filter(isSelectable).map(\.id)) }

    func deselectAll() { selectedItemIDs.removeAll() }

    func scan(_ page: Page? = nil) {
        guard !isScanning else { return }
        let page = page ?? selectedPage
        isScanning = true
        status = "Analyse en cours…"
        selectedItemIDs.removeAll()
        scanItems = []
        let scanCommand = page == .overview ? "scan" : page.command
        log = [LogLine(tag: "RUN", message: "$ epure \(scanCommand) --read-only", color: Palette.mint)]
        Task {
            let report = await Task.detached(priority: .utility) { DiskScanner.run(page) }.value
            diskReport = report
            scanItems = report.items
            hasScanned = true
            isScanning = false
            status = "Analyse terminée · lecture seule"
            for line in report.lines {
                log.append(LogLine(tag: "SCAN", message: line, color: Palette.muted))
            }
            log.append(LogLine(tag: "SAFE", message: "aucun fichier n’a été modifié", color: Palette.mint))
            log.append(LogLine(tag: "READY", message: "en attente de la prochaine commande", color: Palette.mint))
        }
    }

    func select(_ page: Page) {
        selectedPage = page
        log.append(LogLine(tag: "OPEN", message: "$ epure open \(page.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))", color: Palette.mint))
        scan(page)
    }

    var selectedItems: [ScanItem] { scanItems.filter { selectedItemIDs.contains($0.id) } }

    var selectedSize: Int64 { selectedItems.reduce(0) { $0 + $1.size } }

    func toggleSelection(_ item: ScanItem) {
        if selectedItemIDs.contains(item.id) { selectedItemIDs.remove(item.id) }
        else { selectedItemIDs.insert(item.id) }
    }

    func moveSelectionToTrash() {
        let chosen = selectedItems.filter(isSelectable)
        guard !chosen.isEmpty else { return }
        let agents = chosen.filter { $0.kind == .startup }.map(\.url)
        let urls = chosen.flatMap { [$0.url] + $0.extraURLs }
        Task {
            // Un agent encore chargé continuerait de tourner jusqu’à la fin de session.
            if !agents.isEmpty {
                let stopped = await Task.detached(priority: .userInitiated) { agents.filter(Self.unloadLaunchAgent) }.value
                for url in stopped {
                    log.append(LogLine(tag: "OK", message: "agent arrêté : \(url.deletingPathExtension().lastPathComponent)", color: Palette.mint))
                }
            }
            NSWorkspace.shared.recycle(urls) { movedURLs, error in
                Task { @MainActor in
                    let moved = Set(movedURLs.keys.map(\.path))
                    let removedIDs = Set(chosen.filter { moved.contains($0.url.path) }.map(\.id))
                    self.scanItems.removeAll { removedIDs.contains($0.id) }
                    self.selectedItemIDs.subtract(removedIDs)
                    if !moved.isEmpty {
                        self.log.append(LogLine(tag: "OK", message: "\(moved.count) élément(s) déplacé(s) vers la corbeille", color: Palette.mint))
                    }
                    if let error {
                        self.log.append(LogLine(tag: "ERR", message: "certains éléments n’ont pas pu être déplacés : \(error.localizedDescription)", color: Palette.amber))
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

    func emptyTrash() {
        let manager = FileManager.default
        let trash = manager.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
        guard let contents = try? manager.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil) else {
            log.append(LogLine(tag: "ERR", message: "vidage impossible : accès à la corbeille refusé", color: Palette.amber))
            return
        }
        var failures = 0
        for item in contents {
            do { try manager.removeItem(at: item) } catch { failures += 1 }
        }
        scanItems.removeAll { !manager.fileExists(atPath: $0.url.path) }
        selectedItemIDs.removeAll()
        if failures == 0 {
            log.append(LogLine(tag: "OK", message: "corbeille vidée définitivement", color: Palette.mint))
        } else {
            log.append(LogLine(tag: "ERR", message: "\(failures) élément(s) n’ont pas pu être supprimés (protégés ou en cours d’utilisation)", color: Palette.amber))
        }
    }

    var cleanupWarning: String {
        let kinds = Set(selectedItems.map(\.kind))
        var parts = ["Cette action est réversible depuis la corbeille. Taille sélectionnée : \(ByteCountFormatter.string(fromByteCount: selectedSize, countStyle: .file))."]
        if kinds.contains(.apps) { parts.append("Les fichiers associés aux apps (préférences, caches, données) partent avec elles.") }
        if kinds.contains(.startup) { parts.append("Les agents de démarrage sélectionnés seront arrêtés immédiatement.") }
        return parts.joined(separator: " ")
    }

    func requestCleanup() {
        if selectedPage == .trash { showEmptyTrashConfirmation = true }
        else if !selectedItems.isEmpty { showCleanupConfirmation = true }
    }

    func submitCommand() {
        let raw = commandInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        commandInput = ""
        log.append(LogLine(tag: "CMD", message: "épure@mac ~ % \(raw)", color: Palette.mint))
        let parts = raw.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        switch parts.first {
        case "help", "aide":
            log.append(LogLine(tag: "HELP", message: "status · scan [module] · open <module> · clear", color: Palette.amber))
            log.append(LogLine(tag: "HELP", message: "modules : caches, large-files, apps, duplicates, startup, privacy, trash, maintenance"))
            log.append(LogLine(tag: "HELP", message: "les suppressions se font depuis les résultats sélectionnés, jamais par commande"))
        case "status":
            log.append(LogLine(tag: "INFO", message: "scan local en lecture seule · aucune suppression automatique", color: Palette.amber))
        case "scan":
            if parts.count > 1, let page = page(named: parts[1]) { scan(page) }
            else { scan() }
        case "open":
            guard parts.count > 1 else {
                log.append(LogLine(tag: "ERR", message: "module inconnu · ex. open caches", color: Palette.amber))
                return
            }
            guard let page = page(named: parts[1]) else {
                log.append(LogLine(tag: "ERR", message: "module inconnu · saisir help", color: Palette.amber))
                return
            }
            select(page)
        case "apps": scan(.apps)
        case "startup": scan(.startup)
        case "privacy": scan(.privacy)
        case "trash": scan(.trash)
        case "maintenance": scan(.tools)
        case "clear":
            log = [LogLine(tag: "INFO", message: "journal vidé", color: Palette.muted)]
        default:
            log.append(LogLine(tag: "ERR", message: "commande inconnue · saisir help", color: Palette.amber))
        }
    }

    private func page(named name: String) -> Page? {
        switch name {
        case "status", "overview": .overview
        case "caches", "junk": .junk
        case "large-files", "large", "files": .largeFiles
        case "apps", "uninstaller": .apps
        case "duplicates", "dupes": .duplicates
        case "startup": .startup
        case "privacy": .privacy
        case "trash": .trash
        case "maintenance", "tools": .tools
        default: nil
        }
    }
}

private struct DashboardView: View {
    @StateObject private var model = DashboardModel()
    @StateObject private var folderAccess = FolderAccessManager()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            mainContent
        }
        .background(Palette.background)
        .foregroundStyle(Palette.text)
        .sheet(isPresented: $folderAccess.isPresented) {
            FolderAccessOnboarding(manager: folderAccess)
                .frame(width: 560)
                .preferredColorScheme(.dark)
        }
        .confirmationDialog(
            "Déplacer les éléments sélectionnés vers la corbeille ?",
            isPresented: $model.showCleanupConfirmation,
            titleVisibility: .visible
        ) {
            Button("Mettre \(model.selectedItems.count) élément(s) à la corbeille", role: .destructive) { model.moveSelectionToTrash() }
            Button("Annuler", role: .cancel) { }
        } message: {
            Text(model.cleanupWarning)
        }
        .confirmationDialog(
            "Vider la corbeille définitivement ?",
            isPresented: $model.showEmptyTrashConfirmation,
            titleVisibility: .visible
        ) {
            Button("Supprimer définitivement", role: .destructive) { model.emptyTrash() }
            Button("Annuler", role: .cancel) { }
        } message: {
            Text("Les éléments de la corbeille ne pourront pas être restaurés.")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack(spacing: 10) {
                Text("╭─").foregroundStyle(Palette.mint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("ÉPURÉ").font(.system(size: 15, weight: .bold, design: .monospaced)).tracking(2)
                    Text("MAC CLEANUP SHELL").font(.system(size: 9, weight: .medium, design: .monospaced)).tracking(1).foregroundStyle(Palette.muted)
                }
            }
            .padding(.top, 20)

            VStack(alignment: .leading, spacing: 7) {
                Text("// MODULES").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(1).foregroundStyle(Palette.muted).padding(.leading, 9).padding(.bottom, 4)
                ForEach(Page.allCases) { page in
                    Button { model.select(page) } label: {
                        HStack(spacing: 11) {
                            Text(model.selectedPage == page ? ">" : " ").foregroundStyle(Palette.mint)
                            Image(systemName: page.icon).frame(width: 14)
                            Text(page.rawValue)
                            Spacer()
                        }
                        .font(.system(size: 10, weight: model.selectedPage == page ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(model.selectedPage == page ? Palette.mint : Palette.muted)
                        .padding(.horizontal, 7).padding(.vertical, 9)
                        .background(model.selectedPage == page ? Palette.panelHighlight : .clear, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Circle().fill(Palette.amber).frame(width: 6, height: 6)
                    Text("SUPPRESSION CONFIRMÉE").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(1).foregroundStyle(Palette.amber)
                }
                Text("Les scans sont en lecture seule. Rien n’est supprimé sans sélection ni confirmation.")
                    .font(.system(size: 10)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(11).frame(maxWidth: .infinity, alignment: .leading).background(Palette.panel, in: RoundedRectangle(cornerRadius: 5))
            .padding(.bottom, 18)
        }
        .padding(.horizontal, 15)
        .frame(width: 235)
        .background(Color.white.opacity(0.025))
    }

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("épure@mac ~ % \(model.selectedPage.command)").font(.system(size: 19, weight: .bold, design: .monospaced)).foregroundStyle(Palette.mint)
                    Text(model.selectedPage.summary).font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                Spacer()
                HStack(spacing: 7) {
                    Circle().fill(Palette.mint).frame(width: 7, height: 7)
                    Text("LOCAL").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(1).foregroundStyle(Palette.mint)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Palette.panel, in: RoundedRectangle(cornerRadius: 4))
            }
            .padding(.top, 35).padding(.bottom, 25)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    storageCard
                    HStack {
                        Text("// RAPPORT D’ANALYSE").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(1).foregroundStyle(Palette.muted)
                        Spacer()
                        Text(model.status.uppercased()).font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(model.hasScanned ? Palette.amber : Palette.muted)
                    }.padding(.top, 22).padding(.bottom, 9)

                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(model.log) { line in
                            HStack(alignment: .top, spacing: 11) {
                                Text(line.tag).frame(width: 48, alignment: .leading).foregroundStyle(line.color)
                                Text(line.message).foregroundStyle(line.color)
                                Spacer(minLength: 0)
                            }.font(.system(size: 11, weight: .regular, design: .monospaced)).textSelection(.enabled)
                        }
                        Rectangle().fill(Palette.line).frame(height: 1).padding(.vertical, 8)
                        if model.selectedPage == .overview {
                            Text("// CATÉGORIES DÉTECTABLES")
                                .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(1).foregroundStyle(Palette.muted).padding(.bottom, 2)
                            ForEach(model.findings) { finding in findingRow(finding) }
                        }
                    }
                    .padding(13)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.panel.opacity(0.72), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line, lineWidth: 1))

                    if !model.displayedItems.isEmpty { resultsPanel.padding(.top, 10) }
                    else if model.hasScanned {
                        Text("Aucun élément correspondant dans ce module.")
                            .font(.system(size: 11)).foregroundStyle(Palette.muted).padding(12)
                    }
                }
                .padding(.bottom, 20)
            }

            HStack(spacing: 7) {
                Text("épure@mac ~ %").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(Palette.mint)
                TextField("help, scan, open caches…", text: $model.commandInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .onSubmit { model.submitCommand() }
                Button { model.submitCommand() } label: {
                    Image(systemName: "return").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.mint)
                }.buttonStyle(.plain)
                Spacer()
                Text("LOCAL · V0.4").font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(Palette.muted)
            }.font(.system(size: 11, weight: .medium))
            .padding(.bottom, 20)
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var resultsPanel: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                Text("// \(model.displayedItems.count) ÉLÉMENT(S)").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(1).foregroundStyle(Palette.muted)
                if model.selectedPage != .trash {
                    Button("TOUT") { model.selectAll() }
                    Button("AUCUN") { model.deselectAll() }.disabled(model.selectedItemIDs.isEmpty)
                }
                Spacer()
                Text("SÉLECTION : \(model.selectedItems.count) · \(ByteCountFormatter.string(fromByteCount: model.selectedSize, countStyle: .file))")
                    .font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(Palette.muted)
            }
            .buttonStyle(.plain)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(Palette.mint)
            LazyVStack(alignment: .leading, spacing: 7) {
                ForEach(model.displayedItems) { item in resultRow(item) }
            }
            Button { model.requestCleanup() } label: {
                Label(model.selectedPage == .trash ? "VIDER LA CORBEILLE" : "METTRE LA SÉLECTION À LA CORBEILLE", systemImage: model.selectedPage == .trash ? "trash.fill" : "trash")
                    .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.5)
                    .foregroundStyle(model.selectedItems.isEmpty ? Palette.muted : Palette.amber)
                    .padding(.horizontal, 10).padding(.vertical, 9)
                    .background(Palette.panelHighlight, in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .disabled(model.selectedPage == .trash ? model.displayedItems.isEmpty : model.selectedItems.isEmpty)
            .padding(.top, 3)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.panel.opacity(0.72), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line, lineWidth: 1))
    }

    private func resultRow(_ item: ScanItem) -> some View {
        Button { model.toggleSelection(item) } label: {
            HStack(spacing: 9) {
                Image(systemName: model.selectedItemIDs.contains(item.id) ? "checkmark.square.fill" : "square")
                    .foregroundStyle(model.selectedItemIDs.contains(item.id) ? Palette.mint : Palette.muted)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                    Text(item.detail).font(.system(size: 9, weight: .regular, design: .monospaced)).foregroundStyle(Palette.muted).lineLimit(1)
                }
                Spacer(minLength: 5)
                Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                    .font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(Palette.mint)
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .background(model.selectedItemIDs.contains(item.id) ? Palette.panelHighlight : Palette.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .disabled(!model.isSelectable(item))
    }

    private var storageCard: some View {
        HStack(spacing: 30) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    Image(systemName: "internaldrive").foregroundStyle(Palette.mint)
                    Text("DISQUE / VOLUME PRINCIPAL").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(1).foregroundStyle(Palette.muted)
                }
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(model.diskReport?.free ?? "— —").font(.system(size: 32, weight: .bold, design: .monospaced)).foregroundStyle(Palette.text)
                    Text("libres · capacité du disque").font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.line)
                        Capsule().fill(Palette.mint).frame(width: proxy.size.width * (model.diskReport?.usedFraction ?? 0.15))
                    }
                }
                .frame(height: 8)
                HStack {
                    Text("UTILISÉ : \(model.diskReport?.used ?? "—")").foregroundStyle(Palette.muted)
                    Spacer()
                    Text("TOTAL : \(model.diskReport?.total ?? "—")").foregroundStyle(Palette.muted)
                }.font(.system(size: 10, weight: .medium, design: .monospaced))
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button { model.scan() } label: {
                VStack(spacing: 9) {
                    Image(systemName: model.isScanning ? "hourglass" : "play.fill").font(.system(size: 14, weight: .semibold))
                    Text(model.isScanning ? "SCAN…" : model.hasScanned ? "REJOUER" : "SCAN").font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(1)
                }
                .foregroundStyle(Palette.mint)
                .frame(width: 92, height: 82)
                .background(Palette.background, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Palette.mint, lineWidth: 1))
            }
            .buttonStyle(.plain).disabled(model.isScanning)
        }
        .padding(23)
        .background(LinearGradient(colors: [Palette.panelHighlight, Palette.panel], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line, lineWidth: 1))
    }

    private func findingRow(_ finding: Finding) -> some View {
        Button { model.select(finding.page) } label: { findingLabel(finding) }
            .buttonStyle(.plain)
            .disabled(model.isScanning)
    }

    private func findingLabel(_ finding: Finding) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 4).fill(finding.tint.opacity(0.10)).frame(width: 30, height: 30)
                .overlay(Image(systemName: finding.icon).font(.system(size: 12)).foregroundStyle(finding.tint))
            VStack(alignment: .leading, spacing: 3) {
                Text(finding.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.text)
                Text(finding.detail).font(.system(size: 10)).foregroundStyle(Palette.muted)
            }
            Spacer()
            Text(finding.size.uppercased()).font(.system(size: 10, weight: .bold, design: .monospaced))
            Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.muted).padding(.leading, 5)
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(Palette.panel.opacity(0.76), in: RoundedRectangle(cornerRadius: 4))
    }
}
