import XCTest
import SwiftUI
@testable import Dustbunny

/// The monitor stays calm: no yellow anywhere, and red only for what needs action now.
final class MonitorColourTests: XCTestCase {
    private func battery(_ percent: Int, _ state: ChargeState) -> BatterySnapshot {
        BatterySnapshot(percent: percent, state: state, minutesRemaining: nil, condition: "Normal", cycleCount: nil,
                        healthPercent: nil, adapterWatts: nil, adapterName: nil, voltage: nil, powerWatts: nil)
    }

    func testABusyProcessorIsNeverRed() {
        for load in stride(from: 0.0, through: 1.0, by: 0.05) {
            XCTAssertNotEqual(MonitorTheme.loadColor(load), MonitorTheme.danger, "load \(load)")
            XCTAssertNotEqual(MonitorTheme.loadColor(load), Theme.butter, "load \(load)")
        }
    }

    func testMemoryPressureIsRedOnlyWhenCritical() {
        XCTAssertEqual(MonitorTheme.color(.normal), Theme.mint)
        XCTAssertEqual(MonitorTheme.color(.warning), Theme.peach)
        XCTAssertEqual(MonitorTheme.color(.critical), MonitorTheme.danger)
    }

    func testBatteryIsRedOnlyWhenAlmostEmptyOnBattery() {
        for state in [ChargeState.charging, .charged, .pluggedIn] {
            XCTAssertEqual(MonitorTheme.batteryColor(battery(5, state)), Theme.mint, "\(state)")
        }
        XCTAssertEqual(MonitorTheme.batteryColor(battery(80, .onBattery)), Theme.mint)
        XCTAssertEqual(MonitorTheme.batteryColor(battery(15, .onBattery)), Theme.peach)
        XCTAssertEqual(MonitorTheme.batteryColor(battery(10, .onBattery)), MonitorTheme.danger)
    }
}
