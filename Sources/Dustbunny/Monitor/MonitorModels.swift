import Foundation

// Snapshot types and pure helpers for the health monitor.
// Foundation only (no SwiftUI, AppKit or system calls) so the helpers can be unit-tested.

// MARK: - Snapshots

enum MemoryPressure: Int, Sendable {
    case normal, warning, critical

    /// `kern.memorystatus_vm_pressure_level`: 1 normal, 2 warning, 4 critical.
    init(sysctlLevel: Int) {
        switch sysctlLevel {
        case 4...: self = .critical
        case 2, 3: self = .warning
        default: self = .normal
        }
    }

    var title: String {
        switch self {
        case .normal: return "Normal"
        case .warning: return "Warning"
        case .critical: return "Critical"
        }
    }
}

struct MemorySnapshot: Sendable, Equatable {
    var total: UInt64
    var used: UInt64
    var app: UInt64
    var wired: UInt64
    var compressed: UInt64
    var cached: UInt64
    var free: UInt64
    var swapUsed: UInt64
    var swapTotal: UInt64
    var pressure: MemoryPressure
    /// 0...100, from `kern.memorystatus_level` (memory still available, inverted). Nil if unreadable.
    var pressurePercent: Int?

    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

/// Raw per-core tick counters from `host_processor_info`. They are 32-bit and wrap.
struct CoreTicks: Sendable, Equatable {
    var user: UInt32
    var system: UInt32
    var idle: UInt32
    var nice: UInt32
}

struct CPULoad: Sendable, Equatable {
    /// Fractions 0...1 of all cores together.
    var user: Double
    var system: Double
    var idle: Double
    /// Busy fraction 0...1 for each core.
    var perCore: [Double]

    var total: Double { min(1, max(0, user + system)) }
}

struct CPUSnapshot: Sendable, Equatable {
    /// Nil until two samples exist.
    var load: CPULoad?
    var loadAverage: [Double]
    var logicalCores: Int
    var performanceCores: Int?
    var efficiencyCores: Int?
    var bootDate: Date?
}

/// The processor's temperature.
enum CPUHeat: Sendable, Equatable {
    /// The hottest core, in °C.
    case degrees(Double)
    /// Cores that sleep report 40 as a stand-in. When that's the highest figure, every core that's awake is cooler.
    case under40
}

struct TemperatureSummary: Sendable, Equatable {
    var cpu: CPUHeat?
    /// The average of the sensors around the chip: cooler than the cores by tens of degrees under load. Shown, as the
    /// chip's, only on a Mac that doesn't give the processor's.
    var chip: Double?
    var battery: Double?
    /// macOS's own word for how hot the Mac is. Colours and the "running hot" note follow it: a processor is built to
    /// reach 100° and more under full load, so degrees alone don't tell.
    var heat = ProcessInfo.ThermalState.nominal

    static let empty = TemperatureSummary()

    var isHot: Bool { heat == .serious || heat == .critical }
}

enum ChargeState: Sendable, Equatable {
    case charging, charged, pluggedIn, onBattery

    var title: String {
        switch self {
        case .charging: return "Charging"
        case .charged: return "Fully charged"
        case .pluggedIn: return "Plugged in, not charging"
        case .onBattery: return "On battery"
        }
    }
}

struct BatterySnapshot: Sendable, Equatable {
    var percent: Int
    var state: ChargeState
    /// Minutes to empty (on battery) or to full (charging). Nil when unknown or still calculating.
    var minutesRemaining: Int?
    /// "Normal" or "Service recommended", as System Settings says it. Nil when macOS doesn't tell.
    var condition: String?
    var cycleCount: Int?
    /// macOS's own "Maximum Capacity", the one in System Settings.
    var maximumCapacity: Int? = nil
    /// Whether macOS was asked for it yet. Until then `healthPercent` isn't shown in its place.
    var healthAsked = false
    /// Full charge capacity as a percentage of the design capacity, for Macs without `maximumCapacity`. Not the same
    /// figure: macOS counts it its own way (98% where this gives 96%).
    var healthPercent: Int?
    var adapterWatts: Int?
    var adapterName: String?
    var voltage: Double?
    /// Positive while charging, negative while draining, in watts.
    var powerWatts: Double?
}

enum InterfaceKind: Sendable, Equatable {
    case wifi, ethernet, other, none

