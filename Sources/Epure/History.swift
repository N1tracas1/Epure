import Foundation

/// Une ligne du journal : ce qu’Épure a mis à la corbeille, d’où, et combien ça pesait.
struct HistoryEntry: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    let date: Date
    let path: String
    let size: Int64
}

/// Journal de ce qu’Épure a mis à la corbeille. Gardé sur le Mac seulement, les plus récents d’abord.
enum History {
    static let limit = 2_000

    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Épure/history.json")
    }

    static func load(from file: URL = file) -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([HistoryEntry].self, from: data)) ?? []
    }

    /// Ajoute en tête et garde les `limit` plus récents.
    static func append(_ entries: [HistoryEntry], to file: URL = file) {
        guard !entries.isEmpty else { return }
        save(Array((entries + load(from: file)).prefix(limit)), to: file)
    }

    static func save(_ entries: [HistoryEntry], to file: URL = file) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
