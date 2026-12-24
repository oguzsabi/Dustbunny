import XCTest
@testable import Dustbunny
import DustbunnyCore

/// The figures that have to match what macOS itself says (docs/PHASE-39-ACCURATE-FIGURES.md).
final class AccurateFiguresTests: XCTestCase {
    // MARK: Temperature

    func testTheProcessorsTemperatureIsTheControllersNotTheChipsAverage() {
        // Measured on an M4 Pro under full load: 50° around the chip, 108° in the hottest core.
        let t = MonitorMath.summarizeTemperatures(["PMU tdie1": 59.2, "PMU tdie2": 49.8], cpu: 108.3)
        XCTAssertEqual(t.cpu, .degrees(108.3))
        XCTAssertEqual(MonitorFormat.temp(t.cpu!), "108°C")
        XCTAssertEqual(t.chip!, 54.5, accuracy: 0.01)
    }

    func testAStandInForSleepingCoresIsNotShownAsATemperature() {
        XCTAssertEqual(MonitorMath.cpuHeat(40), .under40)
        XCTAssertEqual(MonitorFormat.temp(.under40), "Under 40°C")
        XCTAssertEqual(MonitorMath.cpuHeat(40.01), .degrees(40.01))
        XCTAssertEqual(MonitorMath.cpuHeat(39.9), .degrees(39.9))
        for bad in [Double.nan, .infinity, -9202, 0, 1.5, 5, 130, 400] { XCTAssertNil(MonitorMath.cpuHeat(bad), "\(bad)") }
    }

    func testRunningHotIsMacOSsWordNotDegrees() {
        func summary(_ heat: ProcessInfo.ThermalState) -> HealthSummary {
            let t = MonitorMath.summarizeTemperatures([:], cpu: 108, heat: heat)
            return HealthSummary.evaluate(memory: nil, cpu: nil, startup: nil, battery: nil, isHot: t.isHot)
        }
        XCTAssertEqual(summary(.nominal).level, .good, "108° under full load is what the processor is built for")
        XCTAssertEqual(summary(.fair).level, .good)
        XCTAssertEqual(summary(.serious).subtitle, "It's running hot.")
        XCTAssertEqual(summary(.critical).level, .attention)
    }

    // MARK: Battery

    private func battery(_ health: String) -> BatteryHealth? {
        MonitorMath.parseBatteryHealth(Data("""
        {"SPPowerDataType":[{"sppower_battery_charge_info":{"sppower_battery_state_of_charge":85},
        "sppower_battery_health_info":{\(health)}},{"sppower_battery_charger_connected":"TRUE"}]}
        """.utf8))
    }

    func testBatteryHealthIsMacOSsOwn() {
        // Each language writes a percentage its own way; this Mac writes "%98".
        for text in ["98%", "%98", "98 %", "98\u{00A0}%", "٩٨٪"] {
            XCTAssertEqual(battery("\"sppower_battery_health\":\"Good\",\"sppower_battery_health_maximum_capacity\":\"\(text)\""),
                           BatteryHealth(maximumCapacity: 98, condition: "Normal"), text)
        }
        for text in ["", "0%", "101%", "98.5%", "9999999999999999999999%"] {
            XCTAssertNil(battery("\"sppower_battery_health_maximum_capacity\":\"\(text)\"")?.maximumCapacity, text)
        }
        XCTAssertNil(MonitorMath.parseBatteryHealth(Data("{}".utf8)), "a Mac without a battery")
        XCTAssertNil(MonitorMath.parseBatteryHealth(Data("not json".utf8)))
    }

    func testAWornBatteryNeverSaysNormal() {
        for state in ["Fair", "Poor", "Check Battery", "Permanent Battery Failure"] {
            XCTAssertEqual(MonitorMath.batteryCondition(state), "Service recommended", state)
        }
        XCTAssertNil(MonitorMath.batteryCondition(nil), "macOS not saying isn't the same as Normal")
        XCTAssertNil(MonitorMath.batteryCondition("Something new"))
    }