    var title: String {
        switch self {
        case .wifi: return "Wi-Fi"
        case .ethernet: return "Ethernet"
        case .other: return "Other"
        case .none: return "Offline"
        }
    }
}

struct WiFiInfo: Sendable, Equatable {
    var rssi: Int?
    var noise: Int?
    var transmitRate: Double?
}

struct InterfaceAddress: Sendable, Equatable, Hashable {
    var interface: String
    var address: String
    var isIPv6: Bool
}

struct NetworkSnapshot: Sendable, Equatable {
    /// Bytes per second, nil until two samples exist.
    var downRate: Double?
    var upRate: Double?
    var totalIn: UInt64
    var totalOut: UInt64
    var primaryInterface: String?
    var kind: InterfaceKind
    var displayName: String?
    var addresses: [InterfaceAddress]
    var wifi: WiFiInfo?
}

struct VolumeInfo: Sendable, Equatable, Identifiable {
    var id: String { path }
    var name: String
    var path: String
    var total: Int64
    var free: Int64
    var isStartup: Bool
    var isInternal: Bool?
    var format: String?

    var usedFraction: Double { total > 0 ? Double(total - free) / Double(total) : 0 }
}

struct ProcessSample: Sendable, Equatable, Identifiable {
    var id: Int32 { pid }
    var pid: Int32
    /// The process that started this one (1, launchd, for most services).
    var ppid: Int32 = 0
    /// Percent of one core, can exceed 100 for busy multi-threaded processes.
    var cpu: Double
    /// Its memory footprint, the figure Activity Monitor shows. Nil when not measured.
    var memory: UInt64?
    var uid: UInt32
    var name: String
    /// The executable's path, from the kernel. Nil when the process is gone or the system won't say.
    var path: String?
    /// When the process started (mach time). Only for this account's processes; Quit checks it again so a
    /// process ID reused by a new process is never stopped.
    var startTime: UInt64?
    /// Energy used since the last sample, in watts. Only for this account's processes on Macs that measure it
    /// (Apple silicon); nil on the first sample.
    var energyWatts: Double?
    /// Wi-Fi and wired traffic since the last sample, in bytes a second (from `nettop`). Nil when not measured.
    var netDown: Double?
    var netUp: Double?
}

/// What macOS says of the battery's wear.
struct BatteryHealth: Sendable, Equatable {
    var maximumCapacity: Int?
    var condition: String?
}

/// Bytes a process has sent and received over its open connections, from one `nettop` reading.
struct NetCounters: Sendable, Equatable {
    var bytesIn: UInt64
    var bytesOut: UInt64
}

/// One process's energy counter at a moment (`time` is system uptime in seconds).
struct EnergyMark: Sendable, Equatable {
    var start: UInt64
    var nanojoules: UInt64
    var time: TimeInterval
}

struct HistoryPoint: Sendable, Identifiable, Equatable {
    var id: Date { date }
    var date: Date
    var value: Double
}

// MARK: - Pure helpers

enum MonitorMath {
    /// Activity Monitor's memory figures from `vm_statistics64` page counts. Used is what's neither free nor a cached
    /// file, so it's a little more than app, wired and compressed memory together: it also counts what macOS sets aside
    /// at startup. `freePages` includes the speculative ones (files read ahead), which count as used.
    static func memoryBreakdown(total: UInt64, pageSize: UInt64, freePages: UInt64, speculativePages: UInt64,
                                internalPages: UInt64, purgeablePages: UInt64,
                                externalPages: UInt64, wiredPages: UInt64, compressorPages: UInt64)
        -> (used: UInt64, app: UInt64, wired: UInt64, compressed: UInt64, cached: UInt64, free: UInt64) {
        let app = (internalPages > purgeablePages ? internalPages - purgeablePages : 0) * pageSize
        let wired = wiredPages * pageSize
        let compressed = compressorPages * pageSize
        let cached = (externalPages + purgeablePages) * pageSize
        let unused = ((freePages > speculativePages ? freePages - speculativePages : 0) + externalPages) * pageSize
        let used = total > unused ? total - unused : 0
        return (used, app, wired, compressed, cached, total - used)
    }

