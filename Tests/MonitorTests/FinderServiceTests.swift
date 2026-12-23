import XCTest
import SwiftUI
import os
@testable import DustbunnyCore
@testable import Dustbunny

/// "Uninstall with Dustbunny" in Finder: what a request may contain, which apps it can show and pick, and when it's
/// refused. Made-up apps in a temporary folder and a pasteboard of its own; nothing real is read, picked or moved.
@MainActor
final class FinderServiceTests: XCTestCase {
    typealias Refusal = FinderService.Refusal

    var root: URL!
    var apps: URL!
    var homeApps: URL!
    var home: URL!
    var model: AppModel!
    var folders: [URL] { [apps, homeApps] }
    /// The apps macOS says are open, when a request asks.
    var openNow: [RunningApp] = []

    override func setUp() async throws {
        // Its real path (/private/var…), as Finder would give it.
        let temp = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temp) }
        root = URL(fileURLWithPath: String(cString: temp)).appendingPathComponent("FinderServiceTests-\(UUID())")
        apps = root.appendingPathComponent("Applications")
        home = root.appendingPathComponent("home")
        homeApps = home.appendingPathComponent("Applications")
        for d in [apps!, homeApps!] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        model = AppModel(store: HistoryStore(directory: root.appendingPathComponent("history")))
        model.running = []
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: made-up apps

    @discardableResult
    func make(_ place: URL, _ id: String, bytes: Int = 10_000) throws -> URL {
        let contents = place.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleShortVersionString": "1.0"],
                                                      format: .xml, options: 0)
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        try Data(count: bytes).write(to: contents.appendingPathComponent("data"))
        return place
    }

    func link(_ at: URL, to target: String) throws -> URL {
        try FileManager.default.createSymbolicLink(atPath: at.path, withDestinationPath: target)
        return at
    }

    /// Bundle IDs no real app has, so the check for another copy on this Mac finds none.
    func id(_ name: String) -> String { "com.example.\(root.lastPathComponent).\(name)" }

    func match(_ asked: [URL]) -> FinderService.Match {
        match(asked.map { .path($0.path) })
    }

    func match(_ asked: [FinderService.Asked]) -> FinderService.Match {
        FinderService.match(asked, installed: AppTraces.installedApps(in: folders), folders: folders)
    }

    /// The location Finder can send instead of a path: the file's number, as text.
    func byNumber(_ file: URL) throws -> String {
        let text = CFURLGetString(try XCTUnwrap(CFURLCreateFileReferenceURL(nil, file as CFURL, nil)?.takeRetainedValue())) as String
        XCTAssertTrue(text.hasPrefix("file:///.file/id="), text)
        return text
    }

    /// What a request made of these texts asks for.
    func sent(_ locations: [String]) -> [FinderService.Asked] {
        FinderService.files(on: pasteboard(locations.map { text in
            let item = NSPasteboardItem()
            item.setString(text, forType: .fileURL)
            return item
        }))
    }

    func assertRefused(_ asked: URL, _ why: Refusal, _ message: String = "", line: UInt = #line) {
        let m = match([asked])
        XCTAssertTrue(m.apps.isEmpty, message, line: line)
        XCTAssertEqual(m.refusal, why, message, line: line)
    }

    /// Asks as Finder's request does, with this test's folders and home.
    func ask(_ urls: URL...) async { await ask(all: urls) }

    func ask(all urls: [URL]) async {
        await model.uninstallFromFinder(urls.map { .path($0.path) }, folders: folders, home: home, openNow: { self.openNow }, refusal: { _ in nil })
    }

    // MARK: the request (R1, R3)

    /// The message in Info.plist has to be a method the app answers, or the item in Finder does nothing.
    func testTheProviderAnswersTheNameInInfoPlist() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/build-app.sh")
        let text = try String(contentsOf: script, encoding: .utf8)
        let found = try XCTUnwrap(text.range(of: "(?<=<key>NSMessage</key><string>)[^<]+", options: .regularExpression))
        let provider = FinderService(raise: {}, ask: { _ in })
        XCTAssertTrue(provider.responds(to: Selector("\(text[found]):userData:error:")))
    }

    func pasteboard(_ items: [NSPasteboardWriting]) -> NSPasteboard {
        let p = NSPasteboard.withUniqueName()
        addTeardownBlock { p.releaseGlobally() }
        p.clearContents()
        p.writeObjects(items)
        return p
    }

    func testReadsOnlyFileURLs() throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        let mixed = pasteboard([try XCTUnwrap(NSURL(string: "https://example.com/Notes.app")), app as NSURL, "/Applications/Text.app" as NSString])
        XCTAssertEqual(FinderService.files(on: mixed), [.path(app.path)])
        let many = pasteboard((0..<150).map { NSURL(fileURLWithPath: "/Applications/\($0).app") })
        XCTAssertEqual(FinderService.files(on: many).count, 100)
        // Older programs send a list of paths instead.
        let names = NSPasteboard.PasteboardType("NSFilenamesPboardType"), old = pasteboard([])
        old.declareTypes([names], owner: nil)
        old.setPropertyList([app.path], forType: names)
        XCTAssertEqual(FinderService.files(on: old), [.path(app.path)])
        XCTAssertEqual(FinderService.files(on: pasteboard([])), [], "nothing at all")
    }

    /// Finder can name a file by its number instead of its path. The number is compared with the apps' own, never
    /// turned into a path: that would make macOS look up any file, on any drive.
    func testAFileNumberIsComparedNotLookedUp() throws {
        let app = try make(apps.appendingPathComponent("Sub/Notes Plus.app"), id("notes"))
        let outside = try make(root.appendingPathComponent("Documents/A.app"), id("a"))
        for file in [app, outside] {
            let text = try byNumber(file), asked = sent([text])
            guard case .number(let number)? = asked.first else { return XCTFail("\(asked)") }
            XCTAssertTrue(text.contains("id=" + number), "still the number: \(number)")
        }
        XCTAssertEqual(match(sent([try byNumber(app)])).apps.map(\.id), [app.path])
        XCTAssertNil(match(sent([try byNumber(app)])).refusal)
        XCTAssertEqual(match(sent([try byNumber(app), try byNumber(outside)])).apps.map(\.id), [app.path])

        func why(_ text: String) -> Refusal? {
            let m = match(sent([text]))
            XCTAssertEqual(m.apps, [], text)
            return m.refusal
        }
        XCTAssertEqual(why(try byNumber(outside)), .elsewhere)
        XCTAssertEqual(why(try byNumber(app) + "/Contents/Inner.app"), .elsewhere, "something in the app")
        XCTAssertEqual(why("file:///.file/id=1.2"), .elsewhere, "no such file")
        XCTAssertEqual(why("file:///.file/id="), .elsewhere, "no number")
        XCTAssertEqual(why(try byNumber(try link(apps.appendingPathComponent("Link.app"), to: app.path))), .elsewhere, "a link to it")
        XCTAssertEqual(why(try byNumber(try link(apps.appendingPathComponent("Browser.app"), to: "/System/Applications/Browser.app"))), .macOS)
        // Any of macOS's own apps; only its number is read.
        let own = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: "/System/Applications").first { $0.hasSuffix(".app") })
        XCTAssertEqual(why(try byNumber(URL(fileURLWithPath: "/System/Applications/" + own))), .macOS)
    }

    /// The window comes forward for any request; only one with files goes on.
    func testTheRequestRaisesTheWindowAndHandsOverTheFiles() throws {
        var raised = 0, asked: [[FinderService.Asked]] = []
        let provider = FinderService(raise: { raised += 1 }, ask: { asked.append($0) })
        var error: NSString = ""
        provider.uninstallApp(pasteboard(["text" as NSString]), userData: "", error: &error)
        XCTAssertEqual(raised, 1)
        XCTAssertEqual(asked, [])
        provider.uninstallApp(pasteboard([NSURL(fileURLWithPath: "/Applications/A.app")]), userData: "", error: &error)
        XCTAssertEqual(raised, 2)
        XCTAssertEqual(asked, [[.path("/Applications/A.app")]])
    }

    // MARK: matching (R3, R4)

    func testMatchesByFileNotSpelling() throws {
        let app = try make(apps.appendingPathComponent("Sub/Notes Plus.app"), id("notes"))
        let shortcut = try link(apps.appendingPathComponent("Shortcut"), to: "Sub")
        for url in [app, URL(fileURLWithPath: app.path + "/", isDirectory: true),
                    URL(fileURLWithPath: apps.path + "//Sub/./Notes Plus.app"),
                    shortcut.appendingPathComponent("Notes Plus.app")] {
            let m = match([url])
            XCTAssertEqual(m.apps.map(\.id), [app.path], url.path)
            XCTAssertNil(m.refusal, url.path)
        }
        XCTAssertEqual(match([app, shortcut.appendingPathComponent("Notes Plus.app")]).apps.count, 1, "one app, once")
        // The same place by its longer name.
        let long = "/System/Volumes/Data" + app.path
        if FileManager.default.fileExists(atPath: long) { XCTAssertEqual(match([URL(fileURLWithPath: long)]).apps.map(\.id), [app.path]) }
        let upper = URL(fileURLWithPath: root.path + "/APPLICATIONS/sub/NOTES plus.app")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: upper.path), "a case-sensitive disk")
        XCTAssertEqual(match([upper]).apps.map(\.id), [app.path])
    }

    /// Two copies: exactly the one right-clicked.
    func testOfTwoCopiesTheOneAskedForIsMatched() throws {
        let one = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        let two = try make(homeApps.appendingPathComponent("Notes Plus.app"), id("notes"))
        XCTAssertEqual(match([one]).apps.map(\.id), [one.path])
        XCTAssertEqual(match([two]).apps.map(\.id), [two.path])
    }

    func testLocationsOutsideAreNeverLookedAt() throws {
        let installed = [InstalledApp(url: URL(fileURLWithPath: "/Applications/Real.app"), name: "Real", bundleID: "com.example.real", version: nil)]
        var seen: [String] = []
        let outside = ["/Users/someone/Documents/A.app", "/Volumes/Drive/A.app", "/Applications2/A.app", "/Applications",
                       "/Applications/../Users/someone/Documents/A.app", "/Applications/../A.app", "/Applications/Sub/Deep/A.app",
                       "/Applications/A.app/Contents/B.app", "/", "/System/Applications/Mail.app", "/System/../Users/A.app",
                       "/System/Volumes/Data/Users/A.app", "/System/Volumes/Data/../../Users/A.app"]
        for path in outside {
            let m = FinderService.match([.path(path)], installed: installed, folders: [URL(fileURLWithPath: "/Applications")],
                                        look: { seen.append($0); return nil })
            XCTAssertTrue(m.apps.isEmpty, path)
            XCTAssertEqual(m.refusal, path == "/System/Applications/Mail.app" ? .macOS : .elsewhere, path)
        }
        XCTAssertEqual(Set(seen), ["/Applications/Real.app"], "only the listed app itself")
    }

    /// A linked subfolder can lead anywhere, also to Documents or a drive that no longer answers.
    func testALinkedSubfolderIsNotFollowedOutside() throws {
        let documents = root.appendingPathComponent("Documents")
        try make(documents.appendingPathComponent("A.app"), id("a"))
        _ = try link(apps.appendingPathComponent("Out"), to: documents.path)
        _ = try link(apps.appendingPathComponent("Again"), to: "Out")
        _ = try link(apps.appendingPathComponent("Up"), to: "../Documents")
        for name in ["Out", "Again", "Up"] {
            var seen: [String] = []
            let m = FinderService.match([.path(apps.appendingPathComponent("\(name)/A.app").path)], installed: [], folders: folders,
                                        look: { seen.append($0); return FinderService.Look.at($0) })
            XCTAssertEqual(m.refusal, .elsewhere, name)
            XCTAssertFalse(seen.contains { $0.hasSuffix("A.app") }, "\(name): \(seen)")
        }
    }

    func testALinkIsNotTheAppItPointsTo() throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        let alias = try link(apps.appendingPathComponent("Link.app"), to: app.path)
        assertRefused(alias, .elsewhere)
        assertRefused(URL(fileURLWithPath: alias.path + "/", isDirectory: true), .elsewhere, "with a trailing slash")
    }

    func testOnlyListedAppsAreMatched() throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        assertRefused(try make(app.appendingPathComponent("Contents/Inner.app"), id("inner")), .elsewhere)
        assertRefused(try make(apps.appendingPathComponent("Inner.app/Helper.app"), id("helper")), .elsewhere, "one folder below, in an app")
        assertRefused(try make(apps.appendingPathComponent("One/Two/Deep.app"), id("deep")), .elsewhere)
        assertRefused(try make(root.appendingPathComponent("Downloads/New.app"), id("new")), .elsewhere)
        let file = apps.appendingPathComponent("Read me.txt")
        try Data("text".utf8).write(to: file)
        assertRefused(file, .elsewhere)
        assertRefused(apps, .elsewhere, "the folder itself")
    }

    func testEachRefusalHasItsSentence() throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        let gone = apps.appendingPathComponent("Asked Name.app")
        assertRefused(gone, .gone)
        // Dustbunny by its bundle ID, wherever a copy of it is. An app of Apple's in these folders isn't part of macOS.
        assertRefused(try make(apps.appendingPathComponent("Copy.app"), "com.oguzsabitay.dustbunny"), .dustbunny)
        assertRefused(try make(apps.appendingPathComponent("Own.app"), "com.apple.Own"), .apple)
        assertRefused(URL(fileURLWithPath: "/System/Applications/Asked Name.app"), .macOS)
        assertRefused(try link(apps.appendingPathComponent("Browser.app"), to: "/System/Cryptexes/App/Browser.app"), .macOS)
        let up = String(repeating: "../", count: apps.pathComponents.count - 1)
        assertRefused(try link(apps.appendingPathComponent("Relative.app"), to: up + "System/Applications/Browser.app"), .macOS)
        // Apple's removable apps are listed like any other.
        let pages = try make(apps.appendingPathComponent("Pages.app"), "com.apple.iWork.Pages")
        XCTAssertEqual(match([pages]).apps.map(\.id), [pages.path])

        let some = match([gone, app])
        XCTAssertEqual(some.apps.map(\.id), [app.path])
        XCTAssertEqual(some.refusal, .someOfThem)
        // The sentences about one app aren't said of several.
        XCTAssertEqual(match([gone, URL(fileURLWithPath: "/System/Applications/X.app")]).refusal, .noneOfThem)
        XCTAssertEqual(match([gone, apps.appendingPathComponent("Gone Too.app")]).refusal, .noneOfThem)
        let outside = ["A", "B"].map { root.appendingPathComponent("Documents/\($0).app") }
        XCTAssertEqual(match(outside).refusal, .elsewhere, "this one fits several too")

        let all: [Refusal] = [.busy, .late, .gone, .changed, .dustbunny, .macOS, .apple, .elsewhere, .someOfThem, .noneOfThem]
        XCTAssertEqual(Set(all.map(\.sentence)).count, all.count)
        XCTAssertFalse(all.contains { $0.sentence.contains("Asked Name") })
    }

    // MARK: picking (R2, R3)

    func testAskedAppIsPickedWithItsFilesUnpicked() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        let other = try make(apps.appendingPathComponent("A First.app"), id("first"))
        let data = home.appendingPathComponent("Library/Application Support/\(id("notes"))")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try Data(count: 5000).write(to: data.appendingPathComponent("f"))
        model.open(.history)
        await ask(app)
        XCTAssertEqual(model.screen, .uninstaller)
        XCTAssertEqual(model.selected, [app.path], "only the app")
        XCTAssertEqual(Set(model.extra.map(\.id)), [app.path, data.path], "its files are listed")
        XCTAssertTrue(model.extra.allSatisfy { $0.bytes > 0 }, "picked once measured")
        XCTAssertFalse(model.showConfirm)
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.uninstaller.asked, [app.path])
        XCTAssertEqual(model.uninstaller.open, app.path, "its files show")
        // The rest of the list is measured too.
        XCTAssertNotNil(model.uninstaller.traces[other.path])
        XCTAssertTrue(model.uninstaller.measured)
    }

    func testAskingTwiceKeepsItPicked() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        await ask(app)
        let before = model.uninstaller.askedCount
        await ask(app)
        XCTAssertEqual(model.selected, [app.path])
        XCTAssertGreaterThan(model.uninstaller.askedCount, before, "the view goes to it again")
        XCTAssertEqual(model.uninstaller.asked, [app.path])
    }

    /// Asked for again and unpicked by the person while it's measured: their click counts.
    func testOneUnpickedMeanwhileStaysUnpicked() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        await ask(app)
        whenAsked { self.model.selected.remove(app.path) }
        await ask(app)
        XCTAssertEqual(model.selected, [])
    }

    /// An app that was measured before shows that it's measured again, and can't be picked until then.
    func testTheRowShowsThatTheAppIsMeasured() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        await model.uninstaller.list(folders: folders)
        await model.uninstaller.measureRest(home: home, fullDiskAccess: false)
        XCTAssertNotNil(model.uninstaller.traces[app.path])
        var traces: [AppTrace]?, size: Int64?, asked = 0
        whenAsked { traces = self.model.uninstaller.traces[app.path]; size = self.model.uninstaller.sizes[app.path]; asked += 1 }
        await ask(app)
        XCTAssertEqual(asked, 1)
        XCTAssertNil(traces)
        XCTAssertNil(size)
        XCTAssertEqual(model.selected, [app.path])
        whenAsked { traces = self.model.uninstaller.traces[app.path] }
        await ask(app)
        XCTAssertNotNil(traces, "one that's picked stays as it is")
    }

    /// Two requests close together: both are shown, the later one first, and both are picked.
    func testTwoRequestsAtOnce() async throws {
        let one = try make(apps.appendingPathComponent("One.app"), id("one"))
        let two = try make(apps.appendingPathComponent("Two.app"), id("two"))
        async let first: Void = ask(one)
        async let second: Void = ask(two)
        _ = await (first, second)
        XCTAssertEqual(model.selected, [one.path, two.path])
        XCTAssertEqual(Set(model.uninstaller.asked), [one.path, two.path])
        XCTAssertEqual(Set(model.uninstaller.traces.keys), [one.path, two.path])

        model.unpick([one.path, two.path], in: .uninstall)
        async let again: Void = ask(one)
        async let same: Void = ask(one)
        _ = await (again, same)
        XCTAssertEqual(model.selected, [one.path], "the same app: the second doesn't unpick it")
    }

    /// Several that wait for the same look through the folders are answered together, still the latest first.
    func testTheLatestOfSeveralWaitingIsOnTop() async throws {
        let all = try ["One", "Two", "Three"].map { try make(apps.appendingPathComponent("\($0).app"), id($0)) }
        for task in all.map({ app in Task { await ask(app) } }) { await task.value }
        XCTAssertEqual(model.uninstaller.asked, all.reversed().map(\.path))
        XCTAssertEqual(model.uninstaller.open, all[2].path)
        XCTAssertEqual(model.selected, Set(all.map(\.path)))
        XCTAssertLessThan(model.uninstaller.askedCount, 3, "together")
    }

    /// The most that wait at once: a program that asks for a hundred things leaves room for the next request.
    func testARequestAfterALongOneIsNotDropped() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        let first = Task { await ask(apps.appendingPathComponent("Gone.app")) }
        let long = Task { await model.uninstallFromFinder((0..<FinderService.limit).map { .path("/Gone/\($0).app") }, folders: folders, home: home,
                                                          openNow: { [] }, refusal: { _ in nil }) }
        let last = Task { await ask(app) }
        for task in [first, long, last] { await task.value }
        XCTAssertEqual(model.selected, [app.path])
    }

    func testAnOpenOrProtectedAppIsShownNotPicked() async throws {
        let open = try make(apps.appendingPathComponent("Open.app"), id("open"))
        openNow = [RunningApp(bundleID: id("open"), name: "Open")]
        await ask(open)
        XCTAssertEqual(model.uninstaller.asked, [open.path])
        XCTAssertEqual(model.selected, [])
        XCTAssertNil(model.notice, "its row says why")

        // Quit since. macOS doesn't say so for an app without a Dock icon, so the list of open apps is still the old one.
        XCTAssertEqual(model.running.count, 1)
        openNow = []
        await ask(open)
        XCTAssertEqual(model.selected, [open.path])

        // One that belongs to macOS's system account, as an App Store app does. Only its owner is read.
        let protected = InstalledApp(url: URL(fileURLWithPath: "/usr/share"), name: "Protected", bundleID: id("protected"), version: nil)
        model.uninstaller.traces[protected.id] = []
        XCTAssertTrue(model.needsPassword(protected.url))
        model.pickAsked(protected)
        XCTAssertEqual(model.selected, [open.path])
    }

    /// Why nothing is shown is said in the window, on the screen that opened.
    func testARefusalIsSaid() async throws {
        await ask(apps.appendingPathComponent("Gone.app"))
        XCTAssertEqual(model.notice, Refusal.gone.sentence)
        XCTAssertEqual(model.screen, .uninstaller)
        XCTAssertEqual(model.uninstaller.asked, [])
        XCTAssertEqual(model.selected, [])
    }

    func testOtherPicksStay() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        model.pick(Finding(ruleID: "r", area: .largeFiles, url: root.appendingPathComponent("big"), title: "", detail: "", bytes: 1,
                           safety: .review))
        // One whose app has opened since it was picked, too: a request never unpicks.
        model.pick(Finding(ruleID: "r", area: .largeFiles, url: root.appendingPathComponent("cache"), title: "", detail: "", bytes: 1,
                           safety: .review, ownerHints: [id("editor")]))
        openNow = [RunningApp(bundleID: id("editor"), name: "Editor")]
        await ask(app)
        XCTAssertEqual(model.selected, [app.path, root.appendingPathComponent("big").path, root.appendingPathComponent("cache").path])
    }

    /// Gone by the time it was measured, or another app put in its place.
    func testAnAppThatChangedMeanwhileIsNotPicked() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        let away = root.appendingPathComponent("away.app")
        whenAsked { try? FileManager.default.moveItem(at: app, to: away) }
        await ask(app)
        XCTAssertEqual(model.selected, [])
        XCTAssertEqual(model.notice, Refusal.gone.sentence)

        try FileManager.default.moveItem(at: away, to: app)
        model.notice = nil
        whenAsked {
            try? FileManager.default.moveItem(at: app, to: away)
            try? FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        }
        await ask(app)
        XCTAssertEqual(model.selected, [])
        XCTAssertEqual(model.notice, Refusal.changed.sentence, "it is there, as an update leaves it")
    }

    // MARK: busy (R5)

    /// Runs `change` the moment the asked apps are put on top, before they are measured.
    func whenAsked(_ change: @escaping @MainActor () -> Void) {
        let u = model.uninstaller
        withObservationTracking { _ = u.askedCount } onChange: { MainActor.assumeIsolated(change) }
    }

    func testNothingIsPickedWhileBusy() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        func check(_ what: String, line: UInt = #line) {
            XCTAssertEqual(model.selected, [], what, line: line)
            XCTAssertEqual(model.uninstaller.asked, [], what, line: line)
            XCTAssertEqual(model.screen, .home, "\(what): the screen stays", line: line)
            XCTAssertEqual(model.notice, Refusal.busy.sentence, what, line: line)
            model.notice = nil
        }
        model.cleaning = true
        await ask(app)
        check("a clean")
        model.cleaning = false

        model.showConfirm = true
        await ask(app)
        check("a confirm, or its result")
        model.showConfirm = false

        // An empty session: nothing is put back, but Put back is under way when the request comes in.
        let session = CleanupSession(id: UUID(), date: Date(), records: [], failures: [], restored: false)
        let putBack = Task { await model.restore(session) }
        var said: String?
        let request = Task { await ask(app); said = model.notice }
        await putBack.value
        await request.value
        XCTAssertEqual(model.selected, [], "a Put back")
        XCTAssertEqual(model.screen, .home, "a Put back: the screen stays")
        XCTAssertEqual(said, Refusal.busy.sentence, "a Put back")
        model.notice = nil

        // One that starts while the apps are listed.
        withObservationTracking { _ = model.uninstaller.apps } onChange: { MainActor.assumeIsolated { self.model.showConfirm = true } }
        await ask(app)
        XCTAssertEqual(model.selected, [])
        XCTAssertEqual(model.uninstaller.asked, [])
        XCTAssertEqual(model.notice, Refusal.busy.sentence)
        model.showConfirm = false
        model.notice = nil

        // One that starts while the app is being measured.
        let other = try make(apps.appendingPathComponent("Other.app"), id("other"))
        whenAsked { self.model.showConfirm = true }
        await ask(app, other)
        XCTAssertEqual(model.selected, [])
        XCTAssertEqual(model.notice, Refusal.busy.sentence)
        XCTAssertTrue(model.uninstaller.measured, "the list is measured all the same")
        model.showConfirm = false
        await ask(app, other)
        XCTAssertEqual(model.selected, [app.path, other.path], "and once that's over, it works")
    }

    /// Three requests, one answered and two waiting, when something else starts: while the folders are looked through, or
    /// while the app is measured. Afterwards nothing is left waiting: each app can be asked for, measured and picked.
    func testNothingStaysBlockedWhateverComesInBetween() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        let other = try make(apps.appendingPathComponent("Other.app"), id("other"))
        let u = model.uninstaller
        let between: [(what: String, start: @MainActor () -> Void, end: @MainActor () -> Void)] = [
            ("a clean", { self.model.cleaning = true }, { self.model.cleaning = false }),
            ("a confirm", { self.model.showConfirm = true }, { self.model.showConfirm = false }),
            ("another screen", { self.model.go(.history) }, {}),
            ("Look again", { u.load(folders: self.folders, home: self.home, fullDiskAccess: false) }, {}),
            ("a Put back", { self.model.listsMayMissPutBack() }, {}),
        ]
        for (what, start, end) in between {
            for listing in [true, false] {
                let when = "\(what) while \(listing ? "listing" : "measuring")"
                model.unpick([app.path, other.path], in: .uninstall)
                var started = false
                let change: @MainActor () -> Void = { Task { started = true; start() } }
                if listing {
                    withObservationTracking { _ = u.loading } onChange: { MainActor.assumeIsolated(change) }
                } else {
                    whenAsked(change)
                }
                for task in [[app], [other], [app, other]].map({ asked in Task { await self.ask(all: asked) } }) { await task.value }
                XCTAssertTrue(started, when)
                end()
                model.notice = nil
                model.unpick([app.path, other.path], in: .uninstall)
                await ask(app, other)
                XCTAssertEqual(model.selected, [app.path, other.path], when)
                XCTAssertNil(model.notice, when)
                let deadline = Date().addingTimeInterval(20)
                while (u.loading || !u.measured) && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
                XCTAssertFalse(u.loading, when)
                XCTAssertTrue(u.measured, when)
                XCTAssertEqual(Set(u.traces.keys), [app.path, other.path], when)
            }
        }
    }

    /// A confirm or a result covers the window's note, so the answer to a request shows in the sheet. Nothing else does.
    func testTheBusyNoteShowsInTheSheet() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        model.cleaning = true
        await ask(app)
        XCTAssertEqual(model.notice, Refusal.busy.sentence)
        XCTAssertFalse(model.noticeIsInSheet, "no sheet")
        model.showConfirm = true
        XCTAssertTrue(model.noticeIsInSheet)
        model.showConfirm = false
        XCTAssertNil(model.notice, "not said again in the window once the sheet is closed")
        model.showConfirm = true
        model.notice = "Something else."
        XCTAssertFalse(model.noticeIsInSheet)
        // A request doesn't take the place of a note that waits under the sheet.
        await ask(app)
        XCTAssertEqual(model.notice, "Something else.")
        model.showConfirm = false
        XCTAssertEqual(model.notice, "Something else.")
    }

    // MARK: what another program could do with it (review, 2026-12-23)

    /// A program can promise the data and never hand it over. Reading waits for that, so it mustn't hold up Dustbunny.
    func testARequestThatHoldsItsDataBackDoesNotStopDustbunny() async throws {
        let handOver = DispatchSemaphore(value: 0), reads = OSAllocatedUnfairLock(initialState: 0)
        var asked = 0, raised = 0, late = 0
        let provider = FinderService(raise: { raised += 1 }, ask: { _ in asked += 1 }, late: { late += 1 }, read: { _ in
            if reads.withLock({ $0 += 1; return $0 }) == 1 { _ = handOver.wait(timeout: .now() + 20) }
            return [.path("/Applications/A.app")]
        }, wait: 0.2, pause: 0.5)
        var error: NSString = ""
        let start = Date()
        func request() { provider.uninstallApp(self.pasteboard([]), userData: "", error: &error) }
        request()
        request()
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        try await Task.sleep(for: .milliseconds(600))
        request()
        XCTAssertEqual(reads.withLock { $0 }, 1, "none is read while one is stuck")
        XCTAssertEqual(raised, 3)
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(late, 3, "said each time")
        handOver.signal()
        for _ in 0..<200 where asked == 0 { try await Task.sleep(for: .milliseconds(10)); request() }
        XCTAssertEqual(asked, 1, "and then requests work again")
    }

    /// A read that's done never ends the wait for a later one that's stuck.
    func testAFinishedReadDoesNotHideAStuckOne() async throws {
        let handOver = DispatchSemaphore(value: 0), reads = OSAllocatedUnfairLock(initialState: 0)
        let provider = FinderService(raise: {}, ask: { _ in }, read: { _ in
            if reads.withLock({ $0 += 1; return $0 }) > 1 { _ = handOver.wait(timeout: .now() + 20) }
            return []
        }, wait: 0.2, pause: 0)
        var error: NSString = ""
        // The first one's own end comes in once this gives way, with the second stuck.
        for _ in 0..<2 { provider.uninstallApp(pasteboard([]), userData: "", error: &error) }
        try await Task.sleep(for: .milliseconds(100))
        provider.uninstallApp(pasteboard([]), userData: "", error: &error)
        XCTAssertEqual(reads.withLock { $0 }, 2)
        for _ in 0..<3 { handOver.signal() }
    }

    func testALateRequestIsSaid() {
        model.requestCameLate()
        XCTAssertEqual(model.notice, Refusal.late.sentence)
        model.notice = "Something else."
        model.requestCameLate()
        XCTAssertEqual(model.notice, "Something else.")
    }

    /// One that hands its data over a little late, again and again, could take a second each time.
    func testAfterALateOneNothingIsReadForAWhile() async throws {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let provider = FinderService(raise: {}, ask: { _ in XCTFail("too late") }, read: { _ in
            reads.withLock { $0 += 1 }
            Thread.sleep(forTimeInterval: 0.3)
            return [.path("/Applications/A.app")]
        }, wait: 0.1, pause: 60)
        var error: NSString = ""
        provider.uninstallApp(pasteboard([]), userData: "", error: &error)
        try await Task.sleep(for: .milliseconds(600))
        provider.uninstallApp(pasteboard([]), userData: "", error: &error)
        XCTAssertEqual(reads.withLock { $0 }, 1)
    }

    /// Data that comes a little slowly but in time is used; after one that came too late, requests work again once the
    /// pause is over, and those turned away meanwhile don't make it longer.
    func testASlowRequestInTimeIsAnsweredAndALateOneOnlyPauses() async throws {
        let takes = OSAllocatedUnfairLock(initialState: 0.2)
        var asked = 0, late = 0
        let provider = FinderService(raise: {}, ask: { _ in asked += 1 }, late: { late += 1 }, read: { _ in
            Thread.sleep(forTimeInterval: takes.withLock { $0 })
            return [.path("/Applications/A.app")]
        }, wait: 1, pause: 1.5)
        var error: NSString = ""
        func request() { provider.uninstallApp(self.pasteboard([]), userData: "", error: &error) }
        for _ in 0..<2 { request() }
        XCTAssertEqual(asked, 2, "slow, but in time")
        XCTAssertEqual(late, 0)
        takes.withLock { $0 = 1.3 }
        request()
        let paused = Date()
        XCTAssertEqual(late, 1)
        takes.withLock { $0 = 0 }
        while Date().timeIntervalSince(paused) < 1 { try await Task.sleep(for: .milliseconds(200)); request() }
        XCTAssertEqual(asked, 2, "its data is in by now, but not used, and nothing is read yet")
        try await Task.sleep(for: .milliseconds(800))
        request()
        XCTAssertEqual(asked, 3)
    }

    /// Without Full Disk Access macOS asks when another app's container is read, so a request must not make Dustbunny
    /// read one: neither to measure it nor for the guard's look for a media library. A folder without read permission
    /// would hide the difference, so the library shows whether it was looked in.
    func testARequestReadsNoContainerWithoutFullDiskAccess() async throws {
        let own = PathGuard(home: home, applicationFolders: folders)
        model = AppModel(store: HistoryStore(directory: root.appendingPathComponent("history")), pathGuard: own, access: access(false))
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        let container = home.appendingPathComponent("Library/Containers/\(id("notes"))")
        let support = home.appendingPathComponent("Library/Application Support/\(id("notes"))")
        for d in [container, support] {
            try FileManager.default.createDirectory(at: d.appendingPathComponent("Data/Own.photoslibrary"), withIntermediateDirectories: true)
        }
        await model.uninstallFromFinder([.path(app.path)], folders: folders, home: home, openNow: { [] })
        XCTAssertEqual(model.selected, [app.path])
        XCTAssertEqual(Set(model.extra.map(\.id)), [app.path, container.path], "listed without a look; the other folder was looked in")
        XCTAssertNotNil(model.trashRefusal(container), "at the move it is looked in, and stays")
        // The move itself, with a made-up Trash: the app goes, what was listed without a look doesn't.
        let session = await Cleaner(pathGuard: own, trasher: MadeUpTrash(folder: root.appendingPathComponent("trash")))
            .clean(model.extra, dependsOn: [container.path: app.path])
        XCTAssertEqual(session.records.map(\.originalPath), [PathGuard.resolveParent(app).path])
        XCTAssertEqual(session.failures.map(\.path), [container.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: container.path))
    }

    struct MadeUpTrash: Trasher {
        let folder: URL
        func trash(_ url: URL) async throws -> URL? {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let to = folder.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: to)
            return to
        }
    }

    /// By hand, too: everything of an app's is measured, but for the folders macOS asks about. One that's only called
    /// Downloads, like the app, isn't such a folder.
    func testOnlyGuardedFoldersAreLeftOutWithoutFullDiskAccess() async throws {
        let own = PathGuard(home: home, applicationFolders: folders)
        let app = try make(apps.appendingPathComponent("Downloads.app"), id("downloads"))
        let plain = ["Library/Application Support/Downloads", "Library/Caches/Downloads", "Library/Logs/Downloads",
                     "Library/WebKit/\(id("downloads"))", "Library/HTTPStorages/\(id("downloads"))"]
        let guarded = ["Library/Containers/\(id("downloads"))"]
        for folder in (plain + guarded).map({ home.appendingPathComponent($0) }) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(count: 5000).write(to: folder.appendingPathComponent("f"))
        }
        // The guard still looks in here before it's listed.
        try FileManager.default.createDirectory(at: home.appendingPathComponent(plain[1] + "/Own.photoslibrary"), withIntermediateDirectories: true)
        func paths(_ list: [String]) -> Set<String> { Set(list.map { home.appendingPathComponent($0).path }) }
        XCTAssertTrue(AppTraces.places.allSatisfy { $0.folder.hasPrefix("Library/") }, "`asksFirst` counts on it")
        for full in [true, false] {
            model = AppModel(store: HistoryStore(directory: root.appendingPathComponent("history")), pathGuard: own, access: access(full))
            model.running = []
            let u = model.uninstaller
            await u.list(folders: folders)
            await u.measureRest(home: home, fullDiskAccess: full)
            let traces = try XCTUnwrap(u.traces[app.path])
            XCTAssertEqual(Set(traces.map(\.url.path)), paths(plain + guarded))
            XCTAssertEqual(Set(u.sizes.keys).subtracting([app.path]), paths(full ? plain + guarded : plain), "Full Disk Access: \(full)")
            model.toggleUninstall(u.apps[0], traces: traces)
            XCTAssertEqual(Set(model.extra.map(\.id)), paths(plain + guarded).subtracting(paths([plain[1]])).union([app.path]), "Full Disk Access: \(full)")
        }
    }

    /// What this Mac would say of Full Disk Access, without asking it.
    func access(_ full: Bool) -> SystemAccess {
        SystemAccess(system: .init(read: { .init(fullDiskAccess: full) }, fullDiskAccess: { full }, setLogin: { _ in }, askNotifications: {},
                                   askFinder: {}, guide: { _ in }, onPermissionChange: { _ in }))
    }

    func testWithFullDiskAccessAContainerIsLookedIn() async throws {
        model = AppModel(store: HistoryStore(directory: root.appendingPathComponent("history")),
                         pathGuard: PathGuard(home: home, applicationFolders: folders), access: access(true))
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        let container = home.appendingPathComponent("Library/Containers/\(id("notes"))")
        try FileManager.default.createDirectory(at: container.appendingPathComponent("Data/Own.photoslibrary"), withIntermediateDirectories: true)
        await model.uninstallFromFinder([.path(app.path)], folders: folders, home: home, openNow: { [] })
        XCTAssertEqual(Set(model.extra.map(\.id)), [app.path])
    }

    /// An app can be named like a folder of the person's own that macOS asks about.
    func testFoldersMacOSAsksAboutAreNotReadForAnAppNamedLikeThem() async throws {
        let u = model.uninstaller
        for name in ["AddressBook", "Knowledge"] {
            let app = try make(homeApps.appendingPathComponent("\(name).app"), id(name))
            let folder = home.appendingPathComponent("Library/Application Support/\(name)")
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("Own.photoslibrary"), withIntermediateDirectories: true)
            try Data(count: 5000).write(to: folder.appendingPathComponent("f"))
            await u.list(folders: folders)
            await u.measure(try XCTUnwrap(u.apps.first { $0.id == app.path }), home: home, fullDiskAccess: false)
            XCTAssertEqual(u.traces[app.path]?.map(\.url.path), [folder.path])
            XCTAssertNil(u.sizes[folder.path], name)
            XCTAssertTrue(AppModel.asksFirst(folder))
        }
        XCTAssertFalse(AppModel.asksFirst(home.appendingPathComponent("Library/Application Support/Knowledge Base")))
    }

    /// The person's own Applications folder can be a link, to Documents or a drive that no longer answers. The Uninstaller
    /// lists nothing through it, and a request doesn't look there either, by path or by number.
    func testALinkedApplicationsFolderIsNotFollowed() throws {
        let documents = root.appendingPathComponent("Documents")
        let app = try make(documents.appendingPathComponent("A.app"), id("a"))
        try FileManager.default.removeItem(at: homeApps)
        _ = try link(homeApps, to: documents.path)
        let installed = AppTraces.installedApps(in: folders)
        XCTAssertEqual(installed, [])
        for asked in [.path(homeApps.path + "/A.app"), try XCTUnwrap(sent([try byNumber(app)]).first)] {
            var seen: [String] = []
            let m = FinderService.match([asked], installed: installed, folders: folders, look: { seen.append($0); return FinderService.Look.at($0) })
            XCTAssertEqual(m.refusal, .elsewhere)
            XCTAssertEqual(seen, [])
        }
    }

    /// Picking asks whether there's another copy of the app. One on a network drive is never looked at: the drive may no
    /// longer answer.
    func testACopyOnANetworkDriveCountsWithoutALook() {
        let app = URL(fileURLWithPath: "/Applications/Real.app")
        var seen: [String] = []
        func other(_ places: String..., there: Bool = true) -> Bool {
            LeftoverWatcher.isAnotherCopy(places, of: app, drives: ["/", "/Volumes/Office", "/private/share"],
                                                 look: { seen.append($0); return there ? $0 : nil })
        }
        XCTAssertTrue(other("/Volumes/Office/Real.app"))
        XCTAssertTrue(other("/private/share/Apps/Real.app"))
        XCTAssertFalse(other("/Volumes/Office/.Trashes/501/Real.app"))
        XCTAssertFalse(other(app.path), "itself")
        XCTAssertEqual(seen, [])
        XCTAssertTrue(other("/Users/someone/Real.app"))
        XCTAssertFalse(other("/Users/someone/Real.app", there: false), "gone")
        XCTAssertFalse(other("/Volumes/Office 2/Real.app", there: false), "a drive that isn't there")
        XCTAssertEqual(seen, ["/Users/someone/Real.app", "/Users/someone/Real.app", "/Volumes/Office 2/Real.app"])
        let real = root.appendingPathComponent("Real.app")
        XCTAssertFalse(LeftoverWatcher.isAnotherCopy([root.path + "/Gone/Real.app"], of: real, drives: [root.path], look: { _ in nil }), "looked at on its own drive")
    }

    /// Without a network drive in play, only another copy that is there and not in a Trash counts, however it's spelled.
    func testCopiesOnThisMacAreJudgedByWhatIsThere() throws {
        let app = try make(apps.appendingPathComponent("Real.app"), id("real"))
        let copy = try make(root.appendingPathComponent("Documents/Real.app"), id("real"))
        let trashed = try make(home.appendingPathComponent(".Trash/Real.app"), id("real"))
        let toApp = try link(root.appendingPathComponent("Link.app"), to: app.path), toCopy = try link(root.appendingPathComponent("Copy.app"), to: copy.path)
        let nowhere = try link(root.appendingPathComponent("Nowhere.app"), to: root.path + "/gone.app")
        let linked = try link(root.appendingPathComponent("Apps"), to: apps.path).appendingPathComponent("Real.app")
        let drives = LeftoverWatcher.networkDrives()
        XCTAssertFalse(drives.contains { $0 == "/" || root.path.hasPrefix($0 + "/") }, "\(drives)")
        func another(_ place: URL, of app: URL) -> Bool { LeftoverWatcher.isAnotherCopy([place.path], of: app, drives: drives) }
        XCTAssertTrue(another(copy, of: app))
        XCTAssertTrue(another(toCopy, of: app))
        for place in [app, toApp, linked, trashed, nowhere, root.appendingPathComponent("Gone.app")] {
            XCTAssertFalse(another(place, of: app), place.path)
        }
        XCTAssertFalse(another(app, of: linked), "the app itself, reached through a link")
        XCTAssertTrue(LeftoverWatcher.isAnotherCopy([app, trashed, copy].map(\.path), of: app, drives: drives), "one of several")
        XCTAssertFalse(LeftoverWatcher.isAnotherCopy([], of: app, drives: drives))
    }

    /// Sent over and over, requests are answered together, and an app that's being measured isn't measured again.
    func testAFloodOfRequestsIsAnsweredTogether() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        let flood = (0..<200).map { i in Task { await ask(app, apps.appendingPathComponent("Gone \(i).app")) } }
        for task in flood { await task.value }
        XCTAssertEqual(model.selected, [app.path])
        XCTAssertLessThan(model.uninstaller.askedCount, 10, "answered one by one")
        await ask(app)
        XCTAssertEqual(model.uninstaller.asked, [app.path], "and the next one is answered")
    }

    /// Asked for twice while it's measured, then unpicked as soon as the first is done: the second doesn't pick it again.
    func testASecondRequestDoesNotUndoAnUntick() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        var second: Task<Void, Never>?
        whenAsked { second = Task { await self.ask(app) } }
        var unticked = false
        withObservationTracking { _ = model.selected } onChange: {
            MainActor.assumeIsolated { _ = Task { unticked = true; self.model.unpick([app.path], in: .uninstall) } }
        }
        await ask(app)
        await second?.value
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(unticked)
        XCTAssertEqual(model.selected, [])
    }

    /// Asked for with a big app, a small one can be measured with the rest of the list first. Ticked and unticked by hand
    /// by then, it isn't picked when its turn comes.
    func testOneUntickedBeforeItsTurnStaysUnticked() async throws {
        let big = try make(apps.appendingPathComponent("Big.app"), id("big"))
        for i in 0..<2000 { try Data(count: 1).write(to: big.appendingPathComponent("Contents/\(i)")) }
        let small = try make(apps.appendingPathComponent("Small.app"), id("small"))
        let u = model.uninstaller
        var seen: [Set<String>] = []
        whenAsked {
            Task {
                guard let app = u.apps.first(where: { $0.id == small.path }) else { return }
                await u.measure(app, home: self.home, fullDiskAccess: false)
                for _ in 0..<2 {
                    self.model.toggleUninstall(app, traces: u.traces[app.id] ?? [], refusal: { _ in nil })
                    seen.append(self.model.selected)
                }
            }
        }
        await ask(big, small)
        XCTAssertEqual(seen, [[small.path], []], "by hand, before the big one is measured")
        XCTAssertEqual(model.selected, [big.path])
        await ask(small)
        XCTAssertEqual(model.selected, [big.path, small.path], "asked for again, it is")
    }

    /// Clean up leaves an app hidden with "Never show this again", so a tick on it would promise what doesn't happen.
    func testAHiddenAppIsShownNotPicked() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        let before = model.ignored
        defer { model.ignored = before }
        model.ignored.insert(app.path)
        await ask(app)
        XCTAssertEqual(model.uninstaller.asked, [app.path])
        XCTAssertEqual(model.selected, [])
    }

    /// The confirm's list scrolls: an app a request added must not be under hundreds of a scan's finds.
    func testTheConfirmListsAppsFirst() {
        XCTAssertEqual(ConfirmSheet.order.prefix(2), [.uninstall, .apps])
        XCTAssertEqual(ConfirmSheet.order.count, Area.allCases.count)
        XCTAssertEqual(Set(ConfirmSheet.order), Set(Area.allCases))
    }

    /// An app picked and then opened: macOS may not say it opened, so the pick stays, and it must be possible to undo it.
    func testAPickedAppCanAlwaysBeUnpicked() {
        XCTAssertFalse(UninstallerModel.tickIsOff(picked: true, measured: true, open: true))
        XCTAssertTrue(UninstallerModel.tickIsOff(picked: false, measured: true, open: true))
        XCTAssertTrue(UninstallerModel.tickIsOff(picked: false, measured: false, open: false))
        XCTAssertFalse(UninstallerModel.tickIsOff(picked: false, measured: true, open: false))
        // And the tick does it: it's open, so it can't be picked again.
        let app = InstalledApp(url: URL(fileURLWithPath: "/Applications/\(root.lastPathComponent).app"), name: "Open", bundleID: id("open"), version: nil)
        model.toggleUninstall(app, traces: [], refusal: { _ in nil })
        XCTAssertEqual(model.selected, [app.id])
        model.running = [RunningApp(bundleID: id("open"), name: "Open")]
        for _ in 0..<2 {
            model.toggleUninstall(app, traces: [], refusal: { _ in nil })
            XCTAssertEqual(model.selected, [])
        }
    }

    // MARK: the list (R2)

    func testAskedAppsComeFirst() {
        let u = UninstallerModel()
        func app(_ name: String, _ size: Int64, _ used: TimeInterval) -> InstalledApp {
            let a = InstalledApp(url: URL(fileURLWithPath: "/Applications/\(name).app"), name: name, bundleID: name, version: nil)
            u.sizes[a.id] = size; u.traces[a.id] = []; u.lastUsed[a.id] = Date(timeIntervalSince1970: used)
            return a
        }
        u.apps = [app("Ant", 1, 30), app("Bee", 3, 10), app("Cat", 2, 20)]
        func names(_ sort: UninstallerModel.Sort, search: String = "") -> [String] { u.shown(search: search, sort: sort).map(\.name) }
        XCTAssertEqual(names(.size), ["Ant", "Bee", "Cat"], "in name order until all are measured")
        u.measured = true
        XCTAssertEqual(names(.name), ["Ant", "Bee", "Cat"])
        XCTAssertEqual(names(.size), ["Bee", "Cat", "Ant"])
        XCTAssertEqual(names(.used), ["Bee", "Cat", "Ant"])
        u.ask(for: [u.apps[2]])
        XCTAssertEqual(names(.name), ["Cat", "Ant", "Bee"])
        XCTAssertEqual(names(.size), ["Cat", "Bee", "Ant"])
        XCTAssertEqual(names(.used), ["Cat", "Bee", "Ant"])
        u.measured = false
        XCTAssertEqual(names(.size), ["Cat", "Ant", "Bee"], "also while the rest is measured")
        u.ask(for: [u.apps[0]])
        XCTAssertEqual(names(.name), ["Ant", "Cat", "Bee"], "the latest request first, the one before it kept")
        XCTAssertEqual(names(.name, search: "e"), ["Bee"], "a search still leaves out what doesn't match")
        u.forgetAsked()
        XCTAssertEqual(names(.name), ["Ant", "Bee", "Cat"])
    }

    /// The line under the screen's title: which apps are on top, whether they're picked, and what to press then.
    func testTheScreenSaysWhatWasChosenInFinder() {
        let u = UninstallerModel()
        u.apps = ["Ant", "Bee", "Cat"].map { InstalledApp(url: URL(fileURLWithPath: "/Applications/\($0).app"), name: $0, bundleID: $0, version: nil) }
        let ant = u.apps[0], bee = u.apps[1], cat = u.apps[2]
        for a in u.apps { u.sizes[a.id] = 1; u.traces[a.id] = [] }
        func line(_ selected: [InstalledApp], hidden: [InstalledApp] = []) -> String? {
            u.askedLine(selected: Set(selected.map(\.id)), hidden: Set(hidden.map(\.id)))
        }
        XCTAssertNil(line([cat]), "nothing asked for")
        u.measureAgain(ant)
        u.ask(for: [ant])
        XCTAssertEqual(line([cat]), "The app on top is here for “Uninstall with Dustbunny”, being measured. Nothing moves until you confirm.")
        u.traces[ant.id] = []
        XCTAssertEqual(line([cat]), "The app on top is here for “Uninstall with Dustbunny”, but not picked. Nothing moves until you confirm.")
        XCTAssertEqual(line([ant]), "The app on top is picked, for “Uninstall with Dustbunny”. Want it gone? Press Clean up. Didn't ask for this? Untick it.")
        // Clean up leaves an app hidden with "Never show this again", so it isn't said to go.
        XCTAssertEqual(line([ant], hidden: [ant]), "The app on top is hidden with “Never show this again”, so Clean up leaves it. You can change that in Settings.")
        u.ask(for: [bee])
        XCTAssertEqual(line([ant]), "Some of the apps on top are picked, for “Uninstall with Dustbunny”. Want them gone? Press Clean up. Didn't ask for this? Untick them.")
        XCTAssertEqual(line([ant, bee], hidden: [ant]), line([bee]), "one of them hidden: only some go")
        XCTAssertEqual(line([ant, bee]), "The apps on top are picked, for “Uninstall with Dustbunny”. Want them gone? Press Clean up. Didn't ask for this? Untick them.")
        XCTAssertEqual(line([]), "The apps on top are here for “Uninstall with Dustbunny”, but not picked. Nothing moves until you confirm.")
        XCTAssertEqual(line([ant, bee], hidden: [ant, bee]), "The apps on top are hidden with “Never show this again”, so Clean up leaves them. You can change that in Settings.")
        // Uninstalled since: the usual line is back.
        u.removeTrashed([ant.id, bee.id])
        XCTAssertNil(line([]))
    }

    /// The Uninstaller with made-up apps, in a window that is never shown. Nothing in it looks at the disk's apps.
    func host(asked: Bool, measured: Bool = true) throws -> (view: NSView, field: NSTextField, list: NSScrollView) {
        model.phase = .scanned
        let u = model.uninstaller
        u.apps = (10..<40).map { InstalledApp(url: URL(fileURLWithPath: "/Applications/\(root.lastPathComponent)-\($0).app"), name: "App \($0)", bundleID: id("\($0)"), version: nil) }
        for a in u.apps { u.sizes[a.id] = 1; u.traces[a.id] = [AppTrace(url: home.appendingPathComponent("x"), exact: true)] }
        u.loaded = true
        u.measured = true
        if !measured { u.measureAgain(u.apps[29]) }
        if asked { u.ask(for: [u.apps[29]]) }
        let host = NSHostingView(rootView: UninstallerView().environment(model).frame(width: 830, height: 640))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 830, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        addTeardownBlock { @MainActor in window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        settle()
        func find<V: NSView>(_ v: NSView, _ fits: @escaping (V) -> Bool) -> V? {
            if let v = v as? V, fits(v) { return v }
            return v.subviews.lazy.compactMap { find($0, fits) }.first
        }
        return (host, try XCTUnwrap(find(host) { (f: NSTextField) in f.isEditable }), try XCTUnwrap(find(host) { (_: NSScrollView) in true }))
    }

    func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.4)) }

    /// Found in a rendered picture: a screen that opened on a request, as when the request starts Dustbunny, had its
    /// search field and "Sort by" out of place.
    func testAScreenThatOpensOnARequestIsLaidOutAsUsual() throws {
        let plain = try host(asked: false), usual = plain.field.convert(plain.field.bounds, to: nil)
        model.open(.uninstaller)
        let asked = try host(asked: true)
        XCTAssertEqual(asked.field.convert(asked.field.bounds, to: nil), usual)
        // Its files come in once it's measured, after the first layout.
        let u = model.uninstaller, app = u.apps[29], traces = try XCTUnwrap(u.traces[app.id])
        u.forgetAsked()
        u.open = nil
        let measuring = try host(asked: true, measured: false)
        XCTAssertNil(u.traces[app.id])
        XCTAssertEqual(measuring.field.convert(measuring.field.bounds, to: nil), usual, "while it's measured")
        u.sizes[app.id] = 1
        u.traces[app.id] = traces
        settle()
        XCTAssertEqual(measuring.field.convert(measuring.field.bounds, to: nil), usual, "and after")
    }

    /// Scrolled down and searching for another app when the request comes in.
    func testTheListGoesToTheAskedApp() throws {
        let (view, field, list) = try host(asked: false)
        view.window?.makeFirstResponder(field)
        field.currentEditor()?.insertText("App 1")
        settle()
        XCTAssertEqual(field.stringValue, "App 1")
        list.contentView.scroll(to: NSPoint(x: 0, y: 150))
        list.reflectScrolledClipView(list.contentView)
        settle()
        XCTAssertGreaterThan(list.contentView.bounds.minY, 50)
        model.uninstaller.ask(for: [model.uninstaller.apps[29]])
        settle()
        XCTAssertEqual(field.stringValue, "")
        XCTAssertEqual(list.contentView.bounds.minY, 0, accuracy: 1)
    }

    /// On top only while the screen is open and until Look again.
    func testAskedAppsAreForgotten() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        await ask(app)
        model.go(.history)
        XCTAssertEqual(model.uninstaller.asked, [], "another screen")
        XCTAssertNil(model.uninstaller.open)
        XCTAssertEqual(model.selected, [app.path], "the pick stays, as one made by hand")
        withObservationTracking { _ = model.uninstaller.loading } onChange: { MainActor.assumeIsolated { self.model.go(.history) } }
        await ask(app)
        XCTAssertEqual(model.uninstaller.asked, [], "also one opened while the apps were listed")
        await ask(app)
        XCTAssertEqual(model.uninstaller.asked, [app.path])
        try Data(count: 500_000).write(to: app.appendingPathComponent("Contents/more"))
        model.uninstaller.load(folders: folders, home: home, fullDiskAccess: false)
        XCTAssertEqual(model.uninstaller.asked, [], "Look again")
        while !model.uninstaller.measured { await Task.yield() }
        XCTAssertGreaterThan(try XCTUnwrap(model.uninstaller.sizes[app.path]), 400_000, "everything is measured again")
    }

    /// A Put back brought files of an app back: they're found again, also when a request from Finder opens the list first.
    func testARequestAfterAPutBackMeasuresEverythingAgain() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        let other = try make(apps.appendingPathComponent("Other.app"), id("other"))
        let data = home.appendingPathComponent("Library/Caches/\(id("other"))")
        await ask(app)
        XCTAssertEqual(model.uninstaller.traces[other.path]?.count, 0)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        model.listsMayMissPutBack()
        var measured = true
        whenAsked { measured = self.model.uninstaller.measured }
        await ask(app)
        XCTAssertFalse(measured, "in name order until all are measured again")
        XCTAssertEqual(model.uninstaller.traces[other.path]?.map(\.url.path), [data.path])
        XCTAssertTrue(model.uninstaller.loaded)
        XCTAssertTrue(model.uninstaller.measured)
    }

    /// Moved on before the app was measured: it isn't on top any more, so it isn't picked unseen.
    func testNothingIsPickedOnceItIsNotOnTop() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        func whenListing(_ change: @escaping @MainActor () -> Void) {
            withObservationTracking { _ = model.uninstaller.loading } onChange: { MainActor.assumeIsolated(change) }
        }
        whenListing { self.model.go(.history) }
        await ask(app)
        XCTAssertEqual(model.selected, [], "another screen while the apps are listed")
        XCTAssertEqual(model.screen, .history)

        whenAsked { self.model.go(.history) }
        await ask(app)
        XCTAssertEqual(model.selected, [], "another screen while it's measured")

        whenAsked { Task { self.model.go(.history); self.model.go(.uninstaller) } }
        await ask(app)
        XCTAssertEqual(model.selected, [], "gone and back")

        whenAsked { Task { self.model.uninstaller.load(folders: self.folders, home: self.home, fullDiskAccess: false) } }
        await ask(app)
        XCTAssertEqual(model.selected, [], "Look again")
        XCTAssertNil(model.notice)
        while model.uninstaller.loading || !model.uninstaller.measured { await Task.yield() }
        XCTAssertNotNil(model.uninstaller.traces[app.path])

        await ask(app)
        XCTAssertEqual(model.selected, [app.path], "and the next request works")
    }

    /// Opening the screen, Look again and requests in any order, and an app that goes meanwhile: in the end every app
    /// there is has been measured, and nothing waits for ever.
    func testTheListIsCompleteWhateverOverlaps() async throws {
        let one = try make(apps.appendingPathComponent("One.app"), id("one"))
        let two = try make(apps.appendingPathComponent("Two.app"), id("two"))
        let u = model.uninstaller
        func load() { u.load(folders: folders, home: home, fullDiskAccess: false) }
        func check(_ what: String, apps: Set<String>, line: UInt = #line) async {
            let end = Date().addingTimeInterval(20)
            while (u.loading || !u.measured || !apps.isSubset(of: u.traces.keys)) && Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
            // Whatever is still on its way would change this.
            try? await Task.sleep(for: .milliseconds(100))
            XCTAssertFalse(u.loading, what, line: line)
            XCTAssertTrue(u.loaded, what, line: line)
            XCTAssertTrue(u.measured, what, line: line)
            XCTAssertEqual(Set(u.apps.map(\.id)), apps, what, line: line)
            for app in u.apps { XCTAssertNotNil(u.total(app), what, line: line) }
        }
        load()
        await ask(one)
        await check("the screen opened, then a request", apps: [one.path, two.path])
        XCTAssertEqual(model.selected, [one.path])

        let request = Task { await ask(two) }
        await Task.yield()
        load()
        load()
        await request.value
        await check("a request, then Look again twice", apps: [one.path, two.path])

        whenAsked { Task { load() } }
        await ask(two)
        await check("Look again while it's measured", apps: [one.path, two.path])

        whenAsked { try? FileManager.default.removeItem(at: one) }
        await ask(two)
        await check("another app went while this one was measured", apps: [one.path, two.path])
        await ask(two)
        await check("and is off the list the next time", apps: [two.path])
        XCTAssertTrue(model.selected.contains(two.path))
    }

    /// Two looks through the folders at once: the later one counts, however long the first takes.
    func testAnOlderListNeverReplacesANewerOne() async throws {
        for i in 0..<300 { try make(apps.appendingPathComponent("App \(i).app"), id("\(i)"), bytes: 1) }
        let one = try make(homeApps.appendingPathComponent("One.app"), id("one"))
        let u = model.uninstaller
        let first = Task { await u.list(folders: folders) }
        while !u.loading { await Task.yield() }
        await u.list(folders: [homeApps])
        await first.value
        XCTAssertEqual(u.apps.map(\.id), [one.path])
    }

    /// Measured twice at once, the one under way does it all, and only then are the sizes "all in".
    func testOnlyOneMeasuresTheList() async throws {
        for name in ["One", "Two"] { try make(apps.appendingPathComponent("\(name).app"), id(name)) }
        let u = model.uninstaller
        await u.list(folders: folders)
        let first = Task { await u.measureRest(home: home, fullDiskAccess: false) }
        await Task.yield()
        for _ in 0..<2 {
            await u.measureRest(home: home, fullDiskAccess: false)
            XCTAssertFalse(u.measured)
        }
        await first.value
        XCTAssertTrue(u.measured)
        XCTAssertEqual(u.traces.count, 2)
    }

    /// macOS's own apps and Dustbunny aren't offered, but what they use still counts as another app's data.
    func testTheListLeavesOutMacOSAndDustbunny() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        try make(apps.appendingPathComponent("Own.app"), "com.apple.Own")
        try make(apps.appendingPathComponent("Copy.app"), "com.oguzsabitay.dustbunny")
        await model.uninstaller.list(folders: folders)
        XCTAssertEqual(model.uninstaller.apps.map(\.id), [app.path])
        XCTAssertEqual(model.uninstaller.installed.count, 3)
    }

    /// Without Full Disk Access macOS would ask about another app's container, so it isn't measured.
    func testAContainerIsMeasuredOnlyWithFullDiskAccess() async throws {
        try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        let container = home.appendingPathComponent("Library/Containers/\(id("notes"))")
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        try Data(count: 5000).write(to: container.appendingPathComponent("f"))
        let u = model.uninstaller
        await u.list(folders: folders)
        await u.measure(u.apps[0], home: home, fullDiskAccess: false)
        XCTAssertEqual(u.traces[u.apps[0].id]?.map(\.url.path), [container.path])
        XCTAssertNil(u.sizes[container.path])
        await u.measure(u.apps[0], home: home, fullDiskAccess: true)
        XCTAssertNotNil(u.sizes[container.path])
    }

    /// Listing again keeps what's known of the apps that are the same, and forgets it for one that went and came back.
    func testListingAgainKeepsWhatIsKnown() async throws {
        let same = try make(apps.appendingPathComponent("Same.app"), id("same"))
        let back = try make(apps.appendingPathComponent("Back.app"), id("back"))
        let u = model.uninstaller
        await u.list(folders: folders)
        await u.measureRest(home: home, fullDiskAccess: false)
        XCTAssertEqual(Set(u.traces.keys), [same.path, back.path])
        try FileManager.default.removeItem(at: back)
        await u.list(folders: folders)
        XCTAssertEqual(u.apps.map(\.id), [same.path])
        try make(back, id("back"), bytes: 500_000)
        await u.list(folders: folders)
        XCTAssertTrue(u.measured, "the order doesn't jump")
        XCTAssertEqual(Set(u.traces.keys), [same.path])
        await u.measureRest(home: home, fullDiskAccess: false)
        XCTAssertGreaterThan(try XCTUnwrap(u.sizes[back.path]), 400_000)
    }

    // MARK: after an update (R6)

    func testServicesAreRefreshedOncePerBuild() throws {
        let d = try temporaryDefaults()
        var times = 0
        func start(_ build: String, _ path: String) { FinderService.refreshOnce(build: build, at: path, defaults: d) { times += 1 } }
        for build in ["1", "1", "2", "2"] { start(build, "/Applications/Dustbunny.app") }
        XCTAssertEqual(times, 2)
        // Opened from its disk image first, then copied to Applications.
        start("3", "/Volumes/Dustbunny/Dustbunny.app")
        for _ in 0..<2 { start("3", "/Applications/Dustbunny.app") }
        XCTAssertEqual(times, 4)
    }
}
