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

/// Puts one item from the Trash back where it was. Every check in `Cleaner.restore` runs before it's asked.
public protocol PutBackMover: Sendable {
    func putBack(_ from: URL, to: URL, fileID: UInt64) async throws
}

/// Put back as the person: makes the folder if it's gone, then moves the item.
public struct FileManagerPutBack: PutBackMover {
    public init() {}
    public func putBack(_ from: URL, to: URL, fileID: UInt64) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: from, to: to)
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
    /// Stayed because its app was open: quitting it and trying again can work. Missing in older history.
    public var appWasOpen: Bool? = nil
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
    /// A find that stands for many files (`Finding.files`) is moved file by file, each checked like any other.
    public func clean(_ findings: [Finding], dependsOn: [String: String] = [:], sessionID: UUID = UUID(),
                      blockedBy: @Sendable (Finding) -> String? = { _ in nil },
                      recorded: @Sendable (CleanupSession) -> Void = { _ in },
                      progress: @Sendable (Int) -> Void = { _ in }) async -> CleanupSession {
        let started = Date()
        let findings = findings.flatMap(\.each)
        // A database's companion files go with it (see `companions`), so a companion picked on its own
        // waits for its database instead of being moved twice.
        let pickedPaths = Set(findings.map { PathGuard.resolveParent($0.url).path })
        let nested = Cleaner.withoutNested(findings).filter { f in
            guard let main = Cleaner.mainFile(ofCompanion: PathGuard.resolveParent(f.url).path) else { return true }
            return !pickedPaths.contains(main)
        }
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
                failures.append(Failure(title: f.title, path: f.url.path, reason: "\(app) is open. Quit it and try again.",
                                        appWasOpen: true))
                stayed.insert(PathGuard.resolveParent(f.url).path)
                continue
            }
            do {
                let target = try pathGuard.check(f.url)
                let isFile = Cleaner.isRegularFile(target.path)
                switch try await move(target, title: f.title, bytes: f.bytes) {
                case .moved(let record):
                    records.append(record)
                    movedIDs.insert(f.id)
                case .swapped(let record, let reason):
                    if let record { records.append(record) }
                    failures.append(Failure(title: f.title, path: f.url.path, reason: reason))
                    stayed.insert(PathGuard.resolveParent(f.url).path)
                    continue
                }
                // A database's journal files are moved with it: left behind, they could be replayed into the
                // fresh database the app makes next.
                if isFile {
                    for companion in Cleaner.companions(of: target) {
                        let title = "\(f.title) (\(companion.lastPathComponent.dropFirst(target.lastPathComponent.count)))"
                        do {
                            let c = try pathGuard.check(companion)
                            switch try await move(c, title: title, bytes: DiskSize.allocated(c)) {
                            case .moved(let record): records.append(record)
                            case .swapped(let record, let reason):
                                if let record { records.append(record) }
                                failures.append(Failure(title: title, path: companion.path, reason: reason))
                            }
                        } catch {
                            failures.append(Failure(title: title, path: companion.path, reason: Cleaner.explain(error)))
                        }
                    }
                }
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

    enum Moved {
        case moved(TrashRecord)
        /// Something else was moved than what the guard checked (a folder above it was swapped for a link in
        /// between). It's put back; the record is there only if that failed, so History can still find it.
        case swapped(TrashRecord?, String)
    }

    /// Moves one checked item to the Trash and records it. The file number is read before the move (a move
    /// keeps it, and the Trash may not be readable afterwards) and compared with what landed.
    private func move(_ target: URL, title: String, bytes: Int64) async throws -> Moved {
        let before = Cleaner.fileID(target.path)
        let landed = try await trasher.trash(target)
        let after = landed.flatMap { Cleaner.fileID($0.path) }
        if let before, let after, let landed, before != after {
            do {
                try FileManager.default.moveItem(at: landed, to: target)
                return .swapped(nil, "It changed while it was being moved, so it was put back.")
            } catch {
                return .swapped(TrashRecord(title: title, originalPath: target.path, trashedPath: landed.path, bytes: bytes, fileID: after),
                                "It changed while it was being moved. Look for it in the Trash.")
            }
        }
        return .moved(TrashRecord(title: title, originalPath: target.path, trashedPath: landed?.path, bytes: bytes,
                                  fileID: after ?? before))
    }

    /// Files SQLite keeps next to a database. Moving the database without them leaves a journal that
    /// doesn't belong to anything, or that the app replays into its next database.
    static let companionSuffixes = ["-wal", "-shm", "-journal"]

    /// The companion files of `file` that exist.
    static func companions(of file: URL) -> [URL] {
        companionSuffixes.map { URL(fileURLWithPath: file.path + $0) }.filter {
            var st = stat()
            return lstat($0.path, &st) == 0
        }
    }

    /// The database a companion file belongs to, or nil if `path` isn't one.
    static func mainFile(ofCompanion path: String) -> String? {
        guard let s = companionSuffixes.first(where: { path.hasSuffix($0) }) else { return nil }
        return String(path.dropLast(s.count))
    }

    static func isRegularFile(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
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

    /// Where Put back looks for a session's items: the Trash in home, plus the one macOS uses for each item's
    /// original folder (iCloud-synced folders and other volumes have their own). macOS answers only for a folder that
    /// exists, so if the original folder is gone too, it's asked about the nearest one above that's still there.
    public static func trashFolders(for session: CleanupSession, home: URL) -> [URL] {
        let fm = FileManager.default
        // Each folder once: thousands of items can come from one.
        return [home.appendingPathComponent(".Trash")] + Set(session.records.map { ($0.originalPath as NSString).deletingLastPathComponent }).compactMap {
            // Standardized first: walking up a path that still holds ".." never reaches "/".
            var folder = URL(fileURLWithPath: $0).standardizedFileURL
            while !fm.fileExists(atPath: folder.path), folder.path != "/" { folder.deleteLastPathComponent() }
            return try? fm.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: folder, create: false)
        }
    }

    /// Puts everything from a session back where it was. Skips anything whose original spot is taken.
    /// Only moves items that sit directly in one of `trashFolders`, back to places `pathGuard` allows. `mover` does
    /// the move itself, after every check.
    public static func restore(_ session: CleanupSession, trashFolders: [URL], pathGuard: PathGuard,
                               mover: any PutBackMover = FileManagerPutBack()) async -> (restored: Int, failures: [Failure]) {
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
                try await mover.putBack(from, to: to, fileID: id)
                count += 1
            } catch {
                // A file error with the item gone from the Trash: it was emptied. Any other error (the root helper's)
                // says itself what happened.
                let reason = fm.fileExists(atPath: from.path) || (error as NSError).domain != NSCocoaErrorDomain
                    ? Cleaner.explainRestore(error)
                    : "It's no longer in the Trash (the Trash was probably emptied)."
                failures.append(Failure(title: r.title, path: r.originalPath, reason: reason))
            }
        }
        return (count, failures)
    }

    /// Where a cleaned item stands for Put back.
    public enum PutBackState: Sendable, Equatable {
        /// In the Trash, as far as Dustbunny can tell: Put back can try.
        case inTrash
        /// Not where it landed any more: the Trash was emptied (or its drive's Trash folder is gone), it was
        /// taken out of the Trash another way, or another item has its name there now.
        case notInTrash
        /// Dustbunny never knew where it landed, or something is there but it never knew which file it moved, so
        /// Put back can't take it (as `restore` refuses those), but it may be in the Trash for the person to drag back.
        case unknown
    }

    /// Where `r` stands for Put back. "Not in the Trash" only when that's certain: a Trash that can't be
    /// looked into, as without Full Disk Access, counts as holding it, so Put back is never hidden by mistake.
    /// Not saved: an unplugged drive's Trash comes back with the drive.
    /// History from before 2.0.1 has no file numbers; with nothing left where the item landed, none is needed.
    public static func putBackState(_ r: TrashRecord) -> PutBackState {
        guard let trashed = r.trashedPath else { return .unknown }
        var st = stat()
        let found = lstat(trashed, &st) == 0
        if !found && (errno == ENOENT || errno == ENOTDIR) { return .notInTrash }
        guard let id = r.fileID else { return .unknown }
        return !found || UInt64(st.st_ino) == id ? .inTrash : .notInTrash
    }

    /// How many of a session's items Put back could still find.
    public static func puttableBack(_ session: CleanupSession) -> Int {
        session.restored ? 0 : session.records.filter { putBackState($0) == .inTrash }.count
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

    /// Why Put back failed. Not `explain`: its advice is about moving to the Trash.
    static func explainRestore(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && (ns.code == NSFileWriteNoPermissionError || ns.code == NSFileReadNoPermissionError) {
            return "macOS didn't allow putting it back there. Select it in Finder's Trash and choose Put Back."
        }
        return explain(error)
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

/// Saves History while a clean runs: after every move, as long as that's quick. In a clean of thousands of items the
/// file grows to megabytes, and writing it after each move would take hours; then it's written so often that saving
/// takes about a tenth of the time. A quit or crash in between leaves the last few seconds' items in the Trash without
/// a line in History. Whoever cleans saves once more at the end.
public final class HistoryProgress: @unchecked Sendable {
    private let store: HistoryStore
    private let before: [CleanupSession]
    private let clock: @Sendable () -> TimeInterval
    /// A save this quick is made after every move.
    static let quick: TimeInterval = 0.01
    private let lock = NSLock()
    private var ended: TimeInterval = 0
    private var took: TimeInterval = 0

    public init(store: HistoryStore, before: [CleanupSession],
                clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.store = store
        self.before = before
        self.clock = clock
    }

    public func save(_ session: CleanupSession) {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        guard took <= Self.quick || now - ended >= took * 10 else { return }
        store.save([session] + before)
        ended = clock()
        took = ended - now
    }
}
