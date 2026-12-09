import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

enum Frequency: String, Codable, CaseIterable, Identifiable {
    case daily, weekly, monthly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .daily: String(localized: "Chaque jour")
        case .weekly: String(localized: "Chaque semaine")
        case .monthly: String(localized: "Chaque mois")
        }
    }
}

/// Nettoyage programmé : à chaque échéance, Épure analyse la rubrique et prévient. Il ne supprime jamais rien seul.
struct CleanupSchedule: Codable, Equatable {
    var page: Page
    var frequency: Frequency
    var lastRun: Date

    var nextRun: Date {
        let calendar = Calendar.current
        return switch frequency {
        case .daily: calendar.date(byAdding: .day, value: 1, to: lastRun)!
        case .weekly: calendar.date(byAdding: .day, value: 7, to: lastRun)!
        case .monthly: calendar.date(byAdding: .month, value: 1, to: lastRun)!
        }
    }
}

/// Règles de l’arrière-plan, sans effet de bord (testées par scripts/test-automation.swift).
enum Automation {
    static let diskAlertPresets = [5, 10, 20, 50]
    /// Rubriques qu’on peut préparer sans rien demander : l’analyse complète et ce qui se nettoie régulièrement.
    static let schedulable: [Page] = [.home, .junk, .downloads, .developer, .largeFiles, .duplicates, .trash]

    /// Seuil en octets, en gigaoctets décimaux comme `formatBytes` : « 10 Go » vaut bien 10 Go à l’écran.
    static func bytes(gigabytes: Int) -> Int64 { Int64(gigabytes) * 1_000_000_000 }

    static func diskLow(_ disk: DiskSpace, gigabytes: Int) -> Bool {
        disk.total > 0 && disk.free < bytes(gigabytes: gigabytes)
    }

    /// Une alerte par jour au plus : la répéter toutes les minutes la rendrait insupportable.
    static func alertDue(last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= 24 * 3600
    }

    /// Le premier nettoyage arrivé à échéance.
    static func dueIndex(_ schedules: [CleanupSchedule], now: Date) -> Int? {
        schedules.firstIndex { $0.nextRun <= now }
    }

    /// Une rubrique, un rythme : l’ajouter à nouveau change son rythme. La première préparation a lieu à la prochaine échéance.
    static func adding(_ page: Page, _ frequency: Frequency, to schedules: [CleanupSchedule], now: Date) -> [CleanupSchedule] {
        schedules.filter { $0.page != page } + [CleanupSchedule(page: page, frequency: frequency, lastRun: now)]
    }

    static func title(_ page: Page) -> String {
        page == .home ? String(localized: "Analyse complète") : page.title
    }
}

