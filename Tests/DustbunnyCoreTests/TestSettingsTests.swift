import XCTest
@testable import DustbunnyCore

/// "Left by test runs": the one kind of file that may go from Library/Preferences, and nothing next to it.
final class TestSettingsTests: XCTestCase {
    var h: FakeHome!
    let fm = FileManager.default
    static let id = "1B4E28BA-2FA1-41D2-883F-0016D3CCA427"
    var prefs: URL { h.home.appendingPathComponent("Library/Preferences") }

    override func setUpWithError() throws { h = try FakeHome() }
    override func tearDownWithError() throws { h.remove() }

    private func plant(_ name: String, _ n: Int, days: Double = 30) throws -> [URL] {
        try (0..<n).map { _ in try h.putSettings("\(name)-\(UUID().uuidString).plist", days: days) }
    }
    private func scan() async -> [Finding] { await h.scan([Rules.rule("test-settings")!]).sorted { $0.title < $1.title } }

    static let refused = [
        "com.example.app.plist", "com.example.app-\(id).plist", "com.example.app.\(id).plist", "Tests.Sub-\(id).plist",
        "com.\u{301}example-\(id).plist",                       // a dot with an accent on it
        "\(id).plist", "-\(id).plist", "...\(id).plist", "1-\(id).plist", "Tests.plist", "Tests-\(id)", "Tests-\(id).plist.bak",
        "Tests-\(id)x.plist", "Tests-\(id).json", "Tests-\(id.dropLast()).plist", "Tests-\(id.replacingOccurrences(of: "-", with: "")).plist",
        // IDs that aren't random: version 5, version 1, no variant.
        "Tests-1B4E28BA-2FA1-51D2-883F-0016D3CCA427.plist", "Tests-1B4E28BA-2FA1-11D2-883F-0016D3CCA427.plist",
        "Tests-1B4E28BA-2FA1-41D2-C83F-0016D3CCA427.plist", ".GlobalPreferences.plist", "",
    ]

    func testOnlyANameAndARandomIDAreATestsSettings() {
        for (file, name, sep) in [("MeasureTests-\(Self.id).plist", "MeasureTests", "-"), ("Tests.\(Self.id).plist", "Tests", "."),
                                  ("a_\(Self.id.lowercased()).plist", "a", "_"), ("Tests\(Self.id).PLIST", "Tests", ""),
                                  ("Sound-app-\(Self.id).plist", "Sound-app", "-")] {
            let p = TestSettings.parse(file)
            XCTAssertEqual(p?.name, name, file)
            XCTAssertEqual(p?.separator, sep, file)
        }
        for file in Self.refused { XCTAssertNil(TestSettings.parse(file), file) }
    }

    func testTheGuardLetsOnlyThoseGo() throws {
        let ok = try h.putSettings("MeasureTests-\(Self.id).plist")
        XCTAssertNoThrow(try h.pathGuard.check(ok))
        XCTAssertNoThrow(try h.pathGuard.checkDestination(prefs.appendingPathComponent("Gone-\(Self.id).plist")), "Put back")
        for file in Self.refused where !file.isEmpty {
            let u = try h.putSettings(file)
            XCTAssertThrowsError(try h.pathGuard.check(u), file)
            XCTAssertThrowsError(try h.pathGuard.checkDestination(u), file)
        }
        // Not in a folder below, whatever its name.
        for rel in ["ByHost/Tests-\(Self.id).plist", "Tests-\(Self.id).plist.d/Tests-\(Self.id).plist"] {
            XCTAssertThrowsError(try h.pathGuard.check(h.putSettings(rel)), rel)
        }
        // Not a folder or a link with such a name.
        let dir = prefs.appendingPathComponent("Folder-\(Self.id).plist")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertThrowsError(try h.pathGuard.check(dir))
        XCTAssertThrowsError(try h.pathGuard.check(h.put("Library/Preferences/Folder-\(Self.id).plist/x")))
        try h.link("Library/Preferences/Link-\(Self.id).plist", to: ok)
        XCTAssertThrowsError(try h.pathGuard.check(prefs.appendingPathComponent("Link-\(Self.id).plist")))
        // Through a link elsewhere it's still the same folder, with the same answers.
        try h.link("Library/Caches/p", to: prefs)
        let through = h.home.appendingPathComponent("Library/Caches/p")
        XCTAssertThrowsError(try h.pathGuard.check(through.appendingPathComponent("com.example.app.plist")))
        XCTAssertThrowsError(try h.pathGuard.check(prefs))
        // The other protected folders take no such names.
        XCTAssertThrowsError(try h.pathGuard.check(h.put("Library/Keychains/Tests-\(Self.id).plist")))
    }

    func testOneFindPerNameCheckFirst() async throws {
        let a = try plant("MeasureTests", 4)
        _ = try plant("Other", 3)
        _ = try plant("Few", 2)                                   // not a pattern
        _ = try plant("MeasureTests", 1, days: 0.5)               // a test may be running now
        _ = try plant("Recent", 5, days: 0)
        try h.makeApp("Paint Studio", id: "com.example.painter")
        _ = try plant("PaintStudio", 3)                           // an app here has that name
        _ = try plant("painter", 3)
        try h.link("Library/Preferences/Other-\(Self.id).plist", to: a[0])
        let found = await scan()
        XCTAssertEqual(found.map(\.title), ["MeasureTests", "Other"])
        XCTAssertEqual(found.map(\.count), [4, 3])
        XCTAssertEqual(Set(found[0].files.map(\.path)), Set(a.map(\.path)))
        XCTAssertEqual(found[0].bytes, found[0].files.reduce(0) { $0 + $1.bytes })
        XCTAssertTrue(found.allSatisfy { $0.safety == .review })
        XCTAssertTrue(found[0].detail.hasSuffix("Library/Preferences/MeasureTests-*.plist"), found[0].detail)
    }

