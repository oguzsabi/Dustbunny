import AppKit
import SwiftUI
import Observation

/// Shared sampler for the menu bar monitor. It polls every 2 seconds while the popover or a detail
/// window is on screen: each visible view registers its window (see `MonitorVisibility`). With no window
/// open it only keeps the figures next to the menu bar icon fresh: it reads just those figures, each at its
/// own pace, redraws nothing but the menu bar, and stops entirely when no figure is shown.
@MainActor @Observable
final class MonitorSampler {
    static let shared = MonitorSampler()

    struct Features: OptionSet, Sendable {
        let rawValue: Int
        static let processes = Features(rawValue: 1 << 0)
        static let volumes = Features(rawValue: 1 << 1)
        static let addresses = Features(rawValue: 1 << 2)
        /// The memory of other accounts' processes too, macOS's own among them (with `.processes`).
        static let memoryOfAll = Features(rawValue: 1 << 3)
        /// Each process's network traffic (with `.processes`).
        static let networkByApp = Features(rawValue: 1 << 4)
    }

    /// What one pass reads. A pass for an open window reads everything; a pass for the menu bar alone reads
    /// only the figures shown there that are due (`MenuBarMetric.due`).
    struct Reads: OptionSet, Sendable {
        let rawValue: Int
        static let cpu = Reads(rawValue: 1 << 0)
        static let memory = Reads(rawValue: 1 << 1)
        static let battery = Reads(rawValue: 1 << 2)
        static let network = Reads(rawValue: 1 << 3)
        static let startup = Reads(rawValue: 1 << 4)
        static let temperatures = Reads(rawValue: 1 << 5)
        static let all: Reads = [.cpu, .memory, .battery, .network, .startup, .temperatures]
    }

    /// Every reading the views show.
    struct Readings {
        var memory: MemorySnapshot?
        var cpu: CPUSnapshot?
        var temperatures = TemperatureSummary.empty
        var battery: BatterySnapshot?
        var network: NetworkSnapshot?
        var startup: VolumeInfo?
        var volumes: [VolumeInfo] = []
        var processes: [ProcessSample] = []
        var memoryHistory: [HistoryPoint] = []
        var cpuHistory: [HistoryPoint] = []
        var downHistory: [HistoryPoint] = []
        var upHistory: [HistoryPoint] = []
    }

    static let interval: Duration = .seconds(2)
    static let historyLimit = 90

    /// The readings live outside observation. Views see them through `revision`, which only moves for a pass
    /// taken while a monitor window is on screen, so a pass for the menu bar alone redraws no window: not a
    /// closed one SwiftUI keeps, a hidden popover or a window behind others.
    @ObservationIgnored private var data = Readings()
    private var revision = 0

    var memory: MemorySnapshot? { seen(data.memory) }
    var cpu: CPUSnapshot? { seen(data.cpu) }
    var temperatures: TemperatureSummary { seen(data.temperatures) }
    var battery: BatterySnapshot? { seen(data.battery) }
    var network: NetworkSnapshot? { seen(data.network) }
    var startup: VolumeInfo? { seen(data.startup) }
    var volumes: [VolumeInfo] { seen(data.volumes) }
    var processes: [ProcessSample] { seen(data.processes) }
    var memoryHistory: [HistoryPoint] { seen(data.memoryHistory) }
    var cpuHistory: [HistoryPoint] { seen(data.cpuHistory) }
    var downHistory: [HistoryPoint] { seen(data.downHistory) }
    var upHistory: [HistoryPoint] { seen(data.upHistory) }

    private func seen<T>(_ value: T) -> T {
        _ = revision
        return value
    }

    /// The text of each figure shown in the menu bar. Set only when a text changes, so the menu bar item
    /// (drawn again on every display) redraws only then.
    private(set) var menuBarFigures: [MenuBarMetric: String] = [:]
    /// Set once at launch; the battery card and window are hidden when false.
    let hasBattery: Bool

    @ObservationIgnored private var clients: [String: Client] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastSample: Date?
    /// The figures shown in the menu bar, and when each was last read.
    @ObservationIgnored private var shown: [MenuBarMetric] = []
    @ObservationIgnored private var lastRead: [MenuBarMetric: Date] = [:]
    /// Whether the running loop is serving an open window (fast) or only the menu bar (slow).
    @ObservationIgnored private var loopServesWindows = false
    @ObservationIgnored private let engine: SamplingEngine?