/// Page Automatique et ce qui tourne en arrière-plan : icône dans la barre des menus, alerte disque presque plein,
/// nettoyages programmés. Épure prépare (analyse) puis prévient ; la suppression reste toujours un clic de l’utilisateur.
@MainActor
final class AutomationModel: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let menuBarKey = "fr.epure.menu-bar"
    private static let diskAlertKey = "fr.epure.disk-alert"
    private static let diskAlertGigabytesKey = "fr.epure.disk-alert-gb"
    private static let lastDiskAlertKey = "fr.epure.last-disk-alert"
    private static let schedulesKey = "fr.epure.schedules"

    private let model: AppModel
    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var ticking = false
    /// Fourni par la fenêtre ou l’icône de la barre des menus : rouvre la fenêtre d’Épure.
    var openMainWindow: (() -> Void)?

    @Published var menuBarIcon: Bool { didSet { defaults.set(menuBarIcon, forKey: Self.menuBarKey) } }
    @Published private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var diskAlert: Bool {
        didSet {
            defaults.set(diskAlert, forKey: Self.diskAlertKey)
            if diskAlert { requestNotifications() }
        }
    }
    @Published var diskAlertGigabytes: Int {
        didSet {
            defaults.set(diskAlertGigabytes, forKey: Self.diskAlertGigabytesKey)
            lastDiskAlert = nil // nouveau seuil : on peut prévenir tout de suite
        }
    }
    private var lastDiskAlert: Date? {
        get { defaults.object(forKey: Self.lastDiskAlertKey) as? Date }
        set { defaults.set(newValue, forKey: Self.lastDiskAlertKey) }
    }
    @Published private(set) var schedules: [CleanupSchedule] {
        didSet { defaults.set(try? JSONEncoder().encode(schedules), forKey: Self.schedulesKey) }
    }

    init(model: AppModel) {
        self.model = model
        menuBarIcon = defaults.bool(forKey: Self.menuBarKey)
        diskAlert = defaults.bool(forKey: Self.diskAlertKey)
        let gigabytes = defaults.integer(forKey: Self.diskAlertGigabytesKey)
        diskAlertGigabytes = Automation.diskAlertPresets.contains(gigabytes) ? gigabytes : 10
        schedules = defaults.data(forKey: Self.schedulesKey).flatMap { try? JSONDecoder().decode([CleanupSchedule].self, from: $0) } ?? []
        super.init()
        UNUserNotificationCenter.current().delegate = self
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.tick(Date()) }
        }
    }

    // MARK: Ouverture de session

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            model.notice = .init(text: String(localized: "macOS a refusé le changement : \(error.localizedDescription)"), isError: true, action: .openLoginItemsSettings)
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        if enabled, SMAppService.mainApp.status == .requiresApproval {
            model.notice = .init(text: String(localized: "Autorise Épure dans Réglages Système → Général → Ouverture pour qu’il s’ouvre à la connexion."), isError: true, action: .openLoginItemsSettings)
        }
    }

    // MARK: Nettoyages programmés

    func add(_ page: Page, _ frequency: Frequency) {
        schedules = Automation.adding(page, frequency, to: schedules, now: Date())
        requestNotifications()
    }

    func remove(_ schedule: CleanupSchedule) {
        schedules.removeAll { $0 == schedule }
    }

    // MARK: Échéances

    /// Toutes les minutes, que la fenêtre soit ouverte ou fermée (icône dans la barre des menus).
    func tick(_ now: Date) async {
        guard !ticking else { return }
        ticking = true
        defer { ticking = false }
        if diskAlert, Automation.alertDue(last: lastDiskAlert, now: now), let disk = DiskScanner.diskSpace(), Automation.diskLow(disk, gigabytes: diskAlertGigabytes) {
            lastDiskAlert = now
            notify(String(localized: "Disque presque plein"), String(localized: "Il ne reste que \(formatBytes(disk.free)) de libre sur ton disque."), page: .home)
        }
        // Pas pendant que l’utilisateur travaille dans Épure : l’analyse remplacerait ce qu’il a sous les yeux.
        guard !model.isBusy, !NSApp.isActive, let index = Automation.dueIndex(schedules, now: now) else { return }
        schedules[index].lastRun = now
        let page = schedules[index].page
        await model.scan(page)?.value
        if let (title, text) = prepared(page) { notify(title, text, page: page) }
    }

    /// Message une fois l’analyse faite ; rien si une rubrique n’a rien trouvé.
    private func prepared(_ page: Page) -> (String, String)? {
        let nothingDeleted = String(localized: "Rien n’a été supprimé : vérifie, puis confirme.")
        if page == .home {
            let size = Page.homeScan.reduce(Int64(0)) { $0 + model.selectedSize($1) }
            let found = size > 0 ? String(localized: "\(formatBytes(size)) peuvent être libérés.") : String(localized: "Rien à nettoyer pour l’instant.")
            return (String(localized: "Analyse automatique terminée"), found + " " + nothingDeleted)
        }
        let count = model.results[page]?.count ?? 0
        guard count > 0 else { return nil }
        return (String(localized: "Nettoyage prêt : \(page.title)"), String(localized: "\(count) élément(s), \(formatBytes(model.totalSize(page))).") + " " + nothingDeleted)
    }

    /// Épure au premier plan : le bandeau habituel. Sinon, une notification de macOS.
    private func notify(_ title: String, _ text: String, page: Page) {
        if NSApp.isActive {
            model.notice = .init(text: "\(title) : \(text)", action: .show(page))
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        content.userInfo = ["page": page.rawValue]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private func requestNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard !granted else { return }
            Task { @MainActor in
                self.model.notice = .init(text: String(localized: "Les notifications d’Épure sont coupées : active-les dans Réglages Système → Notifications pour être prévenu."), isError: true)
            }
        }
    }

    /// Clic sur une notification : Épure revient au premier plan, sur la rubrique concernée.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let raw = response.notification.request.content.userInfo["page"] as? String
        await MainActor.run {
            if let page = raw.flatMap(Page.init(rawValue:)) { model.page = page }
            openMainWindow?()
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

struct AutomationView: View {
    @ObservedObject var automation: AutomationModel
    @State private var newPage: Page = .junk
    @State private var newFrequency: Frequency = .weekly

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: Page.automation.icon)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Brand.accent)
                        .frame(width: 46, height: 46)
                        .background(Brand.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Page.automation.title).font(.title2.bold())
                        Text(Page.automation.explanation)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                card {
                    row("Garder Épure dans la barre des menus", "Fermer la fenêtre le laisse actif : il continue de surveiller le disque et de préparer tes nettoyages. « Quitter Épure » dans son menu l’arrête.") {
                        Toggle("", isOn: $automation.menuBarIcon).labelsHidden().toggleStyle(.switch)
                    }
                    Divider()
                    row("Ouvrir Épure à l’ouverture de session", "Utile avec l’icône de la barre des menus : les alertes et nettoyages programmés fonctionnent dès la connexion.") {
                        Toggle("", isOn: Binding(get: { automation.launchAtLogin }, set: { automation.setLaunchAtLogin($0) }))
                            .labelsHidden().toggleStyle(.switch)
                    }
                }

                card {
                    row("Prévenir quand le disque est presque plein", "Une fois par jour au plus.") {
                        DiskThresholdPicker(gigabytes: $automation.diskAlertGigabytes)
                        .disabled(!automation.diskAlert)
                        Toggle("", isOn: $automation.diskAlert).labelsHidden().toggleStyle(.switch)
                    }
                }

                card {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Nettoyages programmés").font(.headline)
                        Text("À chaque échéance, Épure analyse la rubrique et te prévient. Rien n’est supprimé : tu vérifies, puis tu confirmes. L’analyse attend qu’Épure ne soit pas au premier plan.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if automation.schedules.isEmpty {
                        Text("Aucun nettoyage programmé.").foregroundStyle(.secondary)
                    }
                    ForEach(automation.schedules, id: \.page) { schedule in
                        HStack(spacing: 12) {
                            Image(systemName: "calendar.badge.clock").font(.title3).foregroundStyle(Brand.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Automation.title(schedule.page)).fontWeight(.medium)
                                Text("\(schedule.frequency.title) · prochaine préparation le \(schedule.nextRun.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button { automation.remove(schedule) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                                .help("Retirer")
                        }
                    }
                    HStack(spacing: 8) {
                        Picker("", selection: $newPage) {
                            ForEach(Automation.schedulable, id: \.self) { Text(Automation.title($0)).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        Picker("", selection: $newFrequency) {
                            ForEach(Frequency.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        Button { automation.add(newPage, newFrequency) } label: { Label("Ajouter", systemImage: "plus") }
                    }
                }
            }
            .padding(24)
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private func row<Controls: View>(_ title: LocalizedStringKey, _ caption: LocalizedStringKey, @ViewBuilder controls: () -> Controls) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(caption).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            controls()
        }
    }
}

/// Seuil de l’alerte disque, dans la page Automatique et le questionnaire du premier lancement.
struct DiskThresholdPicker: View {
    @Binding var gigabytes: Int

    var body: some View {
        Picker("Seuil", selection: $gigabytes) {
            ForEach(Automation.diskAlertPresets, id: \.self) { gigabytes in
                Text("Moins de \(formatBytes(Automation.bytes(gigabytes: gigabytes))) libres").tag(gigabytes)
            }
        }
        .labelsHidden()
        .fixedSize()
    }
}

/// Icône de la barre des menus : rouvrir la fenêtre, lancer une analyse, quitter.
struct MenuBarMenu: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Ouvrir Épure") { show() }
        Button("Analyser mon Mac") {
            model.page = .home
            show()
            model.scan(.home)
        }
        .disabled(model.isScanning)
        Divider()
        Button("Quitter Épure") { NSApp.terminate(nil) }
    }

    private func show() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
