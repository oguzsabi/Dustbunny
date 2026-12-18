import XCTest
import SQLite3
@testable import DustbunnyCore

/// Moves like FakeTrasher but says nothing about where the item went, as when the Trash can't be read.
struct SilentTrasher: Trasher {
    let trashDir: URL
    func trash(_ url: URL) async throws -> URL? {
        _ = try await FakeTrasher(trashDir: trashDir).trash(url)
        return nil
    }
}

/// Swaps the folder above the item for a link to another folder right before the move, as another process
/// could between the guard's check and the move.
struct SwappingTrasher: Trasher {
    let trashDir: URL
    let elsewhere: URL
    func trash(_ url: URL) async throws -> URL? {
        let parent = url.deletingLastPathComponent()
        try FileManager.default.moveItem(at: parent, to: parent.appendingPathExtension("real"))
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: elsewhere)
        return try await FakeTrasher(trashDir: trashDir).trash(url)
    }
}

/// The open findings of the 2026-12-07 audit, fixed afterwards. Each has a test here, in RulesTests or in
/// MonitorTests/AuditAppTests. Fixtures only.
extension AuditTests {
    func inode(_ url: URL) -> UInt64 {
        var st = stat()
        lstat(url.path, &st)
        return UInt64(st.st_ino)
    }

