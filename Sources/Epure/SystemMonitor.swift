import AppKit
import Darwin
import Foundation
import SwiftUI

struct ProcessUsage: Identifiable, Sendable {
    let pid: Int32
    let name: String
    /// Pourcentage d’un cœur sur le dernier intervalle, comme le Moniteur d’activité (peut dépasser 100 %).
    var cpu: Double = 0
    /// Temps processeur cumulé depuis le lancement, en secondes.
    let cpuTime: Double
    /// Mémoire résidente, en octets.
    let memory: Int64
    /// Exécutable fourni par Apple (/System, /usr…).
    let isSystem: Bool

    var id: Int32 { pid }
}

/// Consommation d’une app, processus auxiliaires compris (ex. « Google Chrome Helper »).
struct AppUsage: Identifiable {
    let id: String
    let name: String
    let icon: NSImage?
    /// Renseigné uniquement pour une app que l’utilisateur peut quitter.
    let quittablePID: Int32?
    let isSystem: Bool
    var cpu: Double
    var memory: Int64
    var processCount: Int
}

struct UsageSample: Identifiable {
    let id = UUID()
    let date: Date
    let cpu: Double
    let memory: Double
}

enum MemoryPressure {
    case normal, warning, critical

    var text: String {
        switch self {
        case .normal: String(localized: "Normale")
        case .warning: String(localized: "Sous tension")
        case .critical: String(localized: "Critique")
        }
    }

    var color: Color {
        switch self {
        case .normal: Brand.accent
        case .warning: .orange
        case .critical: .red
        }
    }
}

