import Foundation
import Observation

// MARK: - What is kept

/// One app's use over one period. Short keys keep the saved file small.
struct AppUsage: Codable, Equatable, Sendable {
    /// The app's bundle folder, or "p:<name>" for a process outside any app.
    var key: String
    var name: String
    /// Average and highest processor use, in % of one core.
    var cpu: Double
    var cpuPeak: Double
    /// Average and highest memory, in bytes.
    var memory: Double
    var memoryPeak: Double
    /// Energy used, in joules (this account's processes, on Macs that measure it).
    var energy: Double
    /// Wi-Fi and wired bytes received and sent.
    var netIn: Double
    var netOut: Double

    enum CodingKeys: String, CodingKey {
        case key = "k", name = "n", cpu = "c", cpuPeak = "cp", memory = "m", memoryPeak = "mp", energy = "e",
             netIn = "i", netOut = "o"
    }
}

/// The whole Mac's use over one period, with the apps that used the most.
struct UsagePeriod: Codable, Equatable, Sendable {
    var start: Date
    var seconds: Double
    /// Processor load, 0...1 of all cores.
    var cpu: Double?
    /// Memory in use, bytes.
    var memory: Double?
    /// Battery charge at the end, and the power drawn (negative while running on battery).
    var battery: Int?
    var watts: Double?
    /// Wi-Fi and wired bytes over the whole Mac.
    var netIn: Double
    var netOut: Double
    var apps: [AppUsage]

    var end: Date { start.addingTimeInterval(seconds) }

    enum CodingKeys: String, CodingKey {
        case start = "t", seconds = "s", cpu = "c", memory = "m", battery = "b", watts = "w", netIn = "i",
             netOut = "o", apps = "a"
    }
}

enum UsageMetric: CaseIterable, Sendable {
    case cpu, memory, energy, network
}

// MARK: - Arithmetic

enum UsageMath {
    static let keep: TimeInterval = 24 * 3600
    /// Periods newer than this stay one minute long; older ones are merged into `bucket`-long periods.
    static let fineFor: TimeInterval = 3600
    static let bucket: TimeInterval = 300
    /// Apps kept a period: the busiest few by each measure.
    static let appsPerMeasure = 6

