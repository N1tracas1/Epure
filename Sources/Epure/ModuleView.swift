import AppKit
import SwiftUI

struct ModuleView: View {
    @ObservedObject var model: AppModel
    let page: Page

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .safeAreaInset(edge: .bottom) {
            if let found = model.results[page], !found.isEmpty, model.scanningPage != page { actionBar }
        }
        .onAppear { model.scanIfNeeded(page) }
    }

    // MARK: - En-tête

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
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
                    }
                    Text(page.explanation)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            controls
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
            Picker("Trier par", selection: $model.sortOrder) {
                ForEach(SortOrder.allCases) { Text($0.title).tag($0) }
            }
            .fixedSize()
            Spacer()
            if page != .trash, let found = model.results[page], !found.isEmpty {
                Button(model.allSelected(page) ? "Tout décocher" : "Tout cocher") { model.toggleAll(page) }
            }
            Button { model.scan(page) } label: {
                Label("Analyser à nouveau", systemImage: "arrow.clockwise")
            }
            .disabled(model.isScanning)
        }
        .disabled(model.scanningPage == page)
    }

    // MARK: - Contenu

    @ViewBuilder
    private var content: some View {
        if model.scanningPage == page || (model.scanningPage == .home && [.junk, .largeFiles, .trash].contains(page)) {
            VStack {
                Spacer()
                ScanProgressView(model: model).frame(maxWidth: 420)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if let found = model.results[page] {
            if found.isEmpty {
                ContentUnavailableView("Rien à nettoyer ici", systemImage: "checkmark.seal", description: Text(page.emptyMessage))
            } else {
                List {
                    ForEach(model.items(for: page)) { item in
                        ItemRow(model: model, item: item, selectable: page != .trash)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        } else {
            ContentUnavailableView {
                Label(page.title, systemImage: page.icon)
            } description: {
                Text(model.isScanning ? "Une autre analyse est en cours. Patiente quelques instants." : "Lance l’analyse pour voir ce qui peut être nettoyé.")
            } actions: {
                Button("Analyser") { model.scan(page) }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isScanning)
            }
        }
    }

    // MARK: - Barre d’action

    private var actionBar: some View {
        HStack(spacing: 14) {
            if page == .trash {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(model.results[page]?.count ?? 0) élément(s) dans la corbeille").font(.headline)
                    Text("\(formatBytes(model.totalSize(page))) récupérables").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Ouvrir dans le Finder") { model.openTrash() }
                    .controlSize(.large)
                Button(role: .destructive) { model.pending = .emptyTrash } label: {
                    Label("Vider la corbeille", systemImage: "trash.slash")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
            } else {
                let count = model.selectedItems(page).count
                VStack(alignment: .leading, spacing: 2) {
                    Text(count == 0 ? "Rien de sélectionné" : "\(count) élément(s) sélectionné(s)").font(.headline)
                    Text(count == 0 ? "Coche ce que tu veux supprimer" : "\(formatBytes(model.selectedSize(page))) à libérer")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.pending = .moveToTrash(page) } label: {
                    Label(page == .apps ? "Désinstaller" : "Mettre à la corbeille", systemImage: "trash")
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
                    Text(formatBytes(model.effectiveSize(item)))
                        .font(.body.weight(.semibold))
                        .monospacedDigit()
                    Text(model.dateLabel(item))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(minWidth: 110, alignment: .trailing)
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
                Button(model.isSelected(item) ? "Décocher" : "Cocher") { model.toggle(item) }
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
