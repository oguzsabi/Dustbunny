import SwiftUI
import AppKit
import UserNotifications
import DustbunnyCore

/// A deleted app that left files in the Library, offered for cleaning.
struct LeftoverOffer: Identifiable, Equatable {
    let app: KnownApp
    let traces: [AppTrace]
    /// Measured sizes by path; a container is left unmeasured without Full Disk Access (macOS would ask).
    let sizes: [String: Int64]
    let date: Date
    var id: String { app.bundleID }
    var bytes: Int64 { sizes.values.reduce(0, +) }
}

/// Notices apps disappearing from the Applications folders, however they went, and offers to clean up
/// what they left. It watches the folders while Dustbunny runs (in the menu bar or with a window open) and
/// remembers the apps it saw, so an app deleted while Dustbunny was closed is noticed at the next launch.
/// Only reads: what the person picks afterwards goes through the usual confirm, `PathGuard` and the Trash.
@MainActor @Observable
final class LeftoverWatcher {
    static let shared = LeftoverWatcher()
    /// The apps seen last time, as JSON.
    nonisolated static let knownKey = "knownApps"
    /// The name of every app seen, by bundle ID in lowercase, kept after the app is gone to name what it left.
    nonisolated static let namesKey = "appNames"
    /// Settings: tell the person when a deleted app left files (on by default). Off, they're still listed in
    /// Leftovers, only without the note or notification.
    static let offerKey = "offerLeftovers"
    /// The deleted apps still on offer, so a click on the notification after a restart still finds them.
    static let pendingKey = "leftoverOffers"

    var offers: [LeftoverOffer] = [] {
        didSet {
            Self.savePending(offers.map { Pending(app: $0.app, date: $0.date) })
            AppModel.shared?.listLeftovers()
        }
    }

    struct Pending: Codable, Equatable {
        let app: KnownApp
        let date: Date
    }

    @ObservationIgnored private var folders: [URL] = []
    @ObservationIgnored private var home = FileManager.default.homeDirectoryForCurrentUser
    /// Kept up to date by `SystemAccess`.
    @ObservationIgnored var fullDiskAccess = false
    @ObservationIgnored private var sources: [DispatchSourceFileSystemObject] = []
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var checking = false
    @ObservationIgnored private var checkAgain = false
    /// Apps Dustbunny moved itself together with all their data.
    @ObservationIgnored private var movedByDustbunny: Set<String> = []

    static var offering: Bool { UserDefaults.standard.object(forKey: offerKey) as? Bool ?? true }

    func start(folders: [URL], home: URL, fullDiskAccess: Bool) {
        self.folders = folders
        self.home = home
        self.fullDiskAccess = fullDiskAccess
        Task {
            await restorePending()
            scheduleCheck(after: .zero)
        }
    }

    /// Brings back the offers from before a restart, checked again as a new one is: the app must still be
    /// gone (not reinstalled meanwhile), its ID one that may be offered, and its files still there. The saved
    /// list is only a reminder of which apps; their files are found on disk again.
    private func restorePending() async {
        let pending = Self.loadPending()
        guard !pending.isEmpty else { return }
        let home = self.home, fda = fullDiskAccess, folders = self.folders
        offers = await Task.detached(priority: .utility) {
            let now = AppTraces.installedApps(in: folders)
            let gone = Set(RemovedApps.gone(known: pending.map(\.app), now: now, copyElsewhere: Self.copyOutsideTrash)
                .map(\.bundleID))
            return pending.filter { gone.contains($0.app.bundleID) }.compactMap {
                Self.offer(for: $0.app, date: $0.date, home: home, fullDiskAccess: fda, installed: now)
            }
        }.value
    }

    /// The offers whose app is still gone: one reinstalled (or found elsewhere) is dropped, as its files are
    /// in use again.
    nonisolated static func stillGone(_ offers: [LeftoverOffer], now: [InstalledApp],
                                      copyElsewhere: (String) -> Bool) -> [LeftoverOffer] {
        let gone = Set(RemovedApps.gone(known: offers.map(\.app), now: now, copyElsewhere: copyElsewhere).map(\.bundleID))
        return offers.filter { gone.contains($0.app.bundleID) }
    }