    /// `ps -Aeo pid=,ppid=,uid=,time=` in the C locale: three numbers and a processor time a line.
    /// Same defences as `parseProcessList`: anything more is dropped, names come from the kernel, and a
    /// process ID listed twice is dropped altogether.
    static func parseProcessTimes(_ text: String, name: (Int32) -> String?) -> [ProcessTime] {
        var out: [ProcessTime] = []
        var seen: [Int32: Int] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard f.count == 4, let pid = Int32(f[0]), pid > 0, let ppid = Int32(f[1]),
                  let uid = UInt32(f[2]), let cpu = cpuSeconds(f[3]) else { continue }
            seen[pid, default: 0] += 1
            guard let n = name(pid), !n.isEmpty else { continue }
            out.append(ProcessTime(pid: pid, ppid: ppid, uid: uid, cpuSeconds: cpu, name: n))
        }
        return out.filter { seen[$0.pid] == 1 }
    }

    /// "209:33.42" (minutes, seconds) to seconds. Nil for anything else.
    static func cpuSeconds(_ s: Substring) -> Double? {
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let m = UInt64(parts[0]), let sec = Double(parts[1]), sec >= 0, sec < 60,
              parts[1].allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        return Double(m) * 60 + sec
    }

    /// Keeps the busiest few apps by each measure.
    static func trimmed(_ apps: [AppUsage]) -> [AppUsage] {
        let measures: [(AppUsage) -> Double] = [\.cpu, \.memory, \.energy, { $0.netIn + $0.netOut }]
        var keys = Set<String>()
        for m in measures {
            for a in apps.filter({ m($0) > 0 }).sorted(by: { m($0) > m($1) }).prefix(appsPerMeasure) { keys.insert(a.key) }
        }
        return apps.filter { keys.contains($0.key) }.sorted { $0.key < $1.key }
    }

    /// One period standing for several: averages weighted by time, highs kept, amounts added up. An app missing
    /// from a period used too little to be listed then, and counts as nothing for it.
    static func merge(_ periods: [UsagePeriod]) -> UsagePeriod? {
        guard let first = periods.first else { return nil }
        if periods.count == 1 { return first }
        let total = periods.reduce(0) { $0 + $1.seconds }
        func average(_ v: (UsagePeriod) -> Double?) -> Double? {
            let known = periods.compactMap { p in v(p).map { ($0, p.seconds) } }
            let secs = known.reduce(0) { $0 + $1.1 }
            return secs > 0 ? known.reduce(0) { $0 + $1.0 * $1.1 } / secs : nil
        }
        var apps: [String: AppUsage] = [:]
        for p in periods {
            for a in p.apps {
                var m = apps[a.key] ?? AppUsage(key: a.key, name: a.name, cpu: 0, cpuPeak: 0, memory: 0, memoryPeak: 0,
                                                energy: 0, netIn: 0, netOut: 0)
                m.cpu += a.cpu * p.seconds / total
                m.memory += a.memory * p.seconds / total
                m.cpuPeak = max(m.cpuPeak, a.cpuPeak)
                m.memoryPeak = max(m.memoryPeak, a.memoryPeak)
                m.energy += a.energy
                m.netIn += a.netIn
                m.netOut += a.netOut
                apps[a.key] = m
            }
        }
        let last = periods.max { $0.start < $1.start }!
        return UsagePeriod(start: periods.map(\.start).min()!, seconds: total, cpu: average(\.cpu), memory: average(\.memory),
                           battery: last.battery, watts: average(\.watts),
                           netIn: periods.reduce(0) { $0 + $1.netIn }, netOut: periods.reduce(0) { $0 + $1.netOut },
                           apps: trimmed(Array(apps.values)))
    }

    /// Drops what is older than a day (or in the future, after a clock change) and merges what is older than
    /// an hour into five-minute periods.
    static func compacted(_ periods: [UsagePeriod], now: Date) -> [UsagePeriod] {
        let kept = periods.filter { $0.start >= now.addingTimeInterval(-keep) && $0.start <= now.addingTimeInterval(60) }
            .sorted { $0.start < $1.start }
        let fineFrom = now.addingTimeInterval(-fineFor)
        var out: [UsagePeriod] = []
        var group: [UsagePeriod] = []
        var groupSlot: Double?
        func flush() { if let m = merge(group) { out.append(m) }; group = []; groupSlot = nil }
        for p in kept {
            guard p.start < fineFrom else { flush(); out.append(p); continue }
            let slot = (p.start.timeIntervalSince1970 / bucket).rounded(.down)
            if slot != groupSlot { flush(); groupSlot = slot }
            group.append(p)
        }
        flush()
        return out
    }

    /// Whether a period read from disk is believable. A damaged or edited file must not break the windows.
    static func isPlausible(_ p: UsagePeriod, now: Date) -> Bool {
        func ok(_ v: Double?) -> Bool { v.map { $0.isFinite && $0 >= -10_000 && $0 < 1e15 } ?? true }
        guard p.seconds > 0, p.seconds <= 3600, p.start.timeIntervalSince1970.isFinite,
              p.start >= now.addingTimeInterval(-keep), p.start <= now.addingTimeInterval(60),
              ok(p.cpu), ok(p.memory), ok(p.watts), ok(p.netIn), ok(p.netOut), p.apps.count <= 200 else { return false }
        return p.apps.allSatisfy { a in
            a.key.count <= 4096 && a.name.count <= 256 &&
                [a.cpu, a.cpuPeak, a.memory, a.memoryPeak, a.energy, a.netIn, a.netOut].allSatisfy { $0.isFinite && $0 >= 0 && $0 < 1e15 }
        }
    }

    // MARK: Reading the history

    struct AppTotal: Identifiable, Equatable {
        var id: String { key }
        var key: String
        var name: String
        /// CPU and memory: average over the range; energy: joules; network: bytes.
        var value: Double
        /// CPU and memory: the highest.
        var peak: Double
    }

    static func periods(_ all: [UsagePeriod], since: Date) -> [UsagePeriod] {
        all.filter { $0.end > since }
    }

    /// Apps ranked by what they used over the periods.
    static func ranking(_ periods: [UsagePeriod], _ metric: UsageMetric) -> [AppTotal] {
        let total = periods.reduce(0) { $0 + $1.seconds }
        guard total > 0 else { return [] }
        var out: [String: AppTotal] = [:]
        for p in periods {
            for a in p.apps {
                var t = out[a.key] ?? AppTotal(key: a.key, name: a.name, value: 0, peak: 0)
                switch metric {
                case .cpu: t.value += a.cpu * p.seconds / total; t.peak = max(t.peak, a.cpuPeak)
                case .memory: t.value += a.memory * p.seconds / total; t.peak = max(t.peak, a.memoryPeak)
                case .energy: t.value += a.energy
                case .network: t.value += a.netIn + a.netOut
                }
                out[a.key] = t
            }
        }
        return out.values.filter { $0.value > 0 }.sorted { $0.value > $1.value }
    }

    /// The whole Mac's figure over the periods, in the ranking's units: CPU (% of one core) and memory as
    /// averages, energy in joules, network in bytes. Energy is known only while on battery; nil when nothing
    /// was measured.
    static func total(_ periods: [UsagePeriod], _ metric: UsageMetric, cores: Int) -> Double? {
        func average(_ v: (UsagePeriod) -> Double?) -> Double? {
            let known = periods.compactMap { p in v(p).map { ($0, p.seconds) } }
            let secs = known.reduce(0) { $0 + $1.1 }
            return secs > 0 ? known.reduce(0) { $0 + $1.0 * $1.1 } / secs : nil
        }
        switch metric {
        case .cpu: return average(\.cpu).map { $0 * Double(cores) * 100 }
        case .memory: return average(\.memory)
        case .energy:
            // Apps are measured plugged in too, so the Mac's total only compares when it ran on battery throughout.
            guard !periods.isEmpty, periods.allSatisfy({ ($0.watts ?? 0) < 0 }) else { return nil }
            return periods.reduce(0) { $0 - $1.watts! * $1.seconds }
        case .network: return periods.isEmpty ? nil : periods.reduce(0) { $0 + $1.netIn + $1.netOut }
        }
    }

    /// What the listed apps don't account for: the ones too small to keep, what macOS sets aside and, for energy,
    /// other accounts' processes. Never below zero, so the rows never add up past the total (memory shared between apps is counted in each).
    static func other(total: Double?, listed: [AppTotal]) -> Double? {
        guard let total else { return nil }
        return max(0, total - listed.reduce(0) { $0 + $1.value })
    }

    /// The whole Mac's figure in each period, or one app's: CPU in % of one core, memory in bytes, energy in
    /// watts, network in bytes a second.
    static func series(_ periods: [UsagePeriod], _ metric: UsageMetric, app: String? = nil, cores: Int) -> [HistoryPoint] {
        periods.compactMap { p in
            let value: Double?
            if let app {
                let a = p.apps.first { $0.key == app }
                switch metric {
                case .cpu: value = a?.cpu ?? 0
                case .memory: value = a?.memory ?? 0
                case .energy: value = (a?.energy ?? 0) / p.seconds
                case .network: value = ((a?.netIn ?? 0) + (a?.netOut ?? 0)) / p.seconds
                }
            } else {
                switch metric {
                case .cpu: value = p.cpu.map { $0 * Double(cores) * 100 }
                case .memory: value = p.memory
                // Only while on battery: a plugged-in period has no draw to show, not a draw of zero.
                case .energy: value = p.watts.flatMap { $0 < 0 ? -$0 : nil }
                case .network: value = (p.netIn + p.netOut) / p.seconds
                }
            }
            return value.map { HistoryPoint(date: p.end, value: $0) }
        }
    }
}

