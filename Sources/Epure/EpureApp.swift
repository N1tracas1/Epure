import AppKit
import SwiftUI

/// Fermer la fenêtre quitte l’app, sauf si Épure est gardé dans la barre des menus (page Automatique).
/// Les mesures de la fenêtre (processeur, carte du disque…) s’arrêtent avec elle dans les deux cas.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: AutomationModel.menuBarKey)
    }
}

@main
struct EpureApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// Au niveau de l’app, pas de la fenêtre : les nettoyages programmés continuent fenêtre fermée.
    @StateObject private var model: AppModel
    @StateObject private var automation: AutomationModel

    init() {
        let model = AppModel()
        _model = StateObject(wrappedValue: model)
        _automation = StateObject(wrappedValue: AutomationModel(model: model))
    }

    var body: some Scene {
        Window("Épure", id: "main") {
            ContentView(model: model, automation: automation)
                .frame(minWidth: 900, minHeight: 600)
                .environment(\.locale, appLocale)
        }
        .windowToolbarStyle(.unified)

        // SwiftUI renvoie la valeur à chaque mise à jour ; la réécrire à l’identique relance la mise à jour, en boucle jusqu’au plantage.
        MenuBarExtra("Épure", systemImage: "sparkles", isInserted: Binding(
            get: { automation.menuBarIcon },
            set: { if automation.menuBarIcon != $0 { automation.menuBarIcon = $0 } })) {
            MenuBarMenu(model: model)
                .environment(\.locale, appLocale)
        }

        Settings {
            LanguageSettings()
        }
    }
}

/// Langue de l’interface. Sans choix explicite, macOS prend la première langue préférée
/// de l’utilisateur que l’app sait parler, sinon le français (CFBundleDevelopmentRegion).
/// Un choix explicite est mémorisé dans les préférences de l’app (clé AppleLanguages).
enum LanguagePreference {
    private static let key = "AppleLanguages"

    /// Langues disponibles = dossiers .lproj présents dans l’app : en ajouter un suffit.
    /// macOS cite chaque langue deux fois (Info.plist + dossier .lproj) : on dédoublonne.
    static var available: [String] { Set(Bundle.main.localizations).subtracting(["Base"]).sorted() }

    /// Choix mémorisé, ou "" pour « automatique ».
    static var stored: String {
        let domain = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
        guard let first = (domain[key] as? [String])?.first else { return "" }
        return available.first { first.hasPrefix($0) } ?? ""
    }

    /// Nom de chaque langue écrit dans cette langue (« English », « Français »), comme le fait macOS.
    static func name(of code: String) -> String {
        let locale = Locale(identifier: code)
        return locale.localizedString(forLanguageCode: code)?.capitalized(with: locale) ?? code
    }

    static func save(_ code: String) {
        if code.isEmpty { UserDefaults.standard.removeObject(forKey: key) }
        else { UserDefaults.standard.set([code], forKey: key) }
    }

    static func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

struct LanguageSettings: View {
    @State private var choice = LanguagePreference.stored
    @State private var askRelaunch = false

