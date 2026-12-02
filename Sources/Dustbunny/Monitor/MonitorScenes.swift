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

/// The menu bar item: a bunny and, optionally, the free space on the startup disk.
/// The free space is read at launch and refreshed whenever the monitor samples (only while it is open).
struct MenuBarLabel: View {
    @AppStorage("menuBarShowsFreeSpace") private var showsFreeSpace = true
    private let sampler = MonitorSampler.shared

    var body: some View {
        if showsFreeSpace, let s = sampler.startup {
            HStack(spacing: 4) {
                Image(systemName: "hare.fill")
                Text(MonitorFormat.compactBytes(s.free))
            }
            .accessibilityLabel("Dustbunny, \(MonitorFormat.compactBytes(s.free)) free")
        } else {
            Image(systemName: "hare.fill")
                .accessibilityLabel("Dustbunny")
        }
    }
}
