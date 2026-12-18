import Foundation
import DustbunnyCore

/// What the helper needs from the Mac, passed in so tests can hand it a made-up one (they don't run as root, and
/// must never judge the real home, move real files or run real Maintenance tasks).
public struct HelperSetup: Sendable {
    /// The mover for the person with this user ID, or nil when the helper can't tell who that is.
    public var mover: @Sendable (uid_t) -> SafeMove?
    /// Runs one of the fixed tasks.
    public var runTask: @Sendable (AdminTask) -> (ok: Bool, output: String)
    /// Set when this helper must refuse everything (an older helper after a newer one ran, or an unsafe record).
    public var refusal: HelperRefusal?
    /// Every request: what it was, the caller's user ID and the result. Never paths.
    public var log: @Sendable (_ request: String, _ uid: uid_t, _ result: HelperRefusal) -> Void

    public init(mover: @escaping @Sendable (uid_t) -> SafeMove?,
                runTask: @escaping @Sendable (AdminTask) -> (ok: Bool, output: String),
                refusal: HelperRefusal?,
                log: @escaping @Sendable (String, uid_t, HelperRefusal) -> Void) {
        self.mover = mover
        self.runTask = runTask
        self.refusal = refusal
        self.log = log
    }

    /// The real Mac: the person from macOS's user database (never the system account), `/Applications` and their own
    /// `~/Applications`, the app the helper sits in, and the real tasks.
    public static func standard(ownApp: HelperPolicy.FileID, refusal: HelperRefusal?,
                                log: @escaping @Sendable (String, uid_t, HelperRefusal) -> Void) -> HelperSetup {
        HelperSetup(mover: { uid in
            guard let policy = standardPolicy(uid: uid, ownApp: ownApp) else { return nil }
            return SafeMove(policy: policy)
        }, runTask: { $0.run() }, refusal: refusal, log: log)
    }

    /// The policy for a caller, or nil for the system account and for user IDs macOS doesn't know. Dustbunny never
    /// runs as root, so a root caller is something else.
    public static func standardPolicy(uid: uid_t, ownApp: HelperPolicy.FileID) -> HelperPolicy? {
        guard uid != 0, let person = Person.lookup(uid: uid) else { return nil }
        let folders = ([Person.realPath("/Applications"), ownApplications(home: person.home.path)].compactMap { $0 })
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        return HelperPolicy(person: person, applicationFolders: folders, ownApp: ownApp)
    }

    /// The person's own Applications folder, only when it's a real folder at exactly `home/Applications`. The person
    /// owns it, so it could be a link to a folder only the system account can change; following it would make that
    /// folder an Applications folder for the helper (security review, 2026-12-18). Opened without following links
    /// and spelled by macOS, so a link anywhere on the way leaves it out.
    static func ownApplications(home: String) -> String? {
        let wanted = home + "/Applications"
        let fd = open(wanted, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        return SafeMove.path(of: fd) == wanted ? wanted : nil
    }
}

/// The helper's answers to one connection, for the person on the other end. Their user ID comes from the
/// connection, never from a message. Requests from all connections run one at a time.
public final class HelperService: NSObject, DustbunnyHelperProtocol, @unchecked Sendable {
    let uid: uid_t
    let setup: HelperSetup
    let activity: HelperActivity
    private static let requests = DispatchQueue(label: HelperNames.label + ".requests")

    public init(uid: uid_t, setup: HelperSetup, activity: HelperActivity) {
        self.uid = uid
        self.setup = setup
        self.activity = activity
    }

    /// Runs one request, counted as activity, and logs its result. Requests that change something run one at a
    /// time; `inTurn: false` is for those that only read, so they never wait behind a long task.
    private func serve<T>(_ name: String, inTurn: Bool = true, _ work: () -> (HelperRefusal, T)) -> (HelperRefusal, T) {
        activity.begin()
        defer { activity.end() }
        let (result, value) = inTurn ? HelperService.requests.sync(execute: work) : work()
        setup.log(name, uid, result)
        return (result, value)
    }

    /// The protocol version, and whether the helper serves this caller: its own refusal, or the caller's (not an
    /// administrator, not a known person). The app then keeps its password paths for a caller it won't serve.
    public func version(withReply reply: @escaping (Int, Int32) -> Void) {
        let (standing, _) = serve("version", inTurn: false) { () -> (HelperRefusal, Void) in
            if let refusal = setup.refusal { return (refusal, ()) }
            guard let mover = setup.mover(uid) else { return (.unknownPerson, ()) }
            return (mover.policy.person.isAdmin ? .none : .notAdmin, ())
        }
        reply(helperProtocolVersion, standing.rawValue)
    }

