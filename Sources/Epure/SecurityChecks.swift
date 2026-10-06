import Foundation
import Security

/// Une protection intégrée à macOS et son état.
struct ProtectionStatus: Identifiable, Sendable {
    let id: String
    let title: String
    let explanation: String
    let isOn: Bool
    /// Faux si l’outil de vérification n’a pas répondu : l’état est inconnu, ni actif ni désactivé.
    var isKnown = true
    let detail: String
    /// Réglage à ouvrir pour l’activer ; nil si impossible depuis les Réglages (ex. SIP).
    let settingsURL: String?
}

/// Élément vérifié (programme au démarrage ou app) dont la signature pose question.
struct AuditFinding: Identifiable, Sendable {
    enum Level: Sendable { case warning, danger }

    let id: String
    let name: String
    let location: String
    let reason: String
    let level: Level
    let url: URL
}

struct AuditReport: Sendable {
    let checkedCount: Int
    let findings: [AuditFinding]
    /// Éléments dont la signature ou le contenu n’a pas pu être lu : ni sûrs ni suspects.
    var unverifiable = 0
}

enum SecurityChecks {
    // MARK: - Protections de macOS

    static func protections() -> [ProtectionStatus] {
        let gatekeeper = run("/usr/sbin/spctl", ["--status"])
        let sip = run("/usr/bin/csrutil", ["status"])
        let fileVault = run("/usr/bin/fdesetup", ["status"])
        let firewall = run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"])
        /// État d’une protection d’après la réponse de son outil ; inconnu si l’outil n’a pas répondu.
        func status(_ output: String?, on marker: String, onText: String, offText: String) -> (isOn: Bool, isKnown: Bool, detail: String) {
            guard let output else { return (false, false, String(localized: "Indisponible")) }
            let isOn = output.contains(marker)
            return (isOn, true, isOn ? onText : offText)
        }
        let gatekeeperState = status(gatekeeper, on: "enabled", onText: String(localized: "Actif"), offText: String(localized: "Désactivé"))
        let sipState = status(sip, on: "enabled", onText: String(localized: "Active"), offText: String(localized: "Désactivée (se réactive depuis le mode de récupération)"))
        let fileVaultState = status(fileVault, on: "is On", onText: String(localized: "Activé"), offText: String(localized: "Désactivé"))
        let firewallState = status(firewall, on: "enabled", onText: String(localized: "Actif"), offText: String(localized: "Désactivé"))

        let xprotectPlist = "/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist"
        let xprotectVersion = NSDictionary(contentsOfFile: xprotectPlist)?["CFBundleShortVersionString"] as? String
        let xprotectDate = (try? FileManager.default.attributesOfItem(atPath: xprotectPlist)[.modificationDate]) as? Date
        let xprotectDetail = [
            xprotectVersion.map { String(localized: "Version \($0)") },
            xprotectDate.map { String(localized: "mise à jour le \($0.formatted(date: .abbreviated, time: .omitted))") }
        ].compactMap { $0 }.joined(separator: ", ")

        return [
            ProtectionStatus(
                id: "xprotect", title: "XProtect",
                explanation: String(localized: "L’antivirus intégré à macOS, mis à jour automatiquement par Apple."),
                isOn: xprotectVersion != nil, detail: xprotectDetail.isEmpty ? String(localized: "Introuvable") : xprotectDetail,
                settingsURL: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"
            ),
            ProtectionStatus(
                id: "gatekeeper", title: "Gatekeeper",
                explanation: String(localized: "Bloque les apps qui n’ont pas été vérifiées par Apple."),
                isOn: gatekeeperState.isOn, isKnown: gatekeeperState.isKnown, detail: gatekeeperState.detail,
                settingsURL: "x-apple.systempreferences:com.apple.preference.security?General"
            ),
            ProtectionStatus(
                id: "sip", title: String(localized: "Protection de l’intégrité du système"),
                explanation: String(localized: "Empêche toute modification des fichiers de macOS, même par un logiciel malveillant."),
                isOn: sipState.isOn, isKnown: sipState.isKnown, detail: sipState.detail,
                settingsURL: nil
            ),
            ProtectionStatus(
                id: "filevault", title: "FileVault",
                explanation: String(localized: "Chiffre ton disque : en cas de vol, tes données restent illisibles."),
                isOn: fileVaultState.isOn, isKnown: fileVaultState.isKnown, detail: fileVaultState.detail,
                settingsURL: "x-apple.systempreferences:com.apple.preference.security?FileVault"
            ),
            ProtectionStatus(
                id: "firewall", title: String(localized: "Pare-feu"),
                explanation: String(localized: "Bloque les connexions entrantes non désirées, utile sur les Wi-Fi publics."),
                isOn: firewallState.isOn, isKnown: firewallState.isKnown, detail: firewallState.detail,
                settingsURL: "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall"
            )
        ]
    }

    // MARK: - Programmes au démarrage et apps

