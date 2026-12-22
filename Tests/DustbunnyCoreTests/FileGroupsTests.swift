import XCTest
@testable import DustbunnyCore

/// Phase 13: Large Files in groups by kind, size and last use.
final class FileGroupsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func file(_ name: String, _ bytes: Int64 = 60_000_000, daysAgo: Double? = nil) -> Finding {
        Finding(ruleID: "large-files", area: .largeFiles, url: URL(fileURLWithPath: "/u/Downloads/\(name)"), title: name, detail: "",
                bytes: bytes, safety: .review, lastUsed: daysAgo.map { now.addingTimeInterval(-$0 * 86_400) })
    }

    private func groups(_ by: FileGrouping, _ items: [Finding]) -> [String] {
        by.groups(items, now: now).map { "\($0.title): \($0.items.map(\.title).joined(separator: " "))" }
    }

    func testByKind() {
        XCTAssertEqual(groups(.kind, [file("model.gguf"), file("b.MOV"), file("a.zip"), file("Setup.dmg"), file("a.mp4"), file("song.flac"),
                                      file("scan.pdf"), file("art.psd"), file("noextension")]),
                       ["Installers and disk images: Setup.dmg", "Archives: a.zip", "Videos: b.MOV a.mp4", "Images: art.psd", "Audio: song.flac",
                        "Documents: scan.pdf", "Other: model.gguf noextension"])
    }

    func testNoExtensionIsTwoKinds() {
        for (i, a) in FileKind.allCases.enumerated() {
            for b in FileKind.allCases.dropFirst(i + 1) { XCTAssertEqual(a.extensions.intersection(b.extensions), [], "\(a) \(b)") }
        }
    }

    func testBySize() {
        XCTAssertEqual(groups(.size, [file("installer", 20_000_000), file("edge", Rules.largeFileBytes), file("almost", 999_999_999), file("huge", 1_000_000_000)]),
                       ["Over 1 GB: huge", "50 MB to 1 GB: edge almost", "Under 50 MB: installer"])
    }

    func testByLastUse() {
        XCTAssertEqual(groups(.lastUsed, [file("today", daysAgo: 0), file("week", daysAgo: 8), file("month", daysAgo: 31), file("year", daysAgo: 366),
                                          file("future", daysAgo: -3), file("unknown"), file("sixDays", daysAgo: 6)]),
                       ["Over a year ago: year", "Over a month ago: month", "Over a week ago: week", "In the last week: today future sixDays",
                        "Not known: unknown"])
    }

    /// Whatever the grouping, every file is listed exactly once.
    func testNothingIsLostOrListedTwice() {
        let all = [file("a.zip", 20_000_000, daysAgo: 400), file("b.mov", 2_000_000_000), file("c", daysAgo: 10), file("d.pdf", daysAgo: 1)]
        for by in FileGrouping.allCases {
            XCTAssertEqual(by.groups(all, now: now).flatMap(\.items).map(\.title).sorted(), all.map(\.title), "\(by)")
            XCTAssertTrue(by.groups([], now: now).isEmpty)
        }
    }

    /// Large Files looks through the whole home folder, but not in what belongs to other tools, apps or macOS.
    func testLargeFilesLooksInTheRestOfHome() async throws {
        let h = try FakeHome()
        defer { h.remove() }
        let listed = ["disk.raw", "Documents/paper/figures/plot.tiff", "Personal/clips/a.mp4", "Documents/vendor/scan.pdf", "Personal/site/data/video.mp4", "Personal/tool/model.bin", "Movies/b.mov"]
        let left = ["Documents/paper/node_modules/x/tool", "Library/Application Support/X/big.db", "Applications/Game.app/Contents/big", "Personal/.cache/big",
                    "Personal/site/node_modules/pkg/big", "Personal/tool/build/big.o", "Personal/Old.app/Contents/big",
                    "Personal/Pics.photoslibrary/database/big"]
        for path in listed + left where path != "Documents/paper/figures/plot.tiff" { try sixtyMB(h, path) }
        try h.put("Personal/site/package.json", bytes: 10)
        try h.put("Personal/tool/.git/HEAD", bytes: 10)
        try h.put(".git/HEAD", bytes: 10)   // settings files kept in Git: home isn't a project
        try sixtyMB(h, "Documents/paper/figures/plot.tiff")
        try h.put("Documents/paper/.git/HEAD", bytes: 10)
        try h.put("Movies/.git/HEAD", bytes: 10)
        // A linked folder is the same files again.
        try h.link("shortcut", to: h.home.appendingPathComponent("Personal/clips"))

        let found = await Scanner(env: h.env()).scan([Rules.rule("large-files")!])
        XCTAssertEqual(found.map { $0.url.path.components(separatedBy: "/home/").last ?? "" }.sorted(), listed.sorted())
        XCTAssertTrue(found.allSatisfy { $0.safety == .review })
        for f in found { XCTAssertNoThrow(try h.pathGuard.check(f.url), f.url.path) }
        let notes = Dictionary(found.map { ($0.title, $0.note) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(notes["video.mp4"], "Part of the project “site”, which may need it.")
        XCTAssertEqual(notes["model.bin"], "Part of the project “tool”, which may need it.")
        XCTAssertEqual(notes["plot.tiff"], "Part of the project “paper”, which may need it.")
        XCTAssertEqual(notes["b.mov"], "Part of the project “Movies”, which may need it.")
        XCTAssertEqual(notes["a.mp4"], .some(nil), "in no project")
        XCTAssertEqual(notes["disk.raw"], .some(nil))
    }

    /// 60 MB really on disk, written once and cloned.
    private func sixtyMB(_ h: FakeHome, _ path: String) throws {
        let fm = FileManager.default, master = h.root.appendingPathComponent("sixty.bin")
        if !fm.fileExists(atPath: master.path) { try Data(count: 60_000_000).write(to: master) }
        let to = h.home.appendingPathComponent(path)
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: master, to: to)
    }

    /// Spotlight's "last opened" counts, not the access date, which a backup or our own search for duplicates moves.
    func testLastUseIsWhenItWasOpened() async throws {
        let h = try FakeHome()
        defer { h.remove() }
        let file = try h.put("Downloads/Setup.dmg", big: true)
        let opened = now.addingTimeInterval(-500 * 86_400)
        func changed(_ days: Double) throws {
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-days * 86_400)], ofItemAtPath: file.path)
        }
        try changed(600)
        var env = h.env()
        env.appLastUsed = { _ in opened }
        let found = await Scanner(env: env).scan([Rules.rule("large-files")!])
        XCTAssertEqual(found.map(\.lastUsed), [opened])
        // A program writes to it without opening it the way Spotlight sees.
        try changed(2)
        let later = await Scanner(env: env).scan([Rules.rule("large-files")!])
        XCTAssertEqual(FileGrouping.lastUsed.groups(later, now: now).map(\.title), ["In the last week"])
    }
}
