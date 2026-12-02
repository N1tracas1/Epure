import AppKit

/// Extension d’un navigateur. `managePage` : adresse de sa page de gestion, à coller dans le navigateur.
/// `policy` : imposée par un profil de gestion (seul l’administrateur du Mac peut la retirer).
struct BrowserExtension: Equatable, Sendable {
    let browser: String
    let profile: String
    let id: String
    let name: String
    let enabled: Bool
    let policy: Bool
    let unpacked: Bool
    let folder: String
    let managePage: String
    let bundleID: String
}

/// Lecture seule : Épure ne modifie jamais les fichiers d’un navigateur (il les protège et les réécrit),
/// il envoie l’utilisateur sur la page des extensions.
enum BrowserExtensions {
    /// Navigateurs Chromium : nom, schéma de leurs pages internes, dossier des profils (dans Application Support), app.
    private static let chromium: [(name: String, scheme: String, folder: String, bundleID: String)] = [
        ("Google Chrome", "chrome", "Google/Chrome", "com.google.Chrome"),
        ("Microsoft Edge", "edge", "Microsoft Edge", "com.microsoft.edgemac"),
        ("Brave", "brave", "BraveSoftware/Brave-Browser", "com.brave.Browser"),
    ]

    /// Emplacements Firefox des extensions installées par l’utilisateur ou un programme (pas celles de Firefox lui-même).
    private static let firefoxUserLocations: Set<String> = ["app-profile", "app-system-user", "app-global", "app-system-local", "app-system-share"]

    static func read(applicationSupport: URL) -> [BrowserExtension] {
        var list: [BrowserExtension] = []
        for browser in chromium {
            let root = applicationSupport.appendingPathComponent(browser.folder, isDirectory: true)
            for (folder, profile) in chromiumProfiles(root) {
                list += chromiumProfile(browser: browser.name, scheme: browser.scheme, bundleID: browser.bundleID, folder: folder, profile: profile)
            }
        }
        return list + firefox(applicationSupport.appendingPathComponent("Firefox", isDirectory: true))
    }

    private static func chromiumProfiles(_ root: URL) -> [(URL, String)] {
        let cache = (load(root.appendingPathComponent("Local State"))?["profile"] as? [String: Any])?["info_cache"] as? [String: Any] ?? [:]
        var result = cache.keys.sorted().map { key in
            (root.appendingPathComponent(key, isDirectory: true), ((cache[key] as? [String: Any])?["name"] as? String) ?? key)
        }
        if result.isEmpty, FileManager.default.fileExists(atPath: root.appendingPathComponent("Default").path) {
            result.append((root.appendingPathComponent("Default", isDirectory: true), ""))
        }
        return result
    }

    static func chromiumProfile(browser: String, scheme: String, bundleID: String, folder: URL, profile: String) -> [BrowserExtension] {
        // Selon la version, la liste est dans « Preferences » ou « Secure Preferences » : on lit les deux.
        var settings: [String: [String: Any]] = [:]
        for file in ["Preferences", "Secure Preferences"] {
            let all = ((load(folder.appendingPathComponent(file))?["extensions"] as? [String: Any])?["settings"] as? [String: Any]) ?? [:]
            for (id, value) in all {
                if let entry = value as? [String: Any], entry["path"] is String, entry["location"] is NSNumber { settings[id] = entry }
            }
        }
        return settings.keys.sorted().compactMap { id in
            let entry = settings[id]!
            let location = (entry["location"] as! NSNumber).intValue
            if location == 5 || location == 10 || entry["was_installed_by_default"] as? Bool == true { return nil } // intégrées au navigateur
            let path = entry["path"] as! String
            let extensionFolder = path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent("Extensions").appendingPathComponent(path)
            // Non empaquetée : pas de manifeste dans les préférences, on le lit sur le disque.
            guard let manifest = entry["manifest"] as? [String: Any] ?? load(extensionFolder.appendingPathComponent("manifest.json")),
                  manifest["theme"] == nil, manifest["app"] == nil else { return nil }
            let raw = manifest["name"] as? String ?? manifest["short_name"] as? String
            let name = localize(raw, folder: extensionFolder, defaultLocale: manifest["default_locale"] as? String) ?? id
            return BrowserExtension(browser: browser, profile: profile, id: id, name: shorten(name), enabled: chromiumEnabled(entry),
                                    policy: location == 7 || location == 9, unpacked: location == 4 || location == 8,
                                    folder: extensionFolder.path, managePage: "\(scheme)://extensions/?id=\(id)", bundleID: bundleID)
        }
    }

