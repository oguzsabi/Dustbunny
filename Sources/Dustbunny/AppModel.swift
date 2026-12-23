import SwiftUI
import AppKit
import DustbunnyCore

/// Tries a normal move to the Trash; if macOS refuses (an app owned by the system),
/// asks Finder, which can ask for your password.
struct SmartTrasher: Trasher {
    /// Where Finder put `url`. Its map can key the item by another spelling of the same path, so with one
    /// item the only entry is the answer; without it, Put back wouldn't know where it went.
    static func landed(_ url: URL, in map: [URL: URL]) -> URL? {
        map[url] ?? map.first { $0.key.standardizedFileURL.path == url.standardizedFileURL.path }?.value
            ?? (map.count == 1 ? map.values.first : nil)
    }

    func trash(_ url: URL) async throws -> URL? {
        do {
            return try await FileManagerTrasher().trash(url)
        } catch let e as NSError where e.domain == NSCocoaErrorDomain && e.code == NSFileWriteNoPermissionError {
            return try await withCheckedThrowingContinuation { cont in
                DispatchQueue.main.async {
                    NSWorkspace.shared.recycle([url]) { map, err in
                        if let err { cont.resume(throwing: err) } else { cont.resume(returning: SmartTrasher.landed(url, in: map)) }
                    }
                }
            }
        }
    }
}

/// Moves an item macOS protects to the Trash through Finder, which asks for the password itself (Dustbunny
/// never sees it). Sent as an Apple event carrying the file, never as script text. Uses the Automation
/// permission Dustbunny already has for emptying the Trash.
struct FinderTrasher: Trasher {
    enum Refused: LocalizedError, Equatable {
        /// The drive has no Trash: Finder would delete for good, so it isn't asked.
        case noTrash
        /// Finder answered, but the item is still there.
        case notMoved
        /// An Apple event error from Finder.
        case finder(Int)

        var errorDescription: String? {
            switch self {
            case .noTrash: return "This drive has no Trash, so Finder would delete it for good. Dustbunny left it alone."
            case .notMoved: return "Finder didn't move it. Drag it to the Trash in Finder."
            case .finder(-128): return "You cancelled, so it stayed."
            case .finder(-1743): return "Dustbunny isn't allowed to ask Finder. Turn on “Ask Finder to move things” in Dustbunny's Settings, or drag it to the Trash in Finder."
            case .finder(-1712): return "Finder didn't answer in time. Look in the Trash, or drag it there in Finder."
            case .finder(let code): return "Finder couldn't move it (error \(code)). Drag it to the Trash in Finder."
            }
        }
    }

    func trash(_ url: URL) async throws -> URL? {
        let id = MoveCheck.fileNumber(url)
        // Never ask Finder where there's no Trash: it would offer to delete the item for good.
        guard let trash = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: url, create: false)
        else { throw Refused.noTrash }
        // Waits while the person types the password, so off the main thread.
        try await Task.detached { try FinderTrasher.askFinder(url) }.value
        // Only what really left counts: never record a move that didn't happen.
        if let id, MoveCheck.fileNumber(url) == id { throw Refused.notMoved }
        guard let id else { return nil }
        return MoveCheck.landed(fileID: id, in: trash)
    }

    private static func askFinder(_ url: URL) throws {
        let finder = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAEDelete),
                                           targetDescriptor: finder, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(fileURL: url), forKeyword: keyDirectObject)
        let reply: NSAppleEventDescriptor
        do {
            reply = try event.sendEvent(options: [.waitForReply], timeout: 300)
        } catch let e as NSError {
            throw Refused.finder(e.code)
        }
        // Finder can also answer with an error inside its reply (a cancelled password, a refused item).
        if let code = reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value, code != 0 {
            throw Refused.finder(Int(code))
        }
    }
}

/// Finder (or the root helper, when it's on and takes the item) for the one item macOS protects, the usual way for
/// the files that go with it.
struct OneByFinderTrasher: Trasher {
    let finderPath: String
    var finder: any Trasher = FinderTrasher()
    var usual: any Trasher = SmartTrasher()

    func trash(_ url: URL) async throws -> URL? {
        try await (url.path == finderPath ? finder : usual).trash(url)
    }
}

/// Rule ids for picks made outside a scan; they aren't in `Rules.all`.
enum ManualRule {
    static let spaceMap = "space-map"
    static let uninstall = "uninstall"
    static let launchAgent = "launch-agent"
    static let duplicates = "duplicates"
    static let similarImages = "similar-images"
    /// Files a deleted app left behind, offered by `LeftoverWatcher`.
    static let removedApp = "removed-app"
    /// The scan's rule for data whose app is gone; this one is in `Rules.all`.
    static let orphans = "orphans"
}

@Observable
@MainActor
final class AppModel {
    enum Phase { case idle, scanning, scanned }

    /// The screens on the way to the one on show; see `NavTrail`.
    private(set) var trail = NavTrail()
    /// The last tools used that aren't always in the sidebar; see `RecentTools`.
    private(set) var recentTools = RecentTools(used: SidebarLayout.loadRecents())
    /// The Recently used rows, in the sidebar's order.
    var recents: [Screen] { recentTools.shown }
    /// The screen on show.
    var screen: Screen { trail.current }

    /// Opens a screen from the sidebar, starting a new trail.
    func open(_ screen: Screen) { trail.open(screen); noteShown() }
    /// Goes to a screen from inside another, so the back button leads back.
    func go(_ screen: Screen) { trail.go(screen); noteShown() }
    func back(to index: Int? = nil) { trail.back(to: index); noteShown() }

    private func noteShown() {
        if screen != .uninstaller { uninstaller.forgetAsked(); uninstaller.open = nil }
        var updated = recentTools
        updated.note(screen)
        guard updated != recentTools else { return }
        recentTools = updated
        SidebarLayout.save(updated.used)
    }
    var phase: Phase = .idle
    var scanStep = ""
    var scanFraction = 0.0

    var findings: [Finding] = []
    /// Findings from tools with their own scan button (Large Files, Downloads, Mail, Duplicates, Uninstaller…).
    var extra: [Finding] = []
    var scanningAreas: Set<Area> = []
    var scannedAreas: Set<Area> = []

    var selected: Set<String> = [] { didSet { dropFilesOfUnpickedApps(was: oldValue) } }
    /// For each app picked in the Uninstaller, its files: they go only if the app goes, and are unpicked with it.
    var uninstallFiles: [String: Set<String>] = [:]
    /// Of those, the ones that are surely no other app's: what "Also move its data" takes.
    private(set) var uninstallData: [String: Set<String>] = [:]
    var ignored: Set<String> {
        didSet {
            UserDefaults.standard.set(Array(ignored), forKey: AppModel.ignoredKey)
            let kept = ignoredAreas.filter { ignored.contains($0.key) }
            if kept != ignoredAreas { ignoredAreas = kept }
        }
    }
    /// The area each hidden item was hidden in, to list them by category. Items hidden before categories were kept have none.
    private(set) var ignoredAreas: [String: String] {
        didSet { UserDefaults.standard.set(ignoredAreas, forKey: AppModel.ignoredAreasKey) }
    }
    var projectRoots: [URL] {
        didSet { UserDefaults.standard.set(projectRoots.map(\.path), forKey: AppModel.projectRootsKey) }
    }