    // B-M2: a database's -wal, -shm and -journal files go to the Trash with it, and come back with it.
    func testDatabaseCompanionsMoveAndComeBackWithIt() async throws {
        let dir = home.appendingPathComponent("Library/Application Support/Firefox/Profiles/a.default")
        let db = try file(dir.appendingPathComponent("cookies.sqlite"), bytes: 100)
        let wal = try file(dir.appendingPathComponent("cookies.sqlite-wal"), bytes: 100)
        let shm = try file(dir.appendingPathComponent("cookies.sqlite-shm"), bytes: 100)
        let unrelated = try file(dir.appendingPathComponent("cookies.sqlite.bak"), bytes: 100)
        let session = await Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash)).clean([finding(db)])
        XCTAssertEqual(session.records.count, 3)
        XCTAssertTrue(session.failures.isEmpty)
        for u in [db, wal, shm] { XCTAssertFalse(fm.fileExists(atPath: u.path), u.lastPathComponent) }
        XCTAssertTrue(fm.fileExists(atPath: unrelated.path))
        let back = await Cleaner.restore(session, trashFolders: [trash], pathGuard: pathGuard)
        XCTAssertEqual(back.restored, 3)
        for u in [db, wal, shm] { XCTAssertTrue(fm.fileExists(atPath: u.path), u.lastPathComponent) }
    }

    // B-M2: a companion picked on its own beside its database moves once, with the database.
    func testACompanionPickedWithItsDatabaseMovesOnce() async throws {
        let dir = home.appendingPathComponent("Library/Application Support/Google/Chrome/Default")
        let db = try file(dir.appendingPathComponent("History"), bytes: 100)
        let journal = try file(dir.appendingPathComponent("History-journal"), bytes: 100)
        let session = await Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash))
            .clean([finding(journal), finding(db)])
        XCTAssertEqual(session.records.count, 2)
        XCTAssertTrue(session.failures.isEmpty, "\(session.failures)")
    }

    // B-M2: a companion picked alone (its database stays) is moved like any file.
    func testACompanionPickedAloneStillMoves() async throws {
        let dir = home.appendingPathComponent("Library/Caches/x")
        try file(dir.appendingPathComponent("data.db"), bytes: 100)
        let wal = try file(dir.appendingPathComponent("data.db-wal"), bytes: 100)
        let session = await Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash)).clean([finding(wal)])
        XCTAssertEqual(session.records.count, 1)
    }

    // A-L3: if a folder above the item is swapped for a link between the check and the move, what got moved
    // is put back and nothing is recorded as cleaned.
    func testSomethingSwappedInDuringTheMoveIsPutBack() async throws {
        let item = try file(home.appendingPathComponent("Library/Caches/A/x"), bytes: 10)
        let elsewhere = root.appendingPathComponent("elsewhere")
        let other = try file(elsewhere.appendingPathComponent("x"), bytes: 20, fill: 7)
        let session = await Cleaner(pathGuard: pathGuard, trasher: SwappingTrasher(trashDir: trash, elsewhere: elsewhere))
            .clean([finding(item)])
        XCTAssertTrue(session.records.isEmpty)
        let reason = try XCTUnwrap(session.failures.first?.reason)
        XCTAssertTrue(reason.contains("changed"), reason)
        XCTAssertEqual(try Data(contentsOf: other), Data(repeating: 7, count: 20), "the other file is back")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.path), [])
    }

    // Part 3: the file number is read before the move, so Put back works when the Trash can't be read.
    func testFileIDIsKeptWhenTheTrashCantBeRead() async throws {
        let item = try file(home.appendingPathComponent("Library/Caches/A/x"), bytes: 10)
        let id = inode(item)
        let session = await Cleaner(pathGuard: pathGuard, trasher: SilentTrasher(trashDir: trash)).clean([finding(item)])
        XCTAssertEqual(session.records.first?.fileID, id)
    }

    // A-L2: when macOS refuses to put something back, the advice fits a restore, not a move to the Trash.
    // Phase 28: it names Finder's Put Back, which also returns items macOS protects (with the password).
    func testRefusedPutBackPointsToFindersPutBack() async throws {
        let dir = home.appendingPathComponent("Downloads/locked")
        let item = try file(dir.appendingPathComponent("a.pdf"), bytes: 10)
        let session = await Cleaner(pathGuard: pathGuard, trasher: FakeTrasher(trashDir: trash)).clean([finding(item)])
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        let result = await Cleaner.restore(session, trashFolders: [trash], pathGuard: pathGuard)
        XCTAssertEqual(result.restored, 0)
        let reason = try XCTUnwrap(result.failures.first?.reason)
        XCTAssertTrue(reason.contains("choose Put Back"), reason)
        XCTAssertFalse(reason.contains("Drag it to the Trash"), reason)
    }

    // A-L5: a clone (Finder's Duplicate) shares the kept copy's data, so removing it frees nothing.
    func testClonesOfTheKeptCopyFreeNothing() throws {
        let dir = home.appendingPathComponent("Documents")
        let a = try file(dir.appendingPathComponent("a.mov"), bytes: 2_000_000, fill: 3)
        try fm.copyItem(at: a, to: dir.appendingPathComponent("b.mov"))  // APFS clones on copy
        try file(dir.appendingPathComponent("c.mov"), bytes: 2_000_000, fill: 3)  // a real second copy
        let groups = DuplicateFinder.find(in: [dir])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].files.count, 3)
        XCTAssertEqual(groups[0].extraBytes, 2_000_000, "only the real copy frees space")
    }

    // A-L5: a hard-linked file is counted once in a folder's size.
    func testHardLinksCountOnceInAFolder() throws {
        let dir = home.appendingPathComponent("Library/Caches/linked")
        let a = try file(dir.appendingPathComponent("a"), bytes: 100_000)
        try fm.linkItem(at: a, to: dir.appendingPathComponent("b"))
        XCTAssertEqual(DiskSize.allocated(dir), DiskSize.allocated(a))
    }

    // A-L5: a hard-linked photo is one photo, not two look-alikes.
    func testSimilarImagesSkipHardLinks() throws {
        let dir = home.appendingPathComponent("Pictures/x")
        let a = try file(dir.appendingPathComponent("a.jpg"), bytes: 30_000)
        try fm.linkItem(at: a, to: dir.appendingPathComponent("b.jpg"))
        XCTAssertEqual(SimilarImageFinder.imageFiles(in: [dir]).count, 1)
    }

    // A-L4: "Keep one of each" picks only exact copies; look-alike photos are picked one by one.
    func testKeepOneOfEachIsForExactCopiesOnly() {
        let g = CopyGroup(files: [URL(fileURLWithPath: "/u/a"), URL(fileURLWithPath: "/u/b")], bytes: [1, 1],
                          keeper: URL(fileURLWithPath: "/u/a"))
        let exact = DuplicateFinder.keepOnePicks([g], identical: true)
        XCTAssertEqual(exact.pick, ["/u/b"])
        XCTAssertEqual(exact.unpick, ["/u/a"])
        let alike = DuplicateFinder.keepOnePicks([g], identical: false)
        XCTAssertTrue(alike.pick.isEmpty && alike.unpick.isEmpty)
    }

    // B-L9: a "?", "#" or "%" in the path can't change which database opens, and a change still in the
    // journal shows.
    func testPermissionsReadEscapesThePathAndSeesTheJournal() throws {
        let dir = root.appendingPathComponent("odd?name#100%")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("TCC.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        PRAGMA journal_mode=WAL;
        PRAGMA wal_autocheckpoint=0;
        CREATE TABLE access (service TEXT, client TEXT, client_type INTEGER, auth_value INTEGER, last_modified INTEGER);
        INSERT INTO access VALUES ('kTCCServiceCamera', 'us.zoom.xos', 0, 2, 1700000000);
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        // Still in the -wal file: the database file alone doesn't have it yet.
        let grants = PermissionsReader.read([url])
        XCTAssertEqual(grants.map(\.client), ["us.zoom.xos"])
        XCTAssertFalse(PermissionsReader.uri(url).contains("?name"))
    }
}
