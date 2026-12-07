import XCTest
@testable import DustbunnyCore

final class SimulatorsTests: XCTestCase {
    func testOnlyUnavailableDevicesWithRealIDs() {
        let json = """
        {"devices": {
          "com.apple.CoreSimulator.SimRuntime.iOS-17-0": [
            {"udid": "A1B2C3D4-0000-4000-8000-000000000001", "name": "iPhone 15", "isAvailable": false,
             "availabilityError": "runtime profile not found"},
            {"udid": "A1B2C3D4-0000-4000-8000-000000000002", "name": "iPhone 15 Pro", "isAvailable": true},
            {"udid": "--all", "name": "Not a device", "isAvailable": false}
          ],
          "com.apple.CoreSimulator.SimRuntime.iOS-27-0": []
        }}
        """
        let found = Simulators.unavailable(fromJSON: Data(json.utf8))
        XCTAssertEqual(found, [.init(udid: "A1B2C3D4-0000-4000-8000-000000000001", name: "iPhone 15",
                                     reason: "runtime profile not found")])
    }

    func testBadOutputMeansNothingToRemove() {
        XCTAssertEqual(Simulators.unavailable(fromJSON: Data("not json".utf8)), [])
    }
}
