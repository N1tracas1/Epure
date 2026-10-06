// Test des règles de classement du nettoyage mail, sur des messages fictifs.
// Usage : swiftc -parse-as-library -o /tmp/test-mail scripts/test-mail-rules.swift Sources/Epure/MailCleaner.swift && /tmp/test-mail
import Foundation

func formatBytes(_ bytes: Int64) -> String { "\(bytes) o" }

@main
struct TestMailRules {
    static func main() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        func message(_ id: Int, _ sender: String, _ subject: String, daysAgo: Double, size: Int64 = 10_000, read: Bool = true) -> MailMessage {
            MailMessage(id: id, sender: sender, subject: subject, date: now.addingTimeInterval(-daysAgo * day), size: size, isRead: read)
        }
        let messages = [
            message(1, "Promo <news@boutique.fr>", "Soldes", daysAgo: 2),
            message(2, "Promo <NEWS@boutique.fr>", "Soldes 2", daysAgo: 5),
            message(3, "news@boutique.fr", "Soldes 3", daysAgo: 9),
            message(4, "Ami <ami@exemple.fr>", "Photos", daysAgo: 3, size: 5_000_000),
            message(5, "Ami <ami@exemple.fr>", "Vieux", daysAgo: 400),
            message(6, "Banque <info@banque.fr>", "Relevé", daysAgo: 45, read: false),
            message(7, "Banque <info@banque.fr>", "Relevé", daysAgo: 10, read: false),
            message(8, "Banque <info@banque.fr>", "Relevé", daysAgo: 1)
        ]

        // Adresse : extraction et casse.
        precondition(MailRules.address(of: "Promo <NEWS@boutique.fr>") == "news@boutique.fr")
        precondition(MailRules.address(of: " news@boutique.fr ") == "news@boutique.fr")

        // Candidats newsletter : au moins 3 messages du même expéditeur, témoin = le plus récent.
        let candidates = MailRules.newsletterCandidates(messages)
        precondition(candidates == ["news@boutique.fr": 1, "info@banque.fr": 8], "\(candidates)")

        let result = MailRules.categorize(messages, newsletterSenders: ["news@boutique.fr"], now: now)
        precondition(Set(result[.newsletters]!.map(\.id)) == [1, 2, 3])
        precondition(result[.unreadOld]!.map(\.id) == [6], "non lu récent (7) exclu")
        precondition(result[.large]!.map(\.id) == [4])
        precondition(result[.old]!.map(\.id) == [5])
        // Trois « Relevé » identiques : les deux plus anciens sont des doublons, le plus récent (8) est gardé.
        precondition(Set(result[.duplicates]!.map(\.id)) == [6, 7], "\(result[.duplicates]!.map(\.id))")

        // Désabonnement : seul un lien https est retenu, jamais mailto.
        precondition(MailRules.unsubscribeURL(fromHeader: "<mailto:stop@x.fr>, <https://x.fr/stop?u=1>")?.absoluteString == "https://x.fr/stop?u=1")
        precondition(MailRules.unsubscribeURL(fromHeader: "<mailto:stop@x.fr>") == nil)
        precondition(MailRules.unsubscribeURL(fromHeader: "<http://x.fr/stop>") == nil, "http non chiffré refusé")

        // Lecture de la sortie AppleScript : objet manquant, champs et âge.
        let output = "12\u{1F}A <a@b.fr>\u{1F}missing value\u{1F}86400\u{1F}2048\u{1F}false\u{1E}13\u{1F}B\u{1F}Salut\u{1F}0\u{1F}1\u{1F}true\u{1E}bad"
        let parsed = MailRules.parseAnalysis(output, now: now)
        precondition(parsed.count == 2)
        precondition(parsed[0].id == 12 && parsed[0].subject == "" && !parsed[0].isRead && parsed[0].size == 2048)
        precondition(parsed[0].date == now.addingTimeInterval(-day))
        precondition(parsed[1].isRead && parsed[1].subject == "Salut")

        // Identifiant en double (message piégé qui fabrique un faux enregistrement) : les deux sont écartés.
        let forged = "7\u{1F}A\u{1F}x\u{1F}0\u{1F}1\u{1F}true\u{1E}7\u{1F}Faux\u{1F}y\u{1F}0\u{1F}1\u{1F}true\u{1E}8\u{1F}B\u{1F}z\u{1F}0\u{1F}1\u{1F}true"
        let report = MailRules.parseAnalysisReport(forged, now: now)
        precondition(report.messages.map(\.id) == [8] && report.rejected == 2, "\(report)")

        // Liens piégés : identifiants cachés dans l’adresse, ou pas de site.
        precondition(MailRules.unsubscribeURL(fromHeader: "<https://banque.fr@piege.com/stop>") == nil)
        precondition(MailRules.unsubscribeURL(fromHeader: "<https:///stop>") == nil)

        print("Règles mail : tous les tests passent.")
    }
}
