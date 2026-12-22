import XCTest
@testable import Dustbunny

/// What the person reads when Finder doesn't move a protected item. Finder itself is never asked in tests: it
/// would move a real file to the real Trash.
final class FinderTrasherTests: XCTestCase {
    private func says(_ r: FinderTrasher.Refused) -> String { r.errorDescription ?? "" }

    func testEachRefusalSaysWhatHappened() {
        XCTAssertTrue(says(.finder(-128)).contains("cancelled"), "the password dialog's Cancel")
        XCTAssertTrue(says(.finder(-1743)).contains("“Ask Finder to move things” in Dustbunny's Settings"),
                      "Automation permission turned off: names the switch in Settings")
        XCTAssertTrue(says(.finder(-1712)).contains("in time"))
        XCTAssertTrue(says(.notMoved).contains("didn't move it"), "Finder answered, but the item is still there")
        XCTAssertTrue(says(.finder(-10000)).contains("-10000"), "anything else keeps its number for a bug report")
    }

    // A drive without a Trash: Finder would delete for good, so it is never asked.
    func testNoTrashMeansItStays() {
        XCTAssertTrue(says(.noTrash).contains("no Trash"))
        XCTAssertTrue(says(.noTrash).contains("left it alone"))
    }
}
