import Foundation
import CryptoKit

/// Files with exactly the same contents.
public struct DuplicateGroup: Identifiable, Sendable, Hashable {
    public let files: [URL]
    /// Size of one copy.
    public let bytes: Int64
    public var id: String { files.map(\.path).joined(separator: "|") }
    /// What removing all but one copy frees.
    public var extraBytes: Int64 { bytes * Int64(files.count - 1) }

    /// The copy to keep by default: the oldest, then the shortest path.
    public var keeper: URL {
        files.min { a, b in
            let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantFuture
            let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantFuture
            return da != db ? da < db : a.path.count < b.path.count
        }!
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
    static let skipExtensions: Set<String> = ["photoslibrary", "musiclibrary", "tvlibrary", "app"]

    public static func find(in roots: [URL], minBytes: Int64 = defaultMinBytes,
                            progress: @Sendable (DuplicateProgress) -> Void = { _ in }) -> [DuplicateGroup] {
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
        var groups: [DuplicateGroup] = []
        for (size, urls) in candidates {
            if Task.isCancelled { return [] }
            var byHead: [String: [URL]] = [:]
            for u in urls {
                done += 1
                if let h = hash(u, limit: headBytes) { byHead[h, default: []].append(u) }
            }
            progress(DuplicateProgress(stage: "Comparing", done: done, total: total))
            for same in byHead.values where same.count > 1 {
                if size <= Int64(headBytes) {
                    groups.append(DuplicateGroup(files: same.sorted { $0.path < $1.path }, bytes: size))
                    continue
                }
                var byFull: [String: [URL]] = [:]
                for u in same { if let h = hash(u, limit: nil) { byFull[h, default: []].append(u) } }
                for g in byFull.values where g.count > 1 {
                    groups.append(DuplicateGroup(files: g.sorted { $0.path < $1.path }, bytes: size))
                }
            }
        }
        return groups.sorted { $0.extraBytes > $1.extraBytes }
    }

    static func hash(_ url: URL, limit: Int?) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        var read = 0
        while true {
            let want = limit.map { min(1 << 20, $0 - read) } ?? (1 << 20)
            if want <= 0 { break }
            guard let chunk = try? h.read(upToCount: want), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            read += chunk.count
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// True if picking `picked` would leave no copy of some group.
    public static func wouldRemoveEveryCopy(_ groups: [DuplicateGroup], picked: Set<String>) -> Bool {
        groups.contains { g in g.files.allSatisfy { picked.contains($0.path) } }
    }
}
