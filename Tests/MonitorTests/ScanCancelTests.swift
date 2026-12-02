import XCTest
@testable import Dustbunny

/// Stop must reach the scan running off the main actor, or it keeps walking the disk.
final class ScanCancelTests: XCTestCase {
    func testCancellingTheCallerStopsTheWork() async {
        let t = Task {
            await SpaceMapModel.cancellable { () -> Bool in
                let end = Date().addingTimeInterval(5)
                while Date() < end {
                    if Task.isCancelled { return true }
                    usleep(1_000)
                }
                return false
            }
        }
        try? await Task.sleep(for: .milliseconds(50))
        t.cancel()
        let stopped = await t.value
        XCTAssertTrue(stopped)
    }
}
