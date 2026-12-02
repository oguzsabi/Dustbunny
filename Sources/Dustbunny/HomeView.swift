import SwiftUI
import DustbunnyCore

struct HomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                greeting
                DustBunny(mood: mood, size: model.phase == .scanned ? 110 : 150)
                    .animation(.spring, value: model.phase)
                DiskMeter()
                    .frame(maxWidth: 460)
                switch model.phase {
                case .idle: scanButton
                case .scanning: scanningRing
                case .scanned: results
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity)
        }
    }

    private var mood: DustBunny.Mood {
        switch model.phase {
        case .idle: return .calm
        case .scanning: return .busy
        case .scanned: return model.findings.isEmpty ? .sleepy : .happy
        }
    }

    private var greeting: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.rounded(30, .bold))
                .foregroundStyle(Theme.ink)
            Text(subtitle)
                .font(.rounded(15))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)
        }
    }

    private var title: String {
        switch model.phase {
        case .idle: return "Hi! I'm Dusty."
        case .scanning: return "Snooping around…"
        case .scanned:
            let total = Area.allCases.filter(\.inSmartScan).reduce(0) { $0 + model.foundBytes(in: $1) }
            return total > 0 ? "I found \(Bytes.format(total)) of fluff" : "Your Mac is already tidy!"
        }
    }

    private var subtitle: String {
        switch model.phase {
        case .idle: return "I'll look for caches, leftovers and old stuff. Looking never changes anything, so scan as often as you like."
        case .scanning: return model.scanStep
        case .scanned: return "I picked only the safe things. Look through the rest and pick what you don't need."
        }
    }

    private var scanButton: some View {
        VStack(spacing: 14) {
            Button {
                Task { await model.scan() }
            } label: {
                ZStack {
                    PulseRings()
                    Circle()
                        .fill(Theme.brand)
                        .frame(width: 132, height: 132)
                        .shadow(color: Theme.pink.opacity(0.45), radius: 18, y: 8)
                    VStack(spacing: 2) {
                        Image(systemName: "magnifyingglass").font(.system(size: 26, weight: .bold))
                        Text("Scan").font(.rounded(22, .heavy))
                    }
                    .foregroundStyle(.white)
                }
                .frame(width: 190, height: 190)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
            Label("Nothing moves until you say so", systemImage: "lock.shield")
                .font(.rounded(13, .medium))
                .foregroundStyle(Theme.muted)
        }
    }

    private var scanningRing: some View {
        ZStack {
            Circle().stroke(Theme.wash, lineWidth: 14)
            Circle()
                .trim(from: 0, to: model.scanFraction)
                .stroke(Theme.brand, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut, value: model.scanFraction)
            Text("\(Int(model.scanFraction * 100))%")
                .font(.rounded(28, .heavy))
                .foregroundStyle(Theme.ink)
                .contentTransition(.numericText())
        }
        .frame(width: 150, height: 150)
        .padding(20)
    }

    private var results: some View {
        VStack(spacing: 20) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 14) {
                ForEach([Area.junk, .developer, .aiClutter, .projects, .apps, .leftovers]) { area in
                    AreaCard(area: area)
                }
            }
            .frame(maxWidth: 780)

            HStack(spacing: 12) {
                Button {
                    Task { await model.scan() }
                } label: {
                    Label("Scan again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(SoftButtonStyle())

                Button {
                    model.showConfirm = true
                } label: {
                    Label(model.selectedBytes > 0 ? "Clean up \(Bytes.format(model.selectedBytes))" : "Pick something to clean",
                          systemImage: "sparkles")
                        .padding(.horizontal, 10)
                }
                .buttonStyle(BubbleButtonStyle())
                .disabled(model.selectedFindings.isEmpty)
            }
        }
    }
}

struct AreaCard: View {
    @Environment(AppModel.self) private var model
    let area: Area

    var body: some View {
        Button {
            model.screen = .area(area)
        } label: {
            Card {
                HStack(alignment: .top, spacing: 12) {
                    IconBlob(symbol: Theme.symbol(area), color: Theme.color(area))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(area.title).font(.rounded(15, .bold)).foregroundStyle(Theme.ink)
                        Text(found).font(.rounded(13)).foregroundStyle(Theme.muted)
                        if model.selectedBytes(in: area) > 0 {
                            Text("\(Bytes.format(model.selectedBytes(in: area))) picked")
                                .font(.rounded(12, .semibold))
                                .foregroundStyle(Theme.color(area))
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").foregroundStyle(Theme.muted.opacity(0.6))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
    }

    private var found: String {
        let n = model.items(in: area).count
        if n == 0 { return "Nothing here" }
        return "\(Bytes.format(model.foundBytes(in: area))) · \(n) item\(n == 1 ? "" : "s")"
    }
}

struct IconBlob: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 40
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [color.opacity(0.85), color], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: size * 0.32, style: .continuous))
    }
}

struct PulseRings: View {
    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(0..<2, id: \.self) { i in
                    let p = ((t + Double(i)) / 2).truncatingRemainder(dividingBy: 1)
                    Circle()
                        .stroke(Theme.lavender.opacity(0.35), lineWidth: 2)
                        .frame(width: 132, height: 132)
                        .scaleEffect(1 + 0.4 * p)
                        .opacity(1 - p)
                }
            }
        }
    }
}

struct DiskMeter: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let d = model.disk, d.total > 0 {
            let used = Double(d.total - d.free) / Double(d.total)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Your disk", systemImage: "internaldrive").font(.rounded(13, .semibold)).foregroundStyle(Theme.ink)
                    Spacer()
                    Text("\(Bytes.format(d.free)) free of \(Bytes.format(d.total))")
                        .font(.rounded(13)).foregroundStyle(Theme.muted)
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.wash)
                        Capsule()
                            .fill(LinearGradient(colors: used > 0.9 ? [Theme.peach, Theme.pink] : [Theme.mint, Theme.sky],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(10, g.size.width * used))
                    }
                }
                .frame(height: 10)
            }
            .padding(14)
            .background(Theme.card.opacity(0.7), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}