    /// Paths Clean up just moved, and among them the apps whose data all went too: those aren't offered, there's
    /// nothing left. An app moved without its data, or with only part of it, still is: a second chance to clean
    /// it up. Offered files among the paths are done.
    func noteMoved(_ paths: Set<String>, appsWithTheirFiles: Set<String>) {
        movedByDustbunny.formUnion(appsWithTheirFiles)
        offers = offers.compactMap { offer in
            let left = offer.traces.filter { !Cleaner.isGone(PathGuard.resolveParent($0.url).path, in: paths) }
            if left.isEmpty { return nil }
            return left.count == offer.traces.count ? offer
                : LeftoverOffer(app: offer.app, traces: left, sizes: offer.sizes, date: offer.date)
        }
    }

    func dismiss(_ offer: LeftoverOffer) {
        offers.removeAll { $0.id == offer.id }
    }

    /// Changes come in bursts (an app being copied or moved touches the folder many times), so look a
    /// moment after the last one.
    private func scheduleCheck(after delay: Duration = .seconds(3)) {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.check()
        }
    }

    private func check() async {
        // Mid-clean, an app Dustbunny is moving isn't in `movedByDustbunny` yet: look once the clean is done.
        if AppModel.shared?.cleaning == true { return scheduleCheck() }
        if checking { checkAgain = true; return }
        checking = true
        defer {
            checking = false
            if checkAgain { checkAgain = false; scheduleCheck() }
        }
        let folders = self.folders
        var now = await Task.detached(priority: .utility) { AppTraces.installedApps(in: folders) }.value
        let kept = Self.stillGone(offers, now: now, copyElsewhere: Self.copyOutsideTrash)
        if kept != offers { offers = kept }
        AppModel.shared?.dropLeftovers(ofInstalled: now)
        guard let known = Self.loadKnown() else {
            // First run: nothing to compare with yet.
            Self.saveKnown(RemovedApps.snapshot(now))
            watch()
            return
        }
        var gone = RemovedApps.gone(known: known, now: now, skip: movedByDustbunny, copyElsewhere: Self.copyOutsideTrash)
        if !gone.isEmpty {
            // An updater may take the old copy away a little before putting the new one in: look again.
            try? await Task.sleep(for: .seconds(5))
            now = await Task.detached(priority: .utility) { AppTraces.installedApps(in: folders) }.value
            gone = RemovedApps.gone(known: gone, now: now, skip: movedByDustbunny, copyElsewhere: Self.copyOutsideTrash)
        }
        Self.saveKnown(RemovedApps.snapshot(now))
        movedByDustbunny.removeAll()
        watch()
        guard !gone.isEmpty else { return }

        let home = self.home, fda = fullDiskAccess, installed = now
        let found = await Task.detached(priority: .utility) {
            gone.compactMap { Self.offer(for: $0, date: Date(), home: home, fullDiskAccess: fda, installed: installed) }
        }.value
        guard !found.isEmpty else { return }
        let ids = Set(found.map(\.id))
        offers = found + offers.filter { !ids.contains($0.id) }
        // Only what Leftovers lists: files you chose never to see, or the guard refuses, aren't worth a note.
        let shown = AppModel.shared.map { $0.listed(found) } ?? found
        if Self.offering, !shown.isEmpty { LeftoverAlert.show(shown) }
    }

    /// What `app` left in the Library, measured; nil when it left nothing.
    nonisolated static func offer(for app: KnownApp, date: Date, home: URL, fullDiskAccess: Bool,
                                  installed: [InstalledApp]) -> LeftoverOffer? {
        let traces = RemovedApps.leftovers(of: app, home: home, installed: installed)
        guard !traces.isEmpty else { return nil }
        let sizes = Dictionary(traces.compactMap { t -> (String, Int64)? in
            let place = t.url.deletingLastPathComponent().lastPathComponent
            if !fullDiskAccess && (place == "Containers" || place == "Group Containers") { return nil }
            return (t.url.path, DiskSize.allocated(t.url))
        }, uniquingKeysWith: { a, _ in a })
        return LeftoverOffer(app: app, traces: traces, sizes: sizes, date: date)
    }

    static func loadPending(_ d: UserDefaults = .standard) -> [Pending] {
        guard let data = d.data(forKey: pendingKey) else { return [] }
        return (try? JSONDecoder().decode([Pending].self, from: data)) ?? []
    }

    static func savePending(_ list: [Pending], _ d: UserDefaults = .standard) {
        if list.isEmpty { d.removeObject(forKey: pendingKey) }
        else if let data = try? JSONEncoder().encode(list) { d.set(data, forKey: pendingKey) }
    }

    /// Watches each Applications folder and its subfolders (Utilities, Setapp) for apps coming and going.
    private func watch() {
        for s in sources { s.cancel() }
        sources = []
        let fm = FileManager.default
        var dirs = folders
        for f in folders {
            let subs = (try? fm.contentsOfDirectory(at: f, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                     options: [.skipsHiddenFiles])) ?? []
            dirs += subs.filter {
                $0.pathExtension != "app"
                    && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
            }
        }
        for dir in dirs {
            let fd = open(dir.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                                   queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleCheck() } }
            source.setCancelHandler { close(fd) }
            source.resume()
            sources.append(source)
        }
    }

    /// Whether macOS knows a copy of the app that isn't in a Trash and is still on disk (one moved to another
    /// folder, or on another drive).
    nonisolated static func copyOutsideTrash(_ bundleID: String) -> Bool {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID).contains {
            !RemovedApps.isInTrash($0.path) && FileManager.default.fileExists(atPath: $0.path)
        }
    }

    /// Whether macOS knows another copy of `app`, outside a Trash: one on another drive, say, using the same data.
    nonisolated static func hasAnotherCopy(_ app: InstalledApp) -> Bool {
        isAnotherCopy(NSWorkspace.shared.urlsForApplications(withBundleIdentifier: app.bundleID).map(\.path), of: app.url, drives: networkDrives())
    }

    /// Where network drives are mounted, as the system remembers it: none is asked.
    nonisolated static func networkDrives() -> [String] {
        var list: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&list, MNT_NOWAIT)
        guard count > 0, let list else { return [] }
        defer { free(list) }
        return UnsafeBufferPointer(start: list, count: Int(count)).filter { $0.f_flags & UInt32(MNT_LOCAL) == 0 }.map {
            withUnsafeBytes(of: $0.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
    }

    /// Whether one of `places` is another copy of the app at `app`. One on a network drive (`drives`) counts without a
    /// look: a request from Finder comes this far, and a drive that no longer answers would stop Dustbunny.
    nonisolated static func isAnotherCopy(_ places: [String], of app: URL, drives: [String],
                                          look: (String) -> String? = { FileManager.default.fileExists(atPath: $0) ? URL(fileURLWithPath: $0).resolvingSymlinksInPath().path : nil }) -> Bool {
        let own = app.resolvingSymlinksInPath().path
        return places.contains { place in
            if place == own || place == app.path || RemovedApps.isInTrash(place) { return false }
            let drive = drives.contains { $0 != "/" && place.hasPrefix($0 + "/") && !own.hasPrefix($0 + "/") }
            return drive || look(place).map { $0 != own } ?? false
        }
    }

    static func loadKnown(_ d: UserDefaults = .standard) -> [KnownApp]? {
        guard let data = d.data(forKey: knownKey) else { return nil }
        return try? JSONDecoder().decode([KnownApp].self, from: data)
    }

    static func saveKnown(_ apps: [KnownApp], _ d: UserDefaults = .standard) {
        // Before the list is replaced: the names in it are the ones about to be forgotten.
        let names = loadNames(d).merging(apps.map { ($0.bundleID.lowercased(), $0.name) }) { _, new in new }
        if names != d.dictionary(forKey: namesKey) as? [String: String] { d.set(names, forKey: namesKey) }
        if let data = try? JSONEncoder().encode(apps) { d.set(data, forKey: knownKey) }
    }

    nonisolated static func loadNames(_ d: UserDefaults = .standard) -> [String: String] {
        let names = d.dictionary(forKey: namesKey) as? [String: String] ?? [:]
        guard let data = d.data(forKey: knownKey), let known = try? JSONDecoder().decode([KnownApp].self, from: data) else { return names }
        return names.merging(known.map { ($0.bundleID.lowercased(), $0.name) }) { _, new in new }
    }

    /// The name of an app that is gone: as Dustbunny last saw it, else as it's called in the Trash.
    nonisolated static func goneAppName(_ bundleID: String, names: [String: String]) -> String? {
        names[bundleID.lowercased()]
            ?? NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID).first?.deletingPathExtension().lastPathComponent
    }
}

