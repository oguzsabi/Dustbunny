import Foundation

/// Stops an older helper from working once a newer one ran (phase 35, Q9 A). An old signed Dustbunny carries its
/// old helper, which macOS still runs as root; if a hole in it was fixed later, putting the old copy back would
/// reopen it. So each helper, as it starts, reads the newest version that ever ran on this Mac from a file only root
/// can write: lower than its own, it raises it; higher, it refuses every request.
/// Fails closed: a file or folder that isn't root's alone, a link, or text that isn't a number means "refuse".
public struct VersionRatchet: Sendable {
    /// The folder that holds it, whose parent must exist. `/Library/Application Support/Dustbunny` on a Mac.
    public let folder: URL
    /// Who the folder and file must belong to: root. Tests pass their own user ID.
    public let owner: uid_t
    public static let fileName = "helper-version"

    public static let standard = VersionRatchet(
        folder: URL(fileURLWithPath: "/Library/Application Support/Dustbunny", isDirectory: true), owner: 0)

    /// This helper's version: the app's version, written here by hand so it is compiled into the signed helper. The
    /// app's `Info.plist` can be edited by the person, so it can't be read at run time. A test keeps it equal to the
    /// `VERSION` file, so a release that bumps one and not the other fails `swift test`. Not the build number: that
    /// is a date, so every local build would raise the record and lock out the released build on that Mac.
    public static let currentVersion = "2.4.0"

    /// "2.3.0" as 2_003_000, so versions compare as numbers. Nil for anything else.
    public static func number(_ version: String) -> Int? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var n = 0
        for p in parts {
            guard !p.isEmpty, p.count <= 3, p.allSatisfy({ $0.isASCII && $0.isNumber }), let v = Int(p) else { return nil }
            n = n * 1_000 + v
        }
        return n
    }

    public init(folder: URL, owner: uid_t) {
        self.folder = folder
        self.owner = owner
    }

    /// Nil when a helper of `version` may serve, after raising the record if it's newer.
    public func admit(version: Int) -> HelperRefusal? {
        guard version > 0 else { return .versionFileUnsafe }
        let parentFD = open(folder.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parentFD >= 0 else { return .versionFileUnsafe }
        defer { close(parentFD) }
        let name = folder.lastPathComponent
        if mkdirat(parentFD, name, 0o755) != 0, errno != EEXIST { return .versionFileUnsafe }

        let dirFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { return .versionFileUnsafe }
        defer { close(dirFD) }
        var dir = stat()
        guard fstat(dirFD, &dir) == 0, isOwnersAlone(dir) else { return .versionFileUnsafe }

        let seen: Int?
        switch read(in: dirFD) {
        case .missing: seen = nil
        case .unsafe: return .versionFileUnsafe
        case .value(let v): seen = v
        }
        if let seen, seen > version { return .newerHelperSeen }
        if seen == version { return nil }
        return write(version, in: dirFD) ? nil : .versionFileUnsafe
    }

    private enum Read { case missing, unsafe, value(Int) }

    private func read(in dirFD: Int32) -> Read {
        let fd = openat(dirFD, VersionRatchet.fileName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 { return errno == ENOENT ? .missing : .unsafe }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, isOwnersAlone(st), st.st_size <= 32 else {
            return .unsafe
        }
        var buffer = [UInt8](repeating: 0, count: 32)
        let n = Darwin.read(fd, &buffer, buffer.count)
        guard n > 0 else { return .unsafe }
        let text = String(decoding: buffer.prefix(n), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(text), value > 0 else { return .unsafe }
        return .value(value)
    }

    /// Written beside the record, then renamed over it, so a crash never leaves half a number.
    private func write(_ version: Int, in dirFD: Int32) -> Bool {
        let temp = VersionRatchet.fileName + ".new"
        _ = unlinkat(dirFD, temp, 0)
        let fd = openat(dirFD, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return false }
        let bytes = Array("\(version)\n".utf8)
        let ok = Darwin.write(fd, bytes, bytes.count) == bytes.count && fsync(fd) == 0
        close(fd)
        guard ok, renameat(dirFD, temp, dirFD, VersionRatchet.fileName) == 0 else {
            _ = unlinkat(dirFD, temp, 0)
            return false
        }
        return true
    }

    /// Owned by `owner`, and nobody else may write to it.
    private func isOwnersAlone(_ st: stat) -> Bool {
        st.st_uid == owner && st.st_mode & (S_IWGRP | S_IWOTH) == 0
    }
}
