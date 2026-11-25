import Foundation
import Security

/// Tout ce qu’une app laisse sur le Mac en dehors de son paquet.
/// Correspondance exacte uniquement : les noms viennent de l’app elle-même (identifiants, groupes,
/// chemins de ses programmes), une app piégée ne doit pas pouvoir désigner ~/Documents comme « fichier lié ».
enum AppFootprint {
    /// Dossiers de l’app qui contiennent des modules avec leur propre identifiant (extensions, assistants…).
    private static let embeddedFolders = ["PlugIns", "Library/LoginItems", "Library/LaunchServices", "XPCServices", "Helpers", "Library/SystemExtensions"]

    struct Found {
        var files: [URL] = []
        /// Containers et Group Containers existants mais pas proposés : macOS les protège sans « Accès complet au disque ».
        var skippedProtected = false
    }

    /// - Parameters:
    ///   - library: ~/Library ; `systemLibrary` : /Library (fichiers partagés, retirés avec le mot de passe administrateur).
    ///   - includeProtected: proposer les Containers et Group Containers (lire leur contenu déclenche une alerte de macOS).
    ///   - sharedGroups: groupes déclarés aussi par une autre app installée (ex. toute la suite Office) : jamais proposés.
    static func find(app: URL, library: URL, systemLibrary: URL, includeProtected: Bool, sharedGroups: Set<String>, manager: FileManager) -> Found {
        let bundles = bundles(of: app, manager)
        let ids = unique(bundles.compactMap { Bundle(url: $0)?.bundleIdentifier }.filter(isSafeIdentifier))
        let groups = unique(bundles.flatMap(appGroups).filter { isSafeIdentifier($0) && !sharedGroups.contains($0) })
        let name = app.deletingPathExtension().lastPathComponent

        var found = Found()
        var candidates: [(root: URL, folder: String, item: String, isProtected: Bool)] = []
        for (root, isSystem) in [(library, false), (systemLibrary, true)] {
            if isSafeComponent(name) {
                candidates += [(root, "Application Support", name, false), (root, "Caches", name, false)]
                if !isSystem { candidates.append((root, "Logs", name, false)) }
            }
            for id in ids {
                candidates += [
                    (root, "Application Support", id, false), (root, "Caches", id, false),
                    (root, "Preferences", "\(id).plist", false), (root, "LaunchAgents", "\(id).plist", false),
                ]
                if isSystem {
                    candidates += [(root, "LaunchDaemons", "\(id).plist", false), (root, "PrivilegedHelperTools", id, false)]
                } else {
                    candidates += [
                        (root, "Containers", id, true), (root, "Saved Application State", "\(id).savedState", false),
                        (root, "HTTPStorages", id, false), (root, "HTTPStorages", "\(id).binarycookies", false),
                        (root, "WebKit", id, false), (root, "Logs", id, false),
                        (root, "Cookies", "\(id).binarycookies", false), (root, "Application Scripts", id, false),
                    ]
                }
            }
            if !isSystem { candidates += groups.map { (root, "Group Containers", $0, true) } }
        }
        for candidate in candidates {
            guard let url = child(candidate.item, of: candidate.root.appendingPathComponent(candidate.folder), manager) else { continue }
            if candidate.isProtected && !includeProtected { found.skippedProtected = true } else { found.files.append(url) }
        }

        // Préférences propres à ce Mac : « <identifiant>.<numéro du Mac>.plist ».
        let byHost = library.appendingPathComponent("Preferences/ByHost")
        for file in (try? manager.contentsOfDirectory(atPath: byHost.path)) ?? [] {
            if ids.contains(where: { isByHostFile(file, of: $0) }) { found.files.append(byHost.appendingPathComponent(file)) }
        }

        // Programmes lancés en arrière-plan dont l’exécutable est dans l’app, et leur assistant privilégié.
        let launchFolders = [library.appendingPathComponent("LaunchAgents"), systemLibrary.appendingPathComponent("LaunchAgents"), systemLibrary.appendingPathComponent("LaunchDaemons")]
        let helpers = systemLibrary.appendingPathComponent("PrivilegedHelperTools").standardizedFileURL.path + "/"
        for folder in launchFolders {
            for plist in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where plist.pathExtension == "plist" {
                guard let program = launchProgram(plist) else { continue }
                if program.hasPrefix(app.standardizedFileURL.path + "/") {
                    found.files.append(plist)
                } else if found.files.contains(where: { $0.standardizedFileURL == plist.standardizedFileURL }),
                          program.hasPrefix(helpers), isSafeComponent(String(program.dropFirst(helpers.count))),
                          manager.fileExists(atPath: program) {
                    found.files.append(URL(fileURLWithPath: program))
                }
            }
        }

        var seen = Set<String>()
        found.files = found.files.map(\.standardizedFileURL).filter { seen.insert($0.path).inserted }
        return found
    }

    /// Groupes d’apps de l’app et de ses modules, pour repérer ceux qu’elle partage avec d’autres.
    static func groups(of app: URL, manager: FileManager) -> Set<String> {
        Set(bundles(of: app, manager).flatMap(appGroups))
    }

    /// L’app et les modules qu’elle contient.
    private static func bundles(of app: URL, _ manager: FileManager) -> [URL] {
        [app] + embeddedFolders.flatMap { folder in
            (try? manager.contentsOfDirectory(at: app.appendingPathComponent("Contents/\(folder)"), includingPropertiesForKeys: nil)) ?? []
        }
    }

    /// Élément `item` directement dans `parent`, s’il existe. Refuse tout nom qui sortirait du dossier.
    private static func child(_ item: String, of parent: URL, _ manager: FileManager) -> URL? {
        let parent = parent.standardizedFileURL
        let url = parent.appendingPathComponent(item).standardizedFileURL
        guard url.deletingLastPathComponent().path == parent.path, manager.fileExists(atPath: url.path) else { return nil }
        return url
    }

    static func isByHostFile(_ file: String, of id: String) -> Bool {
        guard file.hasPrefix(id + "."), file.hasSuffix(".plist") else { return false }
        let host = file.dropFirst(id.count + 1).dropLast(".plist".count)
        return !host.isEmpty && !host.contains(".")
    }

    /// Chemin du programme lancé par un .plist de launchd (Program, sinon premier argument).
    static func launchProgram(_ plist: URL) -> String? {
        guard let data = try? Data(contentsOf: plist),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let program = dict["Program"] as? String ?? (dict["ProgramArguments"] as? [String])?.first
        guard let program, program.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: program).standardizedFileURL.path
    }

    /// Groupes d’apps déclarés dans la signature (dossiers partagés de ~/Library/Group Containers).
    private static func appGroups(_ bundle: URL) -> [String] {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSRequirementInformation), &info) == errSecSuccess,
              let entitlements = (info as? [String: Any])?[kSecCodeInfoEntitlementsDict as String] as? [String: Any] else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }

    static func isSafeIdentifier(_ id: String) -> Bool {
        id.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil && !id.contains("..")
    }

    static func isSafeComponent(_ text: String) -> Bool {
        !text.isEmpty && !text.hasPrefix(".") && !text.contains("/") && !text.contains("..")
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}
