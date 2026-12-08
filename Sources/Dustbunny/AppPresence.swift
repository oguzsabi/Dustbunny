import AppKit
import ServiceManagement

/// Where Dustbunny shows itself: the Dock icon, and opening at login with only the menu bar helper.
@MainActor
enum AppPresence {
    /// Off by default: the Dock icon then shows only while a Dustbunny window is open.
    static let showInDockKey = "showInDock"
    static let showMenuBarKey = "showMenuBarMonitor"

    /// The Dock icon shows when asked to, while a window is open (so ⌘-Tab finds it), and whenever the
    /// menu bar item is hidden too, so the app never runs with no way to reach it.
    nonisolated static func wantsDockIcon(setting: Bool, windowOpen: Bool, menuBarShown: Bool) -> Bool {
        setting || windowOpen || !menuBarShown
    }

    private static var menuBarShown: Bool {
        UserDefaults.standard.object(forKey: showMenuBarKey) as? Bool ?? true
    }

    /// Dustbunny's own windows: the main window, Settings and the monitor windows. Not the menu bar
    /// popover (a panel) or the status item.
    private static var windowOpen: Bool {
        NSApp.windows.contains { !($0 is NSPanel) && $0.styleMask.contains(.titled) && ($0.isVisible || $0.isMiniaturized) }
    }

    /// Shows or hides the Dock icon to match the setting and the open windows.
    static func update() {
        let want = wantsDockIcon(setting: UserDefaults.standard.bool(forKey: showInDockKey), windowOpen: windowOpen,
                                 menuBarShown: menuBarShown)
        let policy: NSApplication.ActivationPolicy = want ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Switching back to a Dock app leaves its window behind others; bring it forward.
        if want, windowOpen { NSApp.activate() }
    }

    /// Updates after AppKit has finished opening or closing a window.
    static func updateSoon() {
        DispatchQueue.main.async { update() }
    }

    // MARK: Open at login

    /// macOS's own login item for the app (System Settings → General → Login Items).
    static var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }
    /// Turned on, but the person must still allow it in System Settings.
    static var loginNeedsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static func setOpensAtLogin(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    static func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// True when macOS started the app as a login item. Read while the app finishes launching.
    static var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else {
            return false
        }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// At login only the menu bar helper starts: the main window SwiftUI opens is closed again. With the menu bar
    /// item hidden there would be nothing to see, so the window stays. On a normal start nothing changes here:
    /// the window may not be on screen yet, and window events update the Dock icon once it is.
    static func finishLaunching(asLoginItem: Bool) {
        if asLoginItem, menuBarShown {
            DispatchQueue.main.async {
                NSApp.windows.filter { MonitorWindows.isMainWindow($0, includeClosed: false) }.forEach { $0.close() }
                update()
            }
        }
        let nc = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { updateSoon() } }
        }
    }
}
