import AppKit
import SwiftUI

@main
struct EpureApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 900, minHeight: 600)
        }
        .windowToolbarStyle(.unified)
    }
}

enum Brand {
    static let accent = Color(red: 0.16, green: 0.66, blue: 0.38)
}

/// Niveau de risque affiché en haut de chaque module.
enum Safety {
    case safe, check, careful, permanent

    var text: String {
        switch self {
        case .safe: "Sans risque"
        case .check: "À vérifier avant de supprimer"
        case .careful: "À manier avec prudence"
        case .permanent: "Suppression définitive"
        }
    }

    var icon: String {
        switch self {
        case .safe: "checkmark.shield.fill"
        case .check: "eye.fill"
        case .careful: "exclamationmark.triangle.fill"
        case .permanent: "xmark.octagon.fill"
        }
    }

    var color: Color {
        switch self {
        case .safe: Brand.accent
        case .check, .careful: .orange
        case .permanent: .red
        }
    }
}

enum Page: String, CaseIterable, Identifiable, Sendable {
    case home, performance, security, junk, largeFiles, duplicates, mail, apps, startup, trash

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Accueil"
        case .performance: "Performances"
        case .security: "Sécurité"
        case .junk: "Fichiers inutiles"
        case .largeFiles: "Gros fichiers"
        case .duplicates: "Doublons"
        case .mail: "Boîte mail"
        case .apps: "Applications"
        case .startup: "Démarrage"
        case .trash: "Corbeille"
        }
    }

    var icon: String {
        switch self {
        case .home: "house"
        case .performance: "gauge.with.dots.needle.67percent"
        case .security: "checkmark.shield"
        case .junk: "sparkles"
        case .largeFiles: "archivebox"
        case .duplicates: "doc.on.doc"
        case .mail: "envelope"
        case .apps: "square.grid.2x2"
        case .startup: "power"
        case .trash: "trash"
        }
    }

    var explanation: String {
        switch self {
        case .home: "Vue d’ensemble de ton Mac."
        case .security: "Vérifie les protections de macOS, les programmes qui se lancent tout seuls et tes fichiers, avec un antivirus."
        case .performance: "Utilisation du processeur et de la mémoire vive, en direct. Tu vois quelles apps ralentissent ton Mac et tu peux les quitter."
        case .junk: "Fichiers temporaires que les apps recréent toutes seules quand elles en ont besoin, et vieux journaux d’activité. Les supprimer est sans risque : ceux d’Apple ne sont pas cochés par prudence."
        case .largeFiles: "Les fichiers les plus lourds de tes dossiers Téléchargements, Documents et Bureau. Vérifie chacun avant de le jeter."
        case .duplicates: "Fichiers présents en plusieurs exemplaires identiques. Seules les copies sont listées : le fichier le plus ancien est toujours gardé."
        case .mail: "Repère ce qui encombre ta boîte de réception (newsletters, vieux messages, pièces jointes lourdes…) dans tous les comptes de l’app Mail. Rien ne bouge sans ton accord."
        case .apps: "Désinstalle une app avec les fichiers qu’elle a laissés sur ton Mac. Les apps d’Apple ne sont pas proposées."
        case .startup: "Petits programmes lancés à l’ouverture de session. Retirer ceux que tu n’utilises plus peut accélérer le démarrage."
        case .trash: "Ce que tu as déjà jeté. Vider la corbeille libère l’espace pour de bon."
        }
    }

    var safety: Safety {
        switch self {
        case .home, .performance, .security, .junk: .safe
        case .largeFiles, .duplicates, .mail, .apps: .check
        case .startup: .careful
        case .trash: .permanent
        }
    }

    var emptyMessage: String {
        switch self {
        case .home, .performance, .security, .mail: ""
        case .junk: "Aucun fichier inutile trouvé."
        case .largeFiles: "Aucun fichier ne dépasse la taille choisie."
        case .duplicates: "Aucun doublon trouvé."
        case .apps: "Aucune application tierce trouvée."
        case .startup: "Aucun programme ne se lance à l’ouverture de session."
        case .trash: "La corbeille est vide."
        }
    }
}

enum SortOrder: String, CaseIterable, Identifiable {
    case size, name, date

    var id: String { rawValue }

    var title: String {
        switch self {
        case .size: "Taille"
        case .name: "Nom"
        case .date: "Ancienneté"
        }
    }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

struct ContentView: View {
    @StateObject private var model = AppModel()
    @StateObject private var monitor = SystemMonitor()
    @StateObject private var clamAV = ClamAVManager()
    @StateObject private var mailCleaner = MailCleaner()
    @StateObject private var folderAccess = FolderAccessManager()

    var body: some View {
        NavigationSplitView {
            Sidebar(model: model)
                .navigationSplitViewColumnWidth(min: 210, ideal: 230)
        } detail: {
            Group {
                switch model.page {
                case .home: HomeView(model: model, monitor: monitor)
                case .performance: PerformanceView(monitor: monitor, model: model)
                case .security: SecurityView(clamAV: clamAV, model: model)
                case .mail: MailView(cleaner: mailCleaner)
                default: ModuleView(model: model, page: model.page)
                }
            }
            .navigationTitle(model.page.title)
            .overlay(alignment: .top) { NoticeBanner(model: model) }
        }
        .tint(Brand.accent)
        .sheet(isPresented: $folderAccess.isPresented) {
            FolderAccessOnboarding(manager: folderAccess)
                .frame(width: 520)
        }
        .alert(
            model.pending?.title ?? "",
            isPresented: Binding(get: { model.pending != nil }, set: { if !$0 { model.pending = nil } }),
            presenting: model.pending
        ) { pending in
            Button(pending.confirmTitle, role: .destructive) { model.confirm(pending) }
            Button("Annuler", role: .cancel) { }
        } message: { pending in
            Text(model.message(for: pending))
        }
    }
}

private struct Sidebar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        List(selection: Binding(get: { model.page }, set: { if let page = $0 { model.page = page } })) {
            Section("Mon Mac") {
                row(.home)
                row(.performance)
                row(.security)
            }
            Section("Faire de la place") {
                row(.junk)
                row(.largeFiles)
                row(.duplicates)
                row(.mail)
            }
            Section("Applications") {
                row(.apps)
                row(.startup)
            }
            Section {
                row(.trash)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let disk = model.disk {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: disk.usedFraction)
                        .tint(disk.usedFraction > 0.9 ? .red : Brand.accent)
                    Text("\(formatBytes(disk.free)) libres sur \(formatBytes(disk.total))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
            }
        }
    }

    private func row(_ page: Page) -> some View {
        Label(page.title, systemImage: page.icon)
            .badge(model.badge(for: page))
            .tag(page)
    }
}

private struct NoticeBanner: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let notice = model.notice {
            HStack(spacing: 10) {
                Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(notice.isError ? .orange : Brand.accent)
                Text(notice.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let action = notice.action {
                    Button(action.title) { model.perform(action) }
                }
                Button { model.notice = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Fermer")
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
