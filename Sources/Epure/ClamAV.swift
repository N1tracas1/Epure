import AppKit
import Foundation

struct InfectedFile: Identifiable, Sendable {
    var id: String { url.path }
    let url: URL
    let threat: String
}

/// Bilan d’une analyse, construit à partir de ce que clamscan a réellement répondu.
struct ScanTally: Sendable {
    var scanned = 0
    var unreadable = 0
    var current = ""
    var infected: [InfectedFile] = []

    /// Une ligne de clamscan : « chemin: OK », « chemin: Nom FOUND », ou une erreur d’accès.
    mutating func add(_ line: String, root: String) {
        if line.hasSuffix(": OK") {
            scanned += 1
            current = (String(line.dropLast(4)) as NSString).lastPathComponent
        } else if line.hasSuffix(" FOUND"), let separator = line.range(of: ": ", options: .backwards) {
            let path = String(line[..<separator.lowerBound])
            scanned += 1
            // Un nom de fichier piégé (avec retour à la ligne) peut fabriquer une fausse ligne :
            // on n’accepte qu’un fichier ordinaire situé dans le dossier analysé.
            var isDirectory: ObjCBool = false
            guard path.hasPrefix(root.hasSuffix("/") ? root : root + "/"),
                  FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else { return }
            infected.append(InfectedFile(url: URL(fileURLWithPath: path), threat: String(line[separator.upperBound...].dropLast(6))))
        } else if line.contains("ERROR") || line.contains("Access denied") || line.contains("Permission denied") || line.contains("Can't open") {
            unreadable += 1
        }
    }
}

/// Bilan partagé entre le fil qui lit clamscan et l’interface, qui le relit toutes les 200 ms.
private final class TallyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var tally = ScanTally()

    func add(_ line: String, root: String) {
        lock.lock()
        tally.add(line, root: root)
        lock.unlock()
    }

    var snapshot: ScanTally {
        lock.lock()
        defer { lock.unlock() }
        return tally
    }
}

/// Pilote ClamAV (antivirus libre) installé via Homebrew : installation, signatures, analyse.
@MainActor
final class ClamAVManager: ObservableObject {
    enum State: Equatable {
        case checking, notInstalled, installing, ready, updating, scanning
    }

    struct LastScan {
        let folder: String
        let date: Date
        let files: Int
        let unreadable: Int
    }

    @Published private(set) var state: State = .checking
    @Published private(set) var statusLine = ""
    @Published private(set) var signaturesDate: Date?
    @Published private(set) var filesScanned = 0
    @Published private(set) var currentFile = ""
    @Published private(set) var infected: [InfectedFile] = []
    @Published private(set) var lastScan: LastScan?
    @Published private(set) var errorMessage: String?

    private var process: Process?
    private var wasCancelled = false

    private static let prefixes = ["/opt/homebrew", "/usr/local"]
    private var prefix: String? { Self.prefixes.first { FileManager.default.fileExists(atPath: "\($0)/bin/clamscan") } }
    private var brew: String? { Self.prefixes.map { "\($0)/bin/brew" }.first { FileManager.default.fileExists(atPath: $0) } }

    var isBusy: Bool { [.installing, .updating, .scanning, .checking].contains(state) }
    var canInstall: Bool { brew != nil }

    init() { refresh() }

    func refresh() {
        guard let prefix else {
            state = .notInstalled
            return
        }
        let database = "\(prefix)/var/lib/clamav"
        signaturesDate = ["daily.cld", "daily.cvd"]
            .compactMap { try? FileManager.default.attributesOfItem(atPath: "\(database)/\($0)")[.modificationDate] as? Date }
            .max()
        state = .ready
    }

    // MARK: - Installation et mise à jour

    func install() {
        guard let brew, !isBusy else { return }
        state = .installing
        errorMessage = nil
        statusLine = String(localized: "Téléchargement de ClamAV avec Homebrew…")
        Task {
            let status = await launch(brew, ["install", "clamav"], onLine: statusUpdater())
            guard status == 0, prefix != nil else {
                errorMessage = String(localized: "L’installation de ClamAV a échoué. Essaie dans le Terminal : brew install clamav")
                refresh()
                return
            }
            state = .ready
            update()
        }
    }

