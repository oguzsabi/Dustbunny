import XCTest
@testable import DustbunnyCore

/// Asked by the maintainer: when an app is deleted, however it was deleted, offer to clean up what it left.
/// These check which apps count as deleted and what is offered. Fake home only.
final class RemovedAppsTests: XCTestCase {
    var h: FakeHome!
    let fm = FileManager.default

    override func setUpWithError() throws { h = try FakeHome() }
    override func tearDownWithError() throws { h.remove() }

    func installed() -> [InstalledApp] { AppTraces.installedApps(in: [h.apps]) }

    func testAnAppDeletedFromApplicationsIsGone() throws {
        let app = try h.makeApp("Spotify", id: "com.spotify.client")
        _ = try h.makeApp("Notes Plus", id: "com.example.notes")
        let known = RemovedApps.snapshot(installed())
        try fm.removeItem(at: app)
        let gone = RemovedApps.gone(known: known, now: installed(), copyElsewhere: { _ in false })
        XCTAssertEqual(gone.map(\.bundleID), ["com.spotify.client"])
        XCTAssertEqual(gone.first?.name, "Spotify")
    }

    /// An update swaps the app for a newer copy, maybe under a new name: same bundle ID, so not gone.
    func testAnUpdatedOrRenamedAppIsntGone() throws {
        let app = try h.makeApp("Spotify", id: "com.spotify.client")
        let known = RemovedApps.snapshot(installed())
        try fm.removeItem(at: app)
        _ = try h.makeApp("Spotify 2", id: "com.spotify.client")
        XCTAssertTrue(RemovedApps.gone(known: known, now: installed(), copyElsewhere: { _ in false }).isEmpty)
    }

    /// Moved to another folder or drive: macOS still knows a copy outside the Trash.
    func testAnAppMovedElsewhereIsntGone() throws {
        let app = try h.makeApp("Spotify", id: "com.spotify.client")
        let known = RemovedApps.snapshot(installed())
        try fm.removeItem(at: app)
        XCTAssertTrue(RemovedApps.gone(known: known, now: installed(), copyElsewhere: { $0 == "com.spotify.client" }).isEmpty)
    }

    /// Removed with Dustbunny's own Uninstaller: the person already chose what went with it.
    func testAnAppDustbunnyMovedIsntOffered() throws {
        let app = try h.makeApp("Spotify", id: "com.spotify.client")
        let known = RemovedApps.snapshot(installed())
        try fm.removeItem(at: app)
        XCTAssertTrue(RemovedApps.gone(known: known, now: installed(), skip: [app.path], copyElsewhere: { _ in false }).isEmpty)
        let viaPrivate = app.path.hasPrefix("/var/") ? "/private" + app.path : app.path
        XCTAssertTrue(RemovedApps.gone(known: known, now: installed(), skip: [viaPrivate], copyElsewhere: { _ in false }).isEmpty,
                      "the same app named through a linked folder")
    }

    /// macOS's own apps and Dustbunny are never remembered, so never offered.
    func testAppleAppsAndDustbunnyArentRemembered() throws {
        _ = try h.makeApp("Safari", id: "com.apple.Safari")
        _ = try h.makeApp("Dustbunny", id: "com.oguzsabitay.dustbunny")
        _ = try h.makeApp("Keynote", id: "com.apple.iWork.Keynote")
        XCTAssertEqual(RemovedApps.snapshot(installed()).map(\.bundleID), ["com.apple.iWork.Keynote"])
    }

    func testTrashPathsAreTold() {
        XCTAssertTrue(RemovedApps.isInTrash("/Users/me/.Trash/Spotify.app"))
        XCTAssertTrue(RemovedApps.isInTrash("/Volumes/Disk/.Trashes/501/Spotify.app"))
        XCTAssertFalse(RemovedApps.isInTrash("/Applications/Spotify.app"))
        XCTAssertFalse(RemovedApps.isInTrash("/Users/me/Trash Stuff/Spotify.app"))
    }

