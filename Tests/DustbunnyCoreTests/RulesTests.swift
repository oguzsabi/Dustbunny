import XCTest
@testable import DustbunnyCore

/// The rules added for AI tools, app data caches, tool versions, Downloads and Mail. Fixtures only.
final class RulesTests: XCTestCase {
    var root: URL!
    var home: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("dustbunny-rules-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    @discardableResult
    func file(_ rel: String, bytes: Int = 2_000_000) throws -> URL {
        let u = home.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: u)
        return u
    }

    func env(now: Date = Date()) -> ScanEnvironment {
        var e = ScanEnvironment(home: home, applicationFolders: [], projectRoots: [home.appendingPathComponent("www")], now: now)
        e.tempRoot = root.appendingPathComponent("tmp")      // never the real /private/tmp
        return e
    }

    func scan(_ id: String, now: Date = Date()) async -> [Finding] {
        await Scanner(env: env(now: now)).scan([Rules.rule(id)!])
    }

    var pathGuard: PathGuard { PathGuard(home: home, applicationFolders: []) }

    func testUsageHistoryListsOnlyItsReadingFilesAsCheckFirst() async throws {
        try file("Library/Application Support/Dustbunny/Usage History/usage-1765000000.json", bytes: 20_000)
        try file("Library/Application Support/Dustbunny/Usage History/notes.txt", bytes: 300)   // not ours
        try file("Library/Application Support/Dustbunny/Usage History/usage-1.json", bytes: 2)  // cleared: "[]"
        try file("Library/Application Support/Dustbunny/history.json", bytes: 300)              // Put back list
        let found = await scan("dustbunny-usage-history")
        XCTAssertEqual(found.map { $0.url.lastPathComponent }, ["usage-1765000000.json"])
        // Check first, so never pre-picked; no owner, so Dustbunny being open doesn't lock it.
        XCTAssertEqual(found.first?.safety, .review)
        XCTAssertFalse(found.first?.ownerHints.contains { $0.localizedCaseInsensitiveContains("dustbunny") } ?? true)
    }

    func testAppDataCachesFindsOnlyCacheFoldersOfApps() async throws {
        try file("Library/Application Support/discord/Cache/a")
        try file("Library/Application Support/Google/Chrome/Default/Code Cache/a")
        try file("Library/Application Support/Google/GoogleUpdater/crx_cache/a")
        try file("Library/Application Support/discord/Local Storage/a")      // app data, not cache
        try file("Library/Application Support/com.apple.Something/Cache/a")  // Apple
        try file("Library/Application Support/Code/Cache/a")                 // own rule
        try file("Library/Application Support/MobileSync/Backup/Cache/a")   // iPhone backups
        try file("Library/Application Support/Cache/a")                      // no app to name
        let found = await scan("app-data-caches")
        XCTAssertEqual(Set(found.map(\.title)), ["discord · Cache", "Google › Chrome › Default · Code Cache",
                                                  "Google › GoogleUpdater · crx_cache"])
        XCTAssertEqual(found.first { $0.title.hasPrefix("discord") }?.ownerHints, ["discord"])
        // "discord/Cache" sits next to "Local Storage", so it's Chromium's; the others are Chromium-only names.
        XCTAssertTrue(found.allSatisfy { $0.safety == .safe })
        try file("Library/Application Support/SomeTool/Cache/a")
        let again = await scan("app-data-caches")
        XCTAssertEqual(again.first { $0.title == "SomeTool · Cache" }?.safety, .review)
    }

