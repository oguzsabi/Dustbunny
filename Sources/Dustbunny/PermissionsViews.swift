import SwiftUI
import AppKit
import DustbunnyCore

/// Which apps may use the camera, microphone, screen, files… Read-only; changes happen in System Settings.
struct PermissionsView: View {
    @Environment(AppModel.self) private var model
    @State private var grants: [PermissionGrant] = []
    @State private var loaded = false
    @State private var showDenied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenHeader(screen: .permissions, subtitle: "Which apps may use your camera, microphone, screen and files.") {
                    if model.hasFullDiskAccess && !grants.isEmpty {
                        Toggle("Show refused", isOn: $showDenied).toggleStyle(.switch).controlSize(.small)
                    }
                }
                Callout(symbol: "hand.raised.fill", color: Theme.sky,
                        text: "Looking only. To change a permission, use the Settings button next to it; macOS doesn't let other apps change them.")
                if !model.hasFullDiskAccess {
                    EmptyState(mood: .calm, title: "macOS keeps this list private",
                               text: "Dustbunny can show who has which permission once Full Disk Access is on. Until then, you can open each list in System Settings.") {
                        Button("Full Disk Access…") { model.showFullDiskAccessHelp = true }.buttonStyle(BubbleButtonStyle())
                    }
                    serviceLinks
                } else {
                    let groups = grouped
                    if loaded && groups.isEmpty {
                        EmptyState(mood: .happy, title: "Nothing to show", text: "No app has asked for these permissions.") { EmptyView() }
                    } else {
                        ForEach(groups, id: \.0) { service, list in
                            ServiceCard(service: service, grants: list)
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .task(id: model.hasFullDiskAccess) {
            guard model.hasFullDiskAccess else { return }
            let home = model.home
            grants = await Task.detached { PermissionsReader.read(PermissionsReader.databases(home: home)) }.value
            loaded = true
        }
    }

    private var grouped: [(String, [PermissionGrant])] {
        let shown = grants.filter { showDenied || $0.allowed }
        return Dictionary(grouping: shown, by: \.service)
            .sorted { (PermissionsReader.services[$0.key]?.0 ?? "") < (PermissionsReader.services[$1.key]?.0 ?? "") }
    }

    private var serviceLinks: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(PermissionsReader.services.values.sorted { $0.0 < $1.0 }, id: \.0) { name, anchor in
                    HStack {
                        Text(name).font(.rounded(13, .semibold)).foregroundStyle(Theme.ink)
                        Spacer()
                        Button("Settings") { openSettings(anchor) }.buttonStyle(.borderless)
                    }
                }
            }
        }
    }
}

func openSettings(_ anchor: String) {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(url) }
}

struct ServiceCard: View {
    let service: String
    let grants: [PermissionGrant]

    var body: some View {
        let info = PermissionsReader.services[service] ?? (service, "")
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(info.0).font(.rounded(15, .bold)).foregroundStyle(Theme.ink)
                    Text("\(grants.count)").font(.rounded(12)).foregroundStyle(Theme.muted)
                    Spacer()
                    Button("Settings") { openSettings(info.1) }.buttonStyle(SoftButtonStyle())
                }
                .padding(14)
                Divider().overlay(Theme.cardLine)
                ForEach(grants, id: \.self) { g in
                    let url = appURL(g)
                    HStack(spacing: 10) {
                        Image(nsImage: icon(url)).resizable().frame(width: 22, height: 22)
                        Text(name(g, url)).font(.rounded(13, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                        if !g.allowed { Pill(text: "refused", color: Theme.muted) }
                        if isGone(g, url) { Pill(text: "not installed", color: Theme.peach) }
                        Spacer()
                        if let d = g.lastChanged {
                            Text(d.formatted(date: .abbreviated, time: .omitted)).font(.rounded(11)).foregroundStyle(Theme.muted)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 6)
                }
            }
            .padding(.bottom, 6)
        }
    }

