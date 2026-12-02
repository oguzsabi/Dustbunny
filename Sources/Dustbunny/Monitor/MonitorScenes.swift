import SwiftUI

/// Menu bar health monitor and its detail windows.
struct MonitorScenes: Scene {
    @AppStorage("showMenuBarMonitor") private var showMenuBarMonitor = true

    var body: some Scene {
        MenuBarExtra(isInserted: $showMenuBarMonitor) {
            MonitorPopover()
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.window)

        Window("Memory", id: MonitorWindowID.memory) { MemoryDetailView() }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: 600, height: 760)
            .windowResizability(.contentMinSize)

        Window("Processor", id: MonitorWindowID.cpu) { CPUDetailView() }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: 600, height: 780)
            .windowResizability(.contentMinSize)

        Window("Battery", id: MonitorWindowID.battery) { BatteryDetailView() }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: 520, height: 600)
            .windowResizability(.contentMinSize)

        Window("Network", id: MonitorWindowID.network) { NetworkDetailView() }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: 560, height: 680)
            .windowResizability(.contentMinSize)

        Window("Storage", id: MonitorWindowID.storage) { StorageDetailView() }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: 540, height: 520)
            .windowResizability(.contentMinSize)
    }
}

/// The one figure shown next to the bunny in the menu bar, or none.
enum MenuBarMetric: String, CaseIterable, Identifiable {
    case none, freeSpace, cpu, memory, network, battery

    static let storageKey = "menuBarMetric"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "Nothing, just the bunny"
        case .freeSpace: return "Free space"
        case .cpu: return "Processor"
        case .memory: return "Memory"
        case .network: return "Network"
        case .battery: return "Battery"
        }
    }

    /// How often it is read while no monitor window is open. Nil means it needs no reading.
    var interval: Duration? {
        switch self {
        case .none: return nil
        case .freeSpace: return .seconds(60)
        case .battery: return .seconds(30)
        case .cpu, .memory, .network: return .seconds(3)
        }
    }

    /// The figure in use right now: none when the menu bar item itself is hidden.
    static var active: MenuBarMetric {
        let d = UserDefaults.standard
        if d.object(forKey: "showMenuBarMonitor") as? Bool == false { return .none }
        return d.string(forKey: storageKey).flatMap(MenuBarMetric.init(rawValue:)) ?? .freeSpace
    }

    /// The choices that make sense on this Mac.
    static func choices(hasBattery: Bool) -> [MenuBarMetric] {
        allCases.filter { $0 != .battery || hasBattery }
    }
}

/// The menu bar item: a bunny and, optionally, one live figure.
struct MenuBarLabel: View {
    @AppStorage(MenuBarMetric.storageKey) private var metric = MenuBarMetric.freeSpace
    private let sampler = MonitorSampler.shared

    var body: some View {
        if let text {
            HStack(spacing: 4) {
                Image(systemName: "hare.fill")
                Text(text).monospacedDigit()
            }
            .accessibilityLabel("Dustbunny, \(metric.title) \(text)")
        } else {
            Image(systemName: "hare.fill")
                .accessibilityLabel("Dustbunny")
        }
    }

    private var text: String? {
        switch metric {
        case .none:
            return nil
        case .freeSpace:
            return sampler.startup.map { MonitorFormat.compactBytes($0.free) }
        case .cpu:
            return sampler.cpu?.load.map { "CPU " + MonitorFormat.percent($0.total) }
        case .memory:
            return sampler.memory.map { "Mem " + MonitorFormat.percent($0.usedFraction) }
        case .network:
            return sampler.network?.downRate.map { "↓ " + MonitorFormat.rate($0) }
        case .battery:
            return sampler.battery.map { b in
                (b.state == .charging ? "⚡︎" : "") + "\(b.percent)%"
            }
        }
    }
}
