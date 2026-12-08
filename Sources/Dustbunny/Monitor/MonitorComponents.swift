import SwiftUI
import AppKit
import Charts
import DustbunnyCore

// MARK: - Window ids and opening

enum MonitorWindowID {
    static let memory = "monitor-memory"
    static let cpu = "monitor-cpu"
    static let battery = "monitor-battery"
    static let network = "monitor-network"
    static let storage = "monitor-storage"

    static let all: Set<String> = [memory, cpu, battery, network, storage]
}

@MainActor
enum MonitorWindows {
    /// Id of the main `WindowGroup`, for `openWindow`.
    static let mainWindowID = "main"

    /// Kept from the main window so the app delegate, which has no SwiftUI environment, can open it.
    static var opener: OpenWindowAction?

    /// Brings the main Dustbunny window forward:
    /// 1. an open (or minimized) main window, titled "Dustbunny" and not a monitor, menu bar or
    ///    Settings window, is brought forward;
    /// 2. otherwise a closed main window that AppKit still holds (SwiftUI keeps it, content and all,
    ///    after the user closes it) is shown again;
    /// 3. otherwise `openWindow(id: "main")`.
    ///    (`newWindowForTab:` isn't an option: SwiftUI's New Window item uses a private callback and
    ///    the app replaces File > New anyway.)
    static func openMain(_ openWindow: OpenWindowAction) {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { isMainWindow($0, includeClosed: false) })
            ?? NSApp.windows.first(where: { isMainWindow($0, includeClosed: true) }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        openWindow(id: mainWindowID)
    }

    static func isMainWindow(_ window: NSWindow, includeClosed: Bool) -> Bool {
        guard !(window is NSPanel) else { return false }
        // A closed SwiftUI window reports canBecomeMain == false until it is shown again.
        guard includeClosed || (window.canBecomeMain && (window.isVisible || window.isMiniaturized)) else { return false }
        let id = window.identifier?.rawValue ?? ""
        if MonitorWindowID.all.contains(where: { id.contains($0) }) { return false }
        if id.localizedCaseInsensitiveContains("settings") { return false }
        return window.title == "Dustbunny"
    }
}

/// `openWindow` for a monitor window, then bring the app forward so the window isn't hidden behind others.
struct OpenMonitorWindow {
    let openWindow: OpenWindowAction
    @MainActor func callAsFunction(_ id: String) {
        openWindow(id: id)
        NSApp.activate()
    }
}

// MARK: - Look

/// Calm by default. Orange means worth a look; red only for what needs action now (an almost empty battery,
/// critical memory pressure, a part close to its limit). No yellow: it reads as a warning.
enum MonitorTheme {
    static let danger = Color(hex: 0xFF5D73)

    static func color(_ pressure: MemoryPressure) -> Color {
        switch pressure {
        case .normal: return Theme.mint
        case .warning: return Theme.peach
        case .critical: return danger
        }
    }

    static func loadColor(_ fraction: Double) -> Color {
        fraction >= 0.85 ? Theme.peach : Theme.sky
    }

    /// The used-space bar: calm until the disk is 90% full.
    static func storageColors(_ used: Double) -> [Color] {
        used > 0.9 ? [Theme.peach, Theme.pink] : [Theme.mint, Theme.sky]
    }

    static func batteryColor(_ b: BatterySnapshot) -> Color {
        if b.state != .onBattery { return Theme.mint }
        return b.percent <= 10 ? danger : b.percent <= 20 ? Theme.peach : Theme.mint
    }

    static func tempColor(_ c: Double) -> Color {
        c >= 95 ? danger : c >= 80 ? Theme.peach : Theme.mint
    }
}

enum MonitorFormat {
    static func bytes<T: BinaryInteger>(_ b: T) -> String { Bytes.format(b) }

    /// Short form for the menu bar: "207 GB", "9.5 GB".
    static func compactBytes(_ b: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useMB, .useGB, .useTB]
        f.zeroPadsFractionDigits = false
        let gb = Double(b) / 1_000_000_000
        if gb >= 100 && gb < 1000 { return "\(Int(gb.rounded())) GB" }
        return f.string(fromByteCount: b)
    }

    static func rate(_ bytesPerSecond: Double?) -> String {
        guard let r = bytesPerSecond else { return "–" }
        if r < 1000 { return "\(Int(r)) B/s" }
        return Bytes.format(Int64(r)) + "/s"
    }

    static func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }

    static func temp(_ c: Double) -> String { "\(Int(c.rounded()))°C" }
}

