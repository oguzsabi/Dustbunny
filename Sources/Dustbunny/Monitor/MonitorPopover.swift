import SwiftUI
import AppKit

/// The menu bar window: Dusty with a one-line verdict, then a card per area.
struct MonitorPopover: View {
    @Environment(\.openWindow) private var openWindow
    @AppStorage(MenuBarMetric.storageKey) private var menuBarMetric = MenuBarMetric.freeSpace
    private let sampler = MonitorSampler.shared

    private var open: OpenMonitorWindow { OpenMonitorWindow(openWindow: openWindow) }

    var body: some View {
        VStack(spacing: 12) {
            header
            storageCard
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    memoryCard
                    cpuCard
                }
                if sampler.hasBattery {
                    GridRow {
                        batteryCard
                        networkCard
                    }
                } else {
                    GridRow {
                        networkCard.gridCellColumns(2)
                    }
                }
            }
            footer
        }
        .padding(14)
        .frame(width: 372)
        .background {
            LinearGradient(colors: [Theme.bgTop, Theme.bgBottom], startPoint: .top, endPoint: .bottom)
                .overlay(alignment: .topLeading) {
                    Circle().fill(Theme.lavender.opacity(0.18)).frame(width: 220).blur(radius: 60).offset(x: -80, y: -90)
                }
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(Theme.pink.opacity(0.14)).frame(width: 200).blur(radius: 60).offset(x: 70, y: 60)
                }
                .clipped()
        }
        .background(MonitorVisibility(token: "popover"))
        .onAppear {
            sampler.refreshStartupVolume()
            sampler.refresh()
        }
    }

    // MARK: Header

    private var header: some View {
        let s = sampler.summary
        return HStack(spacing: 10) {
            DustBunny(mood: mood(s.level), size: 46, animated: true)
                .frame(width: 56, height: 58)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.title).font(.rounded(17, .bold)).foregroundStyle(Theme.ink)
                Text(s.subtitle).font(.rounded(12)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private func mood(_ level: HealthLevel) -> DustBunny.Mood {
        switch level {
        case .good: return .happy
        case .busy, .attention: return .busy
        case .lowBattery: return .sleepy
        }
    }

    // MARK: Cards

    private var storageCard: some View {
        MiniCard(title: "Storage", symbol: "internaldrive.fill", color: Theme.mint) {
            open(MonitorWindowID.storage)
        } content: {
            if let s = sampler.startup {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(MonitorFormat.bytes(s.free)) free").font(.rounded(17, .bold)).foregroundStyle(Theme.ink)
                    Spacer()
                    Text("of \(MonitorFormat.bytes(s.total))").font(.rounded(12)).foregroundStyle(Theme.muted)
                }
                MeterBar(fraction: s.usedFraction,
                         colors: s.usedFraction > 0.9 ? [Theme.peach, Theme.pink] : [Theme.mint, Theme.sky])
            } else {
                placeholder
            }
        }
    }

    private var memoryCard: some View {
        MiniCard(title: "Memory", symbol: "memorychip.fill", color: Theme.lavender) {
            open(MonitorWindowID.memory)
        } content: {
            if let m = sampler.memory {
                HStack(alignment: .firstTextBaseline) {
                    BigValue(text: MonitorFormat.percent(m.usedFraction))
                    Spacer(minLength: 2)
                    Pill(text: m.pressure.title, color: MonitorTheme.color(m.pressure))
                }
                Text("\(MonitorFormat.bytes(m.used)) of \(MonitorFormat.bytes(m.total))").font(.rounded(11)).foregroundStyle(Theme.muted)
                MeterBar(fraction: m.usedFraction, colors: [MonitorTheme.color(m.pressure).opacity(0.7), MonitorTheme.color(m.pressure)], height: 6)
            } else {
                placeholder
            }
        }
    }

    private var cpuCard: some View {
        MiniCard(title: "Processor", symbol: "cpu.fill", color: Theme.sky) {
            open(MonitorWindowID.cpu)
        } content: {
            if let load = sampler.cpu?.load {
                HStack(alignment: .firstTextBaseline) {
                    BigValue(text: MonitorFormat.percent(load.total))
                    Spacer(minLength: 2)
                    if let t = sampler.temperatures.cpuAverage {
                        Pill(text: MonitorFormat.temp(t), color: MonitorTheme.tempColor(sampler.temperatures.cpuMax ?? t))
                    }
                }
                Text("busy").font(.rounded(11)).foregroundStyle(Theme.muted)
                HistoryChart(series: [.init(id: "Load", points: sampler.cpuHistory, color: Theme.sky)],
                             height: 22, showAxis: false)
            } else {
                placeholder
            }
        }
    }

    private var batteryCard: some View {
        MiniCard(title: "Battery", symbol: "battery.100percent", color: Theme.butter) {
            open(MonitorWindowID.battery)
        } content: {
            if let b = sampler.battery {
                HStack(alignment: .firstTextBaseline) {
                    BigValue(text: "\(b.percent)%")
                    Spacer(minLength: 2)
                    if b.state == .charging || b.state == .charged || b.state == .pluggedIn {
                        Image(systemName: b.state == .charging ? "bolt.fill" : "powerplug.fill")
                            .font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.butter)
                    }
                }
                Text(batteryLine(b)).font(.rounded(11)).foregroundStyle(Theme.muted).lineLimit(1)
                MeterBar(fraction: Double(b.percent) / 100,
                         colors: [MonitorTheme.batteryColor(b).opacity(0.7), MonitorTheme.batteryColor(b)], height: 6)
            } else {
                placeholder
            }
        }
    }

    private func batteryLine(_ b: BatterySnapshot) -> String {
        switch b.state {
        case .onBattery:
            return b.minutesRemaining.map { "\(MonitorMath.hoursMinutes($0)) left" } ?? "On battery"
        case .charging:
            return b.minutesRemaining.map { "Full in \(MonitorMath.hoursMinutes($0))" } ?? "Charging"
        case .charged: return "Fully charged"
        case .pluggedIn: return "Plugged in"
        }
    }

    private var networkCard: some View {
        MiniCard(title: "Network", symbol: "wifi", color: Theme.peach) {
            open(MonitorWindowID.network)
        } content: {
            if let n = sampler.network {
                VStack(alignment: .leading, spacing: 3) {
                    Label(MonitorFormat.rate(n.downRate), systemImage: "arrow.down")
                        .font(.rounded(14, .bold)).foregroundStyle(Theme.ink)
                    Label(MonitorFormat.rate(n.upRate), systemImage: "arrow.up")
                        .font(.rounded(12, .semibold)).foregroundStyle(Theme.muted)
                }
                .labelStyle(TightLabelStyle())
                .monospacedDigit()
                Text(networkLine(n)).font(.rounded(11)).foregroundStyle(Theme.muted).lineLimit(1)
            } else {
                placeholder
            }
        }
    }

    private func networkLine(_ n: NetworkSnapshot) -> String {
        if n.kind == .wifi, let rssi = n.wifi?.rssi {
            return "Wi-Fi · \(MonitorMath.signalQuality(rssi: rssi)) signal"
        }
        return n.kind.title
    }

    private var placeholder: some View {
        Text("Measuring…").font(.rounded(12)).foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                MonitorWindows.openMain(openWindow)
            } label: {
                Label("Open Dustbunny", systemImage: "sparkles")
            }
            .buttonStyle(SoftButtonStyle(tint: Theme.pink))

            Spacer()

            Menu {
                Picker("Next to the bunny", selection: $menuBarMetric) {
                    ForEach(MenuBarMetric.choices(hasBattery: sampler.hasBattery)) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(Theme.muted)

            Button {
                NSApp.terminate(nil)
            } label: {
                Label("Quit", systemImage: "power")
            }
            .buttonStyle(SoftButtonStyle(tint: Theme.muted))
        }
    }
}

/// A compact tappable card for the menu bar window.
struct MiniCard<Content: View>: View {
    let title: String
    let symbol: String
    let color: Color
    let action: () -> Void
    @ViewBuilder var content: Content

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    IconBlob(symbol: symbol, color: color, size: 22)
                    Text(title).font(.rounded(12, .bold)).foregroundStyle(Theme.ink)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.muted.opacity(hovering ? 0.9 : 0.4))
                }
                content
            }
            .padding(11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(hovering ? color.opacity(0.5) : Theme.cardLine))
            .shadow(color: Theme.lavender.opacity(0.08), radius: 8, y: 4)
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .accessibilityHint("Opens \(title) details")
    }
}

struct BigValue: View {
    let text: String
    var body: some View {
        Text(text).font(.rounded(22, .heavy)).foregroundStyle(Theme.ink)
            .monospacedDigit()
            .contentTransition(.numericText())
    }
}

struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 10, weight: .bold))
            configuration.title
        }
    }
}
