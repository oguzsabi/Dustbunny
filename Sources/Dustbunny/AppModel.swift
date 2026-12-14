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
            case .finder(-1743): return "Dustbunny isn't allowed to ask Finder. Turn on Finder for Dustbunny in System Settings → Privacy & Security → Automation, or drag it to the Trash in Finder."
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

/// Rule ids for picks made outside a scan; they aren't in `Rules.all`.
enum ManualRule {
    static let spaceMap = "space-map"
    static let uninstall = "uninstall"
    static let launchAgent = "launch-agent"
    static let duplicates = "duplicates"
    static let similarImages = "similar-images"
    /// Files a deleted app left behind, offered by `LeftoverWatcher`.
    static let removedApp = "removed-app"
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
    /// For each app picked in the Uninstaller, the files picked along with it.
    var uninstallFiles: [String: Set<String>] = [:]
    var ignored: Set<String> {
        didSet { UserDefaults.standard.set(Array(ignored), forKey: AppModel.ignoredKey) }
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
            let states = s.records.map(Cleaner.putBackState)
            return (s.id, PutBackSummary(inTrash: Cleaner.puttableBack(s),
                                         allOthersOut: !states.contains(.unknown)))
        })
        if now != putBack { putBack = now }
    }
    var running: [RunningApp] = []
    var disk: (free: Int64, total: Int64)?

    var hasFullDiskAccess = FullDiskAccess.isGranted()
    var fdaBannerDismissed = false
    var showFullDiskAccessHelp = false
    var showPrivacy = false
    var showWelcome = !UserDefaults.standard.bool(forKey: "welcomed")

    /// The picks the confirm shows, frozen when it opens: only these are cleaned, even if a scan finishing
    /// or a click elsewhere picks more while it's open.
    private(set) var confirmShown: Set<String> = []
    var showConfirm = false {
        didSet { if showConfirm && !oldValue { confirmShown = Set(selectedFindings.map(\.id)) } }
    }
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
    let duplicates = CopiesModel(kind: .duplicates, home: AppModel.home)
    let similar = CopiesModel(kind: .similar, home: AppModel.home)
    /// Home and the Applications folders don't change while the app runs, so one guard does.
    let pathGuard: PathGuard

    /// The app's one model, for what starts outside SwiftUI (the leftovers alert and its notification).
    static weak var shared: AppModel?

    init(store: HistoryStore = .standard) {
        self.store = store
        pathGuard = PathGuard(home: AppModel.home, applicationFolders: applicationFolders, tempFolders: Rules.tempFolders())
        ignored = AppModel.savedIgnored(UserDefaults.standard.stringArray(forKey:))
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
            return RunningApp(bundleID: bid, name: app.localizedName ?? bid)
        }
    }

    func refreshRunning() {
        running = AppModel.runningApps()
        // An app opened since it was picked can't be cleaned now.
        let byID = Dictionary(allFindings.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        selected = selected.filter { id in byID[id].map { pickLock($0) == nil } ?? false }
    }

    /// Drops picks whose finding is gone from every list.
    private func pruneSelection() {
        selected.formIntersection(allFindings.map(\.id))
    }

    func refreshAccess() {
        let had = hasFullDiskAccess
        hasFullDiskAccess = FullDiskAccess.isGranted(home: home)
        if hasFullDiskAccess != had { refreshTrash() }
        spaceMap.avoid = SpaceMapScanner.avoided(home: home, fullDiskAccess: hasFullDiskAccess)
    }

    func refreshDisk() {
        disk = DiskSize.volume(for: home)
    }

    var allFindings: [Finding] { findings + extra }

    func items(in area: Area) -> [Finding] {
        let source = area.inSmartScan ? findings : extra
        return source.filter { $0.area == area && !ignored.contains($0.id) }
    }

    /// Replaces the findings of one on-demand area.
    func setExtra(_ area: Area, _ list: [Finding], preselectSafe: Bool = false) {
        extra.removeAll { $0.area == area }
        extra += list
        pruneSelection()
        if preselectSafe { selected.formUnion(AppModel.prePicks(list, blockedBy: pickLock, ignored: ignored)) }
        scannedAreas.insert(area)
    }

    /// What a scan picks for you: Safe finds whose app isn't open and that you haven't hidden.
    nonisolated static func prePicks(_ found: [Finding], blockedBy: (Finding) -> String?, ignored: Set<String>) -> Set<String> {
        Set(found.filter { $0.safety == .safe && blockedBy($0) == nil && !ignored.contains($0.id) }.map(\.id))
    }

    func blockedBy(_ f: Finding) -> String? {
        RunningAppMatcher.blockingApp(for: f.ownerHints, running: running)
    }

    /// The open app that blocks `f`, asked of macOS right now (right before each move), not the cached list.
    nonisolated static func openAppNow(_ f: Finding) -> String? {
        RunningAppMatcher.blockingApp(for: f.ownerHints, running: runningApps())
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

    func ignore(_ f: Finding) {
        ignored.insert(f.id)
        selected.remove(f.id)
    }

    /// Why Dustbunny won't move this, or nil if it may.
    func trashRefusal(_ url: URL) -> String? {
        do { try pathGuard.check(url); return nil }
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

    /// Picks or unpicks something in the Space Map.
    func toggleSpaceItem(_ node: SpaceNode) {
        let id = node.url.path
        if selected.contains(id) { return unpick([id], in: .spaceMap) }
        let finding = Finding(ruleID: ManualRule.spaceMap, area: .spaceMap, url: node.url, title: node.name,
                              detail: node.url.tildePath(home: home), bytes: node.bytes, safety: .review,
                              ownerHints: SpaceMapOwners.hints(for: node.url, home: home))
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
            guard let files = uninstallFiles.removeValue(forKey: app) else { continue }
            selected.subtract(files)
        }
    }

    /// Picks an app and everything that surely belongs to it; unpicks it all again.
    /// Whether an app's trace is picked with the app, and the note it carries. Containers hold what you
    /// made in sandboxed apps (notes, journals, drafts), and without Full Disk Access their size reads as
    /// zero; another copy of the app uses the same data. Those are listed, but never picked for you.
    nonisolated static func tracePick(_ t: AppTrace, sharedWithAnotherCopy: Bool) -> (sure: Bool, note: String?) {
        let folder = t.url.deletingLastPathComponent().lastPathComponent
        let isContainer = folder == "Containers" || folder == "Group Containers"
        let sure = t.exact && !isContainer && !sharedWithAnotherCopy
        return (sure, sharedWithAnotherCopy ? "Another copy of this app on your Mac uses it too."
                      : isContainer ? "Can hold documents you made in this app." : nil)
    }

    /// The app itself as something to move, in the Uninstaller.
    func uninstallFinding(_ app: InstalledApp) -> Finding {
        Finding(ruleID: ManualRule.uninstall, area: .uninstall, url: app.url, title: app.name,
                detail: app.url.tildePath(home: home), bytes: uninstaller.sizes[app.url.path] ?? 0,
                safety: .review, ownerHints: [app.bundleID, app.name])
    }

    func toggleUninstall(_ app: InstalledApp, traces: [AppTrace]) {
        let ids = [app.url.path] + traces.map(\.url.path)
        if selected.contains(app.url.path) { return unpick(ids, in: .uninstall) }
        let hints = [app.bundleID, app.name]
        let appFinding = uninstallFinding(app)
        guard pickLock(appFinding) == nil else { return }
        extra.removeAll { $0.area == .uninstall && ids.contains($0.id) }
        pick(appFinding)
        var files: Set<String> = []
        // Another copy of the same app (Xcode and Xcode-beta, an old copy elsewhere) uses the same data.
        let sharedWithAnotherCopy = uninstaller.apps.contains { $0.bundleID == app.bundleID && $0.url != app.url }
        for t in traces where trashRefusal(t.url) == nil {
            let (sure, note) = AppModel.tracePick(t, sharedWithAnotherCopy: sharedWithAnotherCopy)
            pick(Finding(ruleID: ManualRule.uninstall, area: .uninstall, url: t.url, title: t.url.lastPathComponent,
                         detail: t.url.tildePath(home: home), bytes: uninstaller.sizes[t.url.path] ?? 0,
                         safety: sure ? .safe : .review, ownerHints: hints, note: note),
                 select: sure)
            files.insert(t.url.path)
        }
        uninstallFiles[app.url.path] = files
    }

    /// Lists the files deleted apps left behind on the Leftovers screen, unpicked: an app's data doesn't
    /// rebuild itself, so it's "Check first" and only the person picks it. Files already listed keep their pick.
    /// `refusal` is the guard's answer; tests give their own, as they can't make files in the real home.
    func listLeftovers(refusal: ((URL) -> String?)? = nil) {
        let listed = Set(extra.filter { $0.ruleID == ManualRule.removedApp }.map(\.id))
        for f in AppModel.leftoverFindings(LeftoverWatcher.shared.offers, home: home, refusal: refusal ?? trashRefusal)
        where !listed.contains(f.id) {
            pick(f, select: false)
        }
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
                // Both notes when both apply: a container named only like the app may hold another app's documents.
                let note = [tracePick(t, sharedWithAnotherCopy: false).note,
                            t.exact ? nil : "Not named exactly after \(offer.app.name)'s bundle ID, so it may belong to another app."]
                    .compactMap { $0 }.joined(separator: " ")
                return Finding(ruleID: ManualRule.removedApp, area: .leftovers, url: t.url, title: t.url.lastPathComponent,
                               detail: t.url.tildePath(home: home), bytes: offer.sizes[t.url.path] ?? 0,
                               safety: .review, ownerHints: [offer.app.bundleID, offer.app.name], note: note.isEmpty ? nil : note)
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
              fullDiskAccess: hasFullDiskAccess)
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
        withAnimation(.spring) { phase = .scanned }
    }

    /// Runs the rules of an area that has its own scan button.
    func scanArea(_ area: Area) async {
        guard !scanningAreas.contains(area) else { return }
        scanningAreas.insert(area)
        refreshRunning()
        let scanner = Scanner(env: environment())
        let rules = Rules.all.filter { $0.area == area }
        let found = await Task.detached { await scanner.scan(rules) }.value
        setExtra(area, found, preselectSafe: true)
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
        let all = confirmPicks
        let picked = Cleaner.withoutNested(all)
        guard !picked.isEmpty else { return }
        // Set before the first await, so a second click during the checks below can't start a second clean.
        cleaning = true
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
        // History is written after every move, not only at the end.
        let store = self.store, before = history
        let session = await cleaner.clean(all, dependsOn: dependsOn,
                                          blockedBy: { AppModel.openAppNow($0) },
                                          recorded: { so_far in store.save([so_far] + before) }) { i in
            Task { @MainActor in self.cleanProgress = Double(i) / count }
        }
        finishClean(session)
    }

    /// Moves one item macOS protects to the Trash through Finder, which asks for the password. The same
    /// guard, open-app check and History as Clean up; Put back may then need Finder too.
    func removeWithPassword(_ f: Finding) async {
        guard !cleaning else { return }
        if let refusal = trashRefusal(f.url) { notice = refusal; return }
        refreshRunning()
        if let app = blockedBy(f) { notice = "\(app) is open. Quit it and try again."; return }
        startPasswordRemoval()
        let store = self.store, before = history
        let session = await Cleaner(pathGuard: pathGuard, trasher: FinderTrasher())
            .clean([f], blockedBy: { AppModel.openAppNow($0) },
                   recorded: { so_far in store.save([so_far] + before) })
        finishClean(session)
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
    private func finishClean(_ session: CleanupSession) {
        let gone = Set(session.records.map(\.originalPath))
        LeftoverWatcher.shared.noteMoved(gone, appsWithTheirFiles: gone.intersection(uninstallFiles.keys))
        spaceMap.removeTrashed(gone)
        uninstaller.removeTrashed(gone)
        duplicates.removeTrashed(gone)
        similar.removeTrashed(gone)
        // Also whatever sat inside a moved folder.
        findings.removeAll { Cleaner.isGone(PathGuard.resolveParent($0.url).path, in: gone) }
        extra.removeAll { Cleaner.isGone(PathGuard.resolveParent($0.url).path, in: gone) }
        pruneSelection()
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

    func restore(_ session: CleanupSession) {
        let trashes = Cleaner.trashFolders(for: session, home: home)
        let result = Cleaner.restore(session, trashFolders: trashes, pathGuard: pathGuard)
        if let i = history.firstIndex(where: { $0.id == session.id }) {
            history[i] = Cleaner.remaining(history[i], failures: result.failures)
            store.save(history)
        }
        if result.failures.isEmpty {
            notice = "Put back \(result.restored) item\(result.restored == 1 ? "" : "s"). Everything is where it was."
        } else {
            notice = "Put back \(result.restored). \(result.failures.count) couldn't go back: \(result.failures.first!.reason)"
        }
        refreshDisk()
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
        found.filter { FileManager.default.fileExists(atPath: $0.url.path) || isSymlink($0.url) }
    }

    nonisolated static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }
}


