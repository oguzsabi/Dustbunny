import XCTest
@testable import DustbunnyCore

/// The updater's decisions that need no network: versions, when to check, and where it may install.
final class UpdateRulesTests: XCTestCase {
    func testVersionsCompareByNumber() throws {
        let v = { (s: String) in try XCTUnwrap(AppVersion(s)) }
        XCTAssertLessThan(try v("2.0.4"), try v("2.0.10"))
        XCTAssertLessThan(try v("2.9"), try v("10.0"))
        XCTAssertEqual(try v("v2.1"), try v("2.1.0"))
        XCTAssertFalse(try v("2.1.0") < v("2.1"))
        XCTAssertEqual(try v("v2.0.5").description, "2.0.5")
    }

    func testOnlyPlainVersionsAreRead() {
        for bad in ["", "v", "2..1", "2.0.", ".2", "2.0.5-beta", "2.0.5 ", "1.2.3.4.5", "1234567", "２.0", "+2", "-1", "2.0.5\n"] {
            XCTAssertNil(AppVersion(bad), "read \(bad.debugDescription)")
        }
    }

    func testAutomaticChecksNeedConsentAndADay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(UpdateConsent.isDue(.unanswered, lastCheck: nil, now: now))
        XCTAssertFalse(UpdateConsent.isDue(.manual, lastCheck: nil, now: now))
        XCTAssertTrue(UpdateConsent.isDue(.automatic, lastCheck: nil, now: now))
        XCTAssertFalse(UpdateConsent.isDue(.automatic, lastCheck: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(UpdateConsent.isDue(.automatic, lastCheck: now.addingTimeInterval(-25 * 3600), now: now))
        XCTAssertTrue(UpdateConsent.isDue(.automatic, lastCheck: now.addingTimeInterval(3600), now: now),
                      "a clock set back doesn't stop checks for good")
    }

    func testConsentReadsBackAndStartsUnanswered() throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "UpdateRulesTests-\(UUID())"))
        XCTAssertEqual(UpdateConsent.read(d), .unanswered)
        d.set("automatic", forKey: UpdateConsent.key)
        XCTAssertEqual(UpdateConsent.read(d), .automatic)
        d.set("something else", forKey: UpdateConsent.key)
        XCTAssertEqual(UpdateConsent.read(d), .unanswered)
    }

    func testPlaces() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("UpdatePlace-\(UUID())")
        let app = dir.appendingPathComponent("Dustbunny.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? fm.removeItem(at: dir)
        }
        XCTAssertEqual(UpdatePlace.check(app), .ok)
        XCTAssertEqual(UpdatePlace.check(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/Dustbunny.app")),
                       .translocated)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        XCTAssertEqual(UpdatePlace.check(app), .notWritable)
        XCTAssertNotEqual(UpdatePlace.check(URL(fileURLWithPath: "/System/Applications/Calculator.app")), .ok)
    }
}
