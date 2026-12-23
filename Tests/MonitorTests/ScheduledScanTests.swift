import XCTest
import SwiftUI
@testable import Dustbunny
@testable import DustbunnyCore

/// Phase 26: the scan that runs by itself. Made-up settings and a temporary home only; nothing here looks at this
/// Mac's files or asks macOS for anything, and the one test with real notes puts them off the screen.
final class ScheduledScanTests: XCTestCase {
    typealias S = ScheduledScan
    let fm = FileManager.default
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let gb: Int64 = 1_000_000_000

    func totals(picked: Int64, all: Int64) -> ScanReport.Totals { .init(count: 3, bytes: all, preselectedBytes: picked) }

    // MARK: When

    func testOffUntilAskedFor() throws {
        let d = try temporaryDefaults()
        XCTAssertFalse(S.due(d, now: now), "never touched")
        d.set("fortnight", forKey: S.key)
        XCTAssertFalse(S.due(d, now: now), "a value this version doesn't know")
        d.set(true, forKey: S.owedKey)
        XCTAssertFalse(S.due(d, now: now), "a note owed doesn't turn it on")
        d.set("day", forKey: S.key)
        XCTAssertTrue(S.due(d, now: now))
    }

    func testDueOncePerPeriod() throws {
        let day = 86_400.0
        for (every, days) in [(S.Every.day, 1.0), (.week, 7), (.month, 30)] {
            func due(_ ago: TimeInterval, owed: Bool = false) -> Bool {
                S.due(every, last: now.addingTimeInterval(-ago), owed: owed, now: now)
            }
            XCTAssertFalse(due(0), "\(every)")
            XCTAssertFalse(due(days * day - 1801), "\(every)")
            XCTAssertTrue(due(days * day - 1800), "\(every): looks are an hour apart, so half an hour early counts")
            XCTAssertTrue(due(0, owed: true), "\(every)")
            XCTAssertTrue(due(-3600), "\(every): the clock was set back")
            XCTAssertTrue(S.due(every, last: nil, owed: false, now: now), "\(every): no scan yet")
        }
        // Three months missed: made up once.
        let d = try temporaryDefaults()
        d.set("week", forKey: S.key)
        S.scanned(d, at: now.addingTimeInterval(-90 * day))
        XCTAssertTrue(S.due(d, now: now))
        S.scanned(d, at: now)
        XCTAssertFalse(S.due(d, now: now))
        XCTAssertFalse(S.due(d, now: now.addingTimeInterval(3600)))
    }

    func testWaitsWhenInTheWay() {
        func f(scanning: Bool = false, cleaning: Bool = false, confirming: Bool = false, restoring: Bool = false,
               lowPower: Bool = false, heat: ProcessInfo.ThermalState = .nominal) -> Bool {
            S.inTheWay(scanning: scanning, cleaning: cleaning, confirming: confirming, restoring: restoring,
                       lowPower: lowPower, heat: heat)
        }
        XCTAssertFalse(f())
        XCTAssertFalse(f(heat: .fair))
        XCTAssertTrue(f(scanning: true)); XCTAssertTrue(f(cleaning: true)); XCTAssertTrue(f(confirming: true))
        XCTAssertTrue(f(restoring: true)); XCTAssertTrue(f(lowPower: true))
        XCTAssertTrue(f(heat: .serious)); XCTAssertTrue(f(heat: .critical))
    }

    /// The app's own states reach the rule above.
    @MainActor func testEachBusyStateOfTheAppIsInTheWay() async throws {
        let dir = fm.temporaryDirectory.appendingPathComponent("ScheduledScanTests-\(UUID())")
        defer { try? fm.removeItem(at: dir) }
        let model = AppModel(store: HistoryStore(directory: dir))
        func busy(lowPower: Bool = false, heat: ProcessInfo.ThermalState = .nominal) -> Bool {
            S.inTheWay(model, lowPower: lowPower, heat: heat)
        }
        XCTAssertFalse(busy())
        XCTAssertTrue(busy(lowPower: true)); XCTAssertTrue(busy(heat: .serious))
        model.phase = .scanned
        XCTAssertFalse(busy(), "finds on the screen aren't in the way: the quiet scan leaves them")
        model.phase = .scanning
        XCTAssertTrue(busy())
        model.phase = .idle
        model.scanningAreas = [.largeFiles]
        XCTAssertTrue(busy(), "a tool with its own Scan button")
        model.scanningAreas = []
        model.cleaning = true
        XCTAssertTrue(busy())
        model.cleaning = false
        model.showConfirm = true
        XCTAssertTrue(busy())
        model.showConfirm = false
        let putBack = Task { await model.restore(CleanupSession(id: UUID(), date: now, records: [], failures: [], restored: false)) }
        await Task.yield()
        XCTAssertTrue(busy(), "Put back")
        await putBack.value
        XCTAssertFalse(busy())
    }