/// One process's figures in a background reading.
struct ProcessTime: Sendable, Equatable {
    var pid: Int32
    var ppid: Int32
    /// Its memory footprint, as in `ProcessSample`. Nil when not measured.
    var memory: UInt64?
    var uid: UInt32
    var cpuSeconds: Double
    var name: String
}

// MARK: - Saved file

/// The history file in `directory`. Each run writes `usage-<time>.json`; after the file is cleaned away the next
/// save starts a new name, so putting the old one back never collides with it.
struct UsageHistoryStore: Sendable {
    let directory: URL
    static let maxBytes = 8 * 1024 * 1024

    static var standard: UsageHistoryStore {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Dustbunny/Usage History")
        return UsageHistoryStore(directory: dir)
    }

    /// A file named for `now` in milliseconds, never `after` (the file just cleaned away).
    func newFile(now: Date, after old: URL? = nil) -> URL {
        var ms = Int64(now.timeIntervalSince1970 * 1000)
        var url = directory.appendingPathComponent("usage-\(ms).json")
        while url.lastPathComponent == old?.lastPathComponent {
            ms += 1
            url = directory.appendingPathComponent("usage-\(ms).json")
        }
        return url
    }

    /// The newest readable history file and its periods. A damaged, oversized or unreadable file counts as none.
    func load(now: Date) -> (file: URL, periods: [UsagePeriod])? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let files = names.filter { $0.hasPrefix("usage-") && $0.hasSuffix(".json") }.sorted().reversed()
        for name in files {
            let url = directory.appendingPathComponent(name)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  (values.fileSize ?? .max) <= Self.maxBytes,
                  let data = try? Data(contentsOf: url),
                  let periods = try? JSONDecoder().decode([UsagePeriod].self, from: data) else { continue }
            return (url, UsageMath.compacted(periods.filter { UsageMath.isPlausible($0, now: now) }, now: now))
        }
        return nil
    }

    func save(_ periods: [UsagePeriod], to file: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(periods) else { return }
        try? data.write(to: file, options: .atomic)
    }
}

