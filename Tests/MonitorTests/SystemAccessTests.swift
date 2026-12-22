import XCTest
import AppKit
import SwiftUI
import ServiceManagement
@testable import Dustbunny

/// Settings → Permissions: the switches show what macOS has now, and pressing one does only what macOS lets an app do.
/// Everything here runs on made-up answers: no test reads or changes this Mac's own switches, or asks macOS anything.
@MainActor
final class SystemAccessTests: XCTestCase {
    typealias A = SystemAccess

    /// A made-up macOS.
    private final class Fake: @unchecked Sendable {
        var reading = A.Reading()
        var asked: [String] = []
        var guides: [SettingsGuide] = []
        var loginError: Error?
        /// What the login item becomes when it's turned on.
        var loginAfterOn = A.Login.on
        /// macOS's "a permission changed", as often as it was asked for.
        var signals: [@MainActor () -> Void] = []
        var whileAsking: (@MainActor () async -> Void)?
        var whileReading: (@MainActor () async -> Void)?

        var system: A.System {
            A.System(
                read: { [self] in
                    let answer = reading
                    if let pause = whileReading { whileReading = nil; await pause() }
                    return answer
                },
                fullDiskAccess: { [self] in reading.fullDiskAccess },
                setLogin: { [self] on in
                    asked.append("login \(on)")
                    if let loginError { if on { reading.login = loginAfterOn }; throw loginError }
                    reading.login = on ? loginAfterOn : .off
                },
                askNotifications: { [self] in
                    asked.append("notifications")
                    if let pause = whileAsking { whileAsking = nil; await pause() }
                },
                askFinder: { [self] in asked.append("finder") },
                guide: { [self] in guides.append($0) },
                onPermissionChange: { [self] in signals.append($0) })
        }
    }

    private struct Refused: Error {}

    // MARK: What the switches show

    func testASwitchIsOnOnlyWhenItWorks() {
        XCTAssertTrue(A.isOn(.fullDiskAccess, .init(fullDiskAccess: true)))
        XCTAssertFalse(A.isOn(.fullDiskAccess, .init()))
        XCTAssertTrue(A.isOn(.login, .init(login: .on)))
        XCTAssertFalse(A.isOn(.login, .init(login: .waitingForApproval)), "turned off in System Settings: off here too")
        for (consent, on) in [(A.Consent.allowed, true), (.refused, false), (.notAsked, false), (.unknown, false)] {
            XCTAssertEqual(A.isOn(.notifications, .init(notifications: consent)), on, "\(consent)")
            XCTAssertEqual(A.isOn(.finder, .init(finder: consent)), on, "\(consent)")
        }
    }

    func testMacOSsAnswers() {
        XCTAssertEqual(A.login(.enabled), .on)
        XCTAssertEqual(A.login(.requiresApproval), .waitingForApproval)
        XCTAssertEqual(A.login(.notRegistered), .off)
        XCTAssertEqual(A.login(.notFound), .off)
        XCTAssertEqual(A.consent(.notDetermined), .notAsked)
        XCTAssertEqual(A.consent(.denied), .refused)
        XCTAssertEqual(A.consent(.authorized), .allowed)
        XCTAssertEqual(A.consent(automation: 0), .allowed)
        XCTAssertEqual(A.consent(automation: -1743), .refused)
        XCTAssertEqual(A.consent(automation: -1744), .notAsked)
        XCTAssertEqual(A.consent(automation: -600), .unknown)
    }

    func testAChangeMadeInSystemSettingsIsFollowed() async {
        let mac = Fake()
        let access = SystemAccess(system: mac.system)
        XCTAssertFalse(access.isOn(.fullDiskAccess))
        mac.reading = .init(fullDiskAccess: true, login: .on, helper: .enabled, notifications: .allowed, finder: .allowed)
        await access.refresh()
        for s in A.Switch.allCases { XCTAssertTrue(access.isOn(s), "\(s)") }
        mac.reading = .init(login: .waitingForApproval, notifications: .refused, finder: .refused)
        await access.refresh()
        for s in A.Switch.allCases { XCTAssertFalse(access.isOn(s), "\(s)") }
    }

    /// With Finder not running macOS can't say; that isn't "off".
    func testNoAnswerAboutFinderKeepsTheLastOne() async {
        let mac = Fake()
        mac.reading.finder = .allowed
        let access = SystemAccess(system: mac.system)
        await access.refresh()
        mac.reading.finder = .unknown
        await access.refresh()
        XCTAssertTrue(access.isOn(.finder))
    }

