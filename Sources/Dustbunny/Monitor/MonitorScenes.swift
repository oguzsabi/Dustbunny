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

        detailWindow("Memory", id: MonitorWindowID.memory, width: 600, height: 760) { MemoryDetailView() }
        detailWindow("Processor", id: MonitorWindowID.cpu, width: 600, height: 780) { CPUDetailView() }
        detailWindow("Battery", id: MonitorWindowID.battery, width: 520, height: 600) { BatteryDetailView() }
        detailWindow("Network", id: MonitorWindowID.network, width: 560, height: 680) { NetworkDetailView() }
        detailWindow("Storage", id: MonitorWindowID.storage, width: 540, height: 520) { StorageDetailView() }
    }

    private func detailWindow<C: View>(_ title: String, id: String, width: CGFloat, height: CGFloat,
                                       @ViewBuilder _ content: @escaping () -> C) -> some Scene {
        Window(title, id: id, content: content)
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: width, height: height)
            .windowResizability(.contentMinSize)
    }
}

/// A live figure that can sit in the menu bar. Any number of them can, side by side.
enum MenuBarMetric: String, CaseIterable, Identifiable {
    case freeSpace, cpu, memory, network, battery

    /// The figures shown, as a comma-separated list of raw values ("" for none).
    static let storageKey = "menuBarMetrics"
    /// Before 2.1 only one figure could show; read once to carry the choice over.
    static let oldKey = "menuBarMetric"
    /// Whether the bunny shows. It always does when no figure is shown, so the item never disappears.
    static let bunnyKey = "menuBarShowsBunny"
    static let defaultValue = MenuBarMetric.freeSpace.rawValue

    var id: String { rawValue }

    var title: String {
        switch self {
        case .freeSpace: return "Free space"
        case .cpu: return "Processor"
        case .memory: return "Memory"
        case .network: return "Network"
        case .battery: return "Battery"
        }
    }

    /// How often it is read while no monitor window is open.
    var interval: Duration {
        switch self {
        case .freeSpace: return .seconds(60)
        case .battery: return .seconds(30)
        case .cpu, .memory, .network: return .seconds(3)
        }
    }

    /// The saved list, in the menu bar's order, without unknown or repeated names.
    static func list(_ stored: String) -> [MenuBarMetric] {
        let names = Set(stored.split(separator: ",").map(String.init))
        return allCases.filter { names.contains($0.rawValue) }
    }

    static func stored(_ list: [MenuBarMetric]) -> String {
        allCases.filter(list.contains).map(\.rawValue).joined(separator: ",")
    }

    /// `stored` with `metric` turned on or off.
    static func toggled(_ stored: String, _ metric: MenuBarMetric, on: Bool) -> String {
        Self.stored(list(stored).filter { $0 != metric } + (on ? [metric] : []))
    }

    /// The bunny shows when asked to, and always when there is no figure.
    static func showsBunny(_ asked: Bool, figures: [MenuBarMetric]) -> Bool { asked || figures.isEmpty }

    /// Reading often enough for the quickest figure shown; nil when none is shown.
    static func interval(for list: [MenuBarMetric]) -> Duration? { list.map(\.interval).min() }

    /// Carries a choice made before 2.1 ("none" or one figure) over to the list, once.
    static func migrate(_ d: UserDefaults = .standard) {
        if let value = migrated(current: d.string(forKey: storageKey), old: d.string(forKey: oldKey)) {
            d.set(value, forKey: storageKey)
        }
    }

    /// The list to save, or nil to leave the settings alone.
    static func migrated(current: String?, old: String?) -> String? {
        guard current == nil, let old else { return nil }
        return MenuBarMetric(rawValue: old)?.rawValue ?? ""
    }

    /// The figures in use right now: none when the menu bar item itself is hidden.
    static var active: [MenuBarMetric] {
        let d = UserDefaults.standard
        if d.object(forKey: "showMenuBarMonitor") as? Bool == false { return [] }
        return list(d.string(forKey: storageKey) ?? defaultValue)
    }

    /// The choices that make sense on this Mac.
    static func choices(hasBattery: Bool) -> [MenuBarMetric] {
        allCases.filter { $0 != .battery || hasBattery }
    }
}

/// On/off switches for each figure and the bunny, shared by Settings and the menu bar's own menu.
struct MenuBarChoices: View {
    let hasBattery: Bool
    @AppStorage(MenuBarMetric.storageKey) private var stored = MenuBarMetric.defaultValue
    @AppStorage(MenuBarMetric.bunnyKey) private var bunny = true

    var body: some View {
        // Only figures this Mac can show: a battery figure carried over to a desktop Mac has no switch here.
        let choices = MenuBarMetric.choices(hasBattery: hasBattery)
        let figures = MenuBarMetric.list(stored).filter(choices.contains)
        ForEach(choices) { m in
            Toggle(m.title, isOn: Binding(get: { figures.contains(m) },
                                          set: { stored = MenuBarMetric.toggled(stored, m, on: $0) }))
        }
        Toggle("Show the bunny", isOn: Binding(get: { MenuBarMetric.showsBunny(bunny, figures: figures) },
                                               set: { bunny = $0 }))
            .disabled(figures.isEmpty)
    }
}

/// The menu bar item: the bunny and any live figures.
struct MenuBarLabel: View {
    @AppStorage(MenuBarMetric.storageKey) private var stored = MenuBarMetric.defaultValue
    @AppStorage(MenuBarMetric.bunnyKey) private var bunny = true
    private let sampler = MonitorSampler.shared

    var body: some View {
        let figures = MenuBarMetric.list(stored).compactMap { m in text(m).map { (m, $0) } }
        // One Text for all figures: a menu bar label may not draw more than an image and a text.
        let line = figures.map(\.1).joined(separator: "  ")
        HStack(spacing: 4) {
            if MenuBarMetric.showsBunny(bunny, figures: figures.map(\.0)) { Image(systemName: "hare.fill") }
            if !line.isEmpty { Text(line).monospacedDigit() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((["Dustbunny"] + figures.map { "\($0.0.title) \($0.1)" }).joined(separator: ", "))
    }

    private func text(_ metric: MenuBarMetric) -> String? {
        switch metric {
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
