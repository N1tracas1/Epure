// Tests des règles de la page Optimisation (seuils, état général, recommandations) et de la lecture des sorties des outils.
// Lancé par scripts/run-tests.sh (compilé avec toutes les sources de l’app). Aucun accès au réseau ni au système.
import Foundation

@main
struct TestHealth {
    static func main() {
        let gb: Int64 = 1_073_741_824
        precondition(HealthRules.disk(free: 50 * gb, total: 250 * gb).level == .ok)
        precondition(HealthRules.disk(free: 20 * gb, total: 250 * gb).level == .warning)
        precondition(HealthRules.disk(free: 10 * gb, total: 250 * gb).level == .problem)
        precondition(HealthRules.disk(free: 0, total: 0).level == .unknown)
        precondition(HealthRules.cpu(average: 70).level == .ok && HealthRules.cpu(average: 71).level == .warning && HealthRules.cpu(average: 95).level == .problem)
        precondition(HealthRules.memory(.critical).level == .problem)
        precondition(HealthRules.startup(count: 10).level == .ok && HealthRules.startup(count: 11).level == .warning)
        precondition(HealthRules.protections(off: [], unknown: 0).level == .ok)
        precondition(HealthRules.protections(off: ["FileVault"], unknown: 0).level == .warning)
        precondition(HealthRules.protections(off: [], unknown: 1).level == .unknown)
        precondition(HealthRules.updates(nil).level == .unknown && HealthRules.updates([]).level == .ok && HealthRules.updates(["macOS 27.3"]).level == .warning)
        precondition(HealthRules.diskHealth("Verified").level == .ok && HealthRules.diskHealth("Failing").level == .problem && HealthRules.diskHealth(nil).level == .unknown)
        precondition(HealthRules.crashes(apps: ["A", "B"], panics: 0).level == .ok)
        precondition(HealthRules.crashes(apps: ["A", "A", "B"], panics: 0).level == .warning)
        precondition(HealthRules.crashes(apps: [], panics: 1).level == .problem)
        precondition(HealthRules.brokenStartup([]).level == .ok && HealthRules.brokenStartup(["Vieille App"]).level == .warning)
        let gone = ScanItem(id: "login:Vieille", url: URL(fileURLWithPath: "/nulle-part/Vieille.app"), name: "Vieille", detail: "", size: 0, kind: .startup, startup: .loginItem)
        precondition(HealthProbe.isBroken(gone, exists: { _ in false }) && !HealthProbe.isBroken(gone, exists: { _ in true }))
        precondition(!HealthProbe.isBroken(ScanItem(id: "x", url: gone.url, name: "x", detail: "", size: 0, kind: .startup), exists: { _ in false }))
        precondition(HealthRules.uptime(days: 13).level == .ok && HealthRules.uptime(days: 14).level == .warning)
        precondition(HealthRules.connection(link: nil, gateway: nil, vpn: false).level == .problem)
        precondition(HealthRules.connection(link: "Wi-Fi", gateway: "192.168.1.1", vpn: false).level == .ok)
        precondition(HealthRules.latency(id: "internet", title: "", ms: 12, loss: 0).level == .ok)
        precondition(HealthRules.latency(id: "internet", title: "", ms: 80, loss: 0).level == .warning)
        precondition(HealthRules.latency(id: "internet", title: "", ms: 12, loss: 10).level == .warning)
        precondition(HealthRules.latency(id: "internet", title: "", ms: 12, loss: 25).level == .problem)
        precondition(HealthRules.latency(id: "internet", title: "", ms: nil, loss: 100).level == .problem)
        precondition(HealthRules.dns(ms: 30, servers: []).level == .ok && HealthRules.dns(ms: 200, servers: []).level == .warning && HealthRules.dns(ms: nil, servers: []).level == .problem)
        precondition(HealthRules.proxy(true).level == .warning && HealthRules.proxy(false).level == .ok)

        // État général : le pire contrôle connu ; les inconnus ne comptent pas.
        let checks = [HealthRules.cpu(average: 10), HealthRules.updates(nil), HealthRules.startup(count: 12), HealthRules.diskHealth("Failing")]
        precondition(HealthRules.overall(checks) == .problem)
        precondition(HealthRules.overall([HealthRules.updates(nil)]) == .unknown)
        precondition(HealthRules.overall([]) == .unknown)
        precondition(HealthRules.recommendations(checks).map(\.id) == ["diskHealth", "startup"])

        // Sorties des outils.
        precondition(HealthProbe.parseUpdates("Software Update Tool\n\nFinding available software\nNo new software available.\n") == [])
        precondition(HealthProbe.parseUpdates("* Label: macOS 27.3-26C10\n\tTitle: macOS 27.3, Version: 27.3, Size: 3000000KiB, Recommended: YES, Action: restart,\n") == ["macOS 27.3"])
        precondition(HealthProbe.parseUpdates("Can’t connect") == nil)
        let ping = HealthProbe.parsePing("4 packets transmitted, 4 packets received, 0.0% packet loss\nround-trip min/avg/max/stddev = 11.530/12.189/13.038/0.623 ms\n")
        precondition(ping.ms == 12.189 && ping.loss == 0)
        let lost = HealthProbe.parsePing("4 packets transmitted, 0 packets received, 100.0% packet loss\n")
        precondition(lost.ms == nil && lost.loss == 100)
        precondition(HealthProbe.crashKind(#"{"app_name":"Notes","bug_type":"309","name":"Notes"}"# + "\n{…}") == .app("Notes"))
        precondition(HealthProbe.crashKind(#"{"bug_type":"210"}"#) == .panic)
        precondition(HealthProbe.crashKind(#"{"bug_type":"298"}"#) == nil)
        precondition(HealthProbe.crashKind("pas du JSON") == nil)
        precondition(HealthProbe.isVPN("utun3") && !HealthProbe.isVPN("en0"))
        print("Optimisation : tous les tests passent.")
    }
}
