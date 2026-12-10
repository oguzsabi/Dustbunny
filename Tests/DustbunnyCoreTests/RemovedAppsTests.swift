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
        let found = RemovedApps.leftovers(of: gone, home: h.home)
        XCTAssertEqual(Set(found.map(\.url.path)), [support.path, caches.path])
        XCTAssertTrue(found.allSatisfy(\.exact))
    }
}
