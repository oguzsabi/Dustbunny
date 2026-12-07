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

/// Rule ids for picks made outside a scan; they aren't in `Rules.all`.
enum ManualRule {
    static let spaceMap = "space-map"
    static let uninstall = "uninstall"
    static let launchAgent = "launch-agent"
    static let duplicates = "duplicates"
    static let similarImages = "similar-images"
}

@Observable
@MainActor
final class AppModel {
    enum Phase { case idle, scanning, scanned }

    var screen: Screen = .home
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

    var history: [CleanupSession]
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

    init(store: HistoryStore = .standard) {
        self.store = store
        pathGuard = PathGuard(home: AppModel.home, applicationFolders: applicationFolders)
        ignored = AppModel.savedIgnored(UserDefaults.standard.stringArray(forKey:))
        projectRoots = AppModel.savedProjectRoots(UserDefaults.standard.stringArray(forKey:), home: AppModel.home)
        history = store.load()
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
        selected = selected.filter { id in byID[id].map { blockedBy($0) == nil } ?? false }
    }

    /// Drops picks whose finding is gone from every list.
    private func pruneSelection() {
        selected.formIntersection(allFindings.map(\.id))
    }

    func refreshAccess() {
        hasFullDiskAccess = FullDiskAccess.isGranted(home: home)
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
        if preselectSafe { selected.formUnion(AppModel.prePicks(list, blockedBy: blockedBy, ignored: ignored)) }
        scannedAreas.insert(area)
    }

    /// What a scan picks for you: Safe finds whose app isn't open and that you haven't hidden.
    nonisolated static func prePicks(_ found: [Finding], blockedBy: (Finding) -> String?, ignored: Set<String>) -> Set<String> {
        Set(found.filter { $0.safety == .safe && blockedBy($0) == nil && !ignored.contains($0.id) }.map(\.id))
    }

    func blockedBy(_ f: Finding) -> String? {
        RunningAppMatcher.blockingApp(for: f.ownerHints, running: running)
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
        else if blockedBy(f) == nil { selected.insert(f.id) }
    }

    func setAll(_ list: [Finding], on: Bool) {
        for f in list {
            if on, blockedBy(f) == nil { selected.insert(f.id) } else if !on { selected.remove(f.id) }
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
        guard trashRefusal(node.url) == nil, blockedBy(finding) == nil else { return }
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
    static func tracePick(_ t: AppTrace, sharedWithAnotherCopy: Bool) -> (sure: Bool, note: String?) {
        let folder = t.url.deletingLastPathComponent().lastPathComponent
        let isContainer = folder == "Containers" || folder == "Group Containers"
        let sure = t.exact && !isContainer && !sharedWithAnotherCopy
        return (sure, sharedWithAnotherCopy ? "Another copy of this app on your Mac uses it too."
                      : isContainer ? "Can hold documents you made in this app." : nil)
    }

    func toggleUninstall(_ app: InstalledApp, traces: [AppTrace]) {
        let ids = [app.url.path] + traces.map(\.url.path)
        if selected.contains(app.url.path) { return unpick(ids, in: .uninstall) }
        let hints = [app.bundleID, app.name]
        let appFinding = Finding(ruleID: ManualRule.uninstall, area: .uninstall, url: app.url, title: app.name,
                                 detail: app.url.tildePath(home: home), bytes: uninstaller.sizes[app.url.path] ?? 0,
                                 safety: .review, ownerHints: hints)
        guard blockedBy(appFinding) == nil else { return }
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
        selected = AppModel.prePicks(results, blockedBy: blockedBy, ignored: ignored)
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
                                          blockedBy: { RunningAppMatcher.blockingApp(for: $0.ownerHints, running: AppModel.runningApps()) },
                                          recorded: { so_far in store.save([so_far] + before) }) { i in
            Task { @MainActor in self.cleanProgress = Double(i) / count }
        }
        let gone = Set(session.records.map(\.originalPath))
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
        // Finder works on; measure again once it has had time.
        try? await Task.sleep(for: .seconds(5))
        refreshDisk()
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


