import AppKit
import ServiceManagement
import UserNotifications
import DustbunnyCore

/// The switches macOS keeps for Dustbunny (System Settings), as they are right now: Full Disk Access, open at login,
/// notifications and asking Finder. The root helper's own state is `HelperModel`'s; this tells it when macOS's
/// status changed.
///
/// macOS sends no message when one of them changes, so they're read again about once a second, but only while it
/// can matter: with Settings or the guide open, or System Settings running next to a Dustbunny window.
@MainActor @Observable
final class SystemAccess {
    static let shared = SystemAccess()

    enum Login: Equatable, Sendable { case off, on, waitingForApproval }
    /// A permission macOS asks the person about once. `unknown`: macOS couldn't say (Finder isn't running).
    enum Consent: Equatable, Sendable { case notAsked, allowed, refused, unknown }

    struct Reading: Equatable, Sendable {
        var fullDiskAccess = false
        var login = Login.off
        var helper = SMAppService.Status.notRegistered
        var notifications = Consent.notAsked
        var finder = Consent.notAsked
    }

    /// What talks to macOS, so tests never read or change this Mac's own switches.
    struct System: Sendable {
        var read: @Sendable () async -> Reading
        var fullDiskAccess: @Sendable () -> Bool
        var setLogin: @Sendable (Bool) throws -> Void
        /// Both may show macOS's own question; only called when the person turns the switch on.
        var askNotifications: @Sendable () async -> Void
        var askFinder: @Sendable () async -> Void
        var guide: @MainActor @Sendable (SettingsGuide) -> Void
    }

    enum Switch: CaseIterable { case fullDiskAccess, login, notifications, finder }
    enum Action: Equatable { case guide(SettingsGuide), askMacOS, setLogin(Bool) }

    private(set) var now = Reading()
    /// Why macOS refused to change Open at login, or nil.
    private(set) var loginProblem: String?
    /// The guide to Full Disk Access was opened and the switch hasn't moved since: the change may only reach
    /// Dustbunny once it's opened again.
    private(set) var fullDiskAccessPending = false

    /// macOS is asking about notifications: a banner in the corner of the screen, easy to miss.
    private(set) var askingNotifications = false

    @ObservationIgnored private let system: System
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// Goes up with every change Dustbunny makes, so an older reading still on its way isn't shown after it.
    @ObservationIgnored private var changes = 0

    init(system: System = .live) {
        self.system = system
        now.fullDiskAccess = system.fullDiskAccess()
    }

    // MARK: Reading

    /// Reads everything again.
    func refresh() async {
        let before = changes
        var reading = await system.read()
        guard before == changes else { return }
        if reading.finder == .unknown { reading.finder = now.finder }
        apply(reading)
    }

    /// Full Disk Access alone, at once: for coming back to Dustbunny, where screens decide by it.
    func refreshFullDiskAccess() {
        var reading = now
        reading.fullDiskAccess = system.fullDiskAccess()
        guard reading != now else { return }
        // A full reading that began before this one would bring the old value back.
        changes += 1
        apply(reading)
    }

    private func apply(_ reading: Reading) {
        let had = now.fullDiskAccess
        if reading != now { now = reading }
        if reading.fullDiskAccess != had {
            fullDiskAccessPending = false
            AppModel.shared?.fullDiskAccessChanged()
            LeftoverWatcher.shared.fullDiskAccess = reading.fullDiskAccess
        }
    }

    // MARK: Switches

    func isOn(_ s: Switch) -> Bool { Self.isOn(s, now) }

    /// On only when it really works: waiting for approval, refused and not asked yet all show off.
    nonisolated static func isOn(_ s: Switch, _ r: Reading) -> Bool {
        switch s {
        case .fullDiskAccess: return r.fullDiskAccess
        case .login: return r.login == .on
        case .notifications: return r.notifications == .allowed
        case .finder: return r.finder == .allowed
        }
    }

    /// What pressing a switch does. macOS lets an app change only its login item; the first time it asks the person
    /// about notifications and Finder itself; everything else is changed by hand in System Settings, with the guide.
    nonisolated static func action(_ s: Switch, on: Bool, _ r: Reading) -> Action {
        switch s {
        case .fullDiskAccess: return .guide(.fullDiskAccess(on: on))
        case .login: return .setLogin(on)
        case .notifications: return on && r.notifications == .notAsked ? .askMacOS : .guide(.notifications(on: on))
        case .finder: return on && r.finder != .refused ? .askMacOS : .guide(.finder(on: on))
        }
    }