    /// One look, with everything it asks made up. Returns what it did.
    @MainActor private func look(_ d: UserDefaults, at now: Date, canTell: Bool = true, busy: Bool = false, shown: Bool = true,
                                 found: ScanReport.Totals, meanwhile: () -> Void = {}, busyAfter: Bool = false) async -> [String] {
        var did: [String] = []
        await S.look(d, now: { now }, inTheWay: { did.contains("scan") ? busyAfter : busy }, canTell: { canTell },
                     scan: { did.append("scan"); meanwhile(); return found },
                     tell: { _ in did.append("tell"); return shown })
        return did
    }

    @MainActor func testALookScansOnlyWhenItCanTell() async throws {
        let d = try temporaryDefaults()
        let much = totals(picked: 5 * gb, all: 6 * gb), little = totals(picked: gb / 2, all: 6 * gb)
        var did = await look(d, at: now, found: much)
        XCTAssertEqual(did, [], "off")
        d.set("day", forKey: S.key)
        did = await look(d, at: now, canTell: false, found: much)
        XCTAssertEqual(did, [], "nobody to tell")
        did = await look(d, at: now, busy: true, found: much)
        XCTAssertEqual(did, [], "in the way")
        did = await look(d, at: now, shown: false, found: much)
        XCTAssertEqual(did, ["scan", "tell"])
        XCTAssertNil(d.object(forKey: S.lastKey), "not shown: the next look tries again")
        did = await look(d, at: now, found: much)
        XCTAssertEqual(did, ["scan", "tell"])
        did = await look(d, at: now.addingTimeInterval(3600), found: much)
        XCTAssertEqual(did, [], "told; not due for a day")
        did = await look(d, at: now.addingTimeInterval(86_400), found: little)
        XCTAssertEqual(did, ["scan"], "nothing worth telling")
        did = await look(d, at: now.addingTimeInterval(90_000), found: much)
        XCTAssertEqual(did, [], "and that counts as a scan")
    }

    @MainActor func testWhatHappensDuringTheScanDropsItsResult() async throws {
        let d = try temporaryDefaults()
        let much = totals(picked: 5 * gb, all: 6 * gb)
        d.set("day", forKey: S.key)
        var did = await look(d, at: now, found: much, busyAfter: true)
        XCTAssertEqual(did, ["scan"], "a clean or a scan started")
        XCTAssertNil(d.object(forKey: S.lastKey))
        did = await look(d, at: now, found: much, meanwhile: { S.scanned(d, at: self.now) })
        XCTAssertEqual(did, ["scan"], "scanned by hand meanwhile")
        d.removeObject(forKey: S.lastKey)
        did = await look(d, at: now, found: much, meanwhile: { d.set("never", forKey: S.key) })
        XCTAssertEqual(did, ["scan"], "turned off meanwhile")
        XCTAssertNil(d.object(forKey: S.lastKey))
    }

    /// Found in review: the loop ran at the priority of whoever started it, which raised the scan above its own.
    @MainActor func testTheLoopLooksAtLowPriority() async throws {
        var seen: [TaskPriority] = []
        let loop = S.loop(first: .zero, every: .milliseconds(10)) {
            // As `quietScan` does: raised if the one waiting has a higher priority.
            seen.append(await Task.detached(priority: .utility) {
                try? await Task.sleep(for: .milliseconds(20))
                return Task.currentPriority
            }.value)
        }
        for _ in 0..<200 where seen.count < 2 { try? await Task.sleep(for: .milliseconds(25)) }
        loop.cancel()
        XCTAssertGreaterThanOrEqual(seen.count, 2, "it looks again")
        XCTAssertEqual(seen.filter { $0 != .utility }, [])
    }

    // MARK: Telling

    func testSpeaksOnlyFromOneGigabyte() {
        XCTAssertFalse(S.worthTelling(totals(picked: gb - 1, all: gb - 1)))
        XCTAssertTrue(S.worthTelling(totals(picked: gb, all: gb)))
        XCTAssertFalse(S.worthTelling(totals(picked: gb / 10, all: 50 * gb)), "a lot to look through isn't a promise")
    }

    func testTextSaysWhatCanGoAndWhatToLookThrough() {
        let both = S.text(totals(picked: 5 * gb, all: 16 * gb))
        XCTAssertEqual(both.title, "\(Bytes.format(5 * gb)) can be cleaned")
        XCTAssertEqual(both.body, "Your scheduled scan found caches, logs and build data that rebuild themselves. Another \(Bytes.format(11 * gb)) is for you to look through. Nothing moves until you pick and confirm.")
        let one = S.text(totals(picked: 5 * gb, all: 5 * gb))
        XCTAssertEqual(one.body, "Your scheduled scan found caches, logs and build data that rebuild themselves. Nothing moves until you pick and confirm.")
    }

