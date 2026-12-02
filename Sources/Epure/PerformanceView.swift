import AppKit
import Charts
import SwiftUI

struct PerformanceView: View {
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                HStack(spacing: 14) {
                    UsageCard(
                        title: String(localized: "Processeur"), icon: "cpu",
                        fraction: monitor.cpuUsage,
                        value: String(localized: "\(Int((monitor.cpuUsage * 100).rounded())) %"),
                        detail: String(localized: "\(monitor.coreCount) cœurs")
                    )
                    UsageCard(
                        title: String(localized: "Mémoire"), icon: "memorychip",
                        fraction: monitor.memoryFraction,
                        value: String(localized: "\(formatMemory(monitor.memoryUsed)) / \(formatMemory(monitor.memoryTotal))"),
                        detail: String(localized: "Pression : \(monitor.pressure.text)"),
                        detailColor: monitor.pressure.color
                    )
                }
                historyChart
                advice
                HStack(alignment: .top, spacing: 14) {
                    ProcessList(
                        title: String(localized: "Ce qui sollicite le processeur"),
                        usages: Array(monitor.usages.sorted { $0.cpu > $1.cpu }.prefix(8)),
                        value: { String(format: "%.0f %%", $0.cpu) },
                        model: model
                    )
                    ProcessList(
                        title: String(localized: "Ce qui occupe la mémoire"),
                        usages: Array(monitor.usages.sorted { $0.memory > $1.memory }.prefix(8)),
                        value: { formatMemory($0.memory) },
                        model: model
                    )
                }
            }
            .padding(24)
        }
        .onAppear { monitor.wantsProcesses = true }
        .onDisappear { monitor.wantsProcesses = false }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: Page.performance.icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Brand.accent)
                .frame(width: 46, height: 46)
                .background(Brand.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text(Page.performance.title).font(.title2.bold())
                    Label("En direct", systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Brand.accent)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Brand.accent.opacity(0.12), in: Capsule())
                }
                Text(Page.performance.explanation)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var historyChart: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Les 2 dernières minutes").font(.headline)
            Chart {
                ForEach(monitor.history) { sample in
                    LineMark(x: .value(String(localized: "Heure"), sample.date), y: .value(String(localized: "Utilisation"), sample.cpu), series: .value(String(localized: "Mesure"), String(localized: "Processeur")))
                        .foregroundStyle(by: .value(String(localized: "Mesure"), String(localized: "Processeur")))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value(String(localized: "Heure"), sample.date), y: .value(String(localized: "Utilisation"), sample.memory), series: .value(String(localized: "Mesure"), String(localized: "Mémoire")))
                        .foregroundStyle(by: .value(String(localized: "Mesure"), String(localized: "Mémoire")))
                        .interpolationMethod(.monotone)
                }
            }
            .chartForegroundStyleScale([String(localized: "Processeur"): Brand.accent, String(localized: "Mémoire"): Color.blue])
            .chartYScale(domain: 0...100)
            .chartYAxis { AxisMarks(values: [0, 50, 100]) { value in
                AxisGridLine()
                AxisValueLabel { if let percent = value.as(Int.self) { Text("\(percent) %") } }
            } }
            .chartXAxis(.hidden)
            .frame(height: 150)
        }
        .padding(16)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var advice: some View {
        let (icon, color, text) = adviceContent
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(color).frame(width: 32)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }

    private var adviceContent: (String, Color, String) {
        switch monitor.pressure {
        case .critical:
            return ("exclamationmark.triangle.fill", .red, String(localized: "La mémoire est saturée : ton Mac ralentit. Quitte les apps qui en occupent le plus (liste de droite)."))
        case .warning:
            return ("exclamationmark.circle.fill", .orange, String(localized: "La mémoire commence à manquer. Fermer une ou deux apps gourmandes rendra ton Mac plus réactif."))
        case .normal where monitor.cpuUsage > 0.85:
            return ("flame.fill", .orange, String(localized: "Le processeur tourne à plein régime. Regarde à gauche quelle app le sollicite."))
        case .normal:
            let swap = monitor.swapUsed > 1_073_741_824 ? String(localized: " macOS utilise un peu le disque en renfort (\(formatMemory(monitor.swapUsed))), c’est normal.") : ""
            return ("checkmark.seal.fill", Brand.accent, String(localized: "Tout va bien : ton Mac a de la marge.\(swap) Pas besoin de « nettoyer » la mémoire, macOS la gère tout seul."))
        }
    }
}

/// Mémoire vive en unités binaires (« 16 Go » plutôt que « 17,18 Go »).
func formatMemory(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
}

private struct UsageCard: View {
    let title: String
    let icon: String
    let fraction: Double
    let value: String
    let detail: String
    var detailColor: Color = .secondary

    private var color: Color { fraction > 0.9 ? .red : fraction > 0.75 ? .orange : Brand.accent }

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 9)
                Circle()
                    .trim(from: 0, to: min(fraction, 1))
                    .stroke(color, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.5), value: fraction)
                Image(systemName: icon).font(.title3).foregroundStyle(color)
            }
            .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(value).font(.title3.weight(.semibold)).monospacedDigit()
                Text(detail).font(.caption).foregroundStyle(detailColor)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct ProcessList: View {
    let title: String
    let usages: [AppUsage]
    let value: (AppUsage) -> String
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).padding(.bottom, 2)
            if usages.isEmpty {
                ProgressView().frame(maxWidth: .infinity, minHeight: 80)
            }
            ForEach(usages) { usage in
                HStack(spacing: 10) {
                    if let icon = usage.icon {
                        Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                    } else {
                        Image(systemName: "gearshape").frame(width: 22, height: 22).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(usage.name).lineLimit(1)
                        if let caption = caption(for: usage) {
                            Text(caption).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 6)
                    Text(value(usage)).monospacedDigit().foregroundStyle(.secondary)
                    if let pid = usage.quittablePID {
                        if model.stuckPIDs.contains(pid) {
                            Button("Forcer l’arrêt", role: .destructive) { model.pending = .forceQuit(pid: pid, name: usage.name) }
                                .tint(.red)
                                .controlSize(.small)
                        } else {
                            Button("Quitter") { model.pending = .quitApp(pid: pid, name: usage.name) }
                                .controlSize(.small)
                        }
                    }
                }
                .frame(minHeight: 28)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private func caption(for usage: AppUsage) -> String? {
        let count = usage.processCount > 1 ? String(localized: "\(usage.processCount) processus") : nil
        guard usage.icon == nil else { return count }
        let kind = usage.isSystem ? String(localized: "Composant de macOS") : String(localized: "Programme en arrière-plan")
        return [kind, count].compactMap { $0 }.joined(separator: " · ")
    }
}
