import XCTest
import ServiceManagement
import DustbunnyHelperKit
@testable import Dustbunny

/// The root helper's states as the Settings card shows them (phase 35, "What the person sees").
final class HelperModelTests: XCTestCase {
    typealias M = HelperModel
    let ok = M.Answer.answered(version: helperProtocolVersion, refusal: .none)

    func testStates() {
        XCTAssertEqual(M.decide(unavailable: nil, status: .notRegistered, answer: nil), .off)
        XCTAssertEqual(M.decide(unavailable: nil, status: .notFound, answer: nil), .off)
        XCTAssertEqual(M.decide(unavailable: nil, status: .requiresApproval, answer: nil), .waitingForApproval,
                       "waiting, and also turned off in System Settings")
        XCTAssertEqual(M.decide(unavailable: nil, status: .enabled, answer: nil), .checking)
        XCTAssertEqual(M.decide(unavailable: nil, status: .enabled, answer: ok), .on)
        XCTAssertEqual(M.decide(unavailable: nil, status: .enabled, answer: .noAnswer), .stoppedByMacOS,
                       "allowed but silent: macOS stopped a changed helper (Q10)")
        XCTAssertEqual(M.decide(unavailable: nil, status: .requiresApproval, answer: nil, stoppedBefore: true),
                       .stoppedByMacOS, "macOS then takes the approval back; still what happened")
        XCTAssertEqual(M.decide(unavailable: nil, status: .notRegistered, answer: nil, stoppedBefore: true), .off,
                       "turned off: off")
        XCTAssertEqual(M.decide(unavailable: nil, status: .enabled, answer: ok, stoppedBefore: true), .on,
                       "answering again: on")
        XCTAssertEqual(M.decide(unavailable: nil, status: .enabled,
                                answer: .answered(version: helperProtocolVersion, refusal: .newerHelperSeen)),
                       .refusing(.newerHelperSeen))
        XCTAssertEqual(M.decide(unavailable: nil, status: .enabled,
                                answer: .answered(version: helperProtocolVersion + 1, refusal: .none)), .otherVersion)
        // A copy that can't use it says why, whatever macOS has registered.
        for status in [SMAppService.Status.enabled, .requiresApproval, .notRegistered] {
            XCTAssertEqual(M.decide(unavailable: "why", status: status, answer: ok), .unavailable("why"))
        }
    }

    func testOnlyTheSignedCopyInApplications() {
        XCTAssertNil(M.unavailableReason(appPath: "/Applications/Dustbunny.app", signedForHelper: true))
        XCTAssertNotNil(M.unavailableReason(appPath: "/Applications/Dustbunny.app", signedForHelper: false),
                        "built on this Mac, ad-hoc or development signed")
        for elsewhere in ["/Users/me/Downloads/Dustbunny.app", "/Volumes/Dustbunny/Dustbunny.app",
                          "/Applications/Dustbunny 2.app", "/Applications/Utilities/Dustbunny.app", "/Applications/dustbunny.app"] {
            XCTAssertNotNil(M.unavailableReason(appPath: elsewhere, signedForHelper: true), elsewhere)
        }
    }

    /// U4: after an update the helper is registered again, so macOS uses the new build's program; nothing is
    /// registered that the person didn't turn on.
    func testRegistersAgainAfterAnUpdate() {
        XCTAssertTrue(M.needsRegisteringAgain(status: .enabled, registeredBuild: "1", currentBuild: "2", isAdmin: true))
        XCTAssertTrue(M.needsRegisteringAgain(status: .requiresApproval, registeredBuild: "1", currentBuild: "2", isAdmin: true))
        XCTAssertTrue(M.needsRegisteringAgain(status: .enabled, registeredBuild: nil, currentBuild: "2", isAdmin: true))
        XCTAssertFalse(M.needsRegisteringAgain(status: .enabled, registeredBuild: "2", currentBuild: "2", isAdmin: true))
        XCTAssertFalse(M.needsRegisteringAgain(status: .notRegistered, registeredBuild: "1", currentBuild: "2", isAdmin: true))
        XCTAssertFalse(M.needsRegisteringAgain(status: .notFound, registeredBuild: nil, currentBuild: "2", isAdmin: true))
        // Q11 A: another account that isn't an administrator never registers the whole Mac's helper again.
        XCTAssertFalse(M.needsRegisteringAgain(status: .enabled, registeredBuild: nil, currentBuild: "2", isAdmin: false))
        XCTAssertFalse(M.needsRegisteringAgain(status: .requiresApproval, registeredBuild: "1", currentBuild: "2", isAdmin: false))
    }

    /// The fresh-copy advice stays, whatever copy is installed, until the helper answers: a copy replaced in place
    /// kept macOS's broken record in the step 3 hand check (2026-12-18).
    func testTheReinstallAdviceStaysUntilTheHelperAnswers() {
        XCTAssertFalse(M.reinstallStillAdvised(flagged: false, answer: nil))
        XCTAssertTrue(M.reinstallStillAdvised(flagged: true, answer: nil), "off, or not allowed yet")
        XCTAssertTrue(M.reinstallStillAdvised(flagged: true, answer: .noAnswer), "still refused")
        XCTAssertFalse(M.reinstallStillAdvised(flagged: true, answer: .answered(version: helperProtocolVersion, refusal: .none)),
                       "answering again: done")
    }

