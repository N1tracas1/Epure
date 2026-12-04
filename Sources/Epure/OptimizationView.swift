import SwiftUI

/// Page Optimisation : bilan de santé du Mac, en lecture seule. Chaque contrôle a sa règle affichée ;
/// pour agir, on renvoie vers la rubrique d’Épure concernée. L’entretien ne part que de son bouton.
@MainActor
final class OptimizationModel: ObservableObject {
    @Published private(set) var checks: [HealthCheck] = []
    @Published private(set) var isAnalyzing = false
    @Published private(set) var lastAnalysis: Date?
    @Published private(set) var running: MaintenanceAction?
    @Published private(set) var maintenanceResults: [MaintenanceAction: String] = [:]
    @Published private(set) var dsStoreBlocked = Maintenance.dsStoreBlocked()

    func run(_ action: MaintenanceAction) {
        guard running == nil else { return }
        running = action
        Task {
            let done = await Task.detached { Maintenance.apply(action) }.value
            dsStoreBlocked = Maintenance.dsStoreBlocked()
            maintenanceResults[action] = !done ? String(localized: "Annulé ou impossible.")
                : action != .dsStore ? String(localized: "Fait.")
                : dsStoreBlocked ? String(localized: "Fait : plus de .DS_Store sur ces disques après la prochaine ouverture de session.")
                : String(localized: "Réglage d’origine rétabli.")
            running = nil
        }
    }

    func analyze(model: AppModel, monitor: SystemMonitor) {
        guard !isAnalyzing else { return }
        isAnalyzing = true
        Task {
            // Lancées ensemble : la recherche des mises à jour et les pings sont les plus longs.
            let updates = Task.detached { HealthProbe.pendingUpdates() }
            let system = Task.detached { (HealthProbe.smartStatus(), HealthProbe.recentCrashes(), HealthProbe.uptimeDays()) }
            let protections = Task.detached { SecurityChecks.protections() }
            let network = Task.detached { await Self.networkChecks() }
            if model.results[.startup] == nil { await model.scan(.startup)?.value }

            var found: [HealthCheck] = []
            let samples = monitor.history.suffix(30).map(\.cpu)
            found.append(HealthRules.cpu(average: samples.isEmpty ? monitor.cpuUsage * 100 : samples.reduce(0, +) / Double(samples.count)))
            found.append(HealthRules.memory(monitor.pressure))
            if let disk = model.disk { found.append(HealthRules.disk(free: disk.free, total: disk.total)) }
            if let startup = model.results[.startup] {
                found.append(HealthRules.startup(count: startup.count))
                found.append(HealthRules.brokenStartup(startup.filter { HealthProbe.isBroken($0) }.map(\.name)))
            }
            let (smart, crashes, uptime) = await system.value
            found.append(HealthRules.updates(await updates.value))
            found.append(HealthRules.diskHealth(smart))
            found.append(HealthRules.crashes(apps: crashes.apps, panics: crashes.panics))
            found.append(HealthRules.uptime(days: uptime))
            let statuses = await protections.value
            found.append(HealthRules.protections(off: statuses.filter { $0.isKnown && !$0.isOn }.map(\.title), unknown: statuses.filter { !$0.isKnown }.count))
            found.append(contentsOf: await network.value)

            checks = found
            lastAnalysis = Date()
            isAnalyzing = false
        }
    }

    nonisolated private static func networkChecks() async -> [HealthCheck] {
        let route = HealthProbe.defaultRoute()
        async let routerPing = route.gateway.map(HealthProbe.ping)
        async let internetPing = HealthProbe.ping("1.1.1.1")
        async let resolve = HealthProbe.resolveTime("www.apple.com")
        let link = route.interface.map(HealthProbe.linkName)
        var checks = [HealthRules.connection(link: link, gateway: route.gateway, vpn: route.interface.map(HealthProbe.isVPN) ?? false)]
        if let router = await routerPing {
            checks.append(HealthRules.latency(id: "router", title: String(localized: "Temps de réponse du routeur"), ms: router.ms, loss: router.loss))
        }
        let internet = await internetPing
        checks.append(HealthRules.latency(id: "internet", title: String(localized: "Temps de réponse d’Internet"), ms: internet.ms, loss: internet.loss))
        checks.append(HealthRules.dns(ms: await resolve, servers: HealthProbe.dnsServers()))
        checks.append(HealthRules.proxy(HealthProbe.proxyEnabled()))
        return checks
    }
}

extension HealthLevel {
    var color: Color {
        switch self {
        case .ok: Brand.accent
        case .warning: .orange
        case .problem: .red
        case .unknown: .secondary
        }
    }

    var icon: String {
        switch self {
        case .ok: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .problem: "xmark.octagon.fill"
        case .unknown: "questionmark.circle"
        }
    }

    var summary: String {
        switch self {
        case .ok: String(localized: "Tout va bien")
        case .warning: String(localized: "À surveiller")
        case .problem: String(localized: "À corriger")
        case .unknown: String(localized: "Pas encore analysé")
        }
    }
}