    /// CPU load between two tick samples. Nil when the core count changed or no time passed.
    static func cpuLoad(previous: [CoreTicks], current: [CoreTicks]) -> CPULoad? {
        guard !previous.isEmpty, previous.count == current.count else { return nil }
        var user = 0.0, system = 0.0, idle = 0.0
        var perCore: [Double] = []
        perCore.reserveCapacity(current.count)
        for (p, c) in zip(previous, current) {
            let u = Double(c.user &- p.user) + Double(c.nice &- p.nice)
            let s = Double(c.system &- p.system)
            let i = Double(c.idle &- p.idle)
            let t = u + s + i
            perCore.append(t > 0 ? (u + s) / t : 0)
            user += u; system += s; idle += i
        }
        let total = user + system + idle
        guard total > 0 else { return nil }
        return CPULoad(user: user / total, system: system / total, idle: idle / total, perCore: perCore)
    }

    /// Bytes per second between two 64-bit counters. Nil after a counter reset or with no elapsed time.
    static func rate(previous: UInt64, current: UInt64, seconds: Double) -> Double? {
        guard seconds > 0, current >= previous else { return nil }
        return Double(current - previous) / seconds
    }

    /// Watts between two energy readings of one process. Nil on the first reading, when the process ID now
    /// belongs to a different process (another start time), after a counter reset or with no elapsed time.
    static func watts(previous: EnergyMark?, current: EnergyMark) -> Double? {
        guard let p = previous, p.start == current.start, current.nanojoules >= p.nanojoules,
              current.time > p.time else { return nil }
        return Double(current.nanojoules - p.nanojoules) / 1e9 / (current.time - p.time)
    }

    /// The header `nettop -P -L 1 -n -x -J bytes_in,bytes_out` prints. Any other first line means its output
    /// changed, and nothing is read.
    static let nettopHeader = ",bytes_in,bytes_out,"

    /// Parses that output: `<name>.<pid>,<in>,<out>,` a line. The name is the process's own and could hold
    /// commas or line breaks, so only the end of a line is read: the process ID after the name's last dot and
    /// the two numbers. A row counts only when the kernel's name for that process ID starts with the printed
    /// name, and a process ID listed twice is dropped altogether, so a name can't fake another process's row.
    static func parseNettop(_ text: String, name: (Int32) -> String?) -> [Int32: NetCounters]? {
        let lines = text.split(whereSeparator: \.isNewline)
        guard lines.first.map(String.init) == nettopHeader else { return nil }
        var out: [Int32: NetCounters] = [:]
        var seen: [Int32: Int] = [:]
        for line in lines.dropFirst() {
            guard line.hasSuffix(",") else { continue }
            let fields = line.dropLast().split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 3, let bytesOut = UInt64(fields[fields.count - 1]),
                  let bytesIn = UInt64(fields[fields.count - 2]) else { continue }
            let label = fields[..<(fields.count - 2)].joined(separator: ",")
            guard let dot = label.lastIndex(of: "."), let pid = Int32(label[label.index(after: dot)...]), pid > 0
            else { continue }
            seen[pid, default: 0] += 1
            let printed = String(label[..<dot])
            guard !printed.isEmpty, let real = name(pid), real.hasPrefix(printed) else { continue }
            out[pid] = NetCounters(bytesIn: bytesIn, bytesOut: bytesOut)
        }
        return out.filter { seen[$0.key] == 1 }
    }

    /// Bytes a second between two readings of one process. A counter that went down (connections closed since)
    /// counts as nothing for that reading.
    static func netRate(previous: UInt64, current: UInt64, seconds: Double) -> Double {
        guard seconds > 0, current >= previous else { return 0 }
        return Double(current - previous) / seconds
    }

