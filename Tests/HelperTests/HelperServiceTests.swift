import XCTest
import DustbunnyCore
@testable import DustbunnyHelperKit

/// The helper's requests end to end, over a real XPC connection to an anonymous listener in the test, on the fake
/// world. Maintenance tasks are a recorder here: tests never run the real programs.
final class HelperServiceTests: XCTestCase {
    var world: HelperWorld!
    override func setUpWithError() throws { world = try HelperWorld() }
    override func tearDown() { world.remove() }

    /// A person's ~/Applications that's a link (here to a folder standing for one only the system account can change)
    /// is never an Applications folder for the helper; a real folder is (security review, 2026-12-18).
    func testALinkedOwnApplicationsFolderIsLeftOut() throws {
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("dustbunny-apps-\(UUID().uuidString)")
        try fm.createDirectory(at: made, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: made) }
        let base = try XCTUnwrap(Person.realPath(made.path))
        let home = base + "/home", elsewhere = base + "/LaunchDaemons"
        try fm.createDirectory(atPath: home, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)

        XCTAssertNil(HelperSetup.ownApplications(home: home), "none there")
        try fm.createSymbolicLink(atPath: home + "/Applications", withDestinationPath: elsewhere)
        XCTAssertNil(HelperSetup.ownApplications(home: home), "a link is never followed")
        try fm.removeItem(atPath: home + "/Applications")
        try fm.createDirectory(atPath: home + "/Applications", withIntermediateDirectories: false)
        XCTAssertEqual(HelperSetup.ownApplications(home: home), home + "/Applications")