    private final class Client {
        weak var window: NSWindow?
        let owner: ObjectIdentifier
        var features: Features
        init(window: NSWindow?, owner: ObjectIdentifier, features: Features) {
            self.window = window
            self.owner = owner
            self.features = features
        }
    }

    private init() {
        engine = SamplingEngine()
        data.startup = StorageReader.startup()
        let b = BatteryReader.read()
        data.battery = b
        hasBattery = b != nil
        shown = MenuBarMetric.active
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuBarSettingChanged() }
        }
        updateMenuBar()
        refresh()
    }

    /// A sampler that never reads or starts a loop, for tests: feed it with `apply`.
    init(testingShown shown: [MenuBarMetric], hasBattery: Bool = false) {
        engine = nil
        self.hasBattery = hasBattery
        self.shown = shown
    }

    private func menuBarSettingChanged() {
        let now = MenuBarMetric.active
        guard now != shown else { return }
        let restart = MenuBarMetric.interval(for: now) != MenuBarMetric.interval(for: shown)
        shown = now
        updateMenuBar()
        if restart {
            stop()
            refresh()
        }
    }

    var summary: HealthSummary {
        HealthSummary.evaluate(memory: memory, cpu: cpu?.load, startup: startup, battery: battery,
                               isHot: temperatures.isHot)
    }

    // MARK: Visibility

    /// `owner` is the registering view, so a view being torn down can't remove a newer view's
    /// registration under the same token.
    func attach(_ token: String, window: NSWindow?, owner: AnyObject, features: Features) {
        clients[token] = Client(window: window, owner: ObjectIdentifier(owner), features: features)
        refresh()
    }

    func detach(_ token: String, owner: AnyObject) {
        guard clients[token]?.owner == ObjectIdentifier(owner) else { return }
        clients[token] = nil
        refresh()
    }

    /// Re-checks which registered windows are visible, starting, stopping or switching the loop.
    func refresh() {
        guard let m = mode() else {
            stop()
            return
        }
        if loop == nil || m.windows != loopServesWindows {
            stop()
            start(forWindows: m.windows)
        }
    }

    /// Cheap one-off refresh of the free space, for the popover as it opens.
    func refreshStartupVolume() {
        data.startup = StorageReader.startup()
        lastRead[.freeSpace] = Date()
        updateMenuBar()
        revision &+= 1
    }

    private func mode() -> (features: Features, interval: Duration, windows: Bool)? {
        var any = false
        var features: Features = []
        for client in clients.values {
            guard let w = client.window, w.isVisible, w.occlusionState.contains(.visible) else { continue }
            any = true
            features.formUnion(client.features)
        }
        if any { return (features, Self.interval, true) }
        if let i = MenuBarMetric.interval(for: shown) { return ([], i, false) }
        return nil
    }

    private func start(forWindows: Bool) {
        guard let engine else { return }
        generation += 1
        let gen = generation
        loopServesWindows = forWindows
        // After a pause the charts would stretch across the gap, so start them fresh.
        if let last = lastSample, Date().timeIntervalSince(last) > 10 {
            data.memoryHistory = []; data.cpuHistory = []; data.downHistory = []; data.upHistory = []
        }
        lastRead = [:]
        loop = Task { [weak self] in
            var first = true
            while !Task.isCancelled {
                guard let self, let m = self.mode(), m.windows == forWindows else { break }
                let now = Date()
                let reads: Reads
                if m.windows {
                    reads = .all
                } else {
                    let due = MenuBarMetric.due(self.shown, lastRead: self.lastRead, now: now)
                    for metric in due { self.lastRead[metric] = now }
                    reads = MenuBarMetric.reads(due)
                }
                // The first pass only sets fresh CPU and network baselines (rates over the whole
                // pause would be meaningless), so the second comes quickly.
                let r = await engine.sample(m.features, reads: reads, resetBaselines: first)
                self.apply(r, at: Date(), publish: m.windows)
                // The menu bar can wait a little, so the system can wake us together with other work.
                try? await Task.sleep(for: first ? .milliseconds(500) : m.interval,
                                      tolerance: m.windows ? .milliseconds(100) : .seconds(1))
                first = false
            }
            if let self, self.generation == gen { self.loop = nil }
        }
    }

    private func stop() {
        loop?.cancel()
        loop = nil
        generation += 1
    }

    // MARK: Sampling

    /// Takes in one pass. `publish` is false for a pass taken only for the menu bar: windows aren't told.
    func apply(_ r: SamplingEngine.Result, at now: Date, publish: Bool) {
        lastSample = now
        if let m = r.memory {
            data.memory = m
            data.memoryHistory = MonitorMath.appending(data.memoryHistory, HistoryPoint(date: now, value: m.usedFraction), limit: Self.historyLimit)
        }
        if var c = r.cpu {
            let load = c.load
            if c.load == nil { c.load = data.cpu?.load } // keep the last figure for the half second a fresh baseline takes
            data.cpu = c
            if let load {
                data.cpuHistory = MonitorMath.appending(data.cpuHistory, HistoryPoint(date: now, value: load.total), limit: Self.historyLimit)
            }
        }
        if let t = r.temperatures { data.temperatures = t }
        if r.reads.contains(.battery) { data.battery = r.battery }
        if var n = r.network {
            let fresh = (down: n.downRate, up: n.upRate)
            if n.downRate == nil, n.upRate == nil, let old = data.network {
                n.downRate = old.downRate
                n.upRate = old.upRate
            }
            data.network = n
            if let down = fresh.down, let up = fresh.up {
                data.downHistory = MonitorMath.appending(data.downHistory, HistoryPoint(date: now, value: down), limit: Self.historyLimit)
                data.upHistory = MonitorMath.appending(data.upHistory, HistoryPoint(date: now, value: up), limit: Self.historyLimit)
            }
        }
        if let s = r.startup { data.startup = s }
        if let v = r.volumes { data.volumes = v }
        if let p = r.processes { data.processes = p }
        updateMenuBar()
        if publish { revision &+= 1 }
    }

    private func updateMenuBar() {
        var figures: [MenuBarMetric: String] = [:]
        for m in shown {
            if let text = MenuBarMetric.figure(m, data) { figures[m] = text }
        }
        if figures != menuBarFigures { menuBarFigures = figures }
    }
}