    /// The processor's temperature from the controller's figure. Nil for anything no working processor has.
    static func cpuHeat(_ celsius: Double) -> CPUHeat? {
        guard celsius > 5, celsius < 130 else { return nil } // false for NAN too
        return celsius == 40 ? .under40 : .degrees(celsius)
    }

    /// The processor's temperature, the average around the chip (names containing "tdie") and the battery gas gauge.
    /// Ignores implausible values.
    static func summarizeTemperatures(_ sensors: [String: Double], cpu: Double = .nan,
                                      heat: ProcessInfo.ThermalState = .nominal) -> TemperatureSummary {
        let plausible = sensors.filter { $0.value > 5 && $0.value < 130 }
        let dies = plausible.filter { $0.key.lowercased().contains("tdie") }.map(\.value)
        let battery = plausible.first { $0.key.lowercased().contains("gas gauge") }?.value
        return TemperatureSummary(cpu: cpuHeat(cpu), chip: dies.isEmpty ? nil : dies.reduce(0, +) / Double(dies.count),
                                  battery: battery, heat: heat)
    }

    /// macOS's battery figures from `system_profiler -json SPPowerDataType`. The percentage is written the way the
    /// language does ("98%", "%98", "98 %"), so only its digits are read.
    static func parseBatteryHealth(_ json: Data) -> BatteryHealth? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let sections = root["SPPowerDataType"] as? [[String: Any]],
              let info = sections.lazy.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first
        else { return nil }
        let digits = (info["sppower_battery_health_maximum_capacity"] as? String)?.compactMap(\.wholeNumberValue) ?? []
        let percent = digits.count <= 3 ? digits.reduce(0) { $0 * 10 + $1 } : 0
        return BatteryHealth(maximumCapacity: (1...100).contains(percent) ? percent : nil,
                             condition: batteryCondition(info["sppower_battery_health"] as? String))
    }

    /// The words System Settings uses for macOS's battery states. Nil for one it doesn't know, never a guess.
    static func batteryCondition(_ state: String?) -> String? {
        switch state {
        case "Good", "Normal": "Normal"
        case "Fair", "Poor", "Check Battery", "Permanent Battery Failure", "Service Recommended": "Service recommended"
        default: nil
        }
    }

