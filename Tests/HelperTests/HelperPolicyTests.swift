import XCTest
@testable import DustbunnyHelperKit
@testable import DustbunnyCore

/// What the helper agrees to move, decided from made-up facts (tests don't run as root).
final class HelperPolicyTests: XCTestCase {
    private var world: HelperWorld!
    private let rootDir = madeUpStat(owner: 0, group: 80, mode: S_IFDIR | 0o775)
    private let rootApp = madeUpStat(owner: 0, group: 0, mode: S_IFDIR | 0o755)

    override func setUpWithError() throws { world = try HelperWorld() }
    override func tearDown() { world.remove() }

    private func policy(_ person: Person? = nil) -> HelperPolicy {
        HelperPolicy(person: person ?? world.person, applicationFolders: [world.apps], ownApp: HelperWorld.noApp, protectedOwner: 0)
    }

    private var appURL: URL { world.apps.appendingPathComponent("iMovie.app") }

    func testARootOwnedAppTheAdminCantMoveIsAccepted() {
        XCTAssertNil(policy().checkMove(appURL, item: rootApp, parent: rootDir))
    }

    func testOnlyRootOwnedProtectedItems() {
        // Someone else's (not root's) item: refused, even where the person can't reach it.
        let someoneElses = madeUpStat(owner: 501, mode: S_IFDIR | 0o755)
        XCTAssertEqual(policy().checkMove(appURL, item: someoneElses, parent: rootDir), .notRootOwned)
        // The person's own: refused (Clean up moves it).
        let own = madeUpStat(owner: world.person.uid, mode: S_IFDIR | 0o755)
        XCTAssertEqual(policy().checkMove(appURL, item: own, parent: rootDir), .notRootOwned)
        // Root's file in a folder the person may write to: they can move it alone, so no helper.
        let file = world.home.appendingPathComponent("Downloads/made-with-sudo.log")
        let rootFile = madeUpStat(owner: 0, mode: S_IFREG | 0o644)
        let personsFolder = madeUpStat(owner: world.person.uid, mode: S_IFDIR | 0o755)
        XCTAssertEqual(policy().checkMove(file, item: rootFile, parent: personsFolder), .notProtected)
        // A root-owned folder there can't move without write access to itself (its ".." changes): accepted.
        let rootFolder = madeUpStat(owner: 0, mode: S_IFDIR | 0o755)
        XCTAssertNil(policy().checkMove(file, item: rootFolder, parent: personsFolder))
    }

    func testOnlyWholeAppsInApplications() {
        let p = policy()
        let inside = appURL.appendingPathComponent("Contents/MacOS/iMovie")
        XCTAssertEqual(p.checkMove(inside, item: rootApp, parent: rootApp), .notWholeApp)
        let notAnApp = world.apps.appendingPathComponent("Utilities")
        XCTAssertEqual(p.checkMove(notAnApp, item: rootApp, parent: rootDir), .notWholeApp)
        let nested = world.apps.appendingPathComponent("Utilities/Thing.app")
        XCTAssertEqual(p.checkMove(nested, item: rootApp, parent: rootDir), .notWholeApp)
        XCTAssertEqual(p.checkPlace(world.apps), .outsideGuard, "the Applications folder itself")
        XCTAssertNil(p.checkPlace(world.apps.appendingPathComponent("Pages.APP")))
    }

    func testNeverDustbunnyItself() {
        let own = world.apps.appendingPathComponent("Dustbunny.app")
        let itself = HelperPolicy(person: world.person, applicationFolders: [world.apps],
                                  ownApp: HelperPolicy.FileID(rootApp), protectedOwner: 0)
        XCTAssertEqual(itself.checkMove(own, item: rootApp, parent: rootDir), .isDustbunny)
        XCTAssertNil(policy().checkMove(own, item: rootApp, parent: rootDir), "another app with that name")
    }

    func testLockedAndSystemItemsStay() {
        let locked = madeUpStat(owner: 0, mode: S_IFDIR | 0o755, flags: UInt32(SF_IMMUTABLE))
        XCTAssertEqual(policy().checkMove(appURL, item: locked, parent: rootDir), .systemLocked)
        let appendOnly = madeUpStat(owner: 0, mode: S_IFDIR | 0o755, flags: UInt32(SF_APPEND))
        XCTAssertEqual(policy().checkMove(appURL, item: appendOnly, parent: rootDir), .systemLocked)
        let sip = madeUpStat(owner: 0, mode: S_IFDIR | 0o755, flags: UInt32(SF_RESTRICTED))
        XCTAssertEqual(policy().checkMove(appURL, item: sip, parent: rootDir), .systemProtected)
    }

