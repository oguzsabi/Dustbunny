import XCTest
import AppKit
@testable import Dustbunny

/// Where a process comes from, what its Quit button does, and the energy list's figures.
final class ProcessOriginTests: XCTestCase {
    private let me: UInt32 = 501
    private let chrome = "/Applications/Google Chrome.app"
    private let terminalPID: Int32 = 400
    private let chromePID: Int32 = 500

    private func sample(_ pid: Int32, ppid: Int32 = 1, uid: UInt32 = 501, path: String?, name: String = "proc",
                        start: UInt64? = 77, watts: Double? = nil, cpu: Double = 0) -> ProcessSample {
        ProcessSample(pid: pid, ppid: ppid, cpu: cpu, rssBytes: 0, uid: uid, name: name, path: path,
                      startTime: start, energyWatts: watts)
    }

    /// Terminal (400) and Chrome (500) are open. Shell 600 was started by Terminal, node 700 by the shell.
    private func context(extraParents: [Int32: Int32] = [:],
                         extraApps: [Int32: (String, String)] = [:]) -> ProcessOrigin.Context {
        var apps: [Int32: (name: String, bundle: String)] = [
            terminalPID: ("Terminal", "/System/Applications/Utilities/Terminal.app"), chromePID: ("Google Chrome", chrome)]
        apps.merge(extraApps.mapValues { (name: $0.0, bundle: $0.1) }) { $1 }
        var parents: [Int32: Int32] = [600: terminalPID, 700: 600, terminalPID: 1, chromePID: 1]
        parents.merge(extraParents) { $1 }
        return ProcessOrigin.Context(me: me, parents: parents, appName: { apps[$0]?.name }, appBundle: { apps[$0]?.bundle },
                                     bundleName: { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent })
    }

    // MARK: Paths

    func testOutermostAppAndMainExecutable() {
        let helper = chrome + "/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        XCTAssertEqual(ProcessPaths.outermostApp(helper), chrome)
        XCTAssertEqual(ProcessPaths.outermostApp(chrome + "/Contents/MacOS/Google Chrome"), chrome)
        XCTAssertNil(ProcessPaths.outermostApp("/opt/homebrew/bin/node"))
        XCTAssertNil(ProcessPaths.outermostApp("/Applications/Weird.app"), "a bare bundle path isn't inside it")
        XCTAssertTrue(ProcessPaths.isMainExecutable(chrome + "/Contents/MacOS/Google Chrome", of: chrome))
        XCTAssertFalse(ProcessPaths.isMainExecutable(helper, of: chrome))
        XCTAssertFalse(ProcessPaths.isMainExecutable(chrome + "/Contents/MacOS/sub/tool", of: chrome))
    }

    func testSystemFolders() {
        XCTAssertTrue(ProcessPaths.isSystem("/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"))
        XCTAssertTrue(ProcessPaths.isSystem("/usr/libexec/trustd"))
        XCTAssertTrue(ProcessPaths.isSystem("/bin/zsh"))
        XCTAssertFalse(ProcessPaths.isSystem("/usr/local/bin/node"), "Homebrew's folder on Intel isn't macOS's")
        XCTAssertFalse(ProcessPaths.isSystem("/Applications/Safari Technology Preview.app/Contents/MacOS/x"))
        XCTAssertFalse(ProcessPaths.isSystem("/Users/me/bin/tool"))
    }

    /// Dustbunny's root helper is named as part of Dustbunny, and is never offered for quitting.
    func testTheRootHelperIsPartOfDustbunny() {
        let own = "/Applications/Dustbunny.app"
        let helper = sample(900, uid: 0, path: own + "/Contents/Helpers/Dustbunny", name: "Dustbunny")
        let origin = ProcessOrigin.of(helper, in: context())
        XCTAssertEqual(origin.label, "Part of Dustbunny")
        XCTAssertNil(QuitAction.of(helper, origin: origin, me: me, selfPID: 1, ownBundle: own, appPID: { _ in 2 }))
        // Run as the person, or elsewhere in a bundle, it's not the helper.
        let other = sample(901, uid: 0, path: own + "/Contents/MacOS/Dustbunny")
        XCTAssertEqual(ProcessOrigin.of(other, in: context()), .otherAccount(root: true))
        let deeper = sample(902, uid: 0, path: own + "/Contents/Helpers/x/Contents/Helpers/Dustbunny")
        XCTAssertEqual(ProcessOrigin.of(deeper, in: context()), .otherAccount(root: true))
    }

