import XCTest
import AppKit
import SwiftUI
import Observation
@testable import Dustbunny

/// What the monitor does while no monitor window is on screen: it reads only the figures in the menu bar,
/// redraws nothing else, and lets go of closed windows' views.
@MainActor
final class MonitorIdleCostTests: XCTestCase {
    private func memory(usedPercent: UInt64) -> MemorySnapshot {
        MemorySnapshot(total: 100, used: usedPercent, app: 0, wired: 0, compressed: 0, cached: 0, free: 100 - usedPercent,
                       swapUsed: 0, swapTotal: 0, pressure: .normal, pressurePercent: nil)
    }

    private func cpu(_ total: Double) -> CPUSnapshot {
        CPUSnapshot(load: CPULoad(user: total, system: 0, idle: 1 - total, perCore: [total]), loadAverage: [0, 0, 0],
                    logicalCores: 1, performanceCores: nil, efficiencyCores: nil, bootDate: nil)
    }

    /// Calls `body` and says whether anything read in `read` was reported as changed.
    private func changes(_ read: () -> Void, after body: () -> Void) -> Bool {
        final class Flag: @unchecked Sendable { var fired = false }
        let flag = Flag()
        withObservationTracking(read, onChange: { flag.fired = true })
        body()
        return flag.fired
    }

    func testAPassForTheMenuBarAloneRedrawsNoWindow() {
        let s = MonitorSampler(testingShown: [.cpu, .memory])
        let readByWindows = {
            _ = s.memory; _ = s.cpu; _ = s.cpuHistory; _ = s.memoryHistory; _ = s.battery; _ = s.network
            _ = s.startup; _ = s.processes; _ = s.temperatures; _ = s.summary
        }
        let pass = SamplingEngine.Result(reads: [.cpu, .memory], memory: memory(usedPercent: 40), cpu: cpu(0.2))
        XCTAssertFalse(changes(readByWindows) { s.apply(pass, at: Date(), publish: false) },
                       "a closed or hidden window would lay itself out again on every menu bar tick")
        // The readings are still taken in, for the menu bar and for a window opened later.
        XCTAssertEqual(s.memory?.used, 40)
        XCTAssertEqual(s.cpuHistory.count, 1)
        XCTAssertEqual(s.menuBarFigures[.memory], "Mem 40%")

        XCTAssertTrue(changes(readByWindows) { s.apply(pass, at: Date(), publish: true) },
                      "an open window must still follow the readings")
    }

    func testTheMenuBarRedrawsOnlyWhenItsTextChanges() {
        let s = MonitorSampler(testingShown: [.memory])
        s.apply(SamplingEngine.Result(reads: [.memory], memory: memory(usedPercent: 40)), at: Date(), publish: false)
        let readByLabel = { _ = s.menuBarFigures }
        XCTAssertFalse(changes(readByLabel) {
            s.apply(SamplingEngine.Result(reads: [.memory], memory: memory(usedPercent: 40)), at: Date(), publish: false)
        })
        // A figure that isn't shown doesn't move the menu bar either.
        XCTAssertFalse(changes(readByLabel) {
            s.apply(SamplingEngine.Result(reads: [.cpu], cpu: cpu(0.5)), at: Date(), publish: true)
        })
        XCTAssertNil(s.menuBarFigures[.cpu])
        XCTAssertTrue(changes(readByLabel) {
            s.apply(SamplingEngine.Result(reads: [.memory], memory: memory(usedPercent: 41)), at: Date(), publish: false)
        })
        XCTAssertEqual(s.menuBarFigures[.memory], "Mem 41%")
    }

    func testAPassThatDidNotReadTheBatteryKeepsIt() {
        let s = MonitorSampler(testingShown: [.battery], hasBattery: true)
        let b = BatterySnapshot(percent: 80, state: .charging, minutesRemaining: nil, condition: "Normal", cycleCount: nil,
                                healthPercent: nil, adapterWatts: nil, adapterName: nil, voltage: nil, powerWatts: nil)
        s.apply(SamplingEngine.Result(reads: [.battery], battery: b), at: Date(), publish: false)
        s.apply(SamplingEngine.Result(reads: [.cpu], cpu: cpu(0.1)), at: Date(), publish: false)
        XCTAssertEqual(s.battery?.percent, 80)
        XCTAssertEqual(s.menuBarFigures[.battery], "⚡︎80%")
        // A battery read that finds none clears it.
        s.apply(SamplingEngine.Result(reads: [.battery], battery: nil), at: Date(), publish: false)
        XCTAssertNil(s.battery)
    }

