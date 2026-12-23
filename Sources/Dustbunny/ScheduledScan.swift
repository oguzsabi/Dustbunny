import Foundation
import DustbunnyCore

/// Scans once a day, week or month while Dustbunny runs, if the person asked for it, and says how much could be
/// cleaned (phase 26). Only reads and only tells: the lists, picks and screen in the app stay as they are, and
/// nothing it found is kept. A click on the note opens Home and scans again.
@MainActor
final class ScheduledScan {
    static let shared = ScheduledScan()

    enum Every: String, CaseIterable, Sendable {
        case never, day, week, month

        var title: String { self == .never ? "Never" : "Every \(rawValue)" }
        /// Nil for never.
        var length: TimeInterval? {
            switch self {
            case .never: return nil
            case .day: return 86_400
            case .week: return 7 * 86_400
            case .month: return 30 * 86_400
            }
        }
    }

    /// Settings: how often. Missing, or a value this version doesn't know, is never.
    nonisolated static let key = "scheduledScan"
    /// When the last Smart Scan ended, by itself or by hand, in seconds since 1970.
    nonisolated static let lastKey = "lastScan"
    /// The last note was replaced by another before anyone answered it, so the next look scans again.
    nonisolated static let owedKey = "scheduledScanOwed"
    nonisolated static let notificationID = "scheduled-scan"
    /// Less than this isn't worth a note.
    nonisolated static let worthwhile: Int64 = 1_000_000_000

    // MARK: When

    /// Half an hour early counts: looks are an hour apart, so without it the time of day would move on with each scan.
    /// A last scan in the future means the clock was set back.
    nonisolated static func due(_ every: Every, last: Date?, owed: Bool, now: Date) -> Bool {
        guard let length = every.length else { return false }
        guard let last, last <= now, !owed else { return true }
        return now.timeIntervalSince(last) >= length - 1800
    }

    nonisolated static func due(_ d: UserDefaults, now: Date) -> Bool {
        due(d.string(forKey: key).flatMap(Every.init) ?? .never,
            last: (d.object(forKey: lastKey) as? Double).map(Date.init(timeIntervalSince1970:)),
            owed: d.bool(forKey: owedKey), now: now)
    }

    /// A Smart Scan ended: the next one is a day, week or month from now, and no note is owed any more.
    nonisolated static func scanned(_ d: UserDefaults = .standard, at now: Date = Date()) {
        d.set(now.timeIntervalSince1970, forKey: lastKey)
        d.removeObject(forKey: owedKey)
    }

    /// The Scan button's scan ended. It also answers a note that's still up, whose figure is now old: left there, it
    /// would hold back the next scan, and count as owed once another note took its place.
    static func scannedByHand(_ d: UserDefaults = .standard, at now: Date = Date()) {
        scanned(d, at: now)
        LeftoverAlert.dismiss(notificationID)
    }

    /// Another note took the place of this one before anyone answered it. The date stays: the scan did happen.
    nonisolated static func replaced(_ d: UserDefaults = .standard) { d.set(true, forKey: owedKey) }

    /// Whether a scan by itself would be in the way now. `confirming` is the confirm or its result.
    nonisolated static func inTheWay(scanning: Bool, cleaning: Bool, confirming: Bool, restoring: Bool, lowPower: Bool,
                                     heat: ProcessInfo.ThermalState) -> Bool {
        scanning || cleaning || confirming || restoring || lowPower || heat == .serious || heat == .critical
    }

    static func inTheWay(_ model: AppModel, lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled,
                         heat: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState) -> Bool {
        inTheWay(scanning: model.phase == .scanning || !model.scanningAreas.isEmpty, cleaning: model.cleaning,
                 confirming: model.showConfirm, restoring: model.restoring, lowPower: lowPower, heat: heat)
    }

    // MARK: Looking

    private var timer: Task<Void, Never>?

    /// Its own loop, apart from `StorageAlerts`: a project folder on a dead drive could hold a scan up for long.
    func start() {
        guard timer == nil else { return }
        // The first not at the busiest moment, right after login.
        timer = Self.loop(first: .seconds(300), every: .seconds(3600)) {
            if let model = AppModel.shared { await Self.look(model) }
        }
    }

    /// At low priority itself: a scan is raised to the priority of whoever waits for it.
    static func loop(first: Duration, every: Duration, look: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        Task(priority: .utility) {
            try? await Task.sleep(for: first)
            while !Task.isCancelled {
                await look()
                try? await Task.sleep(for: every)
            }
        }
    }

    private static func look(_ model: AppModel) async {
        let d = UserDefaults.standard
        await look(d, now: { Date() }, inTheWay: { inTheWay(model) },
                   canTell: { await LeftoverAlert.canTell(givesWay: true) },
                   scan: { await scan(d, access: .shared, home: model.home, applicationFolders: model.applicationFolders) },
                   tell: { await tell($0, d) })
    }