    /// A reading that began before a press must not put the switch back afterwards.
    func testAnOlderReadingDoesntUndoAPress() async {
        let mac = Fake()
        let access = SystemAccess(system: mac.system)
        mac.whileReading = { await access.press(.login, on: true) }
        await access.refresh()
        XCTAssertEqual(mac.asked, ["login true"])
        XCTAssertTrue(access.isOn(.login))
    }

    /// Coming back to Dustbunny reads Full Disk Access at once; a reading still on its way must not undo that.
    func testAnOlderReadingDoesntUndoComingBack() async {
        let mac = Fake()
        let access = SystemAccess(system: mac.system)
        mac.whileReading = {
            mac.reading.fullDiskAccess = true
            access.refreshFullDiskAccess()
        }
        await access.refresh()
        XCTAssertTrue(access.isOn(.fullDiskAccess))
    }

    /// The guide compares with what macOS says when it opens, not with the last reading, which may be old: it closed
    /// at once, saying "Done". The panel itself opens System Settings, so the order is checked in its code.
    func testTheGuideReadsAgainBeforeItCanBeDone() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Dustbunny/SettingsGuide.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        let follow = try XCTUnwrap(text.range(of: "private static func follow("))
        let read = try XCTUnwrap(text.range(of: "await SystemAccess.shared.refresh()", range: follow.upperBound..<text.endIndex))
        let done = try XCTUnwrap(text.range(of: "guide.isDone(", range: follow.upperBound..<text.endIndex))
        XCTAssertLessThan(read.lowerBound, done.lowerBound)
    }

    // MARK: Pressing

    func testWhatAPressDoes() {
        let none = A.Reading()
        XCTAssertEqual(A.action(.fullDiskAccess, on: true, none), .guide(.fullDiskAccess(on: true)))
        XCTAssertEqual(A.action(.fullDiskAccess, on: false, none), .guide(.fullDiskAccess(on: false)))
        XCTAssertEqual(A.action(.login, on: true, none), .setLogin(true))
        XCTAssertEqual(A.action(.login, on: false, none), .setLogin(false))
        XCTAssertEqual(A.action(.notifications, on: true, none), .askMacOS)
        XCTAssertEqual(A.action(.notifications, on: true, .init(notifications: .refused)), .guide(.notifications(on: true)),
                       "macOS asks only once")
        XCTAssertEqual(A.action(.notifications, on: false, .init(notifications: .allowed)), .guide(.notifications(on: false)))
        XCTAssertEqual(A.action(.finder, on: true, none), .askMacOS)
        XCTAssertEqual(A.action(.finder, on: true, .init(finder: .refused)), .guide(.finder(on: true)))
        XCTAssertEqual(A.action(.finder, on: false, .init(finder: .allowed)), .guide(.finder(on: false)))
    }

    func testFullDiskAccessIsNeverShownBeforeMacOSSaysSo() async {
        let mac = Fake()
        let access = SystemAccess(system: mac.system)
        await access.press(.fullDiskAccess, on: true)
        XCTAssertEqual(mac.guides, [.fullDiskAccess(on: true)])
        XCTAssertFalse(access.isOn(.fullDiskAccess))
        await access.refresh()
        XCTAssertFalse(access.fullDiskAccessPending)
        mac.reading.fullDiskAccess = true
        await access.refresh()
        XCTAssertTrue(access.isOn(.fullDiskAccess))
        XCTAssertFalse(access.fullDiskAccessPending)
    }

    /// Hand check, 2026-12-22: "Quit and reopen" came up with the press, before System Settings had even opened, so it
    /// was pressed with nothing changed.
    func testReopeningIsOfferedOnlyOnceSomethingChanged() async throws {
        let mac = Fake()
        mac.reading.fullDiskAccess = true
        let access = SystemAccess(system: mac.system, patience: .milliseconds(20))
        await access.permissionChanged()
        XCTAssertFalse(access.fullDiskAccessPending, "nothing was asked for")
        await access.press(.fullDiskAccess, on: false)
        await access.press(.fullDiskAccess, on: false)
        XCTAssertEqual(mac.signals.count, 1, "listens once")
        try await Task.sleep(for: .milliseconds(60))
        await access.refresh()
        XCTAssertFalse(access.fullDiskAccessPending, "pressed, but nothing changed yet")

        try XCTUnwrap(mac.signals.first)()
        for _ in 0..<200 where !access.fullDiskAccessPending { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(access.fullDiskAccessPending, "changed, but this copy still has it")
        XCTAssertTrue(access.isOn(.fullDiskAccess), "the switch shows what this copy really has")
    }

    /// When this copy sees the change in time, there's nothing to reopen.
    func testAChangeSeenInTimeNeedsNoReopening() async {
        let mac = Fake()
        mac.reading.fullDiskAccess = true
        let access = SystemAccess(system: mac.system, patience: .milliseconds(20))
        await access.press(.fullDiskAccess, on: false)
        // The first look after the signal still has the old answer.
        mac.whileReading = { mac.reading.fullDiskAccess = false }
        await access.permissionChanged()
        XCTAssertFalse(access.isOn(.fullDiskAccess))
        XCTAssertFalse(access.fullDiskAccessPending)
        // Turned on again in System Settings: that press is long done.
        mac.reading.fullDiskAccess = true
        await access.refresh()
        await access.permissionChanged()
        XCTAssertFalse(access.fullDiskAccessPending, "later changes are about something else")
    }

    func testOpenAtLogin() async {
        let mac = Fake()
        let access = SystemAccess(system: mac.system)
        await access.press(.login, on: true)
        XCTAssertTrue(access.isOn(.login))
        XCTAssertEqual(mac.guides, [])
        await access.press(.login, on: false)
        XCTAssertFalse(access.isOn(.login))
        XCTAssertEqual(mac.asked, ["login true", "login false"])
        XCTAssertEqual(mac.guides, [])
        XCTAssertNil(access.loginProblem)
    }

    func testOpenAtLoginThatWaitsForThePersonOpensTheGuide() async {
        let mac = Fake()
        mac.loginAfterOn = .waitingForApproval
        mac.loginError = Refused()
        let access = SystemAccess(system: mac.system)
        await access.press(.login, on: true)
        XCTAssertFalse(access.isOn(.login))
        XCTAssertEqual(mac.guides, [.login])
        XCTAssertNil(access.loginProblem, "waiting isn't a failure")
    }

    func testARefusedLoginItemSaysWhy() async {
        let mac = Fake()
        mac.loginAfterOn = .off
        mac.loginError = Refused()
        let access = SystemAccess(system: mac.system)
        await access.press(.login, on: true)
        XCTAssertFalse(access.isOn(.login))
        XCTAssertEqual(mac.guides, [])
        XCTAssertNotNil(access.loginProblem)
    }

    /// A control drawn a moment ago may ask for what is already so: nothing opens and nothing is asked.
    func testAskingForWhatIsAlreadySoDoesNothing() async {
        let mac = Fake()
        mac.reading = .init(fullDiskAccess: true, login: .on, notifications: .allowed, finder: .allowed)
        let access = SystemAccess(system: mac.system)
        await access.refresh()
        for s in A.Switch.allCases { await access.press(s, on: true) }
        XCTAssertEqual(mac.asked, [])
        XCTAssertEqual(mac.guides, [])
    }

    /// The control itself: pressed, but nothing changed, it goes back to what's so.
    func testAPressThatChangesNothingLeavesTheSwitchAsItWas() async throws {
        let pressed = expectation(description: "pressed")
        let host = NSHostingView(rootView: SystemSwitch(title: "T", note: "N", isOn: false) { on in
            XCTAssertTrue(on)
            pressed.fulfill()
        }.toggleStyle(SettingsToggleStyle()).frame(width: 400, height: 80))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 80), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // A real click on the drawn switch, at the right end of the first line. The window has to be on screen for
        // clicks to arrive: here it's see-through and far away.
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -3000, y: -3000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: 382, y: 49), modifierFlags: [], timestamp: 0,
                                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        await fulfillment(of: [pressed], timeout: 5)
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(try Self.purple(in: host), 0, "still drawn as off")
    }

    /// How many pixels have the vivid purple of a switch that's on.
    private static func purple(in host: NSView) throws -> Int {
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        var count = 0
        for x in 0..<rep.pixelsWide { for y in 0..<rep.pixelsHigh {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.9 else { continue }
            if c.saturationComponent > 0.4, c.brightnessComponent > 0.9 { count += 1 }
        } }
        return count
    }

    // MARK: When it looks

    func testItLooksOnlyWhileItCanMatter() {
        func f(_ settings: Bool, _ guide: Bool, _ window: Bool, _ system: Bool) -> Bool {
            A.shouldFollow(settingsShown: settings, guideShown: guide, windowShown: window, systemSettingsRunning: system)
        }
        XCTAssertTrue(f(true, false, true, false), "Settings open")
        XCTAssertTrue(f(false, true, false, true), "the guide")
        XCTAssertTrue(f(false, false, true, true), "any Dustbunny window next to System Settings")
        XCTAssertFalse(f(false, false, true, false), "nothing can change")
        XCTAssertFalse(f(false, false, false, true), "only the menu bar: nobody is looking")
    }

    /// Asking the helper starts it, so a steady status never asks.
    func testTheHelperIsAskedOnlyWhenItsStatusChanged() {
        XCTAssertFalse(HelperModel.changedOutside(seen: .enabled, now: .enabled))
        XCTAssertTrue(HelperModel.changedOutside(seen: .enabled, now: .requiresApproval), "turned off in System Settings")
        XCTAssertTrue(HelperModel.changedOutside(seen: .requiresApproval, now: .enabled), "allowed there")
    }

    // MARK: The guide

    func testTheGuideIsDoneWhenMacOSSaysSo() {
        let off = A.Reading()
        let on = A.Reading(fullDiskAccess: true, login: .on, helper: .enabled, notifications: .allowed, finder: .allowed)
        for guide in [SettingsGuide.fullDiskAccess(on: true), .login, .helper, .notifications(on: true), .finder(on: true)] {
            XCTAssertFalse(guide.isDone(off), "\(guide)")
            XCTAssertTrue(guide.isDone(on), "\(guide)")
        }
        for guide in [SettingsGuide.fullDiskAccess(on: false), .notifications(on: false), .finder(on: false)] {
            XCTAssertTrue(guide.isDone(off), "\(guide)")
            XCTAssertFalse(guide.isDone(on), "\(guide)")
        }
        XCTAssertFalse(SettingsGuide.login.isDone(.init(login: .waitingForApproval)))
        XCTAssertFalse(SettingsGuide.helper.isDone(.init(helper: .requiresApproval)))
    }

    /// Pressing Notifications looked like it did nothing: macOS's question is a banner in the corner.
    func testWhileMacOSAsksAboutNotificationsSettingsSaysSo() async {
        let mac = Fake()
        let access = SystemAccess(system: mac.system)
        mac.whileAsking = {
            XCTAssertTrue(access.askingNotifications)
            await access.press(.notifications, on: true)
            XCTAssertTrue(access.askingNotifications, "still waiting for the first answer")
        }
        await access.press(.notifications, on: true)
        XCTAssertFalse(access.askingNotifications)
        XCTAssertEqual(mac.asked, ["notifications"], "asked once")
        XCTAssertEqual(mac.guides, [.notifications(on: true)], "a second press opens the page")
    }

    func testNotificationsNeedNoPanel() {
        XCTAssertFalse(SettingsGuide.notifications(on: true).showsPanel, "the page is Dustbunny's own")
        XCTAssertFalse(SettingsGuide.notifications(on: false).showsPanel)
        for guide in [SettingsGuide.fullDiskAccess(on: true), .fullDiskAccess(on: false), .login, .helper, .finder(on: true)] {
            XCTAssertTrue(guide.showsPanel, "\(guide)")
        }
    }

    func testTheGuideClosesByItself() {
        func next(_ guide: SettingsGuide = .fullDiskAccess(on: false), done: Bool = false, reopen: Bool = false,
                  visited: Bool = true, running: Bool = true, own: Bool = false) -> GuideStep {
            GuideStep.next(guide, isDone: done, needsReopening: reopen, visited: visited, settingsRunning: running, dustbunnyInFront: own)
        }
        XCTAssertEqual(next(), .stay)
        XCTAssertEqual(next(done: true), .done)
        XCTAssertEqual(next(done: true, reopen: true, own: true), .done, "seeing the change comes first")
        XCTAssertEqual(next(own: true), .close, "back in Dustbunny")
        XCTAssertEqual(next(running: false), .close, "System Settings closed")
        XCTAssertEqual(next(visited: false, running: false, own: true), .stay, "System Settings is still opening")
        XCTAssertEqual(next(reopen: true), .reopen, "changed, but macOS hasn't told this running copy")
        XCTAssertEqual(next(.finder(on: true), reopen: true), .stay, "macOS tells a running app about Finder")
    }

    /// macOS greys its own switches while another app is in front; Dustbunny's keep their colours.
    func testSwitchesKeepTheirColourBehindSystemSettings() throws {
        func colours(on: Bool) throws -> Int {
            let host = NSHostingView(rootView: Toggle("x", isOn: .constant(on)).toggleStyle(SettingsToggleStyle())
                .frame(width: 200, height: 40).environment(\.controlActiveState, .inactive))
            host.frame = CGRect(x: 0, y: 0, width: 200, height: 40)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            return try Self.purple(in: host)
        }
        XCTAssertGreaterThan(try colours(on: true), 100)
        XCTAssertEqual(try colours(on: false), 0)
    }

    func testOnlyTheListThatTakesAnAppOffersTheDrag() {
        XCTAssertTrue(SettingsGuide.fullDiskAccess(on: true).dragsIcon)
        for guide in [SettingsGuide.fullDiskAccess(on: false), .login, .helper, .notifications(on: true), .finder(on: true)] {
            XCTAssertFalse(guide.dragsIcon, "\(guide)")
        }
    }

    func testTheGuideSitsByTheWindow() {
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1130), size = CGSize(width: 470, height: 124)
        let roomBelow = CGRect(x: 600, y: 300, width: 760, height: 760)
        let below = GuidePlacement.place(size, by: roomBelow, on: screen)
        XCTAssertEqual(below.side, .below)
        XCTAssertEqual(below.origin, CGPoint(x: 869, y: 166), "centred on the page next to the sidebar")
        XCTAssertEqual(GuidePlacement.place(size, by: CGRect(x: 100, y: 50, width: 760, height: 1000), on: screen).side, .right)
        XCTAssertEqual(GuidePlacement.place(size, by: CGRect(x: 1000, y: 50, width: 760, height: 1000), on: screen).side, .left)
        let small = CGRect(x: 0, y: 0, width: 1000, height: 700)
        XCTAssertEqual(GuidePlacement.place(size, by: CGRect(x: 120, y: 20, width: 760, height: 660), on: small).side, .over)
        XCTAssertEqual(GuidePlacement.place(size, by: nil, on: screen).side, .below)
        // Wherever the window is, also partly off the screen or on another one, the whole panel stays on the screen.
        for screen in [screen, small, CGRect(x: -2560, y: 200, width: 2560, height: 1410)] {
            for x in stride(from: screen.minX - 500, through: screen.maxX, by: 170) {
                for y in stride(from: screen.minY - 500, through: screen.maxY, by: 130) {
                    let p = GuidePlacement.place(size, by: CGRect(x: x, y: y, width: 760, height: 700), on: screen)
                    XCTAssertTrue(screen.contains(CGRect(origin: p.origin, size: size)), "\(x) \(y) \(p) on \(screen)")
                }
            }
        }
    }

    func testTheWindowServersCoordinates() {
        let r = GuidePlacement.flipped(CGRect(x: 887, y: 46, width: 757, height: 765), primaryHeight: 1169)
        XCTAssertEqual(r, CGRect(x: 887, y: 358, width: 757, height: 765))
        // A screen above the main one has negative y there and big y here.
        XCTAssertEqual(GuidePlacement.flipped(CGRect(x: 0, y: -1440, width: 100, height: 100), primaryHeight: 1169).minY, 2509)
    }

    func testDialogsArentTheWindow() {
        let main = CGRect(x: 887, y: 46, width: 757, height: 765)
        XCTAssertEqual(GuidePlacement.mainWindow([CGRect(x: 0, y: 0, width: 300, height: 200), main]), main)
        XCTAssertNil(GuidePlacement.mainWindow([CGRect(x: 0, y: 0, width: 300, height: 200)]))
        XCTAssertNil(GuidePlacement.mainWindow([]))
    }

    func testTheGuideStepsAsideForOtherApps() {
        func v(_ front: String?, found: Bool = true, waited: TimeInterval = 0) -> Bool {
            GuidePlacement.visible(frontmost: front, own: "own", windowFound: found, waited: waited)
        }
        XCTAssertTrue(v(A.systemSettingsID))
        XCTAssertTrue(v("own"))
        XCTAssertFalse(v("com.apple.SecurityAgent"), "macOS's password prompt")
        XCTAssertFalse(v("com.apple.Safari"))
        XCTAssertFalse(v(nil))
        XCTAssertFalse(v("own", found: false), "waits for the window")
        XCTAssertTrue(v("own", found: false, waited: 4))
    }

    func testTheIconDragsTheAppAndNeverMovesIt() throws {
        let item = AppIconDragSource.SourceView.item()
        let url = try XCTUnwrap(item.item as? NSURL)
        XCTAssertEqual(url as URL, Bundle.main.bundleURL)
        XCTAssertTrue(url.isFileURL)
    }
}

/// The faint icon in the guide must rise towards the list, not sink away from it.
@MainActor
final class GuideMotionTests: XCTestCase {
    func testAPositiveShiftGoesUp() throws {
        let moving = MovingView(rootView: Color.clear)
        let host = NSHostingView(rootView: Color.clear)
        host.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        moving.frame = host.bounds
        host.addSubview(moving)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(try XCTUnwrap(moving.layer).contentsAreFlipped(), "y goes up in the layer the icon moves in")
    }
}
