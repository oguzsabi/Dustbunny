import XCTest
@testable import DustbunnyCore
@testable import Dustbunny

/// The offer after an app is deleted: what gets picked, where the note under the menu bar icon goes, what
/// it says, and that the apps seen are remembered across launches.
final class LeftoverOfferTests: XCTestCase {
    let home = URL(fileURLWithPath: "/Users/someone")

    func offer(_ traces: [AppTrace], sizes: [String: Int64] = [:]) -> LeftoverOffer {
        LeftoverOffer(app: KnownApp(bundleID: "com.spotify.client", name: "Spotify", path: "/Applications/Spotify.app"),
                      traces: traces, sizes: sizes, date: Date())
    }

    func trace(_ rel: String, exact: Bool = true) -> AppTrace {
        AppTrace(url: home.appendingPathComponent(rel), exact: exact)
    }

    /// The README's rule: only data that rebuilds itself is picked for the person. A deleted app's files
    /// don't rebuild, so every one is "Check first" and none is picked; the notes say why some need a look.
    func testEveryFileIsCheckFirst() {
        let support = trace("Library/Application Support/com.spotify.client")
        let container = trace("Library/Containers/com.spotify.client")
        let byName = trace("Library/Application Support/Spotify", exact: false)
        let found = AppModel.leftoverFindings([offer([support, container, byName], sizes: [support.url.path: 42])],
                                              home: home, refusal: { _ in nil })
        XCTAssertEqual(found.count, 3)
        XCTAssertTrue(found.allSatisfy { $0.safety == .review })
        XCTAssertEqual(found.first { $0.url == container.url }?.note, "Can hold documents you made in this app.")
        XCTAssertEqual(found.first { $0.url == byName.url }?.note,
                       "Not named exactly after Spotify's bundle ID, so it may belong to another app.")
        XCTAssertNil(found.first { $0.url == support.url }?.note)
        XCTAssertEqual(found.first { $0.url == support.url }?.bytes, 42)
        XCTAssertTrue(found.allSatisfy { $0.area == .leftovers && $0.ownerHints == ["com.spotify.client", "Spotify"] },
                      "listed under Leftovers, and locked while an app of that ID is open")
    }