// MARK: - Recording

/// Takes one quiet reading a minute in the background and keeps a day of history: the Mac's totals and the
/// apps that used the most. Started only by the app itself (never by tests or the command line), and only
/// while the setting is on. All its state lives on its own queue.
final class UsageRecorder: @unchecked Sendable {
    static let enabledKey = "recordUsageHistory"
    static let interval: TimeInterval = 60
    static let saveEvery = 10

    private let queue = DispatchQueue(label: "dustbunny.usage-history", qos: .background)
    private let store: UsageHistoryStore
    private let publish: @Sendable ([UsagePeriod]) -> Void
    // Only touched on `queue`.
    private var timer: DispatchSourceTimer?
    private var periods: [UsagePeriod] = []
    private var file: URL?
    private var wroteFile = false
    private var ticksSinceSave = 0
    private var last: Baseline?
    private let network = NetworkUsageReader()
    /// Quitting waits for a reading that has begun, so `top` gets little time here.
    private let otherMemory = OtherMemoryReader(limit: 3)

    struct Baseline {
        var time: TimeInterval
        var ticks: [CoreTicks]
        var netIn: UInt64
        var netOut: UInt64
        /// By process ID, with the name and path that make it the same process next time.
        var processes: [Int32: (name: String, path: String?, cpu: Double, start: UInt64?, energy: UInt64?)]
    }

    init(store: UsageHistoryStore, publish: @escaping @Sendable ([UsagePeriod]) -> Void) {
        self.store = store
        self.publish = publish
    }

