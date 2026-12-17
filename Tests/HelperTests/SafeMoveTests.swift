import XCTest
@testable import DustbunnyHelperKit

/// The helper's moves on real files. "Root" is the test's own user and the person someone else (`HelperWorld`).
final class SafeMoveTests: XCTestCase {
    private var world: HelperWorld!

    override func setUpWithError() throws { world = try HelperWorld() }
    override func tearDown() { world.remove() }

    private func toTrash(_ url: URL, name: String? = nil, id: (Int64, UInt64)? = nil,
                         mover: SafeMove? = nil) -> Result<URL, HelperRefusal> {
        let (device, fileNumber) = id ?? world.id(url) ?? (0, 0)
        return (mover ?? world.mover).toTrash(url.path, device: device, fileNumber: fileNumber,
                                              trashName: name ?? url.lastPathComponent)
    }

    func testMovesIntoTheTrashAndKeepsTheFileNumber() throws {
        let app = try world.app("iMovie.app")
        let before = try XCTUnwrap(world.id(app))
        let landed = try toTrash(app).get()
        XCTAssertEqual(landed.path, world.trash.appendingPathComponent("iMovie.app").path)
        XCTAssertFalse(world.exists(app))
        XCTAssertEqual(world.id(landed)?.fileNumber, before.fileNumber)
        XCTAssertTrue(world.exists(landed.appendingPathComponent("Contents/MacOS/program")))
    }

    func testSwappedItemIsRefused() throws {
        let app = try world.app("iMovie.app")
        let real = try XCTUnwrap(world.id(app))
        XCTAssertEqual(toTrash(app, id: (real.device, real.fileNumber + 1)), .failure(.changed))
        XCTAssertEqual(toTrash(app, id: (real.device + 1, real.fileNumber)), .failure(.changed))
        XCTAssertTrue(world.exists(app), "nothing moved")
    }

    func testAnItemSwappedDuringTheMoveIsPutBackAndReported() throws {
        let app = try world.app("iMovie.app")
        let checked = try XCTUnwrap(world.id(app))
        let w: HelperWorld = world
        let decoy = w.elsewhere.appendingPathComponent("decoy.app")
        var mover = w.mover
        // Between the check and the rename, another program puts something else under the name.
        mover.beforeRename = {
            try? FileManager.default.moveItem(at: app, to: w.elsewhere.appendingPathComponent("moved.app"))
            _ = try? w.app("decoy.app", in: w.elsewhere)
            try? FileManager.default.moveItem(at: decoy, to: app)
        }
        XCTAssertEqual(toTrash(app, id: (checked.device, checked.fileNumber), mover: mover), .failure(.changed))
        XCTAssertTrue(world.exists(app), "whatever arrived is put back")
        XCTAssertNotEqual(world.id(app)?.fileNumber, checked.fileNumber)
        XCTAssertFalse(world.exists(world.trash.appendingPathComponent("iMovie.app")))
    }

    func testLinkInThePathIsRefused() throws {
        let app = try world.app("iMovie.app")
        // The same app through `/var`, which is a link to `/private/var`.
        guard world.root.path.hasPrefix("/private/") else { throw XCTSkip("temporary folder isn't under /private") }
        let viaLink = URL(fileURLWithPath: String(app.path.dropFirst("/private".count)))
        XCTAssertEqual(toTrash(viaLink, id: world.id(app)), .failure(.linkInPath))
        // A folder in Applications that is a link to a folder holding an app.
        let real = world.elsewhere.appendingPathComponent("Real")
        try world.app("Other.app", in: real)
        let link = world.apps.appendingPathComponent("Linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let other = link.appendingPathComponent("Other.app")
        XCTAssertNotEqual(toTrash(other, id: world.id(real.appendingPathComponent("Other.app"))).refusal, nil)
        XCTAssertTrue(world.exists(app))
        XCTAssertTrue(world.exists(real.appendingPathComponent("Other.app")))
    }

    func testTrashThatIsALinkIsRefused() throws {
        let app = try world.app("iMovie.app")
        let elsewhereTrash = world.elsewhere.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at: elsewhereTrash, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: world.trash)
        try FileManager.default.createSymbolicLink(at: world.trash, withDestinationURL: elsewhereTrash)
        XCTAssertEqual(toTrash(app), .failure(.trashUnusable))
        XCTAssertTrue(world.exists(app))
    }

