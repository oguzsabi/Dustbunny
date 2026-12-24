import XCTest
@testable import Dustbunny

/// Prints what the monitor windows would show on this Mac, to put next to macOS's own tools. Read only and opt-in:
/// `DUSTBUNNY_REAL_FIGURES=1 swift test --filter RealFiguresTests`.
final class RealFiguresTests: XCTestCase {
    func testPrintTheFigures() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DUSTBUNNY_REAL_FIGURES"] == "1", "opt-in")
        let engine = SamplingEngine()
        let all: MonitorSampler.Features = [.processes, .memoryOfAll, .networkByApp, .volumes]
        _ = await engine.sample(all, reads: .all, resetBaselines: true)
        try await Task.sleep(for: .seconds(5))
        let r = await engine.sample(all, reads: .all, resetBaselines: false)
        func show(_ name: String, _ value: Any?) { print("FIG", name, "=", value.map { "\($0)" } ?? "none") }
        show("cpu busy", r.cpu?.load.map { MonitorFormat.percent($0.total) })
        show("cpu user/system", r.cpu?.load.map { "\(MonitorFormat.percent($0.user)) \(MonitorFormat.percent($0.system))" })
        show("load average", r.cpu?.loadAverage)
        show("up for", r.cpu?.bootDate.map { MonitorMath.durationText(seconds: Date().timeIntervalSince($0)) })
        show("cpu temperature", r.temperatures?.cpu.map { MonitorFormat.temp($0) })
        show("chip temperature", r.temperatures?.chip)
        show("battery temperature", r.temperatures?.battery)
        show("memory", r.memory.map { "used \($0.used) app \($0.app) wired \($0.wired) compressed \($0.compressed) cached \($0.cached) swap \($0.swapUsed) pressure \($0.pressurePercent ?? -1)% \($0.pressure)" })
        show("battery", r.battery.map { "\($0)" })
        show("network bytes", r.network.map { "in \($0.totalIn) out \($0.totalOut)" })
        for v in r.volumes ?? [] { show("volume \(v.name)", "total \(v.total) free \(v.free)") }
        let ps = r.processes ?? []
        show("processes", "\(ps.count), without memory \(ps.filter { $0.memory == nil }.count)")
        for p in ps.sorted(by: { $0.memory ?? 0 > $1.memory ?? 0 }).prefix(12) { show("mem \(p.pid)", "\((p.memory ?? 0) >> 20)M \(p.name)") }
        for p in ps.sorted(by: { $0.cpu > $1.cpu }).prefix(8) { show("cpu \(p.pid)", "\(p.cpu) \(p.name)") }
        for p in ps.filter({ ($0.netDown ?? 0) + ($0.netUp ?? 0) > 0 }).prefix(5) { show("net \(p.pid)", "\(p.netDown ?? 0) \(p.netUp ?? 0) \(p.name)") }
    }

    /// Processor time of one usage history reading, the programs it starts included.
    func testPrintTheCostOfAReading() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DUSTBUNNY_REAL_FIGURES"] == "1", "opt-in")
        func used() -> Double {
            var own = rusage(), started = rusage()
            getrusage(RUSAGE_SELF, &own)
            getrusage(RUSAGE_CHILDREN, &started)
            return [own.ru_utime, own.ru_stime, started.ru_utime, started.ru_stime]
                .reduce(0) { $0 + Double($1.tv_sec) + Double($1.tv_usec) / 1e6 }
        }
        let network = NetworkUsageReader(), memory = OtherMemoryReader()
        for i in 0..<6 {
            let before = used()
            _ = UsageRecorder.read(network: network, otherMemory: memory)
            print("FIG reading", i, String(format: "%.0f ms", (used() - before) * 1000))
        }
    }
}