    /// The Battery window opened with the other figure (96%) for a moment, until macOS's own (98%) was read.
    func testTheLastAnswerIsKeptBetweenReadings() throws {
        let full = try XCTUnwrapOrSkip(BatteryReader.read(withHealth: true))
        let quick = try XCTUnwrap(BatteryReader.read())
        XCTAssertTrue(full.healthAsked && quick.healthAsked)
        XCTAssertEqual(quick.maximumCapacity, full.maximumCapacity)
        XCTAssertEqual(quick.condition, full.condition)
    }

    private func XCTUnwrapOrSkip<T>(_ value: T?) throws -> T {
        guard let value else { throw XCTSkip("a Mac without a battery") }
        return value
    }

    // MARK: Memory by process

    func testTopMemory() {
        let text = """
        Processes: 942 total, 3 running
        PhysMem: 23G used (4291M wired), 88M unused.

        PID    MEM
        410    988M
        339    4624K+
        338    2G-
        1      512B
        0      27M
        77     1.5G
        78     N/A
        79     99999999999M
        80     10M  extra
        81     10M
        81     20M
        """
        XCTAssertEqual(MonitorMath.parseTopMemory(text), [410: 988 << 20, 339: 4624 << 10, 338: 2 << 30, 1: 512, 0: 27 << 20])
        XCTAssertEqual(MonitorMath.parseTopMemory("top: unknown option"), [:])
    }

    func testMemoryOfAnotherProgramUnderTheSameIDIsNotUsed() {
        func p(_ pid: Int32, _ name: String, memory: UInt64? = nil) -> ProcessSample {
            ProcessSample(pid: pid, cpu: 0, memory: memory, uid: 0, name: name)
        }
        let others: [Int32: OtherMemoryReader.Entry] = [1: .init(name: "a", bytes: 10), 2: .init(name: "old", bytes: 20),
                                                        3: .init(name: "c", bytes: 30)]
        let out = ProcessReader.addMemory([p(1, "a"), p(2, "new"), p(3, "c", memory: 5), p(4, "d")], from: others)
        XCTAssertEqual(out.map(\.memory), [10, nil, 5, nil])
    }

    /// The Memory window took a reading made for another window, and listed the biggest without WindowServer.
    func testAReadingWithoutMacOSsMemoryListsNone() async {
        let engine = SamplingEngine()
        let cpuOnly = await engine.sample(.processes, reads: [], resetBaselines: true).processes ?? []
        XCTAssertGreaterThan(cpuOnly.count, 20)
        XCTAssertTrue(cpuOnly.allSatisfy { $0.memory == nil })
        let whole = await engine.sample([.processes, .memoryOfAll], reads: [], resetBaselines: false).processes ?? []
        XCTAssertNotNil(whole.first { $0.pid == getpid() }?.memory)
        XCTAssertNotNil(whole.first { $0.pid == 1 }?.memory)
    }

    /// They were missing from every list: macOS doesn't tell their short names (read only).
    func testMacOSsOwnProcessesAreListed() throws {
        XCTAssertEqual(ProcessReader.processName(1), "launchd")
        XCTAssertNil(ProcessReader.processName(Int32.max), "no such process")
        let all = ProcessReader.read()
        XCTAssertEqual(all.first { $0.pid == 1 }?.name, "launchd")
        XCTAssertGreaterThan(all.filter { $0.uid == 0 }.count, 20)
        let own = try XCTUnwrap(all.first { $0.pid == getpid() })
        XCTAssertEqual(ProcessReader.path(own.pid).map { ($0 as NSString).lastPathComponent }, own.name, "both ways give one name")
    }

