import SwiftUI

struct MailView: View {
    @ObservedObject var cleaner: MailCleaner

    @State private var category: MailCategory = .newsletters
    @State private var search = ""
    @State private var sort: SortOrder = .date
    @State private var selection: Set<Int> = []

    /// Liste filtrée et triée, recalculée seulement quand ses ingrédients changent (pas à chaque clic).
    @State private var visible: [MailMessage] = []

    private func refreshVisible() {
        let found = (cleaner.categories[category] ?? []).filter {
            search.isEmpty || $0.subject.localizedCaseInsensitiveContains(search) || $0.sender.localizedCaseInsensitiveContains(search)
        }
        visible = switch sort {
        case .date: found.sorted { $0.date < $1.date }
        case .size: found.sorted { $0.size > $1.size }
        case .name: found.sorted { $0.sender.localizedStandardCompare($1.sender) == .orderedAscending }
        }
    }

    private var selected: [MailMessage] { visible.filter { selection.contains($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .safeAreaInset(edge: .bottom) { if cleaner.phase == .ready, !visible.isEmpty { actionBar } }
        .onChange(of: category) {
            selection = []
            refreshVisible()
        }
        .onChange(of: search) { refreshVisible() }
        .onChange(of: sort) { refreshVisible() }
        .onChange(of: cleaner.categories) { refreshVisible() }
        .onAppear { refreshVisible() }
        .alert(
            cleaner.pending?.action.title ?? "",
            isPresented: Binding(get: { cleaner.pending != nil }, set: { if !$0 { cleaner.pending = nil } }),
            presenting: cleaner.pending
        ) { pending in
            Button(pending.action.title, role: pending.action == .trash ? .destructive : nil) {
                cleaner.confirm(pending)
                selection = []
            }
            Button("Annuler", role: .cancel) { }
        } message: { pending in
            Text(cleaner.confirmationText(for: pending))
        }
    }

    // MARK: - En-tête

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: Page.mail.icon)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Page.mail.safety.color)
                    .frame(width: 46, height: 46)
                    .background(Page.mail.safety.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Text(Page.mail.title).font(.title2.bold())
                        Label(Page.mail.safety.text, systemImage: Page.mail.safety.icon)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Page.mail.safety.color)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Page.mail.safety.color.opacity(0.12), in: Capsule())
                    }
                    // Pas de fixedSize : au-dessus d’une List, il fait déborder la fenêtre.
                    Text(Page.mail.explanation).foregroundStyle(.secondary).lineLimit(3)
                }
                Spacer(minLength: 0)
                if cleaner.phase == .ready {
                    Button { cleaner.analyze() } label: { Label("Analyser à nouveau", systemImage: "arrow.clockwise") }
                }
            }
            if let outcome = cleaner.outcome {
                Label(outcome.text, systemImage: outcome.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(outcome.isError ? .orange : Brand.accent)
                    .lineLimit(3)
            }
            if cleaner.phase == .ready { categoryPicker }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }

    private var categoryPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(MailCategory.allCases) { item in
                    let count = cleaner.categories[item]?.count ?? 0
                    Button { category = item } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(item.title, systemImage: item.icon).font(.callout.weight(.medium))
                            Text("\(count) message(s)").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(category == item ? Brand.accent.opacity(0.18) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(item.title), \(count) messages")
                }
            }
            Text("Critère : \(category.criteria) Analyse de \(cleaner.totalMessages) messages de la boîte de réception.")
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            HStack(spacing: 12) {
                TextField("Rechercher un expéditeur ou un objet", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 320)
                Picker("Trier par", selection: $sort) {
                    Text("Plus anciens").tag(SortOrder.date)
                    Text("Taille").tag(SortOrder.size)
                    Text("Expéditeur").tag(SortOrder.name)
                }
                .fixedSize()
                Spacer()
                if !visible.isEmpty {
                    let all = selection.count == visible.count
                    Button(all ? String(localized: "Tout désélectionner") : String(localized: "Tout sélectionner")) { selection = all ? [] : Set(visible.map(\.id)) }
                }
            }
        }
    }

    // MARK: - Contenu

    @ViewBuilder
    private var content: some View {
        switch cleaner.phase {
        case .idle:
            ContentUnavailableView {
                Label("Nettoyer ma boîte mail", systemImage: "envelope")
            } description: {
                Text("Épure regarde la boîte de réception de tous les comptes configurés dans l’app Mail. Il lit seulement l’expéditeur, l’objet, la date, la taille et l’état lu — jamais le contenu — et ne modifie rien pendant l’analyse. macOS te demandera d’autoriser Épure à piloter Mail.")
            } actions: {
                Button("Analyser ma boîte mail") { cleaner.analyze() }.buttonStyle(.borderedProminent)
            }
        case .analyzing(let message):
            VStack(spacing: 10) {
                ProgressView()
                Text(message).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .acting(let done, let total):
            VStack(spacing: 10) {
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .frame(maxWidth: 360)
                Text("\(done) sur \(total) messages traités…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let failure):
            failureView(failure)
        case .ready:
            if visible.isEmpty {
                ContentUnavailableView(
                    search.isEmpty ? String(localized: "Rien dans cette catégorie") : String(localized: "Aucun résultat"),
                    systemImage: search.isEmpty ? "checkmark.seal" : "magnifyingglass",
                    description: Text(search.isEmpty ? String(localized: "Ta boîte de réception est propre de ce côté-là.") : String(localized: "Aucun message ne correspond à « \(search) »."))
                )
            } else {
                List {
                    ForEach(visible) { message in row(message) }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func row(_ message: MailMessage) -> some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(
                get: { selection.contains(message.id) },
                set: { if $0 { selection.insert(message.id) } else { selection.remove(message.id) } }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .accessibilityLabel("Sélectionner \(message.subject)")
            Image(systemName: message.isRead ? "envelope.open" : "envelope.badge")
                .foregroundStyle(message.isRead ? Color.secondary : Brand.accent)
                .accessibilityLabel(message.isRead ? String(localized: "Lu") : String(localized: "Non lu"))
            VStack(alignment: .leading, spacing: 2) {
                Text(message.subject.isEmpty ? String(localized: "(sans objet)") : message.subject).lineLimit(1)
                Text(message.sender).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(formatBytes(message.size)).monospacedDigit()
                Text(message.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture {
            if selection.contains(message.id) { selection.remove(message.id) } else { selection.insert(message.id) }
        }
    }

    @ViewBuilder
    private func failureView(_ failure: MailCleaner.Failure) -> some View {
        switch failure {
        case .noPermission:
            ContentUnavailableView {
                Label("Autorisation nécessaire", systemImage: "lock")
            } description: {
                Text("Épure n’a pas le droit de piloter Mail. Active « Mail » pour Épure dans Réglages Système → Confidentialité et sécurité → Automatisation, puis réessaie.")
            } actions: {
                Button("Ouvrir les Réglages") { cleaner.openAutomationSettings() }
                Button("Réessayer") { cleaner.analyze() }.buttonStyle(.borderedProminent)
            }
        case .noAccount:
            ContentUnavailableView {
                Label("Aucun compte dans Mail", systemImage: "envelope.badge.shield.half.filled")
            } description: {
                Text("Épure passe par l’app Mail d’Apple. Ajoute ton compte (Gmail, iCloud, Outlook…) dans Mail → Réglages → Comptes, puis réessaie. Les webmails sans Mail ne sont pas pris en charge.")
            } actions: {
                Button("Réessayer") { cleaner.analyze() }.buttonStyle(.borderedProminent)
            }
        case .other(let message):
            ContentUnavailableView {
                Label("L’analyse n’a pas abouti", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Réessayer") { cleaner.analyze() }.buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: - Barre d’action

    private var actionBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selected.isEmpty ? String(localized: "Rien de sélectionné") : String(localized: "\(selected.count) message(s) sélectionné(s)")).font(.headline)
                Text(selected.isEmpty ? String(localized: "Coche les messages à traiter") : formatBytes(selected.reduce(0) { $0 + $1.size }))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if category == .newsletters {
                Button { cleaner.pending = .init(action: .unsubscribe, messages: selected) } label: {
                    Label("Se désabonner", systemImage: "bell.slash")
                }
                .help("Ouvre la page de désinscription de chaque expéditeur dans ton navigateur")
            }
            Button { cleaner.pending = .init(action: .archive, messages: selected) } label: {
                Label("Archiver", systemImage: "archivebox")
            }
            Button { cleaner.pending = .init(action: .trash, messages: selected) } label: {
                Label("Mettre à la corbeille", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
        }
        .controlSize(.large)
        .disabled(selected.isEmpty)
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}