    static func audit(progress: ScanProgress) -> AuditReport {
        let manager = FileManager.default
        let home = manager.homeDirectoryForCurrentUser
        var findings: [AuditFinding] = []
        var checked = 0
        var unverifiable = 0

        let launchFolders = [
            home.appendingPathComponent("Library/LaunchAgents"),
            URL(fileURLWithPath: "/Library/LaunchAgents"),
            URL(fileURLWithPath: "/Library/LaunchDaemons")
        ]
        let plists = launchFolders.flatMap { folder -> [URL] in
            guard let children = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else {
                if manager.fileExists(atPath: folder.path) { unverifiable += 1 }
                return []
            }
            return children.filter { $0.pathExtension == "plist" }
        }
        let appRoots = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        let apps = appRoots.flatMap { root in
            ((try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []).filter {
                $0.pathExtension == "app" && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
            }
        }
        let total = Double(plists.count + apps.count)

        for plist in plists {
            progress.report(Double(checked) / total, String(localized: "Démarrage · \(plist.lastPathComponent)"))
            checked += 1
            let location = plist.path.replacingOccurrences(of: home.path, with: "~")
            guard let info = NSDictionary(contentsOf: plist) else {
                findings.append(AuditFinding(id: plist.path, name: plist.deletingPathExtension().lastPathComponent, location: location, reason: String(localized: "Fichier de démarrage illisible ou corrompu"), level: .warning, url: plist))
                continue
            }
            let arguments = (info["ProgramArguments"] as? [String]) ?? []
            guard let program = (info["Program"] as? String) ?? arguments.first else {
                unverifiable += 1
                continue
            }
            let name = plist.deletingPathExtension().lastPathComponent
            let executable = URL(fileURLWithPath: program)

            if !manager.fileExists(atPath: program) {
                findings.append(AuditFinding(id: plist.path, name: name, location: location, reason: String(localized: "Lance un programme qui n’existe plus (reste d’une app désinstallée)"), level: .warning, url: plist))
                continue
            }
            if isSuspiciousPath(program, home: home.path) {
                findings.append(AuditFinding(id: plist.path, name: name, location: location, reason: String(localized: "Lance un programme caché ou placé dans un dossier temporaire : \(program)"), level: .danger, url: plist))
                continue
            }
            let interpreters = ["sh", "bash", "zsh", "python", "python3", "perl", "ruby", "osascript", "node"]
            if interpreters.contains(executable.lastPathComponent), arguments.count > 1 {
                let script = arguments.dropFirst().first { !$0.hasPrefix("-") } ?? arguments[1]
                findings.append(AuditFinding(id: plist.path, name: name, location: location, reason: String(localized: "Lance un script (\(executable.lastPathComponent) \(script)) : vérifie que tu le connais"), level: .warning, url: plist))
                continue
            }
            switch signatureProblem(executable) {
            case .unreadable: unverifiable += 1
            case .problem(let text, let level):
                findings.append(AuditFinding(id: plist.path, name: name, location: location, reason: text.program, level: level, url: plist))
            case .fine: break
            }
        }

        for app in apps {
            progress.report(Double(checked) / total, String(localized: "Applications · \(app.deletingPathExtension().lastPathComponent)"))
            checked += 1
            switch signatureProblem(app) {
            case .unreadable: unverifiable += 1
            case .problem(let text, let level):
                findings.append(AuditFinding(id: app.path, name: app.deletingPathExtension().lastPathComponent, location: app.path.replacingOccurrences(of: home.path, with: "~"), reason: text.app, level: level, url: app))
            case .fine: break
            }
        }

        let ordered = findings.sorted { ($0.level == .danger ? 0 : 1, $0.name) < ($1.level == .danger ? 0 : 1, $1.name) }
        return AuditReport(checkedCount: checked - unverifiable, findings: ordered, unverifiable: unverifiable)
    }

    private static func isSuspiciousPath(_ path: String, home: String) -> Bool {
        let temporary = ["/tmp/", "/private/tmp/", "/private/var/tmp/", "/var/tmp/", "/Users/Shared/"]
        if temporary.contains(where: path.hasPrefix) { return true }
        // Un composant caché (« .quelquechose ») dans le chemin, hors dossiers d’outils connus.
        let components = path.split(separator: "/").dropLast()
        return components.contains { $0.hasPrefix(".") && ![".local", ".cargo", ".nvm", ".pyenv", ".rbenv"].contains(String($0)) }
    }

    /// Vérifie la signature de code (sans relire toutes les ressources, pour rester rapide).
    /// Phrases complètes, une par sujet : chaque langue fait ses accords.
    private struct ProblemText {
        let program: String
        let app: String
    }

    private enum SignatureCheck {
        case fine, unreadable, problem(ProblemText, AuditFinding.Level)
    }

    private static func signatureProblem(_ url: URL) -> SignatureCheck {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let code = staticCode else {
            return .unreadable
        }
        let status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), nil)
        if status == errSecCSUnsigned { return .problem(ProblemText(program: String(localized: "Programme lancé non signé : son auteur est inconnu"), app: String(localized: "App non signée : son auteur est inconnu")), .danger) }
        if status != errSecSuccess { return .problem(ProblemText(program: String(localized: "Programme lancé dont la signature est invalide : il a peut-être été modifié"), app: String(localized: "App dont la signature est invalide : elle a peut-être été modifiée")), .danger) }

        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any] else { return .unreadable }
        let flags = (info[kSecCodeInfoFlags as String] as? UInt32) ?? 0
        let isAdhoc = flags & SecCodeSignatureFlags.adhoc.rawValue != 0
        if isAdhoc { return .problem(ProblemText(program: String(localized: "Programme lancé signé sans identité de développeur : à vérifier si tu ne l’as pas créé toi-même"), app: String(localized: "App signée sans identité de développeur : à vérifier si tu ne l’as pas créée toi-même")), .warning) }
        return .fine
    }

    /// Sortie de l’outil, ou nil s’il n’a pas pu répondre (lancement impossible ou réponse vide).
    private static func run(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        return output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : output
    }
}
