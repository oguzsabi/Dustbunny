import SwiftUI

struct BatteryDetailView: View {
    private let sampler = MonitorSampler.shared

    var body: some View {
        DetailScaffold(title: "Battery", subtitle: subtitle, symbol: "battery.100percent", color: Theme.leaf,
                       token: MonitorWindowID.battery, features: [.processes]) {
            if let b = sampler.battery {
                chargeCard(b)
                detailsCard(b)
                TopProcessList(processes: sampler.processes, metric: .energy)
                UsageHistoryCard(metric: .energy, color: Theme.leaf)
            } else {
                Card {
                    VStack(spacing: 8) {
                        DustBunny(mood: .sleepy, size: 70, animated: false)
                        Text("This Mac runs on wall power, so there's no battery to check.")
                            .font(.rounded(13)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(minWidth: 480, minHeight: 520)
    }

    private var subtitle: String {
        guard let b = sampler.battery else { return "No battery" }
        return "\(b.percent)% · \(b.state.title)"
    }

    private func chargeCard(_ b: BatterySnapshot) -> some View {
        let color = MonitorTheme.batteryColor(b)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(b.percent)%").font(.rounded(40, .heavy)).foregroundStyle(Theme.ink)
                        .monospacedDigit().contentTransition(.numericText())
                    if b.state == .charging {
                        Image(systemName: "bolt.fill").font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.mint)
                    }
                    Spacer()
                    Pill(text: b.state.title, color: b.state == .onBattery ? Theme.sky : Theme.mint)
                }
                MeterBar(fraction: Double(b.percent) / 100, colors: [color.opacity(0.7), color], height: 14)
                Text(timeText(b)).font(.rounded(13)).foregroundStyle(Theme.muted)
            }
        }
    }

    private func timeText(_ b: BatterySnapshot) -> String {
        switch b.state {
        case .onBattery:
            return b.minutesRemaining.map { "About \(MonitorMath.hoursMinutes($0)) left at this pace" } ?? "Working out how long it'll last…"
        case .charging:
            return b.minutesRemaining.map { "Full in about \(MonitorMath.hoursMinutes($0))" } ?? "Working out when it'll be full…"
        case .charged: return "All topped up."
        case .pluggedIn: return "Connected to power, but the battery isn't charging right now."
        }
    }

    private func detailsCard(_ b: BatterySnapshot) -> some View {
        Card(padding: 16) {
            VStack(spacing: 9) {
                SectionTitle(text: "Health")
                if let c = b.condition { StatRow(label: "Condition", value: c, dot: c == "Normal" ? Theme.mint : Theme.peach) }
                if let m = b.maximumCapacity {
                    StatRow(label: "Maximum capacity", value: "\(m)%")
                } else if b.healthAsked, let h = b.healthPercent {
                    StatRow(label: "Full charge vs. when new", value: "\(h)%")
                }
                if let c = b.cycleCount { StatRow(label: "Charge cycles", value: "\(c)") }
                if let t = sampler.temperatures.battery {
                    StatRow(label: "Temperature", value: MonitorFormat.temp(t), dot: t >= 55 ? MonitorTheme.danger : t >= 45 ? Theme.peach : Theme.mint)
                }
                Divider().overlay(Theme.cardLine)
                SectionTitle(text: "Power")
                if let w = b.adapterWatts {
                    StatRow(label: b.adapterName ?? "Power adapter", value: "\(w) W")
                } else if b.state != .onBattery {
                    StatRow(label: "Power adapter", value: "Connected")
                } else {
                    StatRow(label: "Power adapter", value: "Not connected")
                }
                if let p = b.powerWatts {
                    StatRow(label: p < 0 ? "Drawing from battery" : "Charging at", value: String(format: "%.1f W", abs(p)))
                }
                if let v = b.voltage { StatRow(label: "Voltage", value: String(format: "%.2f V", v)) }
            }
        }
    }
}