    private func appURL(_ g: PermissionGrant) -> URL? {
        g.clientIsPath ? URL(fileURLWithPath: g.client) : NSWorkspace.shared.urlForApplication(withBundleIdentifier: g.client)
    }
    /// The app or tool isn't on this Mac any more; its permission was left behind.
    private func isGone(_ g: PermissionGrant, _ url: URL?) -> Bool {
        g.clientIsPath ? !FileManager.default.fileExists(atPath: g.client) : url == nil
    }
    private func name(_ g: PermissionGrant, _ url: URL?) -> String {
        guard let u = url else { return g.client }
        return g.clientIsPath ? u.lastPathComponent : u.deletingPathExtension().lastPathComponent
    }
    private func icon(_ url: URL?) -> NSImage {
        url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
    }
}

// MARK: - Screen Cleaning

struct ScreenCleanView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ScreenHeader(screen: .screenClean, subtitle: "Turn the screens dark and ignore the keyboard and trackpad while you wipe them.") { EmptyView() }
            EmptyState(mood: .happy, title: "Ready to wipe",
                       text: "Every screen goes black and your keys and clicks are ignored. To finish, hold Esc for 2 seconds. It also ends by itself after 2 minutes.") {
                Button("Start cleaning mode") { ScreenCleaner.shared.start() }.buttonStyle(BubbleButtonStyle())
            }
        }
        .padding(28)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Black windows over every screen that swallow key presses and clicks. Hold Esc to leave.
@MainActor
final class ScreenCleaner {
    static let shared = ScreenCleaner()
    private var windows: [NSWindow] = []
    private var monitor: Any?
    private var escDown: Date?
    private var escTimer: Timer?
    private var safetyTimer: Timer?
    private var resignObserver: NSObjectProtocol?

    var isActive: Bool { !windows.isEmpty }

    /// `frames`: the screens to cover; all of them unless a test passes its own.
    func start(frames: [NSRect] = NSScreen.screens.map(\.frame)) {
        guard windows.isEmpty else { return }
        for frame in frames {
            let w = KeyWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = .screenSaver
            w.backgroundColor = .black
            w.isOpaque = true
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            w.contentView = NSHostingView(rootView: CleaningOverlay())
            w.setFrame(frame, display: true)
            w.makeKeyAndOrderFront(nil)
            windows.append(w)
        }
        NSApplication.shared.activate()
        NSCursor.hide()
        // Cmd-Tab or Spotlight can hand the keyboard to another app under the black windows, and every wipe
        // would then type into it. So cleaning ends the moment Dustbunny stops being the active app.
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        // A way out even if Esc never arrives (another app took the keyboard).
        safetyTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .scrollWheel, .otherMouseDown]) { [weak self] e in
            guard let self else { return nil }
            // keyCode exists only on key events.
            if (e.type == .keyDown || e.type == .keyUp) && e.keyCode == 53 {  // Esc
                if e.type == .keyDown && self.escDown == nil {
                    self.escDown = Date()
                    self.escTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { _ in
                        MainActor.assumeIsolated { self.stop() }
                    }
                } else if e.type == .keyUp {
                    self.escDown = nil
                    self.escTimer?.invalidate()
                }
            }
            return nil  // swallow everything
        }
    }

    func stop() {
        escTimer?.invalidate()
        safetyTimer?.invalidate()
        escDown = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        windows.forEach { $0.orderOut(nil) }
        windows = []
        NSCursor.unhide()
    }

    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }
}

private struct CleaningOverlay: View {
    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 10) {
                Text("Cleaning mode").font(.rounded(15, .semibold)).foregroundStyle(.white.opacity(0.35))
                Text("Hold Esc for 2 seconds to finish").font(.rounded(13)).foregroundStyle(.white.opacity(0.25))
            }
        }
        .ignoresSafeArea()
    }
}
