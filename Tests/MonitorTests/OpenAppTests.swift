import XCTest
@testable import DustbunnyCore
@testable import Dustbunny

/// Quitting the app that's in the way from the row, the confirm or the result. No real app is asked to quit.
@MainActor
final class OpenAppTests: XCTestCase {
    final class FakeApp: ClosableApp {
        var isTerminated = false
        var asked = 0
        var shown = 0
        let quits: Bool
        init(quits: Bool) { self.quits = quits }
        func terminate() -> Bool { asked += 1; if quits { isTerminated = true }; return true }
        func bringForward() { shown += 1 }
    }

    var dir: URL!
    var model: AppModel!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("OpenAppTests-\(UUID())")
        model = AppModel(store: HistoryStore(directory: dir))
        model.setRunning([])
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    let main = RunningApp(bundleID: "com.example.notes", name: "Notes Plus", pid: 900_001, canQuit: true)
    let helper = RunningApp(bundleID: "com.example.notes.Menu", name: "Notes Menu", pid: 900_002, canQuit: true)
    let other = RunningApp(bundleID: "com.other.thing", name: "Thing", pid: 900_003, canQuit: true)

    func cache(_ name: String, owner: String = "com.example.notes") -> Finding {
        Finding(ruleID: "user-caches", area: .downloads, url: dir.appendingPathComponent(name), title: name, detail: "", bytes: 1,
                safety: .review, ownerHints: [owner])
    }

    func closer(_ apps: [Int32: FakeApp]) -> AppCloser {
        let c = AppCloser()
        c.find = { $0.pid.flatMap { apps[$0] } }
        c.patience = .milliseconds(50)
        return c
    }

    /// The button quits the app and its menu bar helper together, and nothing else.
    func testEveryAppInTheWayIsNamedAndNothingElse() {
        model.setRunning([other, helper, main])
        XCTAssertEqual(Set(model.openApps(for: cache("a"))), [main, helper])
        XCTAssertEqual(model.openApps(for: [cache("a"), cache("b")]).count, 2, "each app once")
        XCTAssertEqual(RunningAppMatcher.blockingApps(for: ["com.example.notes"], running: [other]), [])
    }

    func testQuittingClearsTheRow() async {
        let a = FakeApp(quits: true), b = FakeApp(quits: true)
        let c = closer([900_001: a, 900_002: b])
        await c.quit([main, helper])
        XCTAssertEqual([a.asked, b.asked], [1, 1])
        XCTAssertTrue(c.states.isEmpty)
    }

    /// An app that asks to save stays open: the row says so, and can bring it forward. It's never forced.
    func testAnAppThatStaysIsSaidToAndCanBeShown() async {
        let a = FakeApp(quits: false)
        let c = closer([900_001: a])
        await c.quit([main])
        XCTAssertEqual(c.states[900_001], .stayed)
        XCTAssertEqual(a.asked, 1, "asked once, not again and again")
        c.show([main])
        XCTAssertEqual(a.shown, 1)
        c.keep([other])
        XCTAssertNil(c.states[900_001], "forgotten once it's gone")
    }

    func testOnlyWhatCanBeQuitIsAsked() async {
        let a = FakeApp(quits: true)
        let c = closer([900_001: a])
        await c.quit([RunningApp(bundleID: "com.example.notes", name: "Notes Plus", pid: 900_001)])
        XCTAssertEqual(a.asked, 0)
        XCTAssertFalse(RunningApp(bundleID: "x.y.z", name: "Ext", isExtension: true, pid: 5, canQuit: true).canQuit, "an extension")
        XCTAssertFalse(RunningApp(bundleID: "x.y.z", name: "App", canQuit: true).canQuit, "no process to ask")
        // A process number taken over by another app, and Dustbunny itself, are never found.
        let me = ProcessInfo.processInfo.processIdentifier
        XCTAssertNil(AppCloser.live(RunningApp(bundleID: Bundle.main.bundleIdentifier ?? "", name: "Me", pid: me, canQuit: true)))
        if let finder = AppModel.runningApps().first(where: { $0.bundleID == "com.apple.finder" }) {
            XCTAssertFalse(finder.canQuit, "a part of macOS")
            XCTAssertNil(AppCloser.live(RunningApp(bundleID: "com.example.notes", name: "Notes Plus", pid: finder.pid, canQuit: true)),
                         "another app has that number now")
        }
    }

    func testTheWords() {
        XCTAssertEqual(OpenAppNote.text([main], quitting: false, stayed: []), "Notes Plus is open")
        XCTAssertEqual(OpenAppNote.text([main, helper], quitting: false, stayed: []), "Notes Plus and Notes Menu are open")
        XCTAssertEqual(OpenAppNote.text([main], quitting: true, stayed: []), "Quitting Notes Plus…")
        XCTAssertEqual(OpenAppNote.text([main], quitting: false, stayed: [main]), "Notes Plus didn't quit. It may be asking you something.")
    }

    /// An app opened while the confirm is up: its items used to vanish from the list. They stay, with the button;
    /// closing the confirm drops them, as they can't be cleaned now.
    func testAnAppOpenedDuringTheConfirmKeepsItsItemsListed() {
        let a = cache("a"), b = cache("b", owner: "com.unrelated.tool")
        model.setExtra(.downloads, [a, b])
        model.selected = [a.id, b.id]
        model.showConfirm = true
        model.setRunning([main])
        XCTAssertEqual(Set(model.confirmPicks.map(\.id)), [a.id, b.id])
        XCTAssertEqual(model.openApps(for: model.confirmPicks), [main])
        model.showConfirm = false
        XCTAssertEqual(model.selected, [b.id])
        model.setRunning([])
        model.selected = [a.id]
        model.setRunning([main])
        XCTAssertTrue(model.selected.isEmpty, "with no confirm up it's dropped at once")
    }

    /// Keeping them listed doesn't let them move: the open-app check right before each move still stops them.
    func testWhatStayedForAnOpenAppCanBeTriedAgain() async {
        let a = cache("a"), b = cache("b")
        model.setExtra(.downloads, [a, b])
        model.selected = [a.id, b.id]
        model.showConfirm = true
        let session = await Cleaner(pathGuard: model.pathGuard).clean([a], blockedBy: { _ in "Notes Plus" })
        XCTAssertTrue(session.records.isEmpty)
        XCTAssertEqual(session.failures.first?.appWasOpen, true)
        model.lastSession = session
        model.showResult = true
        XCTAssertEqual(model.retryable.map(\.id), [a.id])
        model.retryStayed()
        XCTAssertFalse(model.showResult)
        XCTAssertEqual(model.confirmPicks.map(\.id), [a.id], "back to the confirm, with only what stayed")
        model.lastSession = CleanupSession(id: UUID(), date: Date(), records: [], failures: [Failure(title: "a", path: a.id, reason: "No.")], restored: false)
        XCTAssertTrue(model.retryable.isEmpty, "only when an app was in the way")
    }

    func testOlderHistoryStillReads() throws {
        let f = try JSONDecoder().decode(Failure.self, from: Data(#"{"title":"a","path":"/a","reason":"r"}"#.utf8))
        XCTAssertNil(f.appWasOpen)
    }
}
