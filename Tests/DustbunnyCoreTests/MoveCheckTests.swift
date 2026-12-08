import XCTest
@testable import DustbunnyCore

/// Items only Finder can move, with a password: App Store apps (owned by macOS's system account) and files made
/// with `sudo`. Root's ownership is made up in `Facts`; on disk only your own files and the read-only /usr are used.
final class MoveCheckTests: XCTestCase {
    var root_: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root_ = fm.temporaryDirectory.appendingPathComponent("dustbunny-movecheck-\(UUID().uuidString)")
        try fm.createDirectory(at: root_, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // Unlock and make writable again, or the temporary folder can't be removed.
        let e = fm.enumerator(atPath: root_.path)
        let all = [root_.path] + (e?.allObjects as? [String] ?? []).map { root_.appendingPathComponent($0).path }
        for p in all { chflags(p, 0); chmod(p, 0o755) }
        try? fm.removeItem(at: root_)
    }

    func make(_ rel: String, folder: Bool = false) throws -> URL {
        let u = root_.appendingPathComponent(rel)
        try fm.createDirectory(at: folder ? u : u.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !folder { try Data(count: 10).write(to: u) }
        return u
    }

    let me: uid_t = 501, root: uid_t = 0

    func facts(item: uid_t? = nil, parent: uid_t? = nil, folder: Bool = true, itemWritable: Bool = true,
               parentWritable: Bool = true, sticky: Bool = false, systemLocked: Bool = false) -> MoveCheck.Facts {
        MoveCheck.Facts(me: me, itemOwner: item ?? me, parentOwner: parent ?? me, isFolder: folder,
                        itemWritable: itemWritable, parentWritable: parentWritable, parentSticky: sticky,
                        systemLocked: systemLocked)
    }

    // /Applications/iMovie.app: owned by root, not writable by you, in a folder you can write to (admin group).
    func testAnAppStoreAppNeedsAPassword() {
        XCTAssertTrue(MoveCheck.needsPassword(facts(item: root, parent: root, itemWritable: false)))
        // A file owned by root in your folder moves without one: only the folder's entry changes.
        XCTAssertFalse(MoveCheck.needsPassword(facts(item: root, folder: false, itemWritable: false)))
    }

    // ~/.npm/_cacache/x after `sudo npm`: root's folder you can't write to holds it.
    func testAnItemInRootsFolderNeedsAPassword() {
        XCTAssertTrue(MoveCheck.needsPassword(facts(item: root, parent: root, folder: false, parentWritable: false)))
    }

    // Someone else's item in a sticky folder (/Users/Shared): only its owner may move it.
    func testSomeoneElsesItemInAStickyFolderNeedsAPassword() {
        XCTAssertTrue(MoveCheck.needsPassword(facts(item: 502, parent: root, folder: false, sticky: true)))
        XCTAssertFalse(MoveCheck.needsPassword(facts(parent: root, folder: false, sticky: true)), "your own")
    }

    func testASystemLockedItemNeedsAPassword() {
        XCTAssertTrue(MoveCheck.needsPassword(facts(systemLocked: true)))
    }

    // Your own read-only or locked things stay with Clean up, which can still move them; not greyed out.
    func testYourOwnItemsNeverNeedAPassword() {
        XCTAssertFalse(MoveCheck.needsPassword(facts()))
        XCTAssertFalse(MoveCheck.needsPassword(facts(itemWritable: false)))
        XCTAssertFalse(MoveCheck.needsPassword(facts(folder: false, parentWritable: false)))
    }

    // The same answers from the disk.
    func testYourOwnFilesOnDisk() throws {
        XCTAssertFalse(MoveCheck.needsPassword(try make("Caches/blob")))
        let ro = try make("ReadOnly", folder: true)
        chmod(ro.path, 0o555)
        XCTAssertFalse(MoveCheck.needsPassword(ro))
        let locked = try make("Locked/blob")
        XCTAssertEqual(chflags(locked.path, UInt32(UF_IMMUTABLE)), 0)
        XCTAssertFalse(MoveCheck.needsPassword(locked))
        XCTAssertEqual(MoveCheck.facts(ro)?.itemWritable, false)
        XCTAssertEqual(MoveCheck.facts(ro)?.itemOwner, getuid())
    }

    // Every Mac has /usr: root's, in root's "/", which you can't write to. Only read here.
    func testARealRootOwnedFolderNeedsAPassword() throws {
        let usr = URL(fileURLWithPath: "/usr")
        let f = try XCTUnwrap(MoveCheck.facts(usr))
        XCTAssertEqual(f.itemOwner, 0)
        XCTAssertTrue(MoveCheck.needsPassword(usr))
    }

    // A link is moved, not what it points to.
    func testALinkToARootFolderIsYours() throws {
        let link = root_.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/usr"))
        XCTAssertFalse(MoveCheck.needsPassword(link))
    }

    // An item reached through a linked folder (as /tmp is /private/tmp) is judged by the folder it is really in:
    // the link itself has none of that folder's rules, like the sticky bit.
    func testAnItemInALinkedFolderIsJudgedByTheRealFolder() throws {
        let real = try make("shared", folder: true)
        XCTAssertEqual(chmod(real.path, 0o1777), 0)
        let link = root_.appendingPathComponent("shared-link")
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        let item = link.appendingPathComponent("a.txt")
        try Data(count: 10).write(to: item)
        let f = try XCTUnwrap(MoveCheck.facts(item))
        XCTAssertTrue(f.parentSticky)
        XCTAssertTrue(f.parentWritable)
    }

    func testAnItemThatIsGoneIsLeftToCleanUp() {
        XCTAssertFalse(MoveCheck.needsPassword(root_.appendingPathComponent("nothing-here")))
    }

    // Finder renames an item whose name is taken in the Trash; the file number finds it.
    func testWhereFinderPutAnItemIsFoundByItsFileNumber() throws {
        let trash = try make("Trash", folder: true)
        let moved = try make("Trash/iMovie 12.08.31.app", folder: true)
        _ = try make("Trash/iMovie.app", folder: true)
        let id = try XCTUnwrap(Cleaner.fileID(moved.path))
        XCTAssertEqual(MoveCheck.landed(fileID: id, in: trash)?.lastPathComponent, "iMovie 12.08.31.app")
        XCTAssertNil(MoveCheck.landed(fileID: id, in: root_.appendingPathComponent("no-trash")))
    }
}
