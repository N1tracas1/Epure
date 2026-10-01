import Foundation
import Security

/// Une protection intégrée à macOS et son état.
struct ProtectionStatus: Identifiable, Sendable {
    let id: String
    let title: String
    let explanation: String
    let isOn: Bool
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
}

enum SecurityChecks {
    // MARK: - Protections de macOS

    static func protections() -> [ProtectionStatus] {
        let gatekeeper = run("/usr/sbin/spctl", ["--status"])
        let sip = run("/usr/bin/csrutil", ["status"])
        let fileVault = run("/usr/bin/fdesetup", ["status"])
        let firewall = run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"])

        let xprotectPlist = "/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist"
        let xprotectVersion = NSDictionary(contentsOfFile: xprotectPlist)?["CFBundleShortVersionString"] as? String
        let xprotectDate = (try? FileManager.default.attributesOfItem(atPath: xprotectPlist)[.modificationDate]) as? Date
        let xprotectDetail = [
            xprotectVersion.map { "Version \($0)" },
            xprotectDate.map { "mise à jour le \($0.formatted(date: .abbreviated, time: .omitted))" }
        ].compactMap { $0 }.joined(separator: ", ")

        return [
            ProtectionStatus(
                id: "xprotect", title: "XProtect",
                explanation: "L’antivirus intégré à macOS, mis à jour automatiquement par Apple.",
                isOn: xprotectVersion != nil, detail: xprotectDetail.isEmpty ? "Introuvable" : xprotectDetail,
                settingsURL: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"
            ),
            ProtectionStatus(
                id: "gatekeeper", title: "Gatekeeper",
                explanation: "Bloque les apps qui n’ont pas été vérifiées par Apple.",
                isOn: gatekeeper.contains("enabled"), detail: gatekeeper.contains("enabled") ? "Actif" : "Désactivé",
                settingsURL: "x-apple.systempreferences:com.apple.preference.security?General"
            ),
            ProtectionStatus(
                id: "sip", title: "Protection de l’intégrité du système",
                explanation: "Empêche toute modification des fichiers de macOS, même par un logiciel malveillant.",
                isOn: sip.contains("enabled"), detail: sip.contains("enabled") ? "Active" : "Désactivée (se réactive depuis le mode de récupération)",
                settingsURL: nil
            ),
            ProtectionStatus(
                id: "filevault", title: "FileVault",
                explanation: "Chiffre ton disque : en cas de vol, tes données restent illisibles.",
                isOn: fileVault.contains("is On"), detail: fileVault.contains("is On") ? "Activé" : "Désactivé",
                settingsURL: "x-apple.systempreferences:com.apple.preference.security?FileVault"
            ),
            ProtectionStatus(
                id: "firewall", title: "Pare-feu",
                explanation: "Bloque les connexions entrantes non désirées, utile sur les Wi-Fi publics.",
                isOn: firewall.contains("enabled"), detail: firewall.contains("enabled") ? "Actif" : "Désactivé",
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

        let launchFolders = [
            home.appendingPathComponent("Library/LaunchAgents"),
            URL(fileURLWithPath: "/Library/LaunchAgents"),
            URL(fileURLWithPath: "/Library/LaunchDaemons")
        ]
        let plists = launchFolders.flatMap { folder in
            ((try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "plist" }
        }
        let appRoots = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        let apps = appRoots.flatMap { root in
            ((try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []).filter {
                $0.pathExtension == "app" && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
            }
        }
        let total = Double(plists.count + apps.count)

        for plist in plists {
            progress.report(Double(checked) / total, "Démarrage · \(plist.lastPathComponent)")
            checked += 1
            let location = plist.path.replacingOccurrences(of: home.path, with: "~")
            guard let info = NSDictionary(contentsOf: plist) else {
                findings.append(AuditFinding(id: plist.path, name: plist.deletingPathExtension().lastPathComponent, location: location, reason: "Fichier de démarrage illisible ou corrompu", level: .warning, url: plist))
                continue
            }
            let arguments = (info["ProgramArguments"] as? [String]) ?? []
            guard let program = (info["Program"] as? String) ?? arguments.first else { continue }
            let name = plist.deletingPathExtension().lastPathComponent
            let executable = URL(fileURLWithPath: program)

            if !manager.fileExists(atPath: program) {
                findings.append(AuditFinding(id: plist.path, name: name, location: location, reason: "Lance un programme qui n’existe plus (reste d’une app désinstallée)", level: .warning, url: plist))
                continue
            }
            if isSuspiciousPath(program, home: home.path) {
                findings.append(AuditFinding(id: plist.path, name: name, location: location, reason: "Lance un programme caché ou placé dans un dossier temporaire : \(program)", level: .danger, url: plist))
                continue
            }
            let interpreters = ["sh", "bash", "zsh", "python", "python3", "perl", "ruby", "osascript", "node"]
            if interpreters.contains(executable.lastPathComponent), arguments.count > 1 {
                let script = arguments.dropFirst().first { !$0.hasPrefix("-") } ?? arguments[1]
                findings.append(AuditFinding(id: plist.path, name: name, location: location, reason: "Lance un script (\(executable.lastPathComponent) \(script)) : vérifie que tu le connais", level: .warning, url: plist))
                continue
            }
            if let problem = signatureProblem(executable) {
                findings.append(AuditFinding(id: plist.path, name: name, location: location, reason: "Programme lancé \(problem.text.masculine)", level: problem.level, url: plist))
            }
        }

        for app in apps {
            progress.report(Double(checked) / total, "Applications · \(app.deletingPathExtension().lastPathComponent)")
            checked += 1
            if let problem = signatureProblem(app) {
                findings.append(AuditFinding(id: app.path, name: app.deletingPathExtension().lastPathComponent, location: app.path.replacingOccurrences(of: home.path, with: "~"), reason: "App \(problem.text.feminine)", level: problem.level, url: app))
            }
        }

        let ordered = findings.sorted { ($0.level == .danger ? 0 : 1, $0.name) < ($1.level == .danger ? 0 : 1, $1.name) }
        return AuditReport(checkedCount: checked, findings: ordered)
    }

    private static func isSuspiciousPath(_ path: String, home: String) -> Bool {
        let temporary = ["/tmp/", "/private/tmp/", "/private/var/tmp/", "/var/tmp/", "/Users/Shared/"]
        if temporary.contains(where: path.hasPrefix) { return true }
        // Un composant caché (« .quelquechose ») dans le chemin, hors dossiers d’outils connus.
        let components = path.split(separator: "/").dropLast()
        return components.contains { $0.hasPrefix(".") && ![".local", ".cargo", ".nvm", ".pyenv", ".rbenv"].contains(String($0)) }
    }

    /// Vérifie la signature de code (sans relire toutes les ressources, pour rester rapide).
    private struct ProblemText {
        let masculine: String
        let feminine: String
    }

    private static func signatureProblem(_ url: URL) -> (text: ProblemText, level: AuditFinding.Level)? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let code = staticCode else {
            return nil
        }
        let status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), nil)
        if status == errSecCSUnsigned { return (ProblemText(masculine: "non signé : son auteur est inconnu", feminine: "non signée : son auteur est inconnu"), .danger) }
        if status != errSecSuccess { return (ProblemText(masculine: "dont la signature est invalide : il a peut-être été modifié", feminine: "dont la signature est invalide : elle a peut-être été modifiée"), .danger) }

        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any] else { return nil }
        let flags = (info[kSecCodeInfoFlags as String] as? UInt32) ?? 0
        let isAdhoc = flags & SecCodeSignatureFlags.adhoc.rawValue != 0
        if isAdhoc { return (ProblemText(masculine: "signé sans identité de développeur : à vérifier si tu ne l’as pas créé toi-même", feminine: "signée sans identité de développeur : à vérifier si tu ne l’as pas créée toi-même"), .warning) }
        return nil
    }

    private static func run(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