    func testAStorageNoteTakesItsPlaceButNotTheOtherWay() {
        func may(up: Bool, upGivesWay: Bool, givesWay: Bool) -> Bool {
            LeftoverAlert.mayShow(noteUp: up, upGivesWay: upGivesWay, givesWay: givesWay)
        }
        XCTAssertTrue(may(up: false, upGivesWay: false, givesWay: true))
        XCTAssertTrue(may(up: false, upGivesWay: false, givesWay: false))
        XCTAssertTrue(may(up: true, upGivesWay: true, givesWay: false), "a storage note over the scheduled scan's")
        XCTAssertFalse(may(up: true, upGivesWay: false, givesWay: true), "not the other way round")
        XCTAssertFalse(may(up: true, upGivesWay: false, givesWay: false), "storage and leftovers notes stay, as before")
        XCTAssertFalse(may(up: true, upGivesWay: true, givesWay: true), "its own is still up")
    }

    /// The notes themselves, under an icon far off the screen, so nothing shows on this Mac.
    @MainActor func testWhatHappensToANoteThatIsUp() async throws {
        LeftoverAlert.findIcon = { NSRect(x: -30_000, y: -30_000, width: 24, height: 24) }
        defer { LeftoverAlert.dismiss(); LeftoverAlert.findIcon = LeftoverAlert.menuBarIconFrame }
        let d = try temporaryDefaults()
        d.set("week", forKey: S.key)
        var spaceTold = 0
        func scheduled() async -> Bool { await S.tell(totals(picked: 5 * gb, all: 5 * gb), d) }
        func space() async -> Bool {
            await LeftoverAlert.note(StorageAlerts.text(.space, bytes: gb), id: StorageAlerts.Kind.space.notificationID, button: "Open",
                                     replaced: { spaceTold += 1 }, action: {})
        }
        func owed() -> Bool { d.bool(forKey: S.owedKey) }

        // A storage note takes its place, and it's owed; not the other way round.
        var shown = await scheduled()
        XCTAssertTrue(shown)
        XCTAssertFalse(NSApp.windows.contains { w in w is NSPanel && w.isVisible && NSScreen.screens.contains { $0.frame.intersects(w.frame) } },
                       "off the screen")
        S.scanned(d, at: now)
        shown = await scheduled()
        XCTAssertFalse(shown, "its own is still up")
        XCTAssertFalse(owed())
        shown = await space()
        XCTAssertTrue(shown)
        XCTAssertTrue(owed())
        shown = await scheduled()
        XCTAssertFalse(shown)
        XCTAssertEqual(spaceTold, 0, "the storage note is still up")

        // A deleted app's leftovers take any note's place; neither other note takes theirs.
        let app = LeftoverOffer(app: KnownApp(bundleID: "com.example.Gone", name: "Gone", path: "/Applications/Gone.app"),
                                traces: [], sizes: [:], date: now)
        LeftoverAlert.show([app])
        XCTAssertEqual(spaceTold, 1)
        shown = await scheduled()
        XCTAssertFalse(shown)
        shown = await space()
        XCTAssertFalse(shown)

        // Answered (Not now, or the menu bar window opened): not owed, and there's room again.
        LeftoverAlert.dismiss()
        S.scanned(d, at: now)
        shown = await scheduled()
        XCTAssertTrue(shown)
        LeftoverAlert.dismiss()
        LeftoverAlert.show([app])
        XCTAssertFalse(owed(), "answered before the other note came")
        LeftoverAlert.dismiss()

        // Found in testing: after a scan by hand the old figure stayed up, held back the next scan, and was owed again
        // once another note took its place.
        shown = await scheduled()
        XCTAssertTrue(shown)
        let later = now.addingTimeInterval(3600)
        S.scannedByHand(d, at: later)
        XCTAssertEqual(d.double(forKey: S.lastKey), later.timeIntervalSince1970, "and the next one is a week from here")
        let room = await LeftoverAlert.canTell(givesWay: true)
        XCTAssertTrue(room, "the old note is gone")
        shown = await space()
        XCTAssertTrue(shown)
        XCTAssertFalse(owed())
        XCTAssertFalse(S.due(d, now: later))
        // Only its own note: a storage note isn't answered by a scan.
        S.scannedByHand(d, at: now)
        shown = await scheduled()
        XCTAssertFalse(shown, "the storage note stays")
    }

