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
    private static var raising = false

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

    /// Brings the main window forward for a request from another app ("Uninstall with Dustbunny" in Finder). That app
    /// is in front, so macOS may not let Dustbunny come forward by itself, and when the request started Dustbunny
    /// there may be no window yet, nor an `opener` with the menu bar icon hidden. Then macOS is asked to open
    /// Dustbunny, as a double-click would. Once at a time: two requests close together would open two windows.
    static func raiseMain() async {
        guard !raising else { return }
        raising = true
        defer { raising = false }
        func has(_ closedToo: Bool) -> Bool { NSApp.windows.contains { isMainWindow($0, includeClosed: closedToo) } }
        // Just started: SwiftUI may be about to open the window itself, and a second one must not join it.
        if !has(true) { try? await Task.sleep(for: .milliseconds(500)) }
        if let opener {
            openMain(opener)
            // A new window takes a moment; asking again before it's there would open another.
            for _ in 0..<20 where !has(false) { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard !(has(false) && NSApp.isActive), Bundle.main.bundleURL.pathExtension == "app" else { return }
        _ = try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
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
        // Content first, so the window never shows up empty.
        MonitorWindowGate.shared.opening(id)
        openWindow(id: id)
        NSApp.activate()
        MonitorWindowPlacement.keepClear(id)
    }
}

/// The menu bar window floats above every other window, so a monitor window opened from one of its cards
/// must not sit under it, wherever the menu bar item is.
@MainActor
enum MonitorWindowPlacement {
    /// Space kept between the two windows.
    nonisolated static let gap: CGFloat = 8

    /// The menu bar window, kept by `MenuBarPanelReader`.
    static weak var panel: NSWindow?

    /// Moves the monitor window `id` out from under the menu bar window once it shows. The window may not
    /// exist yet right after `openWindow`, so it's looked for again for a short while. If it can't fit
    /// beside or below the menu bar window, that one closes instead.
    static func keepClear(_ id: String, tries: Int = 25) {
        guard let panel, panel.isVisible, let screen = panel.screen else { return }
        guard let window = NSApp.windows.first(where: { !($0 is NSPanel) && ($0.identifier?.rawValue ?? "").contains(id) }),
              window.isVisible else {
            if tries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { keepClear(id, tries: tries - 1) }
            }
            return
        }
        let now = window.frame
        if let clear = frame(now, clearOf: panel.frame, on: screen.visibleFrame) {
            if clear != now { window.setFrame(clear, display: true) }
        } else {
            panel.orderOut(nil)
        }
    }

    /// Where a window of frame `window` goes so no part of it is under `panel`, on a screen whose usable area
    /// is `screen` (AppKit coordinates, y up). A window already clear of the panel stays where it is. Otherwise
    /// it goes beside the panel, top edges level, on the side with more room, else the other side, else below
    /// it. Nil when none of those fits on the screen.
    nonisolated static func frame(_ window: CGRect, clearOf panel: CGRect, on screen: CGRect) -> CGRect? {
        let keepOut = panel.insetBy(dx: -gap, dy: -gap)
        if !window.intersects(keepOut) { return window }
        let size = CGSize(width: window.width, height: min(window.height, screen.height))
        let top = min(panel.maxY, screen.maxY)
        let y = max(screen.minY, top - size.height)
        let left = CGRect(origin: CGPoint(x: keepOut.minX - size.width, y: y), size: size)
        let right = CGRect(origin: CGPoint(x: keepOut.maxX, y: y), size: size)
        let leftFirst = keepOut.minX - screen.minX >= screen.maxX - keepOut.maxX
        let x = min(max(panel.midX - size.width / 2, screen.minX), screen.maxX - size.width)
        let below = CGRect(origin: CGPoint(x: x, y: keepOut.minY - size.height), size: size)
        return (leftFirst ? [left, right, below] : [right, left, below]).first { screen.contains($0) }
    }
}

