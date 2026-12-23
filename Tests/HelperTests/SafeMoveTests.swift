import XCTest
@testable import DustbunnyHelperKit

/// The helper's moves on real files. "Root" is the test's own user and the person someone else (`HelperWorld`).
final class SafeMoveTests: XCTestCase {
    private var world: HelperWorld!

    override func setUpWithError() throws { world = try HelperWorld() }
    override func tearDown() { world.remove() }

    private func toTrash(_ url: URL, name: String? = nil, id: (Int64, UInt64)? = nil,
                         mover: SafeMove? = nil) -> Result<URL, HelperRefusal> {
        let (device, fileNumber) = id ?? world.id(url) ?? (0, 0)
        return (mover ?? world.mover).toTrash(url.path, device: device, fileNumber: fileNumber,
                                              trashName: name ?? url.lastPathComponent)
    }

    /// Names beyond plain letters pass the spelling check in either Unicode form: macOS may report the folder's
    /// name decomposed while the app sends it composed.
    func testNamesWithAccentsAndSymbolsMove() throws {
        let folder = try world.app("Caf\u{e9} Apps", in: world.home)
        for (i, spelling) in ["Caf\u{e9} Apps", "Cafe\u{301} Apps"].enumerated() {
            let item = try world.app("R\u{e9}sum\u{e9} \u{1F600} \(i).app", in: folder)
            let id = try XCTUnwrap(world.id(item))
            let path = world.home.path + "/" + spelling + "/" + item.lastPathComponent
            XCTAssertEqual(world.mover.toTrash(path, device: id.device, fileNumber: id.fileNumber,
                                               trashName: item.lastPathComponent).refusal, nil, spelling)
            XCTAssertFalse(world.exists(item))
        }
    }

    /// The app asks first, as the person: the same checks, nothing moves, and the path comes back spelled the way the
    /// helper takes it, so a finding spelled another way still goes through the helper.
    func testWouldMoveSpellsThePathAsTheHelperTakesIt() throws {
        let app = try world.app("iMovie.app")
        let id = try XCTUnwrap(world.id(app))
        let odd = URL(fileURLWithPath: world.apps.deletingLastPathComponent().path + "/"
                      + world.apps.lastPathComponent.uppercased() + "/./iMovie.app")
        XCTAssertEqual(toTrash(odd, id: id), .failure(.oddPath), "the helper itself takes only the exact spelling")
        let target = try world.mover.wouldMove(odd).get()
        XCTAssertEqual(target, SafeMove.Target(path: app.path, device: id.device, fileNumber: id.fileNumber))
        XCTAssertTrue(world.exists(app), "asking moves nothing")
        XCTAssertEqual(world.mover.toTrash(target.path, device: target.device, fileNumber: target.fileNumber,
                                           trashName: "iMovie.app").refusal, nil)
    }

    /// What the helper would refuse, the app hears before sending: then Finder asks, as before.
    func testWouldMoveRefusesWhatTheHelperRefuses() throws {
        let app = try world.app("iMovie.app")
        let loose = try world.file(world.apps.appendingPathComponent("notes.txt"))
        XCTAssertEqual(world.mover.wouldMove(loose).refusal, .notWholeApp)
        XCTAssertEqual(world.mover.wouldMove(world.apps.appendingPathComponent("Gone.app")).refusal, .gone)
        let standard = try HelperWorld(admin: false)
        defer { standard.remove() }
        XCTAssertEqual(standard.mover.wouldMove(try standard.app("iMovie.app")).refusal, .notAdmin)
        try FileManager.default.removeItem(at: world.trash)
        XCTAssertEqual(world.mover.wouldMove(app).refusal, .trashUnusable)
        XCTAssertTrue(world.exists(app))
    }

    /// The app may list a folder without looking in it; the helper always looks.
    func testAnAppThatHoldsAMediaLibraryStays() throws {
        let app = try world.app("iMovie.app")
        try world.file(app.appendingPathComponent("Own.photoslibrary/database/Photos.sqlite"))
        XCTAssertNoThrow(try world.policy.pathGuard.check(app, lookingInside: false))
        XCTAssertEqual(world.mover.wouldMove(app).refusal, .outsideGuard)
        XCTAssertEqual(toTrash(app), .failure(.outsideGuard))
        XCTAssertTrue(world.exists(app))
    }

    func testMovesIntoTheTrashAndKeepsTheFileNumber() throws {
        let app = try world.app("iMovie.app")
        let before = try XCTUnwrap(world.id(app))
        let landed = try toTrash(app).get()
        XCTAssertEqual(landed.path, world.trash.appendingPathComponent("iMovie.app").path)
        XCTAssertFalse(world.exists(app))
        XCTAssertEqual(world.id(landed)?.fileNumber, before.fileNumber)
        XCTAssertTrue(world.exists(landed.appendingPathComponent("Contents/MacOS/program")))
    }