    func testTheMenuBarReadsOnlyItsFiguresEachAtItsOwnPace() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let shown: [MenuBarMetric] = [.cpu, .memory, .freeSpace, .battery]
        // The first pass reads everything shown.
        XCTAssertEqual(Set(MenuBarMetric.due(shown, lastRead: [:], now: t0)), Set(shown))
        let read = Dictionary(uniqueKeysWithValues: shown.map { ($0, t0) })
        // 3 s later: the CPU rate and memory, not free space (every 60 s) or the battery (every 30 s).
        XCTAssertEqual(Set(MenuBarMetric.due(shown, lastRead: read, now: t0 + 3)), [.cpu, .memory])
        XCTAssertEqual(Set(MenuBarMetric.due(shown, lastRead: read, now: t0 + 30)), [.cpu, .memory, .battery])
        XCTAssertEqual(Set(MenuBarMetric.due(shown, lastRead: read, now: t0 + 60)), Set(shown))
        // A rate is a difference between passes, so it is read on every pass, however soon.
        XCTAssertEqual(MenuBarMetric.due([.network], lastRead: [.network: t0], now: t0 + 0.5), [.network])

        // CPU and memory in the menu bar: no disk, battery, network or sensor reads.
        XCTAssertEqual(MenuBarMetric.reads([.cpu, .memory]), [.cpu, .memory])
        XCTAssertEqual(MenuBarMetric.reads([.freeSpace]), [.startup])
        XCTAssertFalse(MenuBarMetric.reads(MenuBarMetric.allCases).contains(.temperatures))
    }

    // MARK: Closed windows

    private func hostWindow(id: String) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: ClosedWindowGate(id: id) { Text("content") })
        return w
    }

    private func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }

    func testAClosedMonitorWindowLetsGoOfItsContentAndGetsItBackWhenShown() {
        let id = "test-window-\(UUID().uuidString)"
        let gate = MonitorWindowGate.shared
        let w = hostWindow(id: id)
        w.makeKeyAndOrderFront(nil)
        spin()
        XCTAssertTrue(gate.isOpen(id))

        w.close()
        spin()
        XCTAssertFalse(gate.isOpen(id), "SwiftUI keeps a closed window's views, which would keep following every reading")
        // AppKit can update a closed window (it does right after closing); that isn't the window coming back.
        w.update()
        spin()
        XCTAssertFalse(gate.isOpen(id), "an update of a hidden window brought its content back")

        // Shown again from somewhere that doesn't go through OpenMonitorWindow (the Window menu).
        w.makeKeyAndOrderFront(nil)
        spin()
        XCTAssertTrue(gate.isOpen(id))
        w.close()
    }

    func testOpeningAWindowBuildsItsContentBeforeItShows() {
        let id = "test-window-\(UUID().uuidString)"
        let gate = MonitorWindowGate.shared
        gate.didClose(id)
        XCTAssertFalse(gate.isOpen(id))
        gate.opening(id)
        XCTAssertTrue(gate.isOpen(id))
    }

    // MARK: The process list

    func testTheProcessListAsksForRunningAppsOnlyWhenTheyChange() {
        typealias V = TopProcessList.VisibleApps
        let t0 = Date(timeIntervalSinceReferenceDate: 2_000_000)
        V.forget()
        _ = V.current(now: t0)
        _ = V.current(now: t0 + 2)
        _ = V.current(now: t0 + 20)
        XCTAssertEqual(V.builtAt, t0, "read once, not on every update")
        _ = V.current(now: t0 + 31)
        XCTAssertEqual(V.builtAt, t0 + 31, "read again after a while: an app can move between the Dock and the menu bar")
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        _ = V.current(now: t0 + 32)
        XCTAssertEqual(V.builtAt, t0 + 32, "an app quitting is seen at once")
        V.forget()
    }
}