/// Mesure le processeur et la mémoire toutes les 2 secondes, à la manière du Moniteur d’activité.
@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var cpuUsage: Double = 0
    @Published private(set) var memoryUsed: Int64 = 0
    @Published private(set) var memoryCached: Int64 = 0
    @Published private(set) var swapUsed: Int64 = 0
    @Published private(set) var pressure: MemoryPressure = .normal
    @Published private(set) var history: [UsageSample] = []
    @Published private(set) var usages: [AppUsage] = []

    let memoryTotal = Int64(ProcessInfo.processInfo.physicalMemory)
    let coreCount = ProcessInfo.processInfo.activeProcessorCount
    /// La liste des processus n’est lue que lorsque l’écran Performances est affiché.
    var wantsProcesses = false {
        didSet { if wantsProcesses && !oldValue { refresh() } }
    }

    private var timer: Timer?
    private var previousTicks: (busy: UInt64, total: UInt64)?
    private var lastSample = Date.distantPast
    /// Temps processeur de chaque processus à la mesure précédente, pour calculer l’usage instantané.
    private var previousCPUTimes: (date: Date, times: [Int32: Double])?
    private var isLoadingProcesses = false
    private static let historyLength = 60

    var memoryFraction: Double { memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0 }

    init() {
        refresh()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        // Mode « commun » : la mesure continue pendant qu’on fait défiler l’écran.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refresh() {
        if let ticks = Self.cpuTicks() {
            if let previous = previousTicks, ticks.total > previous.total {
                cpuUsage = Double(ticks.busy - previous.busy) / Double(ticks.total - previous.total)
            }
            previousTicks = ticks
        }
        if let memory = Self.memoryStats() {
            memoryUsed = memory.used
            memoryCached = memory.cached
        }
        swapUsed = Self.swapUsed()
        pressure = Self.memoryPressure()
        // Une mesure rapprochée (ouverture de l’écran) ne s’ajoute pas à la courbe : espacement régulier.
        if Date().timeIntervalSince(lastSample) >= 1.5 {
            lastSample = Date()
            history.append(UsageSample(date: lastSample, cpu: cpuUsage * 100, memory: memoryFraction * 100))
            if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
        }

        if wantsProcesses && !isLoadingProcesses {
            isLoadingProcesses = true
            Task {
                var processes = await Task.detached(priority: .utility) { Self.readProcesses() }.value
                let now = Date()
                if let previous = previousCPUTimes, now.timeIntervalSince(previous.date) > 0.5 {
                    let elapsed = now.timeIntervalSince(previous.date)
                    for index in processes.indices {
                        let before = previous.times[processes[index].pid] ?? processes[index].cpuTime
                        processes[index].cpu = max(0, processes[index].cpuTime - before) / elapsed * 100
                    }
                }
                previousCPUTimes = (now, Dictionary(processes.map { ($0.pid, $0.cpuTime) }, uniquingKeysWith: { first, _ in first }))
                usages = Self.groupByApp(processes)
                isLoadingProcesses = false
            }
        }
    }

    /// Rattache chaque processus à l’app qui l’a lancé : même PID, ou nom « <App> … ».
    private static func groupByApp(_ processes: [ProcessUsage]) -> [AppUsage] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.localizedName != nil }
        var grouped: [String: AppUsage] = [:]
        for process in processes {
            let owner = apps.first { $0.processIdentifier == process.pid }
                ?? apps.filter { process.name.hasPrefix($0.localizedName! + " ") }.max { $0.localizedName!.count < $1.localizedName!.count }
            if let owner {
                let key = "app-\(owner.processIdentifier)"
                var usage = grouped[key] ?? AppUsage(
                    id: key, name: owner.localizedName!, icon: owner.icon,
                    quittablePID: owner.processIdentifier == ownPID ? nil : owner.processIdentifier,
                    isSystem: false, cpu: 0, memory: 0, processCount: 0
                )
                usage.cpu += process.cpu
                usage.memory += process.memory
                usage.processCount += 1
                grouped[key] = usage
            } else {
                // Les processus sans app (outils, services) sont regroupés par nom.
                let key = "name-\(process.name)"
                var usage = grouped[key] ?? AppUsage(id: key, name: process.name, icon: nil, quittablePID: nil, isSystem: process.isSystem, cpu: 0, memory: 0, processCount: 0)
                usage.cpu += process.cpu
                usage.memory += process.memory
                usage.processCount += 1
                grouped[key] = usage
            }
        }
        return Array(grouped.values)
    }

    // MARK: - Mesures système

    nonisolated private static func cpuTicks() -> (busy: UInt64, total: UInt64)? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let user = UInt64(info.cpu_ticks.0), system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        let busy = user + system + nice
        return (busy, busy + idle)
    }

    /// « Mémoire utilisée » au sens du Moniteur d’activité : mémoire des apps + câblée + compressée.
    nonisolated private static func memoryStats() -> (used: Int64, cached: Int64)? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = Int64(getpagesize())
        let appMemory = Int64(stats.internal_page_count) - Int64(stats.purgeable_count)
        let used = (appMemory + Int64(stats.wire_count) + Int64(stats.compressor_page_count)) * page
        let cached = (Int64(stats.external_page_count) + Int64(stats.purgeable_count)) * page
        return (used, cached)
    }

    nonisolated private static func swapUsed() -> Int64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return 0 }
        return Int64(usage.xsu_used)
    }

    nonisolated private static func memoryPressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .normal }
        return switch level {
        case 4: .critical
        case 2: .warning
        default: .normal
        }
    }

    nonisolated private static func readProcesses() -> [ProcessUsage] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        // « time » : temps processeur cumulé ; l’usage instantané se déduit de deux mesures.
        process.arguments = ["-Aeo", "pid=,time=,rss=,comm="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        return output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4, let pid = Int32(fields[0]), let cpuTime = cpuSeconds(String(fields[1])),
                  let rss = Int64(fields[2]) else { return nil }
            let path = String(fields[3])
            let name = (path as NSString).lastPathComponent
            guard name != "ps" else { return nil }
            let systemPrefixes = ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"]
            let isSystem = !path.hasPrefix("/") || systemPrefixes.contains { path.hasPrefix($0) }
            return ProcessUsage(pid: pid, name: name, cpuTime: cpuTime, memory: rss * 1_024, isSystem: isSystem)
        }
    }

    /// « [[jj-]hh:]mm:ss.cc » → secondes.
    nonisolated static func cpuSeconds(_ text: String) -> Double? {
        let dayParts = text.split(separator: "-")
        let days = dayParts.count == 2 ? Double(dayParts[0]) ?? 0 : 0
        var seconds = 0.0
        for part in (dayParts.last ?? "").split(separator: ":") {
            guard let value = Double(part.replacingOccurrences(of: ",", with: ".")) else { return nil }
            seconds = seconds * 60 + value
        }
        return days * 86_400 + seconds
    }
}
