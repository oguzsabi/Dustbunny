import SwiftUI
import AppKit
import DustbunnyCore

struct AreaView: View {
    @Environment(AppModel.self) private var model
    let area: Area

    var body: some View {
        let items = model.items(in: area)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                header
                if area == .leftovers {
                    ForEach(LeftoverWatcher.shared.offers) { RemovedAppSection(offer: $0) }
                }
                if area == .leftovers && model.phase == .idle {
                    // Looked through on opening, without a Smart Scan.
                    if !model.lookedForLeftovers {
                        EmptyState(mood: .busy, title: "Looking…", text: "") { ProgressView().controlSize(.small) }
                    } else if items.isEmpty {
                        allTidy
                    } else {
                        sections(items)
                    }
                } else if !area.inSmartScan && !model.scannedAreas.contains(area) {
                    onDemandIntro
                } else if area.inSmartScan && model.phase != .scanned {
                    notScanned
                } else if items.isEmpty {
                    allTidy
                } else {
                    sections(items)
                }
            }
            .padding(28)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .task(id: area) { if area == .leftovers { await model.lookForLeftovers() } }
    }

    private func sections(_ items: [Finding]) -> some View {
        ForEach(groups(items), id: \.rule.id) { group in
            RuleSection(rule: group.rule, items: group.items)
        }
    }

    private func groups(_ items: [Finding]) -> [(rule: Rule, items: [Finding])] {
        Rules.all.compactMap { rule in
            let mine = items.filter { $0.ruleID == rule.id }
            return mine.isEmpty ? nil : (rule, mine)
        }
    }

    private var header: some View {
        let found = model.foundBytes(in: area)
        let picked = model.selectedBytes(in: area)
        return ScreenHeader(screen: .area(area), subtitle: area.blurb) {
            if found > 0 {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(picked > 0 ? Bytes.format(picked) : "None")
                        .font(.rounded(22, .heavy)).foregroundStyle(Theme.color(area))
                        .contentTransition(.numericText())
                    Text("picked of \(Bytes.format(found))")
                        .font(.rounded(12)).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private var notScanned: some View {
        EmptyState(mood: .sleepy, title: "I haven't looked yet",
                   text: "Run a scan from the home screen and I'll fill this in.") {
            Button("Scan now") { model.go(.home); Task { await model.scan() } }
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

    private var intro: (title: String, text: String, button: String) { Self.intro(area) }

    static func intro(_ area: Area) -> (title: String, text: String, button: String) {
        switch area {
        case .downloads:
            return ("Tidy your Downloads", "I'll list things in Downloads you haven't opened in 3 months. macOS will ask whether I may look in Downloads; that's expected.", "Look in Downloads")
        case .privacy:
            return ("Browser traces", "I'll list the history, cookies and form data your browsers keep. Bookmarks and saved passwords are never touched. Quit a browser before cleaning it. Safari's needs Full Disk Access.", "Look at my browsers")
        case .mail:
            return ("Mail attachments", "I'll find attachments Mail has downloaded. With iCloud, Gmail, Exchange or IMAP they stay on your mail server and Mail fetches them again; with a POP account they may be the only copy. Needs Full Disk Access.", "Find attachments")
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
            LazyVStack(alignment: .leading, spacing: 0) {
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
                    // A section of only locked items has nothing to pick or unpick.
                    let anyPickable = items.contains { model.pickLock($0) == nil }
                    let allOn = anyPickable && items.allSatisfy { model.selected.contains($0.id) || model.pickLock($0) != nil }
                    Button(allOn ? "Pick none" : "Pick all") { model.setAll(items, on: !allOn) }
                        .buttonStyle(SoftButtonStyle(tint: Theme.color(rule.area)))
                        .disabled(!anyPickable)
                }
                .padding(16)
                Divider().overlay(Theme.cardLine)
                ForEach(items) { f in
                    FindingRow(finding: f, sectionSafety: rule.safety)
                    if f.id != items.last?.id { Divider().overlay(Theme.cardLine).padding(.leading, 64) }
                }
            }
        }
    }
}

/// What one deleted app left behind, from `LeftoverWatcher`.
struct RemovedAppSection: View {
    @Environment(AppModel.self) private var model
    let offer: LeftoverOffer

    var body: some View {
        let paths = Set(offer.traces.map(\.url.path))
        let items = model.items(in: .leftovers).filter { $0.ruleID == ManualRule.removedApp && paths.contains($0.id) }
        // Nothing to show when every file is one you chose never to see.
        if !items.isEmpty { card(items) }
    }

    private func card(_ items: [Finding]) -> some View {
        Card(padding: 0) {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("Left by \(offer.app.name)").font(.rounded(16, .bold)).foregroundStyle(Theme.ink)
                            SafetyPill(safety: .review)
                        }
                        Text("You deleted \(offer.app.name) \(offer.date.formatted(.relative(presentation: .named))). These are the files it kept in your Library, found the way the Uninstaller finds an app's files. Its settings in Library/Preferences stay, so a reinstall picks up where you left off.")
                            .font(.rounded(13)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    let anyPickable = items.contains { model.pickLock($0) == nil }
                    let allOn = anyPickable && items.allSatisfy { model.selected.contains($0.id) || model.pickLock($0) != nil }
                    Button(allOn ? "Pick none" : "Pick all") { model.setAll(items, on: !allOn) }
                        .buttonStyle(SoftButtonStyle(tint: Theme.color(.leftovers)))
                        .disabled(!anyPickable)
                    Button("Dismiss") { model.dismissLeftovers(offer) }
                        .buttonStyle(SoftButtonStyle())
                        .help("Leave these files where they are and stop offering them")
                }
                .padding(16)
                Divider().overlay(Theme.cardLine)
                ForEach(items) { f in
                    FindingRow(finding: f, sectionSafety: .review)
                    if f.id != items.last?.id { Divider().overlay(Theme.cardLine).padding(.leading, 64) }
                }
            }
        }
    }
}

struct SafetyPill: View {
    let safety: Safety
    var body: some View {
        Pill(text: safety.label, color: safety == .safe ? Theme.mint : Theme.peach)
    }
}

/// For an item only Finder can move: why, and a button that asks Finder (which asks for the password).
struct ProtectedNote: View {
    @Environment(AppModel.self) private var model
    let finding: Finding
    /// For an app in the Uninstaller: its data, offered with a box that starts off. Asked when the button is
    /// pressed, not on every redraw, as it looks at the disk.
    var findData: () -> [Finding] = { [] }
    @State private var data: [Finding] = []
    @State private var asking = false
    @State private var withData = false

    var body: some View {
        HStack(spacing: 10) {
            Label(MoveCheck.protectedReason, systemImage: "lock.fill")
                .font(.rounded(12, .semibold)).foregroundStyle(Theme.peach)
                .fixedSize(horizontal: false, vertical: true)
            Button("Remove with password…") { data = findData(); withData = false; asking = true }
                .buttonStyle(.borderless).font(.rounded(12, .semibold))
                .disabled(model.cleaning)
                .help("Finder moves it to the Trash and asks for your Mac's password. Dustbunny never sees it.")
        }
        // Finder's password prompt doesn't name the item, so Dustbunny's confirm does.
        .confirmationDialog("Move \(finding.title) to the Trash?", isPresented: $asking) {
            Button("Move to Trash") { Task { await model.removeWithPassword(finding, data: withData ? data : []) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(finding.detail)\n\nFinder moves it and asks for your Mac's password; Dustbunny never sees the password. It stays in the Trash until you empty it. To bring it back, use Put Back in Finder's Trash: it needs the password too.\(data.isEmpty ? "" : "\n\nIts data: \(Wording.appData(data))\n\(Wording.fileList(data))")")
        }
        .modifier(AppDataDialogBox(title: data.isEmpty ? nil : Wording.alsoMoveData(of: [finding.title]), isOn: $withData))
    }
}

/// A box in a system dialog, when there's something to ask: macOS's own "don't ask again" box with our words.
private struct AppDataDialogBox: ViewModifier {
    let title: String?
    @Binding var isOn: Bool

    func body(content: Content) -> some View {
        if let title { content.dialogSuppressionToggle(Text(title), isSuppressed: $isOn) } else { content }
    }
}

struct FindingRow: View {
    @Environment(AppModel.self) private var model
    let finding: Finding
    /// The pill the section shows; a row that differs shows its own.
    var sectionSafety: Safety? = nil
    @State private var hover = false

    var body: some View {
        let blocked = model.blockedBy(finding)
        let protected = blocked == nil && model.needsPassword(finding.url)
        let on = model.selected.contains(finding.id)
        HStack(spacing: 12) {
            PickButton(picked: on, name: finding.title, tint: Theme.color(finding.area), size: 20,
                       disabled: blocked != nil || protected) {
                model.toggle(finding)
            }

            Image(nsImage: NSWorkspace.shared.icon(forFile: finding.url.path))
                .resizable().frame(width: 30, height: 30)
                .opacity(blocked != nil || protected ? 0.5 : 1)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(finding.title).font(.rounded(14, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                    if let sectionSafety, finding.safety != sectionSafety { SafetyPill(safety: finding.safety) }
                }
                Text(finding.detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.middle)
                if let blocked {
                    Label("Quit \(blocked) first", systemImage: "hand.raised.fill")
                        .font(.rounded(12, .semibold)).foregroundStyle(Theme.peach)
                }
                if protected { ProtectedNote(finding: finding) }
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
                RevealButton(url: finding.url)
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
        let picked = model.selectedFindings
        let bytes = Cleaner.totalBytes(picked)
        HStack(spacing: 14) {
            DustBunny(mood: picked.isEmpty ? .calm : .happy, size: 34, animated: false)
            VStack(alignment: .leading, spacing: 1) {
                Text(picked.isEmpty ? "Nothing picked yet" : "\(picked.count) item\(picked.count == 1 ? "" : "s") picked")
                    .font(.rounded(14, .bold)).foregroundStyle(Theme.ink)
                Text("Everything goes to the Trash, so you can put it back.")
                    .font(.rounded(12)).foregroundStyle(Theme.muted)
            }
            Spacer()
            Button {
                model.showConfirm = true
            } label: {
                Label(bytes > 0 ? "Clean up \(Bytes.format(bytes))" : "Clean up", systemImage: "sparkles")
            }
            .buttonStyle(BubbleButtonStyle())
            .disabled(picked.isEmpty)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Divider() }
    }
}
