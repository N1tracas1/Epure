import AppKit
import SwiftUI

struct SecurityView: View {
    @ObservedObject var clamAV: ClamAVManager
    @ObservedObject var model: AppModel

    @State private var protections: [ProtectionStatus] = []
    @State private var audit: AuditReport?
    @State private var isAuditing = false
    @State private var auditProgress = 0.0
    @State private var auditMessage = ""
    @State private var infectedToTrash: InfectedFile?

    private var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                protectionsCard
                auditCard
                antivirusCard
            }
            .padding(24)
        }
        .task {
            if protections.isEmpty {
                protections = await Task.detached { SecurityChecks.protections() }.value
            }
            if audit == nil { runAudit() }
        }
    }

    // MARK: - En-tête

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: Page.security.icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Brand.accent)
                .frame(width: 46, height: 46)
                .background(Brand.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 6) {
                Text(Page.security.title).font(.title2.bold())
                Text(Page.security.explanation)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Protections de macOS

    private var protectionsCard: some View {
        let offCount = protections.filter { $0.isKnown && !$0.isOn }.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Protections de macOS").font(.headline)
                Spacer()
                if !protections.isEmpty {
                    Label(offCount == 0 ? String(localized: "Tout est activé") : String(localized: "\(offCount) à activer"), systemImage: offCount == 0 ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(offCount == 0 ? Brand.accent : .orange)
                }
            }
            if protections.isEmpty {
                ProgressView().frame(maxWidth: .infinity)
            }
            ForEach(protections) { protection in
                HStack(spacing: 12) {
                    Image(systemName: !protection.isKnown ? "questionmark.circle" : protection.isOn ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(!protection.isKnown ? Color.secondary : protection.isOn ? Brand.accent : .orange)
                        .accessibilityLabel(!protection.isKnown ? String(localized: "Indisponible") : protection.isOn ? String(localized: "Actif") : String(localized: "Désactivé"))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(protection.title).font(.body.weight(.medium))
                            Text("· \(protection.detail)").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(protection.explanation).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if protection.isKnown, !protection.isOn, let link = protection.settingsURL, let url = URL(string: link) {
                        Button("Activer…") { NSWorkspace.shared.open(url) }
                            .help("Ouvre le bon réglage : c’est toi qui actives la protection.")
                    }
                }
            }
        }
        .modifier(Card())
    }

    // MARK: - Démarrage et apps

    private var auditCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Programmes au démarrage et applications").font(.headline)
                    Text("Vérifie la signature numérique de ce qui se lance tout seul et de tes apps : c’est là que se cachent la plupart des logiciels malveillants sur Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button { runAudit() } label: { Label("Vérifier à nouveau", systemImage: "arrow.clockwise") }
                    .disabled(isAuditing)
            }
            if isAuditing {
                ProgressView(value: auditProgress) { Text(auditMessage).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            } else if let audit {
                let dangers = audit.findings.filter { $0.level == .danger }.count
                Label(
                    audit.findings.isEmpty ? String(localized: "\(audit.checkedCount) éléments vérifiés : rien de suspect.")
                        : String(localized: "\(audit.checkedCount) éléments vérifiés · \(dangers) suspect(s), \(audit.findings.count - dangers) à surveiller"),
                    systemImage: audit.findings.isEmpty ? "checkmark.seal.fill" : dangers > 0 ? "exclamationmark.triangle.fill" : "eye.fill"
                )
                .foregroundStyle(audit.findings.isEmpty ? Brand.accent : dangers > 0 ? .red : .orange)
                if audit.unverifiable > 0 {
                    Label("\(audit.unverifiable) élément(s) n’ont pas pu être vérifiés (signature ou dossier illisible).", systemImage: "questionmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(audit.findings) { finding in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: finding.level == .danger ? "exclamationmark.triangle.fill" : "eye.fill")
                            .foregroundStyle(finding.level == .danger ? .red : .orange)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(finding.name).font(.body.weight(.medium))
                            Text(finding.reason).font(.caption).fixedSize(horizontal: false, vertical: true)
                            Text(finding.location).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        Button { NSWorkspace.shared.activateFileViewerSelecting([finding.url]) } label: { Image(systemName: "magnifyingglass") }
                            .buttonStyle(.borderless)
                            .help("Afficher dans le Finder")
                    }
                    .padding(.vertical, 2)
                }
                if !audit.findings.isEmpty {
                    Text("« À surveiller » ne veut pas dire dangereux : si tu reconnais l’élément, tout va bien. Les programmes au démarrage de ta session se retirent depuis la rubrique Démarrage.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .modifier(Card())
    }

    private func runAudit() {
        guard !isAuditing else { return }
        isAuditing = true
        auditProgress = 0
        let progress = ScanProgress { fraction, message in
            Task { @MainActor in
                auditProgress = fraction ?? auditProgress
                auditMessage = message
            }
        }
        Task {
            audit = await Task.detached(priority: .userInitiated) { SecurityChecks.audit(progress: progress) }.value
            isAuditing = false
        }
    }

    // MARK: - Antivirus

    private var antivirusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Analyse antivirus").font(.headline)
                Text("Recherche les virus connus dans tes fichiers avec ClamAV, un antivirus libre et gratuit (plus de 8 millions de signatures). L’analyse se fait sur ton Mac, rien n’est envoyé.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            switch clamAV.state {
            case .checking:
                ProgressView()
            case .notInstalled:
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle").font(.title2).foregroundStyle(Brand.accent)
                    Text(clamAV.canInstall
                         ? String(localized: "ClamAV n’est pas encore installé. L’installation télécharge environ 300 Mo (le programme et sa base de signatures) via Homebrew.")
                         : String(localized: "ClamAV s’installe avec Homebrew, qui n’est pas présent sur ce Mac. Installe-le depuis brew.sh, puis reviens ici."))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if clamAV.canInstall {
                        Button("Installer ClamAV") { clamAV.install() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            case .installing, .updating:
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView { Text(clamAV.state == .installing ? String(localized: "Installation de ClamAV…") : String(localized: "Mise à jour des signatures…")) }
                        .progressViewStyle(.linear)
                    Text(clamAV.statusLine).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            case .scanning:
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView { Text(clamAV.filesScanned == 0 ? clamAV.statusLine : String(localized: "\(clamAV.filesScanned) fichiers analysés")) }
                        .progressViewStyle(.linear)
                    HStack {
                        Text(clamAV.currentFile).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Arrêter") { clamAV.cancel() }
                    }
                }
            case .ready:
                readyControls
            }

            if let error = clamAV.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            if !clamAV.infected.isEmpty {
                Divider()
                Label("\(clamAV.infected.count) fichier(s) infecté(s)", systemImage: "ladybug.fill")
                    .font(.headline)
                    .foregroundStyle(.red)
                ForEach(clamAV.infected) { file in
                    HStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path)).resizable().frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.url.lastPathComponent).font(.body.weight(.medium))
                            Text("\(file.threat) · \(file.url.deletingLastPathComponent().path.replacingOccurrences(of: home.path, with: "~"))")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        Button { NSWorkspace.shared.activateFileViewerSelecting([file.url]) } label: { Image(systemName: "magnifyingglass") }
                            .buttonStyle(.borderless)
                            .help("Afficher dans le Finder")
                        Button("Mettre à la corbeille") { infectedToTrash = file }
                            .tint(.red)
                    }
                }
            } else if let last = clamAV.lastScan, clamAV.state == .ready {
                Label("Dernière analyse de \(last.folder) : \(last.files) fichiers, aucun virus trouvé.", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(Brand.accent)
                if last.unreadable > 0 {
                    Label("\(last.unreadable) fichier(s) illisible(s) n’ont pas pu être analysés (accès refusé par macOS).", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .modifier(Card())
        .alert(
            "Mettre ce fichier à la corbeille ?",
            isPresented: Binding(get: { infectedToTrash != nil }, set: { if !$0 { infectedToTrash = nil } }),
            presenting: infectedToTrash
        ) { file in
            Button("Mettre à la corbeille", role: .destructive) { clamAV.moveToTrash(file) }
            Button("Annuler", role: .cancel) { }
        } message: { file in
            Text("\(file.url.lastPathComponent) (\(file.threat)) sera d’abord réanalysé, puis déplacé dans la corbeille s’il est bien infecté. Tu pourras le récupérer tant que la corbeille n’est pas vidée.")
        }
    }

    private var readyControls: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("ClamAV est prêt").font(.body.weight(.medium))
                Text(clamAV.signaturesDate.map { String(localized: "Signatures du \($0.formatted(date: .abbreviated, time: .shortened))") } ?? String(localized: "Signatures pas encore téléchargées"))
                    .font(.caption)
                    .foregroundStyle(signaturesAreOld ? .orange : .secondary)
            }
            Spacer(minLength: 8)
            Button { clamAV.update() } label: { Label("Mettre à jour", systemImage: "arrow.down.circle") }
            Menu {
                Button("Téléchargements") { clamAV.scan(home.appendingPathComponent("Downloads")) }
                Button("Documents") { clamAV.scan(home.appendingPathComponent("Documents")) }
                Button("Bureau") { clamAV.scan(home.appendingPathComponent("Desktop")) }
                Button("Applications") { clamAV.scan(URL(fileURLWithPath: "/Applications")) }
                Divider()
                Button("Tout mon dossier personnel (long)") { clamAV.scan(home) }
                Button("Choisir un dossier…") { chooseFolder() }
            } label: {
                Label("Analyser", systemImage: "magnifyingglass")
            } primaryAction: {
                clamAV.scan(home.appendingPathComponent("Downloads"))
            }
            .menuStyle(.borderedButton)
            .fixedSize()
            .disabled(clamAV.signaturesDate == nil)
            .help("Clic : analyse les Téléchargements · flèche : choisir un autre dossier")
        }
    }

    private var signaturesAreOld: Bool {
        guard let date = clamAV.signaturesDate else { return true }
        return Date().timeIntervalSince(date) > 7 * 24 * 3600
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Analyser")
        if panel.runModal() == .OK, let url = panel.url { clamAV.scan(url) }
    }
}

private struct Card: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}
