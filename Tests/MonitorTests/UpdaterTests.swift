import XCTest
import DustbunnyCore
@testable import Dustbunny

/// GitHub's answer is checked before anything downloads; nothing goes out without consent; a download is
/// installed only when signed like the running app.
@MainActor
final class UpdaterTests: XCTestCase {
    private let current = AppVersion("2.0.4")!

    private func answer(tag: String = "v2.0.5", asset: String? = nil, url: String? = nil, size: Int = 5_000_000,
                        page: String = "https://github.com/oguzsabi/Dustbunny/releases/tag/v2.0.5",
                        draft: Bool = false, prerelease: Bool = false, body: String = "Fixes") -> Data {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let name = asset ?? "Dustbunny-\(version).dmg"
        let link = url ?? "https://github.com/oguzsabi/Dustbunny/releases/download/\(tag)/\(name)"
        let json: [String: Any] = [
            "tag_name": tag, "html_url": page, "body": body, "draft": draft, "prerelease": prerelease,
            "assets": [["name": "notes.txt", "size": 10, "browser_download_url": "https://github.com/oguzsabi/Dustbunny/releases/download/\(tag)/notes.txt"],
                       ["name": name, "size": size, "browser_download_url": link]],
        ]
        return try! JSONSerialization.data(withJSONObject: json)
    }

    func testANewerReleaseIsOffered() throws {
        let offer = try XCTUnwrap(UpdateOffer.from(json: answer(), current: current))
        XCTAssertEqual(offer.version, AppVersion("2.0.5"))
        XCTAssertEqual(offer.download.lastPathComponent, "Dustbunny-2.0.5.dmg")
        XCTAssertEqual(offer.size, 5_000_000)
        XCTAssertEqual(offer.notes, "Fixes")
    }

    func testTheSameOrAnOlderVersionIsntOffered() throws {
        XCTAssertNil(try UpdateOffer.from(json: answer(tag: "v2.0.4"), current: current))
        XCTAssertNil(try UpdateOffer.from(json: answer(tag: "v2.0.3"), current: current))
    }

    func testOddAnswersAreRefused() {
        let bad: [(String, Data)] = [
            ("draft", answer(draft: true)),
            ("prerelease", answer(prerelease: true)),
            ("bad tag", answer(tag: "v2.0.5-beta")),
            ("not json", Data("<html>".utf8)),
            ("other asset name", answer(asset: "Dustbunny-2.0.5-arm.dmg")),
            ("other host", answer(url: "https://example.com/oguzsabi/Dustbunny/releases/download/v2.0.5/Dustbunny-2.0.5.dmg")),
            ("plain http", answer(url: "http://github.com/oguzsabi/Dustbunny/releases/download/v2.0.5/Dustbunny-2.0.5.dmg")),
            ("other repo", answer(url: "https://github.com/someone/Dustbunny/releases/download/v2.0.5/Dustbunny-2.0.5.dmg")),
            ("other tag", answer(url: "https://github.com/oguzsabi/Dustbunny/releases/download/v9.9.9/Dustbunny-2.0.5.dmg")),
            ("climbs out", answer(url: "https://github.com/oguzsabi/Dustbunny/releases/download/v2.0.5/../../../x/Dustbunny-2.0.5.dmg")),
            ("user in address", answer(url: "https://github.com@example.com/oguzsabi/Dustbunny/releases/download/v2.0.5/Dustbunny-2.0.5.dmg")),
            ("other port", answer(url: "https://github.com:8443/oguzsabi/Dustbunny/releases/download/v2.0.5/Dustbunny-2.0.5.dmg")),
            ("empty", answer(size: 0)),
            ("huge", answer(size: UpdateOffer.maxDownloadSize + 1)),
            ("odd page", answer(page: "https://example.com/release")),
            ("too long", Data(count: UpdateOffer.maxAnswerSize + 1)),
        ]
        for (why, data) in bad {
            XCTAssertThrowsError(try UpdateOffer.from(json: data, current: current), why)
        }
    }

