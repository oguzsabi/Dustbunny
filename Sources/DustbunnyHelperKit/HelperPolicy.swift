import Foundation
import DustbunnyCore

/// The person a request is for. The helper learns the user ID from the XPC connection and everything else from
/// macOS's user database; nothing about the person comes from the message.
public struct Person: Equatable, Sendable {
    public let uid: uid_t
    public let groups: Set<gid_t>
    /// Real path (no links), as the guard and the no-follow moves need.
    public let home: URL

    /// The admin group: only its members may use the helper. The approval covers the whole Mac, so without this a
    /// standard account could remove apps without an administrator's password.
    public static let adminGroup: gid_t = 80

    public var isAdmin: Bool { groups.contains(Person.adminGroup) }
    /// The person's own Trash. The helper names items in it by path: it can't list it.
    public var trash: URL { home.appendingPathComponent(".Trash") }

    public init(uid: uid_t, groups: Set<gid_t>, home: URL) {
        self.uid = uid; self.groups = groups; self.home = home
    }

    /// From macOS's user database, or nil for a user ID it doesn't know or one without a usable home.
    public static func lookup(uid: uid_t) -> Person? {
        // The name and home point into `buffer`, so everything that reads them stays inside its lifetime.
        var buffer = [CChar](repeating: 0, count: 16_384)
        return buffer.withUnsafeMutableBufferPointer { raw -> Person? in
            guard let base = raw.baseAddress else { return nil }
            var pw = passwd(), result: UnsafeMutablePointer<passwd>?
            guard getpwuid_r(uid, &pw, base, raw.count, &result) == 0, result != nil,
                  let namePtr = pw.pw_name, let homePtr = pw.pw_dir,
                  let home = realPath(String(cString: homePtr)) else { return nil }
            var count: Int32 = 64
            var groups = [Int32](repeating: 0, count: Int(count))
            while getgrouplist(namePtr, Int32(bitPattern: pw.pw_gid), &groups, &count) == -1 {
                guard count < 4096 else { return nil }
                count *= 2
                groups = [Int32](repeating: 0, count: Int(count))
            }
            return Person(uid: uid, groups: Set(groups.prefix(Int(count)).map { gid_t(bitPattern: $0) } + [pw.pw_gid]),
                          home: URL(fileURLWithPath: home, isDirectory: true))
        }
    }

    /// The path with every link resolved, `/private` kept (Foundation drops it, which the no-follow moves refuse).
    public static func realPath(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }
}

/// What the helper decides, from facts read from the handles it opened (`SafeMove`). Pure, so tests give it
/// made-up facts: they don't run as root.
public struct HelperPolicy: Sendable {
    public let person: Person
    /// Real paths of the Applications folders (`/Applications`, the person's `~/Applications`).
    public let applicationFolders: [URL]
    /// Who protected items belong to: root. Tests pass their own user ID.
    public let protectedOwner: uid_t
    /// Who the Trash must belong to: the person. Tests, whose made-up person owns nothing, pass their own user ID.
    public let trashOwner: uid_t
    /// The Dustbunny app the helper sits in, which it never removes. The helper reads it from its own bundle.
    public let ownApp: FileID

    /// An item on disk: its device and file number.
    public struct FileID: Equatable, Sendable {
        public let device: Int64
        public let fileNumber: UInt64
        public init(device: Int64, fileNumber: UInt64) { self.device = device; self.fileNumber = fileNumber }
        public init(_ s: stat) { self.init(device: Int64(s.st_dev), fileNumber: UInt64(s.st_ino)) }
    }

    public init(person: Person, applicationFolders: [URL], ownApp: FileID, protectedOwner: uid_t = 0,
                trashOwner: uid_t? = nil) {
        self.person = person
        self.applicationFolders = applicationFolders
        self.ownApp = ownApp
        self.protectedOwner = protectedOwner
        self.trashOwner = trashOwner ?? person.uid
    }

    /// The guard for this person: their home, the Applications folders, no temp folders, nothing in their settings.
    public var pathGuard: PathGuard {
        PathGuard(home: person.home, applicationFolders: applicationFolders, testSettings: false)
    }

    /// Where a protected item may be (source of a move, or place to put one back): in an Applications folder only
    /// a whole app directly inside; anywhere else only what the guard allows in the person's home.
    public func checkPlace(_ url: URL) -> HelperRefusal? {
        let parent = url.deletingLastPathComponent().path
        let inApps = applicationFolders.contains { url.path.hasPrefix($0.path + "/") }
        if inApps {
            let direct = applicationFolders.contains { $0.path == parent }
            return direct && url.pathExtension.lowercased() == "app" ? nil : .notWholeApp
        }
        return url.path.hasPrefix(person.home.path + "/") ? nil : .outsideGuard
    }

    /// May the item at `url` (read through handles: `item` with `lstat`, `parent` its folder) go to the Trash for
    /// this person?
    public func checkMove(_ url: URL, item: stat, parent: stat) -> HelperRefusal? {
        guard person.isAdmin else { return .notAdmin }
        if FileID(item) == ownApp { return .isDustbunny }
        if let refusal = checkPlace(url) { return refusal }
        if item.st_flags & UInt32(SF_RESTRICTED) != 0 { return .systemProtected }
        if item.st_flags & UInt32(SF_IMMUTABLE | SF_APPEND) != 0 { return .systemLocked }
        guard item.st_uid == protectedOwner else { return .notRootOwned }
        let facts = MoveCheck.facts(item: item, parent: parent, uid: person.uid, groups: person.groups)
        guard MoveCheck.needsPassword(facts) else { return .notProtected }
        return nil
    }

    /// May the item that sits in the person's Trash (`item`, read with `lstat`) go back to `destination`?
    /// `history.json` is only a hint: any program of the person's can edit it, so everything is checked again.
    public func checkPutBack(trashed: URL, item: stat, fileNumber: UInt64, destination: URL) -> HelperRefusal? {
        guard person.isAdmin else { return .notAdmin }
        guard trashed.deletingLastPathComponent().path == person.trash.path else { return .notInTrash }
        guard UInt64(item.st_ino) == fileNumber else { return .changed }
        guard item.st_uid == protectedOwner else { return .notRootOwned }
        if let refusal = checkPlace(destination) { return refusal }
        do { try pathGuard.checkDestination(destination) } catch { return .outsideGuard }
        return nil
    }

    /// A name for the Trash: one plain file name, not hidden tricks like `..` or a slash.
    public static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
            && name.utf8.count <= 255
    }

    /// The name with the time added, as Finder does when a name is taken in the Trash.
    public static func timedName(_ name: String, at date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH.mm.ss"
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        let timed = "\(stem) \(f.string(from: date))"
        return ext.isEmpty ? timed : timed + "." + ext
    }
}
