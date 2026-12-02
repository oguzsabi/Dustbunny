import SwiftUI
import AppKit

struct StorageDetailView: View {
    @Environment(\.openWindow) private var openWindow
    private let sampler = MonitorSampler.shared

    var body: some View {
        DetailScaffold(title: "Storage", subtitle: subtitle, symbol: "internaldrive.fill", color: Theme.mint,
                       token: MonitorWindowID.storage, features: [.volumes]) {
            let vols = sampler.volumes.isEmpty ? (sampler.startup.map { [$0] } ?? []) : sampler.volumes
            ForEach(vols) { v in volumeCard(v) }
            HStack {
                Spacer()
                Button {
                    MonitorWindows.openMain(openWindow)
                } label: {
                    Label("Free up space with Dustbunny", systemImage: "sparkles")
                }
                .buttonStyle(BubbleButtonStyle())
                Spacer()
            }
            .padding(.top, 4)
        }
        .frame(minWidth: 440, minHeight: 360)
    }

    private var subtitle: String {
        // Same reading as the cards below, so the two never disagree.
        guard let s = sampler.volumes.first(where: \.isStartup) ?? sampler.startup else { return "Your disks" }
        return "\(MonitorFormat.bytes(s.free)) free on \(s.name)"
    }

    private func volumeCard(_ v: VolumeInfo) -> some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: v.path))
                        .resizable().frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(v.name).font(.rounded(15, .bold)).foregroundStyle(Theme.ink)
                            if v.isStartup { Pill(text: "Startup disk", color: Theme.mint) }
                            else if v.isInternal == false { Pill(text: "External", color: Theme.sky) }
                        }
                        Text([v.format, v.path == "/" ? nil : v.path].compactMap { $0 }.joined(separator: " · "))
                            .font(.rounded(11)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Text(MonitorFormat.percent(v.usedFraction) + " full").font(.rounded(13, .semibold))
                        .foregroundStyle(Theme.muted).monospacedDigit()
                }
                MeterBar(fraction: v.usedFraction,
                         colors: v.usedFraction > 0.9 ? [Theme.peach, Theme.pink] : [Theme.mint, Theme.sky], height: 12)
                HStack {
                    StatRow(label: "Used", value: MonitorFormat.bytes(v.total - v.free))
                    Divider().frame(height: 16)
                    StatRow(label: "Free", value: MonitorFormat.bytes(v.free))
                    Divider().frame(height: 16)
                    StatRow(label: "Size", value: MonitorFormat.bytes(v.total))
                }
            }
        }
    }
}
