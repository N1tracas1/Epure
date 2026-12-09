import AppKit
import Photos
import Vision

/// Une photo ou une vidéo de la bibliothèque Photos, réduite à ce qui sert au tri.
struct PhotoInfo: Identifiable, Hashable, Sendable {
    let id: String
    let date: Date
    let pixels: Int
    let isFavorite: Bool
    /// Taille de l’original (0 si macOS ne la donne pas).
    var size: Int64 = 0
    var duration: TimeInterval = 0
}

/// Photos semblables entre elles ; `keep` est celle qu’Épure propose de garder.
struct PhotoGroup: Identifiable, Hashable, Sendable {
    let photos: [PhotoInfo]
    let keep: String
    var id: String { photos[0].id }
}

enum PhotoCategory: String, CaseIterable, Identifiable, Sendable {
    case similar, screenshots, videos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .similar: String(localized: "Semblables")
        case .screenshots: String(localized: "Captures d’écran")
        case .videos: String(localized: "Vidéos lourdes")
        }
    }

    var icon: String {
        switch self {
        case .similar: "square.on.square"
        case .screenshots: "camera.viewfinder"
        case .videos: "video"
        }
    }

    var criteria: String {
        switch self {
        case .similar: String(localized: "Photos prises à moins d’une minute d’écart et jugées proches par macOS. Dans chaque groupe, la favorite, sinon la mieux notée, sinon la plus grande est gardée ; les autres sont cochées.")
        case .screenshots: String(localized: "Captures d’écran de plus de 30 jours. Rien n’est coché : beaucoup servent de mémo.")
        case .videos: String(localized: "Vidéos de 100 Mo ou plus, les plus lourdes d’abord. Rien n’est coché.")
        }
    }
}

/// Niveau de ressemblance demandé : change les groupes sans relancer l’analyse.
enum Similarity: String, CaseIterable, Identifiable, Sendable {
    case identical, close, alike

    var id: String { rawValue }

    var title: String {
        switch self {
        case .identical: String(localized: "Quasi identiques")
        case .close: String(localized: "Très proches")
        case .alike: String(localized: "Ressemblantes")
        }
    }

    /// Distance Vision maximale. Mesurée sur des images d’Apple : même image éclaircie ≈ 0,16,
    /// même scène recadrée ≈ 0,5, autre vue du même lieu ≥ 0,74.
    var maxDistance: Float {
        switch self {
        case .identical: 0.3
        case .close: 0.5
        case .alike: 0.65
        }
    }
}

/// Règles de tri : fonctions pures, testées par scripts/test-photo-rules.swift.
enum PhotoRules {
    /// Seules les photos prises à moins d’une minute d’écart sont comparées (rafales, prises répétées).
    static let gap: TimeInterval = 60
    static let neighbours = 10
    static let screenshotAge: TimeInterval = 30 * 86_400
    static let heavyVideo: Int64 = 100_000_000

    /// Paires à comparer, dans des dates triées : chaque photo avec ses 10 suivantes prises à moins d’une minute.
    static func candidatePairs(_ dates: [Date]) -> [(Int, Int)] {
        var pairs: [(Int, Int)] = []
        for i in dates.indices {
            for j in (i + 1)..<min(i + 1 + neighbours, dates.count) where dates[j].timeIntervalSince(dates[i]) <= gap {
                pairs.append((i, j))
            }
        }
        return pairs
    }

    /// Groupes reliés de proche en proche (au moins 2 photos), dans l’ordre des photos.
    static func groups(count: Int, links: [(Int, Int)]) -> [[Int]] {
        var parent = Array(0..<count)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for (a, b) in links { parent[root(b)] = root(a) }
        let grouped = Dictionary(grouping: Set(links.flatMap { [$0.0, $0.1] }), by: root)
        return grouped.values.map { $0.sorted() }.filter { $0.count > 1 }.sorted { $0[0] < $1[0] }
    }

    /// Photo à garder : une favorite, sinon la mieux notée par macOS, sinon la plus grande.
    static func best(_ photos: [PhotoInfo], scores: [String: Float]) -> String {
        photos.max { a, b in
            (a.isFavorite ? 1 : 0, scores[a.id] ?? 0, a.pixels) < (b.isFavorite ? 1 : 0, scores[b.id] ?? 0, b.pixels)
        }!.id
    }

