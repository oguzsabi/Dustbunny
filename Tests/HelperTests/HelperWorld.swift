import Foundation
@testable import DustbunnyHelperKit

/// A made-up Mac for the helper's tests: a home with a Trash and an Applications folder, at real paths (no links:
/// the helper's moves refuse them, and the temporary folder is reached through `/var`, a link to `/private/var`).
/// Tests don't run as root, so "root" here is the test's own user ID, and the person is someone else: everything the
/// test makes belongs to "root" and is out of the person's reach, as App Store apps are.
struct HelperWorld {
    let root: URL
    let home: URL
    let trash: URL
    let apps: URL
    /// Outside home and Applications.
    let elsewhere: URL
    let person: Person
    let me = getuid()
    private let fm = FileManager.default

    /// A user ID nobody on the Mac has.
    static let personUID: uid_t = 4_000_123
    /// Stands for "the helper's own app" where no test needs it: no item has this file number.
    static let noApp = HelperPolicy.FileID(device: -1, fileNumber: 0)
    /// The app the helper sits in, which it never removes.
    var ownApp = HelperWorld.noApp

    init(admin: Bool = true) throws {
        let base = fm.temporaryDirectory.appendingPathComponent("dustbunny-helper-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: Person.realPath(base.path)!, isDirectory: true)
        home = root.appendingPathComponent("home")
        trash = home.appendingPathComponent(".Trash")
        apps = root.appendingPathComponent("Applications")
        elsewhere = root.appendingPathComponent("elsewhere")
        for d in [home, trash, apps, elsewhere] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        }
        person = Person(uid: HelperWorld.personUID, groups: admin ? [Person.adminGroup, 20] : [20], home: home)
    }

    var policy: HelperPolicy {
        HelperPolicy(person: person, applicationFolders: [apps], ownApp: ownApp, protectedOwner: me, trashOwner: me)
    }

    var mover: SafeMove {
        var m = SafeMove(policy: policy)
        m.now = { Date(timeIntervalSince1970: 1_800_000_000) }
        m.holding = root.appendingPathComponent("Put back").path
        return m
    }

    /// An app folder with a program inside, directly in Applications (or `in`).
    @discardableResult
    func app(_ name: String, in folder: URL? = nil) throws -> URL {
        let u = (folder ?? apps).appendingPathComponent(name)
        try fm.createDirectory(at: u.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o755])
        try Data("app".utf8).write(to: u.appendingPathComponent("Contents/MacOS/program"))
        return u
    }

    @discardableResult
    func file(_ url: URL, _ text: String = "data") throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Device and file number of the item itself.
    func id(_ url: URL) -> (device: Int64, fileNumber: UInt64)? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        return (Int64(st.st_dev), UInt64(st.st_ino))
    }

    func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }

    func remove() { try? fm.removeItem(at: root) }
}

/// A `stat` with only the fields the policy reads.
func madeUpStat(owner: uid_t, group: gid_t = 0, mode: mode_t, flags: UInt32 = 0, ino: UInt64 = 1) -> stat {
    var s = stat()
    s.st_uid = owner
    s.st_gid = group
    s.st_mode = mode
    s.st_flags = flags
    s.st_ino = ino
    return s
}
