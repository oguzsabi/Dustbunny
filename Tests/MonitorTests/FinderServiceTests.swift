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
        FinderService.match(asked, installed: AppTraces.installedApps(in: folders), folders: folders)
    }

    func assertRefused(_ asked: URL, _ why: Refusal, _ message: String = "", line: UInt = #line) {
        let m = match([asked])
        XCTAssertTrue(m.apps.isEmpty, message, line: line)
        XCTAssertEqual(m.refusal, why, message, line: line)
    }

    /// Asks as Finder's request does, with this test's folders and home.
    func ask(_ urls: URL...) async {
        await model.uninstallFromFinder(urls, folders: folders, home: home, refusal: { _ in nil })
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
        XCTAssertEqual(FinderService.files(on: mixed).map(\.path), [app.path])
        let many = pasteboard((0..<150).map { NSURL(fileURLWithPath: "/Applications/\($0).app") })
        XCTAssertEqual(FinderService.files(on: many).count, 100)
        // Finder can name a file by its number instead of its path.
        let byNumber = NSPasteboardItem()
        let reference = try XCTUnwrap(CFURLCreateFileReferenceURL(nil, app as CFURL, nil)?.takeRetainedValue())
        let text = CFURLGetString(reference) as String
        XCTAssertTrue(text.hasPrefix("file:///.file/id="), text)
        byNumber.setString(text, forType: .fileURL)
        XCTAssertEqual(FinderService.files(on: pasteboard([byNumber])).map(\.path), [app.path])
    }

    /// The window comes forward for any request; only one with files goes on.
    func testTheRequestRaisesTheWindowAndHandsOverTheFiles() throws {
        var raised = 0, asked: [[String]] = []
        let provider = FinderService(raise: { raised += 1 }, ask: { asked.append($0.map(\.path)) })
        var error: NSString = ""
        provider.uninstallApp(pasteboard(["text" as NSString]), userData: "", error: &error)
        XCTAssertEqual(raised, 1)
        XCTAssertEqual(asked, [])
        provider.uninstallApp(pasteboard([NSURL(fileURLWithPath: "/Applications/A.app")]), userData: "", error: &error)
        XCTAssertEqual(raised, 2)
        XCTAssertEqual(asked, [["/Applications/A.app"]])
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
                       "/Applications/A.app/Contents/B.app", "/", "/System/Applications/Mail.app", "/System/../Users/A.app"]
        for path in outside {
            let m = FinderService.match([URL(fileURLWithPath: path)], installed: installed, folders: [URL(fileURLWithPath: "/Applications")],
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
            let m = FinderService.match([apps.appendingPathComponent("\(name)/A.app")], installed: [], folders: folders,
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
        // Dustbunny by its bundle ID, wherever a copy of it is, and macOS's own.
        assertRefused(try make(apps.appendingPathComponent("Copy.app"), "com.oguzsabitay.dustbunny"), .dustbunny)
        assertRefused(try make(apps.appendingPathComponent("Own.app"), "com.apple.Own"), .macOS)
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
        XCTAssertEqual(match([gone, URL(fileURLWithPath: "/System/Applications/X.app")]).refusal, .gone, "none: the first reason")

        let all: [Refusal] = [.busy, .gone, .dustbunny, .macOS, .elsewhere, .someOfThem]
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
    }

    func testAnOpenOrProtectedAppIsShownNotPicked() async throws {
        let open = try make(apps.appendingPathComponent("Open.app"), id("open"))
        model.running = [RunningApp(bundleID: id("open"), name: "Open")]
        await ask(open)
        XCTAssertEqual(model.uninstaller.asked, [open.path])
        XCTAssertEqual(model.selected, [])
        XCTAssertNil(model.notice, "its row says why")

        // One that belongs to macOS's system account, as an App Store app does. Only its owner is read.
        let protected = InstalledApp(url: URL(fileURLWithPath: "/usr/share"), name: "Protected", bundleID: id("protected"), version: nil)
        model.uninstaller.traces[protected.id] = []
        XCTAssertTrue(model.needsPassword(protected.url))
        model.pickAsked(protected)
        XCTAssertEqual(model.selected, [])
    }

    func testOtherPicksStay() async throws {
        let app = try make(apps.appendingPathComponent("Notes Plus.app"), id("notes"))
        model.pick(Finding(ruleID: "r", area: .largeFiles, url: root.appendingPathComponent("big"), title: "", detail: "", bytes: 1,
                           safety: .review))
        await ask(app)
        XCTAssertEqual(model.selected, [app.path, root.appendingPathComponent("big").path])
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

    /// The Uninstaller with made-up apps, in a window that is never shown. Nothing in it looks at the disk's apps.
    func host(asked: Bool) throws -> (view: NSView, field: NSTextField, list: NSScrollView) {
        model.phase = .scanned
        let u = model.uninstaller
        u.apps = (10..<40).map { InstalledApp(url: URL(fileURLWithPath: "/Applications/\(root.lastPathComponent)-\($0).app"), name: "App \($0)", bundleID: id("\($0)"), version: nil) }
        for a in u.apps { u.sizes[a.id] = 1; u.traces[a.id] = [AppTrace(url: home.appendingPathComponent("x"), exact: true)] }
        u.loaded = true
        u.measured = true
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
