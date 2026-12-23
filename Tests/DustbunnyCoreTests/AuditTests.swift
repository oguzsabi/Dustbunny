import XCTest
@testable import DustbunnyCore

/// Trashes like FakeTrasher, but refuses anything named in `refuse` (a cancelled admin prompt, say).
struct RefusingTrasher: Trasher {
    let trashDir: URL
    let refuse: Set<String>
    func trash(_ url: URL) async throws -> URL? {
        if refuse.contains(url.lastPathComponent) { throw CocoaError(.fileWriteNoPermission) }
        return try await FakeTrasher(trashDir: trashDir).trash(url)
    }
}

/// Findings from the 2026-12-07 safety audit. Fixtures only.
final class AuditTests: XCTestCase {
    var root: URL!
    var home: URL!
    var apps: URL!
    var trash: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("dustbunny-audit-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        apps = root.appendingPathComponent("Applications")
        trash = root.appendingPathComponent("Trash")
        for d in [home!, apps!, trash!] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    @discardableResult
    func file(_ url: URL, bytes: Int = 2_000_000, fill: UInt8 = 0) throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: fill, count: bytes).write(to: url)
        return url
    }

    var pathGuard: PathGuard { PathGuard(home: home, applicationFolders: [apps]) }

    func finding(_ url: URL, id: String? = nil) -> Finding {
        Finding(ruleID: "x", area: .uninstall, url: url, title: url.lastPathComponent, detail: "", bytes: 1, safety: .safe)
    }

    // H1: an app's data never goes while the app itself stays.
    func testAppDataStaysWhenTheAppStays() async throws {
        let app = try file(apps.appendingPathComponent("Foo.app/Contents/MacOS/Foo"), bytes: 10)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try file(home.appendingPathComponent("Library/Application Support/com.example.foo/db"), bytes: 10)
            .deletingLastPathComponent()
        let appF = finding(app), dataF = finding(data)
        // The data is listed first on purpose: the app must still be tried first.
        let cleaner = Cleaner(pathGuard: pathGuard, trasher: RefusingTrasher(trashDir: trash, refuse: ["Foo.app"]))
        let session = await cleaner.clean([dataF, appF], dependsOn: [dataF.id: appF.id])
        XCTAssertTrue(session.records.isEmpty)
        XCTAssertEqual(session.failures.count, 2)
        XCTAssertTrue(fm.fileExists(atPath: data.path))
        XCTAssertTrue(fm.fileExists(atPath: app.path))
    }

    func testAppDataGoesWithTheApp() async throws {
        let app = try file(apps.appendingPathComponent("Foo.app/Contents/MacOS/Foo"), bytes: 10)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try file(home.appendingPathComponent("Library/Application Support/com.example.foo/db"), bytes: 10)
            .deletingLastPathComponent()
        let appF = finding(app), dataF = finding(data)
        let session = await Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash))
            .clean([dataF, appF], dependsOn: [dataF.id: appF.id])
        XCTAssertEqual(session.records.count, 2)
        XCTAssertFalse(fm.fileExists(atPath: data.path))
    }

    // H2: the copy that stays must still be there, and still be the same file, at clean time.
    func testKeptCopyMustStillMatch() throws {
        let a = try file(home.appendingPathComponent("Downloads/a.bin"), fill: 1)
        let b = try file(home.appendingPathComponent("Documents/b.bin"), fill: 1)
        let group = CopyGroup(files: [a, b], bytes: [2_000_000, 2_000_000], keeper: a)
        XCTAssertFalse(DuplicateFinder.keptCopyChanged([group], picked: [b], identical: true))
        try file(a, fill: 2)   // the kept copy was edited since the scan
        XCTAssertTrue(DuplicateFinder.keptCopyChanged([group], picked: [b], identical: true))
        try fm.removeItem(at: a)  // or is gone
        XCTAssertTrue(DuplicateFinder.keptCopyChanged([group], picked: [b], identical: true))
        XCTAssertTrue(DuplicateFinder.keptCopyChanged([group], picked: [b], identical: false))
    }

    func testGroupsWithNothingPickedAreLeftAlone() throws {
        let a = try file(home.appendingPathComponent("Downloads/a.bin"), fill: 1)
        let b = home.appendingPathComponent("Documents/b.bin")   // gone, but nothing from this group is picked
        let group = CopyGroup(files: [a, b], bytes: [2_000_000, 2_000_000], keeper: a)
        XCTAssertFalse(DuplicateFinder.keptCopyChanged([group], picked: [], identical: true))
    }

    // H3: only what was shown in the confirm is cleaned.
    func testOnlyConfirmedPicksAreCleaned() {
        let shown = finding(home.appendingPathComponent("a"))
        let added = finding(home.appendingPathComponent("b"))
        XCTAssertEqual(Cleaner.confirmed([shown, added], shown: [shown.id]).map(\.id), [shown.id])
    }
    // M1/M2: personal Apple data, media libraries inside folders, and pieces of bundles stay put.
    func testGuardProtectsPersonalAppleData() throws {
        let g = pathGuard
        let refused = [
            "Library/Safari/Bookmarks.plist",
            "Library/Application Support/AddressBook/AddressBook-v22.abcddb",
            "Library/Calendars/x.calendar", "Library/Application Support/MobileSync/Backup/abc",
            "Library/Group Containers/group.com.apple.notes/NoteStore.sqlite",
            "Library/Containers/com.apple.Notes/Data/x", "Library/Containers/com.apple.mail/Data/Library/x",
            "Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings/a.m4a",
        ]
        for rel in refused {
            let u = try file(home.appendingPathComponent(rel), bytes: 10)
            XCTAssertThrowsError(try g.check(u), rel)
        }
        XCTAssertThrowsError(try g.check(home.appendingPathComponent("Library/Safari")))
        // What the rules clean still may go.
        for rel in ["Library/Safari/History.db", "Library/Safari/History.db-wal",
                    "Library/Containers/com.apple.mail/Data/Library/Mail Downloads/ABC/file.zip",
                    "Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies",
                    "Library/Containers/com.example.thirdparty/Data/x"] {
            let u = try file(home.appendingPathComponent(rel), bytes: 10)
            XCTAssertNoThrow(try g.check(u), rel)
        }
    }

    /// The Uninstaller lists a folder macOS asks about without looking in it (`lookingInside`): only that one check is
    /// left out, and the move makes it all the same.
    func testAFolderListedWithoutALookIsLookedInAtTheMove() async throws {
        let holds = home.appendingPathComponent("Library/Containers/com.example.app")
        try file(holds.appendingPathComponent("Data/Own.photoslibrary/database/Photos.sqlite"), bytes: 10)
        let plain = try file(home.appendingPathComponent("Library/Containers/com.example.other/Data/f"), bytes: 10)
            .deletingLastPathComponent().deletingLastPathComponent()
        XCTAssertNoThrow(try pathGuard.check(holds, lookingInside: false))
        let session = await Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash)).clean([finding(holds), finding(plain)])
        XCTAssertEqual(session.records.map(\.originalPath), [PathGuard.resolveParent(plain).path])
        XCTAssertEqual(session.failures.map(\.path), [holds.path])
        XCTAssertTrue(fm.fileExists(atPath: holds.path))
        // Everything told from the path alone is refused as ever.
        for rel in ["Library/Keychains/k", "Library/Containers/com.apple.Notes/Data/n", "Pictures/Own.photoslibrary/database/p",
                    "Library/Application Support/AddressBook/a", "Library/Safari/Bookmarks.plist"] {
            let u = try file(home.appendingPathComponent(rel), bytes: 10)
            XCTAssertThrowsError(try pathGuard.check(u, lookingInside: false), rel)
        }
        for rel in ["Pictures/Own.photoslibrary", "Library/Keychains", "Library/Containers"] {
            XCTAssertThrowsError(try pathGuard.check(home.appendingPathComponent(rel), lookingInside: false), rel)
        }
        XCTAssertThrowsError(try pathGuard.check(home.appendingPathComponent("Library/Gone"), lookingInside: false)) { XCTAssertEqual($0 as? GuardError, .missing) }
    }

    func testGuardRefusesFoldersHoldingAMediaLibrary() throws {
        try file(home.appendingPathComponent("Pictures/Old Mac/Photos Library.photoslibrary/database/Photos.sqlite"), bytes: 10)
        try file(home.appendingPathComponent("Music/Music/Music Library.musiclibrary/Library.musicdb"), bytes: 10)
        XCTAssertThrowsError(try pathGuard.check(home.appendingPathComponent("Pictures/Old Mac")))
        XCTAssertThrowsError(try pathGuard.check(home.appendingPathComponent("Music/Music")))
        let plain = try file(home.appendingPathComponent("Pictures/Trip/a.jpg"), bytes: 10).deletingLastPathComponent()
        XCTAssertNoThrow(try pathGuard.check(plain))
    }

    func testGuardRefusesPiecesOfBundles() throws {
        let inside = try file(apps.appendingPathComponent("Foo.app/Contents/Resources/x"), bytes: 10)
        XCTAssertThrowsError(try pathGuard.check(inside))
        XCTAssertNoThrow(try pathGuard.check(apps.appendingPathComponent("Foo.app")))
        let piece = try file(home.appendingPathComponent("Movies/Film.fcpbundle/Render Files/x"), bytes: 10)
        XCTAssertThrowsError(try pathGuard.check(piece))
    }
    // M5: History is written as items move, and sessions with items still in the Trash are kept.
    func testHistoryIsRecordedAsItemsMove() async throws {
        let a = try file(home.appendingPathComponent("Library/Caches/a/x"), bytes: 10).deletingLastPathComponent()
        let b = try file(home.appendingPathComponent("Library/Caches/b/x"), bytes: 10).deletingLastPathComponent()
        final class Box: @unchecked Sendable { var counts: [Int] = []; var ids: Set<UUID> = [] }
        let box = Box()
        let id = UUID()
        let session = await Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash))
            .clean([finding(a), finding(b)], sessionID: id, recorded: { s in box.counts.append(s.records.count); box.ids.insert(s.id) })
        XCTAssertEqual(box.counts, [1, 2])
        XCTAssertEqual(box.ids, [id])
        XCTAssertEqual(session.id, id)
    }

    func testOldSessionsWithItemsInTheTrashAreKept() async throws {
        let store = HistoryStore(directory: root.appendingPathComponent("history"))
        let old = try file(home.appendingPathComponent("Library/Caches/old/x"), bytes: 10).deletingLastPathComponent()
        let kept = await Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash)).clean([finding(old)])
        let filler = (0..<60).map { _ in CleanupSession(id: UUID(), date: Date(), records: [], failures: [], restored: false) }
        XCTAssertTrue(store.save(filler + [kept]))
        XCTAssertTrue(store.load().contains { $0.id == kept.id })
        XCTAssertEqual(store.load().count, 51)
    }
}

