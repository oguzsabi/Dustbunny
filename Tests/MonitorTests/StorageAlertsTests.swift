import XCTest
@testable import Dustbunny
@testable import DustbunnyCore

/// Phases 17, 19 and 20: tasks that apply, storage alerts, hidden items by category.
final class StorageAlertsTests: XCTestCase {
    func testToldOnceUntilItHasClearlyCleared() {
        let gb: Int64 = 1_000_000_000
        var told = false
        func trash(_ bytes: Int64) -> Bool { let d = StorageAlerts.decide(trash: bytes, told: told); told = d.told; return d.tell }
        XCTAssertFalse(trash(2 * gb), "exactly the limit")
        XCTAssertTrue(trash(2 * gb + 1))
        XCTAssertFalse(trash(9 * gb), "told already")
        XCTAssertFalse(trash(19 * gb / 10))
        XCTAssertFalse(trash(3 * gb), "it only hovered around the limit")
        XCTAssertFalse(trash(0))
        XCTAssertTrue(trash(3 * gb), "emptied, and full again")

        told = false
        func free(_ bytes: Int64, of total: Int64 = 1000 * gb) -> Bool { let d = StorageAlerts.decide(free: bytes, total: total, told: told); told = d.told; return d.tell }
        XCTAssertFalse(free(50 * gb))
        XCTAssertTrue(free(49 * gb))
        XCTAssertFalse(free(55 * gb)); XCTAssertFalse(free(49 * gb))
        XCTAssertFalse(free(61 * gb)); XCTAssertTrue(free(49 * gb))
        XCTAssertEqual(StorageAlerts.spaceLimit(total: 494_384_795_648), 49 * gb)
        XCTAssertEqual(StorageAlerts.spaceLimit(total: .max), 50 * gb)
        told = false
        XCTAssertFalse(free(30 * gb, of: 250 * gb), "a tenth of a small disk")
        XCTAssertTrue(free(24 * gb, of: 250 * gb))
    }

    @MainActor func testAReplacedNoteIsToldAgain() throws {
        let d = try temporaryDefaults()
        d.set(true, forKey: StorageAlerts.Kind.space.toldKey)
        d.set(true, forKey: StorageAlerts.Kind.trash.toldKey)
        StorageAlerts.replaced(.space, d)
        XCTAssertFalse(d.bool(forKey: StorageAlerts.Kind.space.toldKey))
        XCTAssertTrue(d.bool(forKey: StorageAlerts.Kind.trash.toldKey))
        XCTAssertTrue(StorageAlerts.decide(free: 0, total: 500_000_000_000, told: false).tell, "a full disk most of all")
    }

    func testFreeSpaceWithoutAFigureForImportantUse() {
        XCTAssertEqual(DiskSize.free(important: 9, plain: 5), 9)
        XCTAssertEqual(DiskSize.free(important: 0, plain: 5), 5)
        XCTAssertEqual(DiskSize.free(important: nil, plain: 5), 5)
        XCTAssertEqual(DiskSize.free(important: 0, plain: 0), 0)
    }

    func testEachKindHasItsOwnKeysAndWords() {
        XCTAssertEqual(Set(StorageAlerts.Kind.allCases.flatMap { [$0.settingKey, $0.toldKey, $0.notificationID] }).count, 6)
        XCTAssertTrue(StorageAlerts.text(.trash, bytes: 3_000_000_000).title.contains("in the Trash"))
        XCTAssertTrue(StorageAlerts.text(.space, bytes: 3_000_000_000).title.contains("free"))
    }

    @MainActor func testMaintenanceShowsWhatApplies() {
        let sim = Simulators.Device(udid: "A", name: "iPhone", reason: "x")
        typealias V = MaintenanceView
        XCTAssertEqual(V.shown(hasDevTools: true, snapshots: nil, sims: nil, keep: []), V.Task_.allCases, "not known yet")
        XCTAssertEqual(V.shown(hasDevTools: true, snapshots: ["a"], sims: [sim], keep: []), V.Task_.allCases)
        let none = V.shown(hasDevTools: true, snapshots: [], sims: [], keep: [])
        XCTAssertEqual(none, V.Task_.allCases.filter { !$0.permanent })
        XCTAssertEqual(V.hiddenLine(shown: none, hasDevTools: true), "Nothing to remove on this Mac: local snapshots, unavailable simulators.")
        XCTAssertEqual(V.shown(hasDevTools: true, snapshots: [], sims: [], keep: [.snapshots]).contains(.snapshots), true, "its result still shows")
        XCTAssertTrue(V.shown(hasDevTools: true, snapshots: [], sims: [], keep: V.kept(results: [], running: .simulators)).contains(.simulators), "still running")
        XCTAssertEqual(V.kept(results: [.memory], running: nil), [.memory])
        let noTools = V.shown(hasDevTools: false, snapshots: ["a"], sims: nil, keep: [])
        XCTAssertFalse(noTools.contains(.simulators))
        XCTAssertNil(V.hiddenLine(shown: noTools, hasDevTools: false))
    }

    func testHiddenItemsByCategory() {
        func f(_ p: String, _ a: Area) -> Finding { Finding(ruleID: "x", area: a, url: URL(fileURLWithPath: p), title: "", detail: "", bytes: 1, safety: .safe) }
        let groups = AppModel.hiddenGroups(["/b", "/a", "/old", "/lost", "/bad"], areas: ["/a": "junk", "/b": "junk", "/bad": "nonsense"],
                                           found: [f("/old", .leftovers), f("/a", .projects), f("/shown", .apps)])
        XCTAssertEqual(groups.map(\.area), [.junk, .leftovers, nil])
        XCTAssertEqual(groups.map(\.paths), [["/a", "/b"], ["/old"], ["/bad", "/lost"]])
        XCTAssertEqual(groups.last?.title, "Other")
        XCTAssertTrue(AppModel.hiddenGroups([], areas: ["/a": "junk"], found: []).isEmpty)
    }
}