    func testNotesArePlainAndShort() throws {
        let offer = try XCTUnwrap(UpdateOffer.from(json: answer(body: "\u{1B}[31mRed\u{7}\nok" + String(repeating: "x", count: 5000)), current: current))
        XCTAssertFalse(offer.notes.unicodeScalars.contains { $0 == "\u{1B}" || $0 == "\u{7}" })
        XCTAssertTrue(offer.notes.hasPrefix("[31mRed\nok"))
        XCTAssertEqual(offer.notes.count, 4001)
    }

    func testDownloadsMayOnlyMoveToGitHubOverHTTPS() {
        XCTAssertTrue(UpdateOffer.allowsRedirect(to: URL(string: "https://release-assets.githubusercontent.com/a?b=c")))
        XCTAssertTrue(UpdateOffer.allowsRedirect(to: URL(string: "https://github.com/x")))
        XCTAssertFalse(UpdateOffer.allowsRedirect(to: URL(string: "http://release-assets.githubusercontent.com/a")))
        XCTAssertFalse(UpdateOffer.allowsRedirect(to: URL(string: "https://githubusercontent.com.example.com/a")))
        XCTAssertFalse(UpdateOffer.allowsRedirect(to: URL(string: "https://evilgithubusercontent.com/a")))
        XCTAssertFalse(UpdateOffer.allowsRedirect(to: URL(string: "https://a@github.com/x")))
        XCTAssertFalse(UpdateOffer.allowsRedirect(to: nil))
    }

    // MARK: Consent

    private final class CountingTransport: UpdateTransport, @unchecked Sendable {
        var requests = 0
        var reply: Data
        var failure: Error?
        init(reply: Data) { self.reply = reply }
        func latestRelease() async throws -> Data {
            requests += 1
            if let failure { throw failure }
            return reply
        }
        func download(_ url: URL, size: Int, to destination: URL) async throws { requests += 1 }
    }