/// Tells the person about leftovers: a small window under the menu bar icon, or a macOS notification when
/// the icon isn't there.
@MainActor
enum LeftoverAlert {
    private static var panel: NSPanel?
    /// Set while the note that's up came through `note`: what to do when another takes its place unanswered, and
    /// whether any other note may.
    private static var up: (id: String, replaced: () -> Void, givesWay: Bool)?
    /// Where the menu bar icon is; tests put one off the screen.
    static var findIcon: () -> NSRect? = menuBarIconFrame

    static func show(_ offers: [LeftoverOffer]) {
        if let icon = findIcon() {
            up?.replaced()
            showPanel(text(offers), button: "Review…", action: review, under: icon)
        } else {
            notify(offers)
        }
    }

    /// Another short note, told the same way (`StorageAlerts`, `ScheduledScan`). It replaces a note that's up only if
    /// that one gives way, and never makes macOS ask about notifications. False when it wasn't shown.
    /// `replaced` is called when another note takes its place before anyone answered it.
    static func note(_ text: (title: String, body: String), id: String, givesWay: Bool = false, button: String,
                     replaced: @escaping () -> Void, action: @escaping () -> Void) async -> Bool {
        guard await canTell(givesWay: givesWay) else { return false }
        if let icon = findIcon() {
            up?.replaced()
            showPanel(text, button: button, action: { dismiss(); action() }, under: icon)
            up = (id, replaced, givesWay)
            return true
        }
        guard canNotify else { return false }
        return (try? await UNUserNotificationCenter.current().add(request(text, id: id))) != nil
    }

