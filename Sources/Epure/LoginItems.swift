import Foundation

/// Apps « ouvertes à la connexion » (Réglages Système → Général → Ouverture), lues et retirées via Événements Système.
enum LoginItems {
    struct Entry: Equatable, Sendable {
        let name: String
        let path: String
    }

    enum Failure: Error { case noPermission, other }

    private static let listScript = """
    set output to ""
    tell application "System Events"
        repeat with loginItem in login items
            set output to output & (name of loginItem) & tab & (path of loginItem) & linefeed
        end repeat
    end tell
    return output
    """

    private static let removeScript = """
    on run argv
        tell application "System Events"
            repeat with itemName in argv
                try
                    delete login item (itemName as text)
                end try
            end repeat
        end tell
    end run
    """

    static func list() -> Result<[Entry], Failure> {
        guard let result = try? runTool("/usr/bin/osascript", ["-e", listScript]) else { return .failure(.other) }
        if result.status != 0 { return .failure(result.errors.contains("-1743") ? .noPermission : .other) }
        return .success(parse(result.output))
    }

    /// Retire les éléments puis relit la liste : renvoie les noms qui y sont encore.
    static func remove(_ names: [String]) -> Result<Set<String>, Failure> {
        if let result = try? runTool("/usr/bin/osascript", ["-e", removeScript] + names),
           result.status != 0, result.errors.contains("-1743") { return .failure(.noPermission) }
        return list().map { Set($0.map(\.name)).intersection(names) }
    }

    /// Une ligne « nom<TAB>chemin » par élément ; un élément sans chemin (app supprimée) est gardé.
    static func parse(_ output: String) -> [Entry] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            let name = fields[0].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            let path = fields.count > 1 ? String(fields[1]) : ""
            return Entry(name: name, path: path == "missing value" ? "" : path)
        }
    }
}
