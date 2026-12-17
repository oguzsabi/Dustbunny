import Foundation

/// Whether moving an item to the Trash needs an administrator's password. Apps from the App Store (iMovie,
/// Keynote) and files made with `sudo` belong to macOS's system account: only Finder can move them, and it asks
/// for the password. Items you own stay with Clean up, even read-only or locked ones: macOS's own Trash call
/// (the fallback in Clean up) can still move those.
public enum MoveCheck {
    /// What Dustbunny says about such an item.
    public static let protectedReason = "macOS protects this. Remove it with your password, or drag it to the Trash in Finder."
    /// Where there's no Remove with password button (the Space Map).
    public static let protectedInFinder = "macOS protects this. Drag it to the Trash in Finder, which asks for your password."

    /// What decides it, read with `lstat`, `stat` and `access` (or made up in tests).
    public struct Facts: Equatable, Sendable {
        public var me: uid_t
        public var itemOwner: uid_t
        public var parentOwner: uid_t
        public var isFolder: Bool
        public var itemWritable: Bool
        public var parentWritable: Bool
        public var parentSticky: Bool
        /// Locked by the system (`schg`, `sappnd`): only root can unlock it.
        public var systemLocked: Bool

        public init(me: uid_t, itemOwner: uid_t, parentOwner: uid_t, isFolder: Bool, itemWritable: Bool,
                    parentWritable: Bool, parentSticky: Bool, systemLocked: Bool) {
            self.me = me; self.itemOwner = itemOwner; self.parentOwner = parentOwner; self.isFolder = isFolder
            self.itemWritable = itemWritable; self.parentWritable = parentWritable; self.parentSticky = parentSticky
            self.systemLocked = systemLocked
        }
    }

    /// Moving an item takes write access to its folder; moving a folder also takes write access to the folder
    /// itself (its ".." entry changes); in a sticky folder (like /Users/Shared) only an item's owner or the
    /// folder's owner may move it. Each counts only when someone else owns what's in the way.
    public static func needsPassword(_ f: Facts) -> Bool {
        if f.systemLocked { return true }
        if !f.parentWritable, f.parentOwner != f.me { return true }
        if f.parentSticky, f.itemOwner != f.me, f.parentOwner != f.me { return true }
        return f.isFolder && !f.itemWritable && f.itemOwner != f.me
    }

    /// The facts for `url`, or nil when it's gone (Clean up reports that).
    public static func facts(_ url: URL) -> Facts? {
        var item = stat(), parent = stat()
        let path = url.path, parentPath = url.deletingLastPathComponent().path
        // The item itself (a link is moved as a link), but the folder it is really in (as /tmp is /private/tmp).
        guard lstat(path, &item) == 0, stat(parentPath, &parent) == 0 else { return nil }
        return Facts(me: getuid(), itemOwner: item.st_uid, parentOwner: parent.st_uid,
                     isFolder: item.st_mode & S_IFMT == S_IFDIR, itemWritable: access(path, W_OK) == 0,
                     parentWritable: access(parentPath, W_OK) == 0, parentSticky: parent.st_mode & S_ISVTX != 0,
                     systemLocked: item.st_flags & UInt32(SF_IMMUTABLE | SF_APPEND) != 0)
    }

    public static func needsPassword(_ url: URL) -> Bool { facts(url).map(needsPassword) ?? false }

    /// The facts for person `uid` in `groups`, from what `lstat` says of the item and `stat` of its folder, worked out
    /// from owner and mode bits. For the root helper, which can't ask `access()`: for root everything is writable.
    /// Access lists are left out: one that grants more only means the helper refuses what the person could move
    /// alone; one that takes away means Finder's path is offered, as today.
    public static func facts(item: stat, parent: stat, uid: uid_t, groups: Set<gid_t>) -> Facts {
        Facts(me: uid, itemOwner: item.st_uid, parentOwner: parent.st_uid,
              isFolder: item.st_mode & S_IFMT == S_IFDIR,
              itemWritable: canWrite(item, uid: uid, groups: groups),
              parentWritable: canWrite(parent, uid: uid, groups: groups),
              parentSticky: parent.st_mode & S_ISVTX != 0,
              systemLocked: item.st_flags & UInt32(SF_IMMUTABLE | SF_APPEND) != 0)
    }

    /// Whether the mode bits let `uid` write: the owner's bits for the owner, else the group's for a member, else
    /// everyone's. Root isn't special here; the helper asks for the person.
    static func canWrite(_ s: stat, uid: uid_t, groups: Set<gid_t>) -> Bool {
        if s.st_uid == uid { return s.st_mode & S_IWUSR != 0 }
        if groups.contains(s.st_gid) { return s.st_mode & S_IWGRP != 0 }
        return s.st_mode & S_IWOTH != 0
    }

    /// The file number of the item at `url` itself (not a link's target).
    public static func fileNumber(_ url: URL) -> UInt64? { Cleaner.fileID(url.path) }

    /// The item in `trash` with file number `fileID`: where Finder put something it moved. Moving within a
    /// volume keeps the file number, and Finder renames an item whose name is taken. Nil when the Trash can't be
    /// read (macOS guards it without Full Disk Access).
    public static func landed(fileID: UInt64, in trash: URL) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []
        return names.lazy.map { trash.appendingPathComponent($0) }.first { Cleaner.fileID($0.path) == fileID }
    }
}
