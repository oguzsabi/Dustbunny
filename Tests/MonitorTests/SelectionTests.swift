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