    public func moveToTrash(_ path: String, device: Int64, fileNumber: UInt64, trashName: String,
                            withReply reply: @escaping (Int32, String?) -> Void) {
        let (result, landed) = serve("moveToTrash") { () -> (HelperRefusal, String?) in
            if let refusal = setup.refusal { return (refusal, nil) }
            guard let mover = setup.mover(uid) else { return (.unknownPerson, nil) }
            switch mover.toTrash(path, device: device, fileNumber: fileNumber, trashName: trashName) {
            case .success(let url): return (.none, url.path)
            case .failure(let refusal): return (refusal, nil)
            }
        }
        reply(result.rawValue, landed)
    }

    public func putBack(_ trashedPath: String, to originalPath: String, fileNumber: UInt64,
                        withReply reply: @escaping (Int32) -> Void) {
        let (result, _) = serve("putBack") { () -> (HelperRefusal, Void) in
            if let refusal = setup.refusal { return (refusal, ()) }
            guard let mover = setup.mover(uid) else { return (.unknownPerson, ()) }
            return (mover.putBack(trashedPath, to: originalPath, fileNumber: fileNumber) ?? .none, ())
        }
        reply(result.rawValue)
    }

    public func runTask(_ task: Int32, withReply reply: @escaping (Int32, String) -> Void) {
        let (result, output) = serve("runTask \(task)") { () -> (HelperRefusal, String) in
            if let refusal = setup.refusal { return (refusal, "") }
            guard let mover = setup.mover(uid) else { return (.unknownPerson, "") }
            // The same rule as moving: the approval covers the whole Mac, so only an administrator may use it.
            guard mover.policy.person.isAdmin else { return (.notAdmin, "") }
            guard let known = AdminTask(rawValue: task) else { return (.unknownTask, "") }
            let run = setup.runTask(known)
            return (run.ok ? .none : .failed, run.output)
        }
        reply(result.rawValue, output)
    }
}

/// Counts open connections and requests in flight, and calls `idle` once both have been zero for `grace` seconds,
/// so the helper quits when nobody needs it and launchd starts it afresh next time.
public final class HelperActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var connections = 0, requests = 0, generation = 0
    private let grace: TimeInterval
    private let idle: @Sendable () -> Void

    public init(grace: TimeInterval, idle: @escaping @Sendable () -> Void) {
        self.grace = grace
        self.idle = idle
    }

    public func opened() { change { $0.connections += 1 } }
    public func closed() { change { $0.connections -= 1 } }
    func begin() { change { $0.requests += 1 } }
    func end() { change { $0.requests -= 1 } }

    private func change(_ update: (HelperActivity) -> Void) {
        let quiet: Int? = lock.withLock {
            update(self)
            generation += 1
            return connections == 0 && requests == 0 ? generation : nil
        }
        guard let quiet else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [self] in
            // Quits under the lock, so a connection that arrives meanwhile waits for the exit instead of being
            // accepted and then cut mid-request.
            lock.withLock { if generation == quiet && connections == 0 && requests == 0 { idle() } }
        }
    }
}

/// Accepts connections (the listener checks the caller's signature first) and gives each its own `HelperService`.
public final class HelperListenerDelegate: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    let setup: HelperSetup
    let activity: HelperActivity

    public init(setup: HelperSetup, activity: HelperActivity) {
        self.setup = setup
        self.activity = activity
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let activity = self.activity
        activity.opened()
        connection.invalidationHandler = { activity.closed() }
        connection.exportedInterface = NSXPCInterface(with: DustbunnyHelperProtocol.self)
        connection.exportedObject = HelperService(uid: connection.effectiveUserIdentifier, setup: setup,
                                                  activity: activity)
        connection.resume()
        return true
    }
}

/// Where the helper sits: `<app>.app/Contents/Helpers/Dustbunny`. Its app is the one Dustbunny it never removes.
public enum HelperLocation {
    /// The app around the helper at `executable` (a real path), by device and file number; nil if it isn't in an app.
    public static func ownApp(executable: String) -> HelperPolicy.FileID? {
        let suffix = "/" + HelperNames.bundleProgram
        guard executable.hasPrefix("/"), executable.hasSuffix(suffix) else { return nil }
        let app = String(executable.dropLast(suffix.count))
        guard app.lowercased().hasSuffix(".app") else { return nil }
        var st = stat()
        guard lstat(app, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return nil }
        return HelperPolicy.FileID(st)
    }

    /// This program's own path, links resolved.
    public static func ownExecutable() -> String? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size) + 1)
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        return Person.realPath(String(cString: buffer))
    }
}
