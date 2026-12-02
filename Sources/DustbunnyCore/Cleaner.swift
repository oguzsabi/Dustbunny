import Foundation

/// Moves things to the Trash. Returns where the item ended up, if known.
public protocol Trasher: Sendable {
    func trash(_ url: URL) async throws -> URL?
}

public struct FileManagerTrasher: Trasher {
    public init() {}
    public func trash(_ url: URL) async throws -> URL? {
        var out: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &out)
        return out as URL?
    }
}

public struct TrashRecord: Codable, Hashable, Sendable {
    public let title: String
    public let originalPath: String
    public let trashedPath: String?
    public let bytes: Int64
}

public struct Failure: Codable, Hashable, Sendable {
    public let title: String
    public let path: String
    public let reason: String
}

public struct CleanupSession: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let date: Date
    public var records: [TrashRecord]
    public var failures: [Failure]
    public var restored: Bool

    public var bytes: Int64 { records.reduce(0) { $0 + $1.bytes } }
}

public struct Cleaner: Sendable {
    public let pathGuard: PathGuard
    public let trasher: Trasher

    public init(pathGuard: PathGuard, trasher: Trasher = FileManagerTrasher()) {
        self.pathGuard = pathGuard
        self.trasher = trasher
    }

    /// Moves each finding to the Trash. Nothing is deleted.
    /// `blockedBy` is asked again right before each move, so an app opened since the scan still stops it.
    public func clean(_ findings: [Finding], blockedBy: @Sendable (Finding) -> String? = { _ in nil },
                      progress: @Sendable (Int) -> Void = { _ in }) async -> CleanupSession {
        var records: [TrashRecord] = []
        var failures: [Failure] = []
        for (i, f) in findings.enumerated() {
            progress(i)
            if let app = blockedBy(f) {
                failures.append(Failure(title: f.title, path: f.url.path, reason: "\(app) is open. Quit it and try again."))
                continue
            }
            do {
                let target = try pathGuard.check(f.url)
                let landed = try await trasher.trash(target)
                records.append(TrashRecord(title: f.title, originalPath: target.path, trashedPath: landed?.path, bytes: f.bytes))
            } catch {
                failures.append(Failure(title: f.title, path: f.url.path, reason: Cleaner.explain(error)))
            }
        }
        progress(findings.count)
        return CleanupSession(id: UUID(), date: Date(), records: records, failures: failures, restored: false)
    }

    /// Puts everything from a session back where it was. Skips anything whose original spot is taken.
    public static func restore(_ session: CleanupSession) -> (restored: Int, failures: [Failure]) {
        let fm = FileManager.default
        var count = 0
        var failures: [Failure] = []
        for r in session.records {
            guard let trashed = r.trashedPath else {
                failures.append(Failure(title: r.title, path: r.originalPath, reason: "Dustbunny doesn't know where it went. Look in the Trash."))
                continue
            }
            let from = URL(fileURLWithPath: trashed)
            let to = URL(fileURLWithPath: r.originalPath)
            if fm.fileExists(atPath: to.path) {
                failures.append(Failure(title: r.title, path: r.originalPath, reason: "Something new is already there, so it was left in the Trash."))
                continue
            }
            do {
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: from, to: to)
                count += 1
            } catch {
                let reason = fm.fileExists(atPath: from.path)
                    ? Cleaner.explain(error)
                    : "It's no longer in the Trash (the Trash was probably emptied)."
                failures.append(Failure(title: r.title, path: r.originalPath, reason: reason))
            }
        }
        return (count, failures)
    }

    /// The session after a restore: only the items that are still in the Trash, so they can be tried again.
    public static func remaining(_ session: CleanupSession, failures: [Failure]) -> CleanupSession {
        var s = session
        if failures.isEmpty {
            s.restored = true
            return s
        }
        let left = Set(failures.map(\.path))
        s.records = s.records.filter { left.contains($0.originalPath) }
        s.restored = s.records.isEmpty
        return s
    }

    static func explain(_ error: Error) -> String {
        if let g = error as? GuardError { return g.errorDescription ?? "Not allowed." }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && (ns.code == NSFileWriteNoPermissionError || ns.code == NSFileReadNoPermissionError) {
            return "macOS didn't allow it. Drag it to the Trash in Finder instead."
        }
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileNoSuchFileError { return "It's already gone." }
        return ns.localizedDescription
    }
}

/// Keeps past cleanups so they can be put back.
public struct HistoryStore: Sendable {
    public let file: URL

    public init(directory: URL) {
        self.file = directory.appendingPathComponent("history.json")
    }

    public static var standard: HistoryStore {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Dustbunny")
        return HistoryStore(directory: dir)
    }

    public func load() -> [CleanupSession] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode([CleanupSession].self, from: data)) ?? []
    }

    public func save(_ sessions: [CleanupSession]) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted]
        guard let data = try? e.encode(Array(sessions.prefix(50))) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