extension MenuBarMetric {
    /// Rates (CPU load, download speed) are differences between two readings, so they are read on every pass
    /// of the loop, which runs at their pace; the others when their own interval has passed.
    static func due(_ shown: [MenuBarMetric], lastRead: [MenuBarMetric: Date], now: Date) -> [MenuBarMetric] {
        shown.filter { m in
            guard !m.isRate, let last = lastRead[m] else { return true }
            let c = m.interval.components
            let seconds = Double(c.seconds) + Double(c.attoseconds) / 1e18
            // Half a second early is fine: the loop's own wake-ups may drift that much.
            return now.timeIntervalSince(last) >= seconds - 0.5
        }
    }

    var isRate: Bool { self == .cpu || self == .network }

    static func reads(_ metrics: [MenuBarMetric]) -> MonitorSampler.Reads {
        var r: MonitorSampler.Reads = []
        for m in metrics {
            switch m {
            case .freeSpace: r.insert(.startup)
            case .cpu: r.insert(.cpu)
            case .memory: r.insert(.memory)
            case .network: r.insert(.network)
            case .battery: r.insert(.battery)
            }
        }
        return r
    }

    /// The menu bar text for this figure, nil until it has been read.
    static func figure(_ metric: MenuBarMetric, _ d: MonitorSampler.Readings) -> String? {
        switch metric {
        case .freeSpace:
            return d.startup.map { MonitorFormat.compactBytes($0.free) }
        case .cpu:
            return d.cpu?.load.map { "CPU " + MonitorFormat.percent($0.total) }
        case .memory:
            return d.memory.map { "Mem " + MonitorFormat.percent($0.usedFraction) }
        case .network:
            return d.network?.downRate.map { "↓ " + MonitorFormat.rate($0) }
        case .battery:
            return d.battery.map { b in (b.state == .charging ? "⚡︎" : "") + "\(b.percent)%" }
        }
    }
}

/// Does the reading on a private serial queue so slow calls (ps, sensors, IOKit) never block the UI.
final class SamplingEngine: @unchecked Sendable {
    /// One pass. Each reading is nil when it wasn't asked for (`reads`); `battery` is also nil on a Mac
    /// without one, so look at `reads` for that.
    struct Result: Sendable {
        var reads: MonitorSampler.Reads = []
        var memory: MemorySnapshot?
        var cpu: CPUSnapshot?
        var temperatures: TemperatureSummary?
        var battery: BatterySnapshot?
        var network: NetworkSnapshot?
        var startup: VolumeInfo?
        var volumes: [VolumeInfo]?
        var processes: [ProcessSample]?
    }