    func testStandardAccountIsRefused() {
        let standard = Person(uid: world.person.uid, groups: [20], home: world.home)
        XCTAssertEqual(policy(standard).checkMove(appURL, item: rootApp, parent: rootDir), .notAdmin)
        let trashed = world.trash.appendingPathComponent("iMovie.app")
        XCTAssertEqual(policy(standard).checkPutBack(trashed: trashed, item: rootApp, fileNumber: 1, destination: appURL),
                       .notAdmin)
    }

    func testGuardRunsWithTheCallersHome() {
        let p = policy()
        XCTAssertEqual(p.checkPlace(URL(fileURLWithPath: "/etc/hosts")), .outsideGuard)
        XCTAssertEqual(p.checkPlace(world.elsewhere.appendingPathComponent("x")), .outsideGuard, "another home")
        XCTAssertNil(p.checkPlace(world.home.appendingPathComponent("Downloads/x")))
        // A home that only starts like the person's is someone else's.
        let lookalike = URL(fileURLWithPath: world.home.path + "2/Downloads/x")
        XCTAssertEqual(p.checkPlace(lookalike), .outsideGuard)
    }

    func testPutBackChecksEverythingAgain() {
        let p = policy()
        let trashed = world.trash.appendingPathComponent("iMovie.app")
        let item = madeUpStat(owner: 0, mode: S_IFDIR | 0o755, ino: 77)
        XCTAssertNil(p.checkPutBack(trashed: trashed, item: item, fileNumber: 77, destination: appURL))
        // Edited history: not in the Trash, another item, not root's, or somewhere it may not go.
        let notTrashed = world.home.appendingPathComponent("Documents/secret")
        XCTAssertEqual(p.checkPutBack(trashed: notTrashed, item: item, fileNumber: 77, destination: appURL), .notInTrash)
        let deeper = world.trash.appendingPathComponent("folder/iMovie.app")
        XCTAssertEqual(p.checkPutBack(trashed: deeper, item: item, fileNumber: 77, destination: appURL), .notInTrash)
        XCTAssertEqual(p.checkPutBack(trashed: trashed, item: item, fileNumber: 78, destination: appURL), .changed)
        let personsOwn = madeUpStat(owner: world.person.uid, mode: S_IFDIR | 0o755, ino: 77)
        XCTAssertEqual(p.checkPutBack(trashed: trashed, item: personsOwn, fileNumber: 77, destination: appURL),
                       .notRootOwned)
        for bad in ["/etc/hosts", world.apps.path + "/Utilities/iMovie.app", world.home.path + "/Library/Keychains/x"] {
            XCTAssertNotNil(p.checkPutBack(trashed: trashed, item: item, fileNumber: 77,
                                           destination: URL(fileURLWithPath: bad)), bad)
        }
    }

    func testTrashNames() {
        for good in ["iMovie.app", "a b", ".hidden", "über.txt"] { XCTAssertTrue(HelperPolicy.isPlainName(good), good) }
        for bad in ["", ".", "..", "a/b", "/abs", "a\0b", String(repeating: "x", count: 256)] {
            XCTAssertFalse(HelperPolicy.isPlainName(bad), bad)
        }
        let date = Date(timeIntervalSince1970: 0)
        let timed = HelperPolicy.timedName("iMovie.app", at: date)
        XCTAssertTrue(timed.hasPrefix("iMovie ") && timed.hasSuffix(".app") && timed != "iMovie.app", timed)
        XCTAssertTrue(HelperPolicy.timedName("README", at: date).hasPrefix("README "))
    }

    func testPersonComesFromTheUserDatabase() throws {
        let me = try XCTUnwrap(Person.lookup(uid: getuid()))
        XCTAssertEqual(me.home.path, Person.realPath(NSHomeDirectory()))
        XCTAssertTrue(me.groups.contains(getgid()))
        XCTAssertNil(Person.lookup(uid: HelperWorld.personUID), "a user ID nobody has")
    }
}
