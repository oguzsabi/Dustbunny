import XCTest
import SwiftUI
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
    func ask(_ urls: URL...) async {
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

        let all: [Refusal] = [.busy, .gone, .dustbunny, .macOS, .apple, .elsewhere, .someOfThem, .noneOfThem]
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
        XCTAssertEqual(model.notice, Refusal.gone.sentence)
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
        let request = Task { await ask(app) }
        await putBack.value
        await request.value
        XCTAssertEqual(model.selected, [], "a Put back")
        XCTAssertEqual(model.screen, .home, "a Put back: the screen stays")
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
        whenAsked { self.model.showConfirm = true }
        await ask(app)
        XCTAssertEqual(model.selected, [])
        XCTAssertEqual(model.notice, Refusal.busy.sentence)
        XCTAssertTrue(model.uninstaller.measured, "the list is measured all the same")
        model.showConfirm = false
        await ask(app)
        XCTAssertEqual(model.selected, [app.path], "and once that's over, it works")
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
        model.showConfirm = false
        XCTAssertEqual(model.notice, "Something else.")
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
        XCTAssertNil(u.askedLine(selected: [cat.id]), "nothing asked for")
        u.measureAgain(ant)
        u.ask(for: [ant])
        XCTAssertEqual(u.askedLine(selected: [cat.id]), "The app you chose in Finder is on top, being measured. Nothing moves until you confirm.")
        u.traces[ant.id] = []
        XCTAssertEqual(u.askedLine(selected: [cat.id]), "The app you chose in Finder is on top, but not picked. Nothing moves until you confirm.")
        XCTAssertEqual(u.askedLine(selected: [ant.id]), "The app you chose in Finder is picked. Press Clean up next; nothing moves until you confirm.")
        u.ask(for: [bee])
        XCTAssertEqual(u.askedLine(selected: [ant.id]), "Some apps you chose in Finder are picked. Press Clean up next; nothing moves until you confirm.")
        XCTAssertEqual(u.askedLine(selected: [ant.id, bee.id]), "The apps you chose in Finder are picked. Press Clean up next; nothing moves until you confirm.")
        XCTAssertEqual(u.askedLine(selected: []), "The apps you chose in Finder are on top, but not picked. Nothing moves until you confirm.")
        // Uninstalled since: the usual line is back.
        u.removeTrashed([ant.id, bee.id])
        XCTAssertNil(u.askedLine(selected: []))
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
        for build in ["1", "1", "2", "2"] { FinderService.refreshOnce(build: build, defaults: d) { times += 1 } }
        XCTAssertEqual(times, 2)
    }
}