        try fm.createSymbolicLink(atPath: base + "/linkedHome", withDestinationPath: home)
        XCTAssertNil(HelperSetup.ownApplications(home: base + "/linkedHome"), "nor a link on the way")
    }

    final class Record: @unchecked Sendable {
        private let lock = NSLock()
        private var _log: [(String, uid_t, HelperRefusal)] = []
        private var _tasks: [AdminTask] = []
        var log: [(String, uid_t, HelperRefusal)] { lock.withLock { _log } }
        var tasks: [AdminTask] { lock.withLock { _tasks } }
        func logged(_ e: (String, uid_t, HelperRefusal)) { lock.withLock { _log.append(e) } }
        func ran(_ t: AdminTask) { lock.withLock { _tasks.append(t) } }
    }

    let record = Record()

    func setup(mover: SafeMove?, refusal: HelperRefusal? = nil, taskWorks: Bool = true) -> HelperSetup {
        let me = getuid(), record = self.record
        return HelperSetup(mover: { $0 == me ? mover : nil },
                           runTask: { record.ran($0); return (taskWorks, "output of \($0)") },
                           refusal: refusal, log: { record.logged(($0, $1, $2)) })
    }

    /// A client connected to a listener serving `setup`, and what keeps them alive.
    func connect(_ setup: HelperSetup, requirement: String? = nil) -> (NSXPCConnection, NSXPCListener, HelperListenerDelegate) {
        let listener = NSXPCListener.anonymous()
        if let requirement { listener.setConnectionCodeSigningRequirement(requirement) }
        let delegate = HelperListenerDelegate(setup: setup, activity: HelperActivity(grace: 60) {})
        listener.delegate = delegate
        listener.resume()
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: DustbunnyHelperProtocol.self)
        connection.resume()
        return (connection, listener, delegate)
    }

    func helper(_ c: NSXPCConnection, failed: (@Sendable (Error) -> Void)? = nil) -> DustbunnyHelperProtocol {
        c.synchronousRemoteObjectProxyWithErrorHandler { error in failed?(error) } as! DustbunnyHelperProtocol
    }

    func testMoveAndPutBackOverXPC() throws {
        let app = try world.app("iMovie.app")
        let id = try XCTUnwrap(world.id(app))
        let (c, l, d) = connect(setup(mover: world.mover))
        defer { c.invalidate(); l.invalidate(); _ = d }
        let h = helper(c)

        var version = 0, standing: Int32 = -1
        h.version { version = $0; standing = $1 }
        XCTAssertEqual(version, helperProtocolVersion)
        XCTAssertEqual(standing, HelperRefusal.none.rawValue)

        var code: Int32 = -1, landed: String?
        h.moveToTrash(app.path, device: id.device, fileNumber: id.fileNumber, trashName: "iMovie.app") { code = $0; landed = $1 }
        XCTAssertEqual(code, HelperRefusal.none.rawValue)
        XCTAssertEqual(landed, world.trash.appendingPathComponent("iMovie.app").path)
        XCTAssertFalse(world.exists(app))

        h.putBack(try XCTUnwrap(landed), to: app.path, fileNumber: id.fileNumber) { code = $0 }
        XCTAssertEqual(code, HelperRefusal.none.rawValue)
        XCTAssertEqual(world.id(app)?.fileNumber, id.fileNumber)

        // Each request is logged with the caller's user ID and its result, and no path.
        XCTAssertEqual(record.log.map(\.0), ["version", "moveToTrash", "putBack"])
        XCTAssertTrue(record.log.allSatisfy { $0.1 == getuid() && $0.2 == .none && !$0.0.contains("/") })
    }

    /// R7: a client that isn't Dustbunny, signed by the helper's team with a Developer ID, gets nothing.
    func testOtherSignatureIsRefused() throws {
        let app = try world.app("iMovie.app")
        let id = try XCTUnwrap(world.id(app))
        let requirement = try XCTUnwrap(SigningRequirement.client(teamID: "ABCDE12345"))
        let (c, l, d) = connect(setup(mover: world.mover), requirement: requirement)
        defer { c.invalidate(); l.invalidate(); _ = d }
        let failed = expectation(description: "refused")
        var replied = false
        helper(c, failed: { _ in failed.fulfill() })
            .moveToTrash(app.path, device: id.device, fileNumber: id.fileNumber, trashName: "iMovie.app") { _, _ in replied = true }
        wait(for: [failed], timeout: 5)
        XCTAssertFalse(replied)
        XCTAssertTrue(world.exists(app))
        XCTAssertTrue(record.log.isEmpty)
    }

    /// An older helper after a newer one ran (or with a record it can't trust) answers every request with that, and
    /// still tells its protocol version, so the app can say why.
    func testARefusedHelperDoesNothing() throws {
        let app = try world.app("iMovie.app")
        let id = try XCTUnwrap(world.id(app))
        let (c, l, d) = connect(setup(mover: world.mover, refusal: .newerHelperSeen))
        defer { c.invalidate(); l.invalidate(); _ = d }
        let h = helper(c)
        var version = 0, code: Int32 = -1
        h.version { version = $0; code = $1 }
        XCTAssertEqual(version, helperProtocolVersion)
        XCTAssertEqual(code, HelperRefusal.newerHelperSeen.rawValue, "it says why before anything is asked")
        h.moveToTrash(app.path, device: id.device, fileNumber: id.fileNumber, trashName: "iMovie.app") { code = $0; _ = $1 }
        XCTAssertEqual(code, HelperRefusal.newerHelperSeen.rawValue)
        h.putBack(world.trash.appendingPathComponent("x.app").path, to: app.path, fileNumber: 1) { code = $0 }
        XCTAssertEqual(code, HelperRefusal.newerHelperSeen.rawValue)
        h.runTask(AdminTask.purge.rawValue) { code = $0; _ = $1 }
        XCTAssertEqual(code, HelperRefusal.newerHelperSeen.rawValue)
        XCTAssertTrue(world.exists(app))
        XCTAssertTrue(record.tasks.isEmpty)
    }

    func testAnUnknownCallerGetsNothing() throws {
        let app = try world.app("iMovie.app")
        let id = try XCTUnwrap(world.id(app))
        let (c, l, d) = connect(setup(mover: nil))
        defer { c.invalidate(); l.invalidate(); _ = d }
        let h = helper(c)
        var codes: [Int32] = []
        h.moveToTrash(app.path, device: id.device, fileNumber: id.fileNumber, trashName: "iMovie.app") { c, _ in codes.append(c) }
        h.putBack(world.trash.appendingPathComponent("x.app").path, to: app.path, fileNumber: 1) { codes.append($0) }
        h.runTask(AdminTask.purge.rawValue) { c, _ in codes.append(c) }
        XCTAssertEqual(codes, Array(repeating: HelperRefusal.unknownPerson.rawValue, count: 3))
        XCTAssertTrue(world.exists(app))
        XCTAssertTrue(record.tasks.isEmpty)
    }

    func testTasksAreForAdministratorsAndKnownTasksOnly() throws {
        let standard = try HelperWorld(admin: false)
        defer { standard.remove() }
        var code: Int32 = -1, output = ""
        do {
            let (c, l, d) = connect(setup(mover: standard.mover))
            defer { c.invalidate(); l.invalidate(); _ = d }
            helper(c).runTask(AdminTask.purge.rawValue) { code = $0; output = $1 }
            XCTAssertEqual(code, HelperRefusal.notAdmin.rawValue)
            XCTAssertTrue(record.tasks.isEmpty, "a standard account runs nothing")
        }
        let (c, l, d) = connect(setup(mover: world.mover))
        defer { c.invalidate(); l.invalidate(); _ = d }
        let h = helper(c)
        h.runTask(99) { code = $0; output = $1 }
        XCTAssertEqual(code, HelperRefusal.unknownTask.rawValue)
        h.runTask(AdminTask.flushDNS.rawValue) { code = $0; output = $1 }
        XCTAssertEqual(code, HelperRefusal.none.rawValue)
        XCTAssertEqual(output, "output of flushDNS")
        XCTAssertEqual(record.tasks, [.flushDNS])

        let (c2, l2, d2) = connect(setup(mover: world.mover, taskWorks: false))
        defer { c2.invalidate(); l2.invalidate(); _ = d2 }
        helper(c2).runTask(AdminTask.purge.rawValue) { code = $0; output = $1 }
        XCTAssertEqual(code, HelperRefusal.failed.rawValue)
        XCTAssertEqual(output, "output of purge", "what the tool said comes back")
    }

    /// `version` says whether the helper serves this caller, so the app keeps the password paths for a standard
    /// account or a caller it doesn't know (deep-test E4).
    func testVersionSaysWhetherTheCallerIsServed() throws {
        let standard = try HelperWorld(admin: false)
        defer { standard.remove() }
        let cases: [(SafeMove?, HelperRefusal?, HelperRefusal)] = [
            (world.mover, nil, .none), (standard.mover, nil, .notAdmin), (nil, nil, .unknownPerson),
            (world.mover, .newerHelperSeen, .newerHelperSeen),
        ]
        for (mover, own, expected) in cases {
            let (c, l, d) = connect(setup(mover: mover, refusal: own))
            defer { c.invalidate(); l.invalidate(); _ = d }
            var version = 0, standing: Int32 = -1
            helper(c).version { version = $0; standing = $1 }
            XCTAssertEqual(version, helperProtocolVersion)
            XCTAssertEqual(standing, expected.rawValue, "\(expected)")
        }
    }

    /// `version` answers at once while a long task runs; it used to wait behind it, and the app took the silence for
    /// macOS having stopped the helper (deep-test E1).
    func testVersionDoesntWaitBehindALongTask() throws {
        let release = DispatchSemaphore(value: 0), started = DispatchSemaphore(value: 0), record = self.record
        let slow = HelperSetup(mover: { [world] _ in world!.mover }, runTask: { t in
            record.ran(t); started.signal(); release.wait(); return (true, "")
        }, refusal: nil, log: { _, _, _ in })
        let (c, l, d) = connect(slow)
        defer { release.signal(); c.invalidate(); l.invalidate(); _ = d }
        let taskDone = expectation(description: "task")
        (c.remoteObjectProxy as! DustbunnyHelperProtocol).runTask(AdminTask.purge.rawValue) { _, _ in taskDone.fulfill() }
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)

        let (c2, l2, d2) = connect(slow)
        defer { c2.invalidate(); l2.invalidate(); _ = d2 }
        let answered = expectation(description: "version")
        (c2.remoteObjectProxy as! DustbunnyHelperProtocol).version { _, _ in answered.fulfill() }
        wait(for: [answered], timeout: 3)
        release.signal()
        wait(for: [taskDone], timeout: 5)
    }

    /// The real setup never serves the system account, and finds the person's home in macOS's user database.
    func testTheSystemAccountIsNotAPerson() throws {
        XCTAssertNil(HelperSetup.standardPolicy(uid: 0, ownApp: HelperWorld.noApp))
        XCTAssertNil(HelperSetup.standardPolicy(uid: HelperWorld.personUID, ownApp: HelperWorld.noApp), "unknown user ID")
        let mine = try XCTUnwrap(HelperSetup.standardPolicy(uid: getuid(), ownApp: HelperWorld.noApp))
        XCTAssertEqual(mine.person.home.path, Person.realPath(NSHomeDirectory()))
        XCTAssertEqual(mine.applicationFolders.first?.path, "/Applications")
        XCTAssertEqual(mine.protectedOwner, 0)
        XCTAssertEqual(mine.trashOwner, getuid())
    }

    func testOwnAppIsTheAppAroundTheHelper() throws {
        let app = try world.app("Dustbunny.app")
        let helperPath = app.path + "/" + HelperNames.bundleProgram
        let id = try XCTUnwrap(world.id(app))
        XCTAssertEqual(HelperLocation.ownApp(executable: helperPath),
                       HelperPolicy.FileID(device: id.device, fileNumber: id.fileNumber))
        let notInAnApp = try world.app("Dustbunny.bundle").path + "/" + HelperNames.bundleProgram
        for wrong in [app.path + "/Contents/MacOS/Dustbunny", notInAnApp, "/usr/bin/true",
                      "Dustbunny.app/" + HelperNames.bundleProgram,
                      world.apps.appendingPathComponent("Gone.app").path + "/" + HelperNames.bundleProgram] {
            XCTAssertNil(HelperLocation.ownApp(executable: wrong), wrong)
        }
        XCTAssertNotNil(HelperLocation.ownExecutable())
    }

    /// The helper quits once nobody is connected and nothing is running, not while a request is under way.
    func testQuitsOnlyWhenIdle() {
        let quit = expectation(description: "idle")
        quit.assertForOverFulfill = true
        let activity = HelperActivity(grace: 0.05) { quit.fulfill() }
        activity.opened()
        activity.begin()
        activity.closed()
        let notYet = expectation(description: "not while busy")
        notYet.isInverted = true
        let early = HelperActivity(grace: 0.05) { notYet.fulfill() }
        early.opened(); early.begin(); early.closed()
        wait(for: [notYet], timeout: 0.3)
        activity.end()
        wait(for: [quit], timeout: 2)
        early.end() // let it go
    }
}
