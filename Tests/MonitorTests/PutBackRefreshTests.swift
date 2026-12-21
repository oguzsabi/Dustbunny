import XCTest
@testable import DustbunnyCore
@testable import Dustbunny

/// After a Put back, the lists that were filled before it look again, so what came back shows (hand check,
/// 2026-12-21: an app put back didn't show in the Uninstaller until Look again). Nothing here scans.
@MainActor
final class PutBackRefreshTests: XCTestCase {
    var dir: URL!
    var model: AppModel!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("PutBackRefreshTests-\(UUID())")
        model = AppModel(store: HistoryStore(directory: dir))
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    func testOnlyFilledListsLookAgain() {
        let smart = Set(Area.allCases.filter(\.inSmartScan))
        XCTAssertEqual(AppModel.filledAreas(scanned: [], smartScanDone: false), [])
        XCTAssertEqual(AppModel.filledAreas(scanned: [.largeFiles], smartScanDone: false), [.largeFiles])
        XCTAssertEqual(AppModel.filledAreas(scanned: [.largeFiles], smartScanDone: true), smart.union([.largeFiles]))
    }

    func testAPutBackMarksTheUninstallerAndScannedAreas() {
        model.setExtra(.largeFiles, [])
        model.uninstaller.loaded = true
        let before = model.putBackCount
        model.listsMayMissPutBack()
        XCTAssertFalse(model.uninstaller.loaded, "the Uninstaller lists apps again when it opens")
        XCTAssertFalse(model.lookedForLeftovers, "Leftovers looks again")
        XCTAssertEqual(model.staleAfterPutBack, [.largeFiles])
        XCTAssertEqual(model.putBackCount, before + 1, "a list on screen looks again at once")
    }
}