    /// Both sources give the same figure for a process that sits still, so one list can hold both (read only).
    func testTopAndTheKernelAgree() throws {
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["30"]
        try sleeper.run()
        defer { sleeper.terminate() }
        usleep(300_000)
        let all = OtherMemoryReader().read(maxAge: 0)
        let ours = try XCTUnwrap(ProcessReader.usage(sleeper.processIdentifier)).footprint
        let tops = try XCTUnwrap(all[sleeper.processIdentifier])
        XCTAssertEqual(tops.name, "sleep")
        XCTAssertEqual(Double(tops.bytes), Double(ours), accuracy: 32 * 1024)
        let launchd = try XCTUnwrap(all[1], "macOS's own processes are there too")
        XCTAssertGreaterThan(launchd.bytes, 1 << 20)
    }

    func testOtherAccountsMemoryIsKeptForAWhile() {
        let reader = OtherMemoryReader()
        let first = reader.read(maxAge: 0)
        let start = Date()
        XCTAssertEqual(reader.read(maxAge: 60), first)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.05, "top takes 0.4 s, so it wasn't run again")
    }

    /// One failed `top` mustn't turn macOS's own services into nothing for ten minutes.
    func testAFailedReadingKeepsTheLastOneForAWhile() {
        var answer: Data? = Data("PID MEM\n1 29M\n".utf8)
        var asked = 0
        let reader = OtherMemoryReader { asked += 1; return answer }
        let launchd = [Int32(1): OtherMemoryReader.Entry(name: "launchd", bytes: 29 << 20)]
        XCTAssertEqual(reader.read(maxAge: 600, now: 0), launchd)
        answer = nil
        XCTAssertEqual(reader.read(maxAge: 600, now: 600), launchd)
        XCTAssertEqual(reader.read(maxAge: 600, now: 659), launchd)
        XCTAssertEqual(asked, 2, "not asked again within the minute")
        XCTAssertEqual(reader.read(maxAge: 600, now: 1200), [:], "too old to be right")
        answer = Data("PID MEM\n1 30M\n".utf8)
        XCTAssertEqual(reader.read(maxAge: 600, now: 1261)[1]?.bytes, 30 << 20)
        XCTAssertEqual(asked, 4)
    }

    /// The names of this account's processes were cut at 31 characters, the others' weren't (read only).
    func testLongNamesAreWhole() {
        for p in ProcessReader.read() where p.name.utf8.count >= 31 {
            guard let path = p.path ?? ProcessReader.path(p.pid) else { continue }
            XCTAssertEqual(p.name, (path as NSString).lastPathComponent)
        }
    }

    /// What's kept from before a sleep is as old as it is: this clock runs on while the Mac sleeps, as since startup.
    func testTheClockRunsWhileTheMacSleeps() throws {
        let boot = try XCTUnwrap(CPUReader.bootDate())
        XCTAssertEqual(WallClock.now, Date().timeIntervalSince(boot), accuracy: 120)
    }

    /// macOS's own processes are listed now; none of them can be quit from there.
    func testNoOtherAccountsProcessGetsAQuitButton() {
        for origin in [ProcessOrigin.app, .background, .macOS, .otherAccount(root: true), .startedBy(app: "Terminal", pid: 9)] {
            let p = ProcessSample(pid: 410, cpu: 0, memory: 1, uid: 0, name: "tool", path: "/opt/tool", startTime: 5)
            XCTAssertNil(QuitAction.of(p, origin: origin, me: 501, selfPID: 1, ownBundle: "/Applications/Dustbunny.app") { _ in 7 })
        }
    }

    func testAToolThatIgnoresTheRequestIsStoppedToo() {
        let start = Date()
        XCTAssertNil(SystemText.run("/bin/sh", ["-c", "trap '' TERM; echo x; while :; do /bin/sleep 0.2; done"], limit: 0.3))
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)
    }

    func testAToolThatHangsIsStopped() {
        let start = Date()
        XCTAssertNil(SystemText.run("/bin/sleep", ["20"], limit: 0.3))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertNil(SystemText.run("/usr/bin/false", []))
        XCTAssertNil(SystemText.run("/no/such/tool", []))
    }

    // MARK: The Mac's memory

    /// Activity Monitor's own window on a 24 GB Mac, next to the kernel's page counts of the same moment (macOS 27.2).
    func testUsedMemoryIsActivityMonitors() {
        func gb(_ v: Double) -> UInt64 { UInt64(v * 65536) }   // GB to 16 KB pages
        // Shown: used 16.65, app 8.21, wired 3.54, compressed 4.11, cached files 6.77.
        let m = MonitorMath.memoryBreakdown(total: 24 << 30, pageSize: 16384, freePages: gb(0.87), speculativePages: gb(0.13),
                                            internalPages: gb(8.37), purgeablePages: gb(0.18), externalPages: gb(6.61),
                                            wiredPages: gb(3.54), compressorPages: gb(4.11))
        let shown = Double(1 << 30)
        XCTAssertEqual(Double(m.used) / shown, 16.65, accuracy: 0.03)
        XCTAssertEqual(Double(m.app) / shown, 8.21, accuracy: 0.03)
        XCTAssertEqual(Double(m.cached) / shown, 6.77, accuracy: 0.03)
    }

    /// Memory is counted as macOS counts it: 24 GB is 24 GB, not 25.77.
    func testMemoryAmountsAreInMacOSsUnits() {
        XCTAssertTrue(MonitorFormat.memory(UInt64(24) << 30).hasPrefix("24"), "each language has its own GB")
        let drawn = UsageHistoryCard.onAxis([HistoryPoint(date: Date(), value: Double(16 << 30))], .memory)
        XCTAssertEqual(drawn.map { UsageHistoryCard.axisLabel($0.value, .memory) }, ["16 GB"], "the chart's axis too")
        XCTAssertTrue(MonitorFormat.memory(UInt64(500) << 20).hasPrefix("500"))
        XCTAssertEqual(UsageHistoryCard.value(Double(24 << 30), .memory), MonitorFormat.memory(24 << 30))
        XCTAssertEqual(UsageHistoryCard.value(1e9, .network), MonitorFormat.bytes(1_000_000_000), "traffic in 1,000s")
    }

    // MARK: Network

    /// The bytes since startup are `netstat`'s, also past 4 GB, where the easier calls start again from 0 (read only).
    func testNetworkTotalsAreNetstats() throws {
        let before = NetworkReader.counters()
        let text = String(decoding: try XCTUnwrap(SystemText.run("/usr/sbin/netstat", ["-ibn"])), as: UTF8.self)
        let after = NetworkReader.counters()
        var down: UInt64 = 0, up: UInt64 = 0
        for line in text.split(separator: "\n") {
            let f = line.split(separator: " ")
            // Name, MTU, <Link#n>, address (some have none), packets, errors, bytes in, packets, errors, bytes out, collisions.
            guard f.count >= 10, NetworkReader.isCounted(String(f[0])), f[2].hasPrefix("<Link") else { continue }
            down += try XCTUnwrap(UInt64(f[f.count - 5]))
            up += try XCTUnwrap(UInt64(f[f.count - 2]))
        }
        XCTAssertTrue((before.inBytes...after.inBytes).contains(down), "\(before.inBytes) \(down) \(after.inBytes)")
        XCTAssertTrue((before.outBytes...after.outBytes).contains(up), "\(before.outBytes) \(up) \(after.outBytes)")
    }

    // MARK: Disks

    /// macOS gives 0 "for important use" on an exFAT drive with everything free; it isn't full.
    func testADriveMacOSKeepsNoFigureForIsNotFull() {
        let v = StorageReader.free(total: 41_811_968, important: 0, plain: 41_791_488)
        XCTAssertEqual(v, 41_791_488)
        XCTAssertEqual(StorageReader.free(total: 100, important: 60, plain: 50), 60)
        XCTAssertEqual(StorageReader.free(total: 100, important: nil, plain: 0), 0, "a full one stays full")
        XCTAssertEqual(StorageReader.free(total: 100, important: 300, plain: 50), 100)
    }
}
