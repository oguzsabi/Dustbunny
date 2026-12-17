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

    func testTakenPlaceIsRefused() throws {
        let (app, landed, number) = try trashedApp()
        try world.app("iMovie.app")
        XCTAssertEqual(world.mover.putBack(landed.path, to: app.path, fileNumber: number), .destinationTaken)
        XCTAssertTrue(world.exists(landed))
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
