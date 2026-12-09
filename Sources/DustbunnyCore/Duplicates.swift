import Foundation
import CryptoKit

/// Files where one copy should stay: exact duplicates, or photos that look alike.
public struct CopyGroup: Identifiable, Sendable, Hashable {
    public let files: [URL]
    /// Size of each file, in the same order.
    public let bytes: [Int64]
    /// The copy kept by default.
    public let keeper: URL
    /// A file is in one group only, so its first file names it.
    public var id: String { files[0].path }
    public var totalBytes: Int64 { bytes.reduce(0, +) }
    /// What removing all but the kept copy frees.
    public var extraBytes: Int64 { totalBytes - (zip(files, bytes).first { $0.0 == keeper }?.1 ?? 0) }

    public init(files: [URL], bytes: [Int64], keeper: URL) {
        self.files = files
        self.bytes = bytes
        self.keeper = keeper
    }

    /// Identical files of `size` bytes each. Keeps the oldest, then the shortest path.
    static func duplicates(_ files: [URL], size: Int64) -> CopyGroup {
        let sorted = files.sorted { $0.path < $1.path }
        let created = { (u: URL) in (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantFuture }
        let keeper = sorted.min { a, b in
            let (da, db) = (created(a), created(b))
            return da != db ? da < db : a.path.count < b.path.count
        }!
        return CopyGroup(files: sorted, bytes: freeable(sorted, bytes: Array(repeating: size, count: sorted.count), keeper: keeper),
                         keeper: keeper)
    }

    /// What removing each file frees. An APFS clone shares its data with the file it was cloned from (Finder's
    /// Duplicate makes clones), so a file sharing the kept copy's data frees nothing, and of several sharing
    /// other data only the first counts. The kept copy keeps its own size.
    static func freeable(_ files: [URL], bytes: [Int64], keeper: URL) -> [Int64] {
        let ids = files.map { try? $0.resourceValues(forKeys: [.fileContentIdentifierKey]).fileContentIdentifier }
        var seen = Set<Int64>()
        if let i = files.firstIndex(of: keeper), let k = ids[i] { seen.insert(k) }
        return zip(zip(files, bytes), ids).map { pair, id in
            let (file, size) = pair
            if file == keeper { return size }
            guard let id else { return size }
            return seen.insert(id).inserted ? size : 0
        }
    }
}

public struct DuplicateProgress: Sendable {
    public let stage: String
    public let done: Int
    public let total: Int
}

/// Finds identical files. Read-only. Compares sizes, then the first 64 KB, then the whole file.
public enum DuplicateFinder {
    public static let defaultMinBytes: Int64 = 1_000_000
    static let headBytes = 65_536
    /// Media libraries and apps are only ever cleaned whole, from their own app.
    static let skipExtensions: Set<String> = PathGuard.mediaLibraryExtensions.union(["app"])

    public static func find(in roots: [URL], minBytes: Int64 = defaultMinBytes,
                            progress: @Sendable (DuplicateProgress) -> Void = { _ in }) -> [CopyGroup] {
        guard let bySize = candidates(in: roots, minBytes: minBytes, progress: progress) else { return [] }

        // Reading and hashing is most of the time: sizes are compared on several threads at once.
        let candidates = bySize.filter { $0.value.count > 1 }.map { (size: $0.key, urls: $0.value) }
        let total = candidates.reduce(0) { $0 + $1.urls.count }
        let lock = NSLock()
        var done = 0
        var groups: [CopyGroup] = []
        var cancelled = false
        func report() {
            lock.lock()
            let d = done
            lock.unlock()
            progress(DuplicateProgress(stage: "Comparing", done: d, total: total))
        }
        WorkPool<(size: Int64, urls: [URL])>.run(
            candidates,
            shouldStop: { cancelled = cancelled || Task.isCancelled; return cancelled },
            tick: { report() }
        ) { candidate, _ in
            let (size, urls) = candidate
            var found: [CopyGroup] = []
            var byHead: [String: [URL]] = [:]
            for u in urls {
                if let h = hash(u, bytes: min(size, Int64(headBytes))) { byHead[h, default: []].append(u) }
            }
            for same in byHead.values where same.count > 1 {
                if size <= Int64(headBytes) {
                    found.append(.duplicates(same, size: size))
                    continue
                }
                var byFull: [String: [URL]] = [:]
                for u in same { if let h = hash(u, bytes: size) { byFull[h, default: []].append(u) } }
                for g in byFull.values where g.count > 1 {
                    found.append(.duplicates(g, size: size))
                }
            }
            lock.lock()
            done += urls.count
            groups += found
            lock.unlock()
        }
        if cancelled { return [] }
        report()
        return groups.sorted { $0.extraBytes > $1.extraBytes }
    }

