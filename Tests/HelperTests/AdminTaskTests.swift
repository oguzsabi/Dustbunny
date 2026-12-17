import XCTest
import Security
@testable import DustbunnyHelperKit

final class AdminTaskTests: XCTestCase {
    func testFixedProgramsAndNoShell() {
        let shells = ["sh", "bash", "zsh", "csh", "tcsh", "ksh", "dash", "osascript", "env", "sudo", "launchctl"]
        for task in AdminTask.allCases {
            XCTAssertFalse(task.runs.isEmpty)
            for run in task.runs {
                XCTAssertTrue(run.program.hasPrefix("/usr/bin/") || run.program.hasPrefix("/usr/sbin/"), run.program)
                XCTAssertFalse(shells.contains((run.program as NSString).lastPathComponent), run.program)
                XCTAssertTrue(FileManager.default.isExecutableFile(atPath: run.program), run.program)
                for arg in run.arguments { XCTAssertFalse(arg.contains(";") || arg.contains("|") || arg.contains("$"), arg) }
            }
        }
        XCTAssertEqual(AdminTask.environment, ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"])
    }

    /// Removing Time Machine snapshots can't be undone, so it keeps macOS's password dialog (Q2).
    func testSnapshotsAreNotTheHelpers() {
        for task in AdminTask.allCases {
            XCTAssertFalse(task.runs.contains { $0.program.hasSuffix("tmutil") }, "\(task)")
        }
    }

    /// The numbers go over XPC: they never change meaning, and anything else is refused.
    func testTaskNumbersAreStable() {
        XCTAssertEqual(AdminTask(rawValue: 1), .flushDNS)
        XCTAssertEqual(AdminTask(rawValue: 2), .reindexSpotlight)
        XCTAssertEqual(AdminTask(rawValue: 3), .purge)
        for unknown: Int32 in [0, 4, -1, 99, .max] { XCTAssertNil(AdminTask(rawValue: unknown)) }
        XCTAssertEqual(AdminTask.flushDNS.runs.map(\.program), ["/usr/bin/dscacheutil", "/usr/bin/killall"])
    }
}

final class SigningRequirementTests: XCTestCase {
    private let team = "ABCDE12345"

    func testRequirementsParseAndNameTheRightCode() throws {
        for (text, id) in [(SigningRequirement.client(teamID: team), HelperNames.appBundleID),
                           (SigningRequirement.helper(teamID: team), HelperNames.label)] {
            let req = try XCTUnwrap(text)
            var parsed: SecRequirement?
            XCTAssertEqual(SecRequirementCreateWithString(req as CFString, [], &parsed), errSecSuccess, req)
            XCTAssertTrue(req.contains("identifier \"\(id)\""))
            XCTAssertTrue(req.contains("1.2.840.113635.100.6.1.13"), "Developer ID only")
            XCTAssertTrue(req.hasSuffix("= \"\(team)\""))
        }
    }

    func testOnlyATeamIDGetsIn() {
        for bad in ["", "abcde12345", "ABCDE1234", "ABCDE123456", "ABCDE1234\"", "ABC\" or true", "ÀBCDE12345"] {
            XCTAssertNil(SigningRequirement.client(teamID: bad), bad)
            XCTAssertNil(SigningRequirement.helper(teamID: bad), bad)
        }
    }

    func testNamesMatchThePlan() {
        XCTAssertEqual(HelperNames.label, "com.oguzsabitay.dustbunny.helper")
        XCTAssertEqual(HelperNames.bundleProgram, "Contents/Helpers/Dustbunny")
        XCTAssertEqual(HelperRefusal(rawValue: 0), HelperRefusal.none)
        XCTAssertEqual(Set(HelperRefusal.allCases.map(\.rawValue)).count, HelperRefusal.allCases.count)
    }
}