    func testOldVersionsKeepsNewestAndLinked() async throws {
        for v in ["1.0.1", "1.0.2", "1.0.10"] { try file(".local/share/claude/versions/\(v)", bytes: 25_000_000) }
        try fm.createDirectory(at: home.appendingPathComponent(".local/bin"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: home.appendingPathComponent(".local/bin/claude"),
                                  withDestinationURL: home.appendingPathComponent(".local/share/claude/versions/1.0.2"))
        let found = await scan("claude-cli-versions")
        XCTAssertEqual(found.map(\.title), ["1.0.1"])
    }

    func testOldVersionsIgnoresAVersionsFolderLinkedElsewhere() async throws {
        for name in ["Thesis.pdf", "Tax 2025.zip", "notes.txt"] { try file("Documents/\(name)", bytes: 25_000_000) }
        try fm.createDirectory(at: home.appendingPathComponent(".local/share/claude"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: home.appendingPathComponent(".local/share/claude/versions"),
                                  withDestinationURL: home.appendingPathComponent("Documents"))
        let found = await scan("claude-cli-versions")
        XCTAssertTrue(found.isEmpty, found.map(\.title).joined(separator: ", "))
    }

    func testNvmFollowsLtsAliases() async throws {
        for v in ["v18.20.1", "v20.11.0", "v22.1.0"] { try file(".nvm/versions/node/\(v)/bin/node", bytes: 25_000_000) }
        try file(".nvm/alias/default", bytes: 0)
        try "lts/iron".write(to: home.appendingPathComponent(".nvm/alias/default"), atomically: true, encoding: .utf8)
        try file(".nvm/alias/lts/iron", bytes: 0)
        try "v20.11.0".write(to: home.appendingPathComponent(".nvm/alias/lts/iron"), atomically: true, encoding: .utf8)
        let found = await scan("nvm-versions")
        XCTAssertEqual(found.map(\.title), ["v18.20.1"], "the default (through lts/iron) and the newest stay")
    }

    func testOldVersionsFollowsADotfilesLink() async throws {
        for v in ["1.0.1", "1.0.2"] { try file("dotfiles/local/share/claude/versions/\(v)", bytes: 25_000_000) }
        try fm.createSymbolicLink(at: home.appendingPathComponent(".local"), withDestinationURL: home.appendingPathComponent("dotfiles/local"))
        let found = await scan("claude-cli-versions")
        XCTAssertEqual(found.map(\.title), ["1.0.1"])
    }

    func testNvmKeepsDefaultAlias() async throws {
        for v in ["v18.1.0", "v20.5.0", "v22.1.0"] { try file(".nvm/versions/node/\(v)/bin/node", bytes: 25_000_000) }
        try file(".nvm/alias/default", bytes: 0)
        try "20\n".write(to: home.appendingPathComponent(".nvm/alias/default"), atomically: true, encoding: .utf8)
        let a = await scan("nvm-versions")
        XCTAssertEqual(a.map(\.title), ["v18.1.0"])

        try "system".write(to: home.appendingPathComponent(".nvm/alias/default"), atomically: true, encoding: .utf8)
        let b = await scan("nvm-versions")
        XCTAssertEqual(Set(b.map(\.title)), ["v18.1.0", "v20.5.0"])
    }

    func testSingleVersionIsNeverOffered() async throws {
        try file(".local/share/claude/versions/1.0.1", bytes: 25_000_000)
        let c = await scan("claude-cli-versions")
        XCTAssertTrue(c.isEmpty)
    }

    func testCodexLeftoversOnly() async throws {
        try file(".cache/codex-runtimes/codex-primary-runtime/a")
        try file(".cache/codex-runtimes/codex-runtime-install-abc/a")
        let d = await scan("codex-runtime-leftovers")
        XCTAssertEqual(d.map(\.url.lastPathComponent), ["codex-runtime-install-abc"])
    }

    func testHuggingFaceLeavesTokenAlone() async throws {
        try file(".cache/huggingface/hub/models--x/blob", bytes: 25_000_000)
        try file(".cache/huggingface/token", bytes: 40)
        let found = await scan("huggingface")
        XCTAssertEqual(found.map(\.url.lastPathComponent), ["hub"])
        XCTAssertEqual(found.first?.area, .aiClutter)
    }

    func testOldDownloadsUsesAge() async throws {
        try file("Downloads/setup.dmg")
        let fresh = await scan("old-downloads")
        XCTAssertTrue(fresh.isEmpty, "fresh download")
        let later = Date().addingTimeInterval(200 * 86_400)
        let found = await scan("old-downloads", now: later)
        XCTAssertEqual(found.map(\.title), ["setup.dmg"])
        XCTAssertNotNil(found.first?.note)
        XCTAssertEqual(found.first?.safety, .review)
    }

    func testMailAttachmentsOnlyAttachments() async throws {
        let att = try file("Library/Mail/V10/ACC/INBOX.mbox/UUID/Data/Attachments/123/2/report.pdf")
        let msg = try file("Library/Mail/V10/ACC/INBOX.mbox/UUID/Data/Messages/123.emlx")
        let found = await scan("mail-attachments")
        XCTAssertEqual(found.map(\.url.lastPathComponent), ["report.pdf"])
        XCTAssertNoThrow(try pathGuard.check(att))
        XCTAssertThrowsError(try pathGuard.check(msg))
        XCTAssertThrowsError(try pathGuard.check(home.appendingPathComponent("Library/Mail/V10")))
        XCTAssertThrowsError(try pathGuard.check(home.appendingPathComponent("Library/Mail/V10/ACC/INBOX.mbox/UUID/Data/Attachments")))
    }

    func testMailDownloadsAreAllowed() async throws {
        let u = try file("Library/Containers/com.apple.mail/Data/Library/Mail Downloads/ABC/file.zip")
        let found = await scan("mail-downloads")
        XCTAssertEqual(found.map(\.url.lastPathComponent), ["ABC"])
        XCTAssertNoThrow(try pathGuard.check(u.deletingLastPathComponent()))
        // An attachment opened from Mail, edited and saved keeps the edits only here: never picked for you.
        XCTAssertTrue(found.allSatisfy { $0.safety == .review })
    }

    func testCachesThatHoldYourWorkAreCheckFirst() async throws {
        try file("Library/Caches/JetBrains/IntelliJIdea2026.1/LocalHistory/changes.storageData")
        try file("Library/Caches/com.example.Plain/a")
        let found = await scan("app-caches")
        let jetbrains = try XCTUnwrap(found.first { $0.url.lastPathComponent == "JetBrains" })
        XCTAssertEqual(jetbrains.safety, .review)
        XCTAssertNotNil(jetbrains.note)
        XCTAssertEqual(found.first { $0.url.lastPathComponent == "com.example.Plain" }?.safety, .safe)
    }

    func testXcodeBuildAndTestOutput() async throws {
        try file("www/MyApp/MyApp.xcodeproj/project.pbxproj", bytes: 10)
        try file("www/MyApp/build/out.o", bytes: 30_000_000)
        try file("www/web/package.json", bytes: 10)
        try file("www/web/test-results/trace.zip", bytes: 30_000_000)
        let old = Date().addingTimeInterval(-60 * 86_400)
        for rel in ["www/MyApp/MyApp.xcodeproj", "www/MyApp/MyApp.xcodeproj/project.pbxproj", "www/MyApp/build"] {
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: home.appendingPathComponent(rel).path)
        }
        let found = await scan("project-artifacts")
        XCTAssertEqual(Set(found.map(\.title)), ["MyApp · Xcode build output", "web · Test output"])
    }

    // MARK: uninstaller and leftovers

    func makeApp(_ name: String, id: String, in folder: URL) throws -> URL {
        let app = folder.appendingPathComponent("\(name).app")
        try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundleExecutable": name,
                                    "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "1.2"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
        try Data(count: 1000).write(to: app.appendingPathComponent("Contents/MacOS/\(name)"))
        return app
    }

    func testTracesMatchBundleIDHelpersGroupsAndName() throws {
        let apps = root.appendingPathComponent("Applications")
        let url = try makeApp("Zebra", id: "com.example.zebra", in: apps)
        try file("Library/Application Support/com.example.zebra/db")
        try file("Library/Application Support/Zebra/db")
        try file("Library/Application Support/com.example.zebrafish/db")   // other app, shares a prefix
        try file("Library/Containers/com.example.zebra.helper/x")
        try file("Library/Group Containers/ABCDE12345.com.example.zebra/x")
        try file("Library/Saved Application State/com.example.zebra.savedState/x")
        try file("Library/LaunchAgents/com.example.zebra.updater.plist", bytes: 10)
        try file("Library/Preferences/com.example.zebra.plist", bytes: 10)   // never offered
        let app = try XCTUnwrap(AppTraces.installedApps(in: [apps]).first)
        XCTAssertEqual(app.url.lastPathComponent, url.lastPathComponent)
        XCTAssertEqual(app.version, "1.2")
        let traces = AppTraces.traces(of: app, home: home)
        let names = Dictionary(uniqueKeysWithValues: traces.map { ($0.url.lastPathComponent, $0.exact) })
        XCTAssertEqual(names, ["com.example.zebra": true, "Zebra": false, "com.example.zebra.helper": false,
                               "ABCDE12345.com.example.zebra": true, "com.example.zebra.savedState": true,
                               "com.example.zebra.updater.plist": false])
        for t in traces { XCTAssertNoThrow(try pathGuard.check(t.url), t.url.path) }
    }

    func testTracesStayOutOfSiblingAndAppleData() throws {
        let apps = root.appendingPathComponent("Applications")
        try file("Library/Caches/com.google.Chrome/a")
        try file("Library/Caches/com.google.Chrome.canary/a")                 // a sibling app, not Chrome's
        try file("Library/Containers/com.apple.Safari/a")
        try file("Library/Group Containers/group.com.apple.notes/a")
        try file("Library/Group Containers/xyz.com.google.Chrome/a")          // not a team ID or group. prefix
        _ = try makeApp("Chrome", id: "com.google.Chrome", in: apps)
        _ = try makeApp("Fake", id: "Com.Apple.Safari", in: apps)
        _ = try makeApp("Fake2", id: "apple.notes", in: apps)
        _ = try makeApp("Fake3", id: "com.apple", in: apps)
        let all = AppTraces.installedApps(in: [apps])
        func traces(_ id: String) -> [String: Bool] {
            let app = all.first { $0.bundleID == id }!
            return Dictionary(uniqueKeysWithValues: AppTraces.traces(of: app, home: home).map { ($0.url.lastPathComponent, $0.exact) })
        }
        XCTAssertEqual(traces("com.google.Chrome"), ["com.google.Chrome": true, "com.google.Chrome.canary": false])
        XCTAssertEqual(traces("Com.Apple.Safari"), [:])
        XCTAssertEqual(traces("apple.notes"), [:])
        XCTAssertEqual(traces("com.apple"), [:])
        XCTAssertTrue(AppTraces.isApple("com.apple.safari") && AppTraces.isApple("243lu875e5.groups.com.apple.podcasts"))
    }

    func testBareProgramNameIsNotBroken() throws {
        let agents = home.appendingPathComponent("Library/LaunchAgents")
        try fm.createDirectory(at: agents, withIntermediateDirectories: true)
        for (name, program) in [("bare", "python3"), ("gone", "/nowhere/tool")] {
            let plist: [String: Any] = ["Label": "com.me.\(name)", "ProgramArguments": [program, "x"]]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: agents.appendingPathComponent("com.me.\(name).plist"))
        }
        let items = Dictionary(uniqueKeysWithValues: LaunchItems.list(home: home).filter { $0.scope == .user }.map { ($0.label, $0.isBroken) })
        XCTAssertEqual(items, ["com.me.bare": false, "com.me.gone": true])
    }

