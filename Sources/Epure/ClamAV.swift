import AppKit
import Foundation

struct InfectedFile: Identifiable, Sendable {
    var id: String { url.path }
    let url: URL
    let threat: String
}

/// Lit la sortie d’un processus ligne par ligne, depuis le fil de lecture du système.
private final class LineReader: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()
    private let onLine: @Sendable (String) -> Void

    init(onLine: @escaping @Sendable (String) -> Void) { self.onLine = onLine }

    func append(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            lines.append(String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self))
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        lock.unlock()
        lines.forEach(onLine)
    }
}

/// Pilote ClamAV (antivirus libre) installé via Homebrew : installation, signatures, analyse.
@MainActor
final class ClamAVManager: ObservableObject {
    enum State: Equatable {
        case checking, notInstalled, installing, ready, updating, scanning
    }

    @Published private(set) var state: State = .checking
    @Published private(set) var statusLine = ""
    @Published private(set) var signaturesDate: Date?
    @Published private(set) var filesScanned = 0
    @Published private(set) var currentFile = ""
    @Published private(set) var infected: [InfectedFile] = []
    @Published private(set) var lastScan: (folder: String, date: Date, files: Int)?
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
        run(brew, ["install", "clamav"]) { [weak self] success in
            guard let self else { return }
            guard success, self.prefix != nil else {
                self.errorMessage = String(localized: "L’installation de ClamAV a échoué. Essaie dans le Terminal : brew install clamav")
                self.refresh()
                return
            }
            self.configureFreshclam()
            self.state = .ready
            self.update()
        }
    }

    /// Homebrew fournit un modèle de configuration qu’il faut activer (ligne « Example » à retirer).
    private func configureFreshclam() {
        guard let prefix else { return }
        let config = "\(prefix)/etc/clamav/freshclam.conf"
        guard !FileManager.default.fileExists(atPath: config),
              let sample = try? String(contentsOfFile: config + ".sample", encoding: .utf8) else { return }
        let enabled = sample.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) == "Example" ? "# Example" : String($0) }
            .joined(separator: "\n")
        try? enabled.write(toFile: config, atomically: true, encoding: .utf8)
    }

    func update() {
        guard let prefix, !isBusy else { return }
        configureFreshclam()
        state = .updating
        errorMessage = nil
        statusLine = String(localized: "Téléchargement des signatures de virus…")
        run("\(prefix)/bin/freshclam", ["--stdout"]) { [weak self] success in
            guard let self else { return }
            if !success { self.errorMessage = String(localized: "La mise à jour des signatures a échoué (connexion Internet ?).") }
            self.refresh()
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
        statusLine = String(localized: "Chargement des signatures (quelques secondes)…")
        let folderName = folder.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
        run("\(prefix)/bin/clamscan", ["-r", "--stdout", "--no-summary", "--cross-fs=no", folder.path], onLine: { [weak self] line in
            self?.handleScanLine(line)
        }) { [weak self] _ in
            guard let self else { return }
            // clamscan renvoie 1 quand il trouve un virus : ce n’est pas un échec.
            self.lastScan = (folderName, Date(), self.filesScanned)
            self.statusLine = ""
            self.refresh()
        }
    }

    private func handleScanLine(_ line: String) {
        guard let separator = line.range(of: ": ", options: .backwards) else { return }
        let path = String(line[..<separator.lowerBound])
        let verdict = String(line[separator.upperBound...])
        filesScanned += 1
        currentFile = (path as NSString).lastPathComponent
        statusLine = ""
        if verdict.hasSuffix(" FOUND") {
            infected.append(InfectedFile(url: URL(fileURLWithPath: path), threat: String(verdict.dropLast(6))))
        }
    }

    func cancel() {
        wasCancelled = true
        process?.terminate()
    }

    func moveToTrash(_ file: InfectedFile) {
        do {
            try FileManager.default.trashItem(at: file.url, resultingItemURL: nil)
            infected.removeAll { $0.id == file.id }
        } catch {
            errorMessage = String(localized: "Impossible de mettre \(file.url.lastPathComponent) à la corbeille : \(error.localizedDescription)")
        }
    }

    // MARK: - Processus

    private func run(_ executable: String, _ arguments: [String], onLine: ((String) -> Void)? = nil, completion: @escaping (Bool) -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["HOMEBREW_NO_ENV_HINTS"] = "1"
        process.environment = environment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let reader = LineReader { [weak self] line in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let onLine { onLine(line) } else if !line.trimmingCharacters(in: .whitespaces).isEmpty { self.statusLine = line }
            }
        }
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty { reader.append(data) }
        }
        wasCancelled = false
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { @MainActor [weak self] in
                // Laisse le temps aux dernières lignes d’arriver.
                try? await Task.sleep(for: .milliseconds(300))
                pipe.fileHandleForReading.readabilityHandler = nil
                guard let self else { return }
                self.process = nil
                completion(status == 0 || (status == 1 && executable.hasSuffix("clamscan")) || self.wasCancelled)
            }
        }
        do {
            try process.run()
            self.process = process
        } catch {
            errorMessage = String(localized: "Impossible de lancer \(executable) : \(error.localizedDescription)")
            refresh()
        }
    }
}
