// Test du repérage des fichiers laissés par une app, dans un faux dossier Library temporaire.
// Lancé par scripts/run-tests.sh (compilé avec toutes les sources de l’app).
import Foundation

@main
struct TestDiskRules {
    static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("epure-test-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        let library = root.appendingPathComponent("Library")
        for folder in ["Application Support/Exemple", "Caches/com.exemple.app", "Containers", "Logs"] {
            try manager.createDirectory(at: library.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try manager.createDirectory(at: root.appendingPathComponent("Documents"), withIntermediateDirectories: true)

        // App normale : ses dossiers sont trouvés.
        let normal = DiskScanner.leftovers(name: "Exemple", bundleID: "com.exemple.app", library: library, manager: manager)
        precondition(Set(normal.map(\.lastPathComponent)) == ["Exemple", "com.exemple.app"], "\(normal)")

        // App piégée : identifiant et nom qui sortent du dossier prévu → rien n’est désigné.
        for id in ["../../Documents", "..", "com.x/../../Documents", "../Library"] {
            let found = DiskScanner.leftovers(name: "Piège", bundleID: id, library: library, manager: manager)
            precondition(found.isEmpty, "identifiant \(id) : \(found)")
        }
        for name in ["..", "../../Documents", "a/b", ".cache"] {
            let found = DiskScanner.leftovers(name: name, bundleID: nil, library: library, manager: manager)
            precondition(found.isEmpty, "nom \(name) : \(found)")
        }
        print("Fichiers laissés par les apps : tous les tests passent.")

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
    }
}