    // MARK: Origin

    func testOrigins() {
        let c = context()
        XCTAssertEqual(ProcessOrigin.of(sample(chromePID, path: chrome + "/Contents/MacOS/Google Chrome"), in: c), .app)
        let renderer = sample(501, ppid: chromePID, path: chrome + "/Contents/Frameworks/Helper.app/Contents/MacOS/Helper")
        XCTAssertEqual(ProcessOrigin.of(renderer, in: c), .partOf(app: "Google Chrome", bundle: chrome),
                       "started by its own app: said once")
        XCTAssertEqual(ProcessOrigin.of(renderer, in: c).label, "Part of Google Chrome")
        // Xcode's compiler, run from Terminal while Xcode is closed.
        let xcode = "/Applications/Xcode.app"
        let compiler = sample(702, ppid: 600, path: xcode + "/Contents/Developer/Toolchains/X.xctoolchain/usr/bin/swift-frontend")
        XCTAssertEqual(ProcessOrigin.of(compiler, in: c), .partOf(app: "Xcode", bundle: xcode, startedBy: "Terminal"))
        XCTAssertEqual(ProcessOrigin.of(compiler, in: c).label, "Part of Xcode, started by Terminal")
        XCTAssertEqual(ProcessOrigin.of(sample(600, ppid: terminalPID, path: "/bin/zsh"), in: c),
                       .startedBy(app: "Terminal", pid: terminalPID), "a shell is named by the app it runs in")
        XCTAssertEqual(ProcessOrigin.of(sample(700, ppid: 600, path: "/opt/homebrew/bin/node"), in: c),
                       .startedBy(app: "Terminal", pid: terminalPID), "found through the shell")
        // A command-line tool shipped as its own bundle isn't a helper of itself.
        let cli = "/Users/me/Library/Tool/tool.app"
        XCTAssertEqual(ProcessOrigin.of(sample(701, ppid: 600, path: cli + "/Contents/MacOS/tool"), in: c),
                       .startedBy(app: "Terminal", pid: terminalPID))
        XCTAssertEqual(ProcessOrigin.of(sample(800, path: "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"), in: c), .macOS)
        XCTAssertEqual(ProcessOrigin.of(sample(801, path: "/System/Library/Frameworks/WebKit.framework/XPCServices/Web.xpc/Contents/MacOS/Web"), in: c), .macOS)
        XCTAssertEqual(ProcessOrigin.of(sample(802, uid: 0, path: "/Library/PrivilegedHelperTools/com.vendor.helper"), in: c),
                       .otherAccount(root: true))
        XCTAssertEqual(ProcessOrigin.of(sample(803, uid: 502, path: nil), in: c), .otherAccount(root: false))
        XCTAssertEqual(ProcessOrigin.of(sample(804, path: "/Users/me/.local/bin/agent"), in: c), .background)
        XCTAssertEqual(ProcessOrigin.of(sample(805, path: nil), in: c), .background)
    }

    func testAHelperInMacOSsFoldersIsMacOSs() {
        let safariHelper = "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/XPCServices/x.xpc/Contents/MacOS/x"
        XCTAssertEqual(ProcessOrigin.of(sample(900, path: safariHelper), in: context()), .macOS)
    }

    func testAParentLoopEnds() {
        let c = context(extraParents: [910: 911, 911: 910])
        XCTAssertEqual(ProcessOrigin.of(sample(912, ppid: 910, path: "/Users/me/tool"), in: c), .background)
    }

    func testAnotherAccountsAppIsNotAnApp() {
        // An app name for a process ID that runs as another account (a reused ID) doesn't make it ours.
        XCTAssertEqual(ProcessOrigin.of(sample(terminalPID, uid: 0, path: "/usr/sbin/thing"), in: context()), .macOS)
    }

    // MARK: Quit