    var body: some View {
        Form {
            Picker("Langue de l’interface", selection: $choice) {
                Text("Automatique (langue de macOS)").tag("")
                ForEach(LanguagePreference.available, id: \.self) { code in
                    Text(LanguagePreference.name(of: code)).tag(code)
                }
            }
            .onChange(of: choice) {
                LanguagePreference.save(choice)
                askRelaunch = true
            }
            Text("La nouvelle langue s’applique au prochain lancement d’Épure.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 440)
        .alert("Relancer Épure maintenant ?", isPresented: $askRelaunch) {
            Button("Relancer") { LanguagePreference.relaunch() }
            Button("Plus tard", role: .cancel) { }
        } message: {
            Text("La nouvelle langue sera utilisée dès que l’app aura redémarré.")
        }
    }
}

enum Brand {
    static let accent = Color(red: 0.16, green: 0.66, blue: 0.38)
}

/// Niveau de risque affiché en haut de chaque module.
enum Safety {
    case safe, check, careful, permanent

    var text: String {
        switch self {
        case .safe: String(localized: "Sans risque")
        case .check: String(localized: "À vérifier avant de supprimer")
        case .careful: String(localized: "À manier avec prudence")
        case .permanent: String(localized: "Suppression définitive")
        }
    }

    var icon: String {
        switch self {
        case .safe: "checkmark.shield.fill"
        case .check: "eye.fill"
        case .careful: "exclamationmark.triangle.fill"
        case .permanent: "xmark.octagon.fill"
        }
    }

    var color: Color {
        switch self {
        case .safe: Brand.accent
        case .check, .careful: .orange
        case .permanent: .red
        }
    }
}

enum Page: String, CaseIterable, Identifiable, Codable, Sendable {
    case optimization, home, diskMap, performance, security, automation, junk, largeFiles, duplicates, downloads, developer, hidden, mail, photos, apps, orphans, startup, trash

    /// Rubriques remplies par « Analyser mon Mac » sur l’accueil.
    static let homeScan: [Page] = [.junk, .largeFiles, .downloads, .developer, .orphans, .trash]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .optimization: String(localized: "Optimisation")
        case .home: String(localized: "Accueil")
        case .diskMap: String(localized: "Carte du disque")
        case .performance: String(localized: "Performances")
        case .security: String(localized: "Sécurité")
        case .automation: String(localized: "Automatique")
        case .junk: String(localized: "Fichiers inutiles")
        case .largeFiles: String(localized: "Gros fichiers")
        case .duplicates: String(localized: "Doublons")
        case .downloads: String(localized: "Téléchargements")
        case .developer: String(localized: "Développement")
        case .hidden: String(localized: "Fichiers cachés")
        case .mail: String(localized: "Boîte mail")
        case .photos: String(localized: "Photos semblables")
        case .apps: String(localized: "Applications")
        case .orphans: String(localized: "Restes d’apps")
        case .startup: String(localized: "Démarrage")
        case .trash: String(localized: "Corbeille")
        }
    }

    var icon: String {
        switch self {
        case .optimization: "stethoscope"
        case .home: "house"
        case .diskMap: "square.grid.3x3.topleft.filled"
        case .performance: "gauge.with.dots.needle.67percent"
        case .security: "checkmark.shield"
        case .automation: "clock.arrow.circlepath"
        case .junk: "sparkles"
        case .largeFiles: "archivebox"
        case .duplicates: "doc.on.doc"
        case .downloads: "arrow.down.circle"
        case .developer: "hammer"
        case .hidden: "eye.slash"
        case .mail: "envelope"
        case .photos: "photo.on.rectangle.angled"
        case .apps: "square.grid.2x2"
        case .orphans: "puzzlepiece.extension"
        case .startup: "power"
        case .trash: "trash"
        }
    }

