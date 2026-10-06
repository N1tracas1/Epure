import AppKit
import Foundation

/// Un message de la boîte de réception, réduit à ses métadonnées : jamais le contenu ni les pièces jointes.
struct MailMessage: Identifiable, Hashable, Sendable {
    let id: Int
    let sender: String
    let subject: String
    let date: Date
    let size: Int64
    let isRead: Bool

    /// Adresse seule, en minuscules : « Nom <a@b.fr> » → « a@b.fr ».
    var address: String { MailRules.address(of: sender) }
}

enum MailCategory: String, CaseIterable, Identifiable, Sendable {
    case newsletters, unreadOld, large, old, duplicates

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newsletters: String(localized: "Newsletters")
        case .unreadOld: String(localized: "Non lus anciens")
        case .large: String(localized: "Volumineux")
        case .old: String(localized: "Anciens")
        case .duplicates: String(localized: "Doublons possibles")
        }
    }

    var icon: String {
        switch self {
        case .newsletters: "newspaper"
        case .unreadOld: "envelope.badge"
        case .large: "paperclip"
        case .old: "clock.arrow.circlepath"
        case .duplicates: "doc.on.doc"
        }
    }

    var criteria: String {
        switch self {
        case .newsletters: String(localized: "Expéditeurs qui t’ont écrit au moins 3 fois et dont les messages contiennent un lien de désinscription (en-tête List-Unsubscribe).")
        case .unreadOld: String(localized: "Messages jamais ouverts, reçus il y a plus de 30 jours.")
        case .large: String(localized: "Messages de 1 Mo ou plus : en général à cause des pièces jointes.")
        case .old: String(localized: "Messages reçus il y a plus d’un an.")
        case .duplicates: String(localized: "Même expéditeur, même objet et même taille. Le plus récent n’est pas listé : il est gardé.")
        }
    }
}

/// Règles de classement : fonctions pures, testées par scripts/test-mail-rules.swift.
enum MailRules {
    static let unreadAge: TimeInterval = 30 * 86_400
    static let oldAge: TimeInterval = 365 * 86_400
    static let largeSize: Int64 = 1_048_576
    static let newsletterMinimum = 3

    static func address(of sender: String) -> String {
        if let open = sender.lastIndex(of: "<"), let close = sender.lastIndex(of: ">"), open < close {
            return sender[sender.index(after: open)..<close].trimmingCharacters(in: .whitespaces).lowercased()
        }
        return sender.trimmingCharacters(in: .whitespaces).lowercased()
    }

    static func categorize(_ messages: [MailMessage], newsletterSenders: Set<String>, now: Date) -> [MailCategory: [MailMessage]] {
        var result = Dictionary(uniqueKeysWithValues: MailCategory.allCases.map { ($0, [MailMessage]()) })
        for message in messages {
            let age = now.timeIntervalSince(message.date)
            if newsletterSenders.contains(message.address) { result[.newsletters]!.append(message) }
            if !message.isRead && age > unreadAge { result[.unreadOld]!.append(message) }
            if message.size >= largeSize { result[.large]!.append(message) }
            if age > oldAge { result[.old]!.append(message) }
        }
        let groups = Dictionary(grouping: messages) { "\($0.address)\u{1F}\($0.subject)\u{1F}\($0.size)" }
        for group in groups.values where group.count > 1 {
            result[.duplicates]! += group.sorted { $0.date > $1.date }.dropFirst()
        }
        return result
    }

    /// Expéditeurs assez fréquents pour vérifier s’il s’agit d’une newsletter : un message témoin chacun.
    static func newsletterCandidates(_ messages: [MailMessage]) -> [String: Int] {
        Dictionary(grouping: messages, by: \.address)
            .filter { $0.value.count >= newsletterMinimum }
            .compactMapValues { $0.max { $0.date < $1.date }?.id }
    }

