// Tests des règles de l’analyse du disque, sur de fausses apps et un faux dossier Library temporaires.
// Lancé par scripts/run-tests.sh (compilé avec toutes les sources de l’app).
import Foundation

@main
struct TestDiskRules {
    static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("epure-test-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        let library = root.appendingPathComponent("Library"), system = root.appendingPathComponent("SystemLibrary")
        func make(_ path: URL, _ contents: [String: Any]? = nil) throws {
            if let contents {
                try manager.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                try PropertyListSerialization.data(fromPropertyList: contents, format: .xml, options: 0).write(to: path)
            } else {
                try manager.createDirectory(at: path, withIntermediateDirectories: true)
            }
        }
        // Une fausse app avec une extension, et ce qu’elles ont laissé.
        let app = root.appendingPathComponent("Apps/Exemple.app")
        try make(app.appendingPathComponent("Contents/Info.plist"), ["CFBundleIdentifier": "com.exemple.app"])
        try make(app.appendingPathComponent("Contents/PlugIns/Widget.appex/Contents/Info.plist"), ["CFBundleIdentifier": "com.exemple.app.widget"])
        for folder in ["Application Support/Exemple", "Caches/com.exemple.app", "Containers/com.exemple.app.widget", "Documents"] {
            try make(library.appendingPathComponent(folder))
        }
        try make(library.appendingPathComponent("Preferences/ByHost/com.exemple.app.ABC-123.plist"), [:])
        try make(library.appendingPathComponent("Preferences/ByHost/com.exemple.app.autre.ABC-123.plist"), [:])
        try make(library.appendingPathComponent("Cookies/com.exemple.app.binarycookies"), [:])
        let helper = system.appendingPathComponent("PrivilegedHelperTools/com.exemple.priv")
        try make(helper, [:])
        try make(system.appendingPathComponent("LaunchDaemons/com.exemple.maj.plist"), ["Program": app.path + "/Contents/MacOS/maj"])
        try make(system.appendingPathComponent("LaunchDaemons/com.exemple.app.plist"), ["ProgramArguments": [helper.path, "--run"]])
        try make(system.appendingPathComponent("LaunchDaemons/com.autre.plist"), ["Program": "/usr/bin/true"])

        func names(_ found: AppFootprint.Found) -> Set<String> { Set(found.files.map(\.lastPathComponent)) }
        let normal = AppFootprint.find(app: app, library: library, systemLibrary: system, includeProtected: false, sharedGroups: [], manager: manager)
        precondition(names(normal) == [
            "Exemple", "com.exemple.app", "com.exemple.app.ABC-123.plist", "com.exemple.app.binarycookies",
            "com.exemple.maj.plist", "com.exemple.app.plist", "com.exemple.priv",
        ], "\(names(normal))")
        precondition(normal.skippedProtected, "le Container de l’extension est signalé, pas proposé")
        let full = AppFootprint.find(app: app, library: library, systemLibrary: system, includeProtected: true, sharedGroups: [], manager: manager)
        precondition(names(full).contains("com.exemple.app.widget") && !full.skippedProtected, "avec l’accès complet, le Container est proposé")

        // App piégée : identifiant ou nom qui sortent du dossier prévu → rien n’est désigné.
        for (index, id) in ["../../Documents", "..", "com.x/../../Documents", "../Library"].enumerated() {
            let trap = root.appendingPathComponent("Apps/Piege\(index).app")
            try make(trap.appendingPathComponent("Contents/Info.plist"), ["CFBundleIdentifier": id])
            let found = AppFootprint.find(app: trap, library: library, systemLibrary: system, includeProtected: true, sharedGroups: [], manager: manager)
            precondition(found.files.isEmpty, "identifiant \(id) : \(found.files)")
        }
        for name in ["..", "../../Documents", "a/b", ".cache", ""] {
            precondition(!AppFootprint.isSafeComponent(name), "nom \(name)")
        }
        precondition(AppFootprint.isByHostFile("com.x.app.0A1B-2C.plist", of: "com.x.app"))
        precondition(!AppFootprint.isByHostFile("com.x.app.helper.0A1B.plist", of: "com.x.app") && !AppFootprint.isByHostFile("com.x.app.plist", of: "com.x.app"))
        print("Désinstallation (fichiers laissés par les apps) : tous les tests passent.")

        // Téléchargements : ce qui est proposé, et coché d’office ou non.
        let now = Date()
        let old = now.addingTimeInterval(-100 * 86_400), recent = now.addingTimeInterval(-3_600)
        func verdict(_ name: String, folder: Bool = false, siblings: Set<String> = [], used: Date?) -> Bool? {
            DiskScanner.downloadVerdict(name: name, isDirectory: folder, siblings: siblings, lastUsed: used, now: now)?.recommended
        }
        precondition(verdict("Firefox.dmg", used: recent) == false, "installeur tout juste téléchargé : proposé, pas coché")
        precondition(verdict("Firefox.dmg", used: old) == true, "vieil installeur : coché")
        precondition(verdict("Photos.zip", siblings: ["Photos.zip", "Photos"], used: recent) == true, "archive décompressée : cochée")
        precondition(verdict("code.tar.gz", siblings: ["code"], used: recent) == true, ".tar.gz décompressé : coché")
        precondition(verdict("Photos.zip", used: recent) == nil, "archive récente non décompressée : gardée")
        precondition(verdict("Rapport.pdf", used: old) == false, "vieux fichier : proposé, pas coché")
        precondition(verdict("Rapport.pdf", used: recent) == nil, "fichier récent : gardé")
        precondition(verdict("Projet", folder: true, siblings: ["Projet.zip"], used: recent) == nil, "le dossier décompressé reste")
        for partial in ["film.mp4.download", "gros.iso.crdownload", "x.dmg.part", ".DS_Store"] {
            precondition(verdict(partial, used: old) == nil, "téléchargement en cours ou fichier caché : \(partial)")
        }
        print("Téléchargements : tous les tests passent.")

        // Restes d’apps : quels éléments de ~/Library désignent une app tierce, et sous quel nom.
        precondition(DiskScanner.bundleID(fromLibraryItem: "com.spotify.client.plist") == "com.spotify.client")
        precondition(DiskScanner.bundleID(fromLibraryItem: "org.mozilla.firefox.savedState") == "org.mozilla.firefox")
        precondition(DiskScanner.bundleID(fromLibraryItem: "com.exemple.app.binarycookies") == "com.exemple.app")
        for ignored in ["com.apple.Safari.plist", "group.com.exemple.shared", "Spotify", "Google", ".GlobalPreferences.plist", "com.exemple", "ByHost"] {
            precondition(DiskScanner.bundleID(fromLibraryItem: ignored) == nil, "ne désigne pas une app tierce : \(ignored)")
        }
        precondition(DiskScanner.appName(fromBundleID: "com.spotify.client") == "Spotify")
        precondition(DiskScanner.appName(fromBundleID: "org.mozilla.firefox") == "Firefox")
        precondition(DiskScanner.appName(fromBundleID: "com.microsoft.Word") == "Word")
        print("Restes d’apps : tous les tests passent.")

        // Carte du disque : chaque bloc a la surface de sa part, sans déborder ni chevaucher.
        let area = CGRect(x: 0, y: 0, width: 600, height: 300)
        let values: [Double] = [500, 250, 120, 80, 30, 15, 5, 0]
        let rects = DiskMapBuilder.treemap(values, in: area)
        let totalValue = values.reduce(0, +)
        for (value, rect) in zip(values, rects) {
            let expected = value / totalValue * area.width * area.height
            precondition(abs(rect.width * rect.height - expected) < 0.5, "surface fausse pour \(value) : \(rect)")
            precondition(value == 0 || area.insetBy(dx: -0.01, dy: -0.01).contains(rect), "bloc hors du cadre : \(rect)")
        }
        for i in rects.indices { for j in rects.indices where i < j {
            precondition(rects[i].intersection(rects[j]).width * rects[i].intersection(rects[j]).height < 0.5, "blocs \(i) et \(j) se chevauchent")
        } }
        precondition(DiskMapBuilder.treemap([], in: area).isEmpty && DiskMapBuilder.treemap([0, 0], in: area) == [.zero, .zero])
        print("Carte du disque : tous les tests passent.")

        // Éléments d’ouverture : lecture de la liste renvoyée par Événements Système.
        let entries = LoginItems.parse("Notion\t/Applications/Notion.app\nVieille App\tmissing value\n\nSans chemin\n")
        precondition(entries == [
            .init(name: "Notion", path: "/Applications/Notion.app"),
            .init(name: "Vieille App", path: ""),
            .init(name: "Sans chemin", path: ""),
        ], "\(entries)")
        precondition(LoginItems.parse("").isEmpty)
        print("Éléments d’ouverture : tous les tests passent.")

        // Fichiers cachés : seuls les vrais fichiers AppleDouble (en-tête vérifié) sont pris pour des « ._ ».
        let appleDouble = Data([0x00, 0x05, 0x16, 0x07])
        precondition(DiskScanner.hiddenJunk(name: ".DS_Store", header: nil) == .finder)
        precondition(DiskScanner.hiddenJunk(name: "._photo.jpg", header: appleDouble) == .appleDouble)
        precondition(DiskScanner.hiddenJunk(name: "._photo.jpg", header: Data("JFIF".utf8)) == nil)
        precondition(DiskScanner.hiddenJunk(name: ".zcompdump-MacBook-5.9", header: nil) == .shellCache)
        precondition(DiskScanner.hiddenJunk(name: ".zshrc", header: nil) == nil)
        precondition(DiskScanner.isHiddenBackup(".zshrc.bak.1791849464") && DiskScanner.isHiddenBackup(".claude.json.backup"))
        precondition(DiskScanner.isHiddenBackup(".claude.json.bak-context7") && DiskScanner.isHiddenBackup(".profile.OLD"))
        precondition(!DiskScanner.isHiddenBackup(".zshrc") && !DiskScanner.isHiddenBackup("notes.bak") && !DiskScanner.isHiddenBackup(".bakery"))
        print("Fichiers cachés : tous les tests passent.")

        // Dossiers de projet : seulement si un fichier du projet prouve que l’outil les recrée.
        precondition(DiskScanner.rebuildCommand(folder: "node_modules", siblings: ["package.json", "src"]) == "npm install")
        precondition(DiskScanner.rebuildCommand(folder: "target", siblings: ["pom.xml"]) == "mvn package")
        precondition(DiskScanner.rebuildCommand(folder: "target", siblings: ["Cargo.toml", "pom.xml"]) == "cargo build")
        precondition(DiskScanner.rebuildCommand(folder: ".venv", siblings: ["requirements.txt"]) == "python -m venv")
        precondition(DiskScanner.rebuildCommand(folder: "obj", siblings: ["Epure.csproj"]) == "dotnet build")
        precondition(DiskScanner.rebuildCommand(folder: "build", siblings: ["Makefile", "main.c"]) == nil)
        precondition(DiskScanner.rebuildCommand(folder: "node_modules", siblings: []) == nil)
        precondition(DiskScanner.rebuildCommand(folder: "Documents", siblings: ["package.json"]) == nil)
        print("Dossiers de projet : tous les tests passent.")

        // Instantanés : ceux de Time Machine, ceux d’autres logiciels ; les passagers d’Apple sont ignorés.
        let snapshots = DiskScanner.localSnapshotCounts("""
        Snapshots for disk /:
        com.apple.TimeMachine.2026-12-03-101010.local
        com.apple.TimeMachine.2026-12-03-111010.local
        com.apple.os.update-ABCDEF
        com.bombich.ccc.2026-12-01
        """)
        precondition(snapshots.timeMachine == 2 && snapshots.other == 1)
        precondition(DiskScanner.localSnapshotCounts("").timeMachine == 0)
        print("Instantanés : tous les tests passent.")

        // Historique : les plus récents d’abord, plafonné.
        let journal = root.appendingPathComponent("history.json")
        precondition(History.load(from: journal).isEmpty)
        History.append([HistoryEntry(date: now, path: "/a", size: 1)], to: journal)
        History.append([HistoryEntry(date: now, path: "/b", size: 2)], to: journal)
        precondition(History.load(from: journal).map(\.path) == ["/b", "/a"])
        History.append((0..<History.limit).map { HistoryEntry(date: now, path: "/\($0)", size: 0) }, to: journal)
        precondition(History.load(from: journal).count == History.limit && History.load(from: journal).first?.path == "/0")
        print("Historique : tous les tests passent.")

        // Références après désinstallation : fichier et ligne, sans tenir compte des majuscules.
        let rc = root.appendingPathComponent(".zshrc")
        try "export A=1\nsource ~/.docker/init-zsh.sh\nexport PATH=\"/Applications/Visual Studio Code.app/Contents/bin:$PATH\"\n".write(to: rc, atomically: true, encoding: .utf8)
        let docker = ConfigReferences.terms(app: URL(fileURLWithPath: "/Applications/Docker.app"), name: "Docker", bundleID: "com.docker.docker")
        precondition(ConfigReferences.find(docker, in: [rc, root.appendingPathComponent("absent")]) == [.init(file: rc.path, line: 2)])
        let code = ConfigReferences.terms(app: URL(fileURLWithPath: "/Applications/Visual Studio Code.app"), name: "Visual Studio Code", bundleID: nil)
        precondition(ConfigReferences.find(code, in: [rc]).map(\.line) == [3])
        let own = root.appendingPathComponent(".docker-config")
        try "docker\n".write(to: own, atomically: true, encoding: .utf8)
        precondition(ConfigReferences.find(docker, in: [own]).isEmpty, "le fichier de l’app elle-même n’est pas une référence")
        precondition(ConfigReferences.terms(app: URL(fileURLWithPath: "/Applications/Arc.app"), name: "Arc", bundleID: nil) == ["/Applications/Arc.app"], "nom trop court ignoré")
        precondition(ConfigReferences.summary([.init(file: rc.path, line: 2)], home: root.path) == "~/.zshrc (ligne 2)")
        print("Références après désinstallation : tous les tests passent.")
    }
}
