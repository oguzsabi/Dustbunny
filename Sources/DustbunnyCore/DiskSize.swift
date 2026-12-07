import Foundation

extension URLResourceValues {
    /// Space the file takes on disk. Needs `.totalFileAllocatedSizeKey` and `.fileAllocatedSizeKey`.
    var allocatedBytes: Int64 { Int64(totalFileAllocatedSize ?? fileAllocatedSize ?? 0) }
}

public enum DiskSize {
    private static let keys: Set<URLResourceKey> = [
        .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
        .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .linkCountKey, .fileResourceIdentifierKey,
    ]

    /// Space a file or folder takes on disk. Does not follow symlinks; skips anything unreadable.
    public static func allocated(_ url: URL) -> Int64 {
        guard let rv = try? url.resourceValues(forKeys: keys) else { return 0 }
        if rv.isSymbolicLink == true { return 0 }
        if rv.isDirectory != true {
            return rv.allocatedBytes
        }
        var total: Int64 = 0
        // A hard-linked file is one file under several names: count it once.
        var linked = Set<String>()
        guard let e = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: Array(keys), options: [],
            errorHandler: { _, _ in true }
        ) else { return 0 }
        while let f = e.nextObject() as? URL {
            guard let v = try? f.resourceValues(forKeys: keys),
                  v.isRegularFile == true, v.isSymbolicLink != true else { continue }
            if (v.linkCount ?? 1) > 1, let id = v.fileResourceIdentifier {
                guard linked.insert(String(describing: id)).inserted else { continue }
            }
            total += v.allocatedBytes
        }
        return total
    }

    /// Free and total space on the volume holding `url`.
    public static func volume(for url: URL) -> (free: Int64, total: Int64)? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let rv = try? url.resourceValues(forKeys: keys),
              let total = rv.volumeTotalCapacity else { return nil }
        let free = rv.volumeAvailableCapacityForImportantUsage ?? 0
        return (free, Int64(total))
    }

    /// Newest modification date among the files of a folder, looking `depth` levels down,
    /// skipping folders named in `skipping`.
    public static func newestModification(in dir: URL, depth: Int, skipping: Set<String>) -> Date? {
        let fm = FileManager.default
        var newest: Date?
        func visit(_ u: URL, _ level: Int) {
            guard let items = try? fm.contentsOfDirectory(
                at: u, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey],
                options: []
            ) else { return }
            for item in items {
                let name = item.lastPathComponent
                // Dot-folders (.git, .vscode, .claude…) change on their own; they don't mean you worked on it.
                if skipping.contains(name) || name.hasPrefix(".") { continue }
                guard let v = try? item.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey]),
                      v.isSymbolicLink != true else { continue }
                if let d = v.contentModificationDate, d > (newest ?? .distantPast) { newest = d }
                if v.isDirectory == true && level < depth { visit(item, level + 1) }
            }
        }
        visit(dir, 0)
        return newest
    }
}