    static func isOldScreenshot(_ date: Date, now: Date) -> Bool {
        now.timeIntervalSince(date) > screenshotAge
    }

    static func heavyVideos(_ videos: [PhotoInfo]) -> [PhotoInfo] {
        videos.filter { $0.size >= heavyVideo }.sorted { $0.size > $1.size }
    }
}

/// Ce que l’analyse a lu : de quoi refaire les groupes à n’importe quel niveau sans relire les photos.
struct PhotoLibraryScan: Sendable {
    struct Link: Sendable {
        let a: Int, b: Int
        let distance: Float
    }

    var photos: [PhotoInfo] = []
    var links: [Link] = []
    var scores: [String: Float] = [:]
    var screenshots: [PhotoInfo] = []
    var videos: [PhotoInfo] = []
}

@MainActor
final class PhotoCleaner: ObservableObject {
    enum Phase: Equatable {
        case idle, denied, ready
        case analyzing(done: Int, total: Int)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var groups: [PhotoGroup] = []
    @Published private(set) var screenshots: [PhotoInfo] = []
    @Published private(set) var videos: [PhotoInfo] = []
    @Published var selection: Set<String> = []
    @Published private(set) var outcome: (text: String, isError: Bool)?
    @Published var similarity: Similarity = .close {
        didSet { if similarity != oldValue { refresh(reselect: true) } }
    }

    private var scan = PhotoLibraryScan()
    private var deleted: Set<String> = []

    func items(_ category: PhotoCategory) -> [PhotoInfo] {
        switch category {
        case .similar: groups.flatMap(\.photos)
        case .screenshots: screenshots
        case .videos: videos
        }
    }

    func analyze() {
        outcome = nil
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard status == .authorized || status == .limited else { phase = .denied; return }
            phase = .analyzing(done: 0, total: 0)
            scan = await Task.detached(priority: .userInitiated) {
                Self.read { done, total in
                    Task { @MainActor in self.phase = .analyzing(done: done, total: total) }
                }
            }.value
            deleted = []
            selection = []
            refresh(reselect: true)
            phase = .ready
        }
    }

    /// Refait les listes ; `reselect` recoche les photos proposées des groupes (après un changement de niveau).
    private func refresh(reselect: Bool) {
        let previous = Set(groups.flatMap(\.photos).map(\.id))
        let alive = scan.photos.map { !deleted.contains($0.id) }
        let links = scan.links.filter { $0.distance <= similarity.maxDistance && alive[$0.a] && alive[$0.b] }.map { ($0.a, $0.b) }
        groups = PhotoRules.groups(count: scan.photos.count, links: links).map { indices in
            let members = indices.map { scan.photos[$0] }
            return PhotoGroup(photos: members, keep: PhotoRules.best(members, scores: scan.scores))
        }
        screenshots = scan.screenshots.filter { !deleted.contains($0.id) }
        videos = scan.videos.filter { !deleted.contains($0.id) }
        if reselect {
            selection.subtract(previous)
            selection.formUnion(groups.flatMap { group in group.photos.map(\.id).filter { $0 != group.keep } })
        }
    }

