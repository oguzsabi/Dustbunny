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
        .task(id: "\(area.rawValue) \(model.putBackCount)") {
            await model.lookAgainIfStale(area)
            if area == .leftovers { await model.lookForLeftovers() }
        }
    }

    @ViewBuilder private func sections(_ items: [Finding]) -> some View {
        ForEach(groups(items), id: \.rule.id) { group in
            if group.rule.area == .largeFiles {
                LargeFilesSections(rule: group.rule, items: group.items)
            } else if group.rule.id == ManualRule.orphans {
                LeftoverSections(rule: group.rule, items: group.items)
            } else {
                FindingSection(title: group.rule.title, text: group.rule.why, safety: group.rule.safety, items: group.items)
            }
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
            return ("Browser traces", "I'll list the history, cookies, form data and last tabs your browsers keep, and the Apple menu's recent items. Bookmarks and saved passwords are never touched. Quit a browser before cleaning it. Safari's data and recent items need Full Disk Access.", "Look at my browsers")
        case .mail:
            return ("Mail attachments", "I'll find attachments Mail has downloaded. With iCloud, Gmail, Exchange or IMAP they stay on your mail server and Mail fetches them again; with a POP account they may be the only copy. Needs Full Disk Access.", "Find attachments")
        default:
            return ("Find big files", "I'll look in Downloads, Desktop, Documents, Movies, Music, Pictures and your other home folders (not Library) for files over \(Bytes.format(Rules.largeFileBytes)) and old installers. macOS will ask whether I may look in each folder; that's expected.", "Look for big files")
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

/// Large Files: what it lists, how to group it, then a card per group (phase 13).
struct LargeFilesSections: View {
    let rule: Rule
    let items: [Finding]
    @AppStorage("largeFilesGrouping") private var grouping = FileGrouping.kind

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(rule.title).font(.rounded(16, .bold)).foregroundStyle(Theme.ink)
                        SafetyPill(safety: rule.safety)
                    }
                    Text(rule.why).font(.rounded(13)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Picker("Group by", selection: $grouping) {
                    ForEach(FileGrouping.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).fixedSize()
            }
        }
        ForEach(grouping.groups(items)) { group in
            FindingSection(title: group.title, text: LargeFilesSections.summary(group.items), items: group.items)
        }
    }

    static func summary(_ items: [Finding]) -> String {
        "\(items.count) file\(items.count == 1 ? "" : "s"), \(Bytes.format(items.reduce(0) { $0 + $1.bytes }))"
    }
}

/// Leftovers: what the list is, then a card per removed app, named when its name is known (phase 15).
struct LeftoverSections: View {
    let rule: Rule
    let items: [Finding]

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(rule.title).font(.rounded(16, .bold)).foregroundStyle(Theme.ink)
                    SafetyPill(safety: rule.safety)
                }
                Text(rule.why).font(.rounded(13)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        ForEach(LeftoverGroup.groups(items)) { group in
            FindingSection(title: group.name ?? group.id, text: LeftoverSections.summary(group), items: group.items)
        }
    }

    /// "com.example.app · 2 items, 5 MB"; without the ID when it's the title already.
    static func summary(_ group: LeftoverGroup) -> String {
        let count = "\(group.items.count) item\(group.items.count == 1 ? "" : "s"), \(Bytes.format(group.bytes))"
        return group.name == nil ? count : "\(group.id) · \(count)"
    }
}

/// A card of finds with a title and a button that picks them all.
struct FindingSection: View {
    @Environment(AppModel.self) private var model
    let title: String
    let text: String
    /// Shown as a pill next to the title; rows that differ show their own. Nil: said above already.
    var safety: Safety?
    let items: [Finding]

