// Test du bilan d’analyse antivirus sur des réponses clamscan fictives.
// Usage : swiftc -parse-as-library -o /tmp/test-clam scripts/test-clamav-tally.swift Sources/Epure/ClamAV.swift && /tmp/test-clam
import Foundation

@main
struct TestClamAVTally {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("epure-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let virus = root.appendingPathComponent("facture.pdf.exe")
        try Data("x".utf8).write(to: virus)

        var tally = ScanTally()
        tally.add("\(root.path)/photo.jpg: OK", root: root.path)
        tally.add("\(virus.path): Win.Test.EICAR_HDB-1 FOUND", root: root.path)
        tally.add("\(root.path)/prive: Access denied. ERROR", root: root.path)
        // Fausse ligne qu’un nom de fichier piégé ferait apparaître : hors du dossier analysé.
        tally.add("/Users/moi/Documents/important.pdf: Eicar FOUND", root: root.path)
        // Fichier inexistant dans le dossier : refusé aussi.
        tally.add("\(root.path)/fantome.txt: Eicar FOUND", root: root.path)
        tally.add("LibClamAV Warning: quelque chose", root: root.path)

        precondition(tally.unreadable == 1, "fichier illisible compté à part")
        precondition(tally.infected.map(\.url.path) == [virus.path], "\(tally.infected)")
        precondition(tally.infected.first?.threat == "Win.Test.EICAR_HDB-1")
        precondition(tally.scanned == 4, "OK + 3 FOUND analysés, avertissements ignorés : \(tally.scanned)")
        print("Bilan antivirus : tous les tests passent.")
    }
}