    /// « <mailto:x>, <https://y> » → https://y. Le désabonnement par e-mail n’est jamais utilisé.
    static func unsubscribeURL(fromHeader header: String) -> URL? {
        header.split(separator: ",")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " <>\t\n\r")) }
            .first { $0.lowercased().hasPrefix("https://") }
            .flatMap(URL.init(string:))
            // Pas d’identifiants cachés dans l’adresse (https://banque.fr@piege.com) et un vrai site.
            .flatMap { $0.host?.isEmpty == false && $0.user == nil && $0.password == nil ? $0 : nil }
    }

    /// Sortie du script d’analyse : un message par enregistrement (séparateur 0x1E), champs séparés par 0x1F.
    static func parseAnalysis(_ output: String, now: Date) -> [MailMessage] {
        parseAnalysisReport(output, now: now).messages
    }

    /// Enregistrements mal formés ou dont l’identifiant apparaît deux fois (signe d’un message piégé) :
    /// écartés et comptés, jamais utilisés pour agir.
    static func parseAnalysisReport(_ output: String, now: Date) -> (messages: [MailMessage], rejected: Int) {
        var rejected = 0
        let parsed = output.split(separator: "\u{1E}").compactMap { record -> MailMessage? in
            let fields = record.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 6, let id = Int(fields[0]) else {
                rejected += 1
                return nil
            }
            let age = TimeInterval(fields[3]) ?? 0
            let subject = fields[2] == "missing value" ? "" : fields[2]
            return MailMessage(id: id, sender: fields[1], subject: subject, date: now.addingTimeInterval(-age), size: Int64(fields[4]) ?? 0, isRead: fields[5] == "true")
        }
        let counts = Dictionary(parsed.map { ($0.id, 1) }, uniquingKeysWith: +)
        let unique = parsed.filter { counts[$0.id] == 1 }
        return (unique, rejected + parsed.count - unique.count)
    }
}

/// Pilote l’app Mail d’Apple (tous les comptes qui y sont configurés) par AppleScript.
/// Analyse en lecture seule ; aucune action sans confirmation ; aucun e-mail n’est jamais envoyé.
@MainActor
final class MailCleaner: ObservableObject {
    enum Failure: Equatable {
        case noPermission, noAccount, other(String)
    }

    enum Phase: Equatable {
        case idle, analyzing(String), ready, failed(Failure), acting(done: Int, total: Int)
    }

    enum Action: Sendable {
        case archive, trash, unsubscribe

        var title: String {
            switch self {
            case .archive: String(localized: "Archiver")
            case .trash: String(localized: "Mettre à la corbeille")
            case .unsubscribe: String(localized: "Se désabonner")
            }
        }
    }

    struct Pending: Identifiable {
        let id = UUID()
        let action: Action
        let messages: [MailMessage]
    }

    struct Outcome {
        let text: String
        let isError: Bool
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var categories: [MailCategory: [MailMessage]] = [:]
    @Published private(set) var totalMessages = 0
    @Published private(set) var unsubscribeLinks: [String: URL] = [:]
    @Published var pending: Pending?
    @Published var outcome: Outcome?

    private var messages: [MailMessage] = []
    private var newsletterSenders: Set<String> = []

    // MARK: - Analyse (lecture seule)

