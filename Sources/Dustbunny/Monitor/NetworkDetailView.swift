import SwiftUI

struct NetworkDetailView: View {
    private let sampler = MonitorSampler.shared

    var body: some View {
        DetailScaffold(title: "Network", subtitle: subtitle, symbol: "wifi", color: Theme.teal,
                       token: MonitorWindowID.network, features: [.addresses, .processes, .networkByApp]) {
            ratesCard
            Card(padding: 14) {
                VStack(spacing: 8) {
                    SectionTitle(text: "Traffic, last few minutes")
                    HistoryChart(series: [
                        .init(id: "Download", points: sampler.downHistory, color: Theme.sky),
                        .init(id: "Upload", points: sampler.upHistory, color: Theme.pink),
                    ], percent: false)
                }
            }
            TopProcessList(processes: sampler.processes, metric: .network)
            UsageHistoryCard(metric: .network, color: Theme.teal)
            if let n = sampler.network {
                connectionCard(n)
                if !n.addresses.isEmpty { addressesCard(n.addresses) }
            }
            Text("Dustbunny only reads your Mac's own counters. It never connects to the internet.")
                .font(.rounded(11)).foregroundStyle(Theme.muted)
        }
        .frame(minWidth: 460, minHeight: 480)
    }

    private var subtitle: String {
        guard let n = sampler.network else { return "Looking at your connection" }
        if n.kind == .none { return "Not connected" }
        return n.displayName ?? n.kind.title
    }

    private var ratesCard: some View {
        let n = sampler.network
        return Card {
            HStack(spacing: 0) {
                rate("Download", "arrow.down.circle.fill", Theme.sky, n?.downRate)
                Divider().frame(height: 50).overlay(Theme.cardLine)
                rate("Upload", "arrow.up.circle.fill", Theme.pink, n?.upRate)
            }
        }
    }

    private func rate(_ title: String, _ symbol: String, _ color: Color, _ value: Double?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 0) {
                Text(MonitorFormat.rate(value)).font(.rounded(22, .heavy)).foregroundStyle(Theme.ink)
                    .monospacedDigit().contentTransition(.numericText())
                Text(title).font(.rounded(12)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 6)
    }

    private func connectionCard(_ n: NetworkSnapshot) -> some View {
        Card(padding: 16) {
            VStack(spacing: 9) {
                SectionTitle(text: "Connection")
                StatRow(label: "Using", value: connectionName(n))
                if let w = n.wifi {
                    if let rssi = w.rssi {
                        StatRow(label: "Signal", value: "\(rssi) dBm", dot: signalColor(rssi),
                                note: MonitorMath.signalQuality(rssi: rssi))
                    }
                    if let noise = w.noise { StatRow(label: "Noise", value: "\(noise) dBm") }
                    if let r = w.transmitRate { StatRow(label: "Link speed", value: "\(Int(r)) Mbps") }
                }
                Divider().overlay(Theme.cardLine)
                StatRow(label: "Downloaded since startup", value: MonitorFormat.bytes(n.totalIn))
                StatRow(label: "Uploaded since startup", value: MonitorFormat.bytes(n.totalOut))
            }
        }
    }

    private func connectionName(_ n: NetworkSnapshot) -> String {
        guard let iface = n.primaryInterface else { return "Nothing" }
        return "\(n.displayName ?? n.kind.title) (\(iface))"
    }

    private func signalColor(_ rssi: Int) -> Color {
        rssi >= -67 ? Theme.mint : rssi >= -75 ? Theme.sky : Theme.peach
    }

    private func addressesCard(_ addresses: [InterfaceAddress]) -> some View {
        Card(padding: 16) {
            VStack(spacing: 9) {
                SectionTitle(text: "Addresses on this Mac")
                ForEach(addresses, id: \.self) { a in
                    StatRow(label: a.interface, value: a.address, note: a.isIPv6 ? "IPv6" : "IPv4")
                        .textSelection(.enabled)
                }
            }
        }
    }
}
