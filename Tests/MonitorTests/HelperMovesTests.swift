import XCTest
import DustbunnyCore
import DustbunnyHelperKit
@testable import Dustbunny

/// Phase 35 step 4: moving and Put back through the root helper, with the helper faked (tests can't run as root or
/// reach it). Real files in a temporary folder stand for the item and the Trash.
final class HelperMovesTests: XCTestCase {
    private var dir: URL!
    private var trash: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: Person.realPath(NSTemporaryDirectory())!)
            .appendingPathComponent("helper-moves-\(UUID().uuidString)")
        trash = dir.appendingPathComponent("Trash")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
    }
    override func tearDown() { try? fm.removeItem(at: dir) }

    private func item(_ name: String = "Old.app") throws -> (URL, SafeMove.Target) {
        let url = dir.appendingPathComponent(name)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        var st = stat()
        XCTAssertEqual(lstat(url.path, &st), 0)
        return (url, SafeMove.Target(path: url.path, device: Int64(st.st_dev), fileNumber: UInt64(st.st_ino)))
    }

    // MARK: Moving

    func testMovesThroughTheHelper() async throws {
        let (url, target) = try item()
        let sent = Calls()
        let trasher = HelperTrasher(target: target, trashFolder: trash) { t, name in
            sent.add("\(t.path)|\(name)")
            return (0, "/Users/someone/.Trash/Old.app")
        }
        let landed = try await trasher.trash(url)
        XCTAssertEqual(landed?.path, "/Users/someone/.Trash/Old.app")
        XCTAssertEqual(sent.all, ["\(url.path)|Old.app"], "the helper's spelling and the item's own name")
    }

    func testARefusalIsExplained() async throws {
        let (url, target) = try item()
        let trasher = HelperTrasher(target: target, trashFolder: trash) { _, _ in (HelperRefusal.otherVolume.rawValue, nil) }
        do {
            _ = try await trasher.trash(url)
            XCTFail("refused")
        } catch let e as HelperTrasher.Failed {
            XCTAssertEqual(e, .refused(.otherVolume))
            XCTAssertEqual(e.errorDescription, HelperRefusal.otherVolume.explanation)
        }
        let odd = HelperTrasher(target: target, trashFolder: trash) { _, _ in (0, nil) }
        await XCTAssertThrowsAsync(try await odd.trash(url), .refused(.failed), "\"done\" with no place isn't a move")
    }

    /// R9: once a request is sent, a helper that doesn't answer never hands over to Finder. The item is looked
    /// for by its file number instead.
    func testNoFinderFallbackAfterASentRequest() async throws {
        let (url, target) = try item()
        let finder = CountingTrasher(), usual = CountingTrasher()
        var trasher = OneByFinderTrasher(finderPath: url.path)
        trasher.finder = HelperTrasher(target: target, trashFolder: trash) { _, _ in nil }
        trasher.usual = usual
        await XCTAssertThrowsAsync(try await trasher.trash(url), .noAnswerStillThere)
        XCTAssertEqual(finder.count + usual.count, 0, "nothing else was asked")
        XCTAssertTrue(fm.fileExists(atPath: url.path))

        // It moved, but the answer was lost: found in the Trash by its file number.
        let moved = HelperTrasher(target: target, trashFolder: trash) { [trash] t, name in
            try? FileManager.default.moveItem(atPath: t.path, toPath: trash!.appendingPathComponent(name).path)
            return nil
        }
        let landed = try await moved.trash(url)
        XCTAssertEqual(landed.map { MoveCheck.fileNumber($0) }, target.fileNumber)

        // Gone from both places.
        let (other, otherTarget) = try item("Other.app")
        let lost = HelperTrasher(target: otherTarget, trashFolder: trash) { t, _ in
            try? FileManager.default.removeItem(atPath: t.path)
            return nil
        }
        await XCTAssertThrowsAsync(try await lost.trash(other), .noAnswerNotFound)
    }

    // MARK: Put back

    func testOnlySystemItemsGoThroughTheHelper() async throws {
        let (from, _) = try item()
        let to = dir.appendingPathComponent("Back.app")
        let usual = RecordingPutBack(), sent = Calls()
        var mover = HelperPutBack(helperOn: true)
        mover.owner = { _ in 501 }
        mover.usual = usual
        mover.send = { _, _, _ in sent.add("x"); return 0 }
        try await mover.putBack(from, to: to, fileID: 7)
        XCTAssertEqual(usual.count, 1, "the person's own item moves as before")
        XCTAssertEqual(sent.all, [])
    }

    func testSystemItemsGoThroughTheHelperWithItsSpelling() async throws {
        let (from, _) = try item()
        let usual = RecordingPutBack(), sent = Calls()
        var mover = HelperPutBack(helperOn: true)
        mover.owner = { _ in 0 }
        mover.usual = usual
        mover.send = { trashed, original, id in sent.add("\(trashed)|\(original)|\(id)"); return 0 }
        // The folder spelled another way: the helper gets it as macOS names it.
        let odd = URL(fileURLWithPath: dir.path + "/./Back.app")
        try await mover.putBack(from, to: odd, fileID: 7)
        XCTAssertEqual(sent.all, ["\(from.path)|\(dir.path)/Back.app|7"])
        XCTAssertEqual(usual.count, 0)

        mover.send = { _, _, _ in HelperRefusal.destinationTaken.rawValue }
        await XCTAssertThrowsAsync(try await mover.putBack(from, to: odd, fileID: 7), HelperPutBack.Failed.refused(.destinationTaken))

        // The helper never makes folders, and isn't asked when the folder is gone.
        let calls = Calls()
        mover.send = { _, _, _ in calls.add("x"); return 0 }
        await XCTAssertThrowsAsync(try await mover.putBack(from, to: dir.appendingPathComponent("Gone/Back.app"), fileID: 7),
                                   HelperPutBack.Failed.refused(.destinationFolderMissing))
        XCTAssertEqual(calls.all, [])
    }

    func testSystemItemsWithTheHelperOff() async throws {
        let (from, _) = try item()
        let to = dir.appendingPathComponent("Back.app")
        var mover = HelperPutBack(helperOn: false)
        mover.owner = { _ in 0 }
        mover.send = { _, _, _ in XCTFail("the helper is off"); return 0 }
        mover.usual = RecordingPutBack(fails: NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError))
        await XCTAssertThrowsAsync(try await mover.putBack(from, to: to, fileID: 7), HelperPutBack.Failed.needsHelper)
        let usual = RecordingPutBack()
        mover.usual = usual
        try await mover.putBack(from, to: to, fileID: 7)
        XCTAssertEqual(usual.count, 1, "tried as the person first, as before")
    }

    func testAPutBackWithoutAnAnswer() async throws {
        let (from, target) = try item()
        let to = dir.appendingPathComponent("Back.app")
        var mover = HelperPutBack(helperOn: true)
        mover.owner = { _ in 0 }
        mover.send = { _, _, _ in nil }
        await XCTAssertThrowsAsync(try await mover.putBack(from, to: to, fileID: target.fileNumber),
                                   HelperPutBack.Failed.noAnswerStillInTrash)
        mover.send = { trashed, original, _ in try? FileManager.default.moveItem(atPath: trashed, toPath: original); return nil }
        try await mover.putBack(from, to: to, fileID: target.fileNumber)
        XCTAssertEqual(MoveCheck.fileNumber(to), target.fileNumber, "it went back; the answer was lost")
    }

    // MARK: Which way, and what the confirm says

    func testTheWay() {
        let W = ProtectedNote.self
        XCTAssertEqual(W.way(state: .on, takesIt: true, reinstallAdvised: false), .helper)
        XCTAssertEqual(W.way(state: .on, takesIt: false, reinstallAdvised: false), .finder, "what the helper would refuse")
        XCTAssertEqual(W.way(state: .off, takesIt: true, reinstallAdvised: false), .finderOffering(waiting: false))
        XCTAssertEqual(W.way(state: .waitingForApproval, takesIt: true, reinstallAdvised: false), .finderOffering(waiting: true))
        XCTAssertEqual(W.way(state: .off, takesIt: false, reinstallAdvised: false), .finder, "no offer it can't keep")
        XCTAssertEqual(W.way(state: .off, takesIt: true, reinstallAdvised: true), .finder, "needs a fresh copy first")
        for state in [HelperModel.State.unavailable("x"), .checking, .stoppedByMacOS, .refusing(.newerHelperSeen), .otherVersion] {
            XCTAssertEqual(W.way(state: state, takesIt: true, reinstallAdvised: false), .finder, "\(state)")
        }
    }

    func testTheConfirmSaysHowItGoes() {
        let helper = ProtectedNote.message(.helper, detail: "An app")
        XCTAssertTrue(helper.contains("no password"))
        XCTAssertTrue(helper.contains("Put back in History"))
        XCTAssertFalse(helper.contains("Finder"))
        let offering = ProtectedNote.message(.finderOffering(waiting: false), detail: "An app")
        XCTAssertTrue(offering.contains("asks for your Mac's password"))
        XCTAssertTrue(offering.contains("moves nothing by itself"))
        XCTAssertFalse(ProtectedNote.message(.finder, detail: "An app").contains("allow Dustbunny"))
    }
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ s: String) { lock.withLock { list.append(s) } }
    var all: [String] { lock.withLock { list } }
}