/// Hands the menu bar window to `MonitorWindowPlacement`.
struct MenuBarPanelReader: NSViewRepresentable {
    func makeNSView(context: Context) -> ReaderView { ReaderView() }
    func updateNSView(_ view: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                MonitorWindowPlacement.panel = window
                // The menu bar window opening takes the leftovers note's place under the icon.
                LeftoverAlert.dismiss()
            }
        }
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

    static func heatColor(_ heat: ProcessInfo.ThermalState) -> Color {
        switch heat {
        case .nominal: Theme.mint
        case .fair: Theme.peach
        case .serious, .critical: danger
        @unknown default: Theme.peach
        }
    }
}

enum MonitorFormat {
    static func bytes<T: BinaryInteger>(_ b: T) -> String { Bytes.format(b) }

    /// An amount of memory. macOS counts memory in 1,024s and disks in 1,000s, so a Mac sold with 24 GB says 24 GB.
    static func memory<T: BinaryInteger>(_ b: T) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .memory
        f.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        return f.string(fromByteCount: Int64(clamping: b))
    }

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
    static func temp(_ cpu: CPUHeat) -> String {
        switch cpu {
        case .degrees(let c): temp(c)
        case .under40: "Under 40°C"
        }
    }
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
    /// How the values are written on the axis, when neither a share nor a rate.
    var label: ((Double) -> String)?
    /// Times under the chart, for the longer history.
    var showTime = false
    var emptyText = "Gathering a few samples…"
    /// Points further apart than this aren't joined (the Mac slept, or Dustbunny wasn't running).
    var breakAfter: TimeInterval?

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
                let parts = Self.segments(s.points, breakAfter: breakAfter)
                ForEach(s.points) { p in
                    let part = "\(s.id)#\(parts[p.date] ?? 0)"
                    AreaMark(x: .value("Time", p.date), y: .value("Value", p.value),
                             series: .value("Series", part), stacking: .unstacked)
                        .foregroundStyle(LinearGradient(colors: [s.color.opacity(0.3), s.color.opacity(0.02)],
                                                        startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.catmullRom)
                    LineMark(x: .value("Time", p.date), y: .value("Value", p.value), series: .value("Series", part))
                        .foregroundStyle(s.color)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        .interpolationMethod(.catmullRom)
                }
            }
        }
        .chartXAxis {
            if showTime {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: .dateTime.hour().minute()).font(.rounded(10)).foregroundStyle(Theme.muted)
                }
            }
        }
        .chartYScale(domain: percent ? 0...1 : 0...max(1, maxValue))
        .chartYAxis {
            if showAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3])).foregroundStyle(Theme.cardLine)
                    AxisValueLabel {
                        if let d = v.as(Double.self) {
                            Text(label?(d) ?? (percent ? MonitorFormat.percent(d) : MonitorFormat.rate(d)))
                                .font(.rounded(10)).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
        }
        .frame(height: height)
        .overlay {
            if height > 40, series.allSatisfy({ $0.points.count < 2 }) {
                Text(emptyText).font(.rounded(12)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            }
        }
    }

    /// Which stretch each point belongs to: a new one starts after a gap longer than `breakAfter`.
    static func segments(_ points: [HistoryPoint], breakAfter: TimeInterval?) -> [Date: Int] {
        var out: [Date: Int] = [:]
        var part = 0
        var last: Date?
        for p in points.sorted(by: { $0.date < $1.date }) {
            if let breakAfter, let last, p.date.timeIntervalSince(last) > breakAfter { part += 1 }
            out[p.date] = part
            last = p.date
        }
        return out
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

/// Rows of the busiest processes, each labelled with where it comes from (`ProcessOrigin`). A row that can be
/// quit has a Quit button, after a confirmation; `QuitAction` says what it does. The energy list puts each app
/// together with its helpers.
struct TopProcessList: View {
    enum Metric { case cpu, memory, energy, network }

    let processes: [ProcessSample]
    let metric: Metric
    var limit = 10

    @State private var pendingQuit: QuitTarget?
    /// The rows as they were when Freeze was pressed: their order and set stay while figures keep updating.
    @State private var frozen: [Row]?

    struct QuitTarget: Identifiable {
        var id: String { title }
        let title: String
        let button: String
        let message: String
        let action: QuitAction
        /// The app to ask, for `.app` and `.ownerApp`, as it was when the row was shown.
        var app: NSRunningApplication?
        /// Destructive: macOS gives such a button no Return key, so a stray Return can't quit an app.
        static let quitRole: ButtonRole = .destructive
    }

    struct Row: Identifiable {
        let id: String
        let name: String
        let value: String
        let note: String?
        let path: String?
        let icon: NSImage?
        let systemIcon: Bool
        let quit: QuitTarget?
        var ended = false

        /// The same process (or app) across updates: a process ID reused by another program is another row. An
        /// app's group is its bundle, whichever of its processes leads it.
        var key: String { id.hasPrefix("/") ? id : "\(id)|\(path ?? name)" }

        /// A frozen row whose process is gone: kept in its place, with no figure and no Quit.
        var endedCopy: Row {
            Row(id: id, name: name, value: "Ended", note: "No longer running", path: path, icon: icon,
                systemIcon: systemIcon, quit: nil, ended: true)
        }
    }

    /// While frozen, each frozen row shows its live figures, or ends; the order never changes.
    static func frozenRows(_ frozen: [Row], live: [Row]) -> [Row] {
        var byKey: [String: Row] = [:]
        for r in live where byKey[r.key] == nil { byKey[r.key] = r }
        return frozen.map { byKey[$0.key] ?? $0.endedCopy }
    }

    /// Watts are measured for this account's processes on Macs that report them (Apple silicon). Where none
    /// is above zero the Mac doesn't measure, and the energy list shows processor use instead.
    enum EnergyReading { case waiting, watts, processorOnly }

    static func energyReading(_ processes: [ProcessSample]) -> EnergyReading {
        if processes.contains(where: { ($0.energyWatts ?? 0) > 0 }) { return .watts }
        return processes.contains(where: { $0.energyWatts != nil }) ? .processorOnly : .waiting
    }

    var body: some View {
        let lookup = Lookup(processes: processes)
        let reading = Self.energyReading(processes)
        let shown = rows(lookup, reading: reading)
        Card(padding: 14) {
            VStack(spacing: 4) {
                HStack {
                    SectionTitle(text: title(reading))
                    if !shown.isEmpty {
                        Text(unit(reading)).font(.rounded(11)).foregroundStyle(Theme.muted)
                    }
                    if !shown.isEmpty || frozen != nil {
                        Button {
                            frozen = frozen == nil ? shown : nil
                        } label: {
                            Label(frozen == nil ? "Freeze" : "Unfreeze", systemImage: frozen == nil ? "snowflake" : "play.fill")
                        }
                        .buttonStyle(SoftButtonStyle(tint: frozen == nil ? Theme.sky : Theme.mint))
                        .controlSize(.small)
                        .help(frozen == nil ? "Keep these rows in place while their figures update" : "Sort by the figures again")
                    }
                }
                .padding(.bottom, 6)
                if shown.isEmpty {
                    Text(emptyText).font(.rounded(13)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }
                ForEach(shown) { r in
                    row(r)
                    if r.id != shown.last?.id { Divider().overlay(Theme.cardLine) }
                }
                if metric == .network, !shown.isEmpty {
                    Text("Wi-Fi and wired traffic, apps with their helpers. Traffic inside this Mac isn't counted.")
                        .font(.rounded(11)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if metric == .energy, !shown.isEmpty {
                    Text(reading == .processorOnly
                         ? "This Mac doesn't measure energy for each app, so this shows processor use, the biggest drain."
                         : "Your apps and what they started. macOS doesn't share what its own services use.")
                        .font(.rounded(11)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .confirmationDialog(pendingQuit?.title ?? "", isPresented: Binding(
            get: { pendingQuit != nil }, set: { if !$0 { pendingQuit = nil } }), presenting: pendingQuit) { t in
            // Destructive, so Return doesn't quit anything by accident.
            Button(t.button, role: QuitTarget.quitRole) { _ = ProcessQuitter.quit(t.action, app: t.app) }
            Button("Cancel", role: .cancel) {}
        } message: { t in
            Text(t.message)
        }
    }

    private var emptyText: String {
        switch metric {
        case .energy: return "Measuring…"
        case .network: return processes.contains { $0.netDown != nil } ? "Nothing is using the network right now." : "Measuring…"
        case .cpu, .memory: return "Looking around…"
        }
    }

    private func title(_ reading: EnergyReading) -> String {
        switch metric {
        case .network: "Using the network most"
        case .cpu: "Busiest right now"
        case .memory: "Using the most memory"
        case .energy: reading == .processorOnly ? "Busiest apps" : "Using the most energy"
        }
    }

    private func unit(_ reading: EnergyReading) -> String {
        switch metric {
        case .network: "Down · up now"
        case .cpu: "% of one core"
        case .memory: "Memory now"
        case .energy: reading == .processorOnly ? "% of one core" : "Watts right now"
        }
    }

    // MARK: Rows

    private func rows(_ lookup: Lookup, reading: EnergyReading) -> [Row] {
        guard let frozen else { return liveRows(lookup, reading: reading, only: nil) }
        return Self.frozenRows(frozen, live: liveRows(lookup, reading: reading, only: Set(frozen.map(\.id))))
    }

    /// The top rows, or with `only` the rows with those IDs, in any order (for a frozen list).
    private func liveRows(_ lookup: Lookup, reading: EnergyReading, only: Set<String>?) -> [Row] {
        func pick<T>(_ items: [T], id: (T) -> String, by greater: (T, T) -> Bool) -> [T] {
            if let only { return items.filter { only.contains(id($0)) } }
            return Array(items.sorted(by: greater).prefix(limit))
        }
        switch metric {
        case .cpu:
            return pick(processes, id: { "\($0.pid)" }, by: { $0.cpu > $1.cpu })
                .map { processRow($0, lookup, value: String(format: "%.1f%%", $0.cpu)) }
        case .memory:
            return pick(processes.filter { $0.memory != nil }, id: { "\($0.pid)" }, by: { $0.memory ?? 0 > $1.memory ?? 0 })
                .map { processRow($0, lookup, value: MonitorFormat.memory($0.memory ?? 0)) }
        case .energy:
            guard reading != .waiting else { return [] }
            let measured = processes.filter { $0.energyWatts != nil }
            let groups = ProcessGroup.byApp(measured) { ProcessOrigin.of($0, in: lookup.context) }
            let watts = reading == .watts
            return pick(groups, id: \.id, by: { watts ? $0.energyWatts > $1.energyWatts : $0.cpu > $1.cpu }).map { g in
                groupRow(g, lookup, value: watts ? Self.watts(g.energyWatts) : String(format: "%.1f%%", g.cpu))
            }
        case .network:
            let measured = processes.filter { $0.netDown != nil }
            var groups = ProcessGroup.byApp(measured) { ProcessOrigin.of($0, in: lookup.context) }
            if only == nil { groups = groups.filter { $0.netDown + $0.netUp > 0 } }
            return pick(groups, id: \.id, by: { $0.netDown + $0.netUp > $1.netDown + $1.netUp }).map { g in
                groupRow(g, lookup, value: Self.traffic(down: g.netDown, up: g.netUp))
            }
        }
    }

    private func processRow(_ p: ProcessSample, _ lookup: Lookup, value: String, id: String? = nil) -> Row {
        let origin = ProcessOrigin.of(p, in: lookup.context)
        let app = origin == .app ? lookup.apps[p.pid] : nil
        let name = app?.localizedName ?? p.name
        return Row(id: id ?? "\(p.pid)", name: name, value: value, note: origin.label, path: p.path,
                   icon: icon(origin, app: app), systemIcon: p.uid == 0,
                   quit: quitTarget(p, origin: origin, name: name, lookup))
    }

    private func groupRow(_ g: ProcessGroup, _ lookup: Lookup, value: String) -> Row {
        guard g.members.count > 1 else { return processRow(g.lead, lookup, value: value, id: g.id) }
        let helpers = g.leadOrigin == .app ? g.members.count - 1 : g.members.count
        let app = g.leadOrigin == .app ? lookup.apps[g.lead.pid] : nil
        let name: String
        if case .partOf(let owner, _, _) = g.leadOrigin { name = owner } else { name = app?.localizedName ?? g.lead.name }
        var note = "With \(helpers) helper process\(helpers == 1 ? "" : "es")"
        if case .partOf(_, _, let starter) = g.leadOrigin {
            note = "\(helpers) processes, " + (starter.map { "started by \($0)" } ?? "the app isn't open")
        }
        // A group quits only through its open app; helpers of an app that isn't open have no single Quit.
        let quit = g.leadOrigin == .app ? quitTarget(g.lead, origin: .app, name: name, lookup) : nil
        return Row(id: g.id, name: name, value: value, note: note, path: g.lead.path,
                   icon: icon(g.leadOrigin, app: app), systemIcon: false, quit: quit)
    }

    private func icon(_ origin: ProcessOrigin, app: NSRunningApplication?) -> NSImage? {
        if let icon = app?.icon { return icon }
        if case .partOf(_, let bundle, _) = origin { return NSWorkspace.shared.icon(forFile: bundle) }
        return nil
    }

    private func quitTarget(_ p: ProcessSample, origin: ProcessOrigin, name: String, _ lookup: Lookup) -> QuitTarget? {
        guard let action = QuitAction.of(p, origin: origin, me: lookup.context.me, selfPID: getpid(),
                                         ownBundle: lookup.ownBundle, appPID: lookup.appPID) else { return nil }
        var target = Self.target(action, name: name, origin: origin, ownerName: lookup.context.bundleName)
        switch action {
        case .app(let pid), .ownerApp(let pid, _): target.app = lookup.apps[pid]
        case .signal: break
        }
        return target
    }

    /// The confirmation for a Quit button: what is asked to quit and what that means for unsaved work.
    static func target(_ action: QuitAction, name: String, origin: ProcessOrigin,
                       ownerName: (String) -> String) -> QuitTarget {
        switch action {
        case .app:
            return QuitTarget(title: "Quit \(name)?", button: "Quit \(name)",
                              message: "The app is asked to quit normally, so it can ask you to save your work first.",
                              action: action)
        case .ownerApp(_, let bundle):
            let owner = ownerName(bundle)
            return QuitTarget(title: "Quit \(owner)?", button: "Quit \(owner)",
                              message: "“\(name)” is part of \(owner), so the whole app is asked to quit normally. It can ask you to save your work first.",
                              action: action)
        case .signal:
            var started = ""
            if case .startedBy(let app, _) = origin { started = "It was started by \(app). " }
            return QuitTarget(title: "Quit “\(name)”?", button: "Quit \(name)",
                              message: started + "It's asked to stop, as closing it normally would. Anything it hasn't saved may be lost.",
                              action: action)
        }
    }

    /// "↓ 1.2 MB/s  ↑ 30 KB/s".
    static func traffic(down: Double, up: Double) -> String {
        "↓ \(MonitorFormat.rate(down))  ↑ \(MonitorFormat.rate(up))"
    }

    /// "12 W", "1.4 W", "< 0.1 W", "0 W".
    static func watts(_ w: Double) -> String {
        if w <= 0 { return "0 W" }
        if w < 0.05 { return "< 0.1 W" }
        return w >= 10 ? String(format: "%.0f W", w) : String(format: "%.1f W", w)
    }

    private func row(_ r: Row) -> some View {
        HStack(spacing: 10) {
            Group {
                if let icon = r.icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: r.systemIcon ? "gearshape.2.fill" : "gearshape.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.lavender)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Theme.lavender.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(r.name).font(.rounded(13, .medium)).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                if let note = r.note {
                    Text(note).font(.rounded(11)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.tail)
                }
            }
            .help(r.path ?? "")
            Spacer(minLength: 8)
            Text(r.value).font(.rounded(13, .semibold)).foregroundStyle(r.ended ? Theme.muted : Theme.ink).monospacedDigit()
            if let q = r.quit {
                Button("Quit") { pendingQuit = q }
                    .buttonStyle(SoftButtonStyle(tint: Theme.pink))
                    .controlSize(.small)
                    .help(q.title)
            }
        }
        .padding(.vertical, 4)
        .opacity(r.ended ? 0.55 : 1)
    }

    /// The open apps and parent processes, read once per update.
    @MainActor struct Lookup {
        let apps: [Int32: NSRunningApplication]
        let bundles: [Int32: String]
        let context: ProcessOrigin.Context
        let ownBundle = Bundle.main.bundlePath

        init(processes: [ProcessSample]) {
            let visible = VisibleApps.current()
            let apps = visible.mapValues(\.app)
            let bundles = visible.compactMapValues(\.bundle)
            self.apps = apps
            self.bundles = bundles
            var parents: [Int32: Int32] = [:]
            for p in processes { parents[p.pid] = p.ppid }
            context = ProcessOrigin.Context(
                me: getuid(), parents: parents,
                appName: { pid in apps[pid].map { $0.localizedName ?? $0.bundleURL?.deletingPathExtension().lastPathComponent ?? "an app" } },
                appBundle: { bundles[$0] },
                bundleName: Self.bundleName)
        }

        func appPID(_ bundle: String) -> Int32? {
            bundles.first { $0.value == bundle }?.key
        }

        /// Dock apps, and menu bar apps that aren't part of macOS (Control Center and the like have no Quit).
        /// The app's bundle with links resolved, as the kernel reports its processes' paths, so an app opened
        /// through a linked folder still matches its helpers.
        nonisolated static func bundlePath(_ url: URL?) -> String? {
            url?.resolvingSymlinksInPath().path
        }

        nonisolated static func isVisibleApp(policy: NSApplication.ActivationPolicy, bundlePath: String?) -> Bool {
            switch policy {
            case .regular: return true
            case .accessory:
                // A menu bar helper inside another app (a browser's or chat app's helper) is part of that app.
                guard let bundlePath, ProcessPaths.outermostApp(bundlePath + "/Contents/MacOS/x") == bundlePath
                else { return false }
                return !ProcessPaths.isSystem(bundlePath)
            default: return false
            }
        }

        /// Read from disk once per bundle: an app can have dozens of helpers, listed every two seconds.
        nonisolated static func bundleName(_ bundle: String) -> String {
            if let cached = names.object(forKey: bundle as NSString) { return cached as String }
            var name = FileManager.default.displayName(atPath: bundle)
            if name.lowercased().hasSuffix(".app") { name = String(name.dropLast(4)) }
            names.setObject(name as NSString, forKey: bundle as NSString)
            return name
        }
        /// NSCache is thread-safe.
        private nonisolated(unsafe) static let names = NSCache<NSString, NSString>()
    }

    /// The running apps that can show in the list, with their bundle paths. Asking every app for its policy and
    /// resolving its path on each update cost about as much as drawing the list, so the answer is kept until an
    /// app opens or quits, and for 30 seconds at most (an app can move between the Dock and the menu bar).
    @MainActor enum VisibleApps {
        struct Entry {
            let app: NSRunningApplication
            let bundle: String?
        }

        private static var cached: [Int32: Entry]?
        private(set) static var builtAt = Date.distantPast
        private static var watching: [NSObjectProtocol] = []
        static let keepFor: TimeInterval = 30

        static func current(now: Date = Date()) -> [Int32: Entry] {
            if watching.isEmpty { watch() }
            if let cached, now.timeIntervalSince(builtAt) < keepFor { return cached }
            var out: [Int32: Entry] = [:]
            for a in NSWorkspace.shared.runningApplications {
                let bundle = Lookup.bundlePath(a.bundleURL)
                if Lookup.isVisibleApp(policy: a.activationPolicy, bundlePath: bundle) {
                    out[a.processIdentifier] = Entry(app: a, bundle: bundle)
                }
            }
            cached = out
            builtAt = now
            return out
        }

        static func forget() { cached = nil }

        private static func watch() {
            let nc = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
                watching.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { forget() }
                })
            }
        }
    }
}
