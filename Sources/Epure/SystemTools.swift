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
