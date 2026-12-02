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
}
