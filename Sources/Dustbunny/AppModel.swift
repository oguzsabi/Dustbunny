import SwiftUI
import AppKit
import DustbunnyCore

/// Tries a normal move to the Trash; if macOS refuses (an app owned by the system),
/// asks Finder, which can ask for your password.
struct SmartTrasher: Trasher {
    func trash(_ url: URL) async throws -> URL? {
        do {
            return try await FileManagerTrasher().trash(url)
        } catch let e as NSError where e.domain == NSCocoaErrorDomain && e.code == NSFileWriteNoPermissionError {
            return try await withCheckedThrowingContinuation { cont in
                DispatchQueue.main.async {
                    NSWorkspace.shared.recycle([url]) { map, err in
                        if let err { cont.resume(throwing: err) } else { cont.resume(returning: map[url]) }
                    }
                }
            }
        }
    }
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

    var selected: Set<String> = []
    var ignored: Set<String> {
        didSet { UserDefaults.standard.set(Array(ignored), forKey: "ignored") }
    }
    var projectRoots: [URL] {
        didSet { UserDefaults.standard.set(projectRoots.map(\.path), forKey: "projectRoots") }
    }

    var history: [CleanupSession]
    var running: [RunningApp] = []
    var disk: (free: Int64, total: Int64)?

    var hasFullDiskAccess = FullDiskAccess.isGranted()
    var fdaBannerDismissed = false
    var showFullDiskAccessHelp = false
    var showPrivacy = false
    var showWelcome = !UserDefaults.standard.bool(forKey: "welcomed")

    var showConfirm = false
    var cleaning = false
    var cleanProgress = 0.0
    var lastSession: CleanupSession?
    var showResult = false
    var notice: String?