    /// Found in review: a clean left the note up with its old figure, where it also held back the next scan.
    @MainActor func testACleanOfWhatSmartScanFoundClosesTheNote() async throws {
        LeftoverAlert.findIcon = { NSRect(x: -30_000, y: -30_000, width: 24, height: 24) }
        defer { LeftoverAlert.dismiss(); LeftoverAlert.findIcon = LeftoverAlert.menuBarIconFrame }
        let d = try temporaryDefaults()
        let dir = fm.temporaryDirectory.appendingPathComponent("ScheduledScanTests-\(UUID())")
        defer { try? fm.removeItem(at: dir) }
        let model = AppModel(store: HistoryStore(directory: dir))
        func find(_ name: String, _ area: Area, _ safety: Safety = .safe) -> Finding {
            Finding(ruleID: "x", area: area, url: dir.appendingPathComponent(name), title: name, detail: "", bytes: 1, safety: safety)
        }
        model.findings = [find("cache", .junk), find("other", .junk), find("left", .leftovers, .review)]
        model.extra = [find("film", .largeFiles, .review)]
        model.selected = Set((model.findings + model.extra).map(\.id))
        func noteUp() async -> Bool { await !LeftoverAlert.canTell(givesWay: true) }

        let shown = await S.tell(totals(picked: 5 * gb, all: 5 * gb), d)
        XCTAssertTrue(shown)
        let real = PathGuard.resolve(dir).path
        model.forget([real + "/film"])
        XCTAssertEqual(model.extra, [])
        var up = await noteUp()
        XCTAssertTrue(up, "a large file isn't in the note's figure")
        model.forget([real + "/left"])
        XCTAssertEqual(model.findings.map(\.title), ["cache", "other"])
        up = await noteUp()
        XCTAssertTrue(up, "nor is a deleted app's leftover, which Leftovers lists without a Smart Scan too")
        model.forget([real + "/cache"])
        XCTAssertEqual(model.findings.map(\.title), ["other"])
        XCTAssertEqual(model.selected, [dir.appendingPathComponent("other").path], "what went isn't picked any more")
        up = await noteUp()
        XCTAssertFalse(up)
        XCTAssertFalse(d.bool(forKey: S.owedKey), "answered, not owed")
    }

    func testAReplacedNoteIsOwedAndKeepsTheDate() throws {
        let d = try temporaryDefaults()
        d.set("month", forKey: S.key)
        S.scanned(d, at: now)
        XCTAssertFalse(S.due(d, now: now))
        S.replaced(d)
        XCTAssertTrue(S.due(d, now: now), "told again at the next look")
        XCTAssertEqual(d.double(forKey: S.lastKey), now.timeIntervalSince1970, "Settings still says when")
        S.scanned(d, at: now)
        XCTAssertFalse(S.due(d, now: now), "told, nothing to tell, or scanned by hand: not owed any more")
    }

    func testClickOpensTheRightPlace() {
        typealias C = LeftoverNotificationClicks
        XCTAssertEqual(C.told(by: "scheduled-scan"), .scheduledScan)
        XCTAssertEqual(C.told(by: "storage-trash"), .storage(.trash))
        XCTAssertEqual(C.told(by: "storage-space"), .storage(.space))
        XCTAssertEqual(C.told(by: "leftovers"), .leftovers)
        XCTAssertEqual(C.told(by: "anything else"), .leftovers)
        XCTAssertEqual(S.notificationID, "scheduled-scan", "the ID the note is sent with")
        // Mid-clean, a click only brings the window forward.
        XCTAssertTrue(S.clickScans(cleaning: false, confirming: false, restoring: false))
        XCTAssertFalse(S.clickScans(cleaning: true, confirming: false, restoring: false))
        XCTAssertFalse(S.clickScans(cleaning: false, confirming: true, restoring: false))
        XCTAssertFalse(S.clickScans(cleaning: false, confirming: false, restoring: true))
    }

    // MARK: The scan

