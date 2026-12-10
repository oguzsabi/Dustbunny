import XCTest
import DustbunnyCore
@testable import Dustbunny

/// The main window's trail of screens, the sidebar's recently used list and the Tools screen.
final class NavigationTests: XCTestCase {
    func testOpeningFromTheSidebarStartsANewTrail() {
        var trail = NavTrail()
        trail.go(.area(.junk))
        trail.open(.history)
        XCTAssertEqual(trail.screens, [.history])
        XCTAssertFalse(trail.canGoBack)
    }

    func testGoingFromAScreenLeadsBack() {
        var trail = NavTrail()
        trail.go(.area(.junk))
        XCTAssertEqual(trail.screens, [.home, .area(.junk)])
        XCTAssertTrue(trail.canGoBack)
        trail.back()
        XCTAssertEqual(trail.screens, [.home])
        trail.back()
        XCTAssertEqual(trail.screens, [.home], "the first screen always stays")
    }

    func testGoingToAScreenOnTheTrailGoesBackToItInsteadOfLooping() {
        var trail = NavTrail()
        trail.open(.tools)
        trail.go(.area(.junk))
        trail.go(.home)
        XCTAssertEqual(trail.screens, [.tools, .area(.junk), .home])
        trail.go(.area(.junk))
        XCTAssertEqual(trail.screens, [.tools, .area(.junk)])
        trail.go(.area(.junk))
        XCTAssertEqual(trail.screens, [.tools, .area(.junk)], "going to the screen on show changes nothing")
    }

    func testBreadcrumbGoesBackToAnyEarlierStep() {
        var trail = NavTrail()
        trail.open(.tools)
        trail.go(.area(.junk))
        trail.go(.home)
        trail.back(to: 0)
        XCTAssertEqual(trail.screens, [.tools])
        trail.back(to: 5)
        XCTAssertEqual(trail.screens, [.tools], "a step past the end changes nothing")
    }

    func testRecentsKeepTheLastThreeToolsThatArentPinned() {
        var recents = RecentTools(used: [])
        for s: Screen in [.area(.junk), .home, .tools, .spaceMap, .duplicates, .maintenance, .trash] {
            recents.note(s)
        }
        XCTAssertEqual(recents.shown, [.trash, .maintenance, .duplicates])
        XCTAssertEqual(recents.used, [.trash, .maintenance, .duplicates])
    }

    /// Asked by the maintainer: clicking a row under Recently used moved it to the top, so the rows jumped
    /// under the pointer.
    func testAToolUsedAgainKeepsItsRow() {
        var recents = RecentTools(used: [.trash, .maintenance, .duplicates])
        recents.note(.duplicates)
        recents.note(.maintenance)
        XCTAssertEqual(recents.shown, [.trash, .maintenance, .duplicates], "no row moves")
        XCTAssertEqual(recents.used, [.maintenance, .duplicates, .trash], "the order of use is still kept")
        recents.note(.home)
        XCTAssertEqual(recents.shown, [.trash, .maintenance, .duplicates], "a pinned screen changes nothing")
    }

    /// With rows that stay put, the bottom row isn't the oldest: the one used longest ago makes room.
    func testANewToolReplacesTheOneUsedLongestAgo() {
        var recents = RecentTools(used: [.trash, .maintenance, .duplicates])
        recents.note(.duplicates)
        recents.note(.trash)
        recents.note(.privacy)
        XCTAssertEqual(recents.shown, [.privacy, .trash, .duplicates], "Maintenance, used longest ago, goes")
        XCTAssertEqual(recents.used, [.privacy, .trash, .duplicates])
    }

    /// Found in the app: from Tools, System Junk and Scan now, clicking Smart Scan did nothing, because the
    /// screen on show was highlighted and the list reports no click on the picked row.
    func testTheSidebarHighlightsWhereTheTrailStarted() {
        var trail = NavTrail()
        trail.open(.tools)
        trail.go(.area(.junk))
        trail.go(.home)
        XCTAssertEqual(SidebarLayout.highlighted(trail, recents: [.area(.junk)]), .tools)
        trail.open(.area(.junk))
        XCTAssertEqual(SidebarLayout.highlighted(trail, recents: [.area(.junk)]), .area(.junk))
        XCTAssertNil(SidebarLayout.highlighted(trail, recents: []), "a screen with no row highlights nothing")
    }

    func testRecentsLoadBackAndDropUnknownOrPinnedNames() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "NavigationTests-\(UUID())"))
        SidebarLayout.save([.area(.aiClutter), .privacy], defaults)
        XCTAssertEqual(SidebarLayout.loadRecents(defaults), [.area(.aiClutter), .privacy])
        defaults.set(["area.gone", "home", "tips", "tips", "trash", "maintenance", "duplicates"], forKey: SidebarLayout.recentsKey)
        XCTAssertEqual(SidebarLayout.loadRecents(defaults), [.tips, .trash, .maintenance])
    }

    func testEveryScreenHasAStableNameThatLoadsBack() {
        XCTAssertEqual(Set(Screen.all.map(\.id)).count, Screen.all.count)
        for s in Screen.all { XCTAssertEqual(Screen(id: s.id), s) }
        XCTAssertEqual(Screen(id: "area.junk"), .area(.junk))
    }

    /// Every screen the old sidebar listed can still be reached: pinned in the sidebar or a card on Tools.
    func testEveryToolIsPinnedOrOnTheToolsScreen() {
        let oldSidebar: [Screen] = [
            .home, .area(.junk), .area(.developer), .area(.aiClutter), .area(.projects), .area(.mail), .trash,
            .uninstaller, .area(.apps), .area(.leftovers), .loginItems,
            .area(.largeFiles), .area(.downloads), .duplicates, .similarImages, .spaceMap,
            .maintenance, .privacy, .permissions, .screenClean, .tips, .history,
        ]
        let reachable = Set(SidebarLayout.pinned + ToolGroup.all.flatMap(\.screens))
        for s in oldSidebar { XCTAssertTrue(reachable.contains(s), "\(s.title) can't be reached") }
        for s in ToolGroup.all.flatMap(\.screens) { XCTAssertFalse(s.explanation.isEmpty, "\(s.title) has no explanation") }
    }
}
