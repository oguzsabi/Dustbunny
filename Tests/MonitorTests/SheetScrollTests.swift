import XCTest
import SwiftUI
@testable import Dustbunny

/// The update window showed the release notes as an empty thin bar: their scrolling box had no smallest height, so
/// the sheet squeezed it. The list in the clean-up confirm was laid out the same way.
@MainActor
final class SheetScrollTests: XCTestCase {
    /// The height a box takes when its sheet offers it `offered` points.
    private func height(lines: Int, offered: CGFloat) -> CGFloat {
        let text = (1...lines).map { "Line \($0)" }.joined(separator: "\n")
        let box = SheetScroll(maxHeight: 180) { Text(text).frame(maxWidth: .infinity, alignment: .leading) }
        return NSHostingController(rootView: box).sizeThatFits(in: CGSize(width: 400, height: offered)).height
    }

    func testALongTextIsNeverSqueezed() {
        for offered in [0, 20, 100, 1000] as [CGFloat] {
            XCTAssertEqual(height(lines: 100, offered: offered), 180, "offered \(offered)")
        }
    }

    func testAShortTextTakesOnlyItsOwnHeight() {
        let one = height(lines: 1, offered: 0)
        XCTAssertGreaterThan(one, 10)
        XCTAssertLessThan(one, 40)
        XCTAssertEqual(height(lines: 1, offered: 1000), one)
    }

    /// Any scrolling box in a sheet goes through `SheetScroll`, so a new one can't bring the bug back.
    func testSheetsUseIt() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Dustbunny")
        for (file, own) in [("Sheets.swift", 1), ("UpdateViews.swift", 0)] {
            let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            XCTAssertEqual(text.components(separatedBy: " ScrollView {").count - 1, own, file)
        }
    }
}
