import SwiftUI

/// The last hour, six hours or day of one measure: the whole Mac's line, the apps that used the most, and one
/// app's line over it when its row is clicked. Read from the usage history the recorder keeps.
struct UsageHistoryCard: View {
    let metric: UsageMetric
    var color: Color = Theme.sky

    enum Span: Double, CaseIterable, Identifiable {
        case hour = 3600, sixHours = 21_600, day = 86_400
        var id: Double { rawValue }
        var title: String {
            switch self {
            case .hour: "1 h"
            case .sixHours: "6 h"
            case .day: "24 h"
            }
        }
    }

    @AppStorage(UsageRecorder.enabledKey) private var recordsUsage = true
    @AppStorage("showMenuBarMonitor") private var showsMenuBar = true
    @State private var span: Span = .hour
    @State private var picked: String?
    private let model = UsageHistoryModel.shared
    private let cores = ProcessInfo.processInfo.processorCount
    static let listed = 8

    var body: some View {
        Card(padding: 14) {
            VStack(spacing: 8) {
                HStack {
                    SectionTitle(text: "History")
                    Picker("Range", selection: $span) {
                        ForEach(Span.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .disabled(!isOn)
                }
                if isOn { content } else { off }
            }
        }
    }

    private var isOn: Bool { recordsUsage && showsMenuBar }

    private var off: some View {
        Text(showsMenuBar
             ? "History is off. Turn on “Keep a day of usage history” in Settings to see what used the most over the day."
             : "History is kept while the menu bar monitor is on.")
            .font(.rounded(12)).foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var content: some View {
        let periods = UsageMath.periods(model.periods, since: Date().addingTimeInterval(-span.rawValue))
        let ranked = UsageMath.ranking(periods, metric)
        let shown = Array(ranked.prefix(Self.listed))
        let rest = UsageMath.other(total: UsageMath.total(periods, metric, cores: cores), listed: shown)
        let app = shown.first { $0.key == picked }
        HistoryChart(series: chartSeries(periods, app: app), percent: false, height: 120, label: { Self.axisLabel($0, metric) }, showTime: true,
                     emptyText: periods.isEmpty ? "The first reading comes a minute after Dustbunny starts."
                                                : emptyChartText,
                     breakAfter: 2.5 * UsageMath.bucket)
        if !shown.isEmpty {
            HStack {
                Text("Used the most").font(.rounded(12, .semibold)).foregroundStyle(Theme.muted)
                Spacer()
                Text(unit).font(.rounded(11)).foregroundStyle(Theme.muted)
            }
            .padding(.top, 4)
            let scale = max(shown.first?.value ?? 0, rest ?? 0, 1e-9)
            VStack(spacing: 2) {
                ForEach(shown) { a in appRow(a, scale: scale, picked: a.key == picked) }
                if let rest, rest > 0 {
                    otherRow(rest, scale: scale)
                }
            }
            Text(app == nil ? "Click an app to see its line." : "Click it again to hide its line.")
                .font(.rounded(11)).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        Text(footnote).font(.rounded(11)).foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func chartSeries(_ periods: [UsagePeriod], app: UsageMath.AppTotal?) -> [HistoryChart.Series] {
        let total = Self.onAxis(UsageMath.series(periods, metric, cores: cores), metric)
        var out: [HistoryChart.Series] = total.isEmpty ? [] : [.init(id: totalName, points: total, color: color)]
        if let app {
            out.append(.init(id: app.name, points: Self.onAxis(UsageMath.series(periods, metric, app: app.key, cores: cores), metric),
                             color: Theme.pink))
        }
        return out
    }

    private func appRow(_ a: UsageMath.AppTotal, scale: Double, picked isPicked: Bool) -> some View {
        Button {
            picked = isPicked ? nil : a.key
        } label: {
            HStack(spacing: 10) {
                icon(a.key).frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(a.name).font(.rounded(13, .medium)).foregroundStyle(Theme.ink)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        if let note = peakNote(a) {
                            Text(note).font(.rounded(11)).foregroundStyle(Theme.muted)
                        }
                        Text(value(a.value)).font(.rounded(13, .semibold)).foregroundStyle(Theme.ink).monospacedDigit()
                    }
                    MeterBar(fraction: a.value / scale, colors: isPicked ? [Theme.pink, Theme.pink] : [color.opacity(0.6), color],
                             height: 4)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(isPicked ? Theme.pink.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(a.key.hasPrefix("p:") ? a.name : a.key)
        .accessibilityLabel("\(a.name), \(value(a.value))")
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    private func otherRow(_ v: Double, scale: Double) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "ellipsis.circle.fill").font(.system(size: 15)).foregroundStyle(Theme.lavender)
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Everything else").font(.rounded(13, .medium)).foregroundStyle(Theme.muted)
                    Spacer(minLength: 8)
                    Text(value(v)).font(.rounded(13, .semibold)).foregroundStyle(Theme.muted).monospacedDigit()
                }
                MeterBar(fraction: v / scale, colors: [Theme.lavender.opacity(0.4), Theme.lavender.opacity(0.6)], height: 4)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .help(otherText)
    }

    @ViewBuilder private func icon(_ key: String) -> some View {
        if key.hasPrefix("/") {
            Image(nsImage: Self.appIcon(key)).resizable().interpolation(.high)
        } else {
            Image(systemName: "gearshape.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.lavender)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.lavender.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
    }

    /// Read once per app: the rows are drawn again on every reading.
    private static func appIcon(_ bundle: String) -> NSImage {
        if let icon = icons.object(forKey: bundle as NSString) { return icon }
        let icon = NSWorkspace.shared.icon(forFile: bundle)
        icons.setObject(icon, forKey: bundle as NSString)
        return icon
    }
    /// NSCache is thread-safe.
    private nonisolated(unsafe) static let icons = NSCache<NSString, NSImage>()

    // MARK: Words and numbers

    private var totalName: String {
        switch metric {
        case .cpu: "Whole Mac"
        case .memory: "In use"
        case .energy: "Battery draw"
        case .network: "Wi-Fi and wired"
        }
    }

    private var unit: String {
        switch metric {
        case .cpu: "average, % of one core"
        case .memory: "average"
        case .energy: "energy used"
        case .network: "sent and received"
        }
    }

    private var emptyChartText: String {
        metric == .energy ? "The Mac's own draw is measured only while on battery." : "Gathering a few readings…"
    }

    /// What "Everything else" is.
    private var otherText: String {
        switch metric {
        case .cpu, .network: "Apps and services too small to list"
        case .memory: "Apps and services too small to list, and memory macOS sets aside"
        case .energy: "macOS, other accounts and apps too small to list"
        }
    }

    private var footnote: String {
        switch metric {
        case .cpu:
            "One reading a minute, kept for a day. Apps count with their helpers."
        case .memory:
            "One reading a minute, every ten for macOS's own services, kept for a day. Apps count with their helpers."
        case .energy:
            "Your apps and what they started; the Mac's draw only while on battery. One reading a minute, kept for a day."
        case .network:
            "Wi-Fi and wired traffic, apps with their helpers. One reading a minute, kept for a day."
        }
    }

    func value(_ v: Double) -> String { Self.value(v, metric) }

    static func value(_ v: Double, _ metric: UsageMetric) -> String {
        switch metric {
        case .cpu: return String(format: v >= 10 ? "%.0f%%" : "%.1f%%", v)
        case .memory: return MonitorFormat.memory(Int64(max(0, v)))
        case .network: return MonitorFormat.bytes(Int64(max(0, v)))
        case .energy:
            let wh = v / 3600
            if wh > 0, wh < 0.01 { return "< " + String(format: "%.2f Wh", 0.01) }
            return wh >= 10 ? String(format: "%.0f Wh", wh) : wh >= 0.1 ? String(format: "%.1f Wh", wh)
                : String(format: "%.2f Wh", wh)
        }
    }

    private func peakNote(_ a: UsageMath.AppTotal) -> String? {
        switch metric {
        case .cpu: a.peak > a.value + 0.5 ? "up to " + value(a.peak) : nil
        case .memory: a.peak > a.value * 1.05 ? "up to " + value(a.peak) : nil
        case .energy, .network: nil
        }
    }

    /// Memory is drawn in GB of 1,024s, so the axis gets round numbers of them.
    static func onAxis(_ points: [HistoryPoint], _ metric: UsageMetric) -> [HistoryPoint] {
        guard metric == .memory else { return points }
        return points.map { HistoryPoint(date: $0.date, value: $0.value / Double(1 << 30)) }
    }

    /// `v` as `onAxis` gives it.
    static func axisLabel(_ v: Double, _ metric: UsageMetric) -> String {
        switch metric {
        case .cpu: "\(Int(v.rounded()))%"
        case .memory: String(format: "%g GB", v)
        case .energy: v >= 10 ? String(format: "%.0f W", v) : String(format: "%.1f W", v)
        case .network: MonitorFormat.rate(v)
        }
    }
}
