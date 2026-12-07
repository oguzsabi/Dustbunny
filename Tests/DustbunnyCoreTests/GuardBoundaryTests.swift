import XCTest
@testable import DustbunnyCore

/// Phase 23: every place PathGuard protects, listed here rather than read from PathGuard, so taking a protection
/// out of PathGuard fails a test. Fixtures only.
final class GuardBoundaryTests: XCTestCase {
    var h: FakeHome!
    var g: PathGuard { h.pathGuard }

    override func setUpWithError() throws { h = try FakeHome() }
    override func tearDownWithError() throws { h.remove() }

    func assertRefused(_ rel: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let u = h.home.appendingPathComponent(rel)
        if !FileManager.default.fileExists(atPath: u.path) { try h.put(rel, bytes: 10) }
        XCTAssertThrowsError(try g.check(u), rel, file: file, line: line) {
            if case .protectedFolder = $0 as? GuardError {} else { XCTFail("\(rel): \($0)", file: file, line: line) }
        }
    }

    func assertAllowed(_ rel: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let u = try h.put(rel, bytes: 10)
        XCTAssertNoThrow(try g.check(u), rel, file: file, line: line)
    }

    static let protectedTrees = [
        "Library/Keychains", "Library/Mobile Documents", "Library/CloudStorage", "Library/Mail", "Library/Messages",
        "Library/Preferences", "Library/Accounts", ".ssh", ".gnupg", ".Trash", "Library/Application Support/AddressBook",
        "Library/Calendars", "Library/Application Support/MobileSync", "Library/Application Support/CallHistoryDB",
        "Library/Application Support/com.apple.TCC", "Library/HomeKit", "Library/Photos", "Library/Passes",
    ]

    func testEveryProtectedTreeIsRefusedWithWhatsInside() throws {
        for tree in GuardBoundaryTests.protectedTrees {
            try assertRefused(tree + "/inside/file")
            try assertRefused(tree)
        }
    }

    static let mainFolders = [
        "Library", "Library/Application Support", "Library/Caches", "Library/Logs", "Library/Developer",
        "Library/Developer/Xcode", "Library/Preferences", "Library/Containers", "Library/Group Containers",
        "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Applications", "Developer",
        ".Trash", ".config", ".local", ".cache",
    ]

    func testEveryMainFolderIsRefused() throws {
        for rel in GuardBoundaryTests.mainFolders {
            try FileManager.default.createDirectory(at: h.home.appendingPathComponent(rel), withIntermediateDirectories: true)
            try assertRefused(rel)
            // Only the folder itself; what's inside may go, unless the whole tree is protected.
            if !GuardBoundaryTests.protectedTrees.contains(rel) { try assertAllowed(rel + "/something/file") }
        }
    }

    // Protection is by folder, not by name prefix: these only start like a protected folder.
    func testNamesThatOnlyStartLikeAProtectedFolderAreAllowed() throws {
        for rel in [".sshfoo/key", "Library/Keychains-old/x", "Library/Mailbox/x", "Library/Safari Extensions/x",
                    "Documents2/x", "Library/Preferences Backup/x"] {
            try assertAllowed(rel)
        }
    }

    func testDotDotCantReachAProtectedFolder() throws {
        try h.put(".ssh/id_ed25519", bytes: 10)
        try FileManager.default.createDirectory(at: h.home.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: h.home.appendingPathComponent("Library/Caches/x"), withIntermediateDirectories: true)
        let sneaky = h.home.appendingPathComponent("Library/Caches/../../.ssh/id_ed25519")
        XCTAssertThrowsError(try g.check(sneaky))
        XCTAssertThrowsError(try g.check(h.home.appendingPathComponent("Library/Caches/x/../../../Documents")))
        // Ending in "..": the item is the folder above, here Library and the home folder itself.
        XCTAssertThrowsError(try g.check(h.home.appendingPathComponent("Library/Caches/..")))
        XCTAssertThrowsError(try g.check(h.home.appendingPathComponent("Documents/..")))
        try h.put("elsewhere/file", bytes: 10, in: h.root)
        XCTAssertThrowsError(try g.check(h.home.appendingPathComponent("Library/Caches/../../../elsewhere/file"))) {
            XCTAssertEqual($0 as? GuardError, .outsideAllowedFolders)
        }
    }

    // The exceptions inside Mail and Apple's app data are exact: their neighbours stay protected.
    func testMailAndAppleAppDataExceptionsAreExact() throws {
        try assertAllowed("Library/Mail/V2/ACC/INBOX.mbox/UUID/Data/Attachments/1/2/file.pdf")
        try assertRefused("Library/Mail/MailData/Envelope Index")
        try assertRefused("Library/Mail/V2/ACC/INBOX.mbox/UUID/Data/Messages/1.emlx")
        try assertAllowed("Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies")
        try assertRefused("Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies-old")
        try assertRefused("Library/Containers/com.apple.Safari/Data/Library/Cookies/Other.binarycookies")
        try assertAllowed("Library/Containers/com.apple.mail/Data/Library/Mail Downloads/ABC/file.zip")
        try assertRefused("Library/Containers/com.apple.mail/Data/Library/Mail Downloads Old/file.zip")
        for f in ["History.db", "History.db-wal", "History.db-shm"] { try assertAllowed("Library/Safari/\(f)") }
        try assertRefused("Library/Safari/History.db.bak")
    }

    // Put back checks where it puts things, which needn't exist yet.
    func testPutBackChecksTheDestination() throws {
        XCTAssertNoThrow(try g.checkDestination(h.home.appendingPathComponent("Library/Caches/new/file")))
        XCTAssertNoThrow(try g.checkDestination(h.apps.appendingPathComponent("Some.app/Contents/Resources/x")),
                         "putting a piece back repairs the app")
        for rel in [".ssh/authorized_keys", "Library/Keychains/x", "Documents", "Library/Preferences/x.plist"] {
            XCTAssertThrowsError(try g.checkDestination(h.home.appendingPathComponent(rel)), rel)
        }
        XCTAssertThrowsError(try g.checkDestination(h.root.appendingPathComponent("elsewhere/file"))) {
            XCTAssertEqual($0 as? GuardError, .outsideAllowedFolders)
        }
    }
}
