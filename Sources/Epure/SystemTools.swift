import AppKit

/// macOS ne laisse lister la corbeille qu’avec l’« Accès complet au disque » : c’est le test le plus simple.
func hasFullDiskAccess() -> Bool {
    let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
    return (try? FileManager.default.contentsOfDirectory(atPath: trash.path)) != nil
}

/// Ouvre un panneau des Réglages Système, ex. "com.apple.preference.security?Privacy_Automation".
func openSystemSettings(_ pane: String) {
    if let url = URL(string: "x-apple.systempreferences:\(pane)") { NSWorkspace.shared.open(url) }
}

struct ToolResult: Sendable {
    let status: Int32
    let output: String
    let errors: String
}

/// Lance un outil du système et attend sa fin (à appeler hors du fil principal).
/// Les deux sorties sont lues en parallèle : lire l’une puis l’autre bloquerait l’outil
/// dès que la seconde dépasse la capacité de son tuyau.
func runTool(_ path: String, _ arguments: [String]) throws -> ToolResult {
    final class Box: @unchecked Sendable { var data = Data() }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let output = Pipe(), errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let errorData = Box()
    let group = DispatchGroup()
    DispatchQueue.global().async(group: group) { errorData.data = errors.fileHandleForReading.readDataToEndOfFile() }
    let outputData = output.fileHandleForReading.readDataToEndOfFile()
    group.wait()
    process.waitUntilExit()
    return ToolResult(status: process.terminationStatus, output: String(decoding: outputData, as: UTF8.self), errors: String(decoding: errorData.data, as: UTF8.self))
}

/// Fin de tâche en deux temps : « Quitter » (comme ⌘Q), puis, après une confirmation à part, « Forcer l’arrêt ».
enum EndTask {
    /// Une app de l’utilisateur : jamais Épure, jamais une app de macOS (Finder, Dock…).
    static func canEnd(pid: Int32, bundlePath: String?, ownPID: Int32) -> Bool {
        guard pid > 1, pid != ownPID, let bundlePath, !bundlePath.isEmpty else { return false }
        return !["/System/", "/usr/", "/sbin/", "/bin/", "/Library/Apple/"].contains { bundlePath.hasPrefix($0) }
    }

    /// Vrai si toutes les apps se sont arrêtées avant le délai.
    @MainActor
    static func waitGone(_ apps: [NSRunningApplication], seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while apps.contains(where: { !$0.isTerminated }), Date() < deadline { try? await Task.sleep(for: .milliseconds(250)) }
        return apps.allSatisfy(\.isTerminated)
    }
}
