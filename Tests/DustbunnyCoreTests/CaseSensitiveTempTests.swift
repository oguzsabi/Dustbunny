import XCTest
@testable import DustbunnyCore

/// Phase 11: on a case-sensitive disk, `CLAUDE-<uid>` next to your `claude-<uid>` is another folder, perhaps someone
/// else's. The guard matches the temp folder's name in any letter case, so it must also check that a path goes
/// through the temp folder itself (device and file number). Needs a case-sensitive disk image, so opt-in, as
/// `VolumeTests`:
///
///     DUSTBUNNY_VOLUME_TESTS=1 swift test --filter CaseSensitiveTempTests
final class CaseSensitiveTempTests: XCTestCase {
    var h: FakeHome!
    var mount: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DUSTBUNNY_VOLUME_TESTS"] == "1",
                          "Set DUSTBUNNY_VOLUME_TESTS=1 to run the disk image tests")
        h = try FakeHome()
        mount = h.root.appendingPathComponent("cs")
        let image = h.root.appendingPathComponent("cs.dmg")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try hdiutil(["create", "-size", "40m", "-fs", "Case-sensitive APFS", "-volname", "DustbunnyCase", image.path])
        try hdiutil(["attach", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path])
    }

    override func tearDownWithError() throws {
        guard h != nil else { return }
        _ = try? hdiutil(["detach", mount.path, "-force"])
        h.remove()
    }

    func hdiutil(_ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw NSError(domain: "hdiutil", code: Int(p.terminationStatus)) }
    }

    func testATwinInOtherLettersIsNotTheTempFolder() throws {
        let mine = mount.appendingPathComponent("claude-\(getuid())")
        let twin = mount.appendingPathComponent("CLAUDE-\(getuid())")
        try fm.createDirectory(at: mine, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: twin, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o777])
        let resolved = try XCTUnwrap(mount.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames)
        XCTAssertTrue(resolved, "the image must be case-sensitive")
        let ours = try h.put("a/file", in: mine)
        let theirs = try h.put("a/file", in: twin)
        let g = PathGuard(home: h.home, applicationFolders: [h.apps], tempFolders: [mine])
        XCTAssertNoThrow(try g.check(ours))
        XCTAssertThrowsError(try g.check(theirs), theirs.path)
        XCTAssertThrowsError(try g.checkDestination(twin.appendingPathComponent("b")))
    }
}
