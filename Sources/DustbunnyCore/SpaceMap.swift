import Foundation

/// One folder in a Space Map, with its size and its biggest contents.
public final class SpaceNode: Identifiable, @unchecked Sendable {
    public let url: URL
    public let isDirectory: Bool
    public private(set) var bytes: Int64 = 0
    /// Bytes of files directly inside (not in subfolders) that aren't listed in `files`.
    public fileprivate(set) var looseBytes: Int64 = 0
    public fileprivate(set) var looseCount = 0
    public fileprivate(set) var folders: [SpaceNode] = []
    /// Files of at least `SpaceMapScanner.listFileBytes`, so they can be shown and picked.
    public fileprivate(set) var files: [SpaceNode] = []
    /// Something inside couldn't be read, so the size is a lower bound.
    public fileprivate(set) var incomplete = false
    /// Deeper than the scan went; scan again from here to see inside.
    public fileprivate(set) var notExpanded = false
    /// Not looked into, because macOS would stop and ask, or because it lives in the cloud.
    public fileprivate(set) var skipped: SpaceMapScanner.SkipReason?
    public weak var parent: SpaceNode?
    public var id: String { url.path }
    public var name: String { url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent }

    init(url: URL, isDirectory: Bool, bytes: Int64 = 0) {
        self.url = url
        self.isDirectory = isDirectory
        self.bytes = bytes
    }

    /// Folders and big files, biggest first.
    public var children: [SpaceNode] { (folders + files).sorted { $0.bytes > $1.bytes } }

    fileprivate func total() -> Int64 {
        bytes = looseBytes + files.reduce(0) { $0 + $1.bytes } + folders.reduce(0) { $0 + $1.total() }
        if folders.contains(where: \.incomplete) { incomplete = true }
        return bytes
    }

    /// Takes a removed item out of the tree and its size out of every folder above it.
    public func remove(_ child: SpaceNode) {
        folders.removeAll { $0 === child }
        files.removeAll { $0 === child }
        addToSelfAndAncestors(-child.bytes)
    }

    /// Fills a folder that was too deep for the first scan with the result of scanning it on its own.
    public func graft(_ sub: SpaceNode) {
        let delta = sub.bytes - bytes
        folders = sub.folders
        files = sub.files
        looseBytes = sub.looseBytes
        looseCount = sub.looseCount
        incomplete = sub.incomplete
        notExpanded = false
        skipped = nil
        for c in folders + files { c.parent = self }
        addToSelfAndAncestors(delta, incomplete: incomplete)
    }

    /// Adds `delta` bytes to this folder and every folder above it; hidden parts make them all partly hidden.
    private func addToSelfAndAncestors(_ delta: Int64, incomplete: Bool = false) {
        var n: SpaceNode? = self
        while let node = n {
            node.bytes += delta
            if incomplete { node.incomplete = true }
            n = node.parent
        }
    }

    /// Finds the node for a path inside this one.
    public func node(at url: URL) -> SpaceNode? {
        let target = SpaceMapScanner.realURL(url).path
        var current = self
        while current.url.path != target {
            guard let next = current.folders.first(where: { target == $0.url.path || target.hasPrefix($0.url.path + "/") })
                    ?? current.files.first(where: { target == $0.url.path })
            else { return nil }
            current = next
        }
        return current
    }
}

public struct SpaceMapProgress: Sendable {
    public let bytes: Int64
    public let items: Int
    public let currentFolder: String
}

public enum SpaceMapScanner {
    public static let listFileBytes: Int64 = 1_000_000
    /// Folders this deep get their own entry; deeper ones are added to their ancestor at this depth.
    public static let defaultDepth = 6
    /// Never walked: other volumes and the second view of the data volume.
    public static let skipped: Set<String> = ["/System/Volumes", "/Volumes", "/dev", "/net", "/home", "/cores"]

    public enum SkipReason: Sendable, Equatable {
        /// macOS asks before an app may look inside (Desktop, Documents, other apps' data…).
        case asksFirst
        /// Cloud folders: listing them can download things.
        case cloud
    }

    /// Places in a home folder where macOS stops an app and asks the person (or refuses) unless it has Full Disk Access.
    public static let asksFirst = [
        "Desktop", "Documents", "Downloads",
        "Library/Containers", "Library/Group Containers", "Library/Daemon Containers",
        "Library/Mail", "Library/Messages", "Library/Safari", "Library/Cookies", "Library/Accounts",
        "Library/Calendars", "Library/Reminders", "Library/HomeKit", "Library/Suggestions", "Library/Sharing",
        "Library/IdentityServices", "Library/PersonalizationPortrait", "Library/Biome", "Library/Photos",
        "Library/Metadata/CoreSpotlight", "Library/Application Support/AddressBook",
        "Library/Application Support/CallHistoryDB", "Library/Application Support/com.apple.TCC",
        "Library/Application Support/Knowledge", "Library/Application Support/FaceTime",
        "Pictures/Photos Library.photoslibrary", "Music/Music", "Music/iTunes", "Movies/TV",
    ]