    /// Homebrew fournit un modèle de configuration qu’il faut activer (ligne « Example » à retirer).
    /// Renvoie faux si la configuration n’a pas pu être écrite.
    private func configureFreshclam() -> Bool {
        guard let prefix else { return false }
        let config = "\(prefix)/etc/clamav/freshclam.conf"
        if FileManager.default.fileExists(atPath: config) { return true }
        guard let sample = try? String(contentsOfFile: config + ".sample", encoding: .utf8) else { return false }
        let enabled = sample.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) == "Example" ? "# Example" : String($0) }
            .joined(separator: "\n")
        return (try? enabled.write(toFile: config, atomically: true, encoding: .utf8)) != nil
    }

    func update() {
        guard let prefix, !isBusy else { return }
        errorMessage = nil
        guard configureFreshclam() else {
            errorMessage = String(localized: "Impossible de préparer la configuration de ClamAV (freshclam.conf).")
            return
        }
        state = .updating
        statusLine = String(localized: "Téléchargement des signatures de virus…")
        Task {
            let status = await launch("\(prefix)/bin/freshclam", ["--stdout"], onLine: statusUpdater())
            if status != 0 { errorMessage = String(localized: "La mise à jour des signatures a échoué (connexion Internet ?).") }
            refresh()
        }
    }

    // MARK: - Analyse

    func scan(_ folder: URL) {
        guard let prefix, !isBusy else { return }
        state = .scanning
        errorMessage = nil
        filesScanned = 0
        currentFile = ""
        infected = []
        lastScan = nil
        statusLine = String(localized: "Chargement des signatures (quelques secondes)…")
        let root = folder.standardizedFileURL.path
        let folderName = root.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
        let box = TallyBox()
        Task {
            // L’interface relit le bilan 5 fois par seconde, plutôt qu’à chaque fichier.
            let publisher = Task { @MainActor in
                while !Task.isCancelled {
                    self.publish(box.snapshot)
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            let status = await launch("\(prefix)/bin/clamscan", ["-r", "--stdout", "--no-summary", "--cross-fs=no", root]) { line in
                box.add(line, root: root)
            }
            publisher.cancel()
            let tally = box.snapshot
            publish(tally)
            statusLine = ""
            // clamscan : 0 = rien trouvé, 1 = virus trouvé, 2 = erreur (souvent quelques fichiers illisibles).
            let completed = status == 0 || status == 1 || (status == 2 && tally.scanned > 0 && tally.unreadable > 0)
            if wasCancelled {
                errorMessage = String(localized: "Analyse arrêtée : \(tally.scanned) fichiers analysés, résultat incomplet.")
            } else if completed {
                lastScan = LastScan(folder: folderName, date: Date(), files: tally.scanned, unreadable: tally.unreadable)
            } else {
                errorMessage = String(localized: "L’analyse n’a pas abouti (code \(Int(status))) : le résultat est incomplet.")
            }
            refresh()
        }
    }

    private func publish(_ tally: ScanTally) {
        filesScanned = tally.scanned
        currentFile = tally.current
        infected = tally.infected
        if tally.scanned > 0 { statusLine = "" }
    }

    func cancel() {
        wasCancelled = true
        process?.terminate()
    }

    /// Réanalyse le fichier avant de le jeter : la ligne « FOUND » pouvait venir d’un nom de fichier piégé.
    func moveToTrash(_ file: InfectedFile) {
        guard let prefix, !isBusy else { return }
        errorMessage = nil
        Task {
            let status = await launch("\(prefix)/bin/clamscan", ["--no-summary", "--stdout", file.url.path]) { _ in }
            guard status == 1 else {
                infected.removeAll { $0.id == file.id }
                errorMessage = String(localized: "\(file.url.lastPathComponent) n’est pas détecté comme infecté en le réanalysant : il n’a pas été déplacé.")
                return
            }
            do {
                let size = (try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                try FileManager.default.trashItem(at: file.url, resultingItemURL: nil)
                History.append([HistoryEntry(date: Date(), path: file.url.path, size: Int64(size))])
                infected.removeAll { $0.id == file.id }
            } catch {
                errorMessage = String(localized: "Impossible de mettre \(file.url.lastPathComponent) à la corbeille : \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Processus

    private func statusUpdater() -> @Sendable (String) -> Void {
        { [weak self] line in
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            Task { @MainActor [weak self] in self?.statusLine = line }
        }
    }

    /// Lance l’outil et lit toute sa sortie jusqu’à la fin. Renvoie le code de sortie (-1 s’il n’a pas pu démarrer).
    private func launch(_ executable: String, _ arguments: [String], onLine: @escaping @Sendable (String) -> Void) async -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        // Environnement minimal : rien d’hérité qui puisse détourner les outils lancés.
        let inherited = ProcessInfo.processInfo.environment
        var environment = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "HOMEBREW_NO_ENV_HINTS": "1", "LANG": "en_US.UTF-8"]
        for key in ["HOME", "USER", "LOGNAME", "TMPDIR"] { environment[key] = inherited[key] }
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        wasCancelled = false
        do {
            try process.run()
        } catch {
            errorMessage = String(localized: "Impossible de lancer \(executable) : \(error.localizedDescription)")
            return -1
        }
        self.process = process
        let handle = pipe.fileHandleForReading
        await Task.detached(priority: .userInitiated) {
            // Lecture jusqu’à la fin du flux : aucune ligne perdue, même la dernière sans retour à la ligne.
            do {
                for try await line in handle.bytes.lines { onLine(line) }
            } catch {}
        }.value
        process.waitUntilExit()
        self.process = nil
        return process.terminationStatus
    }
}