    /// Reads the saved history once. On `queue`.
    private func prepare() {
        guard file == nil else { return }
        let now = Date()
        if let loaded = store.load(now: now) {
            (file, periods) = (loaded.file, loaded.periods)
            wroteFile = true
        } else {
            file = store.newFile(now: now)
        }
        publish(periods)
    }

    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            prepare()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 2, repeating: Self.interval, leeway: .seconds(15))
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.resume()
        }
    }

    /// Stops reading and saves. History already kept stays on screen.
    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            last = nil
            network.reset()
            save()
        }
    }

    func clear() {
        queue.sync {
            prepare()
            periods = []
            save()
            publish([])
        }
    }

    private func tick() {
        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        guard let reading = Self.read(network: network, otherMemory: otherMemory) else { return }
        defer { last = reading.baseline(time: uptime) }
        // The first reading, or one after the Mac slept, only sets where the next one starts.
        guard let prev = last, uptime - prev.time > 5, uptime - prev.time < Self.interval * 2.5 else { return }
        periods.append(reading.period(since: prev, seconds: uptime - prev.time, end: now))
        periods = UsageMath.compacted(periods, now: now)
        publish(periods)
        ticksSinceSave += 1
        if ticksSinceSave >= Self.saveEvery { save() }
    }

    private func save() {
        ticksSinceSave = 0
        guard let current = file else { return }
        // The file was cleaned away (moved to the Trash) since the last save: what was in it goes too, and a new
        // file is started, so the old one can be put back next to it.
        if wroteFile, !FileManager.default.fileExists(atPath: current.path) {
            periods = []
            file = store.newFile(now: Date(), after: current)
            wroteFile = false
            publish(periods)
            return
        }
        store.save(periods, to: current)
        wroteFile = true
    }

    // MARK: One reading

    struct Reading {
        var ticks: [CoreTicks]
        var memory: Double?
        var battery: BatterySnapshot?
        var netIn: UInt64
        var netOut: UInt64
        var processes: [(p: ProcessTime, path: String?, start: UInt64?, energy: UInt64?)]
        var netRates: [Int32: (down: Double, up: Double)]

        func baseline(time: TimeInterval) -> Baseline {
            var procs: [Int32: (name: String, path: String?, cpu: Double, start: UInt64?, energy: UInt64?)] = [:]
            for r in processes { procs[r.p.pid] = (r.p.name, r.path, r.p.cpuSeconds, r.start, r.energy) }
            return Baseline(time: time, ticks: ticks, netIn: netIn, netOut: netOut, processes: procs)
        }

        func period(since prev: Baseline, seconds: Double, end: Date) -> UsagePeriod {
            var apps: [String: AppUsage] = [:]
            for r in processes {
                let p = r.p
                let before = prev.processes[p.pid]
                let same = before.map { $0.name == p.name && $0.path == r.path && $0.start == r.start } ?? false
                let cpu = same ? max(0, p.cpuSeconds - before!.cpu) / seconds * 100 : 0
                var joules = 0.0
                if same, let e = r.energy, let e0 = before!.energy, e >= e0 { joules = Double(e - e0) / 1e9 }
                let net = netRates[p.pid].map { ($0.down * seconds, $0.up * seconds) } ?? (0, 0)
                let (key, name) = UsageRecorder.appKey(path: r.path, name: p.name)
                var a = apps[key] ?? AppUsage(key: key, name: name, cpu: 0, cpuPeak: 0, memory: 0, memoryPeak: 0,
                                              energy: 0, netIn: 0, netOut: 0)
                a.cpu += cpu
                a.memory += Double(p.memory ?? 0)
                a.energy += joules
                a.netIn += net.0
                a.netOut += net.1
                apps[key] = a
            }
            let list = apps.values.map { a -> AppUsage in
                var a = a
                a.cpuPeak = a.cpu
                a.memoryPeak = a.memory
                return a
            }
            let load = MonitorMath.cpuLoad(previous: prev.ticks, current: ticks)
            return UsagePeriod(start: end.addingTimeInterval(-seconds), seconds: seconds,
                               cpu: load.map { 1 - $0.idle }, memory: memory,
                               battery: battery?.percent, watts: battery?.powerWatts,
                               netIn: Double(netIn >= prev.netIn ? netIn - prev.netIn : 0),
                               netOut: Double(netOut >= prev.netOut ? netOut - prev.netOut : 0),
                               apps: UsageMath.trimmed(list))
        }
    }

    /// An app's bundle names its processes; anything else is named by its program.
    static func appKey(path: String?, name: String) -> (key: String, name: String) {
        if let path, !ProcessPaths.isSystem(path), let bundle = ProcessPaths.outermostApp(path) {
            return (bundle, TopProcessList.Lookup.bundleName(bundle))
        }
        return ("p:" + name, name)
    }

    static func read(network: NetworkUsageReader, otherMemory: OtherMemoryReader) -> Reading? {
        guard let text = runPS() else { return nil }
        let me = getuid()
        // Every 10 minutes is enough for macOS's own services, and keeps this reading cheap.
        let others = otherMemory.read(maxAge: 600)
        let procs = UsageMath.parseProcessTimes(text, name: ProcessReader.processName).map { p in
            var p = p
            let u = p.uid == me ? ProcessReader.usage(p.pid) : nil
            p.memory = u?.footprint ?? others[p.pid].flatMap { $0.name == p.name ? $0.bytes : nil }
            return (p: p, path: ProcessReader.path(p.pid), start: u?.start, energy: u?.nanojoules)
        }
        let counters = NetworkReader.counters()
        return Reading(ticks: CPUReader.ticks(), memory: MemoryReader.read().map { Double($0.used) },
                       battery: BatteryReader.read(), netIn: counters.inBytes, netOut: counters.outBytes,
                       processes: procs, netRates: network.read())
    }

    private static func runPS() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-Aeo", "pid=,ppid=,uid=,time="]
        p.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - For the windows

/// The history the windows show, updated once a minute by the recorder.
@MainActor @Observable
final class UsageHistoryModel {
    static let shared = UsageHistoryModel()
    private(set) var periods: [UsagePeriod] = []
    @ObservationIgnored private var recorder: UsageRecorder?
    @ObservationIgnored private var observing = false
    @ObservationIgnored private var recording = false

    func set(_ p: [UsagePeriod]) { periods = p }

    /// Starts or stops recording to match the settings. Called by the app at launch; after that it follows
    /// the settings by itself.
    func update(defaults: UserDefaults = .standard) {
        if !observing {
            observing = true
            NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { UsageHistoryModel.shared.update() }
            }
        }
        let on = (defaults.object(forKey: UsageRecorder.enabledKey) as? Bool ?? true)
            && (defaults.object(forKey: "showMenuBarMonitor") as? Bool ?? true)
        // Settings change often (window sizes, other switches); act only when this one flips.
        guard on != recording else { return }
        recording = on
        if on {
            if recorder == nil {
                recorder = UsageRecorder(store: .standard) { p in
                    Task { @MainActor in UsageHistoryModel.shared.set(p) }
                }
            }
            recorder?.start()
        } else {
            recorder?.stop()
        }
    }

    func saveOnQuit() { recorder?.stop() }

    /// Empties the history, saved file included, whether or not it is recording.
    func clear() {
        if recorder == nil {
            recorder = UsageRecorder(store: .standard) { p in Task { @MainActor in UsageHistoryModel.shared.set(p) } }
        }
        recorder?.clear()
    }
}