    func testMissingOrForeignTrashIsRefused() throws {
        let app = try world.app("iMovie.app")
        let someoneElses = SafeMove(policy: HelperPolicy(person: world.person, applicationFolders: [world.apps],
                                                     protectedOwner: world.me, trashOwner: 0))
        XCTAssertEqual(toTrash(app, mover: someoneElses), .failure(.trashUnusable), "a Trash that isn't the person's")
        try FileManager.default.removeItem(at: world.trash)
        XCTAssertEqual(toTrash(app), .failure(.trashUnusable))
        XCTAssertTrue(world.exists(app))
    }

    func testTakenNameIsNotOverwritten() throws {
        let app = try world.app("iMovie.app")
        let earlier = try world.file(world.trash.appendingPathComponent("iMovie.app"), "earlier")
        let landed = try toTrash(app).get()
        XCTAssertEqual(landed.lastPathComponent, HelperPolicy.timedName("iMovie.app", at: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertEqual(try String(contentsOf: earlier, encoding: .utf8), "earlier")

        let second = try world.app("iMovie.app")
        XCTAssertEqual(toTrash(second), .failure(.nameTaken), "both names taken")
        XCTAssertTrue(world.exists(second))
    }

    func testOnlyWhatTheGuardAndPolicyAllow() throws {
        let outside = try world.file(world.elsewhere.appendingPathComponent("file"))
        XCTAssertEqual(toTrash(outside), .failure(.outsideGuard))
        let keychain = try world.file(world.home.appendingPathComponent("Library/Keychains/login.keychain-db"))
        XCTAssertEqual(toTrash(keychain), .failure(.outsideGuard))
        let piece = try world.app("iMovie.app").appendingPathComponent("Contents/MacOS/program")
        XCTAssertNotNil(toTrash(piece).refusal)
        XCTAssertTrue(world.exists(piece))
        let gone = world.apps.appendingPathComponent("Gone.app")
        XCTAssertEqual(toTrash(gone, id: (1, 1)), .failure(.gone))
        let standard = SafeMove(policy: HelperPolicy(person: Person(uid: HelperWorld.personUID, groups: [20], home: world.home),
                                                     applicationFolders: [world.apps], protectedOwner: world.me,
                                                     trashOwner: world.me))
        XCTAssertEqual(toTrash(try world.app("Pages.app"), mover: standard), .failure(.notAdmin))
    }

    func testBadNamesAreRefused() throws {
        let app = try world.app("iMovie.app")
        for name in ["..", "../../etc", "a/b", ""] {
            XCTAssertEqual(toTrash(app, name: name), .failure(.badName), name)
        }
        let dotted = URL(fileURLWithPath: world.apps.path + "/./iMovie.app")
        XCTAssertEqual(world.mover.toTrash(dotted.path + "/..", device: 0, fileNumber: 0, trashName: "x"), .failure(.badName))
        XCTAssertTrue(world.exists(app))
    }

    func testOtherVolumeIsRefused() throws {
        // Needs a second volume; like VolumeTests, opt-in.
        guard let volume = ProcessInfo.processInfo.environment["DUSTBUNNY_OTHER_VOLUME"] else {
            throw XCTSkip("set DUSTBUNNY_OTHER_VOLUME to a writable folder on another volume")
        }
        let folder = URL(fileURLWithPath: Person.realPath(volume)!).appendingPathComponent("helper-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try world.app("Far.app", in: folder)
        let mover = SafeMove(policy: HelperPolicy(person: world.person, applicationFolders: [world.apps, folder],
                                                  protectedOwner: world.me, trashOwner: world.me))
        XCTAssertEqual(toTrash(app, mover: mover), .failure(.otherVolume))
        XCTAssertTrue(world.exists(app))
    }
}

extension Result where Failure == HelperRefusal {
    var refusal: HelperRefusal? { if case .failure(let r) = self { return r } else { return nil } }
}
