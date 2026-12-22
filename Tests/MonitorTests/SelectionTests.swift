import XCTest
@testable import Dustbunny
import DustbunnyCore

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
}
