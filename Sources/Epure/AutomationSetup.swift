import SwiftUI

/// Questionnaire du premier lancement : trois questions, rien n’est appliqué avant « Terminer ».
/// Tout se change ensuite dans la page Automatique.
struct AutomationSetup: View {
    static let doneKey = "fr.epure.automation-setup-done"
    private static let steps = 3

    @ObservedObject var automation: AutomationModel
    let done: () -> Void

    @State private var step = 0
    @State private var background: Bool
    @State private var diskAlert: Bool
    @State private var gigabytes: Int
    @State private var frequency: Frequency?

    init(automation: AutomationModel, done: @escaping () -> Void) {
        self.automation = automation
        self.done = done
        // Réponses proposées : le réglage actuel s’il existe, sinon le conseil (Épure veille en fond).
        let configured = automation.menuBarIcon || automation.diskAlert || !automation.schedules.isEmpty
        _background = State(initialValue: configured ? automation.menuBarIcon : true)
        _diskAlert = State(initialValue: configured ? automation.diskAlert : true)
        _gigabytes = State(initialValue: automation.diskAlertGigabytes)
        let home = automation.schedules.first { $0.page == .home }?.frequency
        _frequency = State(initialValue: configured ? home : .monthly)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Question \(step + 1) sur \(Self.steps)").font(.caption).foregroundStyle(.secondary)
            switch step {
            case 0:
                question("Épure peut-il veiller en fond ?", "Il reste dans la barre des menus et s’ouvre avec ta session, pour surveiller le disque et préparer tes nettoyages.")
                option(Text("Oui, en fond"), "Icône dans la barre des menus, ouverture à la connexion.", value: true, selection: $background)
                option(Text("Seulement quand je l’ouvre"), nil, value: false, selection: $background)
            case 1:
                question("Te prévenir quand le disque se remplit ?", "Une notification par jour au plus, seulement quand l’espace libre passe sous le seuil.")
                option(Text("Oui"), nil, value: true, selection: $diskAlert)
                if diskAlert {
                    DiskThresholdPicker(gigabytes: $gigabytes).padding(.leading, 34)
                }
                option(Text("Non"), nil, value: false, selection: $diskAlert)
            default:
                question("Préparer une analyse complète régulièrement ?", "Épure analyse ton Mac et te dit ce qu’il peut libérer. Rien n’est supprimé : tu vérifies, puis tu confirmes. Tes photos n’y sont jamais incluses.")
                option(Text(Frequency.weekly.title), nil, value: Frequency.weekly, selection: $frequency)
                option(Text(Frequency.monthly.title), nil, value: Frequency.monthly, selection: $frequency)
                option(Text("Non, je lance l’analyse moi-même"), nil, value: nil, selection: $frequency)
            }

            Text("Tu pourras tout changer dans Automatique.").font(.caption).foregroundStyle(.secondary)

            HStack {
                Button("Passer") { done() }
                Spacer()
                if step > 0 { Button("Retour") { step -= 1 } }
                if step < Self.steps - 1 {
                    Button("Suivant") { step += 1 }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Terminer") { apply(); done() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
        }
        .padding(28)
        .tint(Brand.accent)
    }

    private func apply() {
        automation.menuBarIcon = background
        if background != automation.launchAtLogin { automation.setLaunchAtLogin(background) }
        automation.diskAlert = diskAlert
        if gigabytes != automation.diskAlertGigabytes { automation.diskAlertGigabytes = gigabytes }
        if let frequency {
            automation.add(.home, frequency)
        } else if let schedule = automation.schedules.first(where: { $0.page == .home }) {
            automation.remove(schedule)
        }
    }

    private func question(_ title: LocalizedStringKey, _ caption: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.title2.bold())
            Text(caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func option<Value: Hashable>(_ title: Text, _ caption: LocalizedStringKey?, value: Value, selection: Binding<Value>) -> some View {
        let chosen = selection.wrappedValue == value
        return Button { selection.wrappedValue = value } label: {
            HStack(spacing: 12) {
                Image(systemName: chosen ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(chosen ? Brand.accent : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    title.fontWeight(.medium)
                    if let caption { Text(caption).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .background(chosen ? Brand.accent.opacity(0.1) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