    /// A temporary home, as the file system spells it (/var is a link to /private/var).
    private func temporaryHome() throws -> URL {
        let home = SpaceMapScanner.realURL(fm.temporaryDirectory).appendingPathComponent("dustbunny-scheduled-\(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    func testQuietRootsLeaveOutWhatMacOSAsksAbout() throws {
        let home = try temporaryHome()
        func at(_ rel: String) -> URL { home.appendingPathComponent(rel) }
        for rel in ["www", "Documents/work", "Documents2", "Library/Mobile Documents/code"] {
            try fm.createDirectory(at: at(rel), withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(at: at("work"), withDestinationURL: at("Documents/work"))
        try fm.createSymbolicLink(at: at("site"), withDestinationURL: at("www"))
        let kept = [at("www"), at("Documents2"), at("site"), at("not-there")]
        let asked = [at("Documents"), at("Documents/work"), at("documents/work"), at("Desktop/x"), at("Downloads"), at("work"),
                     at("Library/Mobile Documents/code"), at("Library/CloudStorage/Dropbox"), home,
                     home.deletingLastPathComponent(), URL(fileURLWithPath: "/"),
                     URL(fileURLWithPath: "/Volumes/Disk/code"), URL(fileURLWithPath: "/Volumes")]
        for url in asked { XCTAssertEqual(S.quietRoots([url], home: home, fullDiskAccess: false), [], url.path) }
        XCTAssertEqual(S.quietRoots(kept + asked, home: home, fullDiskAccess: false), kept)
        XCTAssertEqual(S.quietRoots(kept + asked, home: home, fullDiskAccess: true), kept + asked)
        // A home reached through a link: its guarded folders by either name.
        let link = home.deletingLastPathComponent().appendingPathComponent(home.lastPathComponent + "-link")
        try fm.createSymbolicLink(at: link, withDestinationURL: home)
        defer { try? fm.removeItem(at: link) }
        let roots = [at("Documents/work"), link.appendingPathComponent("Documents/work"), link.appendingPathComponent("www")]
        XCTAssertEqual(S.quietRoots(roots, home: link, fullDiskAccess: false), [roots[2]])
    }

    /// Found in review: only /Volumes counted as another drive. A network folder can be mounted anywhere.
    func testOtherDrivesAreLeftOutWhereverTheyAre() throws {
        let home = try temporaryHome()
        func at(_ rel: String) -> URL { home.appendingPathComponent(rel) }
        for rel in ["nas/code", "www/site/remote", "code", ".ollama"] {
            try fm.createDirectory(at: at(rel), withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(at: at("work"), withDestinationURL: at("nas/code"))
        try fm.createSymbolicLink(at: at(".npm"), withDestinationURL: at("nas"))
        let mounts = ["/", home.deletingLastPathComponent().path, at("NAS").path, at("www/site/remote").path]
        func roots(_ rels: [String], _ mounts: [String]) -> [URL] {
            S.quietRoots(rels.map(at), home: home, fullDiskAccess: false, mounts: mounts)
        }
        XCTAssertEqual(roots(["nas", "nas/code", "work", "www", "code"], mounts), [at("code")],
                       "on one, linked to one, or with one inside; the drives home is on don't count")
        XCTAssertEqual(roots(["nas/code", "www"], ["/"]), [at("nas/code"), at("www")], "nothing mounted there")
        // The long way to a folder on the start-up disk hides where it leads.
        XCTAssertEqual(S.quietRoots([URL(fileURLWithPath: "/System/Volumes/Data" + at("Documents").path)], home: home,
                                    fullDiskAccess: false, mounts: ["/"]), [])

        // Asked of macOS when not made up: every Mac has this one, outside /Volumes.
        let preboot = [URL(fileURLWithPath: "/System/Volumes/Preboot")]
        XCTAssertEqual(S.quietRoots(preboot, home: home, fullDiskAccess: false, mounts: ["/"]), preboot)
        XCTAssertEqual(S.quietRoots(preboot, home: home, fullDiskAccess: false), [])

        func leftOut(_ mounts: [String]) -> Set<String> {
            Set(Rules.all.map(\.id)).subtracting(S.quietRules(Rules.all, home: home, fullDiskAccess: false, mounts: mounts).map(\.id))
        }
        XCTAssertEqual(leftOut(["/"]), [])
        XCTAssertEqual(leftOut(mounts), ["npm-cache"], "a link to one")
        XCTAssertEqual(leftOut(["/", at(".ollama").path]), ["ollama-models"], "one mounted in the folder's own place")
        XCTAssertEqual(leftOut(["/", at(".nvm").path]), ["nvm-versions"], "or above it")
        XCTAssertEqual(leftOut(["/", at(".ollama/models").path]), ["ollama-models"], "or in it, where it would be measured")
        XCTAssertEqual(leftOut(["/", at("Library/Caches/com.example.disk").path]).contains("app-caches"), true)
        // Found in the second deep test: some drive apps mount inside their container, where the scan doesn't look.
        XCTAssertEqual(leftOut(["/", at("Library/Group Containers/G1.drives/Volumes/nas").path]), [])

        // A home kept on another drive (made up, nothing is there): its own drive doesn't count, the others do.
        // Nothing is left out for the start-up disk either, which isn't home's.
        let away = URL(fileURLWithPath: "/Volumes/dustbunny-none/me"), mounted = ["/", "/Volumes/dustbunny-none", "/Volumes/Other"]
        XCTAssertEqual(S.quietRules(Rules.all, home: away, fullDiskAccess: false, mounts: mounted).count, Rules.all.count)
        let www = away.appendingPathComponent("www")
        let shared = URL(fileURLWithPath: "/Users/Shared/dustbunny-none")
        XCTAssertEqual(S.quietRoots([www, shared, URL(fileURLWithPath: "/Volumes/Other/www")], home: away, fullDiskAccess: false, mounts: mounted),
                       [www, shared])

        // An ordinary home under /Users (made up), with the drives this Mac really has: nothing is left out.
        let me = URL(fileURLWithPath: "/Users/dustbunny-none")
        XCTAssertFalse(S.leavesOut([me.appendingPathComponent("www")], home: me, fullDiskAccess: false))
    }

    /// Found in review: the rule for old Node versions also reads the file naming the one in use, and those it names.
    func testQuietRulesFollowTheFileNamingTheVersionInUse() throws {
        let nvm = try XCTUnwrap(Rules.rule("nvm-versions"))
        /// `links`: what in .nvm is a link to the same place in `target`; `files`: what the alias files say.
        func kept(links: [String], files: [String: String] = ["alias/default": "18"], to target: String = "Documents/dotfiles") throws -> Bool {
            let home = try temporaryHome()
            func at(_ rel: String) -> URL { home.appendingPathComponent(rel) }
            try fm.createDirectory(at: at(".nvm/versions/node"), withIntermediateDirectories: true)
            for (file, says) in files {
                let place = links.contains { file == $0 || file.hasPrefix($0 + "/") } ? target : ".nvm"
                try fm.createDirectory(at: at("\(place)/\(file)").deletingLastPathComponent(), withIntermediateDirectories: true)
                try says.write(to: at("\(place)/\(file)"), atomically: true, encoding: .utf8)
            }
            for link in links {
                try fm.createDirectory(at: at("\(target)/alias"), withIntermediateDirectories: true)
                try fm.createDirectory(at: at(".nvm/\(link)").deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.createSymbolicLink(at: at(".nvm/\(link)"), withDestinationURL: at("\(target)/\(link)"))
            }
            return !S.quietRules([nvm], home: home, fullDiskAccess: false).isEmpty
        }
        let chain = ["alias/default": "lts/*", "alias/lts/*": "lts/iron", "alias/lts/iron": "v20.1.0"]
        XCTAssertTrue(try kept(links: []))
        XCTAssertTrue(try kept(links: [], files: chain))
        XCTAssertTrue(try kept(links: [], files: [:]), "no alias at all")
        XCTAssertFalse(try kept(links: ["alias"]))
        XCTAssertFalse(try kept(links: ["alias"], files: [:]), "a linked folder without the file")
        XCTAssertFalse(try kept(links: ["alias/default"]))
        XCTAssertFalse(try kept(links: ["alias/default"], files: chain), "not opened to see that it names one that's fine")
        XCTAssertFalse(try kept(links: ["alias/lts"], files: chain), "a file the first one names")
        XCTAssertFalse(try kept(links: ["alias/lts/iron"], files: chain), "and one that one names")
        XCTAssertTrue(try kept(links: ["alias"], to: "dotfiles"), "a link to a folder nothing guards")
    }

    /// Found in review: on a slow drive, the answer from before Full Disk Access was turned on came after the new one.
    func testAnOldAnswerForSettingsIsDropped() async throws {
        let home = try temporaryHome()
        let documents = home.appendingPathComponent("Documents")
        let asked = await S.leavesOutNow([documents], home: home, fullDiskAccess: false)
        XCTAssertEqual(asked, true)
        let old = Task { await S.leavesOutNow([documents], home: home, fullDiskAccess: false) }
        old.cancel()
        let answer = await old.value
        XCTAssertNil(answer)
    }

    /// What the loop hands the scan: Full Disk Access as it is now, not as it was when a window was last open.
    @MainActor func testTheScanReadsFullDiskAccessAgain() async throws {
        final class Mac: @unchecked Sendable { var fullDiskAccess = true }
        let mac = Mac()
        let access = SystemAccess(system: .init(read: { .init() }, fullDiskAccess: { mac.fullDiskAccess }, setLogin: { _ in },
                                                askNotifications: {}, askFinder: {}, guide: { _ in }, onPermissionChange: { _ in }))
        let home = try temporaryHome(), blob = home.appendingPathComponent("Documents/.ollama/models/blob")
        try fm.createDirectory(at: blob.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 21_000_000).write(to: blob)
        try fm.createSymbolicLink(at: home.appendingPathComponent(".ollama"), withDestinationURL: home.appendingPathComponent("Documents/.ollama"))
        let d = try temporaryDefaults()
        d.set([String](), forKey: AppModel.projectRootsKey)
        func found() async -> Int {
            let totals = await S.scan(d, access: access, home: home, applicationFolders: [], tempRoot: home.appendingPathComponent("tmp"))
            return totals.count
        }
        var count = await found()
        XCTAssertEqual(count, 1)
        mac.fullDiskAccess = false
        XCTAssertTrue(access.now.fullDiskAccess, "nothing has read it since")
        count = await found()
        XCTAssertEqual(count, 0)
        XCTAssertFalse(access.now.fullDiskAccess)
    }

    /// One link at a time: only the rules that would follow it are left out.
    func testQuietRulesLeaveOutOnlyWhatALinkLeadsAway() throws {
        let rules = Rules.all.filter { CLI.defaultAreas.contains($0.area) }
        func leftOut(_ link: String?, to target: String = "Documents/kept", fullDiskAccess: Bool = false) throws -> Set<String> {
            let home = try temporaryHome()
            try fm.createDirectory(at: home.appendingPathComponent(target), withIntermediateDirectories: true)
            if let link {
                let at = home.appendingPathComponent(link)
                try fm.createDirectory(at: at.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.createSymbolicLink(at: at, withDestinationURL: home.appendingPathComponent(target))
            }
            let kept = Set(S.quietRules(rules, home: home, fullDiskAccess: fullDiskAccess).map(\.id))
            return Set(rules.map(\.id)).subtracting(kept)
        }
        XCTAssertEqual(try leftOut(nil), [], "no links: every rule runs, the one that lists Containers too")
        XCTAssertEqual(try leftOut(".ollama"), ["ollama-models"])
        XCTAssertEqual(try leftOut(".ollama", fullDiskAccess: true), [])
        XCTAssertEqual(try leftOut(".ollama", to: "models"), [], "a link to a folder nothing guards")
        XCTAssertEqual(try leftOut(".ollama", to: "Library/Mobile Documents/models"), ["ollama-models"], "iCloud Drive")
        XCTAssertEqual(try leftOut(".nvm/versions/node"), ["nvm-versions"], "that rule follows a link in the folder's own place")
        XCTAssertEqual(try leftOut("Library/HTTPStorages"), ["orphans"])
        for folder in ["Library/Containers", "Library/Group Containers", "Library/Cookies"] {
            XCTAssertEqual(try leftOut(folder), [], "\(folder): without Full Disk Access the scan doesn't look there")
        }
        XCTAssertEqual(try leftOut("Library/Preferences"), ["test-settings"])
        // VS Code's rule stays: its folder isn't there, so there's nothing to look into.
        XCTAssertEqual(try leftOut("Library/Application Support"), ["app-data-caches", "orphans"])
    }

    /// Settings says so when the scan leaves out a project folder or a tool's linked folder, and only then.
    func testSettingsSaysWhenSomethingIsLeftOut() throws {
        let home = try temporaryHome()
        func at(_ rel: String) -> URL { home.appendingPathComponent(rel) }
        for rel in ["www", "Documents/models"] { try fm.createDirectory(at: at(rel), withIntermediateDirectories: true) }
        func leavesOut(_ roots: [String], fullDiskAccess: Bool = false) -> Bool {
            S.leavesOut(roots.map(at), home: home, fullDiskAccess: fullDiskAccess)
        }
        XCTAssertFalse(leavesOut([])); XCTAssertFalse(leavesOut(["www"]))
        XCTAssertTrue(leavesOut(["www", "Documents/work"]))
        XCTAssertFalse(leavesOut(["www", "Documents/work"], fullDiskAccess: true))
        try fm.createSymbolicLink(at: at(".ollama"), withDestinationURL: at("Documents/models"))
        XCTAssertTrue(leavesOut(["www"]), "a tool's folder that is a link into Documents")
        XCTAssertFalse(leavesOut(["www"], fullDiskAccess: true))
    }

    /// More figures make the icon wider, and macOS can hide it behind the notch: Settings looks for it again then, and
    /// when its switch changes.
    @MainActor func testSettingsLooksForTheIconAgain() async throws {
        let d = try temporaryDefaults()
        let find = LeftoverAlert.findIcon
        defer { LeftoverAlert.findIcon = find }
        var looks = 0
        LeftoverAlert.findIcon = { looks += 1; return nil }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 512, height: 300), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: ScheduledScanCard(opensAtLogin: true, notificationsOn: false, leavesOut: false,
                                                                          iconLooks: [0, 0.05])
            .defaultAppStorage(d))
        window.contentView?.layoutSubtreeIfNeeded()
        /// Each time it looks at once, and again a little later.
        func looked(_ times: Int) async -> Bool {
            for _ in 0..<100 where looks < times { try? await Task.sleep(for: .milliseconds(50)) }
            return looks == times
        }
        let first = await looked(2)
        XCTAssertTrue(first, "when Settings opens: \(looks)")
        d.set("memory,battery", forKey: MenuBarMetric.storageKey)
        let figures = await looked(4)
        XCTAssertTrue(figures, "when the figures change: \(looks)")
        d.set(false, forKey: AppPresence.showMenuBarKey)
        let icon = await looked(6)
        XCTAssertTrue(icon, "when the icon's switch changes: \(looks)")
    }

    func testLastScanInSettings() {
        XCTAssertEqual(S.lastScanText(0, canTell: true), "The first scan is due within the hour.")
        XCTAssertEqual(S.lastScanText(0, canTell: false), "No scan yet.", "nothing comes while nobody could be told")
        func text(_ ago: TimeInterval) -> String { S.lastScanText(Date().timeIntervalSince1970 - ago, canTell: true) }
        XCTAssertEqual(text(-7200), "Last scan: \(Date().formatted(.relative(presentation: .named)))", "the clock was set back")
        XCTAssertNotEqual(text(3 * 86_400), text(-7200))
    }

    func testQuietScanCountsWhatTheCommandLineDoes() async throws {
        let home = try temporaryHome()
        func at(_ rel: String) -> URL { home.appendingPathComponent(rel) }
        func put(_ rel: String, _ bytes: Int) throws {
            try fm.createDirectory(at: at(rel).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: bytes).write(to: at(rel))
        }
        try put("Library/Caches/com.example.Free/blob", 3_000_000)
        try put("Library/Caches/com.example.Open/blob", 2_000_000)
        try put("Library/Caches/com.example.Hidden/blob", 4_000_000)
        // The same idle project in a guarded folder and in one that isn't.
        let old = Date().addingTimeInterval(-90 * 86_400)
        for project in ["www/site", "Documents/site"] {
            // Smaller ones aren't listed (20 MB).
            try put("\(project)/node_modules/lib/blob", 21_000_000)
            try put("\(project)/package.json", 10)
            let inside = try XCTUnwrap(fm.enumerator(at: at(project), includingPropertiesForKeys: nil)).allObjects as! [URL]
            for url in inside + [at(project)] { try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path) }
        }
        let apps = at("Applications"), tmp = at("tmp")
        try fm.createDirectory(at: apps, withIntermediateDirectories: true)
        let saved = [AppModel.ignoredKey: [at("Library/Caches/com.example.Hidden").path],
                     AppModel.projectRootsKey: [at("www").path, at("Documents").path]]
        let running = [RunningApp(bundleID: "com.example.Open", name: "Open")]
        func size(_ rel: String) -> Int64 { DiskSize.allocated(at(rel)) }
        func quiet(fullDiskAccess: Bool) async -> ScanReport.Totals {
            await S.quietScan(home: home, applicationFolders: [apps], settings: { saved[$0] }, fullDiskAccess: fullDiskAccess,
                              running: running, appNames: [:], tempRoot: tmp)
        }
        func commandLine(_ roots: [String], fullDiskAccess: Bool) -> ScanReport.Totals {
            CLI.report(areas: CLI.defaultAreas, home: home,
                       settings: { $0 == AppModel.projectRootsKey ? roots.map { at($0).path } : saved[$0] },
                       fullDiskAccess: fullDiskAccess, running: running, applicationFolders: [apps], tempRoot: tmp).totals
        }
        let before = CLITests().snapshot(home)

        let without = await quiet(fullDiskAccess: false)
        XCTAssertEqual(without.count, 3, "two caches and one project's node_modules; the hidden one isn't counted")
        XCTAssertEqual(without.preselectedBytes, size("Library/Caches/com.example.Free"), "the open app's isn't picked, nor a project")
        XCTAssertEqual(without.bytes, size("Library/Caches/com.example.Free") + size("Library/Caches/com.example.Open")
                       + size("www/site/node_modules"), "the project in Documents left alone")
        XCTAssertEqual(without, commandLine(["www"], fullDiskAccess: false))

        let with = await quiet(fullDiskAccess: true)
        XCTAssertEqual(with.count, 4)
        XCTAssertEqual(with, commandLine(["www", "Documents"], fullDiskAccess: true))
        XCTAssertEqual(CLITests().snapshot(home), before, "a scan changes nothing")
    }

    /// A tool's folder kept elsewhere through a link (dotfiles in Documents, models on another drive) is as guarded as a
    /// project folder there: without Full Disk Access the scan by itself doesn't follow it, and still finds the rest.
    func testQuietScanFollowsNoLinkIntoAGuardedFolder() async throws {
        let home = try temporaryHome()
        func at(_ rel: String) -> URL { home.appendingPathComponent(rel) }
        func put(_ rel: String, _ bytes: Int) throws {
            try fm.createDirectory(at: at(rel).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: bytes).write(to: at(rel))
        }
        try put("Documents/dotfiles/.nvm/versions/node/v18.0.0/blob", 21_000_000)
        try put("Documents/dotfiles/.nvm/versions/node/v20.0.0/blob", 21_000_000)
        try put("Documents/models/.ollama/models/blob", 21_000_000)
        try put("Documents/Developer/Xcode/DerivedData/App-abc/blob", 3_000_000)
        try put("Documents/chrome-devtools-mcp/chrome-profile/Default/GPUCache/blob", 3_000_000)
        try fm.createDirectory(at: at("Library"), withIntermediateDirectories: true)
        for (link, to) in [(".nvm", "Documents/dotfiles/.nvm"), (".ollama", "Documents/models/.ollama"),
                           ("Library/Developer", "Documents/Developer"), (".cache", "Documents")] {
            try fm.createSymbolicLink(at: at(link), withDestinationURL: at(to))
        }
        // Linked to a folder nothing guards: still looked in.
        try put("tools/.npm/_cacache/blob", 3_000_000)
        try fm.createSymbolicLink(at: at(".npm"), withDestinationURL: at("tools/.npm"))
        try put("Library/Caches/com.example.Free/blob", 3_000_000)
        func quiet(fullDiskAccess: Bool) async -> ScanReport.Totals {
            await S.quietScan(home: home, applicationFolders: [], settings: { _ in nil }, fullDiskAccess: fullDiskAccess,
                              running: [], appNames: [:], tempRoot: at("tmp"))
        }
        let free = DiskSize.allocated(at("Library/Caches/com.example.Free")) + DiskSize.allocated(at("tools/.npm/_cacache"))
        let without = await quiet(fullDiskAccess: false)
        XCTAssertEqual(without, .init(count: 2, bytes: free, preselectedBytes: free))
        let with = await quiet(fullDiskAccess: true)
        XCTAssertEqual(with.count, 6, "with Full Disk Access macOS doesn't ask, so all are found")
    }
}