    func press(_ s: Switch, on: Bool) async {
        // A press from a control that hadn't caught up yet asks for what is already so.
        guard on != isOn(s) else { return }
        switch Self.action(s, on: on, now) {
        case .guide(let guide):
            if s == .fullDiskAccess { fullDiskAccessPending = true }
            system.guide(guide)
        case .askMacOS:
            if s == .notifications {
                // The banner may be gone while macOS still waits for the answer: a second press opens the page.
                guard !askingNotifications else { return system.guide(.notifications(on: true)) }
                askingNotifications = true
                await system.askNotifications()
                askingNotifications = false
            } else {
                await system.askFinder()
            }
            changes += 1
            await refresh()
        case .setLogin(let on):
            loginProblem = nil
            let setLogin = system.setLogin
            var failure: Error?
            do { try await Task.detached { try setLogin(on) }.value } catch { failure = error }
            changes += 1
            await refresh()
            // Registering can report an error although it only waits for the person: the state says.
            if on, now.login == .waitingForApproval {
                system.guide(.login)
            } else if let failure, isOn(.login) != on {
                loginProblem = "macOS didn't allow it: \(failure.localizedDescription)"
            }
        }
    }

    // MARK: Following macOS

    nonisolated static let systemSettingsID = "com.apple.systempreferences"

    nonisolated static func shouldFollow(settingsShown: Bool, guideShown: Bool, windowShown: Bool,
                                         systemSettingsRunning: Bool) -> Bool {
        settingsShown || guideShown || (windowShown && systemSettingsRunning)
    }

    private static var following: Bool {
        let windows = NSApp?.windows.filter { !($0 is NSPanel) && $0.styleMask.contains(.titled) && $0.isVisible } ?? []
        return shouldFollow(
            settingsShown: windows.contains { ($0.identifier?.rawValue ?? "").localizedCaseInsensitiveContains("settings") },
            guideShown: SettingsGuidePanel.shown != nil,
            windowShown: !windows.isEmpty,
            systemSettingsRunning: !NSRunningApplication.runningApplications(withBundleIdentifier: systemSettingsID).isEmpty)
    }

    /// Follows macOS's switches for as long as it can matter. Does nothing when it already does.
    func follow() {
        guard loop == nil, Self.following else { return }
        loop = Task {
            while Self.following {
                await refresh()
                await HelperModel.shared.follow(now.helper)
                try? await Task.sleep(for: .seconds(1))
            }
            loop = nil
        }
    }

    /// At launch: reads once, then follows whenever a window comes forward or System Settings opens.
    func start() {
        Task { await refresh() }
        let changed: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated { SystemAccess.shared.follow() }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main, using: changed)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main, using: changed)
        // The last change may come right before System Settings quits.
        workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == SystemAccess.systemSettingsID else { return }
            Task { @MainActor in await SystemAccess.shared.refresh() }
        }
    }

    // MARK: What macOS's answers mean

    nonisolated static func login(_ status: SMAppService.Status) -> Login {
        switch status {
        case .enabled: return .on
        case .requiresApproval: return .waitingForApproval
        default: return .off
        }
    }

    nonisolated static func consent(_ status: UNAuthorizationStatus) -> Consent {
        switch status {
        case .notDetermined: return .notAsked
        case .denied: return .refused
        default: return .allowed
        }
    }

    /// From `AEDeterminePermissionToAutomateTarget`.
    nonisolated static func consent(automation code: OSStatus) -> Consent {
        switch code {
        case noErr: return .allowed
        case -1743: return .refused     // errAEEventNotPermitted
        case -1744: return .notAsked    // errAEEventWouldRequireUserConsent
        default: return .unknown        // -600: Finder isn't running
        }
    }
}

extension SystemAccess.System {
    static let live = SystemAccess.System(
        read: {
            await Task.detached(priority: .utility) {
                var r = SystemAccess.Reading()
                r.fullDiskAccess = FullDiskAccess.isGranted()
                r.login = SystemAccess.login(SMAppService.mainApp.status)
                r.helper = HelperModel.registeredStatus()
                if LeftoverAlert.canNotify {
                    r.notifications = SystemAccess.consent(await UNUserNotificationCenter.current().notificationSettings().authorizationStatus)
                }
                r.finder = SystemAccess.consent(automation: finderPermission(ask: false))
                return r
            }.value
        },
        fullDiskAccess: { FullDiskAccess.isGranted() },
        setLogin: { on in if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } },
        askNotifications: {
            guard LeftoverAlert.canNotify else { return }
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
        },
        // Waits while the person answers macOS's question, so off the main thread.
        askFinder: { _ = await Task.detached { finderPermission(ask: true) }.value },
        guide: { SettingsGuidePanel.show($0) })

    /// Whether macOS lets Dustbunny ask Finder. With `ask`, macOS may put its question to the person; without, never.
    private static func finderPermission(ask: Bool) -> OSStatus {
        let finder = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
        guard let target = finder.aeDesc else { return -600 }
        return AEDeterminePermissionToAutomateTarget(target, typeWildCard, typeWildCard, ask)
    }
}