    /// The quiet scan with the settings and Full Disk Access as they are now. That is read again: it may be old when no
    /// window is open, and with an old "on" macOS would ask about other apps' containers.
    static func scan(_ d: UserDefaults, access: SystemAccess, home: URL, applicationFolders: [URL],
                     tempRoot: URL = Rules.systemTemp) async -> ScanReport.Totals {
        access.refreshFullDiskAccess()
        return await quietScan(home: home, applicationFolders: applicationFolders, settings: d.stringArray(forKey:),
                               fullDiskAccess: access.now.fullDiskAccess, running: AppModel.runningApps(),
                               appNames: LeftoverWatcher.loadNames(d), tempRoot: tempRoot)
    }

    /// The note. Any other may take its place, and then it's owed. False when it wasn't shown.
    static func tell(_ totals: ScanReport.Totals, _ d: UserDefaults) async -> Bool {
        await LeftoverAlert.note(text(totals), id: notificationID, givesWay: true, button: "Show me",
                                 replaced: { replaced(d) }, action: { open() })
    }

    /// One look: scans only when it's due, someone can be told and nothing is in the way. The scan counts once the
    /// person was told or there was nothing to tell; otherwise the next look tries again.
    static func look(_ d: UserDefaults, now: () -> Date, inTheWay: () -> Bool, canTell: () async -> Bool,
                     scan: () async -> ScanReport.Totals, tell: (ScanReport.Totals) async -> Bool) async {
        guard due(d, now: now()), await canTell(), !inTheWay() else { return }
        let totals = await scan()
        // Turned off, scanned by hand, or something started meanwhile: this result is dropped.
        guard due(d, now: now()), !inTheWay() else { return }
        if worthTelling(totals) { guard await tell(totals) else { return } }
        scanned(d, at: now())
    }

    /// What the Scan button would find and pick, as totals only. Off the main thread, at low priority.
    nonisolated static func quietScan(home: URL, applicationFolders: [URL], settings: AppModel.SettingsReader,
                                      fullDiskAccess: Bool, running: [RunningApp], appNames: [String: String],
                                      tempRoot: URL = Rules.systemTemp) async -> ScanReport.Totals {
        let roots = AppModel.savedProjectRoots(settings, home: home)
        let hidden = AppModel.savedIgnored(settings)
        return await Task.detached(priority: .utility) {
            let env = ScanEnvironment.live(home: home, applicationFolders: applicationFolders,
                                           projectRoots: quietRoots(roots, home: home, fullDiskAccess: fullDiskAccess),
                                           fullDiskAccess: fullDiskAccess, tempRoot: tempRoot, appNames: appNames)
            return await CLI.report(areas: CLI.defaultAreas, env: env, hidden: hidden, running: running,
                                    rules: { quietRules($0, home: home, fullDiskAccess: fullDiskAccess) }).totals
        }.value
    }

    /// The project folders that can be read without macOS asking the person, who may not be there: without Full Disk
    /// Access, none that is, is inside or holds a guarded or cloud folder, nor any on another drive. Links count as
    /// where they lead. Can wait on a slow drive, so call it off the main thread.
    nonisolated static func quietRoots(_ roots: [URL], home: URL, fullDiskAccess: Bool, mounts: [String]? = nil) -> [URL] {
        guard !fullDiskAccess else { return roots }
        let asked = guarded(home: home) + otherDrives(home: home, mounts: mounts)
        // By name first, so no link inside a guarded folder is followed.
        return roots.filter { !touches($0, asked) && !touches(SpaceMapScanner.realURL($0), asked) }
    }

    /// The rules that can run without macOS asking: without Full Disk Access, none whose folder is a link to a guarded
    /// or cloud folder, or is on or holds another drive (dotfiles in Documents, AI models on an external disk). Like `quietRoots`.
    nonisolated static func quietRules(_ rules: [Rule], home: URL, fullDiskAccess: Bool, mounts: [String]? = nil) -> [Rule] {
        guard !fullDiskAccess else { return rules }
        let drives = otherDrives(home: home, mounts: mounts), asked = guarded(home: home) + drives
        let home = SpaceMapScanner.realURL(home)
        func leadsAway(_ named: URL) -> Bool {
            let real = SpaceMapScanner.realURL(named), isLink = real.path.lowercased() != named.path.lowercased()
            // One that isn't a link is where the rule means to look, and the scanner knows what to skip there. But a
            // drive can be mounted in its place or inside it.
            return touches(real, isLink ? asked : drives)
        }
        return rules.filter { rule in
            if rule.fixedFolders.contains(where: { leadsAway(home.appendingPathComponent($0)) }) { return false }
            guard case .oldVersions(let tool) = rule.kind, let aliasFile = tool.aliasFile else { return true }
            // Also reads the file naming the version in use, and those it names: each is looked at before it's read,
            // with its folder, as a file that isn't there says nothing about where it would be.
            var away = false
            _ = Scanner.resolvedAlias(aliasFile, home: home) { file in
                away = leadsAway(file.deletingLastPathComponent()) || leadsAway(file)
                return !away
            }
            return !away
        }
    }

