import SwiftUI

struct PhotosView: View {
    @ObservedObject var cleaner: PhotoCleaner
    @State private var category: PhotoCategory = .similar
    @State private var preview: PhotoInfo?

    private var visible: [PhotoInfo] { cleaner.items(category) }
    private var selected: [PhotoInfo] { visible.filter { cleaner.selection.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                PageHeading(page: .photos) {
                    if cleaner.phase == .ready {
                        Button { cleaner.analyze() } label: { Label("Analyser à nouveau", systemImage: "arrow.clockwise") }
                    }
                }
                if let outcome = cleaner.outcome {
                    Label(outcome.text, systemImage: outcome.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(outcome.isError ? .orange : Brand.accent)
                        .lineLimit(3)
                }
                if cleaner.phase == .ready { categoryPicker }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            Divider()
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .safeAreaInset(edge: .bottom) { if cleaner.phase == .ready, !visible.isEmpty { actionBar } }
        .sheet(item: $preview) { photo in PhotoPreview(photo: photo, cleaner: cleaner) }
    }

    private var categoryPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(PhotoCategory.allCases) { item in
                    let items = cleaner.items(item)
                    Button { category = item } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(item.title, systemImage: item.icon).font(.callout.weight(.medium))
                            Text(summary(items)).font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(category == item ? Brand.accent.opacity(0.18) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(category.criteria).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            if category == .similar {
                Picker("Ressemblance", selection: $cleaner.similarity) {
                    ForEach(Similarity.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .help("Change les groupes tout de suite, sans relancer l’analyse")
            }
        }
    }

    private func summary(_ items: [PhotoInfo]) -> String {
        let size = items.reduce(0) { $0 + $1.size }
        return size > 0 ? String(localized: "\(items.count) élément(s) · \(formatBytes(size))") : String(localized: "\(items.count) élément(s)")
    }

    @ViewBuilder
    private var content: some View {
        switch cleaner.phase {
        case .idle:
            ContentUnavailableView {
                Label("Trouver les photos semblables", systemImage: Page.photos.icon)
            } description: {
                Text("Épure compare les photos prises à moins d’une minute d’écart dans l’app Photos, avec la reconnaissance d’images de macOS, sur ton Mac. Il repère aussi les vieilles captures d’écran et les vidéos lourdes. Rien n’est envoyé ni modifié pendant l’analyse. macOS te demandera d’autoriser l’accès à tes photos.")
            } actions: {
                Button("Analyser mes photos") { cleaner.analyze() }.buttonStyle(.borderedProminent)
            }
        case .denied:
            ContentUnavailableView {
                Label("Autorisation nécessaire", systemImage: "lock")
            } description: {
                Text("Épure n’a pas accès à tes photos. Active Épure dans Réglages Système → Confidentialité et sécurité → Photos, puis réessaie.")
            } actions: {
                Button("Ouvrir les Réglages") { cleaner.openPrivacySettings() }
                Button("Réessayer") { cleaner.analyze() }.buttonStyle(.borderedProminent)
            }
        case .analyzing(let done, let total):
            VStack(spacing: 10) {
                if total > 0 {
                    ProgressView(value: Double(done), total: Double(total)).frame(maxWidth: 360)
                    Text("\(done) sur \(total) photos comparées…").foregroundStyle(.secondary)
                } else {
                    ProgressView()
                    Text("Lecture de la photothèque…").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            if visible.isEmpty {
                ContentUnavailableView("Rien dans cette catégorie", systemImage: "checkmark.seal",
                                       description: Text("Ta photothèque est propre de ce côté-là."))
            } else {
                ScrollView {
                    if category == .similar {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(cleaner.groups) { group in groupView(group) }
                        }
                        .padding(24)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], alignment: .leading, spacing: 10) {
                            ForEach(visible) { tile($0, kept: false) }
                        }
                        .padding(24)
                    }
                }
            }
        }
    }

    private func groupView(_ group: PhotoGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(group.photos[0].date.formatted(date: .long, time: .shortened)) · \(group.photos.count) photos")
                .font(.headline)
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(group.photos) { photo in tile(photo, kept: photo.id == group.keep) }
                }
            }
        }
    }

