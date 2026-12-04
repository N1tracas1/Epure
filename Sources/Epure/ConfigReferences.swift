import Foundation

/// Après une désinstallation : fichiers de configuration (shell, outils, MCP) qui citent encore l’app.
/// Lecture seule : Épure donne le fichier et la ligne, jamais le contenu, et n’y touche pas.
enum ConfigReferences {
    struct Hit: Equatable, Sendable {
        let file: String
        let line: Int
    }

    static func files(home: URL) -> [URL] {
        [".zshrc", ".zprofile", ".zshenv", ".bashrc", ".bash_profile", ".profile", ".config/fish/config.fish",
         ".claude.json", ".cursor/mcp.json", ".codeium/windsurf/mcp_config.json", "Library/Application Support/Claude/claude_desktop_config.json"]
            .map { home.appendingPathComponent($0) }
    }

    /// Ce qui désigne l’app : son chemin, son identifiant, et son nom s’il est assez long pour ne pas se trouver partout.
    static func terms(app: URL, name: String, bundleID: String?) -> [String] {
        [app.path, bundleID, name.count >= 4 ? name : nil].compactMap { $0 }
    }

    /// Lignes qui contiennent l’un des termes (sans tenir compte des majuscules). Un fichier de plus de 5 Mo est ignoré,
    /// et un fichier qui porte le nom de l’app (~/.claude.json pour Claude) est le sien : il n’est pas compté comme une référence.
    static func find(_ terms: [String], in files: [URL]) -> [Hit] {
        files.flatMap { file -> [Hit] in
            let terms = terms.filter { !file.path.localizedCaseInsensitiveContains($0) }
            guard !terms.isEmpty, ((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) <= 5_000_000,
                  let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
            return text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { index, line in
                terms.contains { line.range(of: $0, options: .caseInsensitive) != nil } ? Hit(file: file.path, line: index + 1) : nil
            }
        }
    }

    /// « ~/.zshrc (lignes 3, 12) · … » : trois lignes au plus par fichier.
    static func summary(_ hits: [Hit], home: String) -> String {
        Dictionary(grouping: hits, by: \.file).sorted { $0.key < $1.key }.map { file, hits in
            let lines = hits.map(\.line).sorted()
            let shown = lines.prefix(3).map(String.init).joined(separator: ", ") + (lines.count > 3 ? "…" : "")
            let place = file.hasPrefix(home + "/") ? "~" + file.dropFirst(home.count) : file
            return lines.count == 1 ? String(localized: "\(place) (ligne \(shown))") : String(localized: "\(place) (lignes \(shown))")
        }.joined(separator: " · ")
    }
}
