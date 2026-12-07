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
    /// The item's file number once in the Trash, so Put back can tell it from a later item with the same name.
    /// Missing in older history.
    public var fileID: UInt64? = nil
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
    /// A finding inside another picked folder goes with that folder (see `withoutNested`); if the folder
    /// stays, it's listed as staying too. `progress` counts the items actually moved.
    /// `blockedBy` is asked again right before each move, so an app opened since the scan still stops it.
    /// `dependsOn` maps a finding's id to the id of the finding it belongs to (an app's data to the app):
    /// that one is moved first, and if it stays, so does everything that depends on it.
    /// `recorded` gets the session so far after every move, so History can be saved as it goes: a quit or
    /// crash halfway through still leaves a way to put back what already moved.
    public func clean(_ findings: [Finding], dependsOn: [String: String] = [:], sessionID: UUID = UUID(),
                      blockedBy: @Sendable (Finding) -> String? = { _ in nil },
                      recorded: @Sendable (CleanupSession) -> Void = { _ in },
                      progress: @Sendable (Int) -> Void = { _ in }) async -> CleanupSession {
        let started = Date()
        let nested = Cleaner.withoutNested(findings)
        let owners = Set(dependsOn.values)
        let outer = nested.filter { owners.contains($0.id) } + nested.filter { !owners.contains($0.id) }
        var records: [TrashRecord] = []
        var failures: [Failure] = []
        var stayed: Set<String> = []
        var movedIDs: Set<String> = []
        for (i, f) in outer.enumerated() {
            progress(i)
            if let owner = dependsOn[f.id], !movedIDs.contains(owner) {
                failures.append(Failure(title: f.title, path: f.url.path, reason: "Its app stayed, so this stayed too."))
                stayed.insert(PathGuard.resolveParent(f.url).path)
                continue
            }
            if let app = blockedBy(f) {
                failures.append(Failure(title: f.title, path: f.url.path, reason: "\(app) is open. Quit it and try again."))
                stayed.insert(PathGuard.resolveParent(f.url).path)
                continue
            }
            do {
                let target = try pathGuard.check(f.url)
                // Moving to the Trash keeps the file number, so read it before the move as well, in case the
                // Trash can't be read afterwards.
                let before = Cleaner.fileID(target.path)
                let landed = try await trasher.trash(target)
                records.append(TrashRecord(title: f.title, originalPath: target.path, trashedPath: landed?.path, bytes: f.bytes,
                                           fileID: landed.flatMap { Cleaner.fileID($0.path) } ?? before))
                movedIDs.insert(f.id)
                recorded(CleanupSession(id: sessionID, date: started, records: records, failures: failures, restored: false))
            } catch {
                failures.append(Failure(title: f.title, path: f.url.path, reason: Cleaner.explain(error)))
                // Already gone: so is everything inside it.
                if error as? GuardError != .missing { stayed.insert(PathGuard.resolveParent(f.url).path) }
            }
        }
        if outer.count < findings.count, !stayed.isEmpty {
            let moved = Set(outer.map(\.id))
            for f in findings where !moved.contains(f.id) {
                let parent = PathGuard.resolveParent(f.url).deletingLastPathComponent().path
                if Cleaner.isGone(parent, in: stayed) {
                    failures.append(Failure(title: f.title, path: f.url.path, reason: "The folder it's in stayed, so it stayed too."))
                }
            }
        }
        progress(outer.count)
        return CleanupSession(id: sessionID, date: started, records: records, failures: failures, restored: false)
    }

    /// The picks to clean: only those the confirm showed. Anything picked while it was open (a scan that
    /// finished, a click elsewhere) waits for the next confirm.
    public static func confirmed(_ picked: [Finding], shown: Set<String>) -> [Finding] {
        picked.filter { shown.contains($0.id) }
    }

    /// Drops picks that sit inside another pick: moving the folder takes them along, and moving them
    /// first would count their bytes twice and break Put back for the folder.
    public static func withoutNested(_ findings: [Finding]) -> [Finding] {
        let paths = findings.map { PathGuard.resolveParent($0.url).path }
        let all = Set(paths)
        return zip(findings, paths).filter { _, p in !isGone((p as NSString).deletingLastPathComponent, in: all) }.map(\.0)
    }

    /// What picking `findings` frees: an item inside another picked folder counts once, with the folder.
    /// Compares the paths as picked (no disk access), so it's cheap enough for every redraw.
    public static func totalBytes(_ findings: [Finding]) -> Int64 {
        let ids = Set(findings.map(\.id))
        return findings.filter { !isGone(($0.id as NSString).deletingLastPathComponent, in: ids) }.reduce(0) { $0 + $1.bytes }
    }

    /// True if `path` is one of `gone` or sits inside one of them.
    public static func isGone(_ path: String, in gone: Set<String>) -> Bool {
        var p = path
        while p.count > 1 {
            if gone.contains(p) { return true }
            p = (p as NSString).deletingLastPathComponent
        }
        return false
    }

    /// Puts everything from a session back where it was. Skips anything whose original spot is taken.
    /// Only moves items that sit directly in one of `trashFolders`, back to places `pathGuard` allows.
    public static func restore(_ session: CleanupSession, trashFolders: [URL], pathGuard: PathGuard) -> (restored: Int, failures: [Failure]) {
        let fm = FileManager.default
        let trashes = Set(trashFolders.map { PathGuard.resolve($0).path })
        var count = 0
        var failures: [Failure] = []
        for r in session.records {
            guard let trashed = r.trashedPath else {
                failures.append(Failure(title: r.title, path: r.originalPath, reason: "Dustbunny doesn't know where it went. Look in the Trash."))
                continue
            }
            let from = PathGuard.resolveParent(URL(fileURLWithPath: trashed))
            let to = URL(fileURLWithPath: r.originalPath)
            guard trashes.contains(from.deletingLastPathComponent().path) else {
                failures.append(Failure(title: r.title, path: r.originalPath, reason: "It isn't in the Trash, so Dustbunny left it alone."))
                continue
            }
            // Same item only if its file ID still matches. Old history has no ID, so it can't be told apart from
            // a later item that took the same name in the Trash; leave those for the user to drag back.
            guard let id = r.fileID else {
                failures.append(Failure(title: r.title, path: r.originalPath,
                                        reason: "Dustbunny can't be sure it's the same item. Look in the Trash and drag it back."))
                continue
            }
            if let now = Cleaner.fileID(from.path), now != id {
                failures.append(Failure(title: r.title, path: r.originalPath, reason: "Something else in the Trash has its name now. Look in the Trash."))
                continue
            }
            do { try pathGuard.checkDestination(to) } catch {
                failures.append(Failure(title: r.title, path: r.originalPath, reason: Cleaner.explain(error)))
                continue
            }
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

    /// The file number of the item at `path` itself (not a symlink's target).
    static func fileID(_ path: String) -> UInt64? {
        var st = stat()
        return lstat(path, &st) == 0 ? UInt64(st.st_ino) : nil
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
        if let sessions = try? d.decode([CleanupSession].self, from: data) { return sessions }
        // Unreadable (damaged, or from a newer version): keep it aside so the next save doesn't wipe it.
        let aside = file.deletingLastPathComponent().appendingPathComponent("history-unreadable-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: file, to: aside)
        return []
    }

    /// Keeps the latest 50 sessions, and any older one whose items are still in the Trash, so Put back
    /// never disappears while there's something to put back. Returns false if it couldn't be written.
    @discardableResult
    public func save(_ sessions: [CleanupSession]) -> Bool {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted]
        let fm = FileManager.default
        let kept = sessions.enumerated().filter { i, s in
            i < 50 || (!s.restored && s.records.contains { $0.trashedPath.map(fm.fileExists(atPath:)) == true })
        }.map(\.element)
        guard let data = try? e.encode(Array(kept.prefix(500))) else { return false }
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: file, options: .atomic)) != nil
    }
}
