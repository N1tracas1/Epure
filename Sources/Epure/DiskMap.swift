import AppKit
import SwiftUI

/// Un dossier ou un gros fichier du dossier personnel, avec la place qu’il occupe vraiment sur le disque.
/// Construit en arrière-plan puis lu seulement sur le fil principal, d’où `@unchecked Sendable`.
final class DiskNode: Identifiable, @unchecked Sendable {
    let url: URL
    let name: String
    /// Dossier qu’on peut ouvrir dans la carte (pas une app ni un paquet comme une bibliothèque Photos).
    let canOpen: Bool
    /// Dossier protégé par macOS dont la taille n’a pas pu être mesurée.
    var unmeasured = false
    var size: Int64 = 0
    var children: [DiskNode] = []
    /// Fichiers trop petits pour avoir leur propre bloc, additionnés.
    var smallFiles: Int64 = 0
    weak var parent: DiskNode?

    var id: String { url.path }

    init(url: URL, canOpen: Bool) {
        self.url = url
        self.name = FileManager.default.displayName(atPath: url.path)
        self.canOpen = canOpen
    }

    /// Additionne les tailles de bas en haut et trie chaque niveau du plus gros au plus petit.
    func total() -> Int64 {
        size += smallFiles + children.reduce(0) { $0 + $1.total() }
        children.sort { $0.size > $1.size }
        return size
    }

    var ancestors: [DiskNode] {
        var chain: [DiskNode] = []
        var node: DiskNode? = self
        while let current = node { chain.insert(current, at: 0); node = current.parent }
        return chain
    }
}

enum DiskMapBuilder {
    /// Fichiers à partir de cette taille : un bloc à eux ; en dessous, regroupés dans « Autres fichiers ».
    static let ownBlockSize: Int64 = 50 * 1_048_576

    static func build(root: URL, progress: @escaping @Sendable (Int, String) -> Void) -> DiskNode {
        let manager = FileManager.default
        let rootNode = DiskNode(url: root, canOpen: true)
        // Sans « Accès complet au disque », entrer dans les données des autres apps fait surgir
        // une demande d’autorisation de macOS : on les laisse non mesurées.
        // Les simulateurs d’iOS rangent aussi des données d’apps protégées, dans Devices.
        let protected = hasFullDiskAccess() ? [] : ["Library/Containers", "Library/Group Containers", "Library/Developer/CoreSimulator/Devices"]
            .map { root.appendingPathComponent($0).path }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey]
        var folders = [root.standardizedFileURL.path: rootNode]
        var files = 0
        var lastReport = Date.distantPast
        guard let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { return rootNode }
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true,
                  let parent = folders[url.deletingLastPathComponent().standardizedFileURL.path] else { continue }
            if values.isDirectory == true {
                let node = DiskNode(url: url, canOpen: values.isPackage != true)
                node.parent = parent
                parent.children.append(node)
                if protected.contains(url.path) {
                    node.unmeasured = true
                    enumerator.skipDescendants()
                } else {
                    folders[url.standardizedFileURL.path] = node
                }
                continue
            }
            files += 1
            let size = Int64(values.totalFileAllocatedSize ?? 0)
            // Fichier dans une app ou un paquet : compté dans le paquet, sans bloc à lui.
            if size >= ownBlockSize && parent.canOpen {
                let node = DiskNode(url: url, canOpen: false)
                node.size = size
                node.parent = parent
                parent.children.append(node)
            } else {
                parent.smallFiles += size
            }
            if Date().timeIntervalSince(lastReport) > 0.1 {
                lastReport = Date()
                progress(files, url.deletingLastPathComponent().path.replacingOccurrences(of: root.path, with: "~"))
            }
        }
        _ = rootNode.total()
        return rootNode
    }

    /// Disposition « squarified » : des blocs proportionnels aux valeurs (triées du plus grand au plus petit),
    /// aussi proches du carré que possible.
    static func treemap(_ values: [Double], in rect: CGRect) -> [CGRect] {
        var rects = Array(repeating: CGRect.zero, count: values.count)
        let total = values.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else { return rects }
        // Les valeurs nulles (en fin de liste, puisqu’elle est triée) n’ont pas de bloc.
        let areas = values.prefix { $0 > 0 }.map { $0 / total * rect.width * rect.height }
        var free = rect
        var start = 0
        while start < areas.count {
            let vertical = free.width >= free.height
            let side = vertical ? free.height : free.width
            // Pire allongement des blocs d’une rangée posée le long du petit côté.
            func worst(_ end: Int) -> Double {
                let row = areas[start..<end]
                let thickness = row.reduce(0, +) / side
                guard thickness > 0 else { return .infinity }
                return row.map { max($0 / thickness / thickness, thickness * thickness / max($0, .leastNonzeroMagnitude)) }.max() ?? .infinity
            }
            var end = start + 1
            while end < areas.count, worst(end + 1) <= worst(end) { end += 1 }
            let thickness = areas[start..<end].reduce(0, +) / side
            var offset = 0.0
            for i in start..<end {
                let length = thickness > 0 ? areas[i] / thickness : 0
                rects[i] = vertical
                    ? CGRect(x: free.minX, y: free.minY + offset, width: thickness, height: length)
                    : CGRect(x: free.minX + offset, y: free.minY, width: length, height: thickness)
                offset += length
            }
            free = vertical
                ? CGRect(x: free.minX + thickness, y: free.minY, width: free.width - thickness, height: free.height)
                : CGRect(x: free.minX, y: free.minY + thickness, width: free.width, height: free.height - thickness)
            start = end
        }
        return rects
    }
}