    /// Whether the scan leaves something out for lack of Full Disk Access, so Settings can say so: a project folder, or a
    /// tool's folder. Can wait on a slow drive, like `quietRoots`.
    nonisolated static func leavesOut(_ roots: [URL], home: URL, fullDiskAccess: Bool) -> Bool {
        let rules = Rules.all.filter { CLI.defaultAreas.contains($0.area) }
        return quietRoots(roots, home: home, fullDiskAccess: fullDiskAccess).count < roots.count
            || quietRules(rules, home: home, fullDiskAccess: fullDiskAccess).count < rules.count
    }

    /// The guarded and cloud folders macOS may ask about without Full Disk Access. Lower case: on most Macs "documents"
    /// is Documents.
    private nonisolated static func guarded(home: URL) -> [String] {
        SpaceMapScanner.avoided(home: home, fullDiskAccess: false).keys.map { $0.lowercased() }
    }

    /// Whether `url` is, is inside or holds one of these places.
    private nonisolated static func touches(_ url: URL, _ places: [String]) -> Bool {
        let path = url.path.lowercased()
        return places.contains { isIn(path, $0) || isIn($0, path) }
    }

    /// Where other drives are, in lower case: /Volumes, and any mounted elsewhere (a network folder in a project
    /// folder). Not the one home is on, which may itself be in /Volumes. The long way to the start-up disk counts as
    /// another: a link through there would hide where it leads.
    private nonisolated static func otherDrives(home: URL, mounts: [String]?) -> [String] {
        let home = SpaceMapScanner.realURL(home).path.lowercased()
        // Only lists them: asks no drive, so a dead one doesn't hold this up.
        let mounts = mounts ?? (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []).map(\.path)
        return (["/volumes", "/system/volumes/data"] + mounts.map { $0.lowercased() }).filter { !isIn(home, $0) }
    }

    private nonisolated static func isIn(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    // MARK: Telling

    /// `leavesOut` for Settings, off the main thread. Nil when Settings asked anew meanwhile (its task was cancelled):
    /// the answer of a slow drive must not replace a newer one.
    nonisolated static func leavesOutNow(_ roots: [URL], home: URL, fullDiskAccess: Bool) async -> Bool? {
        let answer = await Task.detached { leavesOut(roots, home: home, fullDiskAccess: fullDiskAccess) }.value
        return Task.isCancelled ? nil : answer
    }

    /// Settings' line on the last scan, by itself or by hand. `last` is 0 when none is known: Dustbunny 2.6.0 and older
    /// didn't note it, so it says what comes next instead of "never". Only "due": it may wait (`inTheWay`). Nothing
    /// comes while nobody could be told.
    nonisolated static func lastScanText(_ last: Double, canTell: Bool) -> String {
        guard last > 0 else { return canTell ? "The first scan is due within the hour." : "No scan yet." }
        // Never "in 2 hours", after the clock was set back.
        return "Last scan: \(min(Date(timeIntervalSince1970: last), Date()).formatted(.relative(presentation: .named)))"
    }

    nonisolated static func worthTelling(_ t: ScanReport.Totals) -> Bool { t.preselectedBytes >= worthwhile }

    /// Sizes only: no file or app is named.
    nonisolated static func text(_ t: ScanReport.Totals) -> (title: String, body: String) {
        let rest = t.bytes - t.preselectedBytes
        return ("\(Bytes.format(t.preselectedBytes)) can be cleaned",
                "Your scheduled scan found caches, logs and build data that rebuild themselves. "
                    + (rest > 0 ? "Another \(Bytes.format(rest)) is for you to look through. " : "")
                    + "Nothing moves until you pick and confirm.")
    }

    /// Whether a click may leave the screen and scan. Not while a clean, a confirm or a Put back is up.
    nonisolated static func clickScans(cleaning: Bool, confirming: Bool, restoring: Bool) -> Bool {
        !cleaning && !confirming && !restoring
    }

    /// Show me, or a click on the notification: Home with a new scan, so nothing old is shown or picked.
    static func open() {
        LeftoverAlert.openMain { model in
            guard clickScans(cleaning: model.cleaning, confirming: model.showConfirm, restoring: model.restoring) else { return }
            model.open(.home)
            Task { await model.scan() }
        }
    }
}
