import XCTest
@testable import DustbunnyCore

/// Phases 16 and 18: installers of apps you have, last tabs, recent items.
final class InstallersTests: XCTestCase {
    var h: FakeHome!
    override func setUpWithError() throws { h = try FakeHome() }
    override func tearDownWithError() throws { h.remove() }

    func testTheNameSaysWhichAppItInstalls() {
        let apps = ["Arc", "Firefox", "Firefox Nightly", "GitHub Desktop", "1Password", "Visual Studio Code", "R", "Google Chrome", "Draw", "Draw 2"]
        for (file, app) in [("Firefox 120.0.dmg", "Firefox"), ("firefox-nightly-121.0a1.en-US.mac.dmg", "Firefox Nightly"), ("Firefox Nightly.dmg", "Firefox Nightly"),
                            ("GitHubDesktop-arm64.dmg", "GitHub Desktop"), ("googlechrome.dmg", "Google Chrome"), ("Draw 2.dmg", "Draw 2"), ("Draw 3.dmg", "Draw"), ("Arc-latest (2).dmg", "Arc"),
                            ("1Password8.pkg", "1Password"), ("Install Firefox.pkg", "Firefox"), ("Visual_Studio_Code-v1.90-universal.dmg", "Visual Studio Code"),
                            // Another app, or a file of your own.
                            ("Arcade.dmg", nil), ("Arcen.dmg", nil), ("Firefox Profiles Backup.dmg", nil), ("Chrome Remote Desktop.dmg", nil), ("R-4.3.pkg", nil),
                            ("Photos Arc.dmg", nil), ("Fire.dmg", nil), ("2024.dmg", nil), (".dmg", nil)] as [(String, String?)] {
            XCTAssertEqual(Installers.app(for: file, among: apps), app, file)
        }
    }

    func testInstallersOfInstalledAppsAnywhereInHome() async throws {
        try h.makeApp("Paint", id: "com.example.paint")
        let near = try h.put("Documents/old/Paint-1.0.dmg")
        let inDownloads = try h.put("Downloads/Paint.dmg", big: true)
        var asked = [near, inDownloads]
        for no in ["Documents/Holiday.dmg", "Library/Caches/Paint-2.dmg", ".hidden/Paint-3.dmg", "work/build/Paint-4.dmg", "Documents/Paint.txt",
                   "Tools/Kit.app/Contents/Paint-6.dmg", "Applications/Paint-7.dmg", "Documents/Notes.rtfd/Paint-10.dmg", "Documents/Notes.rtfd/more/Paint-11.dmg"] { asked.append(try h.put(no)) }
        try h.put("site/package.json", bytes: 10)
        asked.append(try h.put("site/Paint-5.dmg"))                                   // the project's own
        asked.append(try h.put("Paint-8.dmg", in: h.root))                            // outside home
        try h.link("Documents/Paint-9.dmg", to: near)
        asked.append(h.home.appendingPathComponent("Documents/Paint-9.dmg"))
        asked.append(h.home.appendingPathComponent("Documents/Paint-gone.dmg"))       // Spotlight is behind
        var env = h.env()
        env.installers = { [asked] in asked }
        let found = await Scanner(env: env).scan([Rules.rule("large-files")!])
        XCTAssertEqual(Set(found.map(\.url.lastPathComponent)), ["Paint-1.0.dmg", "Paint.dmg"])
        XCTAssertEqual(found.count, 2, "each once")
        XCTAssertTrue(found.allSatisfy { $0.note == "Named like an installer of Paint, which is installed. Check what's in it if you aren't sure." && $0.safety == .review })
        for f in found { XCTAssertNoThrow(try h.pathGuard.check(f.url)) }
    }

    func testLastTabsAndRecentItems() async throws {
        try h.plantEveryRule()
        try h.plantPrivate()
        let shared = "Library/Application Support/com.apple.sharedfilelist/"
        for f in ["RecentApplications.sfl2", "RecentServers.sfl4", "RecentServersExtra.sfl4", "RecentDocuments.sfl3.bak", "RecentDocuments.sflx"] {
            try h.put(shared + "com.apple.LSSharedFileList." + f, bytes: 100)
        }
        try h.put("Library/Application Support/Firefox/Profiles/abc.default/sessionstore-backups/recovery.jsonlz4", bytes: 100)
        let tabs = await h.scan([Rules.rule("browser-sessions")!])
        XCTAssertEqual(Set(tabs.map(\.url.lastPathComponent)), ["Sessions", "sessionstore.jsonlz4", "sessionstore-backups"])
        XCTAssertTrue(tabs.allSatisfy { $0.note != nil && !$0.ownerHints.isEmpty && $0.safety == .review }, "the browser must be closed")
        let recent = await h.scan([Rules.rule("recent-items")!])
        XCTAssertEqual(recent.map(\.title).sorted(), ["Recent apps", "Recent documents", "Recent servers"])
        for f in tabs + recent { XCTAssertNoThrow(try h.pathGuard.check(f.url)) }
        let without = await h.scan([Rules.rule("recent-items")!], fullDiskAccess: false)
        XCTAssertTrue(without.isEmpty)
    }
}
