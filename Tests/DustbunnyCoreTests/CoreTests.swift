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

    func testGuardRefusesTheTrashAndApplicationFoldersThemselves() throws {
        let t = home.appendingPathComponent(".Trash")
        try fm.createDirectory(at: t, withIntermediateDirectories: true)
        XCTAssertThrowsError(try pathGuard.check(t))
        XCTAssertThrowsError(try pathGuard.check(try file(".Trash/old", bytes: 10)), "already in the Trash")
        XCTAssertThrowsError(try pathGuard.check(apps))
        XCTAssertNoThrow(try pathGuard.check(try file("Some.app/Contents/Info.plist", bytes: 10, in: apps).deletingLastPathComponent().deletingLastPathComponent()))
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

    func testGuardRefusesInsideMediaLibrary() throws {
        for rel in ["Pictures/Photos Library.photoslibrary/originals/A/IMG.heic", "Music/Music/Music Library.musiclibrary/Library.musicdb",
                    "Desktop/Old/Photos.photoslibrary/database"] {
            let u = try file(rel, bytes: 10)
            XCTAssertThrowsError(try pathGuard.check(u), rel)
            XCTAssertThrowsError(try pathGuard.check(u.deletingLastPathComponent()), rel)
        }
    }

    func testGuardIgnoresLetterCase() throws {
        for rel in ["documents", ".SSH/id_ed25519", "library/keychains/x", "Library/mail/V10/x"] {
            let u = try file(rel, bytes: 10)
            XCTAssertThrowsError(try pathGuard.check(rel == "documents" ? u.deletingLastPathComponent().appendingPathComponent("documents") : u), rel)
        }
        XCTAssertNoThrow(try pathGuard.check(try file("Library/mail/V10/acct/INBOX.mbox/1/Attachments/2/a.pdf", bytes: 10)))
    }

    func testGuardRefusesMissing() {
        XCTAssertThrowsError(try pathGuard.check(home.appendingPathComponent("nope"))) { XCTAssertEqual($0 as? GuardError, .missing) }
    }

    // MARK: scanning

    func env() -> ScanEnvironment {
        var e = ScanEnvironment(home: home, applicationFolders: [apps], projectRoots: [home.appendingPathComponent("www")])
        e.tempRoot = home.appendingPathComponent("tmp")      // never the real /private/tmp
        return e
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

        let result = await Cleaner.restore(session, trashFolders: [trash], pathGuard: pathGuard)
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
        let result = await Cleaner.restore(session, trashFolders: [trash], pathGuard: pathGuard)
        XCTAssertEqual(result.restored, 0)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("new").path))
    }

    func testRestoreOnlyMovesFromTheTrashToAllowedPlaces() async throws {
        let secret = try file("Library/Keychains/login.keychain-db", bytes: 10)
        let elsewhere = try file("Documents/report.pdf", bytes: 10)
        let records = [
            // Source outside the Trash.
            TrashRecord(title: "a", originalPath: home.appendingPathComponent("Downloads/x.db").path, trashedPath: secret.path, bytes: 1),
            TrashRecord(title: "b", originalPath: home.appendingPathComponent("Downloads/r.pdf").path, trashedPath: elsewhere.path, bytes: 1),
            // Escape from the Trash with "..".
            TrashRecord(title: "c", originalPath: home.appendingPathComponent("Downloads/y.db").path,
                        trashedPath: trash.path + "/../home/Library/Keychains/login.keychain-db", bytes: 1),
        ]
        let inTrash = try file("planted", bytes: 10, in: trash)
        let protectedDest = TrashRecord(title: "d", originalPath: home.appendingPathComponent(".ssh/authorized_keys").path,
                                        trashedPath: inTrash.path, bytes: 1, fileID: Cleaner.fileID(inTrash.path))
        let session = CleanupSession(id: UUID(), date: Date(), records: records + [protectedDest], failures: [], restored: false)
        let result = await Cleaner.restore(session, trashFolders: [trash], pathGuard: pathGuard)
        XCTAssertEqual(result.restored, 0)
        XCTAssertEqual(result.failures.count, 4)
        XCTAssertTrue(fm.fileExists(atPath: secret.path))
        XCTAssertTrue(fm.fileExists(atPath: elsewhere.path))
        XCTAssertTrue(fm.fileExists(atPath: inTrash.path))
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent(".ssh/authorized_keys").path))
        // "d" is stopped by the destination check, not by a missing file ID.
        let d = try XCTUnwrap(result.failures.first { $0.title == "d" })
        XCTAssertFalse(d.reason.contains("can't be sure"))
    }

    func testRestoreSkipsALaterItemWithTheSameTrashName() async throws {
        let blob = try file("Library/Caches/com.example.Slack/a")
        let f = Finding(ruleID: "x", area: .junk, url: blob.deletingLastPathComponent(), title: "Slack", detail: "", bytes: 1, safety: .safe)
        let session = await Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash)).clean([f])
        let landed = try XCTUnwrap(session.records.first?.trashedPath)
        XCTAssertNotNil(session.records.first?.fileID)
        // The Trash is emptied, then something else lands under the same name.
        try fm.removeItem(atPath: landed)
        try file(URL(fileURLWithPath: landed).lastPathComponent + "/other", bytes: 10, in: trash)
        let result = await Cleaner.restore(session, trashFolders: [trash], pathGuard: pathGuard)
        XCTAssertEqual(result.restored, 0)
        XCTAssertTrue(fm.fileExists(atPath: landed + "/other"))
        XCTAssertFalse(fm.fileExists(atPath: blob.path))
    }

    func testCleanSkipsPicksInsideAPickedFolder() async throws {
        let child = try file("Library/Developer/Xcode/DerivedData/App-abc/x", bytes: 100)
        let parent = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/App-abc")
        let other = try file("Library/Caches/com.example.Other/y", bytes: 100)
        let picks = [child, parent, other.deletingLastPathComponent(), home.appendingPathComponent("Library/Developer/Xcode/DerivedData/App")]
            .map { Finding(ruleID: "x", area: .junk, url: $0, title: $0.lastPathComponent, detail: "", bytes: 100, safety: .safe) }
        XCTAssertEqual(Cleaner.withoutNested(picks).map(\.title), ["App-abc", "com.example.Other", "App"])

        let session = await Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash)).clean(Array(picks.prefix(3)))
        XCTAssertEqual(session.records.count, 2)
        XCTAssertEqual(session.failures, [], "the child went with its folder")
        let back = await Cleaner.restore(session, trashFolders: [trash], pathGuard: pathGuard)
        XCTAssertEqual(back.restored, 2)
        XCTAssertTrue(fm.fileExists(atPath: child.path))
    }

    func testPickInsideAFolderThatStaysIsReported() async throws {
        let child = try file("Library/Caches/com.example.Busy/deep/x", bytes: 100)
        let folder = home.appendingPathComponent("Library/Caches/com.example.Busy")
        let picks = [folder, child.deletingLastPathComponent()]
            .map { Finding(ruleID: "x", area: .junk, url: $0, title: $0.lastPathComponent, detail: "", bytes: 100, safety: .safe,
                           ownerHints: ["com.example.Busy"]) }
        let session = await Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash)).clean(picks) { f in
            f.title == "com.example.Busy" ? "Busy" : nil
        }
        XCTAssertEqual(session.records.count, 0)
        XCTAssertEqual(session.failures.map(\.title), ["com.example.Busy", "deep"])
        XCTAssertTrue(fm.fileExists(atPath: child.path))
    }

    func testTotalBytesCountsAPickInsideAPickedFolderOnce() {
        let f = { (path: String, bytes: Int64) in
            Finding(ruleID: "x", area: .junk, url: URL(fileURLWithPath: path), title: "", detail: "", bytes: bytes, safety: .safe)
        }
        let picks = [f("/u/Caches/A", 100), f("/u/Caches/A/b", 40), f("/u/Caches/AB", 7), f("/u/Other", 3)]
        XCTAssertEqual(Cleaner.totalBytes(picks), 110)
    }

    func testRestoreIntoAMediaLibrary() async throws {
        // Trashed from inside a library by 2.0.0, before the guard refused that: putting it back repairs the library.
        let lib = home.appendingPathComponent("Pictures/Photos Library.photoslibrary/originals")
        try fm.createDirectory(at: lib, withIntermediateDirectories: true)
        let inTrash = try file("IMG.heic", bytes: 10, in: trash)
        let r = TrashRecord(title: "IMG", originalPath: lib.appendingPathComponent("IMG.heic").path, trashedPath: inTrash.path, bytes: 10,
                            fileID: Cleaner.fileID(inTrash.path))
        let session = CleanupSession(id: UUID(), date: Date(), records: [r], failures: [], restored: false)
        let back = await Cleaner.restore(session, trashFolders: [trash], pathGuard: pathGuard)
        XCTAssertEqual(back.restored, 1)
    }

    func testOldHistoryWithoutAFileIDIsNotPutBackBlindly() async throws {
        // History from before file IDs: the item in the Trash may be a later one that took the same name.
        let inTrash = try file("report.pdf", bytes: 10, in: trash)
        let r = TrashRecord(title: "report", originalPath: home.appendingPathComponent("Downloads/report.pdf").path,
                            trashedPath: inTrash.path, bytes: 10)
        let result = await Cleaner.restore(CleanupSession(id: UUID(), date: Date(), records: [r], failures: [], restored: false),
                                     trashFolders: [trash], pathGuard: pathGuard)
        XCTAssertEqual(result.restored, 0)
        XCTAssertTrue(fm.fileExists(atPath: inTrash.path))
        XCTAssertFalse(fm.fileExists(atPath: r.originalPath))
    }

    func testHistoryFromOlderVersionsStillLoads() throws {
        let dir = root.appendingPathComponent("support")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let json = """
        [{"id":"7E1F5D2C-3B4A-4C5D-8E9F-0A1B2C3D4E5F","date":"2026-11-30T10:00:00Z","restored":false,"failures":[],
          "records":[{"title":"Cache","originalPath":"/x/Cache","trashedPath":"/t/Cache","bytes":42}]}]
        """
        try Data(json.utf8).write(to: dir.appendingPathComponent("history.json"))
        let loaded = HistoryStore(directory: dir).load()
        XCTAssertEqual(loaded.first?.records.first?.bytes, 42)
        XCTAssertNil(loaded.first?.records.first?.fileID)
    }

    func testIsGoneCoversInsideOnly() {
        let gone: Set<String> = ["/u/home/Projects"]
        XCTAssertTrue(Cleaner.isGone("/u/home/Projects", in: gone))
        XCTAssertTrue(Cleaner.isGone("/u/home/Projects/a/b", in: gone))
        XCTAssertFalse(Cleaner.isGone("/u/home/Projects2/a", in: gone))
        XCTAssertFalse(Cleaner.isGone("/u/home", in: gone))
    }

    func testUnreadableHistoryIsKeptAside() throws {
        let dir = root.appendingPathComponent("support")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("history.json"))
        let store = HistoryStore(directory: dir)
        XCTAssertTrue(store.load().isEmpty)
        store.save([])
        let kept = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("history-unreadable-") }
        XCTAssertEqual(kept.count, 1)
    }

    func testHistoryRoundTrip() throws {
        let store = HistoryStore(directory: root.appendingPathComponent("support"))
        let s = CleanupSession(id: UUID(), date: Date(), records: [TrashRecord(title: "a", originalPath: "/x", trashedPath: "/y", bytes: 5)],
                               failures: [], restored: false)
        store.save([s])
        XCTAssertEqual(store.load().first?.records, s.records)
    }
    /// Found on the maintainer's Mac, 2026-12-22: with the ChatGPT app open, its "Codex" caches were picked.
    func testAFolderNamedLikeTheEndOfABundleIDBelongsToThatApp() {
        let running = [RunningApp(bundleID: "com.openai.codex", name: "ChatGPT"), RunningApp(bundleID: "com.spotify.client", name: "Spotify")]
        XCTAssertEqual(RunningAppMatcher.blockingApp(for: ["Codex"], running: running), "ChatGPT")
        XCTAssertNil(RunningAppMatcher.blockingApp(for: ["dex"], running: running))
        XCTAssertNil(RunningAppMatcher.blockingApp(for: ["MyCodex"], running: running))
        XCTAssertNil(RunningAppMatcher.blockingApp(for: ["Client"], running: running), "says nothing about whose it is")
    }
    func testShortAppNamesMatchOnlyAtWordStart() {
        let running = [RunningApp(bundleID: "dev.pencil.desktop", name: "Pen")]
        XCTAssertEqual(RunningAppMatcher.blockingApp(for: ["pen-updater"], running: running), "Pen")
        XCTAssertNil(RunningAppMatcher.blockingApp(for: ["openssl-cache"], running: running))
        XCTAssertNil(RunningAppMatcher.blockingApp(for: ["penguin"], running: running))
    }
    func testLongAppNamesMatchOnlyAtWordStart() {
        // VS Code's app name is "Code"; it must not lock Xcode's data ("com.apple.dt.Xcode").
        let code = [RunningApp(bundleID: "com.microsoft.VSCode", name: "Code")]
        XCTAssertNil(RunningAppMatcher.blockingApp(for: ["com.apple.dt.Xcode", "WeatherApp-bxkqzrd"], running: code))
        XCTAssertEqual(RunningAppMatcher.blockingApp(for: ["com.microsoft.VSCode"], running: code), "Code")
        XCTAssertEqual(RunningAppMatcher.blockingApp(for: ["Code"], running: code), "Code")
        // Names still match as whole words or at a capital, inside folder names and bundle IDs.
        let spotify = [RunningApp(bundleID: "com.spotify.client", name: "Spotify")]
        XCTAssertEqual(RunningAppMatcher.blockingApp(for: ["com.example.spotify-helper"], running: spotify), "Spotify")
        XCTAssertEqual(RunningAppMatcher.blockingApp(for: ["SpotifyCache"], running: spotify), "Spotify")
        XCTAssertEqual(RunningAppMatcher.blockingApp(for: ["MySpotifyData"], running: spotify), "Spotify")
        XCTAssertNil(RunningAppMatcher.blockingApp(for: ["notspotify"], running: spotify))
        let chrome = [RunningApp(bundleID: "com.google.Chrome", name: "Google Chrome")]
        XCTAssertEqual(RunningAppMatcher.blockingApp(for: ["Chrome"], running: chrome), "Google Chrome")
        XCTAssertNil(RunningAppMatcher.blockingApp(for: ["Achrome"], running: chrome))
    }

    func testRestoreKeepsFailedItemsForRetry() async throws {
        let a = try file("Library/Caches/com.example.A/x")
        let b = try file("Library/Caches/com.example.B/x")
        let fs = [a, b].map { Finding(ruleID: "x", area: .junk, url: $0.deletingLastPathComponent(), title: $0.deletingLastPathComponent().lastPathComponent, detail: "", bytes: 1, safety: .safe) }
        let session = await Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash)).clean(fs)
        try file("Library/Caches/com.example.B/new", bytes: 10)   // B's spot is taken now
        let result = await Cleaner.restore(session, trashFolders: [trash], pathGuard: pathGuard)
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
        try file("Movies/clip.mov", bytes: 55_000_000)
        try file("Movies/small.mov", bytes: 30_000_000)
        try file("Downloads/Setup.dmg", bytes: 25_000_000)
        try file("Documents/report.pdf", bytes: 25_000_000)
        try file("Pictures/Photos Library.photoslibrary/database/big", bytes: 600_000_000)
        let found = await Scanner(env: env()).scan([Rules.rule("large-files")!])
        XCTAssertEqual(Set(found.map(\.title)), ["big.mov", "clip.mov", "Setup.dmg"])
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