@MainActor
final class DiskMapModel: ObservableObject {
    @Published private(set) var root: DiskNode?
    @Published var current: DiskNode?
    @Published private(set) var isScanning = false
    @Published private(set) var progressText = ""

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        progressText = String(localized: "Préparation…")
        let home = FileManager.default.homeDirectoryForCurrentUser
        Task {
            let tree = await Task.detached(priority: .userInitiated) {
                DiskMapBuilder.build(root: home) { count, folder in
                    Task { @MainActor in self.progressText = String(localized: "\(count) fichiers parcourus · \(folder)") }
                }
            }.value
            root = tree
            current = tree
            isScanning = false
        }
    }
}

struct DiskMapView: View {
    @ObservedObject var model: DiskMapModel
    let disk: DiskSpace?

    /// Au-delà, les plus petits éléments sont regroupés dans un seul bloc.
    private let maxBlocks = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if model.isScanning {
                VStack(spacing: 10) {
                    Spacer()
                    ProgressView()
                    Text(model.progressText).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .padding()
            } else if let node = model.current {
                treemap(node)
                    .frame(height: 300)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 14)
                Divider()
                list(node)
                    .id(node.id)  // nouvelle liste à chaque dossier : on repart du haut
            } else {
                ContentUnavailableView {
                    Label("Carte du disque", systemImage: Page.diskMap.icon)
                } description: {
                    Text("Épure mesure chaque dossier de ton dossier personnel. Cela peut prendre une ou deux minutes.")
                } actions: {
                    Button("Analyser") { model.scan() }.buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(Page.diskMap.explanation).foregroundStyle(.secondary).lineLimit(3)
                Spacer()
                Button { model.scan() } label: { Label("Analyser à nouveau", systemImage: "arrow.clockwise") }
                    .disabled(model.isScanning || model.root == nil)
            }
            if let root = model.root, let disk, !model.isScanning {
                Text("Ton dossier personnel occupe \(formatBytes(root.size)). macOS, les apps et le reste du disque : \(formatBytes(max(0, disk.used - root.size))).")
                    .font(.callout)
            }
            if let node = model.current, !model.isScanning {
                HStack(spacing: 4) {
                    ForEach(node.ancestors) { step in
                        if step !== node.ancestors.first { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                        Button(step.name) { model.current = step }
                            .buttonStyle(.link)
                            .disabled(step === node)
                    }
                }
                .font(.callout)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    /// Blocs affichés : les plus gros éléments, puis un bloc pour le reste.
    private func blocks(_ node: DiskNode) -> [(label: String, size: Int64, node: DiskNode?)] {
        var shown = node.children.prefix(maxBlocks).filter { $0.size > 0 }.map { (label: $0.name, size: $0.size, node: Optional($0)) }
        let rest = node.children.dropFirst(maxBlocks).reduce(0) { $0 + $1.size } + node.smallFiles
        if rest > 0 { shown.append((String(localized: "Autres fichiers"), rest, nil)) }
        return shown
    }

    private func treemap(_ node: DiskNode) -> some View {
        let items = blocks(node).sorted { $0.size > $1.size }
        return GeometryReader { geometry in
            let rects = DiskMapBuilder.treemap(items.map { Double($0.size) }, in: CGRect(origin: .zero, size: geometry.size))
            ZStack(alignment: .topLeading) {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    let rect = rects[index].insetBy(dx: 1, dy: 1)
                    if rect.width > 0, rect.height > 0 {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(color(index, item.node))
                            .overlay(alignment: .topLeading) {
                                if rect.width > 70, rect.height > 30 {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.label).font(.caption.weight(.semibold)).lineLimit(1)
                                        Text(formatBytes(item.size)).font(.caption2)
                                    }
                                    .foregroundStyle(.white)
                                    .padding(5)
                                }
                            }
                            .frame(width: rect.width, height: rect.height)
                            .offset(x: rect.minX, y: rect.minY)
                            .help("\(item.label) · \(formatBytes(item.size))")
                            .onTapGesture { if let target = item.node, target.canOpen { model.current = target } }
                    }
                }
            }
        }
    }

    private func color(_ index: Int, _ node: DiskNode?) -> Color {
        guard let node else { return .gray.opacity(0.5) }
        if !node.canOpen { return .gray.opacity(0.75) }
        return Color(hue: (0.38 + Double(index) * 0.11).truncatingRemainder(dividingBy: 1), saturation: 0.45, brightness: 0.72)
    }

    private func list(_ node: DiskNode) -> some View {
        List(node.children) { child in
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: child.url.path)).resizable().frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(child.name).lineLimit(1)
                    ProgressView(value: node.size > 0 ? Double(child.size) / Double(node.size) : 0)
                        .tint(Brand.accent)
                }
                Spacer(minLength: 8)
                Text(child.unmeasured ? String(localized: "Non mesuré (protégé par macOS)") : formatBytes(child.size))
                    .monospacedDigit()
                    .foregroundStyle(child.unmeasured ? .secondary : .primary)
                    .frame(minWidth: 90, alignment: .trailing)
                Button { NSWorkspace.shared.activateFileViewerSelecting([child.url]) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless)
                    .help("Afficher dans le Finder")
                Image(systemName: "chevron.right").opacity(child.canOpen ? 1 : 0).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { if child.canOpen { model.current = child } }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
    }
}
