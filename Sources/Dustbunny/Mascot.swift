import SwiftUI

/// Dusty, the dust bunny.
struct DustBunny: View {
    enum Mood { case calm, busy, happy, sleepy }

    var mood: Mood = .calm
    var size: CGFloat = 160
    var animated = true

    private let fur = Color.dynamic(light: 0xEEE8FA, dark: 0xD9D0F0)
    private let furShade = Color.dynamic(light: 0xD3C8EE, dark: 0xB7A9DD)
    private let earInner = Color(hex: 0xFFB3CB)

    var body: some View {
        let s = size
        ZStack {
            ear.rotationEffect(.degrees(mood == .sleepy ? -35 : -16), anchor: .bottom)
                .offset(x: -s * 0.2, y: -s * 0.43)
            ear.rotationEffect(.degrees(mood == .sleepy ? 35 : 16), anchor: .bottom)
                .offset(x: s * 0.2, y: -s * 0.43)

            // Fluff around the edge
            ForEach(0..<16, id: \.self) { i in
                let a = Double(i) / 16 * 2 * .pi
                Circle()
                    .fill(furShade)
                    .frame(width: s * 0.24, height: s * 0.24)
                    .offset(x: cos(a) * s * 0.37, y: sin(a) * s * 0.33)
            }
            ForEach(0..<16, id: \.self) { i in
                let a = (Double(i) + 0.5) / 16 * 2 * .pi
                Circle()
                    .fill(fur)
                    .frame(width: s * 0.22, height: s * 0.22)
                    .offset(x: cos(a) * s * 0.34, y: sin(a) * s * 0.3)
            }
            Ellipse()
                .fill(RadialGradient(colors: [.white, fur], center: .init(x: 0.4, y: 0.35), startRadius: 2, endRadius: s * 0.5))
                .frame(width: s * 0.8, height: s * 0.72)

            face(s)
                .offset(y: s * 0.03)

            if mood == .happy { Sparkles(size: s) }
            if mood == .sleepy {
                Text("z z")
                    .font(.rounded(s * 0.12, .bold))
                    .foregroundStyle(Theme.lavender.opacity(0.7))
                    .offset(x: s * 0.45, y: -s * 0.35)
            }
        }
        .frame(width: s * 1.15, height: s * 1.25)
        .modifier(Bob(amplitude: s * 0.03, period: mood == .busy ? 0.6 : 3.2, on: animated))
        .accessibilityLabel("Dusty the dust bunny")
    }

    private var ear: some View {
        ZStack {
            Capsule().fill(fur).frame(width: size * 0.16, height: size * 0.34)
            Capsule().fill(earInner).frame(width: size * 0.07, height: size * 0.22).offset(y: size * 0.02)
        }
    }

    @ViewBuilder
    private func face(_ s: CGFloat) -> some View {
        // Only tick the clock when the eyes can blink: happy and sleepy eyes don't.
        if animated && mood != .happy && mood != .sleepy {
            TimelineView(.periodic(from: .now, by: 0.15)) { ctx in
                faceParts(s, blinking: ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4.2) < 0.18)
            }
        } else {
            faceParts(s, blinking: false)
        }
    }

    private func faceParts(_ s: CGFloat, blinking: Bool) -> some View {
        VStack(spacing: s * 0.03) {
            HStack(spacing: s * 0.2) {
                eye(s, blinking: blinking)
                eye(s, blinking: blinking)
            }
            ZStack {
                HStack(spacing: s * 0.36) {
                    Ellipse().fill(Theme.pink.opacity(0.45)).frame(width: s * 0.12, height: s * 0.065)
                    Ellipse().fill(Theme.pink.opacity(0.45)).frame(width: s * 0.12, height: s * 0.065)
                }
                mouth(s)
            }
        }
    }

    @ViewBuilder
    private func eye(_ s: CGFloat, blinking: Bool) -> some View {
        let ink = Color(hex: 0x2A2340)
        switch mood {
        case .happy:
            Arc(up: true).stroke(ink, style: StrokeStyle(lineWidth: s * 0.03, lineCap: .round))
                .frame(width: s * 0.1, height: s * 0.06)
        case .sleepy:
            Arc(up: false).stroke(ink, style: StrokeStyle(lineWidth: s * 0.025, lineCap: .round))
                .frame(width: s * 0.1, height: s * 0.04)
        default:
            if blinking {
                Capsule().fill(ink).frame(width: s * 0.1, height: s * 0.02)
            } else {
                ZStack {
                    Ellipse().fill(ink).frame(width: s * 0.09, height: s * 0.12)
                    Circle().fill(.white).frame(width: s * 0.035).offset(x: s * 0.015, y: -s * 0.025)
                }
            }
        }
    }

    @ViewBuilder
    private func mouth(_ s: CGFloat) -> some View {
        let ink = Color(hex: 0x2A2340)
        switch mood {
        case .busy:
            Ellipse().fill(ink).frame(width: s * 0.05, height: s * 0.06)
        case .sleepy:
            Capsule().fill(ink).frame(width: s * 0.05, height: s * 0.015)
        default:
            Arc(up: false).stroke(ink, style: StrokeStyle(lineWidth: s * 0.022, lineCap: .round))
                .frame(width: mood == .happy ? s * 0.11 : s * 0.07, height: s * 0.04)
        }
    }
}

/// A half-circle line. `up` draws ∩ (happy eyes), otherwise ∪ (a smile).
struct Arc: Shape {
    var up: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        if up {
            p.move(to: CGPoint(x: r.minX, y: r.maxY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.midX, y: r.minY - r.height))
        } else {
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.midX, y: r.maxY + r.height))
        }
        return p
    }
}

struct Sparkles: View {
    let size: CGFloat
    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            ZStack {
                spark(0.13, x: -0.52, y: -0.32, color: Theme.butter, phase: 0, t: t)
                spark(0.09, x: 0.5, y: -0.45, color: Theme.pink, phase: 0.3, t: t)
                spark(0.11, x: 0.55, y: 0.2, color: Theme.mint, phase: 0.6, t: t)
                spark(0.07, x: -0.5, y: 0.3, color: Theme.lavender, phase: 0.9, t: t)
            }
        }
    }

    private func spark(_ k: CGFloat, x: CGFloat, y: CGFloat, color: Color, phase: Double, t: Double) -> some View {
        let v = (sin((t + phase) * 2 * .pi / 1.8) + 1) / 2
        return Image(systemName: "sparkle")
            .font(.system(size: size * k, weight: .bold))
            .foregroundStyle(color)
            .scaleEffect(0.5 + 0.5 * v)
            .opacity(0.4 + 0.6 * v)
            .offset(x: size * x, y: size * y)
    }
}

/// Gentle up-and-down float, driven by the clock so it never drifts with layout changes.
struct Bob: ViewModifier {
    let amplitude: CGFloat
    let period: Double
    let on: Bool
    func body(content: Content) -> some View {
        if on {
            TimelineView(.animation) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                content.offset(y: amplitude * sin(t * 2 * .pi / period))
            }
        } else {
            content
        }
    }
}

/// The app icon: Dusty on a soft gradient tile.
struct AppIconArt: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 230, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0xFFC2D6), Color(hex: 0xC9B6FF)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 824, height: 824)
            Circle().fill(.white.opacity(0.35)).frame(width: 520).blur(radius: 40).offset(y: 40)
            DustBunny(mood: .happy, size: 560, animated: false).offset(y: 50)
        }
        .frame(width: 1024, height: 1024)
    }
}
