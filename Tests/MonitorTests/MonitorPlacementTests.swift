import XCTest
@testable import Dustbunny

/// Asked by the maintainer: a monitor window opened from a menu bar card showed up partly under the menu bar
/// window, which floats above it. Wherever the menu bar item is, no part of the monitor window may be under it.
/// AppKit coordinates: y grows upwards, and the usable area ends where the menu bar starts.
final class MonitorPlacementTests: XCTestCase {
    let screen = CGRect(x: 0, y: 0, width: 1728, height: 1085)
    let panelSize = CGSize(width: 372, height: 560)
    let memory = CGSize(width: 600, height: 760)

    /// The menu bar window hangs from the menu bar, centred under the item at `x`.
    func panel(under x: CGFloat, on screen: CGRect? = nil) -> CGRect {
        let s = screen ?? self.screen
        return CGRect(x: min(max(x - panelSize.width / 2, s.minX), s.maxX - panelSize.width),
                      y: s.maxY - panelSize.height, width: panelSize.width, height: panelSize.height)
    }

    /// A window last left right under the menu bar window (its top-left corner on the panel's).
    func under(_ panel: CGRect, _ size: CGSize) -> CGRect {
        CGRect(x: panel.minX, y: panel.maxY - size.height, width: size.width, height: size.height)
    }

    func assertClear(_ frame: CGRect?, of panel: CGRect, on screen: CGRect? = nil,
                     file: StaticString = #filePath, line: UInt = #line) {
        guard let frame else { return XCTFail("no place found", file: file, line: line) }
        XCTAssertFalse(frame.intersects(panel), "\(frame) is under the menu bar window \(panel)", file: file, line: line)
        XCTAssertTrue((screen ?? self.screen).contains(frame), "\(frame) is off the screen", file: file, line: line)
    }

    func testAnItemOnTheRightPutsTheWindowToItsLeftTopEdgesLevel() {
        let p = panel(under: 1500)
        let f = MonitorWindowPlacement.frame(under(p, memory), clearOf: p, on: screen)
        assertClear(f, of: p)
        XCTAssertEqual(f?.maxX, p.minX - MonitorWindowPlacement.gap)
        XCTAssertEqual(f?.maxY, p.maxY)
        XCTAssertEqual(f?.size, memory, "the size isn't changed")
    }

    func testAnItemOnTheLeftPutsTheWindowToItsRight() {
        let p = panel(under: 150)
        let f = MonitorWindowPlacement.frame(under(p, memory), clearOf: p, on: screen)
        assertClear(f, of: p)
        XCTAssertEqual(f?.minX, p.maxX + MonitorWindowPlacement.gap)
    }

    func testAWindowAlreadyClearOfTheMenuBarWindowStaysWhereItIs() {
        let p = panel(under: 1500)
        let mine = CGRect(x: 40, y: 100, width: 600, height: 760)
        XCTAssertEqual(MonitorWindowPlacement.frame(mine, clearOf: p, on: screen), mine)
    }

    /// Wherever the item is, and whatever window: clear of the menu bar window and on the screen, or nil.
    func testEveryItemPositionAndWindowEndsUpClear() {
        let sizes = [CGSize(width: 600, height: 760), CGSize(width: 600, height: 780), CGSize(width: 520, height: 600),
                     CGSize(width: 560, height: 680), CGSize(width: 540, height: 520)]
        for size in sizes {
            for x in stride(from: CGFloat(0), through: screen.maxX, by: 16) {
                let p = panel(under: x)
                if let f = MonitorWindowPlacement.frame(under(p, size), clearOf: p, on: screen) {
                    assertClear(f, of: p)
                } else {
                    XCTFail("a \(size) window has room beside a menu bar window under \(x) on a 1728-point screen")
                }
            }
        }
    }

    /// On a small screen with the item in the middle there's no room beside or below: nil, so the caller
    /// closes the menu bar window instead of leaving the monitor window under it.
    func testNoRoomGivesNil() {
        let small = CGRect(x: 0, y: 0, width: 1280, height: 775)
        let p = panel(under: 640, on: small)
        XCTAssertNil(MonitorWindowPlacement.frame(under(p, memory), clearOf: p, on: small))
    }

    func testAWindowTallerThanTheScreenIsMadeShorterToFit() {
        let short = CGRect(x: 0, y: 0, width: 1440, height: 675)
        let p = panel(under: 1300, on: short)
        let f = MonitorWindowPlacement.frame(under(p, CGSize(width: 600, height: 780)), clearOf: p, on: short)
        assertClear(f, of: p, on: short)
        XCTAssertEqual(f?.height, short.height)
    }

    /// A second screen to the left of the main one has negative x; the same rules hold there.
    func testAScreenLeftOfTheMainOne() {
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1055)
        let p = panel(under: -100, on: left)
        assertClear(MonitorWindowPlacement.frame(under(p, memory), clearOf: p, on: left), of: p, on: left)
    }

    func testBelowWhenNeitherSideHasRoom() {
        let narrow = CGRect(x: 0, y: 0, width: 1100, height: 1400)
        let p = panel(under: 550, on: narrow)
        let f = MonitorWindowPlacement.frame(under(p, CGSize(width: 540, height: 520)), clearOf: p, on: narrow)
        assertClear(f, of: p, on: narrow)
        XCTAssertEqual(f?.maxY, p.minY - MonitorWindowPlacement.gap)
    }
}
