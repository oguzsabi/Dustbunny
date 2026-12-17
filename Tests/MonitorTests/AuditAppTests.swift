import XCTest
import AppKit
import SwiftUI
@testable import Dustbunny
@testable import DustbunnyCore

/// App-side findings of the 2026-12-07 safety audit: one test per bug, so none comes back.
@MainActor
final class AuditAppTests: XCTestCase {
    var dir: URL!
    var model: AppModel!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("dustbunny-auditapp-\(UUID().uuidString)")
        model = AppModel(store: HistoryStore(directory: dir))
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    func pick(_ path: String) -> Finding {
        Finding(ruleID: "x", area: .largeFiles, url: URL(fileURLWithPath: path), title: (path as NSString).lastPathComponent,
                detail: "", bytes: 1, safety: .review)
    }

    // Phase 11: the app's guard allows the same temp folder the Claude Code temp rule reads, or its finds would be
    // refused at Clean up.
    func testTheAppsGuardKnowsTheClaudeCodeTempFolder() {
        XCTAssertEqual(model.pathGuard.tempFolders.map { PathGuard.withoutPrivate($0.path) }, ["/tmp/claude-\(getuid())"])
    }

    // MARK: cleaning

    // H3 (app level): a pick added while the confirm is open isn't cleaned with it.
    func testConfirmCleansOnlyWhatItShowed() async {
        let shown = pick("/nonexistent/shown"), late = pick("/nonexistent/late")
        model.setExtra(.largeFiles, [shown, late])
        model.selected = [shown.id]
        model.showConfirm = true
        model.selected.insert(late.id)
        await model.clean()
        XCTAssertEqual(model.lastSession?.failures.map(\.title), ["shown"])
    }

    // Part 3: a second click on "Move to Trash" while the checks run can't start a second clean.
    func testCleanIsMarkedRunningBeforeItsFirstWait() async {
        let p = pick("/nonexistent/a")
        model.setExtra(.largeFiles, [p])
        model.selected = [p.id]
        model.showConfirm = true
        let first = Task { await model.clean() }
        await Task.yield()
        XCTAssertTrue(model.cleaning, "running from its first step")
        await model.clean()  // the second click
        await first.value
        XCTAssertFalse(model.cleaning)
    }

    // Phase 28: Remove with password shows its wait and its result in the clean sheet. Before, the result was
    // left pending without the sheet, so a cancelled password said nothing and the next Clean up opened on it.
    func testRemoveWithPasswordOpensTheCleanSheet() {
        model.showResult = true  // a result nobody saw
        model.startPasswordRemoval()
        XCTAssertTrue(model.showConfirm, "the sheet is open for the wait and the result")
        XCTAssertTrue(model.cleaning)
        XCTAssertFalse(model.showResult, "it starts on the wait, not an old result")
    }

    // MARK: Uninstaller

    // A-M3: an app's containers can hold documents made in it: they say so, and nothing of an app's data is picked
    // until the person ticks the box (UninstallDataTests.testPickingAnAppPicksOnlyTheApp).
    func testContainersSayTheyCanHoldDocuments() {
        for folder in ["Containers", "Group Containers"] {
            let t = AppTrace(url: URL(fileURLWithPath: "/u/Library/\(folder)/com.example.Notes"), exact: true)
            XCTAssertEqual(AppModel.traceNote(t, of: "Notes"), "Can hold documents you made in this app.", folder)
            let f = Finding(ruleID: ManualRule.uninstall, area: .uninstall, url: t.url, title: "", detail: "", bytes: 0, safety: .review)
            XCTAssertTrue(Wording.appData([f]).contains("documents you made"), "the box says so too")
        }
        let support = AppTrace(url: URL(fileURLWithPath: "/u/Library/Application Support/com.example.Notes"), exact: true)
        XCTAssertNil(AppModel.traceNote(support, of: "Notes"))
    }

