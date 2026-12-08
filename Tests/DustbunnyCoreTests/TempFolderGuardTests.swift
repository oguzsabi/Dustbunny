import XCTest
@testable import DustbunnyCore

/// Phase 11: the one place outside home the guard allows, your own Claude Code temp folder (`/private/tmp/claude-<uid>`).
/// Only what's inside it may move, and only while it's a real folder that you own and no one else can write to.
/// A fake temp folder stands in for `/private/tmp`; the real one is never touched.
final class TempFolderGuardTests: XCTestCase {
    var h: FakeHome!
    let fm = FileManager.default

    override func setUpWithError() throws { h = try FakeHome() }
    override func tearDownWithError() throws {
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.claudeTemp.path)
        h.remove()
    }

    func put(_ rel: String) throws -> URL { try h.put(rel, in: h.claudeTemp) }

    func skipOnCaseSensitiveDisk() throws {
        let sensitive = try h.tmp.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
        if sensitive == true { throw XCTSkip("these cases need a case-insensitive disk") }
    }

    func assertGuardRefuses(_ url: URL, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try h.pathGuard.check(url), url.path, file: file, line: line)
    }

    func testWhatsInsideMayMove() throws {
        let session = try put("-Users-me-www-site/tasks/out.txt")
        XCTAssertNoThrow(try h.pathGuard.check(session.deletingLastPathComponent().deletingLastPathComponent()))
        XCTAssertNoThrow(try h.pathGuard.check(session))
    }

    func testTheFolderItselfNeverMoves() throws {
        _ = try put("a/file")
        XCTAssertThrowsError(try h.pathGuard.check(h.claudeTemp)) { XCTAssertEqual($0 as? GuardError, .outsideAllowedFolders) }
    }

    func testOtherTempFoldersAreRefused() throws {
        for rel in ["claude-0/x", "claude-\(getuid())-other/x", "other/x", "x"] {
            assertGuardRefuses(try h.put(rel, in: h.tmp))
        }
        // No temp folder given (as before phase 11): nothing outside home may move.
        let inside = try put("a/file")
        XCTAssertThrowsError(try PathGuard(home: h.home, applicationFolders: [h.apps]).check(inside)) {
            XCTAssertEqual($0 as? GuardError, .outsideAllowedFolders)
        }
    }

    func testAFolderOthersCanWriteToIsRefused() throws {
        let item = try put("a/file")
        for mode in [0o777, 0o770, 0o702] {
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: h.claudeTemp.path)
            assertGuardRefuses(item)
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: h.claudeTemp.path)
        XCTAssertNoThrow(try h.pathGuard.check(item), "others may read, as with a folder made under umask 022")
    }

    // A link in place of the folder (anyone can make one in /private/tmp), here to a folder in home: a path through
    // it is refused, though the folder behind it is one the guard would otherwise allow.
    func testAFolderThatIsALinkIsRefused() throws {
        let elsewhere = h.home.appendingPathComponent("Library/Caches/elsewhere")
        let item = try h.put("a/file", in: elsewhere)
        try fm.removeItem(at: h.claudeTemp)
        try fm.createSymbolicLink(at: h.claudeTemp, withDestinationURL: elsewhere)
        XCTAssertFalse(PathGuard.isOwnPrivateFolder(h.claudeTemp))
        assertGuardRefuses(h.claudeTemp.appendingPathComponent("a/file"))
        XCTAssertThrowsError(try h.pathGuard.checkDestination(h.claudeTemp.appendingPathComponent("a/other")))
        XCTAssertNoThrow(try h.pathGuard.check(item), "the same file, asked for by its own path")
    }

    // A temp folder can't stand for home, a folder in it, an Applications folder, or a folder not named for you.
    func testOnlyAFolderNamedForYouOutsideHomeIsATempFolder() throws {
        let mine = try h.put("a/file", in: h.tmp.appendingPathComponent("other")).deletingLastPathComponent().deletingLastPathComponent()
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mine.path)
        let asked: [URL] = [h.home, h.home.appendingPathComponent("Library/Caches/x-\(getuid())"), h.apps, h.root, mine]
        let g = PathGuard(home: h.home, applicationFolders: [h.apps], tempFolders: asked + [h.claudeTemp])
        XCTAssertEqual(g.tempFolders.map(\.lastPathComponent), [h.claudeTemp.lastPathComponent])
        assertRefused(g, mine.appendingPathComponent("a/file"))
    }

    func assertRefused(_ g: PathGuard, _ url: URL, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try g.check(url), url.path, file: file, line: line)
    }

    // Spelled differently, the folder a path goes through must still be the temp folder on disk.
    func testTheSameFolderIsJudgedOnDiskNotByName() throws {
        let other = h.tmp.appendingPathComponent("twin-\(getuid())")
        try fm.createDirectory(at: other, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(PathGuard.isSameFolder(h.claudeTemp.path, "/private" + h.claudeTemp.resolvingSymlinksInPath().path))
        XCTAssertFalse(PathGuard.isSameFolder(h.claudeTemp.path, other.path))
        XCTAssertFalse(PathGuard.isSameFolder(h.claudeTemp.path, h.tmp.appendingPathComponent("missing").path))
    }

    func testOnlyYourOwnFolderCounts() {
        let me = getuid()
        XCTAssertTrue(PathGuard.ownsPrivateFolder(mode: S_IFDIR | 0o700, owner: me, uid: me))
        XCTAssertFalse(PathGuard.ownsPrivateFolder(mode: S_IFDIR | 0o700, owner: me + 1, uid: me), "someone else's")
        XCTAssertFalse(PathGuard.ownsPrivateFolder(mode: S_IFREG | 0o600, owner: me, uid: me), "a file")
        XCTAssertFalse(PathGuard.ownsPrivateFolder(mode: S_IFLNK | 0o700, owner: me, uid: me), "a link")
        XCTAssertFalse(PathGuard.ownsPrivateFolder(mode: S_IFDIR | 0o720, owner: me, uid: me), "group can write")
    }

    // /tmp is /private/tmp, and Foundation drops "/private" from paths that exist: either spelling must match.
    func testBothSpellingsOfThePathMatch() throws {
        let item = try put("a/file")
        let real = h.claudeTemp.resolvingSymlinksInPath().path                 // /var/folders/… here
        XCTAssertTrue(real.hasPrefix("/var/"), real)
        let spelled = ["/private" + real, real]
        for given in spelled {
            let g = PathGuard(home: h.home, applicationFolders: [h.apps], tempFolders: [URL(fileURLWithPath: given)])
            for asked in spelled {
                XCTAssertNoThrow(try g.check(URL(fileURLWithPath: asked).appendingPathComponent("a/file")), "\(given) / \(asked)")
            }
        }
        XCTAssertTrue(fm.fileExists(atPath: item.path))
        XCTAssertEqual(PathGuard.withoutPrivate("/private/tmp/claude-501/x"), "/tmp/claude-501/x")
        XCTAssertEqual(PathGuard.withoutPrivate("/private/tmp"), "/tmp")
        XCTAssertEqual(PathGuard.withoutPrivate("/private/tmpfoo/x"), "/private/tmpfoo/x")
        XCTAssertEqual(PathGuard.withoutPrivate("/private/etc/x"), "/private/etc/x")
    }

    // Claude Code makes the folder after Dustbunny starts (after a restart, say): the guard was made with the path as
    // given, "/private" and all, and the folder must still match once it's there.
    func testAFolderMadeAfterTheGuardMatches() throws {
        try fm.removeItem(at: h.claudeTemp)
        let given = URL(fileURLWithPath: "/private" + h.claudeTemp.resolvingSymlinksInPath().path)
        let g = PathGuard(home: h.home, applicationFolders: [h.apps], tempFolders: [given])
        try fm.createDirectory(at: h.claudeTemp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertNoThrow(try g.check(try put("a/file")))
    }

    // On a case-insensitive disk CLAUDE-501 is the same folder: matched the same way, and refused the same way.
    func testLetterCaseDoesntGetAroundTheCheck() throws {
        try skipOnCaseSensitiveDisk()
        _ = try put("a/file")
        let shouted = h.tmp.appendingPathComponent(h.claudeTemp.lastPathComponent.uppercased()).appendingPathComponent("a/file")
        XCTAssertNoThrow(try h.pathGuard.check(shouted))
        try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: h.claudeTemp.path)
        assertGuardRefuses(shouted)
    }

    // A link in its place spelled in other letters, into home: the path as written still names the temp folder.
    func testALinkSpelledInOtherLettersIsRefused() throws {
        try skipOnCaseSensitiveDisk()
        let elsewhere = h.home.appendingPathComponent("Library/Caches/elsewhere")
        _ = try h.put("a/file", in: elsewhere)
        try fm.removeItem(at: h.claudeTemp)
        let shouted = h.tmp.appendingPathComponent(h.claudeTemp.lastPathComponent.uppercased())
        try fm.createSymbolicLink(at: shouted, withDestinationURL: elsewhere)
        assertGuardRefuses(shouted.appendingPathComponent("a/file"))
    }

    // Put back into folders inside the temp folder that are gone too: the path keeps "/private" (Foundation drops it
    // only from paths that exist), and must still be judged as inside the temp folder.
    func testPutBackIntoFoldersThatAreGoneSpelledWithPrivate() throws {
        let real = h.claudeTemp.resolvingSymlinksInPath().path                 // /var/folders/… here
        for spelled in ["/private" + real, real] {
            let deep = URL(fileURLWithPath: spelled).appendingPathComponent("gone/deeper/out.txt")
            XCTAssertNoThrow(try h.pathGuard.checkDestination(deep), deep.path)
        }
    }

    func testPutBackWhileTheFolderIsThere() throws {
        XCTAssertNoThrow(try h.pathGuard.checkDestination(h.claudeTemp.appendingPathComponent("gone/out.txt")))
    }

    // macOS empties /private/tmp on restart. Put back doesn't make the folder again (it would be readable by others).
    func testPutBackAfterTheFolderIsGoneIsRefused() throws {
        try fm.removeItem(at: h.claudeTemp)
        XCTAssertThrowsError(try h.pathGuard.checkDestination(h.claudeTemp.appendingPathComponent("a/out.txt"))) {
            XCTAssertEqual($0 as? GuardError, .tempFolderNotYours)
            // Says what happened and where the item is, not "never touches this".
            XCTAssertEqual(Cleaner.explainRestore($0), "Its temporary folder is gone (macOS empties it when the Mac restarts) or isn't only yours. If it's in the Trash, drag it out in Finder.")
        }
    }

    func testCleanAndPutBack() async throws {
        let folder = try put("-Users-me-www-site/out.txt").deletingLastPathComponent()
        let f = Finding(ruleID: "x", area: .aiClutter, url: folder, title: "site", detail: "", bytes: 1, safety: .review)
        let session = await Cleaner(pathGuard: h.pathGuard, trasher: FakeTrasher(trashDir: h.trash)).clean([f])
        XCTAssertEqual(session.records.count, 1, "\(session.failures)")
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        let back = Cleaner.restore(session, trashFolders: [h.trash], pathGuard: h.pathGuard)
        XCTAssertEqual(back.restored, 1, "\(back.failures)")
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("out.txt").path))
    }
}