    func testBundleIDFromEntry() {
        XCTAssertEqual(AppTraces.bundleID(fromEntry: "com.foo.Bar.savedState", folder: "Library/Saved Application State"), "com.foo.Bar")
        XCTAssertEqual(AppTraces.bundleID(fromEntry: "ABCDE12345.com.foo.bar", folder: "Library/Group Containers"), "com.foo.bar")
        XCTAssertEqual(AppTraces.bundleID(fromEntry: "group.com.foo.bar", folder: "Library/Group Containers"), "com.foo.bar")
        XCTAssertNil(AppTraces.bundleID(fromEntry: "Google", folder: "Library/Application Support"))
        XCTAssertNil(AppTraces.bundleID(fromEntry: "My App 2.0", folder: "Library/Application Support"))
        XCTAssertNil(AppTraces.bundleID(fromEntry: "Foo.Bar.Baz", folder: "Library/Application Support"))
    }

    func testOrphansSkipInstalledKnownAndApple() async throws {
        let apps = root.appendingPathComponent("Applications")
        _ = try makeApp("Kept", id: "com.example.kept", in: apps)
        try file("Library/Application Support/com.example.kept/a")
        try file("Library/Containers/com.example.kept.widget/a")            // helper of an installed app
        try file("Library/Application Support/com.example.gone/a")          // orphan
        try file("Library/Application Support/com.example.known/a")         // macOS knows it elsewhere
        try file("Library/Application Support/com.apple.thing/a")
        let agents = home.appendingPathComponent("Library/LaunchAgents")
        try fm.createDirectory(at: agents, withIntermediateDirectories: true)
        let broken: [String: Any] = ["Label": "com.example.gone.agent", "Program": "/Applications/Gone.app/Contents/MacOS/gone"]
        let mine: [String: Any] = ["Label": "com.me.script.job", "ProgramArguments": ["/bin/ls"]]
        try PropertyListSerialization.data(fromPropertyList: broken, format: .xml, options: 0)
            .write(to: agents.appendingPathComponent("com.example.gone.agent.plist"))
        try PropertyListSerialization.data(fromPropertyList: mine, format: .xml, options: 0)
            .write(to: agents.appendingPathComponent("com.me.script.job.plist"))
        try file("Library/Caches/com.example.gone/a")                       // left to the cache rule
        var e = ScanEnvironment(home: home, applicationFolders: [apps], projectRoots: [])
        e.tempRoot = root.appendingPathComponent("tmp")
        e.appExists = { $0 == "com.example.known" }
        let found = await Scanner(env: e).scan([Rules.rule("orphans")!])
        XCTAssertEqual(Set(found.map(\.title)), ["com.example.gone", "com.example.gone.agent.plist"])
        XCTAssertTrue(found.allSatisfy { $0.safety == .review && $0.area == .leftovers })
    }