    func testEveryFileGoesAndComesBack() async throws {
        let all = try plant("MeasureTests", 5)
        let mine = try h.putSettings("com.example.app.plist")
        let find = await scan()[0]
        // Changed into something else since the scan: it stays, and so does its row.
        try fm.removeItem(at: all[0])
        try fm.createDirectory(at: all[0], withIntermediateDirectories: true)
        let s = await Cleaner(pathGuard: h.pathGuard, trasher: FakeTrasher(trashDir: h.trash)).clean([find])
        XCTAssertEqual(Set(s.records.map(\.originalPath)), Set(all.dropFirst().map { PathGuard.resolveParent($0).path }))
        XCTAssertEqual(s.failures.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: mine.path))
        let left = find.without(Set(s.records.map(\.originalPath)))
        XCTAssertEqual(left?.files.map(\.path), [all[0].path])
        XCTAssertEqual(left?.id, find.id)
        XCTAssertEqual(left?.bytes, left?.files[0].bytes)
        let back = await Cleaner.restore(s, trashFolders: [h.trash], pathGuard: h.pathGuard)
        XCTAssertEqual(back.restored, 4)
        XCTAssertTrue(all.allSatisfy { fm.fileExists(atPath: $0.path) })
    }

    func testWhatIsLeftOfAFind() async throws {
        let all = try plant("MeasureTests", 3).map { PathGuard.resolveParent($0).path }
        let find = await scan()[0]
        XCTAssertNil(find.without(Set(all)))
        XCTAssertNil(find.without([PathGuard.resolveParent(prefs).path]), "its folder moved")
        XCTAssertEqual(find.without(["/elsewhere"]), find)
        let plain = Finding(ruleID: "x", area: .junk, url: URL(fileURLWithPath: all[0]), title: "", detail: "", bytes: 1, safety: .safe)
        XCTAssertEqual(plain.each, [plain])
        XCTAssertNil(plain.without([all[0]]))
        XCTAssertEqual(plain.without([all[1]]), plain)
    }

    // MARK: saving History during a clean

    private final class Clock: @unchecked Sendable { var now: TimeInterval = 100, step: TimeInterval = 0; func tick() -> TimeInterval { now += step; return now } }

    /// Quick saves: one after every move. Slow ones: spread out, so saving never takes most of the time.
    func testHistoryIsSavedAfterEveryMoveUntilThatIsSlow() {
        let store = HistoryStore(directory: h.root.appendingPathComponent("history"))
        let old = CleanupSession(id: UUID(), date: h.now, records: [], failures: [], restored: false)
        func session(_ n: Int) -> CleanupSession {
            CleanupSession(id: UUID(), date: h.now, records: (0..<n).map { TrashRecord(title: "\($0)", originalPath: "/a", trashedPath: nil, bytes: 1) }, failures: [], restored: false)
        }
        let clock = Clock()
        let p = HistoryProgress(store: store, before: [old], clock: { clock.tick() })
        clock.step = 0.001
        for n in 1...3 { p.save(session(n)); XCTAssertEqual(store.load().map(\.records.count), [n, 0]) }
        clock.step = 1                                            // a save now takes a second
        p.save(session(4))
        XCTAssertEqual(store.load().first?.records.count, 4)
        p.save(session(5))
        XCTAssertEqual(store.load().first?.records.count, 4, "too soon")
        clock.now += 20
        p.save(session(6))
        XCTAssertEqual(store.load().first?.records.count, 6)
    }

    /// Tens of thousands of files, as on a Mac that runs tests all day. Opt-in: DUSTBUNNY_BIG_TESTS=1.
    func testTensOfThousandsOfFiles() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DUSTBUNNY_BIG_TESTS"] == "1", "opt-in")
        let n = 42_000
        try h.putSettings("one")
        for _ in 0..<n {
            let p = prefs.path + "/MeasureTests-\(UUID().uuidString).plist"
            XCTAssertTrue(fm.createFile(atPath: p, contents: Data(count: 42)))
            var t = [timeval](repeating: timeval(tv_sec: Int(h.now.timeIntervalSince1970) - 90_000 * 2, tv_usec: 0), count: 2)
            utimes(p, &t)
        }
        func time<T>(_ what: String, _ f: () async throws -> T) async rethrows -> T {
            let t = Date(); let r = try await f(); print("BIG", what, String(format: "%.2f s", -t.timeIntervalSinceNow)); return r
        }
        let find = await time("scan") { await scan()[0] }
        XCTAssertEqual(find.count, n)
        let store = HistoryStore(directory: h.root.appendingPathComponent("history"))
        let saving = HistoryProgress(store: store, before: [])
        let cleaner = Cleaner(pathGuard: h.pathGuard, trasher: FakeTrasher(trashDir: h.trash))
        let s = await time("clean") { await cleaner.clean([find], recorded: { saving.save($0) }) }
        XCTAssertEqual(s.records.count, n)
        _ = await time("what is left") { find.without(Set(s.records.map(\.originalPath))) }
        _ = await time("last save") { store.save([s]) }
        print("BIG history", Bytes.format(Int64((try fm.attributesOfItem(atPath: store.file.path)[.size] as? Int) ?? 0)))
        let loaded = await time("load") { store.load() }
        XCTAssertEqual(loaded.first?.records.count, n)
        _ = await time("still in the Trash") { XCTAssertEqual(Cleaner.puttableBack(s), n) }
        _ = await time("trash folders") { Cleaner.trashFolders(for: s, home: h.home) }
        let back = await time("put back") { await Cleaner.restore(s, trashFolders: [h.trash], pathGuard: h.pathGuard) }
        XCTAssertEqual(back.restored, n)
    }
}
