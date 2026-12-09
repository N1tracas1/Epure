import AppKit
import SwiftUI

struct ModuleView: View {
    @ObservedObject var model: AppModel
    let page: Page
    @State private var showHistory = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .safeAreaInset(edge: .bottom) {
            if let found = model.results[page], model.scanningPage != page, !found.isEmpty || (page == .trash && model.trashListingDenied) { actionBar }
        }
        .onAppear { model.scanIfNeeded(page) }
        .sheet(isPresented: $showHistory) { HistoryView() }
        .dropDestination(for: URL.self) { urls, _ in
            guard page == .apps, urls.contains(where: { $0.pathExtension == "app" }) else { return false }
            model.addApps(urls)
            return true
        }
    }

    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = String(localized: "Choisir")
        if panel.runModal() == .OK { model.addApps(panel.urls) }
    }

    // MARK: - En-tête

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeading(page: page)
            controls
            if page == .trash && model.trashListingDenied && model.results[page] != nil {
                infoNote("macOS ne laisse pas les apps lire la corbeille. Épure affiche ce qu’il y a mis lui-même, et peut les remettre à leur place. « Vider la corbeille » vide tout, via le Finder.",
                         button: "Tout afficher : donner l’accès complet au disque…",
                         help: "Dans les Réglages, active Épure dans « Accès complet au disque », puis relance l’app.") { model.openFullDiskAccessSettings() }
            }
            if page == .startup, model.scanningPage != page, model.results[page]?.contains(where: { $0.startup == .allUsers }) == true {
                infoNote("Les éléments « pour tous les utilisateurs » ont été installés avec un mot de passe administrateur : Épure les montre sans y toucher. Tu peux les couper dans les Réglages Système.",
                         button: "Ouvrir les réglages d’ouverture…",
                         help: "Réglages Système → Général → Ouverture, section « Autoriser en arrière-plan ».") { model.openLoginItemsSettings() }
            }
            if model.results[page] != nil, model.scanningPage != page {
                ForEach(model.notes[page] ?? [], id: \.self) { note in
                    Label(note, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .lineLimit(3)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }

    private var controls: some View {
        HStack(spacing: 14) {
            if page == .largeFiles {
                Picker("Taille minimale", selection: $model.largeFileMegabytes) {
                    ForEach(AppModel.largeFilePresets, id: \.self) { Text("\(thresholdLabel($0)) et plus").tag($0) }
                }
                .fixedSize()
            }
            if page == .duplicates {
                Picker("Taille minimale", selection: $model.duplicateMegabytes) {
                    ForEach(AppModel.duplicatePresets, id: \.self) { Text("\(thresholdLabel($0)) et plus").tag($0) }
                }
                .fixedSize()
            }
            if page != .startup {
                Picker("Trier par", selection: $model.sortOrder) {
                    ForEach(SortOrder.allCases) { Text($0.title).tag($0) }
                }
                .fixedSize()
            }
            Spacer()
            if page == .trash {
                Button { showHistory = true } label: { Label("Historique", systemImage: "clock.arrow.circlepath") }
                    .help("Tout ce qu’Épure a mis à la corbeille")
            }
            if page == .apps {
                Button { chooseApps() } label: { Label("Choisir une app…", systemImage: "plus.app") }
                    .help("Désinstaller une app rangée ailleurs que dans le dossier Applications")
            }
            if let found = model.results[page], found.contains(where: model.canSelect) {
                Button(model.allSelected(page) ? String(localized: "Tout désélectionner") : String(localized: "Tout sélectionner")) { model.toggleAll(page) }
            }
            Button { model.scan(page) } label: {
                Label("Analyser à nouveau", systemImage: "arrow.clockwise")
            }
            .disabled(model.isScanning)
        }
        .disabled(model.isScanning)
    }

    // MARK: - Contenu

    @ViewBuilder
    private var content: some View {
        if model.scanningPage == page || (model.scanningPage == .home && Page.homeScan.contains(page)) {
            VStack {
                Spacer()
                ScanProgressView(model: model).frame(maxWidth: 420)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if let found = model.results[page] {
            if found.isEmpty && page == .trash && model.trashListingDenied {
                ContentUnavailableView(
                    String(localized: "Contenu non visible"),
                    systemImage: "eye.slash",
                    description: Text("Épure n’a rien mis à la corbeille récemment. Ce qu’elle contient d’autre ne peut pas être affiché, mais tu peux quand même la vider.")
                )
            } else if found.isEmpty {
                if (model.notes[page] ?? []).isEmpty {
                    ContentUnavailableView("Rien à nettoyer ici", systemImage: "checkmark.seal", description: Text(page.emptyMessage))
                } else {
                    // Une partie n’a pas pu être lue : on ne prétend pas que tout est propre.
                    ContentUnavailableView("Rien trouvé dans ce qu’Épure a pu lire", systemImage: "eye.slash", description: Text("Une partie du disque n’a pas pu être analysée (voir l’avertissement ci-dessus)."))
                }
            } else {
                let items = model.items(for: page)
                ScrollViewReader { proxy in
                    List {
                        ForEach(items) { item in
                            ItemRow(model: model, item: item, selectable: model.canSelect(item))
                        }
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Toujours commencer par les plus gros éléments (ou le début du tri choisi).
                    .onAppear { if let first = items.first { proxy.scrollTo(first.id, anchor: .top) } }
                    .onChange(of: model.sortOrder) { if let first = model.items(for: page).first { proxy.scrollTo(first.id, anchor: .top) } }
                }
            }
        } else {
            ContentUnavailableView {
                Label(page.title, systemImage: page.icon)
            } description: {
                Text(model.isScanning ? String(localized: "Une autre analyse est en cours. Patiente quelques instants.") : String(localized: "Lance l’analyse pour voir ce qui peut être nettoyé."))
            } actions: {
                Button("Analyser") { model.scan(page) }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isScanning)
            }
        }
    }

    private func infoNote(_ text: LocalizedStringKey, button: LocalizedStringKey, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill").foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 4) {
                Text(text).lineLimit(4)
                Button(button, action: action)
                    .buttonStyle(.link)
                    .help(help)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(12)
        .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Barre d’action

    private var actionBar: some View {
        HStack(spacing: 14) {
            if page == .trash {
                let count = model.results[page]?.count ?? 0
                let selected = model.selectedItems(page).count
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.trashListingDenied ? String(localized: "\(count) élément(s) mis par Épure") : String(localized: "\(count) élément(s) dans la corbeille")).font(.headline)
                    Text(selected > 0 ? String(localized: "\(selected) coché(s) à remettre en place") : count > 0 ? (model.trashListingDenied ? String(localized: "Au moins \(formatBytes(model.totalSize(page))) récupérables") : String(localized: "\(formatBytes(model.totalSize(page))) récupérables")) : String(localized: "Le reste du contenu n’est pas visible"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if selected > 0 {
                    Button { model.restoreSelection() } label: {
                        Label("Remettre à leur place", systemImage: "arrow.uturn.backward")
                    }
                    .controlSize(.large)
                }
                Button("Ouvrir dans le Finder") { model.openTrash() }
                    .controlSize(.large)
                Button(role: .destructive) { model.pending = .emptyTrash } label: {
                    Label(model.isEmptyingTrash ? String(localized: "Vidage…") : String(localized: "Vider la corbeille"), systemImage: "trash.slash")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(model.isEmptyingTrash)
            } else {
                let count = model.selectedItems(page).count
                VStack(alignment: .leading, spacing: 2) {
                    Text(count == 0 ? String(localized: "Rien de sélectionné") : String(localized: "\(count) élément(s) sélectionné(s)")).font(.headline)
                    Text(count == 0 ? String(localized: "Coche ce que tu veux supprimer") : page == .startup ? String(localized: "Ne se lanceront plus à l’ouverture de session") : String(localized: "\(formatBytes(model.selectedSize(page))) à libérer"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.pending = .moveToTrash(page) } label: {
                    Label(page == .apps ? String(localized: "Désinstaller") : page == .startup ? String(localized: "Retirer du démarrage") : String(localized: "Mettre à la corbeille"), systemImage: page == .startup ? "minus.circle" : "trash")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(count == 0 || model.isScanning)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

private struct ItemRow: View {
    @ObservedObject var model: AppModel
    let item: ScanItem
    let selectable: Bool

    var body: some View {
        let isExpanded = model.expandedItemIDs.contains(item.id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if selectable {
                    Toggle("", isOn: Binding(get: { model.isSelected(item) }, set: { _ in model.toggle(item) }))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                }
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                    .resizable()
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Text(item.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if !item.related.isEmpty {
                    Button { model.toggleExpanded(item) } label: {
                        Label("\(model.includedRelated(item).count) fichier(s) lié(s)", systemImage: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Voir les fichiers laissés par cette app et choisir ceux à garder")
                }
                VStack(alignment: .trailing, spacing: 2) {
                    // Au démarrage, la taille d’un réglage ne dit rien de ce qu’on gagne.
                    if item.kind != .startup {
                        Text(formatBytes(model.effectiveSize(item)))
                            .font(.body.weight(.semibold))
                            .monospacedDigit()
                    }
                    Text(model.dateLabel(item))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(minWidth: 110, alignment: .trailing)
                if case .browserExtension(let browserExtension) = item.startup {
                    Button("Gérer…") { model.manage(browserExtension) }
                        .controlSize(.small)
                        .help("Ouvre le navigateur sur la page de cette extension, pour la désactiver ou la retirer")
                }
                Button { model.revealInFinder(item.url) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless)
                    .help("Afficher dans le Finder")
            }
            .contentShape(Rectangle())
            .onTapGesture { if selectable { model.toggle(item) } }

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Décoche un fichier pour le garder.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(item.related) { file in
                        RelatedRow(model: model, file: file)
                    }
                }
                .padding(.leading, selectable ? 62 : 42)
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Afficher dans le Finder") { model.revealInFinder(item.url) }
            if selectable {
                Button(model.isSelected(item) ? String(localized: "Décocher") : String(localized: "Cocher")) { model.toggle(item) }
            }
        }
    }
}

private struct RelatedRow: View {
    @ObservedObject var model: AppModel
    let file: RelatedFile

    var body: some View {
        let included = !model.excludedRelatedIDs.contains(file.id)
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { included }, set: { _ in model.toggleRelated(file) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
            Text(file.url.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))
                .font(.caption)
                .foregroundStyle(included ? .primary : .secondary)
                .strikethrough(!included)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(formatBytes(file.size))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button { model.revealInFinder(file.url) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless)
                .font(.caption)
                .help("Afficher dans le Finder")
        }
    }
}

/// Journal de ce qu’Épure a mis à la corbeille (History.swift).
struct HistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var entries = History.load()
    @State private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Historique").font(.title2.bold())
            Text("Tout ce qu’Épure a mis à la corbeille, gardé sur ce Mac seulement.").foregroundStyle(.secondary)
            if entries.isEmpty {
                Text("Rien pour l’instant.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(entries) {
                    TableColumn("Date") { Text($0.date.formatted(date: .abbreviated, time: .shortened)) }.width(140)
                    TableColumn("Emplacement") { Text(($0.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).help($0.path) }
                    TableColumn("Taille") { Text(formatBytes($0.size)) }.width(80)
                }
            }
            HStack {
                Button("Effacer l’historique", role: .destructive) { confirmClear = true }.disabled(entries.isEmpty)
                Spacer()
                Button("Fermer") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: 420)
        .confirmationDialog("Effacer l’historique ?", isPresented: $confirmClear) {
            Button("Effacer", role: .destructive) { History.save([]); entries = [] }
        } message: {
            Text("Seul le journal est effacé : les fichiers restent dans la corbeille.")
        }
    }
}

/// Icône, titre, niveau de prudence et explication d’une rubrique.
struct PageHeading<Trailing: View>: View {
    let page: Page
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: page.icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(page.safety.color)
                .frame(width: 46, height: 46)
                .background(page.safety.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text(page.title).font(.title2.bold())
                    Label(page.safety.text, systemImage: page.safety.icon)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(page.safety.color)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(page.safety.color.opacity(0.12), in: Capsule())
                        .fixedSize()
                }
                // Pas de fixedSize ici : au-dessus d’une List, il fait déborder toute la fenêtre.
                Text(page.explanation)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
            Spacer(minLength: 0)
            trailing
        }
    }
}

extension PageHeading where Trailing == EmptyView {
    init(page: Page) { self.init(page: page) { EmptyView() } }
}