struct OptimizationView: View {
    @ObservedObject var optimization: OptimizationModel
    @ObservedObject var model: AppModel
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                overview
                tiles
                maintenance
                if optimization.checks.isEmpty {
                    Text("Lance une analyse : Épure vérifie ton Mac sans rien modifier (une minute environ).")
                        .foregroundStyle(.secondary)
                } else {
                    recommendations
                    ForEach(HealthCategory.allCases, id: \.self) { category in
                        let checks = optimization.checks.filter { $0.category == category }
                        if !checks.isEmpty { categoryCard(category, checks) }
                    }
                }
            }
            .padding(24)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: Page.optimization.icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Brand.accent)
                .frame(width: 46, height: 46)
                .background(Brand.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 6) {
                Text(Page.optimization.title).font(.title2.bold())
                Text(Page.optimization.explanation)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button { optimization.analyze(model: model, monitor: monitor) } label: {
                if optimization.isAnalyzing {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Analyse en cours…") }
                } else {
                    Label("Lancer une analyse", systemImage: "stethoscope")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(optimization.isAnalyzing)
        }
    }

    private var overview: some View {
        let level = HealthRules.overall(optimization.checks)
        let count = HealthRules.recommendations(optimization.checks).count
        return HStack(spacing: 14) {
            Image(systemName: level.icon).font(.system(size: 30)).foregroundStyle(level.color)
            VStack(alignment: .leading, spacing: 3) {
                Text(level.summary).font(.title3.bold())
                Text("L’état général est celui du contrôle le moins bon : vert, orange ou rouge selon la règle écrite sous chaque contrôle. Pas de note inventée.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let date = optimization.lastAnalysis {
                    Text("Analyse du \(date.formatted(date: .abbreviated, time: .shortened)) · \(count) recommandations")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(16)
        .background(level.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    /// Mesures en direct, sans attendre l’analyse ; les autres cases se remplissent avec elle.
    private var tiles: some View {
        let startup = model.results[.startup]?.count
        let security = optimization.checks.first { $0.id == "protections" }
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            tile("Processeur", String(localized: "\(Int((monitor.cpuUsage * 100).rounded())) %"), "cpu")
            tile("Mémoire", "\(formatMemory(monitor.memoryUsed)) / \(formatMemory(monitor.memoryTotal))", "memorychip", color: monitor.pressure.color)
            tile("Disque libre", model.disk.map { formatBytes($0.free) } ?? "—", "internaldrive")
            tile("Au démarrage", startup.map { "\($0)" } ?? "—", "power")
            tile("Sécurité", security.map { $0.level == .ok ? String(localized: "Protégé") : $0.value } ?? "—", "checkmark.shield", color: security?.level.color ?? .secondary)
            tile("Recommandations", optimization.lastAnalysis == nil ? "—" : "\(HealthRules.recommendations(optimization.checks).count)", "list.bullet.clipboard")
        }
    }

    private func tile(_ title: LocalizedStringKey, _ value: String, _ icon: String, color: Color = .secondary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).foregroundStyle(color == .secondary ? .primary : color).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private var maintenance: some View {
        card {
            Label("Entretien", systemImage: "wrench.and.screwdriver").font(.headline)
            ForEach(MaintenanceAction.allCases) { action in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: action.icon).foregroundStyle(.secondary).frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.title).fontWeight(.medium)
                        Text(action.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if let result = optimization.maintenanceResults[action] { Text(result).font(.caption).foregroundStyle(Brand.accent) }
                    }
                    Spacer(minLength: 8)
                    if optimization.running == action { ProgressView().controlSize(.small) }
                    Button(action == .dsStore && optimization.dsStoreBlocked ? "Rétablir" : "Appliquer") { optimization.run(action) }
                        .disabled(optimization.running != nil)
                }
            }
        }
    }

    private var recommendations: some View {
        let list = HealthRules.recommendations(optimization.checks)
        return card {
            Text("Recommandations").font(.headline)
            if list.isEmpty {
                Text("Rien à corriger pour l’instant.").foregroundStyle(.secondary)
            }
            ForEach(list) { check in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: check.level.icon).foregroundStyle(check.level.color)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(check.title) : \(check.value)").fontWeight(.medium)
                        if let advice = check.advice { Text(advice).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                    Spacer(minLength: 8)
                    if let page = check.page { Button("Ouvrir \(page.title)") { model.page = page } }
                }
            }
        }
    }

    private func categoryCard(_ category: HealthCategory, _ checks: [HealthCheck]) -> some View {
        card {
            Label(category.title, systemImage: category.icon).font(.headline)
            ForEach(checks) { check in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: check.level.icon).foregroundStyle(check.level.color).frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .top) {
                            Text(check.title).fontWeight(.medium)
                            Spacer(minLength: 8)
                            Text(check.value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                        }
                        Text(check.rule).font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}
