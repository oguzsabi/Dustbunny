import SwiftUI

struct CPUDetailView: View {
    private let sampler = MonitorSampler.shared

    var body: some View {
        DetailScaffold(title: "Processor", subtitle: subtitle, symbol: "cpu.fill", color: Theme.sky,
                       token: MonitorWindowID.cpu, features: [.processes]) {
            loadCard
            Card(padding: 14) {
                VStack(spacing: 8) {
                    SectionTitle(text: "Load, last few minutes")
                    HistoryChart(series: [.init(id: "Load", points: sampler.cpuHistory, color: Theme.sky)])
                }
            }
            if let cores = sampler.cpu?.load?.perCore, !cores.isEmpty { coresCard(cores) }
            infoCard
            TopProcessList(processes: sampler.processes, metric: .cpu)
            UsageHistoryCard(metric: .cpu, color: Theme.sky)
        }
        .frame(minWidth: 480, minHeight: 520)
    }

    private var subtitle: String {
        guard let load = sampler.cpu?.load else { return "Warming up…" }
        return "\(MonitorFormat.percent(load.total)) busy"
    }

    private var loadCard: some View {
        Card {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(sampler.cpu?.load.map { MonitorFormat.percent($0.total) } ?? "–")
                        .font(.rounded(40, .heavy)).foregroundStyle(Theme.ink)
                        .monospacedDigit().contentTransition(.numericText())
                    Text("total load").font(.rounded(12)).foregroundStyle(Theme.muted)
                }
                Divider().frame(height: 60).overlay(Theme.cardLine)
                VStack(spacing: 6) {
                    let load = sampler.cpu?.load
                    StatRow(label: "User", value: load.map { MonitorFormat.percent($0.user) } ?? "–", dot: Theme.sky)
                    StatRow(label: "System", value: load.map { MonitorFormat.percent($0.system) } ?? "–", dot: Theme.lavender)
                    StatRow(label: "Idle", value: load.map { MonitorFormat.percent($0.idle) } ?? "–", dot: Theme.wash)
                }
            }
        }
    }

    private func coresCard(_ cores: [Double]) -> some View {
        Card(padding: 14) {
            VStack(spacing: 10) {
                SectionTitle(text: "Each core")
                HStack(alignment: .bottom, spacing: 5) {
                    ForEach(Array(cores.enumerated()), id: \.offset) { _, v in
                        GeometryReader { g in
                            VStack {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(MonitorTheme.loadColor(v).gradient)
                                    .animation(.easeOut(duration: 0.4)) { $0.frame(height: max(3, g.size.height * v)) }
                            }
                        }
                        .background(Theme.wash, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                }
                .frame(height: 56)
            }
        }
    }

    private var infoCard: some View {
        Card(padding: 16) {
            VStack(spacing: 9) {
                SectionTitle(text: "Details")
                if let avg = sampler.cpu?.loadAverage, avg.count == 3 {
                    StatRow(label: "Load average (1, 5, 15 min)",
                            value: avg.map { String(format: "%.2f", $0) }.joined(separator: "  "))
                }
                let temps = sampler.temperatures
                if let t = temps.cpu {
                    StatRow(label: "Temperature", value: MonitorFormat.temp(t), dot: MonitorTheme.heatColor(temps.heat),
                            note: "hottest core")
                } else if let t = temps.chip {
                    StatRow(label: "Around the chip", value: MonitorFormat.temp(t), dot: MonitorTheme.heatColor(temps.heat),
                            note: "the cores can be hotter")
                }
                if let cpu = sampler.cpu {
                    StatRow(label: "Cores", value: coresText(cpu))
                    if let boot = cpu.bootDate {
                        StatRow(label: "Up for", value: MonitorMath.durationText(seconds: Date().timeIntervalSince(boot)))
                    }
                }
            }
        }
    }

    private func coresText(_ cpu: CPUSnapshot) -> String {
        if let p = cpu.performanceCores, let e = cpu.efficiencyCores, p + e > 0 {
            return "\(cpu.logicalCores) (\(p) performance, \(e) efficiency)"
        }
        return "\(cpu.logicalCores)"
    }
}