    // A-M4: with another copy of the app installed (Xcode and Xcode-beta), its data isn't in the box.
    func testDataSharedWithAnotherCopyIsNotPicked() {
        let one = InstalledApp(url: URL(fileURLWithPath: "/Applications/Tool.app"), name: "Tool", bundleID: "com.example.tool", version: nil)
        let two = InstalledApp(url: URL(fileURLWithPath: "/Applications/Tool-beta.app"), name: "Tool-beta", bundleID: "com.example.Tool", version: nil)
        let byName = AppTrace(url: URL(fileURLWithPath: "/u/Library/Application Support/Tool"), exact: false)
        model.uninstaller.installed = [one, two]
        let files = model.appFiles(one, traces: [byName], refusal: { _ in nil })
        XCTAssertTrue(files.data.isEmpty)
        XCTAssertEqual(files.all.first?.note, "Another copy of this app on your Mac uses it too.")
    }

    // A-L2: Finder's map can name the item by another spelling; Put back still learns where it went.
    func testFinderTrashFallbackFindsWhereItWent() {
        let url = URL(fileURLWithPath: "/u/Downloads/a.zip")
        let landed = URL(fileURLWithPath: "/u/.Trash/a.zip")
        XCTAssertEqual(SmartTrasher.landed(url, in: [url: landed]), landed)
        XCTAssertEqual(SmartTrasher.landed(url, in: [URL(fileURLWithPath: "/u/Downloads/./a.zip"): landed]), landed)
        XCTAssertEqual(SmartTrasher.landed(url, in: [URL(fileURLWithPath: "/private/u/Downloads/a.zip"): landed]), landed)
        XCTAssertNil(SmartTrasher.landed(url, in: [:]))
    }

    // MARK: Maintenance

    // B-M4: the password dialog names the task, and no prompt can break out of the AppleScript string.
    func testAdminPromptsNameTheTask() {
        for c in SystemTool.AdminCommand.allCases {
            XCTAssertTrue(c.prompt.hasPrefix("Dustbunny wants to"), c.prompt)
            for bad in ["\"", "\\"] {
                XCTAssertFalse(c.prompt.contains(bad), c.prompt)
                XCTAssertFalse(c.rawValue.contains(bad), c.rawValue)
            }
            XCTAssertTrue(SystemTool.adminScript(c).contains("with prompt \"\(c.prompt)\" with administrator privileges"))
        }
    }

    // B-M3: only the simulators the confirm listed, by ID; never simctl's "unavailable", which is whatever
    // is unavailable at that moment.
    func testSimulatorsAreRemovedOnlyByListedID() {
        let d = Simulators.Device(udid: "A1B2C3D4-0000-4000-8000-000000000001", name: "iPhone 15", reason: "")
        XCTAssertEqual(MaintenanceView.deleteArguments([d]), ["simctl", "delete", d.udid])
        XCTAssertNil(MaintenanceView.deleteArguments([]))
        XCTAssertNil(MaintenanceView.deleteArguments(nil))
        let msg = MaintenanceView.confirmMessage(.simulators, snapshots: nil, sims: [d])
        XCTAssertTrue(msg.contains("iPhone 15"))
        XCTAssertTrue(msg.contains("only missing for now"))
    }

    // B-L1: the snapshot confirm says how many go.
    func testSnapshotConfirmGivesTheCount() {
        let msg = MaintenanceView.confirmMessage(.snapshots, snapshots: ["com.apple.TimeMachine.a", "com.apple.TimeMachine.b"], sims: nil)
        XCTAssertTrue(msg.contains("2 local snapshots"), msg)
        XCTAssertTrue(msg.contains("can't be undone"))
    }

    // B-L2: rebuilding Spotlight or "Open With" asks first, like the permanent tasks.
    func testRebuildsAskFirst() {
        for t in [MaintenanceView.Task_.spotlight, .launchServices, .snapshots, .simulators] { XCTAssertTrue(t.asksFirst, t.rawValue) }
        for t in [MaintenanceView.Task_.flushDNS, .memory] { XCTAssertFalse(t.asksFirst, t.rawValue) }
        XCTAssertTrue(MaintenanceView.confirmMessage(.spotlight, snapshots: nil, sims: nil).contains("Your files don't change"))
    }

    // B-L3: only a failed run can be a cancelled password dialog.
    func testCancelIsOnlyAFailedRun() {
        XCTAssertEqual(MaintenanceView.outcome(.init(ok: false, output: "User canceled. (-128)")).output, "Cancelled.")
        let ok = MaintenanceView.outcome(.init(ok: true, output: "removed snapshot -128"))
        XCTAssertTrue(ok.ok)
        XCTAssertEqual(ok.output, "removed snapshot -128")
    }