    func analyze() {
        if case .analyzing = phase { return }
        phase = .analyzing(String(localized: "Lecture de la boîte de réception… (jusqu’à une minute pour une grosse boîte)"))
        outcome = nil
        Task {
            var warnings: [String] = []
            let read = await Task.detached(priority: .userInitiated) { Self.osascript(Self.analysisScript, []) }.value
            if let failure = read.failure {
                phase = .failed(failure)
                return
            }
            if read.output.trimmingCharacters(in: .whitespacesAndNewlines) == "NOACCOUNT" {
                phase = .failed(.noAccount)
                return
            }
            let now = Date()
            let report = MailRules.parseAnalysisReport(read.output, now: now)
            let parsed = report.messages
            if parsed.isEmpty && report.rejected > 0 {
                phase = .failed(.other(String(localized: "La réponse de Mail est illisible : aucun message n’a pu être analysé.")))
                return
            }
            if report.rejected > 0 {
                warnings.append(String(localized: "\(report.rejected) message(s) illisible(s) ou suspect(s) écartés de l’analyse."))
            }

            let candidates = MailRules.newsletterCandidates(parsed)
            phase = .analyzing(String(localized: "Repérage des newsletters (\(candidates.count) expéditeurs fréquents)…"))
            let ids = candidates.map { String($0.value) }
            let headers = ids.isEmpty ? (output: "", failure: nil) : await Task.detached(priority: .userInitiated) { Self.osascript(Self.headersScript, ids) }.value
            if headers.failure != nil {
                warnings.append(String(localized: "Les newsletters n’ont pas pu être vérifiées : Mail n’a pas répondu."))
            }
            let idToAddress = Dictionary(candidates.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
            var senders: Set<String> = []
            var links: [String: URL] = [:]
            for record in headers.output.split(separator: "\u{1E}") {
                let fields = record.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard fields.count == 2, let id = Int(fields[0]), let address = idToAddress[id], !fields[1].isEmpty else { continue }
                senders.insert(address)
                if let url = MailRules.unsubscribeURL(fromHeader: fields[1]) { links[address] = url }
            }

            messages = parsed
            newsletterSenders = senders
            unsubscribeLinks = links
            recategorize()
            phase = .ready
            if !warnings.isEmpty { outcome = Outcome(text: warnings.joined(separator: " "), isError: true) }
        }
    }

    private func recategorize() {
        totalMessages = messages.count
        categories = MailRules.categorize(messages, newsletterSenders: newsletterSenders, now: Date())
    }

    // MARK: - Actions groupées

    func confirmationText(for pending: Pending) -> String {
        let count = pending.messages.count
        let size = formatBytes(pending.messages.reduce(0) { $0 + $1.size })
        switch pending.action {
        case .archive:
            return String(localized: "\(count) message(s), \(size), seront déplacés dans le dossier « Archives » de leur compte. Réversible : tu les retrouveras dans Archives. Un compte sans dossier d’archives sera signalé, ses messages ne bougeront pas.")
        case .trash:
            return String(localized: "\(count) message(s), \(size), iront dans la Corbeille de Mail. Ils restent récupérables tant qu’elle n’est pas vidée — attention, certains fournisseurs la vident d’eux-mêmes au bout de 30 jours. Rien n’est supprimé définitivement par Épure.")
        case .unsubscribe:
            let addresses = Set(pending.messages.map(\.address))
            let withLink = addresses.filter { unsubscribeLinks[$0] != nil }.count
            let withoutLink = addresses.count - withLink
            var text = String(localized: "La page de désinscription de \(withLink) expéditeur(s) va s’ouvrir dans ton navigateur : termine la désinscription sur chaque page si elle le demande. Aucun message n’est déplacé ni supprimé.")
            let hosts = Set(addresses.compactMap { unsubscribeLinks[$0]?.host }).sorted()
            if !hosts.isEmpty {
                text += " " + String(localized: "Sites : \(hosts.prefix(Self.unsubscribeLimit).joined(separator: ", "))\(hosts.count > Self.unsubscribeLimit ? "…" : "").")
            }
            if withLink > Self.unsubscribeLimit {
                text += " " + String(localized: "Seules les \(Self.unsubscribeLimit) premières pages s’ouvriront ; relance pour les suivantes.")
            }
            if withoutLink > 0 {
                text += String(localized: " \(withoutLink) expéditeur(s) ne proposent qu’un désabonnement par e-mail : ils sont ignorés, car Épure n’envoie jamais de message à ta place.")
            }
            return text
        }
    }

    func confirm(_ pending: Pending) {
        switch pending.action {
        case .unsubscribe: unsubscribe(pending.messages)
        case .archive, .trash: run(pending.action, on: pending.messages)
        }
    }

    /// Pages de désinscription ouvertes au plus par clic : pas de rafale d’onglets.
    static let unsubscribeLimit = 10

    private func unsubscribe(_ selected: [MailMessage]) {
        let addresses = Set(selected.map(\.address)).sorted()
        let withLink = addresses.filter { unsubscribeLinks[$0] != nil }
        let urls = withLink.prefix(Self.unsubscribeLimit).compactMap { unsubscribeLinks[$0] }
        let opened = urls.filter { NSWorkspace.shared.open($0) }.count
        let skipped = addresses.count - withLink.count
        var text = String(localized: "\(opened) page(s) de désinscription ouverte(s) dans le navigateur.")
        if skipped > 0 { text += String(localized: " \(skipped) expéditeur(s) ignoré(s) : désabonnement par e-mail uniquement.") }
        if withLink.count > Self.unsubscribeLimit {
            text += " " + String(localized: "\(withLink.count - Self.unsubscribeLimit) restante(s) : relance « Se désabonner » pour les suivantes.")
        }
        outcome = Outcome(text: text, isError: opened < urls.count)
    }

    private func run(_ action: Action, on selected: [MailMessage]) {
        phase = .acting(done: 0, total: selected.count)
        outcome = nil
        Task {
            var succeeded: Set<Int> = []
            var errors: [String] = []
            var stoppedBy: Failure?
            // Par lots : la progression reste visible et un échec ne bloque que son lot.
            for start in stride(from: 0, to: selected.count, by: 20) {
                let batch = selected[start..<min(start + 20, selected.count)]
                // Chaque identifiant voyage avec l’expéditeur attendu : Mail refuse d’agir si ce n’est plus le même message.
                let arguments = [action == .archive ? "archive" : "trash"] + batch.flatMap { [String($0.id), $0.sender] }
                let result = await Task.detached(priority: .userInitiated) { Self.osascript(Self.actionScript, arguments) }.value
                if let failure = result.failure {
                    stoppedBy = failure
                    break
                }
                for line in result.output.split(separator: "\n") {
                    let parts = line.split(separator: ":", maxSplits: 2).map(String.init)
                    guard let id = Int(parts.first ?? "") else { continue }
                    if parts.count > 1, parts[1] == "OK" { succeeded.insert(id) }
                    else if parts.count > 2, parts[2].contains("noarchive") { errors.append(String(localized: "pas de dossier « Archives » sur ce compte")) }
                    else if parts.count > 2, parts[2].contains("changed") { errors.append(String(localized: "le message a changé depuis l’analyse")) }
                    else { errors.append(parts.count > 2 ? parts[2] : String(localized: "erreur inconnue")) }
                }
                phase = .acting(done: min(start + 20, selected.count), total: selected.count)
            }

            messages.removeAll { succeeded.contains($0.id) }
            recategorize()
            phase = .ready
            // Phrases complètes : chaque langue accorde le verbe avec le nombre de messages.
            let done = action == .archive
                ? String(localized: "\(succeeded.count) message(s) archivé(s).")
                : String(localized: "\(succeeded.count) message(s) mis à la corbeille.")
            let failed = selected.count - succeeded.count
            if stoppedBy == .noPermission {
                outcome = Outcome(text: done + " " + String(localized: "Épure n’a plus l’autorisation de piloter Mail : \(failed) autre(s) message(s) non traité(s)."), isError: true)
            } else if case .other(let message) = stoppedBy {
                // Mail s’est interrompu en plein lot : certains messages ont pu bouger sans être confirmés.
                outcome = Outcome(text: done + " " + message + " " + String(localized: "Lance une nouvelle analyse pour voir l’état exact de la boîte."), isError: true)
            } else if failed > 0 {
                let reasons = Set(errors).prefix(2).joined(separator: " ; ")
                let notDone = reasons.isEmpty
                    ? String(localized: "\(failed) message(s) non traité(s).")
                    : String(localized: "\(failed) message(s) non traité(s) : \(reasons).")
                outcome = Outcome(text: done + " " + notDone, isError: true)
            } else {
                outcome = Outcome(text: done, isError: false)
            }
        }
    }

    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - AppleScript

    /// Métadonnées de toute la boîte de réception (tous comptes), lues en bloc : ne marque rien comme lu.
    nonisolated private static let analysisScript = """
    on run argv
        set US to character id 31
        set RS to character id 30
        with timeout of 3600 seconds
            tell application "Mail"
                if (count of accounts) = 0 then return "NOACCOUNT"
                set maintenant to current date
                set lesIds to id of every message of inbox
                set lesExp to sender of every message of inbox
                set lesSujets to subject of every message of inbox
                set lesDates to date received of every message of inbox
                set lesTailles to message size of every message of inbox
                set lesLus to read status of every message of inbox
            end tell
        end timeout
        script donnees
            property ids : lesIds
            property exps : lesExp
            property sujets : lesSujets
            property dates : lesDates
            property tailles : lesTailles
            property lus : lesLus
            property lignes : {}
        end script
        repeat with i from 1 to count of donnees's ids
            set age to 0
            try
                set age to (maintenant - (item i of donnees's dates)) as integer
            end try
            set end of donnees's lignes to ((item i of donnees's ids) as text) & US & my nettoyer(item i of donnees's exps) & US & my nettoyer(item i of donnees's sujets) & US & age & US & (item i of donnees's tailles) & US & (item i of donnees's lus)
        end repeat
        set AppleScript's text item delimiters to RS
        return (donnees's lignes) as text
    end run

    -- Un objet ou un expéditeur ne doit pas pouvoir contenir nos séparateurs (message piégé).
    on nettoyer(valeur)
        set texte to valeur as text
        set AppleScript's text item delimiters to {character id 30, character id 31}
        set morceaux to text items of texte
        set AppleScript's text item delimiters to " "
        set texte to morceaux as text
        set AppleScript's text item delimiters to ""
        return texte
    end nettoyer
    """

    /// En-tête List-Unsubscribe d’un message témoin par expéditeur fréquent.
    nonisolated private static let headersScript = """
    on run argv
        set US to character id 31
        set RS to character id 30
        set lignes to {}
        with timeout of 3600 seconds
            tell application "Mail"
                repeat with ident in argv
                    set valeur to ""
                    try
                        set m to first message of inbox whose id is (ident as integer)
                        set valeur to content of (first header of m whose name is "List-Unsubscribe")
                    end try
                    set end of lignes to (ident as text) & US & valeur
                end repeat
            end tell
        end timeout
        set AppleScript's text item delimiters to RS
        return lignes as text
    end run
    """

    /// Archive ou met à la corbeille ; une ligne « id:OK » ou « id:ERR:raison » par message.
    nonisolated private static let actionScript = """
    on run argv
        set action to item 1 of argv
        set sortie to ""
        with timeout of 3600 seconds
        tell application "Mail"
            repeat with i from 2 to (count of argv) by 2
                set ident to (item i of argv) as integer
                set attendu to item (i + 1) of argv
                try
                    set m to first message of inbox whose id is ident
                    if (my nettoyer(sender of m)) is not attendu then error "changed"
                    if action is "trash" then
                        delete m
                    else
                        set cible to my boiteArchives(account of (mailbox of m))
                        if cible is missing value then error "noarchive"
                        move m to cible
                    end if
                    set sortie to sortie & ident & ":OK" & linefeed
                on error e
                    set sortie to sortie & ident & ":ERR:" & e & linefeed
                end try
            end repeat
        end tell
        end timeout
        return sortie
    end run

    on nettoyer(valeur)
        set texte to valeur as text
        set AppleScript's text item delimiters to {character id 30, character id 31}
        set morceaux to text items of texte
        set AppleScript's text item delimiters to " "
        set texte to morceaux as text
        set AppleScript's text item delimiters to ""
        return texte
    end nettoyer

    on boiteArchives(compte)
        tell application "Mail"
            repeat with nom in {"Archive", "Archives", "Archivé", "Tous les messages", "All Mail"}
                if exists mailbox (nom as text) of compte then return mailbox (nom as text) of compte
                repeat with parent in (mailboxes of compte)
                    if exists mailbox (nom as text) of parent then return mailbox (nom as text) of parent
                end repeat
            end repeat
        end tell
        return missing value
    end boiteArchives
    """

    /// Lance osascript ; -1743 = autorisation « Automatisation → Mail » refusée.
    nonisolated private static func osascript(_ script: String, _ arguments: [String]) -> (output: String, failure: Failure?) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script] + arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do { try process.run() } catch { return ("", .other(error.localizedDescription)) }
        // Lire avant d’attendre la fin : une grosse boîte dépasse la capacité du tuyau.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorText = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            if errorText.contains("-1743") { return ("", .noPermission) }
            if errorText.contains("-1712") { return ("", .other(String(localized: "Mail a mis trop de temps à répondre (boîte très volumineuse ?). Réessaie, Mail sera peut-être plus rapide la deuxième fois."))) }
            return ("", .other(String(localized: "Mail n’a pas répondu correctement. Vérifie que Mail fonctionne, puis réessaie.")))
        }
        return (String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines), nil)
    }
}
