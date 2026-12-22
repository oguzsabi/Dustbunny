import XCTest
@testable import DustbunnyHelperKit

/// Put back through the helper, on real files. History is only a hint, so every request is checked again.
final class PutBackPolicyTests: XCTestCase {
    private var world: HelperWorld!

    override func setUpWithError() throws { world = try HelperWorld() }
    override func tearDown() { world.remove() }

    /// An app moved to the Trash by the helper: (where it was, where it is, its file number).
    private func trashedApp(_ name: String = "iMovie.app") throws -> (URL, URL, UInt64) {
        let app = try world.app(name)
        let id = try XCTUnwrap(world.id(app))
        let landed = try world.mover.toTrash(app.path, device: id.device, fileNumber: id.fileNumber, trashName: name).get()
        return (app, landed, id.fileNumber)
    }

    func testPutsItBackWithTheSameFileNumber() throws {
        let (app, landed, number) = try trashedApp()
        XCTAssertNil(world.mover.putBack(landed.path, to: app.path, fileNumber: number))
        XCTAssertEqual(world.id(app)?.fileNumber, number)
        XCTAssertFalse(world.exists(landed))
    }

    func testEditedHistoryCantMoveOtherFiles() throws {
        let (app, landed, number) = try trashedApp()
        // Not in the Trash: a file of the person's elsewhere.
        let other = try world.file(world.home.appendingPathComponent("Documents/report.txt"))
        XCTAssertEqual(world.mover.putBack(other.path, to: app.path, fileNumber: world.id(other)!.fileNumber), .notInTrash)
        // Another item with the name now.
        XCTAssertEqual(world.mover.putBack(landed.path, to: app.path, fileNumber: number + 1), .changed)
        // Somewhere it may not go.
        for bad in ["/etc/iMovie.app", world.elsewhere.path + "/iMovie.app", world.home.path + "/Library/Keychains/iMovie.app",
                    world.apps.path + "/Utilities/iMovie.app"] {
            XCTAssertNotNil(world.mover.putBack(landed.path, to: bad, fileNumber: number), bad)
        }
        // Through a link to the Trash.
        guard world.root.path.hasPrefix("/private/") else { throw XCTSkip("temporary folder isn't under /private") }
        let viaLink = String(landed.path.dropFirst("/private".count))
        XCTAssertNotNil(world.mover.putBack(viaLink, to: app.path, fileNumber: number))
        XCTAssertTrue(world.exists(landed), "still in the Trash")
    }

    /// Clean up may move settings files of test runs; the helper has no business in Library/Preferences at all.
    func testTheHelperNeverTouchesSettings() throws {
        let (_, landed, number) = try trashedApp()
        let prefs = world.home.appendingPathComponent("Library/Preferences")
        let file = try world.file(prefs.appendingPathComponent("Tests-1B4E28BA-2FA1-41D2-883F-0016D3CCA427.plist"))
        let id = try XCTUnwrap(world.id(file))
        XCTAssertEqual(world.mover.toTrash(file.path, device: id.device, fileNumber: id.fileNumber, trashName: "x.plist"),
                       .failure(.outsideGuard))
        let free = prefs.appendingPathComponent("Tests-1B4E28BA-2FA1-41D2-883F-0016D3CCA428.plist")
        XCTAssertEqual(world.mover.putBack(landed.path, to: free.path, fileNumber: number), .outsideGuard)
        XCTAssertTrue(world.exists(landed))
        XCTAssertTrue(world.exists(file))
    }

    func testTakenPlaceIsRefused() throws {
        let (app, landed, number) = try trashedApp()
        try world.app("iMovie.app")
        XCTAssertEqual(world.mover.putBack(landed.path, to: app.path, fileNumber: number), .destinationTaken)
        XCTAssertTrue(world.exists(landed))
    }