    func testLaunchItemsReadAndFlagBroken() throws {
        let dir = home.appendingPathComponent("Library/LaunchAgents")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let good: [String: Any] = ["Label": "com.example.helper", "ProgramArguments": ["/bin/ls", "-l"], "RunAtLoad": true]
        let gone: [String: Any] = ["Label": "com.example.gone.updater", "Program": "/Applications/Gone.app/Contents/MacOS/up"]
        for (name, d) in [("good", good), ("gone", gone)] {
            try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0)
                .write(to: dir.appendingPathComponent("\(name).plist"))
        }
        let items = LaunchItems.list(home: home).filter { $0.scope == .user }
        XCTAssertEqual(items.map(\.label), ["com.example.gone.updater", "com.example.helper"])
        XCTAssertTrue(items[0].isBroken)
        XCTAssertFalse(items[1].isBroken)
        XCTAssertTrue(items[1].runsAtLoad)
        XCTAssertEqual(LaunchItems.displayName(items[0]), "Gone")
        XCTAssertEqual(LaunchItems.displayName(items[1]), "helper")
        XCTAssertNoThrow(try pathGuard.check(items[0].plist))
    }

    func testBrowserDataLeavesBookmarksAndPasswords() async throws {
        let chrome = "Library/Application Support/Google/Chrome/Default/"
        for f in ["History", "Cookies", "Bookmarks", "Login Data", "Web Data"] { try file(chrome + f, bytes: 100) }
        try file("Library/Application Support/Firefox/Profiles/abc.default/places.sqlite", bytes: 100)
        try file("Library/Application Support/Firefox/Profiles/abc.default/cookies.sqlite", bytes: 100)
        let history = await scan("browser-history")
        let cookies = await scan("browser-cookies")
        XCTAssertEqual(history.map(\.title), ["Chrome · History"])
        XCTAssertEqual(Set(cookies.map(\.title)), ["Chrome · Cookies", "Firefox · cookies.sqlite"])
        XCTAssertEqual(history.first?.ownerHints, ["com.google.Chrome"])
        let all = history + cookies + (await scan("browser-forms"))
        XCTAssertFalse(all.contains { ["Bookmarks", "Login Data", "places.sqlite"].contains($0.url.lastPathComponent) })
        for f in all { XCTAssertNoThrow(try pathGuard.check(f.url)) }
    }

    func testAnyFirefoxEditionLocksTheSharedProfiles() async throws {
        try file("Library/Application Support/Firefox/Profiles/abc.default/cookies.sqlite", bytes: 100)
        try file("Library/Application Support/Firefox/Profiles/abc.default/cookies.sqlite-shm", bytes: 100)
        let cookies = await scan("browser-cookies")
        // B-M2: the -shm file is never offered alone; it goes with its database.
        XCTAssertEqual(cookies.map(\.url.lastPathComponent), ["cookies.sqlite"])
        for app in [RunningApp(bundleID: "org.mozilla.firefoxdeveloperedition", name: "Firefox Developer Edition"),
                    RunningApp(bundleID: "org.mozilla.nightly", name: "Firefox Nightly")] {
            for f in cookies { XCTAssertNotNil(RunningAppMatcher.blockingApp(for: f.ownerHints, running: [app]), app.name) }
        }
    }

    // B-M2: browsers' journal files are never offered on their own, so a database can't be picked without them.
    func testBrowserDataOffersDatabasesNotTheirJournals() async throws {
        let chrome = "Library/Application Support/Google/Chrome/Default/"
        for f in ["History", "History-journal", "Cookies", "Cookies-journal", "Web Data", "Web Data-journal"] { try file(chrome + f, bytes: 100) }
        let ff = "Library/Application Support/Firefox/Profiles/abc.default/"
        for f in ["formhistory.sqlite", "formhistory.sqlite-wal", "formhistory.sqlite-shm"] { try file(ff + f, bytes: 100) }
        var all: [Finding] = []
        for id in ["browser-history", "browser-cookies", "browser-forms"] { all += await scan(id) }
        XCTAssertEqual(Set(all.map(\.url.lastPathComponent)), ["History", "Cookies", "Web Data", "formhistory.sqlite"])
    }

    // B-L7: Chromium's Web Data also holds the search engines you added; the text says so.
    func testFormHistorySaysWhatElseGoes() async throws {
        try file("Library/Application Support/Google/Chrome/Default/Web Data", bytes: 100)
        XCTAssertTrue(Rules.rule("browser-forms")!.why.contains("search engines"))
        let forms = await scan("browser-forms")
        XCTAssertTrue(forms.first?.note?.contains("search engines") == true)
    }

    // A-L6: the Mail area never says attachments always stay on the server.
    func testMailBlurbNamesPOPAccounts() {
        XCTAssertTrue(Area.mail.blurb.contains("POP"))
        XCTAssertTrue(Rules.rule("mail-attachments")!.why.contains("POP"))
    }

    func testEveryRuleHasUniqueID() {
        XCTAssertEqual(Set(Rules.all.map(\.id)).count, Rules.all.count)
    }
}