    /// Files of at least `minBytes`, by size, each file once (hard links share their data: removing one frees
    /// nothing). Skips hidden items, the insides of packages, media libraries and apps, and iCloud files that live
    /// only in the cloud. Within a size, files come in the order a `FileManager` enumerator lists them, so the
    /// same name of a hard-linked file is kept as before. Nil if the task was cancelled.
    ///
    /// Folders are read with `DirReader` on several threads. Asking `URL` whether a folder is a package costs a
    /// Launch Services lookup, so it is asked only of folders with an extension; the Finder's bundle bit covers the rest.
    static func candidates(in roots: [URL], minBytes: Int64,
                           progress: (DuplicateProgress) -> Void) -> [Int64: [URL]]? {
        struct Job { let path: String; let order: [Int32] }
        struct Candidate { let order: [Int32]; let path: String; let size: Int64; let inode: Inode }
        struct Inode: Hashable { let device: Int32; let file: UInt64 }
        let lock = NSLock()
        var found: [Candidate] = []
        var count = 0
        var cancelled = false

        let noLinks = roots.map { DirReader.pathHasNoLinks($0.path) }
        WorkPool<Job>.run(
            roots.enumerated().map { Job(path: $1.path, order: [Int32($0)]) },
            shouldStop: { cancelled = cancelled || Task.isCancelled; return cancelled },
            tick: {
                lock.lock()
                let c = count
                lock.unlock()
                progress(DuplicateProgress(stage: "Listing files", done: c, total: 0))
            }
        ) { job, more in
            var local: [Candidate] = []
            var index: Int32 = 0
            var seen = 0
            _ = DirReader.read(job.path, noLinks: noLinks[Int(job.order[0])]) { e in
                if e.isHidden { return }
                seen += 1
                index += 1
                // Most entries are small files: no path for those.
                if e.kind == .file && e.length < minBytes { return }
                guard e.kind == .file || e.kind == .directory else { return }
                let path = DirReader.join(job.path, e.name)
                let ext = (path as NSString).pathExtension.lowercased()
                if skipExtensions.contains(ext) { return }
                switch e.kind {
                case .directory:
                    if e.isMountPoint { return }
                    if e.hasBundleBit { return }
                    if !ext.isEmpty, (try? URL(fileURLWithPath: path, isDirectory: true)
                        .resourceValues(forKeys: [.isPackageKey]).isPackage) == true { return }
                    more.append(Job(path: path, order: job.order + [index]))
                case .file:
                    local.append(Candidate(order: job.order + [index], path: path, size: e.length,
                                           inode: Inode(device: e.device, file: e.fileID)))
                case .symlink, .other: return
                }
            }
            lock.lock()
            found += local
            count += seen
            lock.unlock()
        }
        if cancelled { return nil }

        found.sort { $0.order.lexicographicallyPrecedes($1.order) }
        var bySize: [Int64: [URL]] = [:]
        var seenInodes = Set<Inode>()
        for c in found {
            let url = URL(fileURLWithPath: c.path, isDirectory: false)
            // iCloud files that live only in the cloud would be downloaded just to be read.
            guard let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
                  v.isUbiquitousItem != true || v.ubiquitousItemDownloadingStatus == .current else { continue }
            // A volume that doesn't give file numbers in bulk is asked file by file, as before.
            var inode = c.inode
            if inode.file == 0 {
                var st = stat()
                guard lstat(c.path, &st) == 0 else { continue }
                inode = Inode(device: st.st_dev, file: st.st_ino)
            }
            guard seenInodes.insert(inode).inserted else { continue }
            bySize[c.size, default: []].append(url)
        }
        return bySize
    }

    /// "Keep one of each": every copy but the kept one of each group. Only for exact duplicates; look-alike
    /// photos are different photos, so those are picked one by one.
    public static func keepOnePicks(_ groups: [CopyGroup], identical: Bool) -> (pick: Set<String>, unpick: Set<String>) {
        guard identical else { return ([], []) }
        var pick = Set<String>(), unpick = Set<String>()
        for g in groups { for f in g.files { if f == g.keeper { unpick.insert(f.path) } else { pick.insert(f.path) } } }
        return (pick, unpick)
    }

    /// Hash of the first `bytes` bytes. Nil if they can't all be read: two files that both fail early
    /// would otherwise hash the same and look like copies.
    static func hash(_ url: URL, bytes: Int64) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        var read: Int64 = 0
        while read < bytes {
            guard let chunk = try? h.read(upToCount: Int(min(1 << 20, bytes - read))), !chunk.isEmpty else { return nil }
            hasher.update(data: chunk)
            read += Int64(chunk.count)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Checked right before cleaning: true if, in a group you picked copies from, no copy that stays is still
    /// there as it was. For exact duplicates a staying copy must still hash the same as a picked one, so a copy
    /// edited or removed since the scan can't leave you with none; for look-alike photos it must still exist.
    /// Reads files, so call it off the main thread.
    public static func keptCopyChanged(_ groups: [CopyGroup], picked: [URL], identical: Bool) -> Bool {
        let gone = Set(picked.map { PathGuard.resolveParent($0).path })
        let fm = FileManager.default
        return groups.contains { g in
            let paths = g.files.map { PathGuard.resolveParent($0).path }
            guard paths.contains(where: gone.contains) else { return false }
            let staying = paths.filter { !Cleaner.isGone($0, in: gone) && fm.fileExists(atPath: $0) }
            guard !staying.isEmpty else { return true }
            guard identical else { return false }
            let size = g.bytes.first ?? 0
            let pickedHashes = Set(paths.filter { gone.contains($0) && fm.fileExists(atPath: $0) }
                                        .compactMap { hash(URL(fileURLWithPath: $0), bytes: size) })
            return !staying.contains { p in hash(URL(fileURLWithPath: p), bytes: size).map(pickedHashes.contains) == true }
        }
    }

    /// True if moving `picked` would leave no copy of a group you picked copies from. Once a copy is picked
    /// itself, the others count as gone when they're picked or sit inside a picked folder.
    /// Groups with no copy picked directly are left alone: a picked folder that holds a whole group is your call.
    public static func wouldRemoveEveryCopy(_ groups: [[URL]], picked: [URL]) -> Bool {
        let gone = Set(picked.map { PathGuard.resolveParent($0).path })
        return groups.contains { g in
            let paths = g.map { PathGuard.resolveParent($0).path }
            return paths.contains(where: gone.contains) && paths.allSatisfy { Cleaner.isGone($0, in: gone) }
        }
    }
}
