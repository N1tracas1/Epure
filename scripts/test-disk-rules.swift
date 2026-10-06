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
    }
}
