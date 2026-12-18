import XCTest
@testable import DustbunnyCore

/// Every History save made during a clean, in order.
final class Saves: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [CleanupSession] = []
    func add(_ s: CleanupSession) { lock.lock(); all.append(s); lock.unlock() }
    var sessions: [CleanupSession] { lock.lock(); defer { lock.unlock() }; return all }
}

/// Phase 23: cleaning, Put back and History in the cases that go wrong. Fake home and fake Trash only.
final class CleanerFlowTests: XCTestCase {
    var h: FakeHome!
    let fm = FileManager.default

    override func setUpWithError() throws { h = try FakeHome() }
    override func tearDownWithError() throws { h.remove() }

    func finding(_ url: URL) -> Finding {
        Finding(ruleID: "x", area: .junk, url: url, title: url.lastPathComponent, detail: "", bytes: 1, safety: .safe)
    }

    func cache(_ name: String) throws -> URL {
        try h.put("Library/Caches/\(name)/blob").deletingLastPathComponent()
    }

    var cleaner: Cleaner { Cleaner(pathGuard: h.pathGuard, trasher: FakeTrasher(trashDir: h.trash)) }

    func restore(_ s: CleanupSession) async -> (restored: Int, failures: [Failure]) {
        await Cleaner.restore(s, trashFolders: [h.trash], pathGuard: h.pathGuard)
    }

    // MARK: cleaning

