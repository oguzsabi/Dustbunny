import SwiftUI

struct MemoryDetailView: View {
    private let sampler = MonitorSampler.shared

    var body: some View {
        DetailScaffold(title: "Memory", subtitle: subtitle, symbol: "memorychip.fill", color: Theme.lavender,
                       token: MonitorWindowID.memory, features: [.processes, .memoryOfAll]) {
            if let m = sampler.memory {
                pressureCard(m)
                breakdownCard(m)
                Card(padding: 14) {
                    VStack(spacing: 8) {
                        SectionTitle(text: "Memory used, last few minutes")
                        HistoryChart(series: [.init(id: "Used", points: sampler.memoryHistory, color: Theme.lavender)])
                    }
                }
                TopProcessList(processes: sampler.processes, metric: .memory)
                UsageHistoryCard(metric: .memory, color: Theme.lavender)
            } else {
                Card { Text("Measuring…").font(.rounded(13)).foregroundStyle(Theme.muted).frame(maxWidth: .infinity) }
            }
        }
        .frame(minWidth: 480, minHeight: 520)
    }

    private var subtitle: String {
        guard let m = sampler.memory else { return "Looking at your memory" }
        return "\(MonitorFormat.memory(m.used)) used of \(MonitorFormat.memory(m.total))"
    }

    private func pressureCard(_ m: MemorySnapshot) -> some View {
        let color = MonitorTheme.color(m.pressure)
        let fraction = Double(m.pressurePercent ?? Int(m.usedFraction * 100)) / 100
        return Card {
            HStack(spacing: 20) {
                ZStack {
                    Circle().stroke(Theme.wash, lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(LinearGradient(colors: [color.opacity(0.6), color], startPoint: .top, endPoint: .bottom),
                                style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.5), value: fraction)
                    VStack(spacing: 0) {
                        Text(MonitorFormat.percent(fraction)).font(.rounded(22, .heavy)).foregroundStyle(Theme.ink)
                            .monospacedDigit().contentTransition(.numericText())
                        Text("pressure").font(.rounded(11)).foregroundStyle(Theme.muted)
                    }
                }
                .frame(width: 104, height: 104)

                VStack(alignment: .leading, spacing: 6) {
                    Pill(text: m.pressure.title, color: color)
                    Text(pressureText(m.pressure)).font(.rounded(13)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func pressureText(_ p: MemoryPressure) -> String {
        switch p {
        case .normal: return "Plenty of room. macOS uses spare memory to keep things fast, so a high \"used\" number is fine."
        case .warning: return "Memory is getting tight. macOS is squeezing things together. Quitting an app you don't need would help."
        case .critical: return "Memory is very tight and your Mac may feel slow. Quit an app or two you aren't using."
        }
    }

    private func breakdownCard(_ m: MemorySnapshot) -> some View {
        Card(padding: 16) {
            VStack(spacing: 10) {
                SectionTitle(text: "Where it goes")
                StackedBar(segments: [
                    .init(id: "app", value: Double(m.app), color: Theme.lavender),
                    .init(id: "wired", value: Double(m.wired), color: Theme.pink),
                    .init(id: "compressed", value: Double(m.compressed), color: Theme.teal),
                    .init(id: "cached", value: Double(min(m.cached, m.free)), color: Theme.sky.opacity(0.45)),
                ], total: Double(m.total))
                StatRow(label: "App memory", value: MonitorFormat.memory(m.app), dot: Theme.lavender)
                StatRow(label: "Wired (kept by macOS)", value: MonitorFormat.memory(m.wired), dot: Theme.pink)
                StatRow(label: "Compressed", value: MonitorFormat.memory(m.compressed), dot: Theme.teal)
                StatRow(label: "Cached files", value: MonitorFormat.memory(m.cached), dot: Theme.sky.opacity(0.6),
                        note: "freed when needed")
                Divider().overlay(Theme.cardLine)
                StatRow(label: "Used", value: MonitorFormat.memory(m.used), note: "with what macOS sets aside")
                StatRow(label: "Swap used", value: m.swapTotal > 0 ? "\(MonitorFormat.memory(m.swapUsed)) of \(MonitorFormat.memory(m.swapTotal))" : "None")
                StatRow(label: "Installed", value: MonitorFormat.memory(m.total))
            }
        }
    }
}
