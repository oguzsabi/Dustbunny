import SwiftUI

/// Background of the disk image window: the app sits on the left at (170, 200), Applications on the right at (490, 200).
struct DMGBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0xF6F1FF), Color(hex: 0xFFEFF5)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Theme.lavender.opacity(0.10)).frame(width: 260).offset(x: -250, y: -150)
            Circle().fill(Theme.pink.opacity(0.10)).frame(width: 220).offset(x: 270, y: 160)
            VStack(spacing: 4) {
                Text("Drag Dusty into Applications")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(hex: 0x2A2340))
                Text("Then open Dustbunny from your Applications folder.")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(Color(hex: 0x6E6688))
            }
            .position(x: 330, y: 62)
            // Dashed arrow between the two icons.
            Path { p in
                p.move(to: CGPoint(x: 262, y: 200))
                p.addQuadCurve(to: CGPoint(x: 392, y: 200), control: CGPoint(x: 327, y: 165))
            }
            .stroke(LinearGradient(colors: [Theme.lavender, Theme.pink], startPoint: .leading, endPoint: .trailing),
                    style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [2, 10]))
            Image(systemName: "chevron.right")
                .font(.system(size: 22, weight: .heavy))
                .foregroundStyle(Theme.pink)
                .rotationEffect(.degrees(18))
                .position(x: 396, y: 203)
            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                Text("Open source · No internet code · Nothing leaves your Mac")
            }
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(Color(hex: 0x6E6688))
            .position(x: 330, y: 372)
        }
        .frame(width: 660, height: 400)
    }
}