    private func tile(_ photo: PhotoInfo, kept: Bool) -> some View {
        let selected = cleaner.selection.contains(photo.id)
        let toggle: () -> Void = { if selected { cleaner.selection.remove(photo.id) } else { cleaner.selection.insert(photo.id) } }
        return VStack(alignment: .leading, spacing: 4) {
            picture(photo, selected: selected, kept: kept)
                .contentShape(Rectangle())
                .onTapGesture { toggle() }
                .help(selected ? String(localized: "Sera supprimée. Clique pour la garder.") : String(localized: "Gardée. Clique pour la supprimer."))
                .accessibilityElement()
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(selected ? String(localized: "Photo à supprimer") : String(localized: "Photo gardée"))
                .accessibilityAction { toggle() }
                .overlay(alignment: .bottomTrailing) {
                    Button { preview = photo } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .padding(5)
                            .background(.thinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                    .help("Agrandir")
                    .accessibilityLabel("Agrandir")
                }
            Text(caption(photo)).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: 150, alignment: .leading)
        }
    }

    private func picture(_ photo: PhotoInfo, selected: Bool, kept: Bool) -> some View {
        PhotoThumbnail(id: photo.id, side: 300)
            .frame(width: 150, height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .opacity(selected ? 0.55 : 1)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.red : Color.clear, lineWidth: 3))
            .overlay(alignment: .topTrailing) {
                Image(systemName: selected ? "trash.circle.fill" : "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.white, selected ? Color.red : Brand.accent)
                    .padding(6)
            }
            .overlay(alignment: .bottomLeading) {
                if kept && !selected {
                    Text(photo.isFavorite ? String(localized: "Favorite") : String(localized: "Suggérée"))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.thinMaterial, in: Capsule())
                        .padding(6)
                }
            }
    }

    private func caption(_ photo: PhotoInfo) -> String {
        var parts: [String] = []
        if photo.duration > 0 { parts.append(Duration.seconds(photo.duration).formatted(.time(pattern: .minuteSecond))) }
        if photo.size > 0 { parts.append(formatBytes(photo.size)) }
        if category != .similar { parts.append(photo.date.formatted(date: .abbreviated, time: .omitted)) }
        return parts.joined(separator: " · ")
    }

    private var actionBar: some View {
        let size = selected.reduce(0) { $0 + $1.size }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selected.isEmpty ? String(localized: "Rien de sélectionné") : String(localized: "\(selected.count) élément(s) à supprimer")).font(.headline)
                    + Text(size > 0 ? " · \(formatBytes(size))" : "").font(.headline)
                Text("Ils iront dans « Supprimés récemment » de Photos, et sur tes autres appareils si Photos iCloud est activé.")
                    .foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if !visible.isEmpty, category != .similar {
                let all = selected.count == visible.count
                Button(all ? String(localized: "Tout désélectionner") : String(localized: "Tout sélectionner")) {
                    if all { cleaner.selection.subtract(visible.map(\.id)) } else { cleaner.selection.formUnion(visible.map(\.id)) }
                }
            }
            Button(role: .destructive) { cleaner.delete(category) } label: {
                Label("Supprimer dans Photos", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .disabled(selected.isEmpty)
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

/// Une photo en grand, avec de quoi la retrouver dans Photos.
private struct PhotoPreview: View {
    let photo: PhotoInfo
    @ObservedObject var cleaner: PhotoCleaner
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            PhotoThumbnail(id: photo.id, side: 1400, fit: true)
                .frame(minWidth: 640, idealWidth: 900, minHeight: 440, idealHeight: 640)
            HStack {
                Text(photo.date.formatted(date: .long, time: .shortened)) + Text(photo.size > 0 ? " · \(formatBytes(photo.size))" : "")
                Spacer()
                Button("Ouvrir dans Photos") { cleaner.revealInPhotos(photo.id) }
                    .help("Montre cet élément dans l’app Photos")
                Button("Fermer") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
    }
}

/// Vignette d’une photo, chargée à l’affichage.
private struct PhotoThumbnail: View {
    let id: String
    let side: CGFloat
    var fit = false
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                let picture = Image(decorative: image, scale: 1).resizable()
                if fit { picture.scaledToFit() } else { picture.scaledToFill() }
            } else {
                Rectangle().fill(.quaternary).overlay { if fit { ProgressView() } }
            }
        }
        .task(id: id) {
            let id = id, side = side
            // En grand : la vignette locale tout de suite, puis la version nette (téléchargée au besoin).
            if fit { image = await Task.detached { PhotoCleaner.thumbnail(id, side: 300) }.value }
            if let sharp = await Task.detached(operation: { PhotoCleaner.thumbnail(id, side: side, download: fit) }).value { image = sharp }
        }
    }
}