    // A link to your Documents, picked: the link goes, the Documents stay.
    func testALinkPickMovesOnlyTheLink() async throws {
        let report = try h.put("Documents/report.pdf")
        let link = h.home.appendingPathComponent("Library/Caches/shortcut")
        try h.link("Library/Caches/shortcut", to: report.deletingLastPathComponent())
        XCTAssertEqual(try h.pathGuard.check(link).path, PathGuard.resolveParent(link).path)
        let session = await cleaner.clean([finding(link)])
        XCTAssertEqual(session.records.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: report.path))
        let landed = try XCTUnwrap(session.records.first?.trashedPath)
        XCTAssertEqual(try fm.attributesOfItem(atPath: landed)[.type] as? FileAttributeType, .typeSymbolicLink)
    }

    func testOneFailedMoveDoesntStopTheRest() async throws {
        let a = try cache("A"), b = try cache("B"), c = try cache("C")
        let saves = Saves()
        let session = await Cleaner(pathGuard: h.pathGuard, trasher: RefusingTrasher(trashDir: h.trash, refuse: ["B"]))
            .clean([finding(a), finding(b), finding(c)], recorded: { saves.add($0) })
        XCTAssertEqual(Set(session.records.map { URL(fileURLWithPath: $0.originalPath).lastPathComponent }), ["A", "C"])
        XCTAssertEqual(session.failures.map(\.title), ["B"])
        XCTAssertEqual(session.failures.first?.reason, "macOS didn't allow it. Drag it to the Trash in Finder instead.")
        XCTAssertTrue(fm.fileExists(atPath: b.path))
        XCTAssertEqual(saves.sessions.map(\.records.count), [1, 2], "History saved after each move")
    }

    // Gone between the scan and Clean up: said so, and what was inside isn't called "stayed".
    func testAPickAlreadyGoneIsReportedAsGone() async throws {
        let a = try cache("A")
        let inner = try h.put("Library/Caches/A/inner/blob").deletingLastPathComponent()
        try fm.removeItem(at: a)
        let session = await cleaner.clean([finding(a), finding(inner)])
        XCTAssertTrue(session.records.isEmpty)
        XCTAssertEqual(session.failures.map(\.reason), ["It's already gone."])
    }

    // The app wasn't picked (or was unpicked): its data stays with it.
    func testDataOfAnAppThatWasntPickedStays() async throws {
        let data = try h.put("Library/Application Support/com.example.foo/db").deletingLastPathComponent()
        let app = h.apps.appendingPathComponent("Foo.app")
        let dataF = finding(data)
        let session = await cleaner.clean([dataF], dependsOn: [dataF.id: app.path])
        XCTAssertTrue(session.records.isEmpty)
        XCTAssertEqual(session.failures.first?.reason, "Its app stayed, so this stayed too.")
        XCTAssertTrue(fm.fileExists(atPath: data.path))
    }

    // MARK: Put back

    func testUnknownLandingPlaceIsRecordedAndPutBackSaysSo() async throws {
        let a = try cache("A")
        let session = await Cleaner(pathGuard: h.pathGuard, trasher: SilentTrasher(trashDir: h.trash)).clean([finding(a)])
        let record = try XCTUnwrap(session.records.first)
        XCTAssertNil(record.trashedPath)
        XCTAssertNotNil(record.fileID, "read before the move")
        let result = await restore(session)
        XCTAssertEqual(result.restored, 0)
        XCTAssertEqual(result.failures.first?.reason, "Dustbunny doesn't know where it went. Look in the Trash.")
        let left = Cleaner.remaining(session, failures: result.failures)
        XCTAssertFalse(left.restored)
        XCTAssertEqual(left.records.count, 1)
    }

    func testPutBackRecreatesTheFolderItCameFrom() async throws {
        let sub = try h.put("Library/Caches/com.example.tool/sub/blob").deletingLastPathComponent()
        let session = await cleaner.clean([finding(sub)])
        try fm.removeItem(at: sub.deletingLastPathComponent())
        let result = await restore(session)
        XCTAssertEqual(result.restored, 1, "\(result.failures)")
        XCTAssertTrue(fm.fileExists(atPath: sub.appendingPathComponent("blob").path))
    }

    func testPutBackAfterTheTrashWasEmptied() async throws {
        let a = try cache("A")
        let session = await cleaner.clean([finding(a)])
        try fm.removeItem(atPath: try XCTUnwrap(session.records.first?.trashedPath))
        let result = await restore(session)
        XCTAssertEqual(result.restored, 0)
        XCTAssertEqual(result.failures.first?.reason, "It's no longer in the Trash (the Trash was probably emptied).")
        XCTAssertFalse(fm.fileExists(atPath: a.path))
    }

    /// Asked by the maintainer: History offered Put back for sessions whose items were emptied from the Trash,
    /// which can never work. It's offered only while something can still be found.
    func testPutBackIsOfferedOnlyWhileItsItemsAreInTheTrash() async throws {
        let a = try cache("A"), b = try cache("B")
        let session = await cleaner.clean([finding(a), finding(b)])
        XCTAssertEqual(Cleaner.puttableBack(session), 2)
        let landedA = try XCTUnwrap(session.records.first?.trashedPath)
        try fm.removeItem(atPath: landedA)
        XCTAssertEqual(Cleaner.putBackState(session.records[0]), .notInTrash, "emptied")
        XCTAssertEqual(Cleaner.puttableBack(session), 1, "one of two still there")
        try fm.removeItem(atPath: try XCTUnwrap(session.records.last?.trashedPath))
        XCTAssertEqual(Cleaner.puttableBack(session), 0, "the whole Trash emptied")
        let back = await restore(session)
        XCTAssertEqual(back.restored, 0, "and Put back agrees: nothing comes back")
    }

    func testPutBackIsntOfferedWhenAnotherItemHasTheNameOrTheLandingPlaceIsUnknown() async throws {
        let a = try cache("A")
        let session = await cleaner.clean([finding(a)])
        let landed = try XCTUnwrap(session.records.first?.trashedPath)
        try fm.removeItem(atPath: landed)
        try Data("new".utf8).write(to: URL(fileURLWithPath: landed))
        XCTAssertEqual(Cleaner.putBackState(session.records[0]), .notInTrash, "a later item with the same name")
        let back = await restore(session)
        XCTAssertEqual(back.restored, 0)

        let b = try cache("B")
        let silent = await Cleaner(pathGuard: h.pathGuard, trasher: SilentTrasher(trashDir: h.trash)).clean([finding(b)])
        XCTAssertEqual(Cleaner.puttableBack(silent), 0, "Dustbunny never knew where it went")
        XCTAssertEqual(Cleaner.putBackState(silent.records[0]), .unknown, "so it isn't called out of the Trash")
        var restored = session
        restored.restored = true
        XCTAssertEqual(Cleaner.puttableBack(restored), 0, "already put back")
    }

    /// Without Full Disk Access macOS may refuse to show what's in the Trash. That isn't "gone": Put back
    /// stays on offer, as `restore` goes ahead when it can't read the file number.
    func testPutBackStaysOfferedWhenTheTrashCantBeLookedInto() async throws {
        let a = try cache("A")
        let session = await cleaner.clean([finding(a)])
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: h.trash.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: h.trash.path) }
        XCTAssertEqual(Cleaner.putBackState(session.records[0]), .inTrash)
        XCTAssertEqual(Cleaner.puttableBack(session), 1)
    }

    /// Found by the maintainer: a cleanup saved before 2.0.1 (no file numbers) said "Look in the Trash" long after
    /// the Trash was emptied. Nothing where the item landed is certain without a number; something there isn't.
    func testOldHistoryWithoutFileNumbersIsCalledGoneOnceItIs() async throws {
        let a = try cache("A")
        let session = await cleaner.clean([finding(a)])
        let r = try XCTUnwrap(session.records.first)
        let landed = try XCTUnwrap(r.trashedPath)
        let old = TrashRecord(title: r.title, originalPath: r.originalPath, trashedPath: landed, bytes: r.bytes)
        XCTAssertNil(old.fileID)
        XCTAssertEqual(Cleaner.putBackState(old), .unknown, "something is there, but it may be another item")
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: h.trash.path)
        XCTAssertEqual(Cleaner.putBackState(old), .unknown, "can't be looked into")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: h.trash.path)
        try fm.removeItem(atPath: landed)
        XCTAssertEqual(Cleaner.putBackState(old), .notInTrash, "emptied")
    }

    // MARK: Is there anything to empty

    func testTrashIsEmptyOnlyWhenEveryTrashIs() throws {
        let other = h.root.appendingPathComponent("Other Trash")
        try fm.createDirectory(at: h.trash, withIntermediateDirectories: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let missing = h.root.appendingPathComponent("No Trash")
        let all = [h.trash, other, missing]
        XCTAssertEqual(TrashContents.of(all), .empty)
        try Data().write(to: h.trash.appendingPathComponent(".DS_Store"))
        XCTAssertEqual(TrashContents.of(all), .empty, "Finder's own file isn't something to empty")
        let hidden = other.appendingPathComponent(".hidden")
        try Data().write(to: hidden)
        XCTAssertEqual(TrashContents.of(all), .hasItems, "another drive's Trash, a hidden file")
        try fm.removeItem(at: hidden)
        XCTAssertEqual(TrashContents.of(all), .empty)
    }

    /// Without Full Disk Access a Trash can't be listed. That isn't "empty": Empty Trash must stay on.
    func testATrashThatCantBeReadIsntCalledEmpty() throws {
        let other = h.root.appendingPathComponent("Other Trash")
        try fm.createDirectory(at: h.trash, withIntermediateDirectories: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: h.trash.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: h.trash.path) }
        XCTAssertEqual(TrashContents.of([h.trash, other]), .unknown)
        XCTAssertEqual(TrashContents.of([other, h.trash]), .unknown)
        try Data().write(to: other.appendingPathComponent("x"))
        XCTAssertEqual(TrashContents.of([h.trash, other]), .hasItems)
    }

    /// Put back hands the move to the mover it's given (the app's sends protected items to the root helper), and
    /// only after its own checks: an item whose place is taken never reaches it.
    func testPutBackUsesTheGivenMoverAfterItsChecks() async throws {
        let a = try cache("A"), b = try cache("B")
        let session = await cleaner.clean([finding(a), finding(b)])
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        let mover = RecordingMover()
        let result = await Cleaner.restore(session, trashFolders: [h.trash], pathGuard: h.pathGuard, mover: mover)
        XCTAssertEqual(result.restored, 1)
        XCTAssertEqual(result.failures.map(\.path), [b.path], "B's place is taken")
        let landedA = try XCTUnwrap(session.records.first { $0.originalPath == a.path })
        XCTAssertEqual(mover.calls.map(\.to), [a.path], "only A reached the mover")
        XCTAssertEqual(mover.calls.first?.fileID, landedA.fileID)
        XCTAssertTrue(fm.fileExists(atPath: a.path))
    }

    /// A mover's own error (the root helper's) is what the person reads, even when the item has left the Trash:
    /// "the Trash was probably emptied" is only for file errors (code review, 2026-12-18).
    func testPutBackKeepsTheMoversOwnReason() async throws {
        let a = try cache("A")
        let session = await cleaner.clean([finding(a)])
        let gone = h.root.appendingPathComponent("elsewhere")
        let result = await Cleaner.restore(session, trashFolders: [h.trash], pathGuard: h.pathGuard,
                                           mover: ThrowingMover(movesTo: gone))
        XCTAssertEqual(result.restored, 0)
        XCTAssertEqual(result.failures.map(\.reason), [ThrowingMover.Said().errorDescription])

        let b = try cache("B")
        let second = await cleaner.clean([finding(b)])
        let emptied = await Cleaner.restore(second, trashFolders: [h.trash], pathGuard: h.pathGuard,
                                            mover: ThrowingMover(movesTo: gone, cocoa: true))
        XCTAssertEqual(emptied.failures.map(\.reason), ["It's no longer in the Trash (the Trash was probably emptied)."])
    }

    // A broken link now sits where the item was. It isn't replaced, and the item stays in the Trash.
    func testPutBackDoesntReplaceABrokenLink() async throws {
        let a = try cache("A")
        let session = await cleaner.clean([finding(a)])
        try fm.createSymbolicLink(at: a, withDestinationURL: h.root.appendingPathComponent("nothing-here"))
        let result = await restore(session)
        XCTAssertEqual(result.restored, 0)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: a.path), h.root.appendingPathComponent("nothing-here").path)
        XCTAssertTrue(fm.fileExists(atPath: try XCTUnwrap(session.records.first?.trashedPath)))
    }

    // The folder an item came from was deleted: its Trash is still found, from the nearest folder that exists.
    // (Only looks the Trash up; nothing is moved.)
    func testTrashFoldersFindATrashWhenTheFolderIsGone() {
        let gone = h.home.appendingPathComponent("deleted-folder/deeper/blob").path
        let session = CleanupSession(id: UUID(), date: Date(),
                                     records: [TrashRecord(title: "x", originalPath: gone, trashedPath: nil, bytes: 1)],
                                     failures: [], restored: false)
        XCTAssertEqual(Cleaner.trashFolders(for: session, home: h.home).count, 2)
    }

    // A damaged or hand-edited history.json can hold paths with "..". Finding their Trash must still finish
    // (it used to loop for ever on "/missing/x/.." and hang Put back).
    func testTrashFoldersFinishForDamagedPaths() {
        let paths = ["/dustbunny-missing/x/..", "/dustbunny-missing/a/../../b/c", "/..", "relative/path", "",
                     h.home.appendingPathComponent("gone/../also-gone/blob").path]
        let session = CleanupSession(id: UUID(), date: Date(),
                                     records: paths.map { TrashRecord(title: "x", originalPath: $0, trashedPath: nil, bytes: 1) },
                                     failures: [], restored: false)
        let done = expectation(description: "trashFolders returns")
        let home = h.home
        DispatchQueue.global().async {
            let folders = Cleaner.trashFolders(for: session, home: home)
            XCTAssertEqual(folders.first, home.appendingPathComponent(".Trash"))
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
    }

    // MARK: History

    func testHistoryDropsOldSessionsWithNothingLeftToPutBack() throws {
        let store = HistoryStore(directory: h.root.appendingPathComponent("history"))
        let inTrash = try h.put("kept", in: h.trash)
        func session(_ trashed: String?, restored: Bool = false) -> CleanupSession {
            CleanupSession(id: UUID(), date: Date(), records: [TrashRecord(title: "x", originalPath: "/x", trashedPath: trashed, bytes: 1)],
                           failures: [], restored: restored)
        }
        let recent = (0..<50).map { _ in session(nil) }
        let emptied = session(h.trash.appendingPathComponent("gone").path)
        let putBack = session(inTrash.path, restored: true)
        let waiting = session(inTrash.path)
        XCTAssertTrue(store.save(recent + [emptied, putBack, waiting]))
        let ids = Set(store.load().map(\.id))
        XCTAssertEqual(ids.count, 51)
        XCTAssertTrue(ids.contains(waiting.id))
        XCTAssertFalse(ids.contains(emptied.id))
        XCTAssertFalse(ids.contains(putBack.id))
    }

    func testHistorySaysWhenItCantBeSaved() throws {
        let notAFolder = try h.put("history-is-a-file", bytes: 10, in: h.root)
        XCTAssertFalse(HistoryStore(directory: notAFolder).save([]))
    }
}

/// A Put back mover that moves as the person and notes each call.
final class RecordingMover: PutBackMover, @unchecked Sendable {
    private let lock = NSLock()
    private var all: [(from: String, to: String, fileID: UInt64)] = []
    var calls: [(from: String, to: String, fileID: UInt64)] { lock.withLock { all } }
    func putBack(_ from: URL, to: URL, fileID: UInt64) async throws {
        lock.withLock { all.append((from.path, to.path, fileID)) }
        try await FileManagerPutBack().putBack(from, to: to, fileID: fileID)
    }
}

/// Takes the item out of the Trash, then fails: with its own error, or a file error.
struct ThrowingMover: PutBackMover {
    struct Said: LocalizedError, Equatable { var errorDescription: String? { "The helper didn't answer. Look where it was." } }
    let movesTo: URL
    var cocoa = false
    func putBack(_ from: URL, to: URL, fileID: UInt64) async throws {
        try? FileManager.default.removeItem(at: movesTo)
        try FileManager.default.moveItem(at: from, to: movesTo)
        if cocoa { throw CocoaError(.fileNoSuchFile) }
        throw Said()
    }
}