    /// Each process's memory from `top -stats pid,mem`: a line `PID MEM`, then a process ID and a size a line, such as
    /// `410  988M`. A process ID listed twice is dropped.
    static func parseTopMemory(_ text: String) -> [Int32: UInt64] {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.split(separator: " ") }
        guard let header = lines.firstIndex(of: ["PID", "MEM"]) else { return [:] }
        var out: [Int32: UInt64] = [:]
        var seen: [Int32: Int] = [:]
        for f in lines[(header + 1)...] {
            guard f.count == 2, let pid = Int32(f[0]), pid >= 0 else { continue }
            seen[pid, default: 0] += 1
            out[pid] = topBytes(f[1])
        }
        return out.filter { seen[$0.key] == 1 }
    }

    /// "988M" to bytes; `top` may end a size with + or -.
    static func topBytes(_ size: Substring) -> UInt64? {
        var s = size
        if s.last == "+" || s.last == "-" { s.removeLast() }
        guard let unit = s.last, let power = ["B", "K", "M", "G", "T"].firstIndex(of: String(unit)),
              let n = UInt64(s.dropLast()), n < 1 << 20 else { return nil }
        return n << (10 * UInt64(power))
    }

    /// Full charge capacity as % of design capacity, capped at 100. Nil if either value is missing.
    static func batteryHealthPercent(fullCharge: Int?, design: Int?) -> Int? {
        guard let f = fullCharge, let d = design, f > 0, d > 0 else { return nil }
        return min(100, Int((Double(f) / Double(d) * 100).rounded()))
    }

    /// IOKit minute values: negative means calculating, 0 or 65535 means unknown.
    static func validMinutes(_ m: Int?) -> Int? {
        guard let m, m > 0, m < 65535 else { return nil }
        return m
    }

    /// Parses `ps -Aeo pid=,ppid=,pcpu=,uid=` output (C locale): four numbers a line, nothing else. A line
    /// with anything more is dropped, and each name comes from `name` by process ID, never from the text.
    /// A process ID listed twice is dropped altogether.
    static func parseProcessList(_ text: String, name: (Int32) -> String?) -> [ProcessSample] {
        var out: [ProcessSample] = []
        var seen: [Int32: Int] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count == 4, let pid = Int32(fields[0]), pid > 0, let ppid = Int32(fields[1]),
                  let cpu = Double(fields[2]), let uid = UInt32(fields[3]) else { continue }
            seen[pid, default: 0] += 1
            guard let n = name(pid), !n.isEmpty else { continue }
            out.append(ProcessSample(pid: pid, ppid: ppid, cpu: cpu, uid: uid, name: n))
        }
        return out.filter { seen[$0.pid] == 1 }
    }

    /// "3 d 4 h", "5 h 12 min", "8 min".
    static func durationText(seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        let d = s / 86_400, h = (s % 86_400) / 3600, m = (s % 3600) / 60
        if d > 0 { return "\(d) d \(h) h" }
        if h > 0 { return "\(h) h \(m) min" }
        return "\(m) min"
    }

    /// "2:05" style hours and minutes.
    static func hoursMinutes(_ minutes: Int) -> String {
        "\(minutes / 60):" + String(format: "%02d", minutes % 60)
    }

    /// A rough Wi-Fi signal label from RSSI in dBm.
    static func signalQuality(rssi: Int) -> String {
        switch rssi {
        case (-55)...: return "Excellent"
        case (-67)...: return "Good"
        case (-75)...: return "Fair"
        default: return "Weak"
        }
    }

    /// Appends and keeps the newest `limit` points.
    static func appending(_ history: [HistoryPoint], _ point: HistoryPoint, limit: Int) -> [HistoryPoint] {
        var h = history
        h.append(point)
        if h.count > limit { h.removeFirst(h.count - limit) }
        return h
    }
}

// MARK: - Overall health

enum HealthLevel: Sendable, Equatable {
    case good, busy, attention, lowBattery
}

struct HealthSummary: Sendable, Equatable {
    var level: HealthLevel
    var title: String
    var subtitle: String

    static func evaluate(memory: MemorySnapshot?, cpu: CPULoad?, startup: VolumeInfo?,
                         battery: BatterySnapshot?, isHot: Bool) -> HealthSummary {
        var issues: [String] = []
        if let memory, memory.pressure == .critical { issues.append("memory is very tight") }
        if let startup, startup.total > 0 {
            let freeFraction = Double(startup.free) / Double(startup.total)
            if freeFraction < 0.05 || startup.free < 5_000_000_000 { issues.append("your disk is almost full") }
        }
        if isHot { issues.append("it's running hot") }
        if !issues.isEmpty {
            let text = issues.joined(separator: ", ")
            return HealthSummary(level: .attention, title: "Your Mac needs a hand",
                                 subtitle: text.prefix(1).uppercased() + text.dropFirst() + ".")
        }
        if let battery, battery.state == .onBattery, battery.percent <= 15 {
            return HealthSummary(level: .lowBattery, title: "Battery is getting low",
                                 subtitle: "\(battery.percent)% left. Time for a snack?")
        }
        if let memory, memory.pressure == .warning {
            return HealthSummary(level: .busy, title: "Your Mac is busy",
                                 subtitle: "Memory is getting full. Quitting an app or two would help.")
        }
        if let cpu, cpu.total >= 0.8 {
            return HealthSummary(level: .busy, title: "Your Mac is working hard",
                                 subtitle: "The processor is busy right now.")
        }
        return HealthSummary(level: .good, title: "Your Mac is doing fine",
                             subtitle: "Everything looks calm and comfy.")
    }
}