    var explanation: String {
        switch self {
        case .optimization: String(localized: "Bilan de santé de ton Mac : performances, stockage, démarrage, système, sécurité et réseau. L’analyse ne modifie rien ; chaque recommandation t’envoie là où agir.")
        case .home: String(localized: "Vue d’ensemble de ton Mac.")
        case .diskMap: String(localized: "Ce qui prend de la place dans ton dossier personnel, dossier par dossier. Clique sur un bloc pour l’ouvrir. Rien n’est supprimé ici : affiche l’élément dans le Finder pour décider.")
        case .security: String(localized: "Vérifie les protections de macOS, les programmes qui se lancent tout seuls et tes fichiers, avec un antivirus.")
        case .automation: String(localized: "Épure surveille ton disque et prépare des nettoyages à intervalle régulier. Il te prévient : rien n’est supprimé sans ton accord.")
        case .performance: String(localized: "Utilisation du processeur et de la mémoire vive, en direct. Tu vois quelles apps ralentissent ton Mac et tu peux les quitter.")
        case .junk: String(localized: "Fichiers temporaires que les apps recréent toutes seules quand elles en ont besoin, et vieux journaux d’activité. Les supprimer est sans risque : ceux d’Apple ne sont pas cochés par prudence.")
        case .largeFiles: String(localized: "Les fichiers les plus lourds de tes dossiers Téléchargements, Documents et Bureau. Vérifie chacun avant de le jeter.")
        case .duplicates: String(localized: "Fichiers présents en plusieurs exemplaires identiques. Seules les copies sont listées : le fichier le plus ancien est toujours gardé.")
        case .downloads: String(localized: "Installeurs d’apps déjà installées, archives déjà décompressées et fichiers téléchargés que tu n’as pas rouverts depuis plus de 3 mois.")
        case .developer: String(localized: "Fichiers de travail de Xcode, des simulateurs et des gestionnaires de paquets (npm, Gradle, Cargo, Docker…), recréés automatiquement. Les archives Xcode et les dossiers des projets inactifs (node_modules, target, .venv…) ne sont pas cochés : vérifie avant de les jeter.")
        case .hidden: String(localized: "Fichiers invisibles dans le Finder que macOS recrée ou qu’un Mac a laissés par erreur (.DS_Store, fichiers « ._ » sur les clés USB), vieilles copies de sauvegarde et dossiers d’outils désinstallés. Seuls les premiers sont cochés ; tes réglages (.ssh, .config…) ne sont jamais proposés.")
        case .mail: String(localized: "Repère ce qui encombre ta boîte de réception (newsletters, vieux messages, pièces jointes lourdes…) dans tous les comptes de l’app Mail. Rien ne bouge sans ton accord.")
        case .photos: String(localized: "Ce qui encombre l’app Photos : photos presque identiques prises à la suite, vieilles captures d’écran et vidéos lourdes. Épure propose de garder la meilleure photo de chaque groupe ; tu vois tout avant de valider.")
        case .apps: String(localized: "Désinstalle une app avec tout ce qu’elle a laissé : réglages, caches, services en arrière-plan. Glisse une app ici pour la désinstaller, même hors du dossier Applications. Les apps d’Apple ne sont pas proposées.")
        case .orphans: String(localized: "Réglages et données laissés dans ta bibliothèque par des apps qui ne sont plus sur ton Mac. Rien n’est coché : vérifie chaque app, surtout si tu la ranges sur un disque externe.")
        case .startup: String(localized: "Apps et petits programmes lancés à l’ouverture de session. Retirer ceux que tu n’utilises plus peut accélérer le démarrage.")
        case .trash: String(localized: "Ce que tu as déjà jeté. Vider la corbeille libère l’espace pour de bon.")
        }
    }

    /// Rubrique qui analyse le disque (les autres ont leur propre écran).
    var scansDisk: Bool { ![.optimization, .home, .diskMap, .performance, .security, .automation, .mail, .photos].contains(self) }

    var safety: Safety {
        switch self {
        case .optimization, .home, .diskMap, .performance, .security, .automation, .junk: .safe
        case .largeFiles, .duplicates, .downloads, .developer, .hidden, .mail, .photos, .apps, .orphans: .check
        case .startup: .careful
        case .trash: .permanent
        }
    }

    var emptyMessage: String {
        switch self {
        case .optimization, .home, .diskMap, .performance, .security, .automation, .mail, .photos: ""
        case .junk: String(localized: "Aucun fichier inutile trouvé.")
        case .largeFiles: String(localized: "Aucun fichier ne dépasse la taille choisie.")
        case .duplicates: String(localized: "Aucun doublon trouvé.")
        case .downloads: String(localized: "Ton dossier Téléchargements est déjà bien rangé.")
        case .developer: String(localized: "Aucun fichier de développement à nettoyer.")
        case .hidden: String(localized: "Aucun fichier caché inutile trouvé.")
        case .apps: String(localized: "Aucune application tierce trouvée.")
        case .orphans: String(localized: "Aucun reste d’app supprimée.")
        case .startup: String(localized: "Aucun programme ne se lance à l’ouverture de session.")
        case .trash: String(localized: "La corbeille est vide.")
        }
    }
}

enum SortOrder: String, CaseIterable, Identifiable {
    case size, name, date

    var id: String { rawValue }