    func testSwappedItemIsRefused() throws {
        let app = try world.app("iMovie.app")
        let real = try XCTUnwrap(world.id(app))
        XCTAssertEqual(toTrash(app, id: (real.device, real.fileNumber + 1)), .failure(.changed))
        XCTAssertEqual(toTrash(app, id: (real.device + 1, real.fileNumber)), .failure(.changed))
        XCTAssertTrue(world.exists(app), "nothing moved")
    }

    func testAnItemSwappedDuringTheMoveIsPutBackAndReported() throws {
        let app = try world.app("iMovie.app")
        let checked = try XCTUnwrap(world.id(app))
        let w: HelperWorld = world
        let decoy = w.elsewhere.appendingPathComponent("decoy.app")
        var mover = w.mover
        // Between the check and the rename, another program puts something else under the name.
        mover.beforeRename = {
            try? FileManager.default.moveItem(at: app, to: w.elsewhere.appendingPathComponent("moved.app"))
            _ = try? w.app("decoy.app", in: w.elsewhere)
            try? FileManager.default.moveItem(at: decoy, to: app)
        }
        XCTAssertEqual(toTrash(app, id: (checked.device, checked.fileNumber), mover: mover), .failure(.changed))
        XCTAssertTrue(world.exists(app), "whatever arrived is put back")
        XCTAssertNotEqual(world.id(app)?.fileNumber, checked.fileNumber)
        XCTAssertFalse(world.exists(world.trash.appendingPathComponent("iMovie.app")))
    }

    func testLinkInThePathIsRefused() throws {
        let app = try world.app("iMovie.app")
        // The same app through `/var`, which is a link to `/private/var`.
        guard world.root.path.hasPrefix("/private/") else { throw XCTSkip("temporary folder isn't under /private") }
        let viaLink = URL(fileURLWithPath: String(app.path.dropFirst("/private".count)))
        XCTAssertEqual(toTrash(viaLink, id: world.id(app)), .failure(.linkInPath))
        // A folder in Applications that is a link to a folder holding an app.
        let real = world.elsewhere.appendingPathComponent("Real")
        try world.app("Other.app", in: real)
        let link = world.apps.appendingPathComponent("Linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let other = link.appendingPathComponent("Other.app")
        XCTAssertNotEqual(toTrash(other, id: world.id(real.appendingPathComponent("Other.app"))).refusal, nil)
        XCTAssertTrue(world.exists(app))
        XCTAssertTrue(world.exists(real.appendingPathComponent("Other.app")))
    }

    func testTrashThatIsALinkIsRefused() throws {
        let app = try world.app("iMovie.app")
        let elsewhereTrash = world.elsewhere.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at: elsewhereTrash, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: world.trash)
        try FileManager.default.createSymbolicLink(at: world.trash, withDestinationURL: elsewhereTrash)
        XCTAssertEqual(toTrash(app), .failure(.trashUnusable))
        XCTAssertTrue(world.exists(app))
    }

    func testMissingOrForeignTrashIsRefused() throws {
        let app = try world.app("iMovie.app")
        let someoneElses = SafeMove(policy: HelperPolicy(person: world.person, applicationFolders: [world.apps], ownApp: HelperWorld.noApp,
                                                     protectedOwner: world.me, trashOwner: 0))
        XCTAssertEqual(toTrash(app, mover: someoneElses), .failure(.trashUnusable), "a Trash that isn't the person's")
        try FileManager.default.removeItem(at: world.trash)
        XCTAssertEqual(toTrash(app), .failure(.trashUnusable))
        XCTAssertTrue(world.exists(app))
    }

