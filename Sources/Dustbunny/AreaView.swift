import SwiftUI
import AppKit
import DustbunnyCore

struct AreaView: View {
    @Environment(AppModel.self) private var model
    let area: Area

    var body: some View {
        let items = model.items(in: area)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if !area.inSmartScan && !model.scannedAreas.contains(area) {
                    onDemandIntro
                } else if area.inSmartScan && model.phase != .scanned {
                    notScanned
                } else if items.isEmpty {
                    allTidy
                } else {
                    ForEach(groups(items), id: \.rule.id) { group in
                        RuleSection(rule: group.rule, items: group.items)
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
    }

    private func groups(_ items: [Finding]) -> [(rule: Rule, items: [Finding])] {
        Rules.all.compactMap { rule in
            let mine = items.filter { $0.ruleID == rule.id }
            return mine.isEmpty ? nil : (rule, mine)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            IconBlob(symbol: Theme.symbol(area), color: Theme.color(area), size: 54)
            VStack(alignment: .leading, spacing: 4) {
                Text(area.title).font(.rounded(26, .bold)).foregroundStyle(Theme.ink)
                Text(area.blurb).font(.rounded(14)).foregroundStyle(Theme.muted)
            }
            Spacer()
            if model.foundBytes(in: area) > 0 {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(model.selectedBytes(in: area) > 0 ? Bytes.format(model.selectedBytes(in: area)) : "None")
                        .font(.rounded(22, .heavy)).foregroundStyle(Theme.color(area))
                        .contentTransition(.numericText())
                    Text("picked of \(Bytes.format(model.foundBytes(in: area)))")
                        .font(.rounded(12)).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private var notScanned: some View {
        EmptyState(mood: .sleepy, title: "I haven't looked yet",
                   text: "Run a scan from the home screen and I'll fill this in.") {
            Button("Scan now") { model.screen = .home; Task { await model.scan() } }
                .buttonStyle(BubbleButtonStyle())
        }
    }

    private var allTidy: some View {
        EmptyState(mood: .happy, title: "All tidy here!", text: "Nothing worth cleaning in this corner.") { EmptyView() }
    }

    private var onDemandIntro: some View {
        let scanning = model.scanningAreas.contains(area)
        return EmptyState(mood: scanning ? .busy : .calm,
                          title: scanning ? "Looking…" : intro.title,
                          text: intro.text) {
            if !scanning {
                Button(intro.button) { Task { await model.scanArea(area) } }
                    .buttonStyle(BubbleButtonStyle())
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    private var intro: (title: String, text: String, button: String) {
        switch area {
        case .downloads:
            return ("Tidy your Downloads", "I'll list things in Downloads you haven't opened in 3 months. macOS will ask whether I may look in Downloads; that's expected.", "Look in Downloads")
        case .privacy:
            return ("Browser traces", "I'll list the history, cookies and form data your browsers keep. Bookmarks and saved passwords are never touched. Quit a browser before cleaning it. Safari's needs Full Disk Access.", "Look at my browsers")
        case .mail:
            return ("Mail attachments", "I'll find attachments Mail has downloaded. They stay on your mail server, so Mail can fetch them again. Needs Full Disk Access.", "Find attachments")
        default:
            return ("Find big files", "I'll look in Downloads, Desktop, Documents, Movies, Music and Pictures for files over 500 MB and old installers. macOS will ask whether I may look in each folder; that's expected.", "Look for big files")
        }
    }
}

struct EmptyState<Actions: View>: View {
    let mood: DustBunny.Mood
    let title: String
    let text: String
    @ViewBuilder var actions: Actions
    var body: some View {
        VStack(spacing: 14) {
            DustBunny(mood: mood, size: 120)
            Text(title).font(.rounded(20, .bold)).foregroundStyle(Theme.ink)
            Text(text).font(.rounded(14)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center).frame(maxWidth: 440)
            actions
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }
}

struct RuleSection: View {
    @Environment(AppModel.self) private var model
    let rule: Rule
    let items: [Finding]

    var body: some View {
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(rule.title).font(.rounded(16, .bold)).foregroundStyle(Theme.ink)
                            SafetyPill(safety: rule.safety)
                        }
                        Text(rule.why).font(.rounded(13)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    let allOn = items.allSatisfy { model.selected.contains($0.id) || model.blockedBy($0) != nil }
                    Button(allOn ? "Pick none" : "Pick all") { model.setAll(items, on: !allOn) }
                        .buttonStyle(SoftButtonStyle(tint: Theme.color(rule.area)))
                }
                .padding(16)
                Divider().overlay(Theme.cardLine)
                ForEach(items) { f in
                    FindingRow(finding: f)
                    if f.id != items.last?.id { Divider().overlay(Theme.cardLine).padding(.leading, 64) }
                }
            }
        }
    }
}

struct SafetyPill: View {
    let safety: Safety
    var body: some View {
        switch safety {
        case .safe: Pill(text: "Safe", color: Theme.mint)
        case .review: Pill(text: "Check first", color: Theme.peach)
        }
    }
}

struct FindingRow: View {
    @Environment(AppModel.self) private var model
    let finding: Finding
    @State private var hover = false

    var body: some View {
        let blocked = model.blockedBy(finding)
        let on = model.selected.contains(finding.id)
        HStack(spacing: 12) {
            Button { model.toggle(finding) } label: {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(on ? Theme.color(finding.area) : Theme.muted.opacity(0.5))
            }
            .buttonStyle(.plain)
            .disabled(blocked != nil)
            .accessibilityLabel("\(on ? "Picked" : "Not picked"): \(finding.title)")

            Image(nsImage: NSWorkspace.shared.icon(forFile: finding.url.path))
                .resizable().frame(width: 30, height: 30)
                .opacity(blocked != nil ? 0.5 : 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(finding.title).font(.rounded(14, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(finding.detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.middle)
                if let blocked {
                    Label("Quit \(blocked) first", systemImage: "hand.raised.fill")
                        .font(.rounded(12, .semibold)).foregroundStyle(Theme.peach)
                }
                if let note = finding.note {
                    Text(note).font(.rounded(12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                if let used = finding.lastUsed {
                    Text("\(finding.area == .apps ? "Last opened" : "Last touched") \(used.formatted(.relative(presentation: .named)))")
                        .font(.rounded(12)).foregroundStyle(Theme.muted)
                }
            }
            Spacer(minLength: 8)
            if hover {
                Button { model.reveal(finding.url) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless).help("Show in Finder").accessibilityLabel("Show in Finder")
                Button { withAnimation { model.ignore(finding) } } label: { Image(systemName: "eye.slash") }
                    .buttonStyle(.borderless).help("Never show this again").accessibilityLabel("Never show this again")
            }
            Text(Bytes.format(finding.bytes))
                .font(.rounded(14, .bold)).monospacedDigit()
                .foregroundStyle(Theme.ink)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(hover ? Theme.wash.opacity(0.6) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { model.toggle(finding) }
        .onHover { hover = $0 }
        .contextMenu {
            Button("Show in Finder") { model.reveal(finding.url) }
            Button("Never show this again") { model.ignore(finding) }
        }
    }
}

/// Sticky bar at the bottom of cleanup screens.
struct CleanBar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 14) {
            DustBunny(mood: model.selectedFindings.isEmpty ? .calm : .happy, size: 34, animated: false)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.selectedFindings.isEmpty ? "Nothing picked yet" : "\(model.selectedFindings.count) items picked")
                    .font(.rounded(14, .bold)).foregroundStyle(Theme.ink)
                Text("Everything goes to the Trash, so you can put it back.")
                    .font(.rounded(12)).foregroundStyle(Theme.muted)
            }
            Spacer()
            Button {
                model.showConfirm = true
            } label: {
                Label(model.selectedBytes > 0 ? "Clean up \(Bytes.format(model.selectedBytes))" : "Clean up", systemImage: "sparkles")
            }
            .buttonStyle(BubbleButtonStyle())
            .disabled(model.selectedFindings.isEmpty)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Divider() }
    }
}