    private let queue = DispatchQueue(label: "dustbunny.monitor.sampler", qos: .utility)
    // Only touched on `queue`.
    private var previousTicks: [CoreTicks] = []
    private var energyMarks: [Int32: EnergyMark] = [:]
    private let networkUsage = NetworkUsageReader()
    private let network = NetworkReader()
    private let otherMemory = OtherMemoryReader()

    func sample(_ features: MonitorSampler.Features, reads: MonitorSampler.Reads, resetBaselines: Bool) async -> Result {
        await withCheckedContinuation { continuation in
            queue.async {
                if resetBaselines {
                    self.previousTicks = []
                    self.energyMarks = [:]
                    self.networkUsage.reset()
                    self.network.resetBaseline()
                }
                continuation.resume(returning: self.read(features, reads))
            }
        }
    }

    private func read(_ features: MonitorSampler.Features, _ reads: MonitorSampler.Reads) -> Result {
        var r = Result(reads: reads)
        if reads.contains(.cpu) {
            let ticks = CPUReader.ticks()
            let load = MonitorMath.cpuLoad(previous: previousTicks, current: ticks)
            previousTicks = ticks
            r.cpu = CPUSnapshot(load: load, loadAverage: CPUReader.loadAverage(), logicalCores: CPUReader.logicalCores,
                                performanceCores: CPUReader.performanceCores, efficiencyCores: CPUReader.efficiencyCores,
                                bootDate: CPUReader.bootDate())
        }
        // Energy is a difference between two readings; one taken before a gap would turn "right now" into an
        // average over the gap, so readings are kept only while processes are sampled.
        if !features.contains(.processes) { energyMarks = [:] }
        if !features.contains(.networkByApp) { networkUsage.reset() }
        var processes = features.contains(.processes) ? ProcessReader.addDetails(ProcessReader.read(), marks: &energyMarks) : nil
        if features.contains(.networkByApp), let p = processes { processes = ProcessReader.addNetwork(p, from: networkUsage) }
        if let p = processes {
            processes = ProcessReader.withMemory(p, features.contains(.memoryOfAll) ? otherMemory.read(maxAge: 10) : nil)
        }
        r.processes = processes
        if reads.contains(.memory) { r.memory = MemoryReader.read() }
        if reads.contains(.temperatures) { r.temperatures = TemperatureReader.read() }
        if reads.contains(.battery) { r.battery = BatteryReader.read(withHealth: reads == .all) }
        if reads.contains(.network) { r.network = network.read(includeAddresses: features.contains(.addresses)) }
        if reads.contains(.startup) { r.startup = StorageReader.startup() }
        if features.contains(.volumes) { r.volumes = StorageReader.localVolumes() }
        return r
    }
}

/// Put in the background of a monitor view: registers its window with the sampler, which samples only
/// while a registered window is on screen. Unregisters when the view goes away.
struct MonitorVisibility: NSViewRepresentable {
    let token: String
    var features: MonitorSampler.Features = []

    func makeNSView(context: Context) -> ProbeView {
        ProbeView(token: token, features: features)
    }

    func updateNSView(_ view: ProbeView, context: Context) {}

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) {
        view.stopWatching()
        MonitorSampler.shared.detach(view.token, owner: view)
    }

    final class ProbeView: NSView {
        let token: String
        let features: MonitorSampler.Features
        private weak var watched: NSWindow?

        init(token: String, features: MonitorSampler.Features) {
            self.token = token
            self.features = features
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopWatching()
            guard let window else {
                MonitorSampler.shared.detach(token, owner: self)
                return
            }
            watched = window
            let nc = NotificationCenter.default
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
                         NSWindow.didDeminiaturizeNotification, NSWindow.didMiniaturizeNotification] {
                nc.addObserver(self, selector: #selector(windowChanged), name: name, object: window)
            }
            nc.addObserver(self, selector: #selector(windowClosing), name: NSWindow.willCloseNotification, object: window)
            MonitorSampler.shared.attach(token, window: window, owner: self, features: features)
            // The window may not be ordered in yet; look again once it is.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard self?.watched != nil else { return }
                MonitorSampler.shared.refresh()
            }
        }

        func stopWatching() {
            NotificationCenter.default.removeObserver(self)
            watched = nil
        }

        @objc private func windowChanged(_ note: Notification) {
            MonitorSampler.shared.refresh()
        }

        /// SwiftUI keeps a closed window around and may show the same one again, so stay registered
        /// and just re-check once the window is gone; it no longer counts as visible.
        @objc private func windowClosing(_ note: Notification) {
            DispatchQueue.main.async { MonitorSampler.shared.refresh() }
        }
    }
}
