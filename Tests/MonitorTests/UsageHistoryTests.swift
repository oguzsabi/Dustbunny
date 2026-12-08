import XCTest
@testable import Dustbunny

/// The day of usage history: background readings, merging, the saved file and what the windows show.
final class UsageHistoryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("db-usage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func app(_ key: String, cpu: Double = 0, memory: Double = 0, energy: Double = 0, net: Double = 0) -> AppUsage {
        AppUsage(key: key, name: key, cpu: cpu, cpuPeak: cpu, memory: memory, memoryPeak: memory, energy: energy,
                 netIn: net, netOut: 0)
    }

    private func period(_ minutesAgo: Double, seconds: Double = 60, cpu: Double = 0.5, apps: [AppUsage] = []) -> UsagePeriod {
        UsagePeriod(start: now.addingTimeInterval(-minutesAgo * 60), seconds: seconds, cpu: cpu, memory: 1000,
                    battery: 80, watts: -10, netIn: 600, netOut: 0, apps: apps)
    }

    // MARK: Reading ps

    func testProcessTimes() {
        let text = """
          100     1   2048   501   209:33.42
          200     1   1024     0     0:00.03
          300     1   1024   501  1-02:03:04
          400     1   1024   501     12:60.00
          500     1   1024   501     ab:cd
          600     1   1024   501     0:01.00 extra
          700     1   1024   501     0:01.00
          700     1   1024   501     0:09.00
        """
        let p = UsageMath.parseProcessTimes(text, name: { "proc\($0)" })
        XCTAssertEqual(p.map(\.pid), [100, 200])
        XCTAssertEqual(p[0].cpuSeconds, 209 * 60 + 33.42, accuracy: 0.001)
        XCTAssertEqual(p[0].rssBytes, 2048 * 1024)
        XCTAssertEqual(UsageMath.parseProcessTimes("  5 1 10 501 0:01.00", name: { _ in nil }), [], "gone processes")
    }

    // MARK: Merging

    func testMergeWeighsByTimeKeepsHighsAndAddsAmounts() throws {
        let a = period(10, seconds: 60, cpu: 0.2, apps: [app("A", cpu: 10, memory: 100, energy: 5, net: 50)])
        let b = period(9, seconds: 180, cpu: 0.6, apps: [app("A", cpu: 30, memory: 300, energy: 7, net: 10), app("B", cpu: 40)])
        let m = try XCTUnwrap(UsageMath.merge([a, b]))
        XCTAssertEqual(m.seconds, 240)
        XCTAssertEqual(m.cpu!, (0.2 * 60 + 0.6 * 180) / 240, accuracy: 1e-9)
        let A = try XCTUnwrap(m.apps.first { $0.key == "A" })
        XCTAssertEqual(A.cpu, (10 * 60 + 30 * 180) / 240, accuracy: 1e-9)
        XCTAssertEqual(A.cpuPeak, 30)
        XCTAssertEqual(A.memoryPeak, 300)
        XCTAssertEqual(A.energy, 12)
        XCTAssertEqual(A.netIn, 60)
        let B = try XCTUnwrap(m.apps.first { $0.key == "B" })
        XCTAssertEqual(B.cpu, 40 * 180 / 240, accuracy: 1e-9, "missing from a period counts as nothing then")
        XCTAssertEqual(m.netIn, 1200)
        XCTAssertEqual(m.start, a.start)
    }

    func testCompactingKeepsADayAndMergesOlderThanAnHour() {
        var all: [UsagePeriod] = []
        for m in stride(from: 1, through: 120, by: 1) { all.append(period(Double(m))) }
        all.append(period(25 * 60))   // older than a day
        all.append(period(-5))        // in the future
        let c = UsageMath.compacted(all, now: now)
        let recent = c.filter { $0.start >= now.addingTimeInterval(-3600) }
        XCTAssertEqual(recent.count, 60, "the last hour stays one minute at a time")
        let older = c.filter { $0.start < now.addingTimeInterval(-3600) }
        XCTAssertTrue(older.allSatisfy { $0.seconds >= 60 && $0.seconds <= 300 })
        XCTAssertLessThanOrEqual(older.count, 13)
        XCTAssertEqual(c.reduce(0) { $0 + $1.seconds }, 120 * 60, "nothing lost but what's too old or in the future")
        XCTAssertEqual(UsageMath.compacted(c, now: now), c, "compacting twice changes nothing")
    }

    func testOnlyTheBusiestAppsAreKept() {
        var apps = (0..<20).map { app("cpu\($0)", cpu: Double($0)) }
        apps.append(app("energy", energy: 1))
        apps.append(app("idle"))
        let kept = Set(UsageMath.trimmed(apps).map(\.key))
        XCTAssertEqual(kept.count, 7)
        XCTAssertTrue(kept.contains("cpu19") && kept.contains("energy") && !kept.contains("idle") && !kept.contains("cpu0"))
    }

    // MARK: The saved file

    func testSavedHistoryLoadsBack() throws {
        let store = UsageHistoryStore(directory: dir)
        let file = store.newFile(now: now)
        let periods = [period(3, apps: [app("A", cpu: 5)]), period(2)]
        store.save(periods, to: file)
        let loaded = try XCTUnwrap(store.load(now: now))
        XCTAssertEqual(loaded.file.lastPathComponent, file.lastPathComponent)
        XCTAssertEqual(loaded.periods.count, 2)
        XCTAssertEqual(loaded.periods[0].apps.first?.cpu, 5)
    }

    /// A damaged, edited or oversized file never breaks the windows or hangs: it counts as no history.
    func testADamagedFileIsIgnored() throws {
        let store = UsageHistoryStore(directory: dir)
        try Data("{not json".utf8).write(to: dir.appendingPathComponent("usage-1.json"))
        XCTAssertNil(store.load(now: now))
        try Data(count: UsageHistoryStore.maxBytes + 1).write(to: dir.appendingPathComponent("usage-2.json"))
        XCTAssertNil(store.load(now: now), "too big to read")
        var bad = period(1)
        bad.seconds = 1e300
        var huge = period(2)
        huge.apps = [app(String(repeating: "x", count: 5000))]
        store.save([bad, huge, period(-60 * 24 * 3), period(3)], to: dir.appendingPathComponent("usage-3.json"))
        XCTAssertEqual(store.load(now: now)?.periods.count, 1, "only believable periods")
    }

    func testALinkIsntRead() throws {
        let store = UsageHistoryStore(directory: dir)
        let elsewhere = dir.appendingPathComponent("elsewhere.json")
        store.save([period(1)], to: elsewhere)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("usage-9.json"), withDestinationURL: elsewhere)
        XCTAssertNil(store.load(now: now))
    }

    func testTheNewestFileIsRead() throws {
        let store = UsageHistoryStore(directory: dir)
        store.save([period(5)], to: dir.appendingPathComponent("usage-100.json"))
        store.save([period(5), period(4)], to: dir.appendingPathComponent("usage-200.json"))
        XCTAssertEqual(store.load(now: now)?.file.lastPathComponent, "usage-200.json")
    }

    /// After a scan's Clean up moves the file to the Trash, the recorder forgets what was in it and starts a new
    /// file, never one with the old name, so Put back can't collide with it and old data isn't written back.
    func testACleanedFileIsntWrittenBack() throws {
        let store = UsageHistoryStore(directory: dir)
        store.save([period(2)], to: dir.appendingPathComponent("usage-500.json"))
        final class Box: @unchecked Sendable { var last: [UsagePeriod]? }
        let box = Box()
        let recorder = UsageRecorder(store: store) { p in box.last = p }
        recorder.clear()                                    // loads usage-500, then saves it empty
        try FileManager.default.removeItem(at: dir.appendingPathComponent("usage-500.json"))
        recorder.stop()                                     // notices it's gone
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [], "nothing written back")
        recorder.stop()                                     // the next save starts a new file
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(files.count, 1)
        XCTAssertNotEqual(files.first, "usage-500.json")
        XCTAssertEqual(box.last, [])
    }

    func testANewFileNeverReusesTheCleanedName() {
        let store = UsageHistoryStore(directory: dir)
        let old = store.newFile(now: now)
        XCTAssertNotEqual(store.newFile(now: now, after: old).lastPathComponent, old.lastPathComponent)
    }

    // MARK: What the windows show

    func testRankingAndSeries() {
        let periods = [period(2, apps: [app("A", cpu: 10, memory: 100, energy: 60, net: 120), app("B", cpu: 30)]),
                       period(1, apps: [app("A", cpu: 30, memory: 300, energy: 60, net: 0)])]
        let cpu = UsageMath.ranking(periods, .cpu)
        XCTAssertEqual(cpu.map(\.key), ["A", "B"])
        XCTAssertEqual(cpu[0].value, 20, accuracy: 1e-9)
        XCTAssertEqual(cpu[0].peak, 30)
        XCTAssertEqual(cpu[1].value, 15, accuracy: 1e-9, "averaged over the whole range")
        XCTAssertEqual(UsageMath.ranking(periods, .energy).first?.value, 120)
        XCTAssertEqual(UsageMath.ranking(periods, .network).map(\.key), ["A"])
        XCTAssertEqual(UsageMath.series(periods, .energy, app: "A", cores: 8).map(\.value), [1, 1], "watts")
        XCTAssertEqual(UsageMath.series(periods, .cpu, cores: 8).map(\.value), [400, 400], "% of one core")
        XCTAssertEqual(UsageMath.series(periods, .energy, cores: 8).map(\.value), [10, 10], "drawn from the battery")
        XCTAssertEqual(UsageMath.series(periods, .network, cores: 8).map(\.value), [10, 10], "bytes a second")
    }

    func testAppKeys() {
        XCTAssertEqual(UsageRecorder.appKey(path: "/Applications/Google Chrome.app/Contents/Frameworks/H.app/Contents/MacOS/H",
                                            name: "Google Chrome Helper").key, "/Applications/Google Chrome.app")
        XCTAssertEqual(UsageRecorder.appKey(path: "/opt/homebrew/bin/node", name: "node").key, "p:node")
        XCTAssertEqual(UsageRecorder.appKey(path: "/System/Applications/Mail.app/Contents/MacOS/Mail", name: "Mail").key, "p:Mail")
    }

    // MARK: The history card

    func testTotalsOverTheRange() throws {
        var charging = period(1)
        charging.watts = 15                      // on the adapter: no draw counted
        var unknown = period(2)
        unknown.cpu = nil
        let ps = [period(3, cpu: 0.25), charging, unknown]
        // CPU: the average of the periods that have it, in % of one core over 8 cores.
        XCTAssertEqual(try XCTUnwrap(UsageMath.total(ps, .cpu, cores: 8)), (0.25 + 0.5) / 2 * 800, accuracy: 1e-9)
        XCTAssertEqual(UsageMath.total(ps, .memory, cores: 8), 1000)
        // Plugged in for part of the range: the Mac's energy isn't comparable with the apps', so none.
        XCTAssertNil(UsageMath.total(ps, .energy, cores: 8))
        XCTAssertEqual(UsageMath.total([period(1), period(2)], .energy, cores: 8), 1200)   // 10 W, two minutes
        XCTAssertEqual(UsageMath.total(ps, .network, cores: 8), 1800)
        var desktop = period(1)
        desktop.watts = nil
        XCTAssertNil(UsageMath.total([desktop], .energy, cores: 8))
        XCTAssertNil(UsageMath.total([], .network, cores: 8))
    }

    func testEverythingElseNeverMakesRowsAddUpPastTheTotal() {
        let listed = [UsageMath.AppTotal(key: "a", name: "a", value: 300, peak: 0),
                      UsageMath.AppTotal(key: "b", name: "b", value: 200, peak: 0)]
        XCTAssertEqual(UsageMath.other(total: 800, listed: listed), 300)
        // Shared memory counted in each app can add up past the total: nothing is left, never less.
        XCTAssertEqual(UsageMath.other(total: 400, listed: listed), 0)
        XCTAssertNil(UsageMath.other(total: nil, listed: listed))
    }

    func testHistoryValuesAreWritten() {
        XCTAssertEqual(UsageHistoryCard.value(3.14, .cpu), "3.1%")
        XCTAssertEqual(UsageHistoryCard.value(123.4, .cpu), "123%")
        XCTAssertEqual(UsageHistoryCard.value(7200, .energy).hasSuffix(" Wh"), true)
        XCTAssertTrue(UsageHistoryCard.value(7200, .energy).hasPrefix("2"))        // 2.0 Wh in any locale
        XCTAssertTrue(UsageHistoryCard.value(36, .energy).hasPrefix("0"))          // 0.01 Wh
        XCTAssertTrue(UsageHistoryCard.value(36_000, .energy).hasPrefix("10 "))
        XCTAssertTrue(UsageHistoryCard.value(3.6, .energy).hasPrefix("< 0"))      // 0.001 Wh isn't shown as nothing
    }

    func testPluggedInPeriodsHaveNoDrawPoint() {
        var charging = period(1)
        charging.watts = 15
        let points = UsageMath.series([period(2), charging], .energy, cores: 8)
        XCTAssertEqual(points.map(\.value), [10])
    }

    func testAGapSplitsTheLine() {
        let t = now
        let points = [0, 60, 120, 4000, 4060].map { HistoryPoint(date: t.addingTimeInterval($0), value: 1) }
        let parts = HistoryChart.segments(points, breakAfter: 750)
        XCTAssertEqual(points.map { parts[$0.date] }, [0, 0, 0, 1, 1])
        XCTAssertEqual(Set(HistoryChart.segments(points, breakAfter: nil).values), [0])
    }
}
