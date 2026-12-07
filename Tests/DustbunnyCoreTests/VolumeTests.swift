import XCTest
@testable import DustbunnyCore

/// Phase 24: volumes mounted inside the home folder, and volumes Dustbunny can't move things on.
/// Uses a small disk image made with hdiutil and mounted inside the fake home. Moving uses the real trash API, so
/// items land in the image's own Trash (`.Trashes`), never in yours. Opt-in, because mounting takes a few seconds:
///
///     DUSTBUNNY_VOLUME_TESTS=1 swift test --filter VolumeTests
final class VolumeTests: XCTestCase {
    var h: FakeHome!
    var mount: URL!
    var image: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DUSTBUNNY_VOLUME_TESTS"] == "1",
                          "Set DUSTBUNNY_VOLUME_TESTS=1 to run the disk image tests")
        h = try FakeHome()
        mount = h.home.appendingPathComponent("External")
        image = h.root.appendingPathComponent("vol.dmg")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try hdiutil(["create", "-size", "40m", "-fs", "APFS", "-volname", "DustbunnyTest", image.path])
        try attach()
    }

    override func tearDownWithError() throws {
        guard h != nil else { return }
        _ = try? hdiutil(["detach", mount.path, "-force"])
        h.remove()
    }

    @discardableResult
    func hdiutil(_ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard p.terminationStatus == 0 else { throw NSError(domain: "hdiutil", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: text]) }
        return text
    }

    func attach(readOnly: Bool = false) throws {
        try hdiutil(["attach", "-nobrowse", "-noautoopen"] + (readOnly ? ["-readonly"] : []) + ["-mountpoint", mount.path, image.path])
    }

    func finding(_ url: URL) -> Finding {
        Finding(ruleID: "x", area: .spaceMap, url: url, title: url.lastPathComponent, detail: "", bytes: 1, safety: .review)
    }

    /// Cleans `url` with the real trash API and checks it landed on the volume itself.
    func clean(_ url: URL) async throws -> CleanupSession {
        let session = await Cleaner(pathGuard: h.pathGuard).clean([finding(url)])
        for r in session.records {
            let landed = try XCTUnwrap(r.trashedPath)
            XCTAssertTrue(PathGuard.isInside(PathGuard.resolve(URL(fileURLWithPath: landed)).path, PathGuard.resolve(mount).path),
                          "landed outside the test volume: \(landed)")
        }
        return session
    }

    func testAVolumeInsideHomeCleansAndPutsBack() async throws {
        let folder = try h.put("Caches/tool/blob", in: mount).deletingLastPathComponent()
        let session = try await clean(folder)
        XCTAssertEqual(session.records.count, 1, "\(session.failures)")
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        let result = Cleaner.restore(session, trashFolders: Cleaner.trashFolders(for: session, home: h.home), pathGuard: h.pathGuard)
        XCTAssertEqual(result.restored, 1, "\(result.failures)")
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("blob").path))
    }

    // The folder it came from was deleted too. Put back should still find the volume's Trash.
    func testPutBackWhenItsFolderOnAVolumeIsGone() async throws {
        let folder = try h.put("Caches/tool/blob", in: mount).deletingLastPathComponent()
        let session = try await clean(folder)
        XCTAssertEqual(session.records.count, 1, "\(session.failures)")
        try fm.removeItem(at: mount.appendingPathComponent("Caches"))
        let result = Cleaner.restore(session, trashFolders: Cleaner.trashFolders(for: session, home: h.home), pathGuard: h.pathGuard)
        // Known gap, found by this test: the volume's Trash is looked up from the original folder, which is gone.
        // Waiting for the maintainer's decision (docs/PHASE-23-TESTS.md); remove this line once it's fixed.
        XCTExpectFailure("Put back can't find another volume's Trash once the original folder is gone")
        XCTAssertEqual(result.restored, 1, "\(result.failures)")
    }

    // Nothing can move on a read-only volume: said so, and everything stays.
    func testAReadOnlyVolumeIsReportedNotMoved() async throws {
        let folder = try h.put("Caches/tool/blob", in: mount).deletingLastPathComponent()
        try hdiutil(["detach", mount.path])
        try attach(readOnly: true)
        let session = try await clean(folder)
        XCTAssertTrue(session.records.isEmpty)
        XCTAssertEqual(session.failures.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("blob").path))
    }
}
