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
        Window(title, id: id) { ClosedWindowGate(id: id, content: content) }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: width, height: height)
            .windowResizability(.contentMinSize)
    }
}

/// SwiftUI keeps a closed `Window` and all its views, and those views would keep following every reading
/// (about 4% of a core and 85 MB for two closed windows). So a monitor window's content is dropped when the
/// window closes and built again, from the sampler's current readings, when it opens.
@MainActor @Observable
final class MonitorWindowGate {
    static let shared = MonitorWindowGate()
    private(set) var closed: Set<String> = []

    func isOpen(_ id: String) -> Bool { !closed.contains(id) }

    func opening(_ id: String) {
        if closed.contains(id) { closed.remove(id) }
    }

    func didClose(_ id: String) {
        if !closed.contains(id) { closed.insert(id) }
    }
}

struct ClosedWindowGate<Content: View>: View {
    let id: String
    let content: () -> Content

    var body: some View {
        // A ZStack, not a Group: a Group would put a probe on each branch and lose it on every switch.
        ZStack {
            if MonitorWindowGate.shared.isOpen(id) { content() } else { Color.clear }
        }
        .background(Probe(id: id))
    }

    /// Watches the window: closing drops the content; being shown again brings it back. Showing a window
    /// through `OpenMonitorWindow` brings it back first; from elsewhere (the Window menu, say) the window's
    /// first update does, which comes before its first layout. Updates are only watched while closed.
    struct Probe: NSViewRepresentable {
        let id: String

        func makeNSView(context: Context) -> ProbeView { ProbeView(id: id) }
        func updateNSView(_ view: ProbeView, context: Context) {}
        static func dismantleNSView(_ view: ProbeView, coordinator: ()) { view.stopWatching() }

        final class ProbeView: NSView {
            let id: String

            init(id: String) {
                self.id = id
                super.init(frame: .zero)
            }

            required init?(coder: NSCoder) { fatalError("not used") }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                stopWatching()
                guard let window else { return }
                NotificationCenter.default.addObserver(self, selector: #selector(closing),
                                                       name: NSWindow.willCloseNotification, object: window)
            }

            func stopWatching() {
                NotificationCenter.default.removeObserver(self)
            }

            /// After the close has finished, and only if the window wasn't shown again meanwhile.
            @objc private func closing(_ note: Notification) {
                DispatchQueue.main.async { [weak self] in
                    guard let self, let window = self.window, !window.isVisible else { return }
                    MonitorWindowGate.shared.didClose(self.id)
                    NotificationCenter.default.addObserver(self, selector: #selector(self.updated),
                                                           name: NSWindow.didUpdateNotification, object: window)
                }
            }

            /// A window being shown again is updated just before it counts as visible, so look again on the
            /// next turn of the run loop. A closed window can be updated too (right after closing, for one), and
            /// then stays closed.
            @objc private func updated(_ note: Notification) {
                if showsAgain() { return }
                DispatchQueue.main.async { [weak self] in _ = self?.showsAgain() }
            }

            private func showsAgain() -> Bool {
                guard let window, window.isVisible, !MonitorWindowGate.shared.isOpen(id) else { return false }
                NotificationCenter.default.removeObserver(self, name: NSWindow.didUpdateNotification, object: window)
                MonitorWindowGate.shared.opening(id)
                return true
            }
        }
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

/// The menu bar item: the bunny and any live figures. It reads only the figure texts, which change only when
/// a text does, so it redraws no more often than that.
struct MenuBarLabel: View {
    @Environment(\.openWindow) private var openWindow
    @AppStorage(MenuBarMetric.storageKey) private var stored = MenuBarMetric.defaultValue
    @AppStorage(MenuBarMetric.bunnyKey) private var bunny = true
    private let sampler = MonitorSampler.shared

    var body: some View {
        let texts = sampler.menuBarFigures
        let figures = MenuBarMetric.list(stored).compactMap { m in texts[m].map { (m, $0) } }
        // One Text for all figures: a menu bar label may not draw more than an image and a text.
        let line = figures.map(\.1).joined(separator: "  ")
        HStack(spacing: 4) {
            if MenuBarMetric.showsBunny(bunny, figures: figures.map(\.0)) { Image(systemName: "hare.fill") }
            if !line.isEmpty { Text(line).monospacedDigit() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((["Dustbunny"] + figures.map { "\($0.0.title) \($0.1)" }).joined(separator: ", "))
        // Launched at login, no window has opened yet; the leftovers alert needs a way to open the main one.
        .onAppear { if MonitorWindows.opener == nil { MonitorWindows.opener = openWindow } }
    }
}