    /// Depuis 2025, `disable_reasons` est une liste (vide = activée) ; avant, un nombre (0 = activée) et `state` (1 = activée).
    static func chromiumEnabled(_ entry: [String: Any]) -> Bool {
        if let reasons = entry["disable_reasons"] {
            if let list = reasons as? [Any] { return list.isEmpty }
            if let number = reasons as? NSNumber { return number.intValue == 0 }
            return true
        }
        return (entry["state"] as? NSNumber).map { $0.intValue == 1 } ?? true
    }

    /// « __MSG_appName__ » → le nom traduit, dans la langue d’Épure si l’extension la connaît.
    static func localize(_ raw: String?, folder: URL, defaultLocale: String?, preferred: [String] = Bundle.main.preferredLocalizations) -> String? {
        guard let raw, raw.hasPrefix("__MSG_"), raw.hasSuffix("__"), raw.count > 8 else { return raw }
        let key = raw.dropFirst(6).dropLast(2).lowercased()
        var seen = Set<String>()
        for locale in preferred + [defaultLocale, "en"].compactMap({ $0 }) where !locale.isEmpty && seen.insert(locale).inserted {
            guard let messages = load(folder.appendingPathComponent("_locales/\(locale)/messages.json")) else { continue }
            for (name, value) in messages where name.lowercased() == key {
                if let message = (value as? [String: Any])?["message"] as? String, !message.isEmpty { return message }
            }
        }
        return nil
    }

    /// Un nom choisi par l’auteur de l’extension : on le raccourcit, on ne s’y fie jamais.
    private static func shorten(_ name: String) -> String { name.count > 60 ? name.prefix(59) + "…" : name }

    static func firefox(_ root: URL) -> [BrowserExtension] {
        guard let text = try? String(contentsOf: root.appendingPathComponent("profiles.ini"), encoding: .utf8) else { return [] }
        var list: [BrowserExtension] = []
        var name: String?, path: String?, relative = true
        func flush() {
            if let path {
                list += firefoxProfile(relative ? root.appendingPathComponent(path, isDirectory: true) : URL(fileURLWithPath: path, isDirectory: true), profile: name ?? "")
            }
            name = nil; path = nil; relative = true
        }
        for line in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("[") { flush() }
            else if line.hasPrefix("Name=") { name = String(line.dropFirst(5)) }
            else if line.hasPrefix("Path=") { path = String(line.dropFirst(5)) }
            else if line.hasPrefix("IsRelative=") { relative = line.dropFirst(11) != "0" }
        }
        flush()
        return list
    }

    private static func firefoxProfile(_ folder: URL, profile: String) -> [BrowserExtension] {
        guard let addons = load(folder.appendingPathComponent("extensions.json"))?["addons"] as? [[String: Any]] else { return [] }
        return addons.compactMap { addon in
            guard addon["type"] as? String == "extension", firefoxUserLocations.contains(addon["location"] as? String ?? ""),
                  addon["hidden"] as? Bool != true else { return nil }
            let id = addon["id"] as? String ?? ""
            let name = (addon["defaultLocale"] as? [String: Any])?["name"] as? String ?? id
            let enabled = addon["active"] as? Bool ?? (addon["userDisabled"] as? Bool != true && addon["appDisabled"] as? Bool != true)
            return BrowserExtension(browser: "Mozilla Firefox", profile: profile, id: id, name: shorten(name), enabled: enabled, policy: false,
                                    unpacked: false, folder: addon["path"] as? String ?? "", managePage: "about:addons", bundleID: "org.mozilla.firefox")
        }
    }

    /// Les navigateurs refusent d’ouvrir leurs pages internes depuis une autre app : l’adresse est copiée, puis le navigateur s’ouvre.
    /// Renvoie vrai si le navigateur a pu être ouvert.
    @MainActor
    static func manage(_ extension: BrowserExtension) -> Bool {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(`extension`.managePage, forType: .string)
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: `extension`.bundleID) else { return false }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    private static func load(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed])) as? [String: Any]
    }
}
