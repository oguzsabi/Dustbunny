import XCTest
@testable import Dustbunny
@testable import DustbunnyCore

/// Phase 26: the scan that runs by itself. Made-up settings and a temporary home only; nothing here looks at this
/// Mac's files, shows a note or asks macOS for anything.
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
}
