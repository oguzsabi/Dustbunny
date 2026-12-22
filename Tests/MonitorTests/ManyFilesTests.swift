import XCTest
@testable import Dustbunny
@testable import DustbunnyCore

/// A find that stands for thousands of files (test settings), in the app's own lists.
@MainActor
final class ManyFilesTests: XCTestCase {
    private func set(_ n: Int) -> Finding {
        Finding(ruleID: "test-settings", area: .leftovers, url: URL(fileURLWithPath: "/nowhere/Library/Preferences/T-*.plist"), title: "T",
                detail: "", bytes: 1, safety: .review, files: (0..<n).map { FoundFile(path: "/nowhere/Library/Preferences/T-\($0).plist", bytes: 1) })
    }

    /// Its own path is a pattern, not a file: the lists must not drop it as "gone".
    func testItStaysInTheListAndCountsItsFiles() {
        let one = Finding(ruleID: "x", area: .junk, url: URL(fileURLWithPath: "/nowhere/a"), title: "a", detail: "", bytes: 1, safety: .safe)
        XCTAssertEqual(AppModel.stillThere([set(3), one]).map(\.title), ["T"])
        XCTAssertEqual(Wording.items([set(3), one]), "4 items")
        XCTAssertEqual(Wording.items([one]), "1 item")
        XCTAssertEqual(Wording.confirmTitle(set(3)), "T: 3 files")
        XCTAssertEqual(set(3).example.path, "/nowhere/Library/Preferences/T-0.plist")
    }

    func testLongListsSayHowManyMore() {
        XCTAssertNil(Wording.more(Wording.longList))
        XCTAssertEqual(Wording.more(Wording.longList + 1), "and 1 more")
    }

    /// The Space Map lists a folder's bigger files only; one of them must still go when thousands move with it.
    func testTheSpaceMapForgetsAFileMovedWithThousands() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("many-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("p"), withIntermediateDirectories: true)
        for f in ["big", "stays"] { try Data(count: 30_000_000).write(to: dir.appendingPathComponent("p/\(f)")) }
        let map = SpaceMapModel()
        map.root = SpaceMapScanner.scan(dir)
        let p = try XCTUnwrap(map.root?.node(at: dir.appendingPathComponent("p")))
        XCTAssertEqual(Set(p.files.map(\.url.lastPathComponent)), ["big", "stays"])
        map.removeTrashed(Set((0..<1500).map { p.url.path + "/\($0)" } + [p.url.path + "/big"]))
        XCTAssertEqual(p.files.map(\.url.lastPathComponent), ["stays"])
    }
}