    /// What's offered is found the way the Uninstaller finds an app's files, by bundle ID; another app's
    /// files and the settings in Library/Preferences are not.
    func testLeftoversAreTheAppsOwnFiles() throws {
        let app = try h.makeApp("Spotify", id: "com.spotify.client")
        let support = try h.put("Library/Application Support/com.spotify.client/data").deletingLastPathComponent()
        let caches = try h.put("Library/Caches/com.spotify.client/blob").deletingLastPathComponent()
        _ = try h.put("Library/Caches/com.example.other/blob")
        _ = try h.put("Library/Preferences/com.spotify.client.plist")
        let known = RemovedApps.snapshot(installed())
        try fm.removeItem(at: app)
        let gone = try XCTUnwrap(RemovedApps.gone(known: known, now: installed(), copyElsewhere: { _ in false }).first)
        let found = RemovedApps.leftovers(of: gone, home: h.home, installed: installed())
        XCTAssertEqual(Set(found.map(\.url.path)), [support.path, caches.path])
        XCTAssertTrue(found.allSatisfy(\.exact))
    }

    // MARK: found by the security review of phase 34

    /// A short ID like "com.google" would match every "com.google.…" folder, other apps' included; one with
    /// no dots would match team-named group containers. Neither is remembered or offered.
    func testAShortOrOddBundleIDIsntOffered() throws {
        let google = try h.makeApp("Google", id: "com.google")
        let office = try h.makeApp("Office", id: "Office")
        _ = try h.put("Library/Caches/com.google.Chrome/blob")
        XCTAssertTrue(RemovedApps.snapshot(installed()).isEmpty)
        let saved = [KnownApp(bundleID: "com.google", name: "Google", path: google.path),
                     KnownApp(bundleID: "Office", name: "Office", path: office.path)]
        try fm.removeItem(at: google)
        try fm.removeItem(at: office)
        XCTAssertTrue(RemovedApps.gone(known: saved, now: installed(), copyElsewhere: { _ in false }).isEmpty,
                      "not even when a saved list (writable by any app of yours) names them")
        XCTAssertTrue(RemovedApps.offerable("com.spotify.client"))
        XCTAssertFalse(RemovedApps.offerable("com.apple.Safari"))
    }

    /// Another installed app with the same name keeps its folder named after it.
    func testAFolderNamedLikeAnInstalledAppIsntOffered() throws {
        let gone = try h.makeApp("Notes", id: "com.example.notes")
        let own = try h.put("Library/Application Support/com.example.notes/db").deletingLastPathComponent()
        _ = try h.put("Library/Application Support/Notes/db")
        let known = RemovedApps.snapshot(installed())
        try fm.removeItem(at: gone)
        // In a subfolder: Bundle keeps what it read per path, so a new app at the old path would read the old ID.
        _ = try h.makeApp("Utilities/Notes", id: "com.other.notes")
        XCTAssertTrue(installed().contains { $0.name == "Notes" && $0.bundleID == "com.other.notes" })
        let app = try XCTUnwrap(RemovedApps.gone(known: known, now: installed(), copyElsewhere: { _ in false }).first)
        XCTAssertEqual(RemovedApps.leftovers(of: app, home: h.home, installed: installed()).map(\.url.path), [own.path])
    }

    /// Files named after an installed app's ID (a helper of the deleted one, or one whose ID extends it) are
    /// that app's, as the leftovers rule reads them, and aren't offered.
    func testFilesOfAnInstalledAppArentOffered() throws {
        let gone = try h.makeApp("Tool", id: "com.example.tool")
        _ = try h.put("Library/Caches/com.example.tool.agent/blob")
        _ = try h.put("Library/Application Support/com.example.tool/db")
        let known = RemovedApps.snapshot(installed())
        try fm.removeItem(at: gone)
        _ = try h.makeApp("Agent", id: "com.example.tool.agent")
        let app = try XCTUnwrap(RemovedApps.gone(known: known, now: installed(), copyElsewhere: { _ in false }).first)
        XCTAssertTrue(RemovedApps.leftovers(of: app, home: h.home, installed: installed()).isEmpty)
    }
}
