import AppKit
import SwiftUI
import Observation

/// Shared sampler for the menu bar monitor. It polls every 2 seconds while the popover or a detail
/// window is on screen: each visible view registers its window (see `MonitorVisibility`). With no window
/// open it only keeps the figure next to the menu bar icon fresh, slowly and without the costly reads,
/// and stops entirely when that figure is turned off.
@MainActor @Observable
final class MonitorSampler {
    static let shared = MonitorSampler()

    struct Features: OptionSet, Sendable {
        let rawValue: Int
        static let processes = Features(rawValue: 1 << 0)
        static let volumes = Features(rawValue: 1 << 1)
        static let addresses = Features(rawValue: 1 << 2)
        /// Only the menu bar figure is on screen: skip the temperature sensors.
        static let menuBarOnly = Features(rawValue: 1 << 3)
        /// Each process's network traffic (with `.processes`).
        static let networkByApp = Features(rawValue: 1 << 4)
    }

    static let interval: Duration = .seconds(2)
    static let historyLimit = 90

    private(set) var memory: MemorySnapshot?
    private(set) var cpu: CPUSnapshot?
    private(set) var temperatures = TemperatureSummary.empty
    private(set) var battery: BatterySnapshot?
    private(set) var network: NetworkSnapshot?
    private(set) var startup: VolumeInfo?
    private(set) var volumes: [VolumeInfo] = []
    private(set) var processes: [ProcessSample] = []
    /// Set once at launch; the battery card and window are hidden when false.
    private(set) var hasBattery: Bool

    private(set) var memoryHistory: [HistoryPoint] = []
    private(set) var cpuHistory: [HistoryPoint] = []
    private(set) var downHistory: [HistoryPoint] = []
    private(set) var upHistory: [HistoryPoint] = []

    @ObservationIgnored private var clients: [String: Client] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastSample: Date?
    /// How often to read for the menu bar figure alone; nil when it is off.
    @ObservationIgnored private var menuBarInterval: Duration?
    /// Whether the running loop is serving an open window (fast) or only the menu bar (slow).
    @ObservationIgnored private var loopServesWindows = false
    @ObservationIgnored private let engine = SamplingEngine()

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
        startup = StorageReader.startup()
        let b = BatteryReader.read()
        battery = b
        hasBattery = b != nil
        menuBarInterval = MenuBarMetric.interval(for: MenuBarMetric.active)
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuBarSettingChanged() }
        }
        refresh()
    }

    private func menuBarSettingChanged() {
        let interval = MenuBarMetric.interval(for: MenuBarMetric.active)
        guard interval != menuBarInterval else { return }
        menuBarInterval = interval
        stop()
        refresh()
    }

    var summary: HealthSummary {
        HealthSummary.evaluate(memory: memory, cpu: cpu?.load, startup: startup, battery: battery,
                               cpuTemp: temperatures.cpuMax)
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

    /// Cheap one-off refresh of the free space shown in the menu bar label.
    func refreshStartupVolume() {
        startup = StorageReader.startup()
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
        if let i = menuBarInterval { return ([.menuBarOnly], i, false) }
        return nil
    }

    private func start(forWindows: Bool) {
        generation += 1
        let gen = generation
        loopServesWindows = forWindows
        // After a pause the charts would stretch across the gap, so start them fresh.
        if let last = lastSample, Date().timeIntervalSince(last) > 10 {
            memoryHistory = []; cpuHistory = []; downHistory = []; upHistory = []
        }
        loop = Task { [weak self] in
            var first = true
            while !Task.isCancelled {
                guard let self, let m = self.mode(), m.windows == forWindows else { break }
                // The first pass only sets fresh CPU and network baselines (rates over the whole
                // pause would be meaningless), so the second comes quickly.
                await self.sampleOnce(m.features, resetBaselines: first)
                try? await Task.sleep(for: first ? .milliseconds(500) : m.interval)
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

    private func sampleOnce(_ features: Features, resetBaselines: Bool) async {
        let r = await engine.sample(features, resetBaselines: resetBaselines)
        let now = Date()
        lastSample = now
        if let m = r.memory {
            memory = m
            memoryHistory = MonitorMath.appending(memoryHistory, HistoryPoint(date: now, value: m.usedFraction), limit: Self.historyLimit)
        }
        var c = r.cpu
        if c.load == nil { c.load = cpu?.load } // keep the last figure for the half second a fresh baseline takes
        cpu = c
        if let load = r.cpu.load {
            cpuHistory = MonitorMath.appending(cpuHistory, HistoryPoint(date: now, value: load.total), limit: Self.historyLimit)
        }
        if let t = r.temperatures { temperatures = t }
        battery = r.battery
        var n = r.network
        if n.downRate == nil, n.upRate == nil, let old = network {
            n.downRate = old.downRate
            n.upRate = old.upRate
        }
        network = n
        if let down = r.network.downRate, let up = r.network.upRate {
            downHistory = MonitorMath.appending(downHistory, HistoryPoint(date: now, value: down), limit: Self.historyLimit)
            upHistory = MonitorMath.appending(upHistory, HistoryPoint(date: now, value: up), limit: Self.historyLimit)
        }
        if let s = r.startup { startup = s }
        if let v = r.volumes { volumes = v }
        if let p = r.processes { processes = p }
    }
}

/// Does the reading on a private serial queue so slow calls (ps, sensors, IOKit) never block the UI.
final class SamplingEngine: @unchecked Sendable {
    struct Result: Sendable {
        var memory: MemorySnapshot?
        var cpu: CPUSnapshot
        var temperatures: TemperatureSummary?
        var battery: BatterySnapshot?
        var network: NetworkSnapshot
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

    func sample(_ features: MonitorSampler.Features, resetBaselines: Bool) async -> Result {
        await withCheckedContinuation { continuation in
            queue.async {
                if resetBaselines {
                    self.previousTicks = []
                    self.energyMarks = [:]
                    self.networkUsage.reset()
                    self.network.resetBaseline()
                }
                continuation.resume(returning: self.read(features))
            }
        }
    }

    private func read(_ features: MonitorSampler.Features) -> Result {
        let ticks = CPUReader.ticks()
        let load = MonitorMath.cpuLoad(previous: previousTicks, current: ticks)
        previousTicks = ticks
        let cpu = CPUSnapshot(load: load, loadAverage: CPUReader.loadAverage(), logicalCores: CPUReader.logicalCores,
                              performanceCores: CPUReader.performanceCores, efficiencyCores: CPUReader.efficiencyCores,
                              bootDate: CPUReader.bootDate())
        // Energy is a difference between two readings; one taken before a gap would turn "right now" into an
        // average over the gap, so readings are kept only while processes are sampled.
        if !features.contains(.processes) { energyMarks = [:] }
        if !features.contains(.networkByApp) { networkUsage.reset() }
        var processes = features.contains(.processes) ? ProcessReader.addDetails(ProcessReader.read(), marks: &energyMarks) : nil
        if features.contains(.networkByApp), let p = processes { processes = ProcessReader.addNetwork(p, from: networkUsage) }
        return Result(
            memory: MemoryReader.read(),
            cpu: cpu,
            temperatures: features.contains(.menuBarOnly) ? nil : TemperatureReader.read(),
            battery: BatteryReader.read(),
            network: network.read(includeAddresses: features.contains(.addresses)),
            startup: StorageReader.startup(),
            volumes: features.contains(.volumes) ? StorageReader.localVolumes() : nil,
            processes: processes)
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