    let home = FileManager.default.homeDirectoryForCurrentUser
    let applicationFolders = [URL(fileURLWithPath: "/Applications"),
                              FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    private let store = HistoryStore.standard
    let spaceMap = SpaceMapModel()
    let uninstaller = UninstallerModel()
    let duplicates = CopiesModel(kind: .duplicates, home: FileManager.default.homeDirectoryForCurrentUser)
    let similar = CopiesModel(kind: .similar, home: FileManager.default.homeDirectoryForCurrentUser)
    var pathGuard: PathGuard { PathGuard(home: home, applicationFolders: applicationFolders) }

    init() {
        ignored = Set(UserDefaults.standard.stringArray(forKey: "ignored") ?? [])
        if let saved = UserDefaults.standard.stringArray(forKey: "projectRoots") {
            projectRoots = saved.map { URL(fileURLWithPath: $0) }
        } else {
            projectRoots = ScanEnvironment.defaultProjectRoots(home: FileManager.default.homeDirectoryForCurrentUser)
        }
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

    func refreshRunning() {
        running = NSWorkspace.shared.runningApplications.compactMap { app in
            guard let bid = app.bundleIdentifier else { return nil }
            return RunningApp(bundleID: bid, name: app.localizedName ?? bid)
        }
        // An app opened since it was picked can't be cleaned now.
        selected = selected.filter { id in
            guard let f = allFindings.first(where: { $0.id == id }) else { return false }
            return blockedBy(f) == nil
        }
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
        selected = selected.filter { id in allFindings.contains { $0.id == id } }
        if preselectSafe {
            for f in list where f.safety == .safe && blockedBy(f) == nil && !ignored.contains(f.id) { selected.insert(f.id) }
        }
        scannedAreas.insert(area)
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
    var selectedBytes: Int64 { selectedFindings.reduce(0) { $0 + $1.bytes } }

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

    /// Picks or unpicks something in the Space Map.
    func toggleSpaceItem(_ node: SpaceNode) {
        let id = node.url.path
        if selected.contains(id) {
            selected.remove(id)
            extra.removeAll { $0.area == .spaceMap && $0.id == id }
            return
        }
        guard trashRefusal(node.url) == nil else { return }
        // Picking a folder replaces anything already picked inside it.
        let inside = extra.filter { $0.area == .spaceMap && $0.id.hasPrefix(id + "/") }.map(\.id)
        extra.removeAll { inside.contains($0.id) }
        selected.subtract(inside)
        extra.append(Finding(ruleID: "space-map", area: .spaceMap, url: node.url, title: node.name,
                             detail: node.url.tildePath(home: home), bytes: node.bytes, safety: .review))
        selected.insert(id)
    }

    /// Picks an app and everything that surely belongs to it; unpicks it all again.
    func toggleUninstall(_ app: InstalledApp, traces: [AppTrace]) {
        let ids = [app.url.path] + traces.map(\.url.path)
        if selected.contains(app.url.path) {
            selected.subtract(ids)
            extra.removeAll { $0.area == .uninstall && ids.contains($0.id) }
            return
        }
        let hints = [app.bundleID, app.name]
        let appFinding = Finding(ruleID: "uninstall", area: .uninstall, url: app.url, title: app.name,
                                 detail: app.url.tildePath(home: home), bytes: uninstaller.sizes[app.url.path] ?? 0,
                                 safety: .review, ownerHints: hints)
        guard blockedBy(appFinding) == nil else { return }
        extra.removeAll { ids.contains($0.id) }
        extra.append(appFinding)
        selected.insert(app.url.path)
        for t in traces where trashRefusal(t.url) == nil {
            extra.append(Finding(ruleID: "uninstall", area: .uninstall, url: t.url, title: t.url.lastPathComponent,
                                 detail: t.url.tildePath(home: home), bytes: uninstaller.sizes[t.url.path] ?? 0,
                                 safety: t.exact ? .safe : .review, ownerHints: hints))
            if t.exact { selected.insert(t.url.path) }
        }
    }

    // MARK: scanning (read-only)

    private func environment() -> ScanEnvironment {
        var e = ScanEnvironment(
            home: home, applicationFolders: applicationFolders, projectRoots: projectRoots,
            appLastUsed: { url in NSMetadataItem(url: url)?.value(forAttribute: "kMDItemLastUsedDate") as? Date },
            appAdded: { url in NSMetadataItem(url: url)?.value(forAttribute: "kMDItemDateAdded") as? Date }
        )
        e.appExists = { id in NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil }
        e.fullDiskAccess = hasFullDiskAccess
        return e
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
        findings = results
        selected = Set(results.filter { $0.safety == .safe && blockedBy($0) == nil && !ignored.contains($0.id) }.map(\.id))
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

    // MARK: cleaning (moves to Trash only)

    func clean() async {
        refreshRunning()
        let picked = selectedFindings
        guard !picked.isEmpty else { return }
        // Last line of defence: never every copy of a group.
        let pickedPaths = Set(picked.map(\.id))
        for copies in [duplicates, similar] where copies.groups.contains(where: { g in g.files.allSatisfy { pickedPaths.contains($0.path) } }) {
            notice = "Every copy of a file is picked. Unpick one so it stays."
            showConfirm = false
            return
        }
        cleaning = true
        cleanProgress = 0
        let running = self.running
        let cleaner = Cleaner(pathGuard: PathGuard(home: home, applicationFolders: applicationFolders), trasher: SmartTrasher())
        let count = Double(picked.count)
        let session = await cleaner.clean(picked, blockedBy: { RunningAppMatcher.blockingApp(for: $0.ownerHints, running: running) }) { i in
            Task { @MainActor in self.cleanProgress = Double(i) / count }
        }
        let gone = Set(session.records.map(\.originalPath))
        spaceMap.removeTrashed(gone)
        uninstaller.removeTrashed(gone)
        duplicates.removeTrashed(gone)
        similar.removeTrashed(gone)
        findings.removeAll { gone.contains(PathGuardResolved.path($0.url)) }
        extra.removeAll { gone.contains(PathGuardResolved.path($0.url)) }
        selected = selected.filter { id in allFindings.contains { $0.id == id } }
        if !session.records.isEmpty {
            history.insert(session, at: 0)
            store.save(history)
        }
        lastSession = session
        cleaning = false
        refreshDisk()
        showResult = true
    }

    func restore(_ session: CleanupSession) {
        let result = Cleaner.restore(session)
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

    func emptyTrash() {
        var err: NSDictionary?
        NSAppleScript(source: "tell application \"Finder\" to empty trash")?.executeAndReturnError(&err)
        if let err {
            notice = "Couldn't empty the Trash: \(err[NSAppleScript.errorMessage] as? String ?? "macOS said no"). You can empty it from the Dock."
        } else {
            notice = "Trash emptied. The space is yours again."
        }
        refreshDisk()
    }

    func openTrash() {
        NSWorkspace.shared.open(home.appendingPathComponent(".Trash"))
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// Matches how PathGuard reports a path, so cleaned findings can be dropped from the list.
enum PathGuardResolved {
    static func path(_ url: URL) -> String {
        let u = url.standardizedFileURL
        return u.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(u.lastPathComponent).path
    }
}
