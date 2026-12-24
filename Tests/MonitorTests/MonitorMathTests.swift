import XCTest
@testable import Dustbunny

/// The pure parts of the menu bar monitor: parsing and arithmetic, no system calls.
final class MonitorMathTests: XCTestCase {
    func testMemoryBreakdown() {
        // 460 pages free, 10 of them read ahead, and 100 with files: 450 used, 50 more than app + wired + compressed.
        let m = MonitorMath.memoryBreakdown(total: 1000 * 16, pageSize: 16, freePages: 460, speculativePages: 10,
                                            internalPages: 300, purgeablePages: 50,
                                            externalPages: 100, wiredPages: 100, compressorPages: 50)
        XCTAssertEqual(m.app, 250 * 16)
        XCTAssertEqual(m.wired, 100 * 16)
        XCTAssertEqual(m.compressed, 50 * 16)
        XCTAssertEqual(m.cached, 150 * 16)
        XCTAssertEqual(m.used, 450 * 16)
        XCTAssertEqual(m.free, 550 * 16)
    }

    func testCPULoadHandlesWrappingCounters() throws {
        let prev = [CoreTicks(user: UInt32.max - 9, system: 0, idle: 0, nice: 0)]
        let cur = [CoreTicks(user: 10, system: 20, idle: 60, nice: 0)]   // user wrapped: +20
        let load = try XCTUnwrap(MonitorMath.cpuLoad(previous: prev, current: cur))
        XCTAssertEqual(load.user, 0.2, accuracy: 0.001)
        XCTAssertEqual(load.system, 0.2, accuracy: 0.001)
        XCTAssertEqual(load.idle, 0.6, accuracy: 0.001)
        XCTAssertEqual(load.perCore.first ?? 0, 0.4, accuracy: 0.001)
        XCTAssertNil(MonitorMath.cpuLoad(previous: [], current: cur))
        XCTAssertNil(MonitorMath.cpuLoad(previous: prev + prev, current: cur))
    }

    func testRate() {
        XCTAssertEqual(MonitorMath.rate(previous: 100, current: 300, seconds: 2), 100)
        XCTAssertNil(MonitorMath.rate(previous: 300, current: 100, seconds: 2))
        XCTAssertNil(MonitorMath.rate(previous: 1, current: 2, seconds: 0))
    }

    func testTemperatures() {
        let t = MonitorMath.summarizeTemperatures(["PMU tdie1": 50, "PMU tdie2": 54, "PMU tdie3": 400,
                                                   "gas gauge battery": 30, "other": 70])
        XCTAssertEqual(t.chip, 52)
        XCTAssertNil(t.cpu, "sensors around the chip aren't the processor's")
        XCTAssertEqual(t.battery, 30)
        XCTAssertNil(MonitorMath.summarizeTemperatures([:]).chip)
    }

    func testBatteryHelpers() {
        XCTAssertEqual(MonitorMath.batteryHealthPercent(fullCharge: 4800, design: 5000), 96)
        XCTAssertEqual(MonitorMath.batteryHealthPercent(fullCharge: 5200, design: 5000), 100)
        XCTAssertNil(MonitorMath.batteryHealthPercent(fullCharge: nil, design: 5000))
        XCTAssertNil(MonitorMath.validMinutes(-1))
        XCTAssertNil(MonitorMath.validMinutes(65535))
        XCTAssertEqual(MonitorMath.validMinutes(90), 90)
        XCTAssertEqual(MonitorMath.hoursMinutes(125), "2:05")
    }

    func testParseProcessList() {
        let text = """
          123   456   12.5   501
            1     0    0.0     0
        garbage line
           77     1    abc   501
          123   12.5   501
        """
        let names: [Int32: String] = [123: "Google Chrome Helper", 1: "launchd", 77: "bad"]
        let p = MonitorMath.parseProcessList(text, name: { names[$0] })
        XCTAssertEqual(p.count, 2)
        XCTAssertEqual(p[0].pid, 123)
        XCTAssertEqual(p[0].ppid, 456)
        XCTAssertEqual(p[0].name, "Google Chrome Helper")
        XCTAssertNil(p[0].memory, "ps doesn't give the figure Activity Monitor shows")
        XCTAssertEqual(p[0].cpu, 12.5)
        XCTAssertEqual(p[1].uid, 0)
    }

    // B-L10: a process name with a line break could fake a row in `ps` output. Names no longer come from
    // the text, a row with anything after the four numbers is dropped, and a process ID listed twice is
    // dropped altogether.
    func testProcessNamesCantFakeRows() {
        let text = """
          123   1   12.5   501
          123   1   99.0   501
          200   1    1.0   501 Safari
          300   1    2.0   501
        """
        let p = MonitorMath.parseProcessList(text, name: { "proc\($0)" })
        XCTAssertEqual(p.map(\.pid), [300])
        XCTAssertEqual(p.first?.name, "proc300")
        XCTAssertEqual(MonitorMath.parseProcessList("  5 1 1.0 501", name: { _ in nil }), [], "gone processes are left out")
    }

    func testFormatting() {
        XCTAssertEqual(MonitorMath.durationText(seconds: 3 * 86_400 + 4 * 3600 + 59), "3 d 4 h")
        XCTAssertEqual(MonitorMath.durationText(seconds: 5 * 3600 + 12 * 60), "5 h 12 min")
        XCTAssertEqual(MonitorMath.durationText(seconds: -5), "0 min")
        XCTAssertEqual(MonitorMath.signalQuality(rssi: -50), "Excellent")
        XCTAssertEqual(MonitorMath.signalQuality(rssi: -60), "Good")
        XCTAssertEqual(MonitorMath.signalQuality(rssi: -90), "Weak")
    }

    func testHistoryKeepsNewest() {
        var h: [HistoryPoint] = []
        for i in 0..<5 { h = MonitorMath.appending(h, HistoryPoint(date: Date(timeIntervalSince1970: Double(i)), value: Double(i)), limit: 3) }
        XCTAssertEqual(h.map(\.value), [2, 3, 4])
    }

    func testPressureLevels() {
        XCTAssertEqual(MemoryPressure(sysctlLevel: 1), .normal)
        XCTAssertEqual(MemoryPressure(sysctlLevel: 2), .warning)
        XCTAssertEqual(MemoryPressure(sysctlLevel: 4), .critical)
    }
}