    var history: [CleanupSession] { didSet { refreshTrash() } }
    /// For each session, how many of its items Put back could still find, and whether all the others are
    /// known to be out of the Trash, so History offers Put back only where it can work and says why not.
    /// Checked again whenever History changes, shows, or the app comes forward (the Trash may have been
    /// emptied from the Dock meanwhile).
    private(set) var putBack: [UUID: PutBackSummary] = [:]

    struct PutBackSummary: Equatable {
        var inTrash = 0
        var allOthersOut = true
    }

    /// What's in the Trash, for Empty Trash: off when there's nothing to empty. Without Full Disk Access it stays
    /// unknown, and Empty Trash stays on.
    private(set) var trash = TrashContents.unknown
    private var trashCheck = 0

    /// Looks again at what the Trash holds and what Put back can still find.
    func refreshTrash() {
        refreshPuttableBack()
        trashCheck += 1
        guard hasFullDiskAccess else { trash = .unknown; return }
        let check = trashCheck, home = home
        // Off the main thread: a sleeping or far-away drive can take its time to answer.
        Task {
            let now = await Task.detached(priority: .userInitiated) { TrashContents.of(TrashContents.folders(home: home)) }.value
            if check == trashCheck && now != trash { trash = now }
        }
    }

    private func refreshPuttableBack() {
        let now = Dictionary(uniqueKeysWithValues: history.map { s in
            // Nothing to ask the disk about once it's put back.
            (s.id, PutBackSummary(inTrash: Cleaner.puttableBack(s),
                                  allOthersOut: s.restored || !s.records.contains { Cleaner.putBackState($0) == .unknown }))
        })
        if now != putBack { putBack = now }
    }
    var running: [RunningApp] = []
    var disk: (free: Int64, total: Int64)?

    /// Followed live by `SystemAccess`, like the switches in Settings.
    var hasFullDiskAccess: Bool { access.now.fullDiskAccess }
    @ObservationIgnored private let access: SystemAccess
    var fdaBannerDismissed = false
    var showFullDiskAccessHelp = false
    var showPrivacy = false
    var showWelcome = !UserDefaults.standard.bool(forKey: "welcomed")

    /// The picks the confirm shows, frozen when it opens: only these are cleaned, even if a scan finishing
    /// or a click elsewhere picks more while it's open.
    private(set) var confirmShown: Set<String> = []
    var showConfirm = false {
        didSet {
            if showConfirm && !oldValue { confirmShown = Set(selectedFindings.map(\.id)) }
            // The box is off again the next time: what it picked was for this confirm only.
            if !showConfirm && !pickedByBox.isEmpty { selected.subtract(pickedByBox); pickedByBox = [] }
            // Picks whose app opened meanwhile were kept for the confirm's list only.
            if !showConfirm && oldValue { setRunning(running) }
            // Said in the sheet; in the window it would say again what's no longer so.
            if !showConfirm && oldValue && notice == FinderService.Refusal.busy.sentence { notice = nil }
        }
    }
    /// What the confirm's "Also move its data" box picked, apart from files the person picked one by one.
    private var pickedByBox: Set<String> = []
    /// What the confirm lists and what Clean moves.
    var confirmPicks: [Finding] { Cleaner.confirmed(selectedFindings, shown: confirmShown) }
    var cleaning = false
    var cleanProgress = 0.0
    var lastSession: CleanupSession?
    var showResult = false
    var notice: String?

    nonisolated static let home = FileManager.default.homeDirectoryForCurrentUser
    let home = AppModel.home
    let applicationFolders = AppModel.applicationFolders(home: AppModel.home)
    private let store: HistoryStore
    let spaceMap = SpaceMapModel()
    let uninstaller = UninstallerModel()
    let closer = AppCloser()
    let duplicates = CopiesModel(kind: .duplicates, home: AppModel.home)
    let similar = CopiesModel(kind: .similar, home: AppModel.home)
    /// Home and the Applications folders don't change while the app runs, so one guard does.
    let pathGuard: PathGuard

    /// The app's one model, for what starts outside SwiftUI (the leftovers alert and its notification).
    static weak var shared: AppModel?

