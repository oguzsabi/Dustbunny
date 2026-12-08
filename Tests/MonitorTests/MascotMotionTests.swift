import XCTest
import SwiftUI
import QuartzCore
@testable import Dustbunny

/// The main window used about a fifth of a core while open: Dusty floated and the scan button pulsed on SwiftUI
/// clocks, which lay the whole window out again on every frame, and the blink clock ticked 7 times a second.
final class MascotMotionTests: XCTestCase {
    private func date(_ t: TimeInterval) -> Date { Date(timeIntervalSinceReferenceDate: t) }

    // MARK: Blink

    func testEyesCloseForAMomentEveryCycle() {
        let every = BlinkSchedule.every
        XCTAssertTrue(BlinkSchedule.isBlinking(at: date(every * 1000 + BlinkSchedule.settle)))
        XCTAssertTrue(BlinkSchedule.isBlinking(at: date(every * 1000 + 0.1)))
        XCTAssertFalse(BlinkSchedule.isBlinking(at: date(every * 1000 + BlinkSchedule.length + BlinkSchedule.settle)))
        XCTAssertFalse(BlinkSchedule.isBlinking(at: date(every * 1000 + 2)))
        // Before the reference date too.
        XCTAssertTrue(BlinkSchedule.isBlinking(at: date(-every * 3 + 0.05)))
        XCTAssertFalse(BlinkSchedule.isBlinking(at: date(-every * 3 - 0.05)))
    }

    /// The clock wakes only when the eyes close and open again: two updates a cycle, not one every 0.15 s.
    func testBlinkClockWakesOnlyAtBlinkStartAndEnd() {
        let every = BlinkSchedule.every, length = BlinkSchedule.length, settle = BlinkSchedule.settle
        let start = date(every * 500 + 1)
        let times = Array(BlinkSchedule().entries(from: start, mode: .normal).prefix(7))
            .map(\.timeIntervalSinceReferenceDate)
        XCTAssertEqual(times[0], start.timeIntervalSinceReferenceDate)
        let expected = [501 * every, 501 * every + length, 502 * every, 502 * every + length,
                        503 * every, 503 * every + length]
        for (a, b) in zip(times.dropFirst(), expected) { XCTAssertEqual(a, b + settle, accuracy: 1e-6) }
        // At each wake-up the face shows the new state: closed, then open, for many cycles.
        for (i, t) in BlinkSchedule().entries(from: start, mode: .normal).prefix(2001).dropFirst().enumerated() {
            XCTAssertEqual(BlinkSchedule.isBlinking(at: t), i % 2 == 0, "entry \(i)")
        }
    }

    func testBlinkClockStartedMidBlinkOpensTheEyesNext() {
        let every = BlinkSchedule.every
        let start = date(every * 800 + 0.05)
        let times = Array(BlinkSchedule().entries(from: start, mode: .normal).prefix(3))
            .map(\.timeIntervalSinceReferenceDate)
        XCTAssertEqual(times[1], every * 800 + BlinkSchedule.length + BlinkSchedule.settle, accuracy: 1e-6)
        XCTAssertEqual(times[2], every * 801 + BlinkSchedule.settle, accuracy: 1e-6)
    }

    // MARK: Layer motion

    /// AppKit gives a view's layer a corner anchor; the rings and sparkles must still grow from their middle.
    func testScalingKeepsTheMiddleInPlaceWhateverTheAnchor() {
        let size = CGSize(width: 136, height: 100)
        for anchor in [CGPoint.zero, CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 0.25)] {
            let m = LayerMotion.transform(scale: 1.4, shift: 0, anchor: anchor, size: size)
            // A point in layer space is transformed about the anchor.
            let a = CGPoint(x: anchor.x * size.width, y: anchor.y * size.height)
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            let moved = CGPoint(x: a.x + (centre.x - a.x) * m.m11 + m.m41, y: a.y + (centre.y - a.y) * m.m22 + m.m42)
            XCTAssertEqual(moved.x, centre.x, accuracy: 1e-9, "anchor \(anchor)")
            XCTAssertEqual(moved.y, centre.y, accuracy: 1e-9, "anchor \(anchor)")
            XCTAssertEqual(m.m11, 1.4, accuracy: 1e-9)
        }
        XCTAssertTrue(CATransform3DIsIdentity(LayerMotion.transform(scale: 1, shift: 0, anchor: .zero, size: size)))
        XCTAssertEqual(LayerMotion.transform(scale: 1, shift: 4.5, anchor: .zero, size: size).m42, 4.5)
    }

    func testMotionsLoopForeverWithTheirTiming() throws {
        let size = CGSize(width: 100, height: 100)
        let float = try XCTUnwrap(LayerMotion.float(amplitude: 4.5, period: 3.2).animation(anchor: .zero, size: size) as? CAAnimationGroup)
        XCTAssertEqual(float.duration, 1.6)
        XCTAssertTrue(float.autoreverses)
        XCTAssertEqual(float.repeatCount, .infinity)
        XCTAssertFalse(float.isRemovedOnCompletion)

        let ripple = try XCTUnwrap(LayerMotion.ripple(period: 2, lead: 1).animation(anchor: .zero, size: size) as? CAAnimationGroup)
        XCTAssertEqual(ripple.duration, 2)
        XCTAssertFalse(ripple.autoreverses)
        XCTAssertEqual(ripple.timeOffset, 1)
        let fade = try XCTUnwrap(ripple.animations?.compactMap { $0 as? CABasicAnimation }.first { $0.keyPath == "opacity" })
        XCTAssertEqual(fade.fromValue as? Double, 1)
        XCTAssertEqual(fade.toValue as? Double, 0)

        let twinkle = LayerMotion.twinkle(period: 1.8, lead: 0.3)
        XCTAssertEqual(twinkle.duration, 0.9)
        XCTAssertEqual(twinkle.scale, .init(from: 0.5, to: 1))
        XCTAssertEqual(twinkle.opacity, .init(from: 0.4, to: 1))
    }

    // MARK: No per-frame SwiftUI clocks

    /// `TimelineView(.animation)` and repeating SwiftUI animations redraw on every frame and make the window lay
    /// out each time. Looping decoration goes through `Moving` (Core Animation) instead.
    func testNoPerFrameSwiftUIClocksInTheApp() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Dustbunny")
        let banned = ["TimelineView(.animation", "repeatForever", "periodic(from: .now, by: 0."]
        var hits: [String] = []
        let e = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        while let url = e.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for word in banned where text.contains(word) { hits.append("\(url.lastPathComponent): \(word)") }
        }
        XCTAssertTrue(hits.isEmpty, "Per-frame clocks found: \(hits)")
    }
}
