import SwiftUI

struct HomeView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var monitor: SystemMonitor

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                hero
                if model.homeScanned && !model.isScanning { suggestion }
                Text("Tout ce qu’Épure peut vérifier")
                    .font(.headline)
                    .padding(.top, 4)
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach([Page.junk, .largeFiles, .downloads, .developer, .duplicates, .apps, .orphans, .startup, .trash]) { page in
                        ModuleCard(model: model, page: page)
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
    }

    private var hero: some View {
        HStack(spacing: 28) {
            DiskRing(fraction: model.disk?.usedFraction ?? 0)
                .frame(width: 130, height: 130)
            VStack(alignment: .leading, spacing: 10) {
                Text("Ton Mac")
                    .font(.largeTitle.bold())
                if let disk = model.disk {
                    Text("\(formatBytes(disk.free)) disponibles sur \(formatBytes(disk.total))")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                performanceChips
                if model.scanningPage == .home {
                    ScanProgressView(model: model).frame(maxWidth: 360)
                } else {
                    Button { model.scan(.home) } label: {
                        Label(model.homeScanned ? String(localized: "Analyser à nouveau") : String(localized: "Analyser mon Mac"), systemImage: "magnifyingglass")
                            .padding(.horizontal, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(model.isScanning)
                    .padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
    }

    private var performanceChips: some View {
        Button { model.page = .performance } label: {
            HStack(spacing: 14) {
                Label("Processeur \(Int((monitor.cpuUsage * 100).rounded())) %", systemImage: "cpu")
                Label("Mémoire \(formatMemory(monitor.memoryUsed)) / \(formatMemory(monitor.memoryTotal))", systemImage: "memorychip")
                    .foregroundStyle(monitor.pressure == .normal ? Color.secondary : monitor.pressure.color)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Voir les performances en détail")
    }

    @ViewBuilder
    private var suggestion: some View {
        let junkSize = model.selectedSize(.junk)
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: junkSize > 0 ? "sparkles" : "checkmark.seal.fill")
                .font(.system(size: 30))
                .foregroundStyle(Brand.accent)
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 4) {
                if junkSize > 0 {
                    Text("\(formatBytes(junkSize)) peuvent être libérés sans risque")
                        .font(.title3.bold())
                    Text("Des fichiers temporaires que tes apps recréeront si besoin.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Rien d’inutile à nettoyer")
                        .font(.title3.bold())
                    Text("Jette un œil aux gros fichiers ou à la corbeille pour gagner de la place.")
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if junkSize > 0 {
                Button("Voir le détail") { model.page = .junk }
                Button("Nettoyer") { model.pending = .cleanJunk }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        }
        .padding(20)
        .background(Brand.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Brand.accent.opacity(0.35)))
    }
}

private struct ModuleCard: View {
    @ObservedObject var model: AppModel
    let page: Page

    var body: some View {
        Button { model.page = page } label: {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: page.icon)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(page.safety.color)
                    .frame(width: 42, height: 42)
                    .background(page.safety.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.title).font(.headline)
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(model.results[page] == nil ? .secondary : .primary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private var summary: String {
        if model.scanningPage == page || (model.scanningPage == .home && Page.homeScan.contains(page)) {
            return String(localized: "Analyse en cours…")
        }
        guard let found = model.results[page] else { return String(localized: "Pas encore analysé") }
        if page == .trash && model.trashListingDenied {
            return found.isEmpty ? String(localized: "Contenu non visible · tu peux la vider") : String(localized: "Au moins \(formatBytes(model.totalSize(page))) à vider")
        }
        if found.isEmpty { return page.emptyMessage }
        let size = formatBytes(model.totalSize(page))
        return switch page {
        case .junk: String(localized: "\(size) à libérer")
        case .largeFiles: String(localized: "\(found.count) fichier(s) · \(size)")
        case .duplicates: String(localized: "\(found.count) copie(s) · \(size)")
        case .downloads, .developer, .hidden, .orphans: String(localized: "\(size) à vérifier")
        case .apps: String(localized: "\(found.count) apps installées")
        case .startup: String(localized: "\(found.count) programme(s) au démarrage")
        case .trash: String(localized: "\(size) dans la corbeille")
        case .optimization, .home, .diskMap, .performance, .security, .automation, .mail, .photos: ""
        }
    }
}

struct DiskRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 14)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(fraction > 0.9 ? Color.red : Brand.accent, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.6), value: fraction)
            VStack(spacing: 0) {
                Text("\(Int((fraction * 100).rounded())) %")
                    .font(.title.bold())
                    .monospacedDigit()
                Text("utilisé")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct ScanProgressView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let fraction = model.progressFraction {
                ProgressView(value: fraction) {
                    Text("Analyse en cours… \(Int(fraction * 100)) %")
                }
            } else {
                ProgressView { Text("Analyse en cours…") }
                    .progressViewStyle(.linear)
            }
            Text(model.progressMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}