    /// Tests give their own guard, for a made-up home, and their own answer on Full Disk Access.
    init(store: HistoryStore = .standard, pathGuard: PathGuard? = nil, access: SystemAccess? = nil) {
        self.store = store
        self.access = access ?? .shared
        self.pathGuard = pathGuard ?? PathGuard(home: AppModel.home, applicationFolders: applicationFolders, tempFolders: Rules.tempFolders())
        ignored = AppModel.savedIgnored(UserDefaults.standard.stringArray(forKey:))
        ignoredAreas = UserDefaults.standard.dictionary(forKey: AppModel.ignoredAreasKey) as? [String: String] ?? [:]
        projectRoots = AppModel.savedProjectRoots(UserDefaults.standard.stringArray(forKey:), home: AppModel.home)
        history = store.load()
        AppModel.shared = self
        refreshTrash()
        spaceMap.avoid = SpaceMapScanner.avoided(home: home, fullDiskAccess: hasFullDiskAccess)
        refreshRunning()
        refreshDisk()
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshRunning() }
            }
        }
    }

    // MARK: state

    nonisolated static func runningApps() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard let bid = app.bundleIdentifier else { return nil }
            return RunningApp(bundleID: bid, name: app.localizedName ?? bid,
                              isExtension: app.bundleURL?.pathExtension.lowercased() == "appex", pid: app.processIdentifier,
                              canQuit: app.processIdentifier != getpid() && app.bundleURL?.path.hasPrefix("/System/Library/") != true)
        }
    }

    func refreshRunning() {
        setRunning(AppModel.runningApps())
    }

    func setRunning(_ apps: [RunningApp]) {
        running = apps
        closer.keep(apps)
        // While the confirm or its result is up nothing leaves its list unseen: it says which app is open, with a
        // button to quit it. What's still open when it's time to move stays; `Cleaner` asks macOS for each item.
        guard !showConfirm else { return }
        // An app opened since it was picked can't be cleaned now.
        let byID = Dictionary(allFindings.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        selected = selected.filter { id in byID[id].map { pickLock($0) == nil } ?? false }
    }

    /// Drops picks whose finding is gone from every list.
    private func pruneSelection() {
        selected.formIntersection(allFindings.map(\.id))
    }

    func refreshAccess() {
        access.refreshFullDiskAccess()
        spaceMap.avoid = SpaceMapScanner.avoided(home: home, fullDiskAccess: hasFullDiskAccess)
    }

    /// Called by `SystemAccess` when Full Disk Access was turned on or off, in Dustbunny or in System Settings.
    func fullDiskAccessChanged() {
        refreshTrash()
        spaceMap.avoid = SpaceMapScanner.avoided(home: home, fullDiskAccess: hasFullDiskAccess)
    }

    func refreshDisk() {
        disk = DiskSize.volume(for: home)
    }

    var allFindings: [Finding] { findings + extra }

    func items(in area: Area) -> [Finding] {
        guard area != .leftovers else {
            // The deleted apps the watcher noticed, then what the scan found. A file both know shows once.
            let noticed = extra.filter { $0.area == area }
            let known = Set(noticed.map(\.id))
            return (noticed + findings.filter { $0.area == area && !known.contains($0.id) }).filter { !ignored.contains($0.id) }
        }
        let source = area.inSmartScan ? findings : extra
        return source.filter { $0.area == area && !ignored.contains($0.id) }
    }

    /// Replaces the findings of one on-demand area. Picks none of them: only Smart Scan picks for you (phase 12).
    func setExtra(_ area: Area, _ list: [Finding]) {
        extra.removeAll { $0.area == area }
        extra += list
        pruneSelection()
        scannedAreas.insert(area)
    }

    /// What Smart Scan picks for you: Safe finds (caches, logs and build data that rebuild themselves) whose app isn't
    /// open and that you haven't hidden. Never anything from an area with its own scan.
    nonisolated static func prePicks(_ found: [Finding], blockedBy: (Finding) -> String?, ignored: Set<String>) -> Set<String> {
        Set(found.filter { $0.safety == .safe && $0.area.inSmartScan && blockedBy($0) == nil && !ignored.contains($0.id) }.map(\.id))
    }

    func blockedBy(_ f: Finding) -> String? {
        AppModel.blockingApp(for: f, running: running)
    }

    /// The open app that keeps `f` from moving. Removing an app, or the data of one that's gone, isn't stopped by
    /// its background extensions: macOS runs those on its own (a Finder extension stays up with its app closed)
    /// and they can't be quit. The app itself and its menu bar helpers still have to be. For everything else
    /// (caches, logs, browser data) an extension counts as its app being open.
    nonisolated static func blockingApp(for f: Finding, running: [RunningApp]) -> String? {
        RunningAppMatcher.blockingApp(for: f.ownerHints, running: thatCount(for: f, running))
    }

    private nonisolated static func thatCount(for f: Finding, _ running: [RunningApp]) -> [RunningApp] {
        let removesApp = f.url.pathExtension.lowercased() == "app"
            || [ManualRule.uninstall, ManualRule.removedApp, ManualRule.orphans].contains(f.ruleID)
        return removesApp ? running.filter { !$0.isExtension } : running
    }

    /// Every open app that keeps `f` from moving, for the row's Quit button.
    func openApps(for f: Finding) -> [RunningApp] {
        RunningAppMatcher.blockingApps(for: f.ownerHints, running: AppModel.thatCount(for: f, running))
    }

    /// The same for several finds, each app once.
    func openApps(for list: [Finding]) -> [RunningApp] {
        var seen = Set<RunningApp>()
        return list.flatMap(openApps(for:)).filter { seen.insert($0).inserted }
    }

    /// The open app that blocks `f`, asked of macOS right now (right before each move), not the cached list.
    nonisolated static func openAppNow(_ f: Finding) -> String? {
        f.ownerHints.isEmpty ? nil : blockingApp(for: f, running: runningApps())
    }

    /// Why a find can't be picked, the same in the app and the command line: its app is open, or only Finder
    /// can move it.
    nonisolated static func lock(_ f: Finding, blockedBy: (Finding) -> String?, needsPassword: (URL) -> Bool) -> String? {
        blockedBy(f) ?? (needsPassword(f.url) ? MoveCheck.protectedReason : nil)
    }

    /// Items only Finder can move, with a password (App Store apps, files made with sudo). Asked once per
    /// path until the next scan; rows ask on every redraw.
    @ObservationIgnored private var protectedPaths: [String: Bool] = [:]

    func needsPassword(_ url: URL) -> Bool {
        if let known = protectedPaths[url.path] { return known }
        let answer = MoveCheck.needsPassword(url)
        protectedPaths[url.path] = answer
        return answer
    }

    /// Why a find can't be picked: its app is open, or macOS protects it. Nil when it can.
    func pickLock(_ f: Finding) -> String? {
        AppModel.lock(f, blockedBy: blockedBy, needsPassword: needsPassword)
    }

    func foundBytes(in area: Area) -> Int64 { items(in: area).reduce(0) { $0 + $1.bytes } }
    func selectedBytes(in area: Area) -> Int64 { items(in: area).filter { selected.contains($0.id) }.reduce(0) { $0 + $1.bytes } }

    /// Picked items, once each (the same file can show up in two places, like Large Files and Downloads).
    var selectedFindings: [Finding] {
        var seen = Set<String>()
        return allFindings.filter { selected.contains($0.id) && !ignored.contains($0.id) && seen.insert($0.id).inserted }
    }

    func toggle(_ f: Finding) {
        if selected.contains(f.id) { selected.remove(f.id) }
        else if pickLock(f) == nil { selected.insert(f.id) }
    }

    func setAll(_ list: [Finding], on: Bool) {
        for f in list {
            if on, pickLock(f) == nil { selected.insert(f.id) } else if !on { selected.remove(f.id) }
        }
    }

    /// Hidden items of one category; `area` is nil for those whose category isn't known.
    struct HiddenGroup: Identifiable, Equatable {
        let area: Area?
        let paths: [String]
        var id: String { area?.rawValue ?? "other" }
        var title: String { area?.title ?? "Other" }
    }

    /// By category, in the app's order, the unknown ones last. What a scan found since tells an old item's category.
    nonisolated static func hiddenGroups(_ hidden: Set<String>, areas: [String: String], found: [Finding]) -> [HiddenGroup] {
        let now = Dictionary(found.filter { hidden.contains($0.id) }.map { ($0.id, $0.area) }, uniquingKeysWith: { a, _ in a })
        let by = Dictionary(grouping: hidden) { areas[$0].flatMap(Area.init(rawValue:)) ?? now[$0] }
        return (Area.allCases.map(Optional.some) + [nil]).compactMap { area in
            by[area].map { HiddenGroup(area: area, paths: $0.sorted()) }
        }
    }

    var hiddenGroups: [HiddenGroup] { AppModel.hiddenGroups(ignored, areas: ignoredAreas, found: allFindings) }

    func ignore(_ f: Finding) {
        ignoredAreas[f.id] = f.area.rawValue
        ignored.insert(f.id)
        selected.remove(f.id)
    }

    /// Why Dustbunny won't move this, or nil if it may.
    func trashRefusal(_ url: URL, lookingInside: Bool = true) -> String? {
        do { try pathGuard.check(url, lookingInside: lookingInside); return nil }
        catch let e as GuardError { return e.errorDescription }
        catch { return "Dustbunny won't move this." }
    }

    /// Adds something found outside a scan (Space Map, Uninstaller, Login Items), replacing an
    /// earlier copy of it in the same area, and picks it unless `select` is false.
    func pick(_ f: Finding, select: Bool = true) {
        extra.removeAll { $0.area == f.area && $0.id == f.id }
        extra.append(f)
        if select { selected.insert(f.id) }
    }

    /// Unpicks such items and forgets them.
    func unpick(_ ids: some Sequence<String>, in area: Area) {
        let ids = Set(ids)
        selected.subtract(ids)
        extra.removeAll { $0.area == area && ids.contains($0.id) }
    }

    /// Something in the Space Map as a thing to move.
    func spaceFinding(_ node: SpaceNode) -> Finding {
        Finding(ruleID: ManualRule.spaceMap, area: .spaceMap, url: node.url, title: node.name,
                detail: node.url.tildePath(home: home), bytes: node.bytes, safety: .review,
                ownerHints: SpaceMapOwners.hints(for: node.url, home: home))
    }

    /// Picks or unpicks something in the Space Map.
    func toggleSpaceItem(_ node: SpaceNode) {
        let id = node.url.path
        if selected.contains(id) { return unpick([id], in: .spaceMap) }
        let finding = spaceFinding(node)
        // An open app's folder can't be picked; it would only be dropped again before Clean.
        guard trashRefusal(node.url) == nil, pickLock(finding) == nil else { return }
        // Picking a folder replaces anything already picked inside it.
        unpick(extra.filter { $0.area == .spaceMap && $0.id.hasPrefix(id + "/") }.map(\.id), in: .spaceMap)
        pick(finding)
    }

    /// An app can be unpicked anywhere (Unused Apps, Space Map, "never show"): its files go with it,
    /// or Clean would trash an app's data and keep the app.
    private func dropFilesOfUnpickedApps(was old: Set<String>) {
        for app in uninstallFiles.keys where old.contains(app) && !selected.contains(app) {
            uninstallData[app] = nil
            guard let files = uninstallFiles.removeValue(forKey: app) else { continue }
            selected.subtract(files)
            // Off the Uninstaller's list too: what a removed app leaves is for Leftovers to list.
            extra.removeAll { $0.area == .uninstall && files.contains($0.id) }
        }
    }

    /// What to look at before moving an app's file, if anything. Containers hold what you made in sandboxed apps
    /// (notes, journals, drafts); one named only like the app may be another's. Both notes when both apply.
    nonisolated static func traceNote(_ t: AppTrace, of app: String, sharedWithAnotherCopy: Bool = false) -> String? {
        if sharedWithAnotherCopy { return "Another copy of this app on your Mac uses it too." }
        let notes = [isContainer(t.url) ? "Can hold documents you made in this app." : nil,
                     t.exact ? nil : "Not named exactly after \(app)'s bundle ID, so it may belong to another app."].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    nonisolated static func isContainer(_ url: URL) -> Bool {
        ["Containers", "Group Containers"].contains(url.deletingLastPathComponent().lastPathComponent)
    }

    /// Whether macOS asks the person, or refuses, when this file of an app's is read without Full Disk Access. All of
    /// an app's are in the Library: one that's only called Downloads there, or a home folder that is, doesn't count.
    nonisolated static func asksFirst(_ url: URL) -> Bool {
        let path = url.path.lowercased() + "/"
        return SpaceMapScanner.asksFirst.contains { $0.hasPrefix("Library/") && path.contains("/\($0.lowercased())/") }
    }

    /// The app itself as something to move, in the Uninstaller.
    func uninstallFinding(_ app: InstalledApp) -> Finding {
        Finding(ruleID: ManualRule.uninstall, area: .uninstall, url: app.url, title: app.name,
                detail: app.url.tildePath(home: home), bytes: uninstaller.sizes[app.url.path] ?? 0,
                safety: .review, ownerHints: [app.bundleID, app.name])
    }

    /// An app's files as things to move, and the paths among them that "Also move its data" takes: all but what
    /// another installed app uses, and none for a bundle ID so short it matches other apps' files ("com.google").
    /// An app's data doesn't rebuild itself, so every one is "Check first".
    /// `refusal` is the guard's answer; tests give their own, as they can't make files in the real home.
    func appFiles(_ app: InstalledApp, traces: [AppTrace], refusal: ((URL) -> String?)? = nil,
                  copyElsewhere: (InstalledApp) -> Bool = LeftoverWatcher.hasAnotherCopy) -> (all: [Finding], data: Set<String>) {
        // Where macOS asks before a folder is read, what's in it is checked only at the move.
        let refusal = refusal ?? { self.trashRefusal($0, lookingInside: self.hasFullDiskAccess || !AppModel.asksFirst($0)) }
        let others = uninstaller.installed.filter { $0.url != app.url }
        // Another copy of the same app (Xcode and Xcode-beta, an old copy elsewhere) uses the same data.
        let shared = others.contains { $0.bundleID.lowercased() == app.bundleID.lowercased() } || copyElsewhere(app)
        let allowed = traces.filter { refusal($0.url) == nil }
        let data = shared || !RemovedApps.offerable(app.bundleID) ? [] : Set(RemovedApps.withoutOthers(allowed, others: others).map(\.url.path))
        return (allowed.map { t in
            Finding(ruleID: ManualRule.uninstall, area: .uninstall, url: t.url, title: t.url.lastPathComponent,
                    detail: t.url.tildePath(home: home), bytes: uninstaller.sizes[t.url.path] ?? 0, safety: .review,
                    ownerHints: [app.bundleID, app.name],
                    note: AppModel.traceNote(t, of: app.name, sharedWithAnotherCopy: shared))
        }, data)
    }

    /// The app's data that could go with it now, for an app only Finder can move: it's never picked, so its files
    /// aren't listed anywhere else.
    func movableData(of app: InstalledApp, traces: [AppTrace]) -> [Finding] {
        let files = appFiles(app, traces: traces)
        return files.all.filter { files.data.contains($0.id) && !ignored.contains($0.id) && pickLock($0) == nil }
    }

    /// Picks an app, or unpicks it with its files. Its files are listed, not picked: the confirm asks about them
    /// with one box, and each can be picked on its own in the list.
    func toggleUninstall(_ app: InstalledApp, traces: [AppTrace], refusal: ((URL) -> String?)? = nil) {
        let ids = [app.url.path] + traces.map(\.url.path)
        // A tick by hand while a request still waits to pick this one: the person's click counts.
        measuringAsked.remove(app.id)
        if selected.contains(app.url.path) { return unpick(ids, in: .uninstall) }
        let appFinding = uninstallFinding(app)
        guard pickLock(appFinding) == nil else { return }
        let files = appFiles(app, traces: traces, refusal: refusal)
        extra.removeAll { $0.area == .uninstall && ids.contains($0.id) }
        pick(appFinding)
        for f in files.all { pick(f, select: false) }
        uninstallFiles[app.url.path] = Set(files.all.map(\.id))
        uninstallData[app.url.path] = files.data
    }

    /// Picks an app chosen in Finder, once it's measured. One that's picked stays picked: `toggleUninstall` would
    /// unpick it. One that's open or protected isn't picked, and its row says why; nor is one hidden with "Never show
    /// this again", which Clean up leaves.
    func pickAsked(_ app: InstalledApp, refusal: ((URL) -> String?)? = nil) {
        guard !selected.contains(app.id), !ignored.contains(app.id), let traces = uninstaller.traces[app.id] else { return }
        toggleUninstall(app, traces: traces, refusal: refusal)
    }

    /// "Uninstall with Dustbunny" in Finder (`FinderService`): opens the Uninstaller with those apps on top and
    /// picked. Choosing the item is the person's own pick, but any program can send one, so it shows and picks only
    /// apps the Uninstaller lists itself, and never unpicks, quits, confirms or moves anything.
    /// Tests give their own folders, home, open apps and guard.
    func uninstallFromFinder(_ asked: [FinderService.Asked], folders: [URL]? = nil, home: URL? = nil,
                             openNow: @escaping () -> [RunningApp] = AppModel.runningApps, refusal: ((URL) -> String?)? = nil) async {
        let folders = folders ?? applicationFolders, home = home ?? self.home
        guard !busyForFinder() else { return }
        open(.uninstaller)
        // The latest first, as on the screen; over the limit it's the oldest that go.
        askedWaiting = Array((asked + askedWaiting.filter { !asked.contains($0) }).prefix(FinderService.limit))
        // The one under way answers these too, together: requests sent over and over don't pile up.
        guard !answeringFinder else { return }
        answeringFinder = true
        var picking: [Task<Void, Never>] = []
        while !askedWaiting.isEmpty {
            let now = askedWaiting
            askedWaiting = []
            await uninstaller.list(folders: folders)
            let match = await show(now, folders: folders)
            guard !match.apps.isEmpty else { continue }
            // Not waited for here: the next request shows while a big app is still being measured.
            picking.append(Task { await measureAndPick(match, home: home, openNow: openNow, refusal: refusal) })
        }
        answeringFinder = false
        for task in picking { await task.value }
        // The rest of the list, also when the request came to nothing.
        await uninstaller.measureRest(home: home, fullDiskAccess: hasFullDiskAccess)
    }

    /// Asked for while the folders are looked through, to be answered after that.
    @ObservationIgnored private var askedWaiting: [FinderService.Asked] = []
    @ObservationIgnored private var answeringFinder = false
    /// The apps being measured for a request, by ID: asked for again meanwhile, one isn't measured and picked twice. One
    /// ticked by hand meanwhile isn't among them any more.
    @ObservationIgnored private var measuringAsked: Set<String> = []

    /// A request came in that couldn't be read in time. A note that's up may matter more.
    func requestCameLate() {
        if notice == nil { notice = FinderService.Refusal.late.sentence }
    }

    /// Never during a clean, a confirm or its result, or a Put back: says so, and the request is dropped.
    private func busyForFinder() -> Bool {
        guard !ScheduledScan.clickScans(cleaning: cleaning, confirming: showConfirm, restoring: restoring) else { return false }
        // A note under the sheet may say what's said nowhere else ("…History couldn't be saved").
        if notice == nil || !showConfirm { notice = FinderService.Refusal.busy.sentence }
        return true
    }

    /// Whether the note shows in the clean-up's sheet instead of the window, where the sheet would hide it: the answer
    /// to a request from Finder that came in meanwhile.
    var noticeIsInSheet: Bool { showConfirm && notice == FinderService.Refusal.busy.sentence }

    /// Puts the apps asked for on top. Returns those still to measure and pick.
    private func show(_ asked: [FinderService.Asked], folders: [URL]) async -> FinderService.Match {
        let installed = uninstaller.installed
        var match = await Task.detached(priority: .userInitiated) {
            FinderService.match(asked, installed: installed, folders: folders)
        }.value
        // One of those can start during each wait here.
        guard !busyForFinder() else { return FinderService.Match() }
        if let refusal = match.refusal { notice = refusal.sentence }
        guard screen == .uninstaller, !match.apps.isEmpty else { return FinderService.Match() }
        let all = match.apps
        match.apps.removeAll { selected.contains($0.id) || measuringAsked.contains($0.id) }
        for app in match.apps { uninstaller.measureAgain(app) }
        measuringAsked.formUnion(match.apps.map(\.id))
        uninstaller.ask(for: all)
        return match
    }

    private func measureAndPick(_ match: FinderService.Match, home: URL, openNow: () -> [RunningApp],
                                refusal: ((URL) -> String?)?) async {
        for app in match.apps {
            // Before the rest of the list: a row can be picked, with its size, only once it's measured.
            await uninstaller.measure(app, home: home, fullDiskAccess: hasFullDiskAccess)
            let file = await Task.detached(priority: .userInitiated) { FinderService.Look.at(app.url.path) }.value
            let stillAsked = measuringAsked.remove(app.id) != nil
            guard !busyForFinder() else { measuringAsked.subtract(match.apps.map(\.id)); return }
            // Not on top any more, after another screen or Look again: the person moved on, so nothing is picked unseen.
            guard stillAsked, uninstaller.asked.contains(app.id) else { continue }
            guard file == match.files[app.id] else {
                notice = (file == nil ? FinderService.Refusal.gone : .changed).sentence
                continue
            }
            // macOS doesn't tell when an app without a Dock icon opens or quits. Only the list of open apps: no pick changes.
            running = openNow()
            pickAsked(app, refusal: refusal)
        }
    }

    /// The apps the confirm shows that the Uninstaller picked and that have data to take along.
    var confirmApps: [Finding] {
        // By path, not area: an app Unused Apps lists too shows up as that find.
        confirmPicks.filter { uninstallData[$0.id]?.isEmpty == false }
    }

    /// The data of those apps that can move (not protected by macOS, nor hidden with "never show"). An open app
    /// doesn't take it off: the confirm says so, and offers to quit it.
    var confirmData: [Finding] {
        let paths = confirmApps.reduce(into: Set<String>()) { $0.formUnion(uninstallData[$1.id] ?? []) }
        return extra.filter { $0.area == .uninstall && paths.contains($0.id) && !ignored.contains($0.id) && !needsPassword($0.url) }
    }

    /// The confirm's "Also move its data" box: off until the person ticks it. What it adds or takes away shows in
    /// the confirm's list at once, so what's agreed to is still only what's shown.
    var movesAppData: Bool {
        get {
            let data = confirmData
            return !data.isEmpty && data.allSatisfy { selected.contains($0.id) && confirmShown.contains($0.id) }
        }
        set {
            let ids = Set(confirmData.map(\.id))
            if newValue {
                pickedByBox.formUnion(ids.subtracting(selected))
                selected.formUnion(ids)
                confirmShown.formUnion(ids)
            } else {
                // Files picked one by one stay picked, unless they're all there is to untick.
                let off = pickedByBox.isEmpty ? ids : pickedByBox
                pickedByBox = []
                selected.subtract(off)
                confirmShown.subtract(off)
            }
        }
    }

    /// The moved apps whose data all went with them, so there's nothing left to offer. One whose data stayed, all
    /// or part of it, is left out: the leftovers note gives the second chance.
    nonisolated static func appsWithTheirData(moved: Set<String>, data: [String: Set<String>]) -> Set<String> {
        func went(_ path: String) -> Bool {
            Cleaner.isGone(PathGuard.resolveParent(URL(fileURLWithPath: path)).path, in: moved)
        }
        return Set(data.filter { app, files in !files.isEmpty && went(app) && files.allSatisfy(went) }.keys)
    }

    /// Lists the files deleted apps left behind on the Leftovers screen, unpicked: an app's data doesn't
    /// rebuild itself, so it's "Check first" and only the person picks it. Files already listed keep their pick.
    /// `refusal` is the guard's answer; tests give their own, as they can't make files in the real home.
    /// One no longer offered (its app is back, or it was dismissed) goes from the list and loses its pick.
    func listLeftovers(refusal: ((URL) -> String?)? = nil) {
        let listed = Set(extra.filter { $0.ruleID == ManualRule.removedApp }.map(\.id))
        let offered = AppModel.leftoverFindings(LeftoverWatcher.shared.offers, home: home, refusal: refusal ?? { self.trashRefusal($0) })
        let stale = listed.subtracting(offered.map(\.id))
        if !stale.isEmpty { unpick(stale, in: .leftovers) }
        for f in offered where !listed.contains(f.id) { pick(f, select: false) }
    }

    /// `offers` with only the files Leftovers lists, without the ones that have none.
    func listed(_ offers: [LeftoverOffer]) -> [LeftoverOffer] {
        let shown = Set(items(in: .leftovers).map(\.id))
        return offers.compactMap { o in
            let traces = o.traces.filter { shown.contains($0.url.path) }
            return traces.isEmpty ? nil : LeftoverOffer(app: o.app, traces: traces, sizes: o.sizes, date: o.date)
        }
    }

    /// Takes files listed as left behind off the list, and out of the picks, when an app that uses them is
    /// installed again (put back from the Trash, or reinstalled). Returns the ones that were picked.
    @discardableResult
    func dropLeftovers(ofInstalled apps: [InstalledApp]) -> Set<String> {
        let rules: Set = [ManualRule.orphans, ManualRule.removedApp]
        let left = allFindings.filter { rules.contains($0.ruleID) }
        let traces = left.map { AppTrace(url: $0.url, exact: true) }
        let back = Set(left.map(\.id)).subtracting(RemovedApps.withoutOthers(traces, others: apps).map(\.url.path))
        guard !back.isEmpty else { return [] }
        let picked = selected.intersection(back)
        findings.removeAll { rules.contains($0.ruleID) && back.contains($0.id) }
        extra.removeAll { rules.contains($0.ruleID) && back.contains($0.id) }
        selected.subtract(back)
        return picked
    }

    /// Review in the note or the notification: the list, on its screen.
    func reviewLeftovers(refusal: ((URL) -> String?)? = nil) {
        listLeftovers(refusal: refusal)
        open(.area(.leftovers))
    }

    nonisolated static func leftoverFindings(_ offers: [LeftoverOffer], home: URL,
                                             refusal: (URL) -> String?) -> [Finding] {
        offers.flatMap { offer in
            offer.traces.filter { refusal($0.url) == nil }.map { t in
                Finding(ruleID: ManualRule.removedApp, area: .leftovers, url: t.url, title: t.url.lastPathComponent,
                               detail: t.url.tildePath(home: home), bytes: offer.sizes[t.url.path] ?? 0,
                               safety: .review, ownerHints: [offer.app.bundleID, offer.app.name],
                               note: traceNote(t, of: offer.app.name))
            }
        }
    }

    /// Forgets a deleted app's offer and its listed files.
    func dismissLeftovers(_ offer: LeftoverOffer) {
        unpick(offer.traces.map(\.url.path), in: .leftovers)
        LeftoverWatcher.shared.dismiss(offer)
    }

    // MARK: scanning (read-only)

    private func environment() -> ScanEnvironment {
        .live(home: home, applicationFolders: applicationFolders, projectRoots: projectRoots,
              fullDiskAccess: hasFullDiskAccess, appNames: LeftoverWatcher.loadNames())
    }

    func scan() async {
        guard phase != .scanning else { return }
        phase = .scanning
        scanFraction = 0
        refreshRunning()
        let rules = Rules.all.filter { $0.area.inSmartScan }
        let total = Double(rules.count)
        scanStep = "Peeking into caches…"
        let scanner = Scanner(env: environment())
        let results = await Task.detached {
            await scanner.scan(rules) { rule in
                Task { @MainActor in
                    self.scanFraction = min(1, self.scanFraction + 1 / total)
                    self.scanStep = "Checked \(rule.title)…"
                }
            }
        }.value
        scanFraction = 1
        findings = AppModel.stillThere(results)
        protectedPaths = [:]
        selected = AppModel.prePicks(results, blockedBy: pickLock, ignored: ignored)
            .union(selected.filter { id in extra.contains { $0.id == id } })
        refreshDisk()
        ScheduledScan.scannedByHand()
        withAnimation(.spring) { phase = .scanned }
    }

    /// Whether Leftovers has been looked through without a Smart Scan.
    private(set) var lookedForLeftovers = false
    private var lookingForLeftovers = false

    /// Looks for deleted apps' data when the Uninstaller or Leftovers opens, so it's there without a Smart Scan.
    /// Only reads, and picks nothing. A Smart Scan covers it, so there's nothing to do after or during one.
    func lookForLeftovers() async {
        guard phase == .idle, !lookedForLeftovers, !lookingForLeftovers else { return }
        lookingForLeftovers = true
        defer { lookingForLeftovers = false }
        let scanner = Scanner(env: environment())
        let found = await Task.detached(priority: .utility) {
            AppModel.stillThere(await scanner.scan(Rules.all.filter { $0.area == .leftovers }))
        }.value
        // A Smart Scan started meanwhile has its own answer.
        guard phase == .idle else { return }
        findings = findings.filter { $0.area != .leftovers } + found
        lookedForLeftovers = true
    }

    /// Runs the rules of an area that has its own scan button.
    func scanArea(_ area: Area) async {
        guard !scanningAreas.contains(area) else { return }
        scanningAreas.insert(area)
        refreshRunning()
        let scanner = Scanner(env: environment())
        let rules = Rules.all.filter { $0.area == area }
        let found = await Task.detached { await scanner.scan(rules) }.value
        setExtra(area, found)
        scanningAreas.remove(area)
    }

    // MARK: Maintenance

    /// Kept here, not in the screen, so leaving Maintenance while a password dialog waits and coming back
    /// can't start a second task or lose the first one's result.
    private(set) var maintenanceRunning: MaintenanceView.Task_?
    private(set) var maintenanceResults: [MaintenanceView.Task_: SystemTool.Result] = [:]

    /// False if a task is already running.
    func beginMaintenance(_ t: MaintenanceView.Task_) -> Bool {
        guard maintenanceRunning == nil else { return false }
        maintenanceRunning = t
        return true
    }

    func endMaintenance(_ t: MaintenanceView.Task_, _ result: SystemTool.Result) {
        maintenanceResults[t] = result
        if maintenanceRunning == t { maintenanceRunning = nil }
    }

    // MARK: cleaning (moves to Trash only)

    func clean() async {
        guard !cleaning else { return }
        refreshRunning()
        guard !confirmPicks.isEmpty else { return }
        // Set before the first await, so a second click during the checks below can't start a second clean.
        cleaning = true
        // An app put back since its data was listed as left behind uses it again.
        if confirmPicks.contains(where: { [ManualRule.orphans, ManualRule.removedApp].contains($0.ruleID) }) {
            let folders = applicationFolders
            let now = await Task.detached { AppTraces.installedApps(in: folders) }.value
            if !dropLeftovers(ofInstalled: now).isEmpty {
                notice = "An app is back on this Mac, so its data isn't left behind any more. Look at your picks again."
                showConfirm = false
                cleaning = false
                return
            }
        }
        let all = confirmPicks.flatMap(\.each)
        // Off the main thread: a find can stand for thousands of files.
        let picked = await Task.detached { Cleaner.withoutNested(all) }.value
        guard !picked.isEmpty else { cleaning = false; return }
        // Last line of defence: never every copy of a group, also when a picked folder holds the last one.
        // Checked on every pick, before nested ones are folded into their folder.
        let groups = (duplicates.groups + similar.groups).map(\.files)
        if DuplicateFinder.wouldRemoveEveryCopy(groups, picked: all.map(\.url)) {
            notice = "Every copy of a file is picked. Unpick one so it stays."
            showConfirm = false
            cleaning = false
            return
        }
        // And the copy that stays must still be there, unchanged, right now; not only at scan time.
        let urls = all.map(\.url), dupes = duplicates.groups, alike = similar.groups
        let changed = await Task.detached {
            DuplicateFinder.keptCopyChanged(dupes, picked: urls, identical: true)
                || DuplicateFinder.keptCopyChanged(alike, picked: urls, identical: false)
        }.value
        if changed {
            notice = "A copy that would stay has changed or is gone since the scan. Look for copies again first."
            showConfirm = false
            cleaning = false
            return
        }
        cleanProgress = 0
        let cleaner = Cleaner(pathGuard: pathGuard, trasher: SmartTrasher())
        let count = Double(picked.count)
        // Asked again for each item, so an app opened during the clean still stops its files.
        // An app's data goes only if the app itself went.
        var dependsOn: [String: String] = [:]
        for (app, files) in uninstallFiles { for file in files { dependsOn[file] = app } }
        // History is written as items move, not only at the end.
        let saving = HistoryProgress(store: store, before: history)
        let session = await cleaner.clean(all, dependsOn: dependsOn,
                                          blockedBy: { AppModel.openAppNow($0) },
                                          recorded: { saving.save($0) }) { i in
            Task { @MainActor in self.cleanProgress = Double(i) / count }
        }
        finishClean(session, appData: uninstallData)
    }

    /// Moves one item macOS protects to the Trash: through the root helper when it answers now and takes the item,
    /// else through Finder, which asks for the password. The same guard, open-app check and History as Clean up.
    /// The way is chosen once, before anything is sent: a helper that then fails never hands over to Finder.
    /// `data` is what else goes with it, the app's files when the person ticked the box: they go the usual way,
    /// after the app, and only if it went.
    func removeWithPassword(_ f: Finding, data: [Finding] = []) async {
        guard !cleaning else { return }
        if let refusal = trashRefusal(f.url) { notice = refusal; return }
        refreshRunning()
        if let app = blockedBy(f) { notice = "\(app) is open. Quit it and try again."; return }
        startPasswordRemoval()
        let saving = HistoryProgress(store: store, before: history)
        var trasher = OneByFinderTrasher(finderPath: PathGuard.resolveParent(f.url).path)
        let helper = HelperModel.shared
        await helper.refresh()
        if helper.state == .on, let target = HelperRoute.target(f.url) {
            trasher.finder = HelperTrasher(target: target, trashFolder: home.appendingPathComponent(".Trash"))
        }
        let session = await Cleaner(pathGuard: pathGuard, trasher: trasher)
            .clean([f] + data, dependsOn: Dictionary(data.map { ($0.id, f.id) }, uniquingKeysWith: { a, _ in a }),
                   blockedBy: { AppModel.openAppNow($0) },
                   recorded: { saving.save($0) })
        finishClean(session, appData: [f.id: Set(data.map(\.id))])
    }

    /// Opens the clean sheet for the wait, then the result (a cancelled password included). Without it the
    /// result stays pending and the next Clean up opens on it instead of its confirm.
    func startPasswordRemoval() {
        cleaning = true
        cleanProgress = 0
        showResult = false
        showConfirm = true
    }

    /// What every clean does at the end: forget what moved, save History, show the result.
    /// `appData` is each removed app's data, moved or not.
    private func finishClean(_ session: CleanupSession, appData: [String: Set<String>]) {
        let gone = Set(session.records.map(\.originalPath))
        LeftoverWatcher.shared.noteMoved(gone, appsWithTheirFiles: AppModel.appsWithTheirData(moved: gone, data: appData))
        spaceMap.removeTrashed(gone)
        uninstaller.removeTrashed(gone)
        duplicates.removeTrashed(gone, model: self)
        similar.removeTrashed(gone, model: self)
        forget(gone)
        if !session.records.isEmpty {
            history.insert(session, at: 0)
            if !store.save(history) {
                notice = "Moved to the Trash, but History couldn't be saved, so Put back won't list this. Use Put Back in the Trash instead."
            }
        }
        lastSession = session
        cleaning = false
        refreshDisk()
        showResult = true
    }

    /// Takes what moved off the lists, also whatever sat inside a moved folder. Once a "Safe" find of Smart Scan went,
    /// the figure on the scheduled scan's note is old, as after a scan by hand (`ScheduledScan.scannedByHand`). Any
    /// other leaves the note up: closed, it wouldn't come back for a day, week or month.
    func forget(_ gone: Set<String>) {
        let safe = { (all: [Finding]) in all.filter { $0.safety == .safe } }, before = safe(findings)
        findings = findings.compactMap { $0.without(gone) }
        extra = extra.compactMap { $0.without(gone) }
        pruneSelection()
        if safe(findings) != before { LeftoverAlert.dismiss(ScheduledScan.notificationID) }
    }

    /// What stayed in the last clean because an app was open (its data too, as that follows the app), still
    /// picked, so it can be tried again.
    var retryable: [Finding] {
        guard let s = lastSession, s.failures.contains(where: { $0.appWasOpen == true }) else { return [] }
        let stayed = Set(s.failures.map(\.path))
        return confirmPicks.filter { stayed.contains($0.id) }
    }

    /// Back from the result to the confirm, with only what stayed: nothing moves until it's agreed to again.
    func retryStayed() {
        let ids = Set(retryable.map(\.id))
        guard !ids.isEmpty else { return }
        confirmShown = ids
        showResult = false
    }

    /// Put back is under way: a second press waits for it.
    private(set) var restoring = false

    /// Puts a session back. Items that belong to macOS's system account go through the root helper when it's on.
    func restore(_ session: CleanupSession) async {
        guard !restoring else { return }
        restoring = true
        defer { restoring = false }
        let trashes = Cleaner.trashFolders(for: session, home: home)
        let systemOwned = session.records.contains { r in
            r.trashedPath.map { HelperPutBack.owner(URL(fileURLWithPath: $0)) == 0 } ?? false
        }
        let helper = HelperModel.shared
        if systemOwned { await helper.refresh() }
        let mover = HelperPutBack(helperOn: systemOwned && helper.state == .on)
        let result = await Cleaner.restore(session, trashFolders: trashes, pathGuard: pathGuard, mover: mover)
        if let i = history.firstIndex(where: { $0.id == session.id }) {
            history[i] = Cleaner.remaining(history[i], failures: result.failures)
            store.save(history)
        }
        if result.failures.isEmpty {
            notice = "Put back \(result.restored) item\(result.restored == 1 ? "" : "s"). Everything is where it was."
        } else {
            notice = "Put back \(result.restored). \(result.failures.count) couldn't go back: \(result.failures.first!.reason)"
        }
        if result.restored > 0 { listsMayMissPutBack() }
        refreshDisk()
    }

    // MARK: After Put back

    /// Lists filled before a Put back don't show what came back: each of these looks again when it opens (or at once
    /// if it's on screen). Views watch `putBackCount` for the second case.
    private(set) var staleAfterPutBack: Set<Area> = []
    private(set) var putBackCount = 0

    /// The areas whose lists were filled: the ones scanned on their own, and Smart Scan's when it has run.
    nonisolated static func filledAreas(scanned: Set<Area>, smartScanDone: Bool) -> Set<Area> {
        smartScanDone ? scanned.union(Area.allCases.filter(\.inSmartScan)) : scanned
    }

    func listsMayMissPutBack() {
        staleAfterPutBack = AppModel.filledAreas(scanned: scannedAreas, smartScanDone: phase == .scanned)
        lookedForLeftovers = false
        uninstaller.loaded = false
        putBackCount += 1
    }

    /// Looks through an area again if a Put back happened since it was filled. Picks nothing new: what was just put
    /// back shouldn't be lined up to go again.
    func lookAgainIfStale(_ area: Area) async {
        guard staleAfterPutBack.contains(area), !scanningAreas.contains(area) else { return }
        staleAfterPutBack.remove(area)
        if area == .leftovers && phase == .idle { return await lookForLeftovers() }
        scanningAreas.insert(area)
        defer { scanningAreas.remove(area) }
        let scanner = Scanner(env: environment())
        let rules = Rules.all.filter { $0.area == area }
        let found = await Task.detached { AppModel.stillThere(await scanner.scan(rules)) }.value
        if area.inSmartScan {
            findings = findings.filter { $0.area != area } + found
            pruneSelection()
        } else {
            setExtra(area, found)
        }
    }

    /// Asks Finder to empty the Trash. Finder isn't waited for: a big Trash takes longer than an Apple event
    /// may, and waiting would freeze Dustbunny and then report a failure while Finder kept going.
    static let emptyTrashScript = "ignoring application responses\ntell application \"Finder\" to empty trash\nend ignoring"

    func emptyTrash() async {
        // In process, as in 2.0.0: the Automation permission is Dustbunny's own.
        var err: NSDictionary?
        NSAppleScript(source: AppModel.emptyTrashScript)?.executeAndReturnError(&err)
        notice = AppModel.emptyTrashNotice(error: err.map { ($0[NSAppleScript.errorNumber] as? Int, $0[NSAppleScript.errorMessage] as? String) })
        refreshDisk()
        refreshTrash()
        // Finder works on; measure again once it has had time.
        try? await Task.sleep(for: .seconds(5))
        refreshDisk()
        refreshTrash()
    }

    /// What to say after asking Finder. A timeout (-1712) means Finder is still at it, not that it failed.
    static func emptyTrashNotice(error: (number: Int?, message: String?)?) -> String {
        guard let error else { return "Finder is emptying the Trash. The space comes back as it goes." }
        if error.number == -1712 { return "Finder is still emptying the Trash. The space comes back as it goes." }
        return "Couldn't empty the Trash: \(error.message ?? "macOS said no"). You can empty it from the Dock."
    }

    func openTrash() {
        NSWorkspace.shared.open(home.appendingPathComponent(".Trash"))
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// Which app a Space Map pick belongs to, so it's locked while that app is open, like the rules' findings.
enum SpaceMapOwners {
    static func hints(for url: URL, home: URL) -> [String] {
        if url.pathExtension == "app", let id = Bundle(url: url)?.bundleIdentifier {
            return [id, url.deletingPathExtension().lastPathComponent]
        }
        // ~/Library/<Caches|Application Support|Containers…>/<app>/…: the entry names the app.
        let lib = home.appendingPathComponent("Library").path + "/"
        let parts = url.path.hasPrefix(lib) ? url.path.dropFirst(lib.count).split(separator: "/") : []
        return parts.count >= 2 ? [String(parts[1])] : []
    }
}

extension AppModel {
    // Settings the command line reads too (CLI.swift), so both scan with the same choices.
    nonisolated static let ignoredKey = "ignored"
    nonisolated static let ignoredAreasKey = "ignoredAreas"
    nonisolated static let projectRootsKey = "projectRoots"

    nonisolated static func applicationFolders(home: URL) -> [URL] {
        [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
    }

    /// Reads a saved list by key, such as `UserDefaults.stringArray(forKey:)`.
    typealias SettingsReader = (String) -> [String]?

    /// Finds you chose never to show.
    nonisolated static func savedIgnored(_ read: SettingsReader) -> Set<String> {
        Set(read(ignoredKey) ?? [])
    }

    /// Where Old Projects looks; the likely project folders until you change them.
    nonisolated static func savedProjectRoots(_ read: SettingsReader, home: URL) -> [URL] {
        read(projectRootsKey)?.map { URL(fileURLWithPath: $0) }
            ?? ScanEnvironment.defaultProjectRoots(home: home)
    }

    /// Finds that still exist when the scan ends (or are links, which may point nowhere). The Scan button and
    /// `dustbunny scan` both show only these.
    nonisolated static func stillThere(_ found: [Finding]) -> [Finding] {
        found.filter { !$0.files.isEmpty || FileManager.default.fileExists(atPath: $0.url.path) || isSymlink($0.url) }
    }

    nonisolated static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }
}