    /// Found in review: opening Leftovers with an offer pending started a new trail (the back button went) and
    /// picked the files. Listing only lists; Review alone opens the screen; nothing is picked either way.
    @MainActor func testListingNeitherPicksNorMoves() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LeftoverOfferTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppModel(store: HistoryStore(directory: dir))
        model.open(.tools)
        model.go(.area(.leftovers))
        let before = model.trail
        let t = AppTrace(url: model.home.appendingPathComponent("Library/Caches/com.example.leftover-\(UUID())"), exact: true)
        LeftoverWatcher.shared.offers = [offer([t])]
        defer { LeftoverWatcher.shared.offers = [] }
        model.listLeftovers(refusal: { _ in nil })
        XCTAssertEqual(model.extra.filter { $0.ruleID == ManualRule.removedApp }.map(\.url), [t.url])
        XCTAssertTrue(model.selected.isEmpty, "not picked")
        XCTAssertEqual(model.trail, before, "the back button stays")
        model.reviewLeftovers(refusal: { _ in nil })
        XCTAssertEqual(model.screen, .area(.leftovers))
        XCTAssertTrue(model.selected.isEmpty, "Review doesn't pick either")
    }

    @MainActor func testOffersAreKeptAcrossARestart() throws {
        let d = try temporaryDefaults()
        let p = LeftoverWatcher.Pending(app: KnownApp(bundleID: "com.spotify.client", name: "Spotify", path: "/Applications/Spotify.app"),
                                        date: Date(timeIntervalSince1970: 1_000))
        LeftoverWatcher.savePending([p], d)
        XCTAssertEqual(LeftoverWatcher.loadPending(d), [p])
        LeftoverWatcher.savePending([], d)
        XCTAssertTrue(LeftoverWatcher.loadPending(d).isEmpty)
    }

    func testWhatTheGuardRefusesIsntListed() {
        let ok = trace("Library/Caches/com.spotify.client")
        let refused = trace("Library/Application Support/com.spotify.client")
        let found = AppModel.leftoverFindings([offer([ok, refused])], home: home,
                                              refusal: { $0 == refused.url ? "no" : nil })
        XCTAssertEqual(found.map(\.url), [ok.url])
    }

    /// The note hangs from the icon, centred on it, and stays on the screen near its edges.
    func testTheNoteHangsFromTheIconAndStaysOnScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let size = CGSize(width: 330, height: 130)
        let mid = LeftoverAlert.origin(for: size, under: CGRect(x: 700, y: 944, width: 30, height: 24), in: screen)
        XCTAssertEqual(mid, CGPoint(x: 550, y: 944 - 6 - 130))
        let right = LeftoverAlert.origin(for: size, under: CGRect(x: 1490, y: 944, width: 22, height: 24), in: screen)
        XCTAssertEqual(right.x, 1512 - 330 - 6)
        let left = LeftoverAlert.origin(for: size, under: CGRect(x: -10, y: 944, width: 22, height: 24), in: screen)
        XCTAssertEqual(left.x, 6)
    }

    func testTheNoteNamesTheAppOrCountsThem() {
        let one = offer([trace("Library/Caches/com.spotify.client"), trace("Library/Logs/com.spotify.client")],
                        sizes: ["a": 1_500_000_000])
        let t = LeftoverAlert.text([one])
        XCTAssertEqual(t.title, "Spotify left files behind")
        XCTAssertTrue(t.body.hasPrefix("2 items, \(Bytes.format(1_500_000_000)), still"), t.body)
        XCTAssertEqual(LeftoverAlert.text([one, one]).title, "2 deleted apps left files behind")
    }

    @MainActor func testTheAppsSeenAreRememberedAcrossLaunches() throws {
        let d = try temporaryDefaults()
        XCTAssertNil(LeftoverWatcher.loadKnown(d), "nothing known before the first look")
        let apps = [KnownApp(bundleID: "com.spotify.client", name: "Spotify", path: "/Applications/Spotify.app")]
        LeftoverWatcher.saveKnown(apps, d)
        XCTAssertEqual(LeftoverWatcher.loadKnown(d), apps)
        // Its name stays after it's gone.
        LeftoverWatcher.saveKnown([], d)
        XCTAssertEqual(LeftoverWatcher.loadKnown(d), [])
        XCTAssertEqual(LeftoverWatcher.loadNames(d), ["com.spotify.client": "Spotify"])
        XCTAssertEqual(LeftoverWatcher.goneAppName("com.Example.Gone", names: ["com.example.gone": "Gone"]), "Gone")
        XCTAssertNil(LeftoverWatcher.goneAppName("com.example.nobody-knows", names: [:]))
        // A list saved before names were kept (2.5.0 and earlier) still gives its names.
        let older = try temporaryDefaults()
        older.set(try JSONEncoder().encode(apps), forKey: LeftoverWatcher.knownKey)
        LeftoverWatcher.saveKnown([], older)
        XCTAssertEqual(LeftoverWatcher.loadNames(older), ["com.spotify.client": "Spotify"])
    }

    // MARK: found by the security review of phase 34

    /// Deleted, then reinstalled: the offer goes, as the files are in use again. Restored offers go through
    /// the same check.
    func testAReinstalledAppsOfferIsDropped() {
        let spotify = offer([trace("Library/Caches/com.spotify.client")])
        let back = [InstalledApp(url: URL(fileURLWithPath: "/Applications/Spotify.app"), name: "Spotify",
                                 bundleID: "com.spotify.client", version: nil)]
        XCTAssertTrue(LeftoverWatcher.stillGone([spotify], now: back, copyElsewhere: { _ in false }).isEmpty)
        XCTAssertTrue(LeftoverWatcher.stillGone([spotify], now: [], copyElsewhere: { $0 == "com.spotify.client" }).isEmpty,
                      "found elsewhere")
        XCTAssertEqual(LeftoverWatcher.stillGone([spotify], now: [], copyElsewhere: { _ in false }), [spotify])
    }

    /// A container named only like the app gets both notes: it may hold documents, and another app's.
    func testAContainerNamedOnlyLikeTheAppGetsBothNotes() {
        let widget = trace("Library/Containers/com.spotify.client.widget", exact: false)
        let note = AppModel.leftoverFindings([offer([widget])], home: home, refusal: { _ in nil }).first?.note ?? ""
        XCTAssertTrue(note.contains("Can hold documents"), note)
        XCTAssertTrue(note.contains("may belong to another app"), note)
    }
}
