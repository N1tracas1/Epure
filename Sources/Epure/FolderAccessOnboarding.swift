import AppKit
import SwiftUI

struct FolderAccessPermission: Identifiable, Sendable {
    let id: String
    let title: String
    let path: String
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
            FolderAccessPermission(id: "desktop", title: "Bureau", path: "\(home)/Desktop"),
            FolderAccessPermission(id: "documents", title: "Documents", path: "\(home)/Documents"),
            FolderAccessPermission(id: "downloads", title: "Téléchargements", path: "\(home)/Downloads")
        ]
        isPresented = !UserDefaults.standard.bool(forKey: Self.completedKey)
    }

    func requestAccess() {
        guard !isRequesting else { return }
        isRequesting = true
        didFinishRequest = false
        let targets = permissions.map { (id: $0.id, path: $0.path) }

        Task {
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

    func openFullDiskAccessSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") else { return }
        NSWorkspace.shared.open(url)
    }
}

struct FolderAccessOnboarding: View {
    @ObservedObject var manager: FolderAccessManager

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Text("╭─").foregroundStyle(Palette.mint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("AUTORISATIONS LOCALES")
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .tracking(1)
                    Text("épure@mac · configuration initiale")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Palette.muted)
                }
            }

            Text("Autorise l’analyse des fichiers volumineux et des doublons dans ces trois dossiers. Épuré les parcourt en lecture seule ; macOS te demandera de confirmer chaque accès.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 7) {
                ForEach(manager.permissions) { permission in
                    HStack(spacing: 10) {
                        Image(systemName: permission.isAllowed == true ? "checkmark.circle.fill" : permission.isAllowed == false ? "xmark.circle.fill" : "circle.dashed")
                            .foregroundStyle(permission.isAllowed == true ? Palette.mint : permission.isAllowed == false ? Palette.amber : Palette.muted)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(permission.title).font(.system(size: 12, weight: .semibold))
                            Text(permission.path).font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
                        }
                        Spacer()
                        Text(status(for: permission))
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(permission.isAllowed == true ? Palette.mint : permission.isAllowed == false ? Palette.amber : Palette.muted)
                    }
                    .padding(10)
                    .background(Palette.panel, in: RoundedRectangle(cornerRadius: 5))
                }
            }

            if manager.didFinishRequest && manager.permissions.contains(where: { $0.isAllowed == false }) {
                Text("Un accès a été refusé ou bloqué. Tu peux le modifier dans Réglages Système → Confidentialité et sécurité → Fichiers et dossiers. macOS mémorise tes choix.")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.amber)
                    .fixedSize(horizontal: false, vertical: true)
            } else if manager.didFinishRequest {
                Text("Les accès disponibles sont prêts. macOS mémorise tes choix pour les prochaines ouvertures.")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.mint)
            }

            Rectangle().fill(Palette.line).frame(height: 1)

            VStack(alignment: .leading, spacing: 8) {
                Text("ACCÈS COMPLET AU DISQUE · FACULTATIF")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(0.5)
                    .foregroundStyle(Palette.muted)
                Text("macOS ne propose pas de demande automatique pour cet accès. Les fonctions actuelles d’Épuré n’en ont pas besoin. Tu peux l’activer manuellement dans les réglages si tu souhaites étendre le périmètre plus tard.")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("OUVRIR LES RÉGLAGES DE CONFIDENTIALITÉ ↗") {
                    manager.openFullDiskAccessSettings()
                }
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .buttonStyle(.plain)
                .foregroundStyle(Palette.mint)
            }

            HStack {
                Button("PLUS TARD") { manager.remindLater() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Palette.muted)
                    .disabled(manager.isRequesting)
                Spacer()
                if manager.didFinishRequest {
                    Button("CONTINUER") { manager.finish() }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(Palette.mint)
                } else {
                    Button(manager.isRequesting ? "DEMANDE EN COURS…" : "DEMANDER LES ACCÈS") {
                        manager.requestAccess()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(Palette.mint)
                    .disabled(manager.isRequesting)
                }
            }
        }
        .padding(22)
        .background(Palette.background)
    }

    private func status(for permission: FolderAccessPermission) -> String {
        switch permission.isAllowed {
        case .some(true): "AUTORISÉ"
        case .some(false): "REFUSÉ / BLOQUÉ"
        case .none: "À DEMANDER"
        }
    }
}
