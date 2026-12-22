import SwiftUI
import AppKit
import ServiceManagement
import DustbunnyCore

/// A switch only the person can change, in System Settings: which page to open and what to do there.
enum SettingsGuide: Equatable, Sendable {
    case fullDiskAccess(on: Bool)
    case login
    case helper
    case notifications(on: Bool)
    case finder(on: Bool)

    /// The page in System Settings, or nil for Login Items, which macOS opens itself.
    var url: URL? {
        switch self {
        case .fullDiskAccess: return FullDiskAccess.settingsURL
        case .login, .helper: return nil
        case .notifications:
            return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.oguzsabitay.dustbunny")
        case .finder: return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
        }
    }

    /// Only the Full Disk Access list takes an app dragged into it. Dustbunny adds itself to the others.
    var dragsIcon: Bool { self == .fullDiskAccess(on: true) }

    var title: String {
        switch self {
        case .fullDiskAccess(true): return "Drag Dustbunny into the list"
        case .fullDiskAccess(false): return "Turn Dustbunny off in the list"
        case .login, .helper: return "Turn Dustbunny on in the list"
        case .notifications(let on): return on ? "Turn on Allow notifications" : "Turn off Allow notifications"
        case .finder(let on): return on ? "Turn on Finder under Dustbunny" : "Turn off Finder under Dustbunny"
        }
    }

    var detail: String {
        switch self {
        case .fullDiskAccess(true):
            return "Already in the list? Just turn it on. If dragging doesn't work, press + and choose Dustbunny. If macOS asks to quit and reopen Dustbunny, say yes."
        case .fullDiskAccess(false):
            return "If macOS asks to quit and reopen Dustbunny, say yes."
        case .login:
            return "Find it among the background items, so Dustbunny may open when you log in."
        case .helper:
            return "Find it among the background items. macOS asks for an administrator's password once."
        case .notifications, .finder:
            return "Dustbunny notices the change by itself."
        }
    }

    /// Whether macOS now says what this guide was opened for.
    func isDone(_ r: SystemAccess.Reading) -> Bool {
        switch self {
        case .fullDiskAccess(let on): return r.fullDiskAccess == on
        case .login: return r.login == .on
        case .helper: return r.helper == .enabled
        case .notifications(let on): return (r.notifications == .allowed) == on
        case .finder(let on): return (r.finder == .allowed) == on
        }
    }
}

/// The small panel next to the System Settings window. It goes where that window goes, hides while another app is in
/// front, and closes once the switch has moved or System Settings is closed.
///
/// Only the window's position is read (macOS gives it to any app); never its content or title, so no permission.
@MainActor
enum SettingsGuidePanel {
    private(set) static var shown: SettingsGuide?
    private static var panel: NSPanel?
    private static var following: Task<Void, Never>?
    private static let model = GuideModel()

    static func show(_ guide: SettingsGuide) {
        close()
        shown = guide
        model.guide = guide
        model.done = false
        if let url = guide.url { NSWorkspace.shared.open(url) } else { SMAppService.openSystemSettingsLoginItems() }
        let p = makePanel()
        panel = p
        SystemAccess.shared.follow()
        following = Task { await follow(p, guide) }
    }

    static func close() {
        following?.cancel()
        following = nil
        panel?.orderOut(nil)
        panel = nil
        shown = nil
    }

    private static func makePanel() -> NSPanel {
        let host = NSHostingView(rootView: SettingsGuideView(model: model, close: close))
        host.frame.size = host.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentView = host
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        return p
    }

    private static func follow(_ p: NSPanel, _ guide: SettingsGuide) async {
        // The last reading may be from long ago: only a fresh one can say it's done.
        await SystemAccess.shared.refresh()
        let start = Date()
        var seen = false
        while !Task.isCancelled {
            if guide.isDone(SystemAccess.shared.now) {
                model.done = true
                try? await Task.sleep(for: .seconds(1.6))
                if !Task.isCancelled { close() }
                return
            }
            let running = !NSRunningApplication.runningApplications(withBundleIdentifier: SystemAccess.systemSettingsID).isEmpty
            if seen, !running { return close() }
            seen = seen || running
            let window = systemSettingsWindow()
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            if GuidePlacement.visible(frontmost: front, own: Bundle.main.bundleIdentifier, windowFound: window != nil,
                                      waited: Date().timeIntervalSince(start)) {
                let screen = window.flatMap { w in NSScreen.screens.max { overlap($0.frame, w) < overlap($1.frame, w) } } ?? NSScreen.main
                let place = GuidePlacement.place(p.frame.size, by: window, on: screen?.visibleFrame ?? .zero)
                if model.side != place.side { model.side = place.side }
                if p.frame.origin != place.origin { p.setFrameOrigin(place.origin) }
                if !p.isVisible { p.orderFrontRegardless() }
            } else if p.isVisible {
                p.orderOut(nil)
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        return i.isNull ? 0 : i.width * i.height
    }

    /// System Settings' main window on screen, in AppKit coordinates.
    private static func systemSettingsWindow() -> CGRect? {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: SystemAccess.systemSettingsID).map(\.processIdentifier))
        guard !pids.isEmpty, let primary = NSScreen.screens.first?.frame.height,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let frames = list.compactMap { info -> CGRect? in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  info[kCGWindowLayer as String] as? Int == 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds)
        }
        return GuidePlacement.mainWindow(frames).map { GuidePlacement.flipped($0, primaryHeight: primary) }
    }
}

/// Where the guide goes. Pure, for tests.
enum GuidePlacement {
    /// Which side of the System Settings window the panel is on. `over`: inside it, along its bottom edge.
    enum Side: Equatable { case below, right, left, over }
    static let gap: CGFloat = 10