    func testTakenNameIsNotOverwritten() throws {
        let app = try world.app("iMovie.app")
        let earlier = try world.file(world.trash.appendingPathComponent("iMovie.app"), "earlier")
        let landed = try toTrash(app).get()
        XCTAssertEqual(landed.lastPathComponent, HelperPolicy.timedName("iMovie.app", at: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertEqual(try String(contentsOf: earlier, encoding: .utf8), "earlier")

        let second = try world.app("iMovie.app")
        XCTAssertEqual(toTrash(second), .failure(.nameTaken), "both names taken")
        XCTAssertTrue(world.exists(second))
    }

    func testOnlyWhatTheGuardAndPolicyAllow() throws {
        let outside = try world.file(world.elsewhere.appendingPathComponent("file"))
        XCTAssertEqual(toTrash(outside), .failure(.outsideGuard))
        let keychain = try world.file(world.home.appendingPathComponent("Library/Keychains/login.keychain-db"))
        XCTAssertEqual(toTrash(keychain), .failure(.outsideGuard))
        let piece = try world.app("iMovie.app").appendingPathComponent("Contents/MacOS/program")
        XCTAssertNotNil(toTrash(piece).refusal)
        XCTAssertTrue(world.exists(piece))
        let gone = world.apps.appendingPathComponent("Gone.app")
        XCTAssertEqual(toTrash(gone, id: (1, 1)), .failure(.gone))
        let standard = SafeMove(policy: HelperPolicy(person: Person(uid: HelperWorld.personUID, groups: [20], home: world.home),
                                                     applicationFolders: [world.apps], ownApp: HelperWorld.noApp,
                                                     protectedOwner: world.me, trashOwner: world.me))
        XCTAssertEqual(toTrash(try world.app("Pages.app"), mover: standard), .failure(.notAdmin))
    }

    func testNeverDustbunnyItself() throws {
        let own = try world.app("Dustbunny.app")
        var w: HelperWorld = world
        w.ownApp = try XCTUnwrap(world.id(own).map { HelperPolicy.FileID(device: $0.device, fileNumber: $0.fileNumber) })
        XCTAssertEqual(toTrash(own, mover: w.mover), .failure(.isDustbunny))
        // Renamed, it's still itself.
        let renamed = world.apps.appendingPathComponent("Cleaner.app")
        try FileManager.default.moveItem(at: own, to: renamed)
        XCTAssertEqual(toTrash(renamed, mover: w.mover), .failure(.isDustbunny))
        XCTAssertTrue(world.exists(renamed))
    }

    /// If what arrived can't be moved back either (its place was taken at once), the helper says so plainly.
    func testASwapThatCantBeUndoneIsReported() throws {
        let app = try world.app("iMovie.app")
        let checked = try XCTUnwrap(world.id(app))
        let w: HelperWorld = world
        var mover = w.mover
        mover.beforeRename = {
            try? FileManager.default.moveItem(at: app, to: w.elsewhere.appendingPathComponent("moved.app"))
            _ = try? w.app("iMovie.app")
        }
        mover.afterRename = { _ = try? w.app("iMovie.app") }
        XCTAssertEqual(toTrash(app, id: (checked.device, checked.fileNumber), mover: mover), .failure(.swappedAndStuck))
    }

    /// The request is judged by the folder actually opened, so another spelling of a place can't slip past the
    /// rules: `..` in the middle, `.`, a doubled slash or other letter case.
    func testOnlyTheExactSpellingIsJudgedAndMoved() throws {
        let nested = try world.app("Nested.app", in: world.apps.appendingPathComponent("Utilities"))
        let plainFolder = world.apps.appendingPathComponent("Utilities")
        let detour = world.home.path + "/../" + world.apps.lastPathComponent
        let spellings = [detour + "/Utilities/Nested.app", detour + "/Utilities",
                         world.apps.path + "/./Utilities/Nested.app", world.apps.path + "//Utilities/Nested.app",
                         world.root.path + "/APPLICATIONS/Utilities/Nested.app"]
        for spelling in spellings {
            let target = spelling.hasSuffix("Utilities") ? plainFolder : nested
            XCTAssertNotNil(toTrash(URL(fileURLWithPath: spelling), name: target.lastPathComponent, id: world.id(target)).refusal,
                            spelling)
            XCTAssertTrue(world.exists(target), spelling)
        }
        let app = try world.app("iMovie.app")
        let odd = world.home.path + "/../" + world.apps.lastPathComponent + "/iMovie.app"
        XCTAssertNotNil(toTrash(URL(fileURLWithPath: odd), name: "iMovie.app", id: world.id(app)).refusal)
        XCTAssertTrue(world.exists(app), "even an allowed item, spelled another way")
    }

    func testBadNamesAreRefused() throws {
        let app = try world.app("iMovie.app")
        for name in ["..", "../../etc", "a/b", ""] {
            XCTAssertEqual(toTrash(app, name: name), .failure(.badName), name)
        }
        let dotted = URL(fileURLWithPath: world.apps.path + "/./iMovie.app")
        XCTAssertEqual(world.mover.toTrash(dotted.path + "/..", device: 0, fileNumber: 0, trashName: "x"), .failure(.badName))
        XCTAssertTrue(world.exists(app))
    }

    func testOtherVolumeIsRefused() throws {
        // Needs a second volume; like VolumeTests, opt-in.
        guard let volume = ProcessInfo.processInfo.environment["DUSTBUNNY_OTHER_VOLUME"] else {
            throw XCTSkip("set DUSTBUNNY_OTHER_VOLUME to a writable folder on another volume")
        }
        let folder = URL(fileURLWithPath: Person.realPath(volume)!).appendingPathComponent("helper-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try world.app("Far.app", in: folder)
        let mover = SafeMove(policy: HelperPolicy(person: world.person, applicationFolders: [world.apps, folder], ownApp: HelperWorld.noApp,
                                                  protectedOwner: world.me, trashOwner: world.me))
        XCTAssertEqual(toTrash(app, mover: mover), .failure(.otherVolume))
        XCTAssertTrue(world.exists(app))
    }
}

extension Result where Failure == HelperRefusal {
    var refusal: HelperRefusal? { if case .failure(let r) = self { return r } else { return nil } }
}
