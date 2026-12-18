import XCTest
import DustbunnyHelperKit
@testable import Dustbunny

/// Phase 35 step 5: Maintenance's admin tasks through the root helper, with the helper faked.
final class MaintenanceHelperTests: XCTestCase {
    typealias T = MaintenanceView.Task_

    /// Every call to `runAdmin` here passes this, so no test (or mutation of the code) can reach macOS's real
    /// password dialog and run a task on this Mac.
    static let noPasswordDialog: @Sendable (SystemTool.AdminCommand) async -> SystemTool.Result = { c in
        SystemTool.Result(ok: false, output: "password dialog: \(c)")
    }

    /// Q2 A: removing snapshots can't be undone, so it never goes through the helper.
    func testOnlyTasksThatCanBeRedoneGoThroughTheHelper() {
        XCTAssertEqual(T.flushDNS.helperTask, .flushDNS)
        XCTAssertEqual(T.spotlight.helperTask, .reindexSpotlight)
        XCTAssertEqual(T.memory.helperTask, .purge)
        for t in [T.snapshots, .launchServices, .simulators] { XCTAssertNil(t.helperTask, t.rawValue) }
        XCTAssertEqual(T.snapshots.adminCommand, .deleteLocalSnapshots, "it keeps macOS's password dialog")
    }

    /// The helper and the password dialog run the same commands for the same task, so one can't drift from the other.
    func testTheHelperRunsWhatThePasswordDialogRuns() {
        for t in T.allCases {
            guard let task = t.helperTask, let command = t.adminCommand else { continue }
            let joined = task.runs.map { ([$0.program] + $0.arguments).joined(separator: " ") }.joined(separator: "; ")
            XCTAssertEqual(joined, command.rawValue, t.rawValue)
        }
    }

    /// The "asks for your password" pill shows only while that's true.
    func testThePasswordPill() {
        for t in [T.flushDNS, .spotlight, .snapshots, .memory] { XCTAssertTrue(t.asksForPassword(helperOn: false), t.rawValue) }
        for t in [T.flushDNS, .spotlight, .memory] { XCTAssertFalse(t.asksForPassword(helperOn: true), t.rawValue) }
        XCTAssertTrue(T.snapshots.asksForPassword(helperOn: true))
        for t in [T.launchServices, .simulators] {
            XCTAssertFalse(t.asksForPassword(helperOn: false), t.rawValue)
            XCTAssertFalse(t.asksForPassword(helperOn: true), t.rawValue)
        }
    }

    func testRunsThroughTheHelperWhenItsOn() async {
        let asked = Asked()
        for t in [T.flushDNS, .spotlight, .memory] {
            let r = await MaintenanceView.runAdmin(t, helperOn: true, viaHelper: { task in asked.add(task); return (0, "fine") },
                                                   viaPassword: Self.noPasswordDialog)
            XCTAssertEqual(r, SystemTool.Result(ok: true, output: "fine"), t.rawValue)
        }
        XCTAssertEqual(asked.all, [.flushDNS, .reindexSpotlight, .purge])
    }

    /// Helper off, or snapshots: macOS's password dialog, and the helper is never asked.
    func testThePasswordDialogOtherwise() async {
        let cases: [(T, Bool, SystemTool.AdminCommand)] = [(.flushDNS, false, .flushDNS), (.spotlight, false, .reindexSpotlight),
                                                          (.memory, false, .purge), (.snapshots, false, .deleteLocalSnapshots),
                                                          (.snapshots, true, .deleteLocalSnapshots)]
        for (t, on, command) in cases {
            let r = await MaintenanceView.runAdmin(t, helperOn: on, viaHelper: { _ in XCTFail("helper asked for \(t)"); return (0, "") },
                                                   viaPassword: { c in XCTAssertEqual(c, command); return .init(ok: true, output: "pw") })
            XCTAssertEqual(r.output, "pw", t.rawValue)
        }
    }

    /// Bug, 2026-12-18: opening Maintenance ran `simctl` while Xcode's setup wasn't done, and macOS asked for a
    /// password ("xcodebuild is trying to install Apple software"). `simctl` must not run then.
    func testSimulatorsArentCountedWhileXcodeNeedsSetup() async {
        let ran = Ran()
        let notSetUp = await MaintenanceView.countSimulators(hasXcode: true) { p, a in
            ran.add(a.first ?? p)
            return .init(ok: a == ["xcodebuild", "-checkFirstLaunchStatus"] ? false : true, output: "{}")
        }
        XCTAssertTrue(notSetUp.xcodeNeedsSetup)
        XCTAssertNil(notSetUp.sims)
        XCTAssertEqual(ran.all, ["xcodebuild"], "simctl never runs")

        let setUp = await MaintenanceView.countSimulators(hasXcode: true) { p, a in ran.add(a.first ?? p); return .init(ok: true, output: #"{"devices":{}}"#) }
        XCTAssertFalse(setUp.xcodeNeedsSetup)
        XCTAssertEqual(setUp.sims?.count, 0)
        XCTAssertEqual(ran.all, ["xcodebuild", "xcodebuild", "simctl"])

        // Command Line Tools only: no Xcode to set up, so no check.
        let tools = await MaintenanceView.countSimulators(hasXcode: false) { p, a in ran.add(a.first ?? p); return .init(ok: false, output: "") }
        XCTAssertFalse(tools.xcodeNeedsSetup)
        XCTAssertNil(tools.sims, "a failed list is unknown, never none")
        XCTAssertEqual(ran.all.last, "simctl")
    }

    func testWhatTheHelpersAnswerMeans() {
        XCTAssertFalse(MaintenanceView.helperResult(nil).ok)
        XCTAssertTrue(MaintenanceView.helperResult(nil).output.contains("didn't answer"))
        XCTAssertEqual(MaintenanceView.helperResult((HelperRefusal.notAdmin.rawValue, "")),
                       SystemTool.Result(ok: false, output: HelperRefusal.notAdmin.explanation))
        XCTAssertEqual(MaintenanceView.helperResult((HelperRefusal.failed.rawValue, "mdutil: no index\n")),
                       SystemTool.Result(ok: false, output: "mdutil: no index"), "the tool's own words")
        XCTAssertEqual(MaintenanceView.helperResult((HelperRefusal.notAdmin.rawValue, "something")).output,
                       HelperRefusal.notAdmin.explanation, "a refusal is explained, whatever came with it")
        XCTAssertEqual(MaintenanceView.helperResult((HelperRefusal.failed.rawValue, " ")),
                       SystemTool.Result(ok: false, output: HelperRefusal.failed.explanation))
        XCTAssertEqual(MaintenanceView.helperResult((999, "")).ok, false, "an unknown code isn't success")
    }
}

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [AdminTask] = []
    func add(_ t: AdminTask) { lock.withLock { list.append(t) } }
    var all: [AdminTask] { lock.withLock { list } }
}

private final class Ran: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ s: String) { lock.withLock { list.append(s) } }
    var all: [String] { lock.withLock { list } }
}
