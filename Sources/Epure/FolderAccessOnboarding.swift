import AppKit
import SwiftUI

struct FolderAccessPermission: Identifiable, Sendable {
    let id: String
    let title: String
    let path: String
    let icon: String
    var isAllowed: Bool?
}

@MainActor
final class FolderAccessManager: ObservableObject {
    private static let completedKey = "fr.epure.folder-access-onboarding-completed"

    @Published var isPresented: Bool
    @Published private(set) var permissions: [FolderAccessPermission]
    @Published private(set) var isRequesting = false
    @Published private(set) var didFinishRequest = false

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        permissions = [
            FolderAccessPermission(id: "desktop", title: String(localized: "Bureau"), path: "\(home)/Desktop", icon: "menubar.dock.rectangle"),
            FolderAccessPermission(id: "documents", title: String(localized: "Documents"), path: "\(home)/Documents", icon: "doc"),
            FolderAccessPermission(id: "downloads", title: String(localized: "Téléchargements"), path: "\(home)/Downloads", icon: "arrow.down.circle")
        ]
        isPresented = !UserDefaults.standard.bool(forKey: Self.completedKey)
    }

    func requestAccess() {
        guard !isRequesting else { return }
        isRequesting = true
        didFinishRequest = false
        let targets = permissions.map { (id: $0.id, path: $0.path) }

        Task {
            // Lire chaque dossier déclenche la demande d’autorisation de macOS.
            let outcomes = await Task.detached(priority: .userInitiated) {
                targets.map { target -> (String, Bool) in
                    do {
                        _ = try FileManager.default.contentsOfDirectory(atPath: target.path)
                        return (target.id, true)
                    } catch {
                        return (target.id, false)
                    }
                }
            }.value

            let allowedByID = Dictionary(uniqueKeysWithValues: outcomes)
            permissions = permissions.map { permission in
                var updated = permission
                updated.isAllowed = allowedByID[permission.id] ?? false
                return updated
            }
            isRequesting = false
            didFinishRequest = true
        }
    }

    func finish() {
        UserDefaults.standard.set(true, forKey: Self.completedKey)
        isPresented = false
    }

    func remindLater() {
        isPresented = false
    }

    func openPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") else { return }
        NSWorkspace.shared.open(url)
    }
}

struct FolderAccessOnboarding: View {
    @ObservedObject var manager: FolderAccessManager

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Bienvenue dans Épure").font(.title2.bold())
                    Text("Faisons un peu de place sur ton Mac.").foregroundStyle(.secondary)
                }
            }

            Text("Pour trouver tes gros fichiers et tes doublons, Épure a besoin de regarder dans ces trois dossiers. Il ne modifie rien sans ton accord, et rien ne quitte ton Mac. macOS va te demander de confirmer chaque accès.")
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 8) {
                ForEach(manager.permissions) { permission in
                    HStack(spacing: 12) {
                        Image(systemName: permission.icon)
                            .frame(width: 22)
                            .foregroundStyle(Brand.accent)
                        Text(permission.title)
                        Spacer()
                        status(for: permission)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            if manager.didFinishRequest && manager.permissions.contains(where: { $0.isAllowed == false }) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Un accès a été refusé. Épure fonctionnera quand même, sans ce dossier. Tu peux changer d’avis dans les Réglages Système.")
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Ouvrir les Réglages Système") { manager.openPrivacySettings() }
                            .buttonStyle(.link)
                    }
                }
                .font(.callout)
            }

            HStack {
                Button("Plus tard") { manager.remindLater() }
                    .disabled(manager.isRequesting)
                Spacer()
                if manager.didFinishRequest {
                    Button("Commencer") { manager.finish() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(manager.isRequesting ? String(localized: "Demande en cours…") : String(localized: "Autoriser l’accès")) { manager.requestAccess() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(manager.isRequesting)
                }
            }
            .controlSize(.large)
        }
        .padding(28)
        .tint(Brand.accent)
    }

    @ViewBuilder
    private func status(for permission: FolderAccessPermission) -> some View {
        switch permission.isAllowed {
        case .some(true):
            Label("Autorisé", systemImage: "checkmark.circle.fill").foregroundStyle(Brand.accent)
        case .some(false):
            Label("Refusé", systemImage: "xmark.circle.fill").foregroundStyle(.orange)
        case .none:
            Text("En attente").foregroundStyle(.secondary)
        }
    }
}