private final class CountingTrasher: Trasher, @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var count: Int { lock.withLock { n } }
    func trash(_ url: URL) async throws -> URL? { lock.withLock { n += 1 }; return nil }
}

private final class RecordingPutBack: PutBackMover, @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    private let fails: Error?
    init(fails: Error? = nil) { self.fails = fails }
    var count: Int { lock.withLock { n } }
    func putBack(_ from: URL, to: URL, fileID: UInt64) async throws {
        lock.withLock { n += 1 }
        if let fails { throw fails }
    }
}

private func XCTAssertThrowsAsync<E: Error & Equatable>(_ body: @autoclosure () async throws -> some Any, _ expected: E,
                                                        _ message: String = "", file: StaticString = #filePath,
                                                        line: UInt = #line) async {
    do {
        _ = try await body()
        XCTFail("no error: \(message)", file: file, line: line)
    } catch let e as E {
        XCTAssertEqual(e, expected, message, file: file, line: line)
    } catch {
        XCTFail("other error \(error): \(message)", file: file, line: line)
    }
}

private func XCTAssertThrowsAsync(_ body: @autoclosure () async throws -> some Any, _ expected: HelperTrasher.Failed,
                                  _ message: String = "", file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await body()
        XCTFail("no error: \(message)", file: file, line: line)
    } catch let e as HelperTrasher.Failed {
        XCTAssertEqual(e, expected, message, file: file, line: line)
    } catch {
        XCTFail("other error \(error): \(message)", file: file, line: line)
    }
}
