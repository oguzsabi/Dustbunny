import XCTest
@testable import DustbunnyCore

/// Moves items into a fake Trash inside the test folder, so tests never touch the real Trash.
struct FakeTrasher: Trasher {
    let trashDir: URL
    func trash(_ url: URL) async throws -> URL? {
        let dest = trashDir.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: dest)
        return dest
    }
}

final class CoreTests: XCTestCase {
    var root: URL!
    var home: URL!
    var apps: URL!
    var trash: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("dustbunny-tests-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        apps = root.appendingPathComponent("Applications")
        trash = root.appendingPathComponent("FakeTrash")
        for d in [home!, apps!, trash!] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    @discardableResult
    func file(_ rel: String, bytes: Int = 2_000_000, in base: URL? = nil) throws -> URL {
        let u = (base ?? home).appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: u)
        return u
    }

    func setDate(_ url: URL, daysAgo: Double) throws {
        let d = Date().addingTimeInterval(-daysAgo * 86_400)
        try fm.setAttributes([.modificationDate: d], ofItemAtPath: url.path)
    }

    var pathGuard: PathGuard { PathGuard(home: home, applicationFolders: [apps]) }

    // MARK: path guard

    func testGuardAllowsCacheChild() throws {
        let u = try file("Library/Caches/com.example.App/blob")
        XCTAssertNoThrow(try pathGuard.check(u.deletingLastPathComponent()))
    }

    func testGuardRefusesMainFolders() throws {
        for rel in ["", "Library", "Library/Caches", "Documents", "Downloads", "Desktop", "Library/Application Support"] {
            let u = home.appendingPathComponent(rel)
            try fm.createDirectory(at: u, withIntermediateDirectories: true)
            XCTAssertThrowsError(try pathGuard.check(u), rel)
        }
    }

    func testGuardRefusesProtectedTrees() throws {
        for rel in [".ssh/id_ed25519", "Library/Keychains/login.keychain-db", "Library/Mobile Documents/x/y", "Library/Messages/chat.db"] {
            let u = try file(rel, bytes: 10)
            XCTAssertThrowsError(try pathGuard.check(u), rel)
        }
    }

    func testGuardRefusesOutsideHome() throws {
        let outside = try file("elsewhere/thing", bytes: 10, in: root)
        XCTAssertThrowsError(try pathGuard.check(outside)) { XCTAssertEqual($0 as? GuardError, .outsideAllowedFolders) }
    }