// MARK: - Building blocks

struct MeterBar: View {
    let fraction: Double
    var colors: [Color] = [Theme.mint, Theme.sky]
    var height: CGFloat = 8

    /// What is drawn. It starts at zero, so the bar fills from the left each time it appears.
    @State private var shown: Double = 0

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.wash)
                let f = min(1, max(0, shown))
                Capsule()
                    .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                    // Only the width animates. Animating the whole bar also moved it while its
                    // window was still being placed, so it flew in from the menu bar.
                    .animation(.easeOut(duration: 0.6)) { $0.frame(width: f > 0 ? max(height, g.size.width * f) : 0) }
            }
        }
        .frame(height: height)
        .onAppear {
            shown = 0
            // Next turn of the run loop, once the empty bar has been drawn.
            DispatchQueue.main.async { shown = fraction }
        }
        .onChange(of: fraction) { _, new in shown = new }
        .onDisappear { shown = 0 }
    }
}

/// A segmented bar, e.g. app / wired / compressed memory.
struct StackedBar: View {
    struct Segment: Identifiable {
        let id: String
        let value: Double
        let color: Color
    }
    let segments: [Segment]
    let total: Double
    var height: CGFloat = 14

    var body: some View {
        GeometryReader { g in
            HStack(spacing: 2) {
                ForEach(segments) { s in
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(s.color)
                        .frame(width: total > 0 ? max(0, g.size.width * s.value / total - 2) : 0)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.wash, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .frame(height: height)
    }
}

struct StatRow: View {
    let label: String
    let value: String
    var dot: Color?
    var note: String?

    var body: some View {
        HStack(spacing: 8) {
            if let dot { Circle().fill(dot).frame(width: 9, height: 9) }
            Text(label).font(.rounded(13)).foregroundStyle(Theme.muted)
            Spacer(minLength: 8)
            if let note { Text(note).font(.rounded(11, .medium)).foregroundStyle(Theme.muted.opacity(0.8)) }
            Text(value).font(.rounded(13, .semibold)).foregroundStyle(Theme.ink).monospacedDigit()
        }
    }
}

struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text).font(.rounded(15, .bold)).foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A rounded line-and-area chart of recent samples (values 0...1 unless `maxValue` is set).
struct HistoryChart: View {
    struct Series: Identifiable {
        let id: String
        let points: [HistoryPoint]
        let color: Color
    }
    let series: [Series]
    var percent = true
    var height: CGFloat = 130
    var showAxis = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if series.count > 1 {
                HStack(spacing: 14) {
                    ForEach(series) { s in
                        HStack(spacing: 5) {
                            Circle().fill(s.color).frame(width: 8, height: 8)
                            Text(s.id).font(.rounded(11, .medium)).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
            chart
        }
    }

    private var chart: some View {
        Chart {
            ForEach(series) { s in
                ForEach(s.points) { p in
                    AreaMark(x: .value("Time", p.date), y: .value("Value", p.value),
                             series: .value("Series", s.id), stacking: .unstacked)
                        .foregroundStyle(LinearGradient(colors: [s.color.opacity(0.3), s.color.opacity(0.02)],
                                                        startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.catmullRom)
                    LineMark(x: .value("Time", p.date), y: .value("Value", p.value), series: .value("Series", s.id))
                        .foregroundStyle(s.color)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        .interpolationMethod(.catmullRom)
                }
            }
        }
        .chartXAxis(.hidden)
        .chartYScale(domain: percent ? 0...1 : 0...max(1, maxValue))
        .chartYAxis {
            if showAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3])).foregroundStyle(Theme.cardLine)
                    AxisValueLabel {
                        if let d = v.as(Double.self) {
                            Text(percent ? MonitorFormat.percent(d) : MonitorFormat.rate(d))
                                .font(.rounded(10)).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
        }
        .frame(height: height)
        .overlay {
            if height > 40, series.allSatisfy({ $0.points.count < 2 }) {
                Text("Gathering a few samples…").font(.rounded(12)).foregroundStyle(Theme.muted)
            }
        }
    }

    private var maxValue: Double {
        series.flatMap(\.points).map(\.value).max() ?? 1
    }
}

/// Header + backdrop shell used by every detail window.
struct DetailScaffold<Content: View>: View {
    let title: String
    let subtitle: String
    let symbol: String
    let color: Color
    var token: String
    var features: MonitorSampler.Features = []
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            Backdrop()
            ScrollView {
                VStack(spacing: 16) {
                    HStack(spacing: 14) {
                        IconBlob(symbol: symbol, color: color, size: 46)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.rounded(24, .bold)).foregroundStyle(Theme.ink)
                            Text(subtitle).font(.rounded(13)).foregroundStyle(Theme.muted)
                                .contentTransition(.numericText())
                        }
                        Spacer()
                    }
                    content
                }
                .padding(.horizontal, 24)
                .padding(.top, 34)
                .padding(.bottom, 24)
            }
        }
        .background(MonitorVisibility(token: token, features: features))
        .onAppear { MonitorSampler.shared.refresh() }
    }
}

