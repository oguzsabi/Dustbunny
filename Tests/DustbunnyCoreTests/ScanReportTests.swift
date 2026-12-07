import XCTest
@testable import DustbunnyCore

/// Phase 27: the JSON that `dustbunny scan --json` prints. Scripts and agents depend on its shape.
final class ScanReportTests: XCTestCase {
    let home = URL(fileURLWithPath: "/Users/me")
    let date = Date(timeIntervalSince1970: 1_800_000_000)

    func finding(_ name: String, bytes: Int64, safety: Safety = .safe, area: Area = .junk,
                 lastUsed: Date? = nil, note: String? = nil) -> Finding {
        Finding(ruleID: "rule-\(name)", area: area, url: home.appendingPathComponent("Library/Caches/\(name)"),
                title: name, detail: "~/Library/Caches/\(name)", bytes: bytes, safety: safety, lastUsed: lastUsed,
                note: note)
    }

    func report(_ found: [Finding], hidden: Set<String> = [], preselected: Set<String> = [],
                lockedBy: @escaping (Finding) -> String? = { _ in nil }) -> ScanReport {
        ScanReport(found: found, hidden: hidden, preselected: preselected, lockedBy: lockedBy,
                   areas: [.junk, .aiClutter], projectRoots: [home.appendingPathComponent("www")], home: home,
                   fullDiskAccess: false, version: "2.1.0", scannedAt: date)
    }

    func object(_ r: ScanReport) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: r.json()) as? [String: Any])
    }

    // R4: the documented keys, every one present (missing values as null), with the documented types.
    func testReportHasTheDocumentedFields() throws {
        let top = try object(report([finding("a", bytes: 10)]))
        XCTAssertEqual(Set(top.keys), ["schemaVersion", "app", "version", "scannedAt", "home", "fullDiskAccess", "areas",
                                       "projectRoots", "hiddenCount", "totals", "findings"])
        XCTAssertEqual(top["schemaVersion"] as? Int, 1)
        XCTAssertEqual(top["app"] as? String, "dustbunny")
        XCTAssertEqual(top["home"] as? String, "/Users/me")
        XCTAssertEqual(top["fullDiskAccess"] as? Bool, false)
        XCTAssertEqual(top["areas"] as? [String], ["junk", "ai-clutter"])
        XCTAssertEqual(top["projectRoots"] as? [String], ["/Users/me/www"])
        let totals = try XCTUnwrap(top["totals"] as? [String: Any])
        XCTAssertEqual(Set(totals.keys), ["count", "bytes", "preselectedBytes"])
        let item = try XCTUnwrap((top["findings"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(item.keys), ["path", "rule", "area", "title", "detail", "bytes", "safety", "preselected",
                                        "lockedBy", "lastUsed", "note"])
        XCTAssertEqual(item["path"] as? String, "/Users/me/Library/Caches/a")
        XCTAssertEqual(item["rule"] as? String, "rule-a")
        XCTAssertEqual(item["bytes"] as? Int, 10)
        XCTAssertTrue(item["lockedBy"] is NSNull)
        XCTAssertTrue(item["lastUsed"] is NSNull)
        XCTAssertTrue(item["note"] is NSNull)
    }

    func testSafetyAndDatesAreWrittenAsStrings() throws {
        let used = Date(timeIntervalSince1970: 1_700_000_000)
        let top = try object(report([finding("a", bytes: 2, safety: .review, area: .aiClutter, lastUsed: used, note: "n"),
                                     finding("b", bytes: 1)]))
        XCTAssertEqual(top["scannedAt"] as? String, "2027-01-15T08:00:00Z")
        let items = try XCTUnwrap(top["findings"] as? [[String: Any]])
        XCTAssertEqual(items.map { $0["safety"] as? String }, ["check-first", "safe"])
        XCTAssertEqual(items[0]["area"] as? String, "ai-clutter")
        XCTAssertEqual(items[0]["lastUsed"] as? String, "2023-11-14T22:13:20Z")
        XCTAssertEqual(items[0]["note"] as? String, "n")
    }

    func testFindingsAreSortedAndTotalled() throws {
        let a = finding("a", bytes: 5), b = finding("b", bytes: 50), c = finding("c", bytes: 5)
        let r = report([a, b, c], preselected: [b.id, c.id], lockedBy: { $0.id == a.id ? "Slack" : nil })
        XCTAssertEqual(r.findings.map(\.title), ["b", "a", "c"], "largest first, then by path")
        XCTAssertEqual(r.totals, ScanReport.Totals(count: 3, bytes: 60, preselectedBytes: 55))
        XCTAssertEqual(r.findings.map(\.preselected), [true, false, true])
        XCTAssertEqual(r.findings[1].lockedBy, "Slack")
    }

    func testHiddenItemsAreLeftOutAndCounted() {
        let a = finding("a", bytes: 5), b = finding("b", bytes: 7)
        let r = report([a, b], hidden: [b.id], preselected: [a.id, b.id])
        XCTAssertEqual(r.findings.map(\.title), ["a"])
        XCTAssertEqual(r.hiddenCount, 1)
        XCTAssertEqual(r.totals.bytes, 5)
        XCTAssertEqual(r.totals.preselectedBytes, 5)
    }

    // What a script writes back in can be read again unchanged.
    func testReportReadsBackUnchanged() throws {
        let r = report([finding("a", bytes: 3, lastUsed: Date(timeIntervalSince1970: 1_700_000_000))])
        XCTAssertEqual(try ScanReport.decoder().decode(ScanReport.self, from: r.json()), r)
    }

    func testAreaNamesRoundTrip() {
        XCTAssertEqual(Area.aiClutter.commandLineName, "ai-clutter")
        XCTAssertEqual(Area.largeFiles.commandLineName, "large-files")
        for a in Area.allCases { XCTAssertEqual(Area(commandLineName: a.commandLineName), a) }
        XCTAssertNil(Area(commandLineName: "aiClutter"))
    }

    func testTextSummaryNamesAreasAndLargestFinds() {
        let r = report([finding("big", bytes: 3_000_000_000), finding("small", bytes: 1000, area: .aiClutter)],
                       hidden: [], lockedBy: { $0.title == "big" ? "Xcode" : nil })
        let text = r.text()
        XCTAssertTrue(text.contains("2 items"), text)
        XCTAssertTrue(text.contains("System Junk"), text)
        XCTAssertTrue(text.contains("AI Clutter"), text)
        XCTAssertTrue(text.contains("~/Library/Caches/big (quit Xcode first)"), text)
        XCTAssertTrue(text.contains("No Full Disk Access"), text)
    }
}
