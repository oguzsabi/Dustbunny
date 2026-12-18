import Foundation
import DustbunnyCore
import DustbunnyHelperKit

/// One request to the root helper, over a connection held to the helper's signature (Developer ID, same team as
/// this app). Nil when it doesn't answer in time, can't be reached, or this copy isn't signed for it.
enum HelperClient {
    /// What the helper must be signed with: built from this app's own team, once (it can't change while running).
    private static let helperRequirement: String? = OwnSignature.teamID().flatMap(SigningRequirement.helper(teamID:))

    static func call<T: Sendable>(timeout: TimeInterval,
                                  _ body: @escaping @Sendable (DustbunnyHelperProtocol, @escaping @Sendable (T) -> Void) -> Void) async -> T? {
        guard let requirement = helperRequirement else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let connection = NSXPCConnection(machServiceName: HelperNames.label, options: .privileged)
            let once = Once(continuation, connection: connection)
            connection.remoteObjectInterface = NSXPCInterface(with: DustbunnyHelperProtocol.self)
            connection.setCodeSigningRequirement(requirement)
            connection.invalidationHandler = { once.finish(nil) }
            connection.interruptionHandler = { once.finish(nil) }
            connection.resume()
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in once.finish(nil) }
            guard let helper = proxy as? DustbunnyHelperProtocol else { return once.finish(nil) }
            body(helper) { once.finish($0) }
            once.timeLimit(timeout)
        }
    }

    /// Moves the item to the person's Trash: the refusal code and where it landed, or nil without an answer.
    @Sendable static func moveToTrash(_ target: SafeMove.Target, trashName: String) async -> (Int32, String?)? {
        await call(timeout: 60) { helper, done in
            helper.moveToTrash(target.path, device: target.device, fileNumber: target.fileNumber,
                               trashName: trashName) { code, landed in done((code, landed)) }
        }
    }

    /// Puts the item back: the refusal code, or nil without an answer.
    @Sendable static func putBack(_ trashed: String, to original: String, fileNumber: UInt64) async -> Int32? {
        await call(timeout: 60) { helper, done in
            helper.putBack(trashed, to: original, fileNumber: fileNumber) { done($0) }
        }
    }

    /// Runs one of the fixed Maintenance tasks: the refusal code and what the tools printed, or nil without an
    /// answer. Rebuilding Spotlight's index or freeing memory can take a while.
    @Sendable static func runTask(_ task: AdminTask) async -> (Int32, String)? {
        await call(timeout: 180) { helper, done in
            helper.runTask(task.rawValue) { code, output in done((code, output)) }
        }
    }

    /// Resumes the continuation the first time only, then closes the connection.
    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T?, Never>?
        private let connection: NSXPCConnection

        init(_ continuation: CheckedContinuation<T?, Never>, connection: NSXPCConnection) {
            self.continuation = continuation
            self.connection = connection
        }

        private var timer: DispatchWorkItem?

        /// Gives up after `seconds`; cancelled by the answer, so nothing holds the connection after it.
        func timeLimit(_ seconds: TimeInterval) {
            let item = DispatchWorkItem { [weak self] in self?.finish(nil) }
            let armed: Bool = lock.withLock {
                guard continuation != nil else { return false }
                timer = item
                return true
            }
            if armed { DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: item) }
        }

        func finish(_ value: T?) {
            let (c, t): (CheckedContinuation<T?, Never>?, DispatchWorkItem?) = lock.withLock {
                defer { continuation = nil; timer = nil }
                return (continuation, timer)
            }
            t?.cancel()
            guard let c else { return }
            c.resume(returning: value)
            connection.invalidate()
        }
    }
}

/// Which way an item macOS protects goes: the helper's checks, run first in the app as the person.
enum HelperRoute {
    /// What to send the helper for `url`, or nil when the helper would refuse it anyway (then Finder asks, as
    /// before). Says nothing about whether the helper is on.
    static func target(_ url: URL) -> SafeMove.Target? {
        var own = stat()
        guard lstat(Bundle.main.bundlePath, &own) == 0,
              let policy = HelperSetup.standardPolicy(uid: getuid(), ownApp: HelperPolicy.FileID(own)) else { return nil }
        return try? SafeMove(policy: policy).wouldMove(PathGuard.resolveParent(url)).get()
    }
}

