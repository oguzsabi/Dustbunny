import XCTest
@testable import DustbunnyCore

final class SpaceMapTests: XCTestCase {
    var root: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("spacemap-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Restore permissions so cleanup works.
        _ = try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("locked").path)
        try? fm.removeItem(at: root)
    }

    func write(_ rel: String, _ bytes: Int) throws {
        let u = root.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: u)
    }

    func testSizesRollUpAndBigFilesAreListed() throws {
        try write("a/big.bin", 3_000_000)
        try write("a/small.txt", 1000)
        try write("b/c/d.bin", 2_000_000)
        let tree = SpaceMapScanner.scan(root)
        let a = tree.folders.first { $0.name == "a" }!
        XCTAssertEqual(a.files.map(\.name), ["big.bin"])
        XCTAssertEqual(a.looseCount, 1)
        XCTAssertGreaterThanOrEqual(tree.bytes, 5_000_000)
        XCTAssertEqual(tree.children.first?.name, "a")
        XCTAssertEqual(tree.node(at: root.appendingPathComponent("b/c"))?.bytes, tree.folders.first { $0.name == "b" }?.bytes)
    }

    func testDeepFoldersAddUpIntoTheDeepestListedFolder() throws {
        try write("1/2/3/4/file.bin", 2_000_000)
        let tree = SpaceMapScanner.scan(root, maxDepth: 2)
        let two = tree.node(at: root.appendingPathComponent("1/2"))!
        XCTAssertTrue(two.notExpanded)
        XCTAssertTrue(two.folders.isEmpty)
        XCTAssertGreaterThanOrEqual(two.bytes, 2_000_000)
        XCTAssertEqual(tree.bytes, two.bytes)
    }

    func testUnreadableFolderMarksAncestorsIncomplete() throws {
        try write("locked/secret.bin", 10)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.appendingPathComponent("locked").path)
        let tree = SpaceMapScanner.scan(root)
        XCTAssertTrue(tree.incomplete)
        XCTAssertTrue(tree.folders.first { $0.name == "locked" }?.incomplete ?? false)
    }

    func testRemoveSubtractsFromAncestors() throws {
        try write("a/b/big.bin", 3_000_000)
        try write("a/keep.bin", 2_000_000)
        let tree = SpaceMapScanner.scan(root)
        let b = tree.node(at: root.appendingPathComponent("a/b"))!
        let before = tree.bytes
        b.parent!.remove(b)
        XCTAssertEqual(tree.bytes, before - b.bytes)
        XCTAssertNil(tree.node(at: root.appendingPathComponent("a/b")))
    }

    func testDoesNotFollowSymlinks() throws {
        try write("real/big.bin", 3_000_000)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("real"))
        let tree = SpaceMapScanner.scan(root)
        XCTAssertNil(tree.folders.first { $0.name == "link" })
        XCTAssertLessThan(tree.bytes, 6_000_000)
    }

    func testAvoidedFoldersAreListedButNotOpened() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("dustbunny-avoid-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let docs = base.appendingPathComponent("Documents/inner")
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        try Data(count: 3_000_000).write(to: docs.appendingPathComponent("big.bin"))
        try Data(count: 2_000_000).write(to: base.appendingPathComponent("other.bin"))
        let real = SpaceMapScanner.realURL(base).path
        let tree = SpaceMapScanner.scan(base, avoid: [real + "/Documents": .asksFirst])
        let d = try XCTUnwrap(tree.folders.first { $0.name == "Documents" })
        XCTAssertEqual(d.skipped, .asksFirst)
        XCTAssertTrue(d.notExpanded)
        XCTAssertEqual(d.bytes, 0)
        XCTAssertTrue(d.folders.isEmpty)
        // Looking inside on purpose fills it in.
        d.graft(SpaceMapScanner.scan(d.url))
        XCTAssertNil(d.skipped)
        XCTAssertGreaterThanOrEqual(d.bytes, 3_000_000)
    }

    func testAvoidListDependsOnAccess() {
        let home = URL(fileURLWithPath: "/Users/someone")
        let without = SpaceMapScanner.avoided(home: home, fullDiskAccess: false)
        let with = SpaceMapScanner.avoided(home: home, fullDiskAccess: true)
        XCTAssertEqual(without["/Users/someone/Documents"], .asksFirst)
        XCTAssertNil(with["/Users/someone/Documents"])
        XCTAssertEqual(with["/Users/someone/Library/Mobile Documents"], .cloud)
    }
}
