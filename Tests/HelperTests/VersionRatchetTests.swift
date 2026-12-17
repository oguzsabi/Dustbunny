import XCTest
@testable import DustbunnyHelperKit

/// The record of the newest helper that ran (Q9 A). The test's own user stands for root.
final class VersionRatchetTests: XCTestCase {
    private var base: URL!
    private var ratchet: VersionRatchet!
    private var file: URL { ratchet.folder.appendingPathComponent(VersionRatchet.fileName) }

    override func setUpWithError() throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("dustbunny-ratchet-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        base = URL(fileURLWithPath: Person.realPath(made.path)!)
        ratchet = VersionRatchet(folder: base.appendingPathComponent("Dustbunny"), owner: getuid())
    }

    override func tearDown() { try? FileManager.default.removeItem(at: base) }

    private func recorded() -> String? { try? String(contentsOf: file, encoding: .utf8) }

    func testFirstRunRecordsItsVersion() {
        XCTAssertNil(ratchet.admit(version: 3))
        XCTAssertEqual(recorded(), "3\n")
        XCTAssertNil(ratchet.admit(version: 3), "the same version again")
    }

    func testNewerRaisesOlderIsRefused() {
        XCTAssertNil(ratchet.admit(version: 3))
        XCTAssertNil(ratchet.admit(version: 5))
        XCTAssertEqual(recorded(), "5\n")
        XCTAssertEqual(ratchet.admit(version: 4), .newerHelperSeen)
        XCTAssertEqual(recorded(), "5\n", "an older helper never lowers it")
    }

    func testUntrustworthyRecordsFailClosed() throws {
        XCTAssertNil(ratchet.admit(version: 2))
        let fm = FileManager.default
        // Not a number.
        try Data("two".utf8).write(to: file)
        XCTAssertEqual(ratchet.admit(version: 9), .versionFileUnsafe)
        // Writable by others.
        try Data("2".utf8).write(to: file)
        try fm.setAttributes([.posixPermissions: 0o666], ofItemAtPath: file.path)
        XCTAssertEqual(ratchet.admit(version: 9), .versionFileUnsafe)
        // A link.
        try fm.removeItem(at: file)
        let target = base.appendingPathComponent("elsewhere")
        try Data("1".utf8).write(to: target)
        try fm.createSymbolicLink(at: file, withDestinationURL: target)
        XCTAssertEqual(ratchet.admit(version: 9), .versionFileUnsafe)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "1", "a link's target is never written")
        try fm.removeItem(at: file)
        // A folder others can write to.
        try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: ratchet.folder.path)
        XCTAssertEqual(ratchet.admit(version: 9), .versionFileUnsafe)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ratchet.folder.path)
        XCTAssertNil(ratchet.admit(version: 9))
    }

    func testRecordsThatArentRootsAreRefused() {
        let roots = VersionRatchet(folder: ratchet.folder, owner: 0)
        XCTAssertEqual(roots.admit(version: 1), .versionFileUnsafe, "a folder made by someone else")
    }

    func testAFolderThatIsALinkIsRefused() throws {
        let real = base.appendingPathComponent("real")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: ratchet.folder, withDestinationURL: real)
        XCTAssertEqual(ratchet.admit(version: 1), .versionFileUnsafe)
        XCTAssertFalse(FileManager.default.fileExists(atPath: real.appendingPathComponent(VersionRatchet.fileName).path))
    }

    func testNonsenseVersionsAreRefused() {
        XCTAssertEqual(ratchet.admit(version: 0), .versionFileUnsafe)
        XCTAssertEqual(ratchet.admit(version: -1), .versionFileUnsafe)
    }
}

final class HelperVersionTests: XCTestCase {
    /// The version compiled into the helper is the app's. A release that bumps `VERSION` must bump it too.
    func testCurrentVersionMatchesTheVERSIONFile() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../VERSION").standardizedFileURL
        let version = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(VersionRatchet.currentVersion, version,
                       "Set VersionRatchet.currentVersion to \(version) (docs/RELEASING.md)")
        XCTAssertNotNil(VersionRatchet.number(VersionRatchet.currentVersion))
    }

    func testVersionsCompareAsNumbers() {
        XCTAssertEqual(VersionRatchet.number("2.3.0"), 2_003_000)
        XCTAssertGreaterThan(VersionRatchet.number("2.10.0")!, VersionRatchet.number("2.9.9")!)
        XCTAssertGreaterThan(VersionRatchet.number("3.0.0")!, VersionRatchet.number("2.999.999")!)
        for bad in ["", "2.3", "2.3.0.1", "2..0", "2.3.x", "-2.3.0", "2.3.1000", " 2.3.0", "２.3.0", "+2.3.0"] {
            XCTAssertNil(VersionRatchet.number(bad), bad)
        }
    }
}
