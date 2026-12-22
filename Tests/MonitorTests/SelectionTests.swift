import XCTest
@testable import Dustbunny
@testable import DustbunnyCore

/// Picks that hang together in the app model.
@MainActor
final class SelectionTests: XCTestCase {
    func testUnpickingAnAppElsewhereDropsItsFiles() {
        // Its own history folder, so the test never touches the real one.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dustbunny-sel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel(store: HistoryStore(directory: dir))
        let app = "/Applications/Slack.app"
        let files: Set<String> = ["/u/Library/Containers/com.tinyspeck.slackmacgap", "/u/Library/Caches/com.tinyspeck.slackmacgap"]
        model.uninstallFiles[app] = files
        model.selected = files.union([app, "/u/Library/Caches/other"])
        // Unpicked from Unused Apps, the Space Map or "never show": not through the Uninstaller.
        model.selected.remove(app)
        XCTAssertEqual(model.selected, ["/u/Library/Caches/other"])
        XCTAssertNil(model.uninstallFiles[app])
    }

    // Smart Scan and the areas with their own scan both pick only Safe finds whose app is closed and that aren't hidden.
    func testScansPickOnlySafeClosedAndShownFinds() {
        func f(_ name: String, _ safety: Safety, owner: String = "com.example.none") -> Finding {
            Finding(ruleID: "x", area: .junk, url: URL(fileURLWithPath: "/u/Library/Caches/\(name)"), title: name,
                    detail: "", bytes: 1, safety: safety, ownerHints: [owner])
        }
        let safe = f("safe", .safe), review = f("review", .review), open = f("open", .safe, owner: "com.example.open"),
            hidden = f("hidden", .safe)
        let picks = AppModel.prePicks([safe, review, open, hidden],
                                      blockedBy: { $0.ownerHints == ["com.example.open"] ? "Open" : nil },
                                      ignored: [hidden.id])
        XCTAssertEqual(picks, [safe.id])
        let tool = Finding(ruleID: "x", area: .downloads, url: URL(fileURLWithPath: "/u/Downloads/a"), title: "a", detail: "", bytes: 1, safety: .safe)
        XCTAssertEqual(AppModel.prePicks([tool], blockedBy: { _ in nil }, ignored: []), [], "a tool with its own scan picks nothing")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dustbunny-sel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel(store: HistoryStore(directory: dir))
        model.setExtra(.downloads, [tool])
        XCTAssertEqual(model.selected, [], "its screen opens with nothing picked")
    }

    func testCleanRefusesWhenEveryCopyIsPicked() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dustbunny-sel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel(store: HistoryStore(directory: dir))
        // Paths that don't exist: if the check let them through, nothing could move anyway.
        let folder = dir.appendingPathComponent("X")
        let a = folder.appendingPathComponent("a.jpg"), b = folder.appendingPathComponent("b.jpg")
        model.duplicates.groups = [CopyGroup(files: [a, b], bytes: [10, 10], keeper: a)]
        let picks = [a, b, folder].map { Finding(ruleID: "x", area: .duplicates, url: $0, title: $0.lastPathComponent, detail: "", bytes: 10, safety: .review) }
        model.setExtra(.duplicates, picks)
        // Both copies and the folder holding them: the copies fold into the folder, but every copy would still go.
        model.selected = Set(picks.map(\.id))
        model.showConfirm = true
        await model.clean()
        XCTAssertNil(model.lastSession)
        XCTAssertEqual(model.notice, "Every copy of a file is picked. Unpick one so it stays.")
    }

    /// The menu of a group picks every copy but one, in place of what was picked there, and the sizes follow.
    func testKeepMenuPicksAllButTheChosenCopy() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dustbunny-keep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel(store: HistoryStore(directory: dir))
        func info(_ day: Double, _ id: Int64) -> CopyInfo { CopyInfo(size: 10, created: Date(timeIntervalSince1970: day * 86_400), contentID: id) }
        let f = ["a", "b", "c"].map { URL(fileURLWithPath: "/Users/me/Documents/\($0).mov") }
        let other = [URL(fileURLWithPath: "/Users/me/x"), URL(fileURLWithPath: "/Users/me/yy")]
        let copies = model.duplicates
        copies.groups = [.duplicates(f, info: [info(2, 1), info(1, 1), info(3, 2)]), CopyGroup(files: other, bytes: [5, 5], keeper: other[0])]
        func picked() -> Set<String> { Set(model.selected.map { URL(fileURLWithPath: $0).lastPathComponent }) }
        func size(_ url: URL) -> Int64? { model.extra.first { $0.url == url }?.bytes }

        copies.keep(.suggested, of: copies.groups[0], model: model)
        XCTAssertEqual(picked(), ["a.mov", "c.mov"])
        XCTAssertEqual(size(f[0]), 0, "shares its data with the copy that stays")
        copies.keep(.newest, of: copies.groups[0], model: model)
        XCTAssertEqual(picked(), ["a.mov", "b.mov"])
        XCTAssertEqual(size(f[0]), 10)
        copies.keep(.oldest, of: copies.groups[1], model: model)
        XCTAssertEqual(picked(), ["a.mov", "b.mov"], "no dates: nothing changes")
        copies.keepOneOfEach(model: model)
        XCTAssertEqual(picked(), ["a.mov", "c.mov", "yy"])
        copies.keep(nil, of: copies.groups[0], model: model)
        XCTAssertEqual(picked(), ["yy"], "only this group's")
        copies.removeTrashed([f[1].path], model: model)
        XCTAssertEqual(size(f[0]), 10, "the copy it shared its data with is gone")
        model.similar.groups = copies.groups
        model.similar.keepOneOfEach(model: model)
        XCTAssertEqual(picked(), ["yy"], "look-alikes are never picked in one go")
    }
}