    // B-L4: a failed snapshot listing isn't "none", and Run stays off until the count is known.
    func testFailedSnapshotListingIsNotNone() {
        XCTAssertNil(MaintenanceView.snapshots(from: .init(ok: false, output: "")))
        XCTAssertEqual(MaintenanceView.snapshots(from: .init(ok: true, output: "Snapshots:\ncom.apple.TimeMachine.2026\n")),
                       ["com.apple.TimeMachine.2026"])
        XCTAssertFalse(MaintenanceView.canRun(.snapshots, running: nil, snapshots: nil, sims: nil))
        XCTAssertFalse(MaintenanceView.canRun(.snapshots, running: nil, snapshots: [], sims: nil))
        XCTAssertTrue(MaintenanceView.canRun(.snapshots, running: nil, snapshots: ["x"], sims: nil))
    }

    // B-L5: one Maintenance task at a time, also after leaving the screen and coming back.
    func testOneMaintenanceTaskAtATime() {
        XCTAssertTrue(model.beginMaintenance(.spotlight))
        XCTAssertFalse(model.beginMaintenance(.flushDNS))
        XCTAssertFalse(MaintenanceView.canRun(.flushDNS, running: model.maintenanceRunning, snapshots: nil, sims: nil))
        model.endMaintenance(.spotlight, .init(ok: true, output: ""))
        XCTAssertNil(model.maintenanceRunning)
        XCTAssertEqual(model.maintenanceResults[.spotlight]?.ok, true)
        XCTAssertTrue(model.beginMaintenance(.flushDNS))
    }

    // B-L8: a tip that copies a command that can't be undone says so.
    func testTipsWarnBeforeAPermanentCommand() {
        for tip in TipsView.tips {
            for (_, action) in tip.actions {
                if case .copy(let cmd) = action, cmd.contains("simctl delete") {
                    XCTAssertTrue(tip.text.contains("can't be undone"), tip.title)
                }
            }
        }
    }

    // MARK: Trash

    // B-L6: emptying the Trash doesn't wait on Finder (a big Trash froze the app, then reported a failure
    // while Finder kept going), and the warning names everything it empties.
    func testEmptyTrashDoesntWaitOrMisreport() {
        XCTAssertTrue(AppModel.emptyTrashScript.contains("ignoring application responses"))
        XCTAssertFalse(AppModel.emptyTrashNotice(error: (-1712, "timed out")).contains("Couldn't"))
        XCTAssertTrue(AppModel.emptyTrashNotice(error: (-1743, "Not authorized")).contains("Couldn't"))
        XCTAssertTrue(Wording.emptyTrashWarning.contains("other drives"))
        XCTAssertTrue(Wording.emptyTrashWarning.contains("iCloud Drive"))
    }

    // A-L7: Put back lasts until the Trash is emptied, which Finder or iCloud can do on their own.
    func testTrashPromiseNamesAutomaticEmptying() {
        XCTAssertTrue(Wording.trashPromise.contains("30 days"))
    }

    // A-L5: the space comes back later than "when you empty the Trash" if local snapshots hold it.
    func testSpaceBackMentionsSnapshots() {
        XCTAssertTrue(Wording.spaceBack.contains("snapshots"))
    }

    // A-L6: the Mail screen's intro names POP accounts too.
    func testMailIntroNamesPOPAccounts() {
        XCTAssertTrue(AreaView.intro(.mail).text.contains("POP"))
    }

    // MARK: Screen Cleaning and the menu bar

    // B-M1: if another app takes the keyboard (Cmd-Tab, Spotlight), cleaning mode ends, so wiping the keys
    // can't type into it.
    func testScreenCleaningEndsWhenAnotherAppTakesOver() {
        let cleaner = ScreenCleaner()
        cleaner.start(frames: [NSRect(x: 0, y: 0, width: 4, height: 4)])
        XCTAssertTrue(cleaner.isActive)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApplication.shared)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertFalse(cleaner.isActive)
        cleaner.stop()
    }

    // B-L10: Return doesn't quit an app from the menu bar's top list.
    func testReturnDoesntQuitAnApp() {
        XCTAssertEqual(TopProcessList.QuitTarget.quitRole, .destructive)
    }
}