    /// Supprime via Photos : macOS demande confirmation et garde les photos 30 jours dans « Supprimés récemment ».
    func delete(_ category: PhotoCategory) {
        let ids = items(category).map(\.id).filter(selection.contains)
        guard !ids.isEmpty else { return }
        Task {
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.deleteAssets(PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil))
                }
            } catch {
                // Refus dans la fenêtre de confirmation de macOS : rien à signaler.
                if (error as NSError).code != PHPhotosError.userCancelled.rawValue {
                    outcome = (String(localized: "Photos n’a pas pu supprimer la sélection : \(error.localizedDescription)"), true)
                }
                return
            }
            deleted.formUnion(ids)
            selection.subtract(ids)
            refresh(reselect: false)
            outcome = (String(localized: "\(ids.count) élément(s) dans « Supprimés récemment » de Photos, récupérables pendant 30 jours."), false)
        }
    }

    func openPrivacySettings() { openSystemSettings("com.apple.preference.security?Privacy_Photos") }

    /// Montre la photo dans l’app Photos (macOS demande une fois d’autoriser Épure à piloter Photos).
    func revealInPhotos(_ id: String) {
        Task.detached {
            let script = "on run argv\ntell application \"Photos\"\nactivate\nspotlight media item id (item 1 of argv)\nend tell\nend run"
            _ = try? runTool("/usr/bin/osascript", ["-e", script, id])
        }
    }

    nonisolated private static func read(progress: @escaping @Sendable (Int, Int) -> Void) -> PhotoLibraryScan {
        var scan = PhotoLibraryScan()
        let byDate = PHFetchOptions()
        byDate.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        var assets: [PHAsset] = []
        PHAsset.fetchAssets(with: .image, options: byDate).enumerateObjects { asset, _, _ in assets.append(asset) }
        scan.photos = assets.map { info($0) }

        let now = Date()
        scan.screenshots = assets
            .filter { $0.mediaSubtypes.contains(.photoScreenshot) && PhotoRules.isOldScreenshot($0.creationDate ?? .distantPast, now: now) }
            .map { info($0, sized: true) }

        var videos: [PhotoInfo] = []
        PHAsset.fetchAssets(with: .video, options: byDate).enumerateObjects { asset, _, _ in videos.append(info(asset, sized: true)) }
        scan.videos = PhotoRules.heavyVideos(videos)

        let pairs = PhotoRules.candidatePairs(scan.photos.map(\.date))
        let needed = Set(pairs.flatMap { [$0.0, $0.1] }).sorted()
        var prints: [Int: VNFeaturePrintObservation] = [:]
        for (done, index) in needed.enumerated() {
            if done % 20 == 0 { progress(done, needed.count) }
            scan.photos[index] = info(assets[index], sized: true)
            guard let image = thumbnail(scan.photos[index].id, side: 360) else { continue }
            let print = VNGenerateImageFeaturePrintRequest()
            var requests: [VNRequest] = [print]
            if #available(macOS 15, *) { requests.append(VNCalculateImageAestheticsScoresRequest()) }
            try? VNImageRequestHandler(cgImage: image).perform(requests)
            prints[index] = print.results?.first
            if #available(macOS 15, *), let score = (requests.last?.results?.first as? VNImageAestheticsScoresObservation)?.overallScore {
                scan.scores[scan.photos[index].id] = score
            }
        }
        scan.links = pairs.compactMap { a, b in
            var distance: Float = 0
            guard let pa = prints[a], let pb = prints[b], (try? pa.computeDistance(&distance, to: pb)) != nil,
                  distance <= Similarity.allCases.map(\.maxDistance).max()! else { return nil }
            return .init(a: a, b: b, distance: distance)
        }
        return scan
    }

    /// `sized` lit aussi la taille de l’original, plus lente : seulement pour ce qui sera affiché.
    /// Photos ne publie pas cette taille officiellement : on la lit seulement si la propriété existe.
    /// ponytail: clé « fileSize » non documentée ; à 0, la taille n’est simplement pas affichée.
    nonisolated private static func info(_ asset: PHAsset, sized: Bool = false) -> PhotoInfo {
        let size = !sized ? 0 : PHAssetResource.assetResources(for: asset)
            .filter { [.photo, .video, .fullSizePhoto, .fullSizeVideo].contains($0.type) && $0.responds(to: NSSelectorFromString("fileSize")) }
            .compactMap { ($0.value(forKey: "fileSize") as? NSNumber)?.int64Value }
            .max() ?? 0
        return PhotoInfo(id: asset.localIdentifier, date: asset.creationDate ?? .distantPast,
                         pixels: asset.pixelWidth * asset.pixelHeight, isFavorite: asset.isFavorite, size: size, duration: asset.duration)
    }

    /// Image lue d’un trait. Sans `download`, seulement ce qui est déjà sur le Mac (vignettes, analyse) ;
    /// avec, Photos va chercher l’original sur iCloud si le Mac n’en garde qu’une version réduite.
    nonisolated static func thumbnail(_ id: String, side: CGFloat, download: Bool = false) -> CGImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = download
        var image: NSImage?
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFit, options: options) { result, _ in
            image = result
        }
        return image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}