    /// Whether `note` could tell the person now. Never makes macOS ask about notifications.
    static func canTell(givesWay: Bool) async -> Bool {
        if findIcon() != nil {
            return mayShow(noteUp: panel != nil, upGivesWay: up?.givesWay ?? false, givesWay: givesWay)
        }
        guard canNotify else { return false }
        return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized
    }

    /// One note at a time: the first stays, unless it gives way and the new one doesn't.
    nonisolated static func mayShow(noteUp: Bool, upGivesWay: Bool, givesWay: Bool) -> Bool {
        !noteUp || (upGivesWay && !givesWay)
    }

    private nonisolated static func request(_ text: (title: String, body: String), id: String) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        return UNNotificationRequest(identifier: id, content: content, trigger: nil)
    }

    static func dismiss() {
        panel?.orderOut(nil)
        panel = nil
        up = nil
    }

    /// Closes the note shown with this ID, if it's still up: what it says no longer holds.
    static func dismiss(_ id: String) {
        if up?.id == id { dismiss() }
    }

    /// Opens the Leftovers screen with the deleted apps' files listed.
    static func review() {
        dismiss()
        openMain { $0.reviewLeftovers() }
    }

    /// Shows the main window, on what `show` opens.
    static func openMain(_ show: (AppModel) -> Void) {
        if let model = AppModel.shared { show(model) }
        if let open = MonitorWindows.opener {
            MonitorWindows.openMain(open)
        } else if let window = NSApp.windows.first(where: { MonitorWindows.isMainWindow($0, includeClosed: true) }) {
            // No SwiftUI opener kept yet: show the main window AppKit still holds.
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// The menu bar icon's frame, if it shows on a screen (not turned off, nor hidden behind the notch).
    static func menuBarIconFrame() -> NSRect? {
        guard UserDefaults.standard.object(forKey: "showMenuBarMonitor") as? Bool != false else { return nil }
        return NSApp.windows.first { w in
            w.className.contains("NSStatusBarWindow") && w.isVisible && w.frame.width > 0
                && NSScreen.screens.contains { $0.frame.contains(NSPoint(x: w.frame.midX, y: w.frame.midY)) }
        }?.frame
    }

    private static func showPanel(_ text: (title: String, body: String), button: String, action: @escaping () -> Void, under icon: NSRect) {
        dismiss()
        let view = LeftoverAlertView(text: text, button: button, review: action, close: dismiss)
        let host = NSHostingView(rootView: view)
        host.frame.size = host.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentView = host
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.setFrameOrigin(origin(for: p.frame.size, under: icon,
                                in: NSScreen.screens.first { $0.frame.intersects(icon) }?.visibleFrame ?? icon))
        p.orderFrontRegardless()
        panel = p
    }

    /// Hanging from the icon, centred on it, kept on the screen.
    nonisolated static func origin(for size: CGSize, under icon: CGRect, in screen: CGRect) -> CGPoint {
        let x = min(max(icon.midX - size.width / 2, screen.minX + 6), screen.maxX - size.width - 6)
        return CGPoint(x: x, y: icon.minY - 6 - size.height)
    }

    nonisolated static func text(_ offers: [LeftoverOffer]) -> (title: String, body: String) {
        let bytes = offers.reduce(0) { $0 + $1.bytes }
        let items = offers.reduce(0) { $0 + $1.traces.count }
        let size = bytes > 0 ? ", \(Bytes.format(bytes))," : ""
        let title = offers.count == 1 ? "\(offers[0].app.name) left files behind"
            : "\(offers.count) deleted apps left files behind"
        return (title, "\(items) item\(items == 1 ? "" : "s")\(size) still in your Library. Nothing moves until you pick and confirm.")
    }

    /// Only a real app may use notifications: without a bundle (tests, the command line) asking macOS would crash.
    nonisolated static var canNotify: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    private static func notify(_ offers: [LeftoverOffer]) {
        guard canNotify else { return }
        let t = text(offers)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            UNUserNotificationCenter.current().add(request(t, id: "leftovers"))
        }
    }

    /// Clicking the notification opens the list. Set as early as possible so a click is never missed.
    static func listenForClicks() {
        guard canNotify else { return }
        UNUserNotificationCenter.current().delegate = LeftoverNotificationClicks.shared
    }
}

