import XCTest
@testable import DustbunnyCore
@testable import Dustbunny

/// Uninstalling: which running things stop it, the confirm's "Also move its data" box (off until ticked), when the
/// leftovers note gives a second chance, and deleted apps' data on the Leftovers screen. Nothing real is moved.
@MainActor
final class UninstallDataTests: XCTestCase {
    var dir: URL!
    var model: AppModel!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("UninstallDataTests-\(UUID())")
        model = AppModel(store: HistoryStore(directory: dir))
        model.running = []
    }

    override func tearDown() async throws {
        LeftoverWatcher.shared.offers = []
        try? FileManager.default.removeItem(at: dir)
    }

    func app(_ name: String, _ id: String) -> InstalledApp {
        InstalledApp(url: URL(fileURLWithPath: "/Applications/\(name)-\(dir.lastPathComponent).app"), name: name, bundleID: id, version: nil)
    }

    func trace(_ rel: String, exact: Bool = true) -> AppTrace {
        AppTrace(url: model.home.appendingPathComponent(rel), exact: exact)
    }

    func finding(_ rule: String, _ path: String) -> Finding {
        Finding(ruleID: rule, area: .junk, url: URL(fileURLWithPath: path), title: "", detail: "", bytes: 1, safety: .review,
                ownerHints: ["com.example.Cleaner", "Cleaner"])
    }

    // MARK: what stops an uninstall

    /// Found by the maintainer: an app whose Finder extension macOS kept running couldn't be picked, with no reason
    /// shown, and an extension can't be quit. It no longer stops removing the app or a deleted app's data.
    func testABackgroundExtensionDoesntStopAnUninstall() {
        let ext = RunningApp(bundleID: "com.example.Cleaner.FinderSyncExtension", name: "Cleaner_Extension", isExtension: true)
        for f in [finding(ManualRule.uninstall, "/Applications/Cleaner.app"), finding("unused-apps", "/Applications/Cleaner.app"),
                  finding(ManualRule.uninstall, "/u/Library/Caches/com.example.Cleaner"),
                  finding(ManualRule.removedApp, "/u/Library/Caches/com.example.Cleaner"),
                  finding(ManualRule.orphans, "/u/Library/WebKit/com.example.Cleaner")] {
            XCTAssertNil(AppModel.blockingApp(for: f, running: [ext]), "\(f.ruleID) \(f.url.path)")
        }
        model.running = [ext]
        let cleaner = app("Cleaner", "com.example.Cleaner")
        model.toggleUninstall(cleaner, traces: [], refusal: { _ in nil })
        XCTAssertTrue(model.selected.contains(cleaner.id), "it can be picked")
    }

    /// The app itself and its menu bar helper still stop it, and cleaning a cache keeps the strict rule.
    func testTheAppItsHelpersAndCachesKeepTheLock() {
        let uninstall = finding(ManualRule.uninstall, "/Applications/Cleaner.app")
        XCTAssertEqual(AppModel.blockingApp(for: uninstall, running: [RunningApp(bundleID: "com.example.Cleaner", name: "Cleaner")]), "Cleaner")
        XCTAssertEqual(AppModel.blockingApp(for: uninstall, running: [RunningApp(bundleID: "com.example.Cleaner.Menu", name: "Cleaner Menu")]),
                       "Cleaner Menu")
        let ext = RunningApp(bundleID: "com.example.Cleaner.Widget", name: "Cleaner Widget", isExtension: true)
        XCTAssertEqual(AppModel.blockingApp(for: finding("user-caches", "/u/Library/Caches/com.example.Cleaner"), running: [ext]),
                       "Cleaner Widget")
    }

    // MARK: the box

    func pickNotes() -> (app: InstalledApp, data: Set<String>) {
        let notes = app("Notes Plus", "com.example.notes")
        model.uninstaller.installed = [notes]
        let traces = [trace("Library/Application Support/com.example.notes"), trace("Library/Containers/com.example.notes")]
        model.toggleUninstall(notes, traces: traces, refusal: { _ in nil })
        return (notes, Set(traces.map(\.url.path)))
    }

    func testPickingAnAppPicksOnlyTheApp() {
        let (notes, data) = pickNotes()
        XCTAssertEqual(model.selected, [notes.id])
        let files = model.extra.filter { data.contains($0.id) }
        XCTAssertEqual(files.count, 2, "its files are listed, to pick one by one")
        XCTAssertTrue(files.allSatisfy { $0.safety == .review })
    }

    func testTheBoxStartsOffAndTakesAllTheDataWhenTicked() {
        let (notes, data) = pickNotes()
        model.showConfirm = true
        XCTAssertEqual(Set(model.confirmData.map(\.id)), data, "there's data to ask about")
        XCTAssertFalse(model.movesAppData)
        XCTAssertEqual(model.confirmPicks.map(\.id), [notes.id], "only the app goes")
        model.movesAppData = true
        XCTAssertTrue(model.movesAppData)
        XCTAssertEqual(Set(model.confirmPicks.map(\.id)), data.union([notes.id]), "the confirm lists what the box adds")
        model.movesAppData = false
        XCTAssertEqual(model.confirmPicks.map(\.id), [notes.id])
    }

    /// An app's cache and container share a name; the confirm tells them apart.
    func testTheConfirmTellsAnAppsFilesApart() {
        let (_, data) = pickNotes()
        let titles = model.extra.filter { data.contains($0.id) }.map(Wording.confirmTitle)
        XCTAssertEqual(Set(titles), ["Application Support: com.example.notes", "Containers: com.example.notes"])
        XCTAssertEqual(Wording.confirmTitle(model.uninstallFinding(app("Notes Plus", "com.example.notes"))), "Notes Plus")
    }

    /// Ticked, then "Not now": the next confirm asks again, off. Files picked one by one stay picked.
    func testTheBoxIsOffAgainTheNextTime() {
        let (notes, data) = pickNotes()
        let byHand = data.sorted()[0]
        model.selected.insert(byHand)
        model.showConfirm = true
        XCTAssertFalse(model.movesAppData, "one file of two isn't all of it")
        model.movesAppData = true
        model.showConfirm = false
        XCTAssertEqual(model.selected, [notes.id, byHand])
        model.showConfirm = true
        XCTAssertFalse(model.movesAppData)
    }

    /// The box adds only the picked app's data: not what a scan picked while the confirm was open.
    func testTheBoxAddsNothingElseToTheConfirm() {
        _ = pickNotes()
        model.showConfirm = true
        let late = finding("late", "/u/Library/Caches/late")
        model.pick(late)
        model.movesAppData = true
        XCTAssertFalse(model.confirmPicks.contains { $0.id == late.id })
    }

    func testDataAnotherAppUsesIsNotInTheBox() {
        let tool = app("Tool", "com.example.tool"), agent = app("Agent", "com.example.tool.agent")
        model.uninstaller.installed = [tool, agent]
        let own = trace("Library/Caches/com.example.tool"), others = trace("Library/Caches/com.example.tool.agent", exact: false)
        // The agent's ID extends the tool's, so the tool's own entry is a parent of it and stays out too.
        XCTAssertTrue(model.appFiles(tool, traces: [own, others], refusal: { _ in nil }).data.isEmpty)
        model.uninstaller.installed = [tool]
        XCTAssertEqual(model.appFiles(tool, traces: [own, others], refusal: { _ in nil }).data, [own.url.path, others.url.path])
        XCTAssertEqual(model.appFiles(tool, traces: [own, others], refusal: { $0 == own.url ? "no" : nil }).data, [others.url.path],
                       "what the guard refuses is never in it")
    }

    // MARK: found by the security review of this change

    /// Firefox and its Developer Edition share the folder named "Firefox": uninstalling one left the other without
    /// its profiles.
    func testAFolderAppEditionsShareIsNotInTheBox() {
        let firefox = app("Firefox", "org.mozilla.firefox"), dev = app("Firefox Developer Edition", "org.mozilla.firefoxdeveloperedition")
        let shared = trace("Library/Application Support/Firefox", exact: false)
        model.uninstaller.installed = [firefox, dev]
        XCTAssertTrue(model.appFiles(firefox, traces: [shared], refusal: { _ in nil }, copyElsewhere: { _ in false }).data.isEmpty)
        model.uninstaller.installed = [firefox, app("Nightly", "org.mozilla.firefox-nightly")]
        XCTAssertTrue(model.appFiles(firefox, traces: [shared], refusal: { _ in nil }, copyElsewhere: { _ in false }).data.isEmpty, "told by the bundle ID")
        model.uninstaller.installed = [firefox]
        XCTAssertEqual(model.appFiles(firefox, traces: [shared], refusal: { _ in nil }, copyElsewhere: { _ in false }).data, [shared.url.path])
    }

    func testAShortIDOrACopyElsewhereKeepsTheBoxEmpty() {
        let google = app("Google", "com.google")
        let chrome = trace("Library/Caches/com.google.Chrome", exact: false)
        XCTAssertTrue(model.appFiles(google, traces: [chrome], refusal: { _ in nil }).data.isEmpty)
        let tool = app("Tool", "com.example.tool"), own = trace("Library/Caches/com.example.tool")
        let files = model.appFiles(tool, traces: [own], refusal: { _ in nil }, copyElsewhere: { _ in true })
        XCTAssertTrue(files.data.isEmpty)
        XCTAssertEqual(files.all.first?.note, "Another copy of this app on your Mac uses it too.")
    }

    /// The password dialog has no list, so its text names every file, with what to look out for.
    func testThePasswordDialogNamesEveryFile() {
        let notes = app("Notes Plus", "com.example.notes")
        let files = model.appFiles(notes, traces: [trace("Library/Caches/com.example.notes"), trace("Library/Containers/com.example.notes")],
                                   refusal: { _ in nil }).all
        let text = Wording.fileList(files)
        XCTAssertTrue(files.allSatisfy { text.contains($0.detail) }, text)
        XCTAssertTrue(text.contains("documents you made"), text)
    }

    /// Put back from the Trash after its data was listed: the data is in use again.
    func testAnAppPutBackTakesItsDataOffTheList() {
        let orphans = ["com.example.back", "com.example.older"].map {
            Finding(ruleID: ManualRule.orphans, area: .leftovers, url: model.home.appendingPathComponent("Library/WebKit/\($0)"),
                    title: $0, detail: "", bytes: 7, safety: .review)
        }
        model.findings = orphans
        model.selected = Set(orphans.map(\.id))
        XCTAssertEqual(model.dropLeftovers(ofInstalled: [app("Back", "com.example.back")]), [orphans[0].id])
        XCTAssertEqual(model.items(in: .leftovers), [orphans[1]])
        XCTAssertEqual(model.selected, [orphans[1].id])
    }

    /// An app Unused Apps lists too still gets the box.
    func testTheBoxShowsForAnAppListedTwice() {
        let (notes, data) = pickNotes()
        model.findings = [Finding(ruleID: "unused-apps", area: .apps, url: notes.url, title: "Notes Plus", detail: "", bytes: 1, safety: .review)]
        model.showConfirm = true
        XCTAssertEqual(Set(model.confirmData.map(\.id)), data)
    }

    /// Uninstalled without its data: the Uninstaller forgets the files, so picking one in Leftovers is a Leftovers
    /// pick, with its check that the app isn't back.
    func testDataLeftByAnUninstallBelongsToLeftovers() {
        let (notes, data) = pickNotes()
        // What a clean that moved only the app does.
        model.extra.removeAll { $0.id == notes.id }
        model.selected.remove(notes.id)
        let path = data.sorted()[0]
        LeftoverWatcher.shared.offers = [offer(AppTrace(url: URL(fileURLWithPath: path), exact: true))]
        model.listLeftovers(refusal: { _ in nil })
        model.selected.insert(path)
        XCTAssertEqual(model.selectedFindings.map(\.ruleID), [ManualRule.removedApp])
    }

    /// The note counts only what Leftovers lists, and doesn't come up for nothing.
    func testTheNoteSkipsHiddenFiles() {
        let hidden = trace("Library/WebKit/com.example.gone"), shown = trace("Library/Caches/com.example.gone")
        let both = LeftoverOffer(app: offer(hidden).app, traces: [hidden, shown], sizes: [:], date: Date())
        LeftoverWatcher.shared.offers = [both]
        model.listLeftovers(refusal: { $0 == hidden.url ? "no" : nil })
        XCTAssertEqual(model.listed([both]).map(\.traces), [[shown]])
        XCTAssertTrue(model.listed([offer(hidden)]).isEmpty)
    }

    // MARK: the second chance

    /// Box off, or some of the data stayed: the app is offered by the leftovers note. All gone: it isn't.
    func testOnlyAppsWhoseDataAllWentArentOffered() {
        let data: [String: Set<String>] = ["/Applications/A.app": ["/u/L/a1", "/u/L/a2"]]
        func done(_ moved: Set<String>) -> Set<String> { AppModel.appsWithTheirData(moved: moved, data: data) }
        XCTAssertTrue(done(["/Applications/A.app"]).isEmpty, "the app went alone")
        XCTAssertTrue(done(["/Applications/A.app", "/u/L/a1"]).isEmpty, "some of it stayed")
        XCTAssertTrue(done(["/u/L/a1", "/u/L/a2"]).isEmpty, "the app stayed")
        XCTAssertEqual(done(["/Applications/A.app", "/u/L/a1", "/u/L/a2"]), ["/Applications/A.app"])
        XCTAssertTrue(AppModel.appsWithTheirData(moved: ["/Applications/B.app"], data: ["/Applications/B.app": []]).isEmpty)
    }

    struct FakeTrasher: Trasher {
        let folder: URL
        var refuses = false
        func trash(_ url: URL) async throws -> URL? {
            if refuses { throw FinderTrasher.Refused.finder(-128) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let to = folder.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: to)
            return to
        }
    }

    /// An app only Finder can move goes through Finder, its data the usual way; a cancelled password keeps both.
    func testWithThePasswordOnlyTheAppGoesThroughFinder() async throws {
        let home = dir.appendingPathComponent("home"), apps = dir.appendingPathComponent("Applications")
        let appURL = apps.appendingPathComponent("Store.app"), data = home.appendingPathComponent("Library/Caches/com.example.store")
        for d in [appURL, data] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let f = finding(ManualRule.uninstall, appURL.path), d = finding(ManualRule.uninstall, data.path)
        let pathGuard = PathGuard(home: home, applicationFolders: [apps])
        func run(cancelled: Bool) async -> CleanupSession {
            let t = OneByFinderTrasher(finderPath: PathGuard.resolveParent(appURL).path,
                                       finder: FakeTrasher(folder: dir.appendingPathComponent("finder"), refuses: cancelled),
                                       usual: FakeTrasher(folder: dir.appendingPathComponent("usual")))
            return await Cleaner(pathGuard: pathGuard, trasher: t).clean([f, d], dependsOn: [d.id: f.id])
        }
        let cancelled = await run(cancelled: true)
        XCTAssertTrue(cancelled.records.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: data.path), "the app stayed, so its data did")
        let done = await run(cancelled: false)
        XCTAssertEqual(done.records.map { URL(fileURLWithPath: $0.trashedPath ?? "").deletingLastPathComponent().lastPathComponent },
                       ["finder", "usual"])
    }

    // MARK: deleted apps' data

    func offer(_ t: AppTrace) -> LeftoverOffer {
        LeftoverOffer(app: KnownApp(bundleID: "com.example.gone", name: "Gone", path: "/Applications/Gone.app"), traces: [t],
                      sizes: [t.url.path: 7], date: Date())
    }

    /// The watcher and the scan both find the same folder: listed and counted once.
    func testAFileFoundTwiceIsListedOnce() {
        let t = trace("Library/WebKit/com.example.gone")
        LeftoverWatcher.shared.offers = [offer(t)]
        model.listLeftovers(refusal: { _ in nil })
        model.findings = ["com.example.gone", "com.example.older"].map {
            Finding(ruleID: ManualRule.orphans, area: .leftovers, url: model.home.appendingPathComponent("Library/WebKit/\($0)"),
                    title: $0, detail: "", bytes: 7, safety: .review)
        }
        XCTAssertEqual(model.items(in: .leftovers).map(\.ruleID), [ManualRule.removedApp, ManualRule.orphans])
        XCTAssertEqual(model.foundBytes(in: .leftovers), 14)
    }

    /// Reinstalled while its old data was picked: the pick goes with the offer, or Clean up would take data in use.
    func testAReinstalledAppsDataLosesItsPick() {
        let t = trace("Library/WebKit/com.example.gone")
        LeftoverWatcher.shared.offers = [offer(t)]
        model.listLeftovers(refusal: { _ in nil })
        model.selected.insert(t.url.path)
        LeftoverWatcher.shared.offers = []
        model.listLeftovers(refusal: { _ in nil })
        XCTAssertTrue(model.items(in: .leftovers).isEmpty)
        XCTAssertTrue(model.selected.isEmpty)
    }

    /// Only Dustbunny itself is hidden from the Uninstaller, by its exact bundle ID: another app with "dustbunny" in
    /// its ID is listed (found in phase 35's hand check, 2026-12-18).
    func testOnlyDustbunnyItselfIsHidden() {
        XCTAssertFalse(UninstallerModel.listed("com.oguzsabitay.dustbunny", own: "com.oguzsabitay.dustbunny"))
        XCTAssertFalse(UninstallerModel.listed("com.oguzsabitay.Dustbunny", own: "com.example.test-host"))
        XCTAssertTrue(UninstallerModel.listed("com.example.dustbunny-test", own: "com.oguzsabitay.dustbunny"))
        XCTAssertTrue(UninstallerModel.listed("com.example.cleanup-test", own: "com.oguzsabitay.dustbunny"))
        XCTAssertFalse(UninstallerModel.listed("com.apple.Safari", own: "com.oguzsabitay.dustbunny"))
    }
}