    /// The window that counts: the biggest one, past the size of a dialog.
    static func mainWindow(_ frames: [CGRect]) -> CGRect? {
        frames.filter { $0.width >= 400 && $0.height >= 300 }.max { $0.width * $0.height < $1.width * $1.height }
    }

    /// From the window server's coordinates (y down from the main screen's top) to AppKit's (y up from its bottom).
    static func flipped(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// Below the window when there's room, else beside it, else over its bottom edge. Without a window, at the
    /// bottom of the screen.
    static func place(_ size: CGSize, by window: CGRect?, on screen: CGRect) -> (origin: CGPoint, side: Side) {
        func x(_ mid: CGFloat) -> CGFloat { max(screen.minX, min(mid - size.width / 2, screen.maxX - size.width)) }
        guard let window else { return (CGPoint(x: x(screen.midX), y: screen.minY + 40), .below) }
        let below = window.minY - gap - size.height
        if below >= screen.minY { return (CGPoint(x: x(window.midX), y: min(below, screen.maxY - size.height)), .below) }
        let y = max(screen.minY, min(window.midY - size.height / 2, screen.maxY - size.height))
        if window.maxX + gap + size.width <= screen.maxX { return (CGPoint(x: window.maxX + gap, y: y), .right) }
        if window.minX - gap - size.width >= screen.minX { return (CGPoint(x: window.minX - gap - size.width, y: y), .left) }
        return (CGPoint(x: x(window.midX), y: max(screen.minY, window.minY) + gap), .over)
    }

    /// Shown while System Settings or Dustbunny is in front; macOS's password prompt and other apps get the room.
    /// Without a window to sit by, it waits a moment for one, then shows anyway.
    static func visible(frontmost: String?, own: String?, windowFound: Bool, waited: TimeInterval) -> Bool {
        guard let frontmost, frontmost == SystemAccess.systemSettingsID || frontmost == own else { return false }
        return windowFound || waited > 3
    }
}

@MainActor @Observable
final class GuideModel {
    var guide = SettingsGuide.login
    var side = GuidePlacement.Side.below
    var done = false
}

struct SettingsGuideView: View {
    let model: GuideModel
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 16) {
            picture.frame(width: 64, height: 84)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.done ? "Done, thank you!" : model.guide.title)
                    .font(.rounded(15, .bold)).foregroundStyle(Theme.ink)
                Text(model.done ? "Dustbunny has noticed the change." : model.guide.detail)
                    .font(.rounded(12.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
                .buttonStyle(.borderless).foregroundStyle(Theme.muted)
                .help("Close this guide").accessibilityLabel("Close this guide")
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(16)
        .frame(width: 470, height: 124)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [Theme.bgTop, Theme.bgBottom], startPoint: .top, endPoint: .bottom))
        }
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.lavender.opacity(0.5), lineWidth: 1.5) }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder private var picture: some View {
        if model.done {
            DustBunny(mood: .happy, size: 60, animated: false)
        } else if model.guide.dragsIcon {
            VStack(spacing: 6) {
                arrow
                AppIconDragSource().frame(width: 52, height: 52)
                    .overlay { ghost }
                    .help("Drag me into the list")
                    .accessibilityLabel("Dustbunny's icon, to drag into the Full Disk Access list")
            }
        } else {
            VStack(spacing: 6) {
                arrow
                Image(nsImage: AppIconDragSource.icon).resizable().frame(width: 52, height: 52).accessibilityHidden(true)
            }
        }
    }

    /// A faint copy of the icon that leaves towards the list, over and over, to show what to do. It takes no clicks.
    @ViewBuilder private var ghost: some View {
        if !reduceMotion, model.side == .below || model.side == .over {
            Moving(motion: LayerMotion(shift: .init(from: 0, to: 44), opacity: .init(from: 0.75, to: 0), duration: 1.6, eased: true)) {
                Image(nsImage: AppIconDragSource.icon).resizable().frame(width: 52, height: 52)
            }
            .frame(width: 52, height: 52).accessibilityHidden(true)
        }
    }

    /// Points at the System Settings window, moving gently unless the person asked for less motion.
    @ViewBuilder private var arrow: some View {
        let image = Image(systemName: Self.arrow(model.side)).font(.system(size: 17, weight: .heavy)).foregroundStyle(Theme.pink)
        if reduceMotion {
            image.frame(width: 24, height: 24).accessibilityHidden(true)
        } else {
            Moving(motion: .float(amplitude: 3, period: 1.2)) { image.frame(width: 24, height: 24) }
                .frame(width: 24, height: 24).accessibilityHidden(true)
        }
    }

    static func arrow(_ side: GuidePlacement.Side) -> String {
        switch side {
        case .below, .over: return "arrow.up"
        case .right: return "arrow.left"
        case .left: return "arrow.right"
        }
    }
}

/// Dustbunny's own icon, to drag into a list in System Settings. AppKit's own dragging: it starts on the first
/// click, while System Settings stays in front.
struct AppIconDragSource: NSViewRepresentable {
    static var icon: NSImage { NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath) }

    func makeNSView(context: Context) -> SourceView { SourceView() }
    func updateNSView(_ view: SourceView, context: Context) {}

    final class SourceView: NSView, NSDraggingSource {
        private let icon = AppIconDragSource.icon

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func draw(_ dirtyRect: NSRect) { icon.draw(in: bounds) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) {}

        override func mouseDragged(with event: NSEvent) {
            let item = Self.item()
            item.setDraggingFrame(bounds, contents: icon)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        /// The app itself, as a file.
        static func item() -> NSDraggingItem { NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL) }

        /// Never a move: Dustbunny stays where it is, wherever it's dropped.
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .link] : []
        }
    }
}
