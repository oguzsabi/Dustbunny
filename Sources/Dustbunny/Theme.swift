import SwiftUI
import AppKit
import DustbunnyCore

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let h = isDark ? dark : light
            return NSColor(red: CGFloat((h >> 16) & 0xFF) / 255, green: CGFloat((h >> 8) & 0xFF) / 255,
                           blue: CGFloat(h & 0xFF) / 255, alpha: 1)
        })
    }
}

enum Theme {
    static let pink = Color(hex: 0xFF7FAA)
    static let peach = Color(hex: 0xFFA96B)
    static let butter = Color(hex: 0xFFCF5C)
    static let mint = Color(hex: 0x3FC9A0)
    static let sky = Color(hex: 0x5AA9FF)
    static let lavender = Color(hex: 0x9B7BFF)
    /// Calm card colours for the monitor, where yellow and red would read as a warning.
    static let leaf = Color(hex: 0x5DBE5F)
    static let teal = Color(hex: 0x2BB7D4)

    static let ink = Color.dynamic(light: 0x2A2340, dark: 0xF3EEFF)
    static let muted = Color.dynamic(light: 0x6E6688, dark: 0xB3AACB)
    static let card = Color.dynamic(light: 0xFFFFFF, dark: 0x2A2338)
    static let cardLine = Color.dynamic(light: 0xEDE6F7, dark: 0x3A3150)
    /// The track of a switch that's off.
    static let switchOff = Color.dynamic(light: 0xB3A9C8, dark: 0x5D5278)
    static let bgTop = Color.dynamic(light: 0xFBF6FF, dark: 0x1C1727)
    static let bgBottom = Color.dynamic(light: 0xFFF3F1, dark: 0x221A2B)
    static let wash = Color.dynamic(light: 0xF4EEFF, dark: 0x302744)

    static let brand = LinearGradient(colors: [pink, lavender], startPoint: .topLeading, endPoint: .bottomTrailing)

    static func color(_ area: Area) -> Color {
        switch area {
        case .junk: return mint
        case .developer: return lavender
        case .projects: return peach
        case .apps: return sky
        case .largeFiles: return pink
        case .aiClutter: return lavender
        case .mail: return sky
        case .leftovers: return peach
        case .downloads: return mint
        case .spaceMap: return lavender
        case .uninstall: return sky
        case .duplicates: return lavender
        case .similarImages: return pink
        case .loginItems: return peach
        case .privacy: return sky
        }
    }

    static func symbol(_ area: Area) -> String {
        switch area {
        case .junk: return "sparkles"
        case .developer: return "hammer.fill"
        case .projects: return "shippingbox.fill"
        case .apps: return "square.grid.2x2.fill"
        case .largeFiles: return "doc.on.doc.fill"
        case .aiClutter: return "brain.head.profile"
        case .mail: return "paperclip"
        case .leftovers: return "puzzlepiece.fill"
        case .downloads: return "arrow.down.circle.fill"
        case .spaceMap: return "chart.pie.fill"
        case .uninstall: return "xmark.app.fill"
        case .duplicates: return "square.on.square.fill"
        case .similarImages: return "photo.stack.fill"
        case .loginItems: return "power"
        case .privacy: return "eye.slash.fill"
        }
    }
}

/// Soft pastel backdrop with two blurry blobs.
struct Backdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Theme.bgTop, Theme.bgBottom], startPoint: .top, endPoint: .bottom)
            Circle().fill(Theme.lavender.opacity(0.16)).frame(width: 420).blur(radius: 80).offset(x: -220, y: -200)
            Circle().fill(Theme.pink.opacity(0.14)).frame(width: 380).blur(radius: 80).offset(x: 260, y: 220)
        }
        .ignoresSafeArea()
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.cardLine))
            .shadow(color: Theme.lavender.opacity(0.08), radius: 12, y: 6)
    }
}

struct Pill: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}

/// The big gradient button used for the main action on a screen.
struct BubbleButtonStyle: ButtonStyle {
    var gradient: LinearGradient = Theme.brand
    func makeBody(configuration: Configuration) -> some View {
        BubbleBody(configuration: configuration, gradient: gradient)
    }

    struct BubbleBody: View {
        let configuration: Configuration
        let gradient: LinearGradient
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 22).padding(.vertical, 11)
                .background(gradient.opacity(enabled ? 1 : 0.35), in: Capsule())
                .shadow(color: Theme.pink.opacity(enabled ? 0.35 : 0), radius: 10, y: 5)
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
        }
    }
}

struct SoftButtonStyle: ButtonStyle {
    var tint: Color = Theme.lavender
    func makeBody(configuration: Configuration) -> some View {
        SoftBody(configuration: configuration, tint: tint)
    }

    struct SoftBody: View {
        let configuration: Configuration
        let tint: Color
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(tint.opacity(configuration.isPressed ? 0.22 : 0.12), in: Capsule())
                .opacity(enabled ? 1 : 0.45)
        }
    }
}

extension Font {
    static func rounded(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}