/// Moves the one protected item through the root helper. Once the request is sent there is no other way: if the
/// helper doesn't answer, Dustbunny looks for the item by its file number and says what it found, never asking
/// Finder by itself (that would move it a second way while the first may still be under way).
struct HelperTrasher: Trasher {
    enum Failed: LocalizedError, Equatable {
        case refused(HelperRefusal)
        /// No answer, and the item is still where it was.
        case noAnswerStillThere
        /// No answer, and the item is neither where it was nor in the Trash.
        case noAnswerNotFound

        var errorDescription: String? {
            switch self {
            case .refused(let r): return r.explanation
            case .noAnswerStillThere:
                return "Dustbunny's helper didn't answer, and it's still where it was. Try again, or drag it to the Trash in Finder."
            case .noAnswerNotFound:
                return "Dustbunny's helper didn't answer, and it's no longer where it was. Look in the Trash."
            }
        }
    }

    let target: SafeMove.Target
    /// The person's Trash, where the helper puts things.
    let trashFolder: URL
    var send: @Sendable (SafeMove.Target, String) async -> (Int32, String?)? = HelperClient.moveToTrash

    func trash(_ url: URL) async throws -> URL? {
        let name = URL(fileURLWithPath: target.path).lastPathComponent
        guard let (code, landed) = await send(target, name) else {
            if MoveCheck.fileNumber(URL(fileURLWithPath: target.path)) == target.fileNumber {
                throw Failed.noAnswerStillThere
            }
            if let found = MoveCheck.landed(fileID: target.fileNumber, in: trashFolder) { return found }
            throw Failed.noAnswerNotFound
        }
        let refusal = HelperRefusal(code: code)
        guard refusal == .none, let landed else { throw Failed.refused(refusal == .none ? .failed : refusal) }
        return URL(fileURLWithPath: landed)
    }
}

/// Put back: items that belong to macOS's system account go through the helper when it's on; everything else,
/// and those too when it's off, move as the person, as before.
struct HelperPutBack: PutBackMover {
    enum Failed: LocalizedError, Equatable {
        case refused(HelperRefusal)
        /// The helper is off, and the person can't move it themself.
        case needsHelper
        case noAnswerStillInTrash
        case noAnswerNotFound

        var errorDescription: String? {
            switch self {
            case .refused(let r): return r.explanation
            case .needsHelper:
                return "macOS protects it, so putting it back needs Dustbunny's helper: turn on “Remove protected items without a password” in Settings. Or drag it back from the Trash in Finder, which asks for your password."
            case .noAnswerStillInTrash: return "Dustbunny's helper didn't answer, so it's still in the Trash. Try again."
            case .noAnswerNotFound: return "Dustbunny's helper didn't answer, and it's no longer in the Trash. Look where it was."
            }
        }
    }

    /// The helper is on (checked just before Put back).
    let helperOn: Bool
    var owner: @Sendable (URL) -> uid_t? = HelperPutBack.owner

    /// Who owns the item (not following a link), or nil if it can't be read.
    @Sendable static func owner(_ url: URL) -> uid_t? {
        var st = stat()
        return lstat(url.path, &st) == 0 ? st.st_uid : nil
    }
    var send: @Sendable (String, String, UInt64) async -> Int32? = HelperClient.putBack
    var usual: any PutBackMover = FileManagerPutBack()

    func putBack(_ from: URL, to: URL, fileID: UInt64) async throws {
        guard owner(from) == 0 else { return try await usual.putBack(from, to: to, fileID: fileID) }
        guard helperOn else {
            do { return try await usual.putBack(from, to: to, fileID: fileID) } catch {
                let ns = error as NSError
                guard ns.domain == NSCocoaErrorDomain,
                      ns.code == NSFileWriteNoPermissionError || ns.code == NSFileReadNoPermissionError else { throw error }
                throw Failed.needsHelper
            }
        }
        // The helper takes paths spelled as macOS names their folders, and never makes a folder.
        guard let folder = Person.realPath(to.deletingLastPathComponent().path) else {
            throw Failed.refused(.destinationFolderMissing)
        }
        let destination = folder + "/" + to.lastPathComponent
        guard let code = await send(from.path, destination, fileID) else {
            if MoveCheck.fileNumber(URL(fileURLWithPath: destination)) == fileID { return }
            if MoveCheck.fileNumber(from) == fileID { throw Failed.noAnswerStillInTrash }
            throw Failed.noAnswerNotFound
        }
        let refusal = HelperRefusal(code: code)
        if refusal != .none { throw Failed.refused(refusal) }
    }
}
