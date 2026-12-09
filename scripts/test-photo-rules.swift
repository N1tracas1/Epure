// Test des règles de regroupement des photos semblables, sur des données fictives.
// Usage : lancé par scripts/run-tests.sh
import Foundation

@main
struct TestPhotoRules {
    static func main() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        // 0,1,2 : même minute ; 3 : 2 minutes plus tard ; 4 : 30 s après 3.
        let dates = [0, 20, 50, 170, 200].map { t0.addingTimeInterval(TimeInterval($0)) }
        let pairs = PhotoRules.candidatePairs(dates).map { "\($0.0)-\($0.1)" }
        precondition(pairs == ["0-1", "0-2", "1-2", "3-4"], "paires : \(pairs)")

        // Liens transitifs : 0-1 et 1-2 font un seul groupe ; 3 seule n’en fait pas.
        precondition(PhotoRules.groups(count: 5, links: [(1, 2), (0, 1)]) == [[0, 1, 2]])
        precondition(PhotoRules.groups(count: 5, links: [(0, 1), (3, 4)]) == [[0, 1], [3, 4]])
        precondition(PhotoRules.groups(count: 5, links: []).isEmpty)

        // Au plus 10 voisines, même en rafale.
        let burst = (0..<30).map { t0.addingTimeInterval(TimeInterval($0)) }
        precondition(PhotoRules.candidatePairs(burst).allSatisfy { $0.1 - $0.0 <= PhotoRules.neighbours })

        // À garder : favorite d’abord, puis la mieux notée, puis la plus grande.
        func photo(_ id: String, pixels: Int = 100, favorite: Bool = false) -> PhotoInfo {
            PhotoInfo(id: id, date: t0, pixels: pixels, isFavorite: favorite)
        }
        precondition(PhotoRules.best([photo("a", pixels: 900), photo("b", favorite: true)], scores: ["a": 0.9]) == "b")
        precondition(PhotoRules.best([photo("a", pixels: 900), photo("b")], scores: ["b": 0.4]) == "b")
        precondition(PhotoRules.best([photo("a", pixels: 900), photo("b")], scores: [:]) == "a")
        // Captures d’écran : seulement après 30 jours.
        precondition(PhotoRules.isOldScreenshot(t0.addingTimeInterval(-31 * 86_400), now: t0))
        precondition(!PhotoRules.isOldScreenshot(t0.addingTimeInterval(-29 * 86_400), now: t0))

        // Vidéos lourdes : 100 Mo ou plus, les plus lourdes d’abord.
        func video(_ id: String, _ size: Int64) -> PhotoInfo { PhotoInfo(id: id, date: t0, pixels: 0, isFavorite: false, size: size) }
        let heavy = PhotoRules.heavyVideos([video("a", 99_999_999), video("b", 100_000_000), video("c", 900_000_000)])
        precondition(heavy.map(\.id) == ["c", "b"])

        // Niveaux de ressemblance : du plus strict au plus large.
        precondition(Similarity.allCases.map(\.maxDistance) == Similarity.allCases.map(\.maxDistance).sorted())
        print("Photos semblables : tout est bon.")
    }
}