    func testGuardRefusesEscapeThroughSymlinkedParent() throws {
        let outside = try file("secret/data", bytes: 10, in: root)
        try fm.createDirectory(at: home.appendingPathComponent("Library/Caches"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: home.appendingPathComponent("Library/Caches/sneaky"),
                                  withDestinationURL: outside.deletingLastPathComponent())
        let viaLink = home.appendingPathComponent("Library/Caches/sneaky/data")
        XCTAssertThrowsError(try pathGuard.check(viaLink)) { XCTAssertEqual($0 as? GuardError, .outsideAllowedFolders) }
    }

    func testGuardRefusesMediaLibrary() throws {
        let u = home.appendingPathComponent("Pictures/Photos Library.photoslibrary")
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        XCTAssertThrowsError(try pathGuard.check(u))
    }

    func testGuardRefusesMissing() {
        XCTAssertThrowsError(try pathGuard.check(home.appendingPathComponent("nope"))) { XCTAssertEqual($0 as? GuardError, .missing) }
    }

    // MARK: scanning

    func env() -> ScanEnvironment {
        ScanEnvironment(home: home, applicationFolders: [apps], projectRoots: [home.appendingPathComponent("www")])
    }

    func testScanFindsCachesAndSkipsAppleAndTiny() async throws {
        try file("Library/Caches/com.example.Big/a")
        try file("Library/Caches/com.apple.Something/a")
        try file("Library/Caches/tiny/a", bytes: 10)
        let found = await Scanner(env: env()).scan([Rules.rule("app-caches")!])
        XCTAssertEqual(found.map { $0.url.lastPathComponent }, ["com.example.Big"])
        XCTAssertEqual(found.first?.safety, .safe)
    }

    func testScanDoesNotFollowSymlinksOrCountThem() async throws {
        let outside = try file("big/blob", bytes: 50_000_000, in: root)
        try fm.createDirectory(at: home.appendingPathComponent("Library/Caches/linked"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: home.appendingPathComponent("Library/Caches/linked/l"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: home.appendingPathComponent("Library/Caches/toplink"), withDestinationURL: outside.deletingLastPathComponent())
        let found = await Scanner(env: env()).scan([Rules.rule("app-caches")!])
        XCTAssertTrue(found.isEmpty, "\(found.map(\.url.path))")
    }

    func testScanIsReadOnly() async throws {
        let u = try file("Library/Caches/com.example.Big/a")
        _ = await Scanner(env: env()).scan(Rules.all)
        XCTAssertTrue(fm.fileExists(atPath: u.path))
    }

    func testProjectArtifactsOnlyForIdleProjects() async throws {
        let idle = home.appendingPathComponent("www/old-app")
        let active = home.appendingPathComponent("www/new-app")
        for p in [idle, active] {
            try file("www/\(p.lastPathComponent)/package.json", bytes: 10)
            try file("www/\(p.lastPathComponent)/node_modules/lib/index.js", bytes: 30_000_000)
        }
        try setDate(idle.appendingPathComponent("package.json"), daysAgo: 60)
        try setDate(idle.appendingPathComponent("node_modules"), daysAgo: 60)
        let found = await Scanner(env: env()).scan([Rules.rule("project-artifacts")!])
        XCTAssertEqual(found.map { $0.url.resolvingSymlinksInPath().path }, [idle.appendingPathComponent("node_modules").resolvingSymlinksInPath().path])
        XCTAssertEqual(found.first?.safety, .review)
    }

    func testUnusedAppsRespectsLastUsed() async throws {
        try file("Old.app/Contents/MacOS/Old", bytes: 30_000_000, in: apps)
        try file("Fresh.app/Contents/MacOS/Fresh", bytes: 30_000_000, in: apps)
        var e = env()
        e.appLastUsed = { url in
            url.lastPathComponent == "Fresh.app" ? Date() : Date().addingTimeInterval(-200 * 86_400)
        }
        let found = await Scanner(env: e).scan([Rules.rule("unused-apps")!])
        XCTAssertEqual(found.map(\.title), ["Old"])
    }

    // MARK: running apps

    func testRunningAppMatcher() {
        let running = [RunningApp(bundleID: "com.apple.dt.Xcode", name: "Xcode"),
                       RunningApp(bundleID: "com.google.Chrome", name: "Google Chrome")]
        XCTAssertEqual(RunningAppMatcher.blockingApp(for: ["com.apple.dt.Xcode"], running: running), "Xcode")
        XCTAssertEqual(RunningAppMatcher.blockingApp(for: ["Google"], running: running), "Google Chrome")
        XCTAssertEqual(RunningAppMatcher.blockingApp(for: ["com.google.Chrome.helper"], running: running), "Google Chrome")
        XCTAssertNil(RunningAppMatcher.blockingApp(for: ["com.spotify.client", "pip"], running: running))
    }

    // MARK: cleaning and restoring

    func testCleanMovesToTrashAndRestorePutsBack() async throws {
        let blob = try file("Library/Caches/com.example.Big/a")
        let found = await Scanner(env: env()).scan([Rules.rule("app-caches")!])
        let cleaner = Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash))
        let session = await cleaner.clean(found)
        XCTAssertEqual(session.records.count, 1)
        XCTAssertTrue(session.failures.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: blob.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.path).count, 1)

        let result = Cleaner.restore(session)
        XCTAssertEqual(result.restored, 1)
        XCTAssertTrue(fm.fileExists(atPath: blob.path))
    }