    var title: String {
        switch self {
        case .size: String(localized: "Taille")
        case .name: String(localized: "Nom")
        case .date: String(localized: "Ancienneté")
        }
    }
}

/// Langue réellement affichée par l’app + région de l’utilisateur : les dates suivent l’interface,
/// les formats (ordre jour/mois, séparateurs) suivent les réglages régionaux de macOS.
let appLocale: Locale = {
    let language = Bundle.main.preferredLocalizations.first ?? "fr"
    return Locale(identifier: Locale.current.region.map { "\(language)_\($0.identifier)" } ?? language)
}()

extension Date {
    func formatted(date: Date.FormatStyle.DateStyle, time: Date.FormatStyle.TimeStyle) -> String {
        formatted(Date.FormatStyle(date: date, time: time).locale(appLocale))
    }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var automation: AutomationModel
    @Environment(\.openWindow) private var openWindow
    @StateObject private var monitor = SystemMonitor()
    @StateObject private var clamAV = ClamAVManager()
    @StateObject private var mailCleaner = MailCleaner()
    @StateObject private var photoCleaner = PhotoCleaner()
    @StateObject private var diskMap = DiskMapModel()
    @StateObject private var folderAccess = FolderAccessManager()
    @StateObject private var optimization = OptimizationModel()
    @AppStorage(AutomationSetup.doneKey) private var automationSetupDone = false

    var body: some View {
        NavigationSplitView {
            Sidebar(model: model)
                .navigationSplitViewColumnWidth(min: 210, ideal: 230)
        } detail: {
            Group {
                switch model.page {
                case .optimization: OptimizationView(optimization: optimization, model: model, monitor: monitor)
                case .home: HomeView(model: model, monitor: monitor)
                case .performance: PerformanceView(monitor: monitor, model: model)
                case .security: SecurityView(clamAV: clamAV, model: model)
                case .mail: MailView(cleaner: mailCleaner)
                case .photos: PhotosView(cleaner: photoCleaner)
                case .diskMap: DiskMapView(model: diskMap, disk: model.disk)
                case .automation: AutomationView(automation: automation)
                default: ModuleView(model: model, page: model.page)
                }
            }
            .navigationTitle(model.page.title)
            .overlay(alignment: .top) { NoticeBanner(model: model) }
        }
        .tint(Brand.accent)
        .onAppear { automation.openMainWindow = { openWindow(id: "main") } }
        // Premier lancement : l’accès aux dossiers, puis le questionnaire de l’automatique, dans la même feuille.
        .sheet(isPresented: Binding(
            get: { folderAccess.isPresented || !automationSetupDone },
            set: { if !$0 { folderAccess.isPresented = false; automationSetupDone = true } })) {
            Group {
                if folderAccess.isPresented {
                    FolderAccessOnboarding(manager: folderAccess)
                } else {
                    AutomationSetup(automation: automation) { automationSetupDone = true }
                }
            }
            .frame(width: 520)
        }
        .alert(
            model.pending?.title ?? "",
            isPresented: Binding(get: { model.pending != nil }, set: { if !$0 { model.pending = nil } }),
            presenting: model.pending
        ) { pending in
            Button(pending.confirmTitle, role: .destructive) { model.confirm(pending) }
            Button("Annuler", role: .cancel) { }
        } message: { pending in
            Text(model.message(for: pending))
        }
    }
}

private struct Sidebar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        List(selection: Binding(get: { model.page }, set: { if let page = $0 { model.page = page } })) {
            Section("Mon Mac") {
                row(.optimization)
                row(.home)
                row(.diskMap)
                row(.performance)
                row(.security)
                row(.automation)
            }
            Section("Faire de la place") {
                row(.junk)
                row(.largeFiles)
                row(.duplicates)
                row(.photos)
                row(.downloads)
                row(.developer)
                row(.hidden)
                row(.mail)
            }
            Section("Applications") {
                row(.apps)
                row(.orphans)
                row(.startup)
            }
            Section {
                row(.trash)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let disk = model.disk {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: disk.usedFraction)
                        .tint(disk.usedFraction > 0.9 ? .red : Brand.accent)
                    Text("\(formatBytes(disk.free)) libres sur \(formatBytes(disk.total))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    SettingsLink {
                        Label("Langue", systemImage: "globe")
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Choisir la langue d’Épure")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Sans fond, la liste qui défile dessous reste visible à travers.
                .background(.bar)
                .overlay(alignment: .top) { Divider() }
            }
        }
    }

    private func row(_ page: Page) -> some View {
        Label(page.title, systemImage: page.icon)
            .badge(model.badge(for: page))
            .tag(page)
    }
}

private struct NoticeBanner: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let notice = model.notice {
            HStack(spacing: 10) {
                Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(notice.isError ? .orange : Brand.accent)
                Text(notice.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let action = notice.action {
                    Button(action.title) { model.perform(action) }
                }
                Button { model.notice = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Fermer")
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