    private func quit(_ p: ProcessSample, appPID: Int32? = nil, in c: ProcessOrigin.Context? = nil) -> QuitAction? {
        QuitAction.of(p, origin: ProcessOrigin.of(p, in: c ?? context()), me: me, selfPID: 42,
                      ownBundle: "/Applications/Dustbunny.app", appPID: { _ in appPID })
    }

    func testWhatQuitDoes() {
        XCTAssertEqual(quit(sample(chromePID, path: chrome + "/Contents/MacOS/Google Chrome")), .app(pid: chromePID))
        let renderer = sample(501, ppid: chromePID, path: chrome + "/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", start: 9)
        XCTAssertEqual(quit(renderer, appPID: chromePID), .ownerApp(pid: chromePID, bundle: chrome), "a helper quits its app")
        XCTAssertEqual(quit(renderer, appPID: nil), .signal(pid: 501, start: 9), "with its app closed, the helper alone")
        XCTAssertEqual(quit(sample(700, ppid: 600, path: "/opt/homebrew/bin/node", start: 5)), .signal(pid: 700, start: 5))
        XCTAssertEqual(quit(sample(804, path: "/Users/me/.local/bin/agent", start: 6)), .signal(pid: 804, start: 6))
    }

    func testNoQuitForMacOSOtherAccountsOrDustbunny() {
        XCTAssertNil(quit(sample(800, path: "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow")))
        XCTAssertNil(quit(sample(801, path: "/usr/libexec/cfprefsd")))
        XCTAssertNil(quit(sample(802, uid: 0, path: "/Library/PrivilegedHelperTools/com.vendor.helper")))
        XCTAssertNil(quit(sample(803, ppid: 600, uid: 0, path: "/opt/homebrew/bin/node")), "sudo from Terminal: root's")
        XCTAssertNil(quit(sample(42, path: "/Users/me/x")), "not itself")
        XCTAssertNil(quit(sample(43, path: "/Applications/Dustbunny.app/Contents/MacOS/Dustbunny")), "nor its menu bar helper")
        XCTAssertNil(quit(sample(804, path: "/Users/me/.local/bin/agent", start: nil)), "no start time, no signal")
        XCTAssertNil(quit(sample(600, ppid: terminalPID, path: "/bin/zsh")), "a program in macOS's folders, even one you started")
        XCTAssertNil(quit(sample(805, ppid: 600, path: nil)), "an unknown path")
    }

    // Found in review: Xcode's compiler run from Terminal while Xcode is open would have quit Xcode, and the
    // compiler would have kept running.
    func testAHelperAnotherAppStartedStopsAlone() {
        let xcode = "/Applications/Xcode.app", xcodePID: Int32 = 450
        let c = context(extraApps: [xcodePID: ("Xcode", xcode)])
        let compiler = sample(702, ppid: 600, path: xcode + "/Contents/Developer/usr/bin/swift-frontend", start: 3)
        XCTAssertEqual(quit(compiler, appPID: xcodePID, in: c), .signal(pid: 702, start: 3))
        let indexer = sample(703, ppid: xcodePID, path: xcode + "/Contents/SharedFrameworks/x.framework/sourcekitd", start: 4)
        XCTAssertEqual(quit(indexer, appPID: xcodePID, in: c), .ownerApp(pid: xcodePID, bundle: xcode),
                       "one Xcode started quits with Xcode")
    }

    // Found in review: "started by" compared the open app's name with the bundle's, which differ for some apps.
    func testAnAppWhoseNameDiffersFromItsBundleIsntItsOwnStarter() {
        let vsc = "/Applications/Visual Studio Code.app", vscPID: Int32 = 460
        let c = context(extraApps: [vscPID: ("Code", vsc)])
        let helper = sample(704, ppid: vscPID, path: vsc + "/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper")
        XCTAssertEqual(ProcessOrigin.of(helper, in: c), .partOf(app: "Visual Studio Code", bundle: vsc))
    }

    /// Records whether it was asked to quit, without quitting anything.
    private final class FakeApp: NSRunningApplication, @unchecked Sendable {
        let fakePID: Int32
        let fakeBundle: URL?
        var asked = false
        init(pid: Int32, bundle: String? = nil) { fakePID = pid; fakeBundle = bundle.map { URL(fileURLWithPath: $0) }; super.init() }
        override var processIdentifier: pid_t { fakePID }
        override var bundleURL: URL? { fakeBundle }
        override func terminate() -> Bool { asked = true; return true }
    }

