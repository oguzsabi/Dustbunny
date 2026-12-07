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
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .fileSizeKey,
                                      .ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey]
        var bySize: [Int64: [URL]] = [:]
        var seenInodes = Set<String>()
        var count = 0

        for root in roots {
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: keys,
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                        errorHandler: { _, _ in true }) else { continue }
            while let url = e.nextObject() as? URL {
                count += 1
                if count % 2000 == 0 {
                    if Task.isCancelled { return [] }
                    progress(DuplicateProgress(stage: "Listing files", done: count, total: 0))
                }
                if skipExtensions.contains(url.pathExtension.lowercased()) { e.skipDescendants(); continue }
                guard let v = try? url.resourceValues(forKeys: Set(keys)),
                      v.isRegularFile == true, v.isSymbolicLink != true else { continue }
                // iCloud files that live only in the cloud would be downloaded just to be read.
                if v.isUbiquitousItem == true && v.ubiquitousItemDownloadingStatus != .current { continue }
                let size = Int64(v.fileSize ?? 0)
                guard size >= minBytes else { continue }
                // Hard links share their data: removing one frees nothing, so count each file once.
                var st = stat()
                guard lstat(url.path, &st) == 0 else { continue }
                guard seenInodes.insert("\(st.st_dev):\(st.st_ino)").inserted else { continue }
                bySize[size, default: []].append(url)
            }
        }

        let candidates = bySize.filter { $0.value.count > 1 }
        let total = candidates.values.reduce(0) { $0 + $1.count }
        var done = 0
        var groups: [CopyGroup] = []
        for (size, urls) in candidates {
            if Task.isCancelled { return [] }
            var byHead: [String: [URL]] = [:]
            for u in urls {
                done += 1
                if let h = hash(u, bytes: min(size, Int64(headBytes))) { byHead[h, default: []].append(u) }
            }
            progress(DuplicateProgress(stage: "Comparing", done: done, total: total))
            for same in byHead.values where same.count > 1 {
                if size <= Int64(headBytes) {
                    groups.append(.duplicates(same, size: size))
                    continue
                }
                var byFull: [String: [URL]] = [:]
                for u in same { if let h = hash(u, bytes: size) { byFull[h, default: []].append(u) } }
                for g in byFull.values where g.count > 1 {
                    groups.append(.duplicates(g, size: size))
                }
            }
        }
        return groups.sorted { $0.extraBytes > $1.extraBytes }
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
