// Tests de la fin de tâche, des extensions de navigateur (faux profils temporaires) et des règles de la page Automatique.
// Lancé par scripts/run-tests.sh (compilé avec toutes les sources de l’app). Ne touche à aucun processus ni élément d’ouverture réel.
import Foundation

@main
struct TestAutomation {
    static func main() throws {
        // Fin de tâche : jamais Épure, jamais macOS.
        precondition(EndTask.canEnd(pid: 500, bundlePath: "/Applications/Notion.app", ownPID: 42))
        precondition(!EndTask.canEnd(pid: 42, bundlePath: "/Applications/Épure.app", ownPID: 42))
        precondition(!EndTask.canEnd(pid: 500, bundlePath: "/System/Library/CoreServices/Finder.app", ownPID: 42))
        precondition(!EndTask.canEnd(pid: 500, bundlePath: nil, ownPID: 42))
        precondition(!EndTask.canEnd(pid: 1, bundlePath: "/Applications/X.app", ownPID: 42))
        print("Fin de tâche : tous les tests passent.")

        // Extensions : un faux profil Chrome et un faux profil Firefox.
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("epure-test-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        func write(_ path: String, _ json: Any) throws {
            let url = root.appendingPathComponent(path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: json).write(to: url)
        }
        try write("Google/Chrome/Local State", ["profile": ["info_cache": ["Default": ["name": "Perso"]]]])
        try write("Google/Chrome/Default/Secure Preferences", ["extensions": ["settings": [
            "aaa": ["path": "aaa/1.0", "location": 1, "disable_reasons": [], "manifest": ["name": "__MSG_appName__", "default_locale": "en"]],
            "bbb": ["path": "bbb/2.0", "location": 1, "disable_reasons": [1], "manifest": ["name": "Bloqueur"]],
            "ccc": ["path": "ccc/1.0", "location": 5, "manifest": ["name": "Intégrée"]],
            "ddd": ["path": "ddd/1.0", "location": 1, "manifest": ["name": "Thème", "theme": [:]]],
            "eee": ["path": "eee/1.0", "location": 7, "state": 1, "manifest": ["name": "Entreprise"]],
        ]]])
        try write("Google/Chrome/Default/Extensions/aaa/1.0/_locales/en/messages.json", ["appName": ["message": "Traduit"]])
        try "[Profile0]\nName=default\nIsRelative=1\nPath=Profiles/abc.default\n".write(to: root.appendingPathComponent("Firefox/profiles.ini").creatingParent(), atomically: true, encoding: .utf8)
        try write("Firefox/Profiles/abc.default/extensions.json", ["addons": [
            ["id": "ublock@x", "type": "extension", "location": "app-profile", "active": true, "defaultLocale": ["name": "uBlock"]],
            ["id": "builtin@mozilla", "type": "extension", "location": "app-builtin", "active": true],
            ["id": "theme@x", "type": "theme", "location": "app-profile", "active": true],
        ]])
        let found = BrowserExtensions.read(applicationSupport: root)
        let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        precondition(Set(byID.keys) == ["aaa", "bbb", "eee", "ublock@x"], "\(byID.keys)")
        precondition(byID["aaa"]!.name == "Traduit" && byID["aaa"]!.enabled && byID["aaa"]!.profile == "Perso")
        precondition(!byID["bbb"]!.enabled && byID["eee"]!.policy)
        precondition(byID["aaa"]!.managePage == "chrome://extensions/?id=aaa" && byID["aaa"]!.bundleID == "com.google.Chrome")
        precondition(byID["ublock@x"]!.name == "uBlock" && byID["ublock@x"]!.managePage == "about:addons")
        precondition(BrowserExtensions.chromiumEnabled(["disable_reasons": 0]) && !BrowserExtensions.chromiumEnabled(["state": 0]) && BrowserExtensions.chromiumEnabled([:]))
        precondition(BrowserExtensions.read(applicationSupport: root.appendingPathComponent("absent")).isEmpty)
        print("Extensions des navigateurs : tous les tests passent.")

        // Automatique : seuils, alerte quotidienne, échéances.
        let gb: Int64 = 1_000_000_000
        precondition(formatBytes(Automation.bytes(gigabytes: 10)) == formatBytes(10 * gb))
        precondition(Automation.diskLow(DiskSpace(free: 4 * gb, total: 500 * gb), gigabytes: 5))
        precondition(!Automation.diskLow(DiskSpace(free: 6 * gb, total: 500 * gb), gigabytes: 5))
        precondition(!Automation.diskLow(DiskSpace(free: 0, total: 0), gigabytes: 5))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        precondition(Automation.alertDue(last: nil, now: now))
        precondition(!Automation.alertDue(last: now.addingTimeInterval(-23 * 3600), now: now))
        precondition(Automation.alertDue(last: now.addingTimeInterval(-24 * 3600), now: now))

        let weekAgo = now.addingTimeInterval(-7 * 86_400)
        var schedules = Automation.adding(.junk, .daily, to: [], now: now)
        precondition(Automation.dueIndex(schedules, now: now) == nil, "première préparation à la prochaine échéance")
        precondition(Automation.dueIndex(schedules, now: now.addingTimeInterval(86_400)) == 0)
        schedules = Automation.adding(.junk, .monthly, to: schedules, now: now)
        precondition(schedules.count == 1 && schedules[0].frequency == .monthly, "une rubrique, un rythme")
        schedules = [CleanupSchedule(page: .home, frequency: .monthly, lastRun: weekAgo), CleanupSchedule(page: .trash, frequency: .weekly, lastRun: weekAgo)]
        precondition(Automation.dueIndex(schedules, now: now) == 1)
        let decoded = try JSONDecoder().decode([CleanupSchedule].self, from: JSONEncoder().encode(schedules))
        precondition(decoded == schedules)
        precondition(Automation.schedulable.first == .home && Automation.schedulable.dropFirst().allSatisfy(\.scansDisk))
        print("Automatique : tous les tests passent.")
    }
}

private extension URL {
    func creatingParent() throws -> URL {
        try FileManager.default.createDirectory(at: deletingLastPathComponent(), withIntermediateDirectories: true)
        return self
    }
}