final class LeftoverNotificationClicks: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = LeftoverNotificationClicks()

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.identifier
        Task { @MainActor in
            switch Self.told(by: id) {
            case .storage(let kind): StorageAlerts.open(kind)
            case .scheduledScan: ScheduledScan.open()
            case .leftovers: LeftoverAlert.review()
            }
        }
        completionHandler()
    }

    enum Told: Equatable { case storage(StorageAlerts.Kind), scheduledScan, leftovers }

    /// What a notification with this ID was about.
    static func told(by id: String) -> Told {
        if let kind = StorageAlerts.Kind.allCases.first(where: { $0.notificationID == id }) { return .storage(kind) }
        return id == ScheduledScan.notificationID ? .scheduledScan : .leftovers
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }
}

/// The note under the menu bar icon.
struct LeftoverAlertView: View {
    let text: (title: String, body: String)
    var button = "Review…"
    let review: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                DustBunny(mood: .calm, size: 40, animated: false)
                VStack(alignment: .leading, spacing: 4) {
                    Text(text.title).font(.rounded(14, .bold)).foregroundStyle(Theme.ink)
                    Text(text.body).font(.rounded(12.5)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Not now", action: close).buttonStyle(SoftButtonStyle())
                Button(button, action: review).buttonStyle(SoftButtonStyle(tint: Theme.peach))
            }
        }
        .padding(16)
        .frame(width: 330)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(colors: [Theme.bgTop, Theme.bgBottom], startPoint: .top, endPoint: .bottom))
        }
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.cardLine) }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