    /// A fresh copy is a new item on disk, even of the same build: that's what tells a stopped helper's record from
    /// another copy's.
    func testAFreshCopyIsAnotherCopy() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("helper-copy-\(UUID().uuidString)")
        let app = dir.appendingPathComponent("Dustbunny.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try XCTUnwrap(M.copyID(of: app.path))
        XCTAssertEqual(M.copyID(of: app.path), first)
        try FileManager.default.moveItem(at: app, to: dir.appendingPathComponent("old.app"))
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        XCTAssertNotEqual(M.copyID(of: app.path), first)
        XCTAssertNil(M.copyID(of: dir.appendingPathComponent("none.app").path))
    }

    /// On only while macOS has it allowed and it isn't stopped (the maintainer, 2026-12-18: "if not on, it should be
    /// off in Dustbunny too").
    func testTheSwitch() {
        for state in [M.State.off, .unavailable("x"), .waitingForApproval, .stoppedByMacOS] {
            XCTAssertFalse(HelperSettingsCard.looksOn(state), "\(state)")
        }
        for state in [M.State.checking, .on, .refusing(.newerHelperSeen), .otherVersion] {
            XCTAssertTrue(HelperSettingsCard.looksOn(state), "\(state)")
        }
    }

    /// This test copy isn't Dustbunny signed with a Developer ID, so asking gets no answer, quickly.
    func testAnUnsignedCopyGetsNoAnswer() async {
        let start = Date()
        let answer = await M.ask(timeout: 2)
        XCTAssertEqual(answer, .noAnswer)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    /// A helper starting cold can miss the first wait; only a second silence counts as stopped (deep-test E5).
    func testOneSilenceIsAskedAgain() async {
        let answers = Answers([.noAnswer, .answered(version: helperProtocolVersion, refusal: .none)])
        let a = await HelperModel.askAllowingAColdStart { answers.next() }
        XCTAssertEqual(a, .answered(version: helperProtocolVersion, refusal: .none))
        XCTAssertEqual(answers.asked, 2)

        let silent = Answers([.noAnswer, .noAnswer, .noAnswer])
        let b = await HelperModel.askAllowingAColdStart { silent.next() }
        XCTAssertEqual(b, .noAnswer)
        XCTAssertEqual(silent.asked, 2, "asked twice, not more")

        let first = Answers([.answered(version: helperProtocolVersion, refusal: .notAdmin)])
        _ = await HelperModel.askAllowingAColdStart { first.next() }
        XCTAssertEqual(first.asked, 1, "an answer isn't asked again")
    }
}

private final class Answers: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [HelperModel.Answer]
    private(set) var asked = 0
    init(_ list: [HelperModel.Answer]) { self.list = list }
    func next() -> HelperModel.Answer { lock.withLock { asked += 1; return list.removeFirst() } }
}

extension HelperModelTests {
    /// A protected row says whether moving it needs the password, and says nothing either way while the helper is
    /// being asked: the button's name never changes under the pointer (hand check, 2026-12-21).
    func testTheProtectedRowSaysWhetherThePasswordIsNeeded() {
        typealias L = ProtectedNote.Line
        XCTAssertEqual(L.of(state: .checking, takesIt: true), .checking)
        XCTAssertEqual(L.of(state: .on, takesIt: true), .noPassword)
        XCTAssertEqual(L.of(state: .on, takesIt: false), .password, "the helper won't take this one")
        for s in [HelperModel.State.off, .waitingForApproval, .unavailable("not signed"), .stoppedByMacOS, .refusing(.notAdmin), .otherVersion] {
            XCTAssertEqual(L.of(state: s, takesIt: true), .password, "\(s)")
        }
    }

    /// Rows reuse an answer from the last minute, and only one that said the helper is on.
    func testRowsReuseARecentAnswer() {
        let now = Date()
        XCTAssertTrue(HelperModel.isFresh(state: .on, answeredAt: now.addingTimeInterval(-30), now: now, maxAge: 60))
        XCTAssertFalse(HelperModel.isFresh(state: .on, answeredAt: now.addingTimeInterval(-61), now: now, maxAge: 60))
        XCTAssertFalse(HelperModel.isFresh(state: .on, answeredAt: nil, now: now, maxAge: 60))
        XCTAssertFalse(HelperModel.isFresh(state: .off, answeredAt: now, now: now, maxAge: 60))
    }

    /// Asking again while the helper was on keeps "on" showing; from any other state it shows checking, and a
    /// settled answer (off, waiting) shows at once.
    func testAskingAgainDoesntFlashChecking() {
        XCTAssertEqual(HelperModel.shownWhileAsking(previous: .on, interim: .checking), .on)
        XCTAssertEqual(HelperModel.shownWhileAsking(previous: .off, interim: .checking), .checking)
        XCTAssertEqual(HelperModel.shownWhileAsking(previous: .stoppedByMacOS, interim: .checking), .checking)
        XCTAssertEqual(HelperModel.shownWhileAsking(previous: .on, interim: .off), .off, "turned off in System Settings")
        XCTAssertEqual(HelperModel.shownWhileAsking(previous: .on, interim: .waitingForApproval), .waitingForApproval)
    }
}