    private func model(_ consent: UpdateConsent?) throws -> (UpdateModel, CountingTransport) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "UpdaterTests-\(UUID())"))
        if let consent { defaults.set(consent.rawValue, forKey: UpdateConsent.key) }
        let t = CountingTransport(reply: answer())
        return (UpdateModel(transport: t, defaults: defaults, current: current), t)
    }

    func testNothingGoesOutUntilThePersonSaysYes() async throws {
        for consent in [nil, UpdateConsent.unanswered, .manual] {
            let (m, t) = try model(consent)
            await m.checkIfDue()
            XCTAssertEqual(t.requests, 0, "sent with \(String(describing: consent))")
            XCTAssertEqual(m.state, .idle)
        }
    }

    func testWithConsentItChecksOnceADay() async throws {
        let (m, t) = try model(.automatic)
        await m.checkIfDue()
        XCTAssertEqual(t.requests, 1)
        XCTAssertEqual(m.state, .available(try XCTUnwrap(m.offer)))
        await m.checkIfDue()
        XCTAssertEqual(t.requests, 1, "checked again the same day")
        await m.checkIfDue(now: Date().addingTimeInterval(UpdateConsent.interval + 1))
        XCTAssertEqual(t.requests, 2)
    }

    /// Opening Settings looks again when the last look is over an hour old, only with consent, and not while an
    /// offer is already shown (2.4.0 wasn't offered for hours after it came out, 2026-12-21).
    func testOpeningSettingsLooksAgainAfterAnHour() async throws {
        for consent in [nil, UpdateConsent.unanswered, .manual] {
            let (m, t) = try model(consent)
            await m.checkOnOpen()
            XCTAssertEqual(t.requests, 0, "sent with \(String(describing: consent))")
        }
        let (m, t) = try model(.automatic)
        t.reply = answer(tag: "v2.0.4")
        await m.checkOnOpen()
        XCTAssertEqual(t.requests, 1, "never checked: looks")
        XCTAssertEqual(m.state, .upToDate)
        await m.checkOnOpen(now: Date().addingTimeInterval(UpdateModel.freshFor - 60))
        XCTAssertEqual(t.requests, 1, "within the hour: no request")
        t.reply = answer()
        await m.checkOnOpen(now: Date().addingTimeInterval(UpdateModel.freshFor + 1))
        XCTAssertEqual(t.requests, 2, "over an hour: looks again")
        XCTAssertNotNil(m.offer)
        await m.checkOnOpen(now: Date().addingTimeInterval(3 * UpdateModel.freshFor))
        XCTAssertEqual(t.requests, 2, "an offer is already there")
    }

    /// GitHub's limit for people who aren't signed in: 60 requests an hour per address. Its refusal said
    /// "Couldn't reach GitHub. Check your connection" (2026-12-21).
    func testGitHubsLimitIsReadFromItsAnswer() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func limit(_ status: Int, _ headers: [String: String]) -> Date? {
            UpdateLimited.from(status: status, header: { headers[$0] }, now: now)?.until
        }
        let reset = ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1800000300"]
        XCTAssertEqual(limit(403, reset), now.addingTimeInterval(300))
        XCTAssertNil(limit(200, reset), "an answer isn't a limit")
        XCTAssertNil(limit(403, [:]), "a refusal without a limit keeps its own message")
        XCTAssertNil(limit(403, ["X-RateLimit-Remaining": "12", "X-RateLimit-Reset": "1800000300"]))
        XCTAssertEqual(limit(429, ["Retry-After": "120"]), now.addingTimeInterval(120))
        XCTAssertEqual(limit(429, [:]), now.addingTimeInterval(3600))
        XCTAssertEqual(limit(403, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1700000000"]), now, "a reset in the past")
        XCTAssertEqual(limit(403, ["Retry-After": "99999999"]), now.addingTimeInterval(86400), "never more than a day")
    }

    func testALimitSaysUntilWhenAndIsntAskedAgainBeforeThen() async throws {
        let (m, t) = try model(.automatic)
        let until = Date().addingTimeInterval(600)
        t.failure = UpdateLimited(until: until)
        await m.check()
        XCTAssertEqual(t.requests, 1)
        XCTAssertEqual(m.state, .failed(UpdateModel.limitMessage(until)))
        XCTAssertTrue(UpdateModel.limitMessage(until).contains("wait"))
        await m.checkIfDue()
        await m.checkOnOpen(now: Date().addingTimeInterval(UpdateModel.freshFor / 2))
        await m.check()
        XCTAssertEqual(t.requests, 1, "asked again before GitHub's time")
        XCTAssertEqual(m.state, .failed(UpdateModel.limitMessage(until)), "Check now still says until when")
        t.failure = nil
        await m.checkOnOpen(now: until.addingTimeInterval(UpdateModel.freshFor))
        XCTAssertEqual(t.requests, 2, "looks again once the time has passed")
        XCTAssertNotNil(m.offer)
    }

    /// 2.4.1 counted only answered looks, so every visit to Settings after a failure asked GitHub again.
    func testAFailedLookWaitsAnHourBeforeOpeningSettingsAsksAgain() async throws {
        let (m, t) = try model(.automatic)
        t.failure = URLError(.notConnectedToInternet)
        await m.checkOnOpen()
        XCTAssertEqual(t.requests, 1)
        XCTAssertEqual(m.state, .idle, "an automatic look fails quietly")
        await m.checkOnOpen()
        await m.checkOnOpen(now: Date().addingTimeInterval(UpdateModel.freshFor - 60))
        XCTAssertEqual(t.requests, 1, "asked again within the hour")
        await m.check()
        XCTAssertEqual(t.requests, 2, "Check now always asks")
        XCTAssertEqual(m.state, .failed("Couldn't reach GitHub. Check your connection and try again."))
        await m.checkOnOpen(now: Date().addingTimeInterval(UpdateModel.freshFor + 1))
        XCTAssertEqual(t.requests, 3, "over an hour later: looks again")
    }

    func testCheckNowWorksWithoutConsentAndSaysWhenUpToDate() async throws {
        let (m, t) = try model(.manual)
        t.reply = answer(tag: "v2.0.4")
        await m.check()
        XCTAssertEqual(t.requests, 1)
        XCTAssertEqual(m.state, .upToDate)
    }

    func testAnUpdateWaitsWhileFilesMove() async throws {
        let (m, t) = try model(.automatic)
        await m.check()
        m.isBusy = { true }
        await m.install()
        XCTAssertEqual(t.requests, 1, "nothing downloaded while cleaning")
        guard case .failed = m.state else { return XCTFail("installed while cleaning") }
    }

    /// A clean started while the update downloads stops it before the app is replaced.
    func testACleanStartedDuringTheDownloadStopsTheSwap() async throws {
        let (m, _) = try model(.automatic)
        await m.check()
        var busy = false
        var replaced = false
        var relaunched = false
        m.isBusy = { busy }
        m.installer = { _, _, mayReplace in
            busy = true
            guard mayReplace() else { throw UpdateInstaller.Failure.busy }
            replaced = true
        }
        m.relaunch = { relaunched = true }
        await m.install()
        XCTAssertFalse(replaced)
        XCTAssertFalse(relaunched)
        XCTAssertEqual(m.state, .failed(UpdateModel.busyMessage))

        busy = false
        m.installer = { _, _, mayReplace in replaced = mayReplace() }
        await m.install()
        XCTAssertTrue(replaced)
        XCTAssertTrue(relaunched)
    }

    // MARK: Signature

    /// The check applies the requirement it's given: an Apple app passes Apple's and fails a developer's.
    func testADownloadMustMeetTheRequirement() throws {
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        let info = try XCTUnwrap(Bundle(url: calculator)?.infoDictionary)
        let id = try XCTUnwrap(info["CFBundleIdentifier"] as? String)
        let version = try XCTUnwrap((info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init))
        func requirement(_ text: String) throws -> SecRequirement {
            var r: SecRequirement?
            XCTAssertEqual(SecRequirementCreateWithString(text as CFString, [], &r), errSecSuccess)
            return try XCTUnwrap(r)
        }
        XCTAssertNoThrow(try UpdateInstaller.verify(calculator, requirement: requirement("anchor apple"), bundleID: id, version: version))
        let developer = try requirement("anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\"")
        XCTAssertThrowsError(try UpdateInstaller.verify(calculator, requirement: developer, bundleID: id, version: version)) {
            XCTAssertEqual($0 as? UpdateInstaller.Failure, .signature)
        }
        let apple = try requirement("anchor apple")
        XCTAssertThrowsError(try UpdateInstaller.verify(calculator, requirement: apple, bundleID: "com.oguzsabitay.dustbunny", version: version)) {
            XCTAssertEqual($0 as? UpdateInstaller.Failure, .wrongApp)
        }
        XCTAssertThrowsError(try UpdateInstaller.verify(calculator, requirement: apple, bundleID: id, version: AppVersion("999.0")!)) {
            XCTAssertEqual($0 as? UpdateInstaller.Failure, .wrongApp)
        }
        let unsigned = FileManager.default.temporaryDirectory.appendingPathComponent("Unsigned-\(UUID()).app")
        try FileManager.default.createDirectory(at: unsigned.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: unsigned) }
        XCTAssertThrowsError(try UpdateInstaller.verify(unsigned, requirement: apple, bundleID: id, version: version))
    }

    func testTheNewCopyWaitsForTheOldOneToQuit() throws {
        let old = Process()
        old.executableURL = URL(fileURLWithPath: "/bin/sleep")
        old.arguments = ["1"]
        try old.run()
        let start = Date()
        UpdateInstaller.waitForExit(String(old.processIdentifier))
        let waited = Date().timeIntervalSince(start)
        XCTAssertGreaterThan(waited, 0.8)
        XCTAssertLessThan(waited, 5)
    }

    func testTheWaitFlagOnlyWaitsAndIgnoresNonsense() {
        let start = Date()
        for arg in ["", "abc", "0", "1", "-5", String(getpid()), "99999999"] { UpdateInstaller.waitForExit(arg) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }
}