    var body: some View {
        Card(padding: 0) {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(title).font(.rounded(16, .bold)).foregroundStyle(Theme.ink)
                            if let safety { SafetyPill(safety: safety) }
                        }
                        Text(text).font(.rounded(13)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    // A section of only locked items has nothing to pick or unpick.
                    let anyPickable = items.contains { model.pickLock($0) == nil }
                    let allOn = anyPickable && items.allSatisfy { model.selected.contains($0.id) || model.pickLock($0) != nil }
                    Button(allOn ? "Pick none" : "Pick all") { model.setAll(items, on: !allOn) }
                        .buttonStyle(SoftButtonStyle(tint: items.first.map { Theme.color($0.area) } ?? Theme.pink))
                        .disabled(!anyPickable)
                }
                .padding(16)
                Divider().overlay(Theme.cardLine)
                ForEach(items) { f in
                    FindingRow(finding: f, sectionSafety: safety)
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

/// For an item macOS protects: why, and a button that moves it, through the root helper when it's on and takes the
/// item, else through Finder (which asks for the password). While the helper isn't allowed yet, the confirm offers
/// it; allowing it moves nothing by itself.
struct ProtectedNote: View {
    @Environment(AppModel.self) private var model
    let finding: Finding
    /// For an app in the Uninstaller: its data, offered with a box that starts off. Asked when the button is
    /// pressed, not on every redraw, as it looks at the disk.
    var findData: () -> [Finding] = { [] }
    @State private var data: [Finding] = []
    @State private var asking = false
    @State private var withData = false
    @State private var way: Way = .finder
    /// Whether the helper would take this item: worked out when the helper is on and when the button is pressed
    /// (it opens the item's folder), not on every redraw.
    @State private var helperTakesIt = false
    private var helper: HelperModel { .shared }

    /// How the item would go, worked out when the button is pressed.
    enum Way: Equatable {
        case helper
        /// Finder, and the helper is offered (`waiting`: registered, waiting for an administrator to allow it).
        case finderOffering(waiting: Bool)
        case finder
    }

    /// The helper only when it answers and would take this item; offered only when it's off or waiting and would
    /// take it, and not while macOS's record of a changed helper needs a fresh copy (Q10).
    static func way(state: HelperModel.State, takesIt: Bool, reinstallAdvised: Bool) -> Way {
        guard takesIt else { return .finder }
        switch state {
        case .on: return .helper
        case .off: return reinstallAdvised ? .finder : .finderOffering(waiting: false)
        case .waitingForApproval: return .finderOffering(waiting: true)
        case .unavailable, .checking, .stoppedByMacOS, .refusing, .otherVersion: return .finder
        }
    }

    static func message(_ way: Way, detail: String) -> String {
        switch way {
        case .helper:
            return "\(detail)\n\nDustbunny's helper moves it to your Trash, with no password. To bring it back, use Put back in History. Emptying the Trash may still ask for your password."
        case .finderOffering:
            return "\(detail)\n\n\(finderText)\n\nOr allow Dustbunny once in System Settings, and it moves items like this without your password. Allowing it moves nothing by itself."
        case .finder:
            return "\(detail)\n\n\(finderText)"
        }
    }

    /// The pick's tooltip on a protected row: it can't join a clean-up, it has its own button.
    static let lockHelp = "macOS protects this, so it isn't moved with the others. Use Move to Trash… on this row."

    private static let finderText = "Finder moves it and asks for your Mac's password; Dustbunny never sees the password. It stays in the Trash until you empty it. To bring it back, use Put Back in Finder's Trash: it needs the password too."

    /// What the row says: the same button either way, and a line that says whether it needs the password.
    enum Line: Equatable {
        case checking, noPassword, password

        static func of(state: HelperModel.State, takesIt: Bool) -> Line {
            if state == .checking { return .checking }
            return state == .on && takesIt ? .noPassword : .password
        }

        var text: String {
            switch self {
            case .checking: return "macOS protects this."
            case .noPassword: return "macOS protects this. Dustbunny's helper moves it to the Trash, no password needed."
            case .password: return "macOS protects this. Moving it to the Trash asks for your Mac's password."
            }
        }
    }

    var body: some View {
        let wording = Line.of(state: helper.state, takesIt: helperTakesIt)
        HStack(spacing: 10) {
            Label(wording.text, systemImage: wording == .noPassword ? "lock.shield" : "lock.fill")
                .font(.rounded(12, .semibold))
                .foregroundStyle(wording == .password ? Theme.peach : Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if wording == .checking { ProgressView().controlSize(.mini) }
            Button("Move to Trash…") {
                Task {
                    await helper.refresh()
                    helperTakesIt = HelperRoute.target(finding.url) != nil
                    way = ProtectedNote.way(state: helper.state, takesIt: helperTakesIt,
                                            reinstallAdvised: helper.reinstallAdvised)
                    data = findData(); withData = false; asking = true
                }
            }
                .buttonStyle(SoftButtonStyle(tint: wording == .password ? Theme.peach : Theme.lavender))
                .fixedSize()
                .disabled(model.cleaning)
                .help(wording == .noPassword ? "Dustbunny's helper moves it to the Trash. No password needed."
                         : "Finder moves it to the Trash and asks for your Mac's password. Dustbunny never sees it.")
        }
        // Asks the helper when the row appears (reusing an answer from the last minute), so the row is right before
        // the button is pressed.
        .task { await helper.refreshIfStale() }
        // Only while the helper is on: otherwise the line doesn't use it, and the button works it out when pressed.
        .task(id: helper.state == .on) { if helper.state == .on { helperTakesIt = HelperRoute.target(finding.url) != nil } }
        // Finder's password prompt doesn't name the item, so Dustbunny's confirm does.
        .confirmationDialog("Move \(finding.title) to the Trash?", isPresented: $asking) {
            Button("Move to Trash") { Task { await model.removeWithPassword(finding, data: withData ? data : []) } }
            if case .finderOffering(let waiting) = way {
                Button("Allow without a password…") {
                    Task { if waiting { helper.openLoginItems() } else { await helper.turnOn() } }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ProtectedNote.message(way, detail: finding.detail) + (data.isEmpty ? "" : "\n\nIts data: \(Wording.appData(data))\n\(Wording.fileList(data))"))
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
        let openApps = model.openApps(for: finding)
        let blocked = !openApps.isEmpty
        let protected = !blocked && model.needsPassword(finding.url)
        let on = model.selected.contains(finding.id)
        HStack(spacing: 12) {
            PickButton(picked: on, name: finding.title, tint: Theme.color(finding.area), size: 20,
                       locked: protected ? ProtectedNote.lockHelp : nil, disabled: blocked) {
                model.toggle(finding)
            }

            Image(nsImage: NSWorkspace.shared.icon(forFile: finding.example.path))
                .resizable().frame(width: 30, height: 30)
                .opacity(blocked || protected ? 0.5 : 1)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(finding.title).font(.rounded(14, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                    if let sectionSafety, finding.safety != sectionSafety { SafetyPill(safety: finding.safety) }
                }
                Text(finding.detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.middle)
                if !finding.files.isEmpty {
                    Text("\(finding.files.count.formatted()) files").font(.rounded(12)).foregroundStyle(Theme.muted)
                }
                if blocked { OpenAppNote(apps: openApps) }
                if protected { ProtectedNote(finding: finding) }
                if let note = finding.note {
                    Text(note).font(.rounded(12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                if let used = finding.lastUsed {
                    Text("\(finding.area == .apps ? "Last opened" : finding.area == .largeFiles ? "Last used" : "Last touched") \(used.formatted(.relative(presentation: .named)))")
                        .font(.rounded(12)).foregroundStyle(Theme.muted)
                }
            }
            Spacer(minLength: 8)
            if hover {
                RevealButton(url: finding.example)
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
            Button("Show in Finder") { model.reveal(finding.example) }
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
                Text(picked.isEmpty ? "Nothing picked yet" : "\(Wording.items(picked)) picked")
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