    func testCleanRefusesForgedFindingAndBlockedApp() async throws {
        let docs = home.appendingPathComponent("Documents")
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        let cache = try file("Library/Caches/com.example.Busy/a")
        let forged = Finding(ruleID: "x", area: .junk, url: docs, title: "Documents", detail: "", bytes: 1, safety: .safe)
        let busy = Finding(ruleID: "x", area: .junk, url: cache.deletingLastPathComponent(), title: "Busy", detail: "",
                           bytes: 1, safety: .safe, ownerHints: ["com.example.Busy"])
        let cleaner = Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash))
        let session = await cleaner.clean([forged, busy]) { f in
            RunningAppMatcher.blockingApp(for: f.ownerHints, running: [RunningApp(bundleID: "com.example.Busy", name: "Busy")])
        }
        XCTAssertEqual(session.records.count, 0)
        XCTAssertEqual(session.failures.count, 2)
        XCTAssertTrue(fm.fileExists(atPath: docs.path))
        XCTAssertTrue(fm.fileExists(atPath: cache.path))
    }

    func testRestoreDoesNotOverwrite() async throws {
        let blob = try file("Library/Caches/com.example.Big/a")
        let dir = blob.deletingLastPathComponent()
        let f = Finding(ruleID: "x", area: .junk, url: dir, title: "Big", detail: "", bytes: 1, safety: .safe)
        let session = await Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash)).clean([f])
        try file("Library/Caches/com.example.Big/new", bytes: 10)
        let result = Cleaner.restore(session)
        XCTAssertEqual(result.restored, 0)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("new").path))
    }

    func testHistoryRoundTrip() throws {
        let store = HistoryStore(directory: root.appendingPathComponent("support"))
        let s = CleanupSession(id: UUID(), date: Date(), records: [TrashRecord(title: "a", originalPath: "/x", trashedPath: "/y", bytes: 5)],
                               failures: [], restored: false)
        store.save([s])
        XCTAssertEqual(store.load().first?.records, s.records)
    }
    func testShortAppNamesMatchOnlyAtWordStart() {
        let running = [RunningApp(bundleID: "dev.pencil.desktop", name: "Pen")]
        XCTAssertEqual(RunningAppMatcher.blockingApp(for: ["pen-updater"], running: running), "Pen")
        XCTAssertNil(RunningAppMatcher.blockingApp(for: ["openssl-cache"], running: running))
        XCTAssertNil(RunningAppMatcher.blockingApp(for: ["penguin"], running: running))
    }

    func testRestoreKeepsFailedItemsForRetry() async throws {
        let a = try file("Library/Caches/com.example.A/x")
        let b = try file("Library/Caches/com.example.B/x")
        let fs = [a, b].map { Finding(ruleID: "x", area: .junk, url: $0.deletingLastPathComponent(), title: $0.deletingLastPathComponent().lastPathComponent, detail: "", bytes: 1, safety: .safe) }
        let session = await Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash)).clean(fs)
        try file("Library/Caches/com.example.B/new", bytes: 10)   // B's spot is taken now
        let result = Cleaner.restore(session)
        XCTAssertEqual(result.restored, 1)
        let left = Cleaner.remaining(session, failures: result.failures)
        XCTAssertFalse(left.restored)
        XCTAssertEqual(left.records.map { URL(fileURLWithPath: $0.originalPath).lastPathComponent }, ["com.example.B"])
        let all = Cleaner.remaining(session, failures: [])
        XCTAssertTrue(all.restored)
        XCTAssertEqual(all.records.count, 2, "a full put-back keeps its item list for History")
    }

    func testLargeFilesRule() async throws {
        try file("Movies/big.mov", bytes: 600_000_000)
        try file("Movies/small.mov", bytes: 30_000_000)
        try file("Downloads/Setup.dmg", bytes: 25_000_000)
        try file("Documents/report.pdf", bytes: 25_000_000)
        try file("Pictures/Photos Library.photoslibrary/database/big", bytes: 600_000_000)
        let found = await Scanner(env: env()).scan([Rules.rule("large-files")!])
        XCTAssertEqual(Set(found.map(\.title)), ["big.mov", "Setup.dmg"])
        XCTAssertTrue(found.allSatisfy { $0.safety == .review })
    }

    func testIdleCheckIgnoresToolDotFolders() async throws {
        let p = home.appendingPathComponent("www/old-app")
        try file("www/old-app/package.json", bytes: 10)
        try file("www/old-app/node_modules/lib/index.js", bytes: 30_000_000)
        try setDate(p.appendingPathComponent("package.json"), daysAgo: 60)
        try setDate(p.appendingPathComponent("node_modules"), daysAgo: 60)
        try file("www/old-app/.claude/settings.json", bytes: 10)   // fresh, but not real work
        let found = await Scanner(env: env()).scan([Rules.rule("project-artifacts")!])
        XCTAssertEqual(found.count, 1)
    }

    func testTestBrowsersAreNotPreselectedCaches() async throws {
        try file("Library/Caches/ms-playwright/chromium/x")
        let caches = await Scanner(env: env()).scan([Rules.rule("app-caches")!])
        XCTAssertTrue(caches.isEmpty)
        let browsers = await Scanner(env: env()).scan([Rules.rule("test-browsers")!])
        XCTAssertEqual(browsers.first?.safety, .review)
    }
}