    @MainActor func testAppQuitAsksOnlyTheAppItShowed() {
        // A row's app object whose process ID doesn't match (the ID was reused) is never asked.
        let app = FakeApp(pid: 500, bundle: chrome)
        XCTAssertFalse(ProcessQuitter.quit(.app(pid: 501), app: app))
        XCTAssertFalse(ProcessQuitter.quit(.ownerApp(pid: 500, bundle: "/Applications/Elsewhere.app"), app: app))
        XCTAssertFalse(ProcessQuitter.quit(.app(pid: 5), app: nil))
        XCTAssertFalse(app.asked)
        XCTAssertTrue(ProcessQuitter.quit(.ownerApp(pid: 500, bundle: chrome), app: app))
        XCTAssertTrue(app.asked)
    }

    /// The real path: a `sleep` this test starts is stopped with SIGTERM; with a wrong start time it is left alone.
    @MainActor func testSignalStopsARealProcess() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        try p.run()
        defer { if p.isRunning { p.terminate() } }
        let start = try XCTUnwrap(ProcessReader.usage(p.processIdentifier)?.start)
        XCTAssertFalse(ProcessQuitter.quit(.signal(pid: p.processIdentifier, start: start + 1), app: nil))
        XCTAssertTrue(p.isRunning)
        XCTAssertTrue(ProcessQuitter.quit(.signal(pid: p.processIdentifier, start: start), app: nil))
        p.waitUntilExit()
        XCTAssertEqual(p.terminationReason, .uncaughtSignal)
        XCTAssertEqual(p.terminationStatus, SIGTERM)
    }

    func testSignalOnlyTheSameProcess() {
        var sent: [(Int32, Int32)] = []
        let send: (Int32, Int32) -> Int32 = { sent.append(($0, $1)); return 0 }
        XCTAssertFalse(ProcessQuitter.signal(pid: 700, start: 5, currentStart: { _ in 6 }, send: send),
                       "the ID now belongs to a new process")
        XCTAssertFalse(ProcessQuitter.signal(pid: 700, start: 5, currentStart: { _ in nil }, send: send),
                       "gone, or another account's")
        XCTAssertFalse(ProcessQuitter.signal(pid: 1, start: 5, currentStart: { _ in 5 }, send: send))
        XCTAssertTrue(sent.isEmpty)
        XCTAssertTrue(ProcessQuitter.signal(pid: 700, start: 5, currentStart: { _ in 5 }, send: send))
        XCTAssertEqual(sent.first?.0, 700)
        XCTAssertEqual(sent.first?.1, SIGTERM, "the normal request to stop, never a force quit")
    }

    func testConfirmationsSayWhatQuits() {
        let names: (String) -> String = { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
        let owner = TopProcessList.target(.ownerApp(pid: chromePID, bundle: chrome), name: "Helper (Renderer)",
                                          origin: .partOf(app: "Google Chrome", bundle: chrome), ownerName: names)
        XCTAssertEqual(owner.button, "Quit Google Chrome")
        XCTAssertTrue(owner.message.contains("part of Google Chrome"))
        let tool = TopProcessList.target(.signal(pid: 700, start: 5), name: "node",
                                         origin: .startedBy(app: "Terminal", pid: terminalPID), ownerName: names)
        XCTAssertEqual(tool.button, "Quit node")
        XCTAssertTrue(tool.message.hasPrefix("It was started by Terminal."))
        XCTAssertTrue(tool.message.contains("hasn't saved may be lost"))
        XCTAssertEqual(TopProcessList.QuitTarget.quitRole, .destructive)
    }

    func testVisibleAppsLeaveOutMacOSsMenuBarApps() {
        // Control Center and other menu bar parts of macOS are apps to AppKit, but they get no Quit.
        typealias L = TopProcessList.Lookup
        XCTAssertTrue(L.isVisibleApp(policy: .regular, bundlePath: "/System/Library/CoreServices/Finder.app"))
        XCTAssertTrue(L.isVisibleApp(policy: .accessory, bundlePath: "/Applications/Menu Tool.app"))
        XCTAssertFalse(L.isVisibleApp(policy: .accessory, bundlePath: "/System/Library/CoreServices/ControlCenter.app"))
        XCTAssertFalse(L.isVisibleApp(policy: .accessory, bundlePath: nil))
        XCTAssertFalse(L.isVisibleApp(policy: .prohibited, bundlePath: "/Applications/Background.app"))
    }

    // Code review: Chrome's and Claude's helpers register as menu bar apps, so they showed as apps of their own and
    // Quit asked only the helper. A Dock app inside another (Xcode's Simulator) is still an app of its own.
    func testAMenuBarHelperInsideAnAppIsPartOfIt() {
        typealias L = TopProcessList.Lookup
        XCTAssertFalse(L.isVisibleApp(policy: .accessory,
                                      bundlePath: chrome + "/Contents/Frameworks/F.framework/Helpers/Google Chrome Helper (Aperitif).app"))
        XCTAssertTrue(L.isVisibleApp(policy: .regular,
                                     bundlePath: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app"))
    }

    // Code review: bundles were compared as written, so an app opened through a linked folder didn't match the
    // real paths the kernel gives for its helpers.
    func testAnAppsBundleIsMatchedWithLinksResolved() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("db-link-\(UUID().uuidString)")
        let real = dir.appendingPathComponent("real/Foo.app"), link = dir.appendingPathComponent("Linked")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real.deletingLastPathComponent())
        let viaLink = link.appendingPathComponent("Foo.app")
        XCTAssertEqual(TopProcessList.Lookup.bundlePath(viaLink), real.resolvingSymlinksInPath().path)
        XCTAssertNotEqual(viaLink.path, real.resolvingSymlinksInPath().path, "the link really is another path")
    }

    // Security review hardening: another account's process inside an app isn't labelled as part of that app.
    func testAnotherAccountsProcessInAnAppIsntPartOfIt() {
        let rootHelper = sample(806, uid: 0, path: "/Applications/Foo.app/Contents/Library/LaunchServices/com.foo.helper")
        XCTAssertEqual(ProcessOrigin.of(rootHelper, in: context()), .otherAccount(root: true))
    }

    // MARK: Energy

    func testWatts() {
        let a = EnergyMark(start: 1, nanojoules: 1_000_000_000, time: 10)
        XCTAssertNil(MonitorMath.watts(previous: nil, current: a), "first reading")
        XCTAssertEqual(MonitorMath.watts(previous: a, current: EnergyMark(start: 1, nanojoules: 5_000_000_000, time: 12)), 2)
        XCTAssertNil(MonitorMath.watts(previous: a, current: EnergyMark(start: 2, nanojoules: 5_000_000_000, time: 12)),
                     "the ID belongs to a new process")
        XCTAssertNil(MonitorMath.watts(previous: a, current: EnergyMark(start: 1, nanojoules: 0, time: 12)))
        XCTAssertNil(MonitorMath.watts(previous: a, current: EnergyMark(start: 1, nanojoules: 2, time: 10)))
        XCTAssertEqual(TopProcessList.watts(0), "0 W")
        XCTAssertEqual(TopProcessList.watts(0.01), "< 0.1 W")
        XCTAssertEqual(TopProcessList.watts(1.44), "1.4 W")
        XCTAssertEqual(TopProcessList.watts(12.6), "13 W")
    }

    func testEnergyReading() {
        XCTAssertEqual(TopProcessList.energyReading([sample(1, path: nil)]), .waiting)
        XCTAssertEqual(TopProcessList.energyReading([sample(1, path: nil, watts: 0)]), .processorOnly,
                       "a Mac that doesn't measure reports zero for everything")
        XCTAssertEqual(TopProcessList.energyReading([sample(1, path: nil, watts: 0), sample(2, path: nil, watts: 0.3)]), .watts)
    }

    func testAnAppAndItsHelpersAreOneGroup() {
        let c = context()
        let helper = sample(501, ppid: chromePID, path: chrome + "/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", watts: 2, cpu: 10)
        let app = sample(chromePID, path: chrome + "/Contents/MacOS/Google Chrome", watts: 1, cpu: 5)
        let node = sample(700, ppid: 600, path: "/opt/homebrew/bin/node", watts: 4)
        let groups = ProcessGroup.byApp([helper, node, app]) { ProcessOrigin.of($0, in: c) }
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].id, chrome)
        XCTAssertEqual(groups[0].lead.pid, chromePID, "the app leads its helpers")
        XCTAssertEqual(groups[0].energyWatts, 3)
        XCTAssertEqual(groups[0].cpu, 15)
        XCTAssertEqual(groups[1].members.map(\.pid), [700], "a command stays on its own, not in Terminal's group")
    }

    // Code review: a compiler Terminal started was added to Xcode's energy row, whose Quit wouldn't stop it.
    func testWorkAnotherAppStartedIsntInTheBundlesGroup() {
        let xcode = "/Applications/Xcode.app", xcodePID: Int32 = 450
        let c = context(extraApps: [xcodePID: ("Xcode", xcode)])
        let app = sample(xcodePID, path: xcode + "/Contents/MacOS/Xcode", watts: 1)
        let indexer = sample(703, ppid: xcodePID, path: xcode + "/Contents/SharedFrameworks/x.framework/sourcekitd", watts: 1)
        let compiler = sample(702, ppid: 600, path: xcode + "/Contents/Developer/usr/bin/swift-frontend", watts: 9)
        let groups = ProcessGroup.byApp([app, indexer, compiler]) { ProcessOrigin.of($0, in: c) }
        XCTAssertEqual(groups.map { $0.members.map(\.pid) }, [[xcodePID, 703], [702]])
    }

    // Code review: energy readings kept while no window sampled processes made the next figure an average
    // over the gap.
    func testEnergyStartsAfreshAfterAGap() async {
        let engine = SamplingEngine()
        _ = await engine.sample([.processes], reads: .all, resetBaselines: true)
        _ = await engine.sample([], reads: .all, resetBaselines: false)
        let after = await engine.sample([.processes], reads: .all, resetBaselines: false)
        XCTAssertEqual(after.processes?.compactMap(\.energyWatts), [], "no figure from a reading before the gap")
        let next = await engine.sample([.processes], reads: .all, resetBaselines: false)
        XCTAssertFalse(next.processes?.compactMap(\.energyWatts).isEmpty ?? true, "figures again on the next reading")
    }

    // MARK: Freeze

    func testAFrozenAppRowStaysWhenItsLeadProcessChanges() {
        // Chrome's helpers led the group; then Chrome itself opened and leads it.
        let frozen = [row("/Applications/Google Chrome.app", "Google Chrome",
                          path: "/Applications/Google Chrome.app/Contents/Frameworks/Helper", value: "1 KB/s")]
        let live = [row("/Applications/Google Chrome.app", "Google Chrome",
                        path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", value: "5 KB/s")]
        let shown = TopProcessList.frozenRows(frozen, live: live)
        XCTAssertEqual(shown.map(\.value), ["5 KB/s"])
        XCTAssertFalse(shown[0].ended)
    }

    private func row(_ id: String, _ name: String, path: String?, value: String) -> TopProcessList.Row {
        TopProcessList.Row(id: id, name: name, value: value, note: nil, path: path, icon: nil, systemIcon: false, quit: nil)
    }

    func testAFrozenListKeepsItsOrderAndEndsWhatsGone() {
        let frozen = [row("10", "Safari", path: "/A/Safari", value: "1 GB"), row("20", "node", path: "/B/node", value: "2 GB"),
                      row("30", "zsh", path: "/bin/zsh", value: "1 MB")]
        let live = [row("30", "zsh", path: "/bin/zsh", value: "3 MB"), row("10", "Safari", path: "/A/Safari", value: "5 GB"),
                    row("20", "sleep", path: "/bin/sleep", value: "1 MB")]
        let shown = TopProcessList.frozenRows(frozen, live: live)
        XCTAssertEqual(shown.map(\.id), ["10", "20", "30"], "the order stays")
        XCTAssertEqual(shown.map(\.value), ["5 GB", "Ended", "3 MB"], "live figures; a reused process ID is another program")
        XCTAssertTrue(shown[1].ended)
        XCTAssertNil(shown[1].quit, "an ended row has no Quit")
        XCTAssertEqual(TopProcessList.frozenRows(frozen, live: []).filter(\.ended).count, 3)
    }
}