    func testAFileIsNeverPutBackOverAFile() throws {
        let original = try world.file(world.home.appendingPathComponent("Downloads/made-with-sudo.log"), "first")
        let id = try XCTUnwrap(world.id(original))
        let landed = try world.mover.toTrash(original.path, device: id.device, fileNumber: id.fileNumber,
                                             trashName: "made-with-sudo.log").get()
        try world.file(original, "newer")
        XCTAssertEqual(world.mover.putBack(landed.path, to: original.path, fileNumber: id.fileNumber), .destinationTaken)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "newer")
        XCTAssertEqual(try String(contentsOf: landed, encoding: .utf8), "first")
    }

    func testOtherSpellingsOfThePlaceAreRefused() throws {
        let (app, landed, number) = try trashedApp()
        let detour = world.home.path + "/../" + world.apps.lastPathComponent + "/iMovie.app"
        for spelling in [detour, world.apps.path + "/./iMovie.app", world.apps.path + "//iMovie.app",
                         world.root.path + "/APPLICATIONS/iMovie.app"] {
            XCTAssertNotNil(world.mover.putBack(landed.path, to: spelling, fileNumber: number), spelling)
            XCTAssertFalse(world.exists(app), spelling)
        }
        XCTAssertNil(world.mover.putBack(landed.path, to: app.path, fileNumber: number), "the real spelling works")
    }

    func testSomethingSwappedIntoTheTrashIsSentBack() throws {
        let (app, landed, number) = try trashedApp()
        let w: HelperWorld = world
        var mover = w.mover
        // Between the check and the rename, the person's program swaps another item in under the Trash name.
        mover.beforeRename = {
            try? FileManager.default.moveItem(at: landed, to: w.elsewhere.appendingPathComponent("real.app"))
            _ = try? w.app(landed.lastPathComponent, in: w.trash)
        }
        XCTAssertEqual(mover.putBack(landed.path, to: app.path, fileNumber: number), .changed)
        XCTAssertFalse(world.exists(app), "what arrived went back to the Trash")
        XCTAssertTrue(world.exists(landed))
    }

    /// The attack from the security review (Q14): the person's program swaps its own item in under the Trash name
    /// right after the check, and fills the name again once the helper took it, so nothing can go back there. The
    /// helper holds the item where only it reaches, sees it isn't the one, and the program's item goes back to the
    /// Trash under another name: it never reaches the destination, not even for a moment.
    func testASwappedItemNeverReachesThePlace() throws {
        let (app, landed, number) = try trashedApp()
        let w: HelperWorld = world, theirs = world.elsewhere.appendingPathComponent("theirs.app")
        try w.app("theirs.app", in: w.elsewhere)
        var mover = w.mover
        let arrivedAtThePlace = Flag()
        mover.beforeRename = {
            try? FileManager.default.moveItem(at: landed, to: w.elsewhere.appendingPathComponent("real.app"))
            try? FileManager.default.moveItem(at: theirs, to: landed)
        }
        mover.afterRename = {
            if FileManager.default.fileExists(atPath: app.path) { arrivedAtThePlace.set() }
            _ = try? w.app(landed.lastPathComponent, in: w.trash)
        }
        XCTAssertEqual(mover.putBack(landed.path, to: app.path, fileNumber: number), .changed)
        XCTAssertFalse(world.exists(app), "nothing at the place")
        XCTAssertFalse(arrivedAtThePlace.value, "not even between the moves")
        let inTrash = try FileManager.default.contentsOfDirectory(atPath: world.trash.path)
        XCTAssertEqual(inTrash.count, 2, "the refill under the name, and the program's item under another: \(inTrash)")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: world.root.appendingPathComponent("Put back").path), [],
                       "nothing left where the helper holds items")
    }

    /// The holding folder must be the helper's alone: one others can open, or a link, stops Put back.
    func testAnOpenHoldingFolderIsRefused() throws {
        let (app, landed, number) = try trashedApp()
        var mover = world.mover
        try FileManager.default.createDirectory(atPath: mover.holding, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o755])
        XCTAssertEqual(mover.putBack(landed.path, to: app.path, fileNumber: number), .failed)
        let target = world.elsewhere.appendingPathComponent("held")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        mover.holding = world.root.appendingPathComponent("linked").path
        try FileManager.default.createSymbolicLink(atPath: mover.holding, withDestinationPath: target.path)
        XCTAssertEqual(mover.putBack(landed.path, to: app.path, fileNumber: number), .failed)
        XCTAssertTrue(world.exists(landed), "still in the Trash")
        XCTAssertFalse(world.exists(app))
    }

    func testNoFoldersAreMade() throws {
        let folder = world.home.appendingPathComponent("Downloads/Gone")
        let item = try world.app("Tool.app", in: folder)
        let id = try XCTUnwrap(world.id(item))
        let landed = try world.mover.toTrash(item.path, device: id.device, fileNumber: id.fileNumber, trashName: "Tool.app").get()
        try FileManager.default.removeItem(at: folder)
        XCTAssertEqual(world.mover.putBack(landed.path, to: item.path, fileNumber: id.fileNumber), .destinationFolderMissing)
        XCTAssertFalse(world.exists(folder), "the helper never makes folders")
        XCTAssertTrue(world.exists(landed))
    }

    func testAFolderOnTheWayBackThatIsALinkIsRefused() throws {
        let (_, landed, number) = try trashedApp()
        // A link to a folder the guard allows, so only the no-follow open stops it; and one to a folder it doesn't.
        for target in [world.home.appendingPathComponent("RealDownloads"), world.elsewhere.appendingPathComponent("Real")] {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let link = world.home.appendingPathComponent("Downloads")
            try? FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            XCTAssertEqual(world.mover.putBack(landed.path, to: link.appendingPathComponent("iMovie.app").path,
                                               fileNumber: number), .linkInPath, target.path)
            XCTAssertFalse(world.exists(target.appendingPathComponent("iMovie.app")))
            XCTAssertTrue(world.exists(landed))
        }
    }
}

/// Set from a test's hook, read after.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    func set() { lock.withLock { on = true } }
    var value: Bool { lock.withLock { on } }
}