// MARK: - Top processes

/// Rows of the busiest processes. GUI apps of the current user get a Quit button (graceful
/// `NSRunningApplication.terminate()`, after a confirmation).
struct TopProcessList: View {
    enum Metric { case cpu, memory }

    let processes: [ProcessSample]
    let metric: Metric
    var limit = 10

    @State private var pendingQuit: QuitTarget?

    struct QuitTarget: Identifiable {
        let id: Int32
        let name: String
        let app: NSRunningApplication
        /// Destructive: macOS gives such a button no Return key, so a stray Return can't quit an app.
        static let quitRole: ButtonRole = .destructive
    }

    var body: some View {
        Card(padding: 14) {
            VStack(spacing: 4) {
                HStack {
                    SectionTitle(text: metric == .cpu ? "Busiest right now" : "Using the most memory")
                    if !processes.isEmpty {
                        Text(metric == .cpu ? "% of one core" : "Real memory")
                            .font(.rounded(11)).foregroundStyle(Theme.muted)
                    }
                }
                .padding(.bottom, 6)
                if rows.isEmpty {
                    Text("Looking around…").font(.rounded(13)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }
                ForEach(rows) { p in
                    row(p)
                    if p.id != rows.last?.id { Divider().overlay(Theme.cardLine) }
                }
            }
        }
        .confirmationDialog("Quit \(pendingQuit?.name ?? "")?", isPresented: Binding(
            get: { pendingQuit != nil }, set: { if !$0 { pendingQuit = nil } }), presenting: pendingQuit) { t in
            // Destructive, so Return doesn't quit an app by accident.
            Button("Quit \(t.name)", role: QuitTarget.quitRole) { _ = t.app.terminate() }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The app is asked to quit normally, so it can ask you to save your work first.")
        }
    }

    private var rows: [ProcessSample] {
        let sorted = metric == .cpu ? processes.sorted { $0.cpu > $1.cpu } : processes.sorted { $0.rssBytes > $1.rssBytes }
        return Array(sorted.prefix(limit))
    }

    private func row(_ p: ProcessSample) -> some View {
        let app = NSRunningApplication(processIdentifier: p.pid)
        let quittable = app.map { $0.activationPolicy == .regular && p.uid == getuid() && p.pid != getpid() } ?? false
        let name = app?.localizedName ?? p.name
        return HStack(spacing: 10) {
            Group {
                if let icon = app?.icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: p.uid == 0 ? "gearshape.2.fill" : "gearshape.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.lavender)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Theme.lavender.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .frame(width: 24, height: 24)
            Text(name).font(.rounded(13, .medium)).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
            if p.uid == 0 { Pill(text: "system", color: Theme.muted) }
            Spacer(minLength: 8)
            Text(metric == .cpu ? String(format: "%.1f%%", p.cpu) : MonitorFormat.bytes(p.rssBytes))
                .font(.rounded(13, .semibold)).foregroundStyle(Theme.ink).monospacedDigit()
            if quittable, let app {
                Button("Quit") { pendingQuit = QuitTarget(id: p.pid, name: name, app: app) }
                    .buttonStyle(SoftButtonStyle(tint: Theme.pink))
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }
}
