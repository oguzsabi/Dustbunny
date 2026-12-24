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
        return folderAllocated(url.path)
    }

    /// Every regular file under `path`, hidden ones and the insides of packages included, links not followed,
    /// unreadable folders and other volumes mounted inside skipped. Folders are read on several threads at once.
    static func folderAllocated(_ path: String) -> Int64 {
        struct HardLink: Hashable { let device: Int32; let file: UInt64 }
        let lock = NSLock()
        var total: Int64 = 0
        // A hard-linked file is one file under several names: count it once.
        var linked = Set<HardLink>()
        let noLinks = DirReader.pathHasNoLinks(path)
        WorkPool<String>.run([path]) { dir, more in
            var sum: Int64 = 0
            var links: [(HardLink, Int64)] = []
            _ = DirReader.read(dir, noLinks: noLinks) { e in
                switch e.kind {
                case .directory: if !e.isMountPoint { more.append(DirReader.join(dir, e.name)) }
                case .file:
                    if e.linkCount > 1 && e.fileID != 0 {
                        links.append((HardLink(device: e.device, file: e.fileID), e.allocated))
                    } else {
                        sum += e.allocated
                    }
                case .symlink, .other: break
                }
            }
            lock.lock()
            total += sum
            for (id, size) in links where linked.insert(id).inserted { total += size }
            lock.unlock()
        }
        return total
    }

    /// Free and total space on the volume holding `url`.
    public static func volume(for url: URL) -> (free: Int64, total: Int64)? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey]
        guard let rv = try? url.resourceValues(forKeys: keys),
              let total = rv.volumeTotalCapacity else { return nil }
        return (free(important: rv.volumeAvailableCapacityForImportantUsage, plain: rv.volumeAvailableCapacity), Int64(total))
    }

    /// macOS says 0 (or nothing) for important use on drives it doesn't keep that figure for: the plain one counts then.
    public static func free(important: Int64?, plain: Int?) -> Int64 {
        if let important, important > 0 { return important }
        return Int64(plain ?? 0)
    }

    /// Newest modification date among the files of a folder, looking `depth` levels down,
    /// skipping folders named in `skipping`.
    public static func newestModification(in dir: URL, depth: Int, skipping: Set<String>) -> Date? {
        let fm = FileManager.default
        var newest: Date?
        func visit(_ u: URL, _ level: Int) { autoreleasepool {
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
        } }
        visit(dir, 0)
        return newest
    }
}
