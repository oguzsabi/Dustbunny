import XCTest
@testable import Dustbunny

/// Figures in the menu bar: any number of them, and the bunny that never leaves an empty item.
final class MenuBarTests: XCTestCase {
    func testListKeepsTheMenuBarOrderAndDropsUnknownNames() {
        XCTAssertEqual(MenuBarMetric.list("battery,cpu,nope,cpu"), [.cpu, .battery])
        XCTAssertEqual(MenuBarMetric.list(""), [])
        XCTAssertEqual(MenuBarMetric.list(MenuBarMetric.defaultValue), [.freeSpace])
    }

    func testTogglingAddsAndRemovesOne() {
        var s = MenuBarMetric.defaultValue
        s = MenuBarMetric.toggled(s, .battery, on: true)
        s = MenuBarMetric.toggled(s, .cpu, on: true)
        XCTAssertEqual(s, "freeSpace,cpu,battery")
        s = MenuBarMetric.toggled(s, .freeSpace, on: false)
        XCTAssertEqual(MenuBarMetric.list(s), [.cpu, .battery])
        XCTAssertEqual(MenuBarMetric.toggled(s, .cpu, on: true), s, "on twice is still once")
        XCTAssertEqual(MenuBarMetric.toggled(MenuBarMetric.toggled(s, .cpu, on: false), .battery, on: false), "")
    }

    // The bunny can be hidden only while a figure shows, so the item never becomes empty and unclickable.
    func testTheBunnyShowsWhenNoFigureDoes() {
        XCTAssertTrue(MenuBarMetric.showsBunny(false, figures: []))
        XCTAssertFalse(MenuBarMetric.showsBunny(false, figures: [.cpu]))
        XCTAssertTrue(MenuBarMetric.showsBunny(true, figures: [.cpu]))
    }

    // Reading as often as the quickest figure needs; not at all with none.
    func testReadingIntervalFollowsTheQuickestFigure() {
        XCTAssertNil(MenuBarMetric.interval(for: []))
        XCTAssertEqual(MenuBarMetric.interval(for: [.freeSpace]), .seconds(60))
        XCTAssertEqual(MenuBarMetric.interval(for: [.freeSpace, .battery]), .seconds(30))
        XCTAssertEqual(MenuBarMetric.interval(for: [.freeSpace, .battery, .memory]), .seconds(3))
    }

    // A choice made before 2.1 carries over once; a list saved since is never replaced.
    func testTheOldSingleChoiceCarriesOver() {
        XCTAssertEqual(MenuBarMetric.migrated(current: nil, old: "cpu"), "cpu")
        XCTAssertEqual(MenuBarMetric.migrated(current: nil, old: "none"), "")
        XCTAssertNil(MenuBarMetric.migrated(current: nil, old: nil), "fresh install: the default")
        XCTAssertNil(MenuBarMetric.migrated(current: "", old: "cpu"), "already chose none in 2.1")
        XCTAssertNil(MenuBarMetric.migrated(current: "memory", old: "cpu"))
    }

    func testBatteryIsOfferedOnlyWithABattery() {
        XCTAssertFalse(MenuBarMetric.choices(hasBattery: false).contains(.battery))
        XCTAssertEqual(MenuBarMetric.choices(hasBattery: true), MenuBarMetric.allCases)
    }
}

/// The Dock icon: off by default, but never leaving the app with no way to reach it.
final class DockIconTests: XCTestCase {
    func testDockIconShowsOnlyWhenNeeded() {
        XCTAssertFalse(AppPresence.wantsDockIcon(setting: false, windowOpen: false, menuBarShown: true), "menu bar only")
        XCTAssertTrue(AppPresence.wantsDockIcon(setting: false, windowOpen: true, menuBarShown: true), "⌘-Tab finds the window")
        XCTAssertTrue(AppPresence.wantsDockIcon(setting: true, windowOpen: false, menuBarShown: true))
        XCTAssertTrue(AppPresence.wantsDockIcon(setting: false, windowOpen: false, menuBarShown: false),
                      "no menu bar item and no window: the Dock icon is the way back")
    }
}
