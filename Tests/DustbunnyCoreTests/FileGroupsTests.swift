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

    /// Spotlight's "last opened" counts, not the access date, which a backup or our own search for duplicates moves.
    func testLastUseIsWhenItWasOpened() async throws {
        let h = try FakeHome()
        defer { h.remove() }
        try h.put("Downloads/Setup.dmg", big: true)
        let opened = now.addingTimeInterval(-500 * 86_400)
        var env = h.env()
        env.appLastUsed = { _ in opened }
        let found = await Scanner(env: env).scan([Rules.rule("large-files")!])
        XCTAssertEqual(found.map(\.lastUsed), [opened])
    }
}