    /// Folders not to walk into on a normal scan. `fullDiskAccess` drops the ones macOS would ask about.
    public static func avoided(home: URL, fullDiskAccess: Bool) -> [String: SkipReason] {
        let h = realURL(home).path
        var out: [String: SkipReason] = [
            h + "/Library/Mobile Documents": .cloud,
            h + "/Library/CloudStorage": .cloud,
        ]
        if !fullDiskAccess {
            for rel in SpaceMapScanner.asksFirst {
                out[h + "/" + rel] = .asksFirst
            }
        }
        return out
    }

    /// The path as the file system spells it (so /var becomes /private/var, like the enumerator reports).
    public static func realURL(_ url: URL) -> URL {
        guard let p = realpath(url.path, nil) else { return url.standardizedFileURL }
        defer { free(p) }
        return URL(fileURLWithPath: String(cString: p))
    }

    /// Measures everything under `root`. Read-only. Stops early if the task is cancelled.
    /// Folders are read with `DirReader` on several threads at once; each folder's own entries are added in the
    /// order the file system lists them, so the tree comes out the same whichever thread read what.
    public static func scan(_ root: URL, maxDepth: Int = defaultDepth, avoid: [String: SkipReason] = [:],
                            progress: @Sendable (SpaceMapProgress) -> Void = { _ in }) -> SpaceNode {
        let root = SpaceMapScanner.realURL(root)
        let rootNode = SpaceNode(url: root, isDirectory: true)

        /// A folder to read. `node` is its own node (only down to `maxDepth`); `rollup` is where files deeper
        /// than that are added: its ancestor at `maxDepth`.
        struct Job { let path: String; let level: Int; let node: SpaceNode?; let rollup: SpaceNode }
        let lock = NSLock()
        var failed: [String] = []
        var items = 0
        var counted: Int64 = 0
        var lastFolder = root.path

        let noLinks = DirReader.pathHasNoLinks(root.path)
        WorkPool<Job>.run(
            [Job(path: root.path, level: 0, node: rootNode, rollup: rootNode)],
            shouldStop: { Task.isCancelled },
            tick: {
                lock.lock()
                let p = SpaceMapProgress(bytes: counted, items: items, currentFolder: lastFolder)
                lock.unlock()
                progress(p)
            }
        ) { job, more in
            var seen = 0
            var bytes: Int64 = 0
            var loose: Int64 = 0
            var looseCount = 0
            var gone: [String] = []
            let level = job.level + 1  // of the entries inside
            let ok = DirReader.read(job.path, noLinks: noLinks) { e in
                seen += 1
                switch e.kind {
                case .symlink: return
                case .directory:
                    let path = DirReader.join(job.path, e.name)
                    if skipped.contains(path) || e.isMountPoint { return }
                    // Checked before opening it: opening is what makes macOS stop and ask.
                    if let reason = avoid[path] {
                        gone.append(path)  // so the folders above say their size is partial
                        if level <= maxDepth, let parent = job.node {
                            let node = SpaceNode(url: URL(fileURLWithPath: path, isDirectory: true), isDirectory: true)
                            node.skipped = reason
                            node.notExpanded = true
                            node.parent = parent
                            parent.folders.append(node)
                        }
                        return
                    }
                    if level <= maxDepth, let parent = job.node {
                        let node = SpaceNode(url: URL(fileURLWithPath: path, isDirectory: true), isDirectory: true)
                        node.parent = parent
                        parent.folders.append(node)
                        if level == maxDepth { node.notExpanded = true }
                        more.append(Job(path: path, level: level, node: node, rollup: node))
                    } else {
                        more.append(Job(path: path, level: level, node: nil, rollup: job.rollup))
                    }
                case .file, .other:
                    let size = e.allocated
                    bytes += size
                    if let parent = job.node, size >= listFileBytes {
                        let file = SpaceNode(url: URL(fileURLWithPath: DirReader.join(job.path, e.name), isDirectory: false),
                                             isDirectory: false, bytes: size)
                        file.parent = parent
                        parent.files.append(file)
                    } else {
                        loose += size
                        looseCount += 1
                    }
                }
            }
            // The walker's own open is the readability check: a folder it can't read, or read only in part,
            // makes its size partial.
            if !ok { gone.append(job.path) }
            lock.lock()
            job.rollup.looseBytes += loose
            job.rollup.looseCount += looseCount
            failed += gone
            items += seen
            counted += bytes
            lastFolder = job.path
            lock.unlock()
        }

        for path in failed { markIncomplete(URL(fileURLWithPath: path, isDirectory: true), under: rootNode) }
        _ = rootNode.total()
        progress(SpaceMapProgress(bytes: rootNode.bytes, items: items, currentFolder: root.path))
        return rootNode
    }

    private static func markIncomplete(_ url: URL, under root: SpaceNode) {
        let path = url.path  // not standardized: that would strip /private and miss the tree's paths
        var node = root
        node.incomplete = true
        while let next = node.folders.first(where: { path == $0.url.path || path.hasPrefix($0.url.path + "/") }) {
            next.incomplete = true
            node = next
        }
    }
}
