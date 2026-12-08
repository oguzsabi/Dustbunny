import SwiftUI
import AppKit
import QuartzCore

/// A looping movement that Core Animation plays in the window server, so the app does no work per frame.
///
/// SwiftUI clocks (an animation timeline, repeating animations) make the whole window lay out again on every
/// frame. With Dusty floating and the scan button pulsing, the home screen used about a fifth of a core just by
/// being open; with these it uses about as much as a window with nothing moving.
struct LayerMotion: Equatable {
    /// A value at the start of the loop and at its end (or turn, when it reverses).
    struct Span: Equatable {
        var from: Double
        var to: Double
        static func still(_ v: Double) -> Span { Span(from: v, to: v) }
    }

    var scale = Span.still(1)
    /// Points up or down.
    var shift = Span.still(0)
    var opacity = Span.still(1)
    /// One way, in seconds.
    var duration: Double
    /// Play back to the start instead of jumping there.
    var autoreverses = false
    var eased = false
    /// How far into the loop it starts, in seconds, so several copies can run out of step.
    var lead: Double = 0

    /// Up and down by `amplitude` points, once every `period` seconds.
    static func float(amplitude: Double, period: Double) -> LayerMotion {
        LayerMotion(shift: Span(from: -amplitude, to: amplitude), duration: period / 2, autoreverses: true, eased: true)
    }

    /// A ring that grows by 40% and fades out every `period` seconds.
    static func ripple(period: Double, lead: Double) -> LayerMotion {
        LayerMotion(scale: Span(from: 1, to: 1.4), opacity: Span(from: 1, to: 0), duration: period, lead: lead)
    }

    /// A sparkle that swells and fades in and out every `period` seconds.
    static func twinkle(period: Double, lead: Double) -> LayerMotion {
        LayerMotion(scale: Span(from: 0.5, to: 1), opacity: Span(from: 0.4, to: 1), duration: period / 2, autoreverses: true, eased: true, lead: lead)
    }

    /// Scales about the middle of a layer of `size` (whatever its anchor point) and moves it `shift` points up or down.
    static func transform(scale s: Double, shift: Double, anchor: CGPoint, size: CGSize) -> CATransform3D {
        let dx = (0.5 - anchor.x) * size.width * (1 - s)
        let dy = (0.5 - anchor.y) * size.height * (1 - s) + shift
        return CATransform3DConcat(CATransform3DMakeScale(s, s, 1), CATransform3DMakeTranslation(dx, dy, 0))
    }

    func animation(anchor: CGPoint, size: CGSize) -> CAAnimation {
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = Self.transform(scale: scale.from, shift: shift.from, anchor: anchor, size: size)
        move.toValue = Self.transform(scale: scale.to, shift: shift.to, anchor: anchor, size: size)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opacity.from
        fade.toValue = opacity.to

        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.duration = duration
        group.autoreverses = autoreverses
        group.repeatCount = .infinity
        group.timeOffset = lead
        group.timingFunction = CAMediaTimingFunction(name: eased ? .easeInEaseOut : .linear)
        group.isRemovedOnCompletion = false
        return group
    }
}

/// Shows `content` and plays `motion` on it with Core Animation. The content itself is drawn once, not per frame.
/// It never takes clicks, so it can sit inside a button.
struct Moving<Content: View>: NSViewRepresentable {
    let motion: LayerMotion
    @ViewBuilder let content: Content

    func makeNSView(context: Context) -> MovingView<Content> {
        MovingView(rootView: content)
    }

    func updateNSView(_ view: MovingView<Content>, context: Context) {
        view.content.rootView = content
        view.motion = motion
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MovingView<Content>, context: Context) -> CGSize? {
        nsView.content.sizeThatFits(in: proposal.replacingUnspecifiedDimensions(by: CGSize(width: CGFloat.infinity, height: .infinity)))
    }
}

final class MovingView<Content: View>: NSView {
    let content: NSHostingController<Content>
    private var host: NSView { content.view }
    var motion: LayerMotion? {
        didSet { if motion != oldValue { play() } }
    }
    private var playedSize: CGSize?

    init(rootView: Content) {
        content = NSHostingController(rootView: rootView)
        content.sizingOptions = []
        super.init(frame: .zero)
        wantsLayer = true
        host.wantsLayer = true
        addSubview(host)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        host.frame = bounds
        if playedSize != bounds.size { play() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { play() }
    }

    private func play() {
        guard let motion, let layer = host.layer, bounds.width > 0, bounds.height > 0 else { return }
        playedSize = bounds.size
        layer.add(motion.animation(anchor: layer.anchorPoint, size: bounds.size), forKey: "motion")
    }
}
