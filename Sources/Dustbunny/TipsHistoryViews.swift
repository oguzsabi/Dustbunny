import SwiftUI
import AppKit
import DustbunnyCore

struct Tip: Identifiable {
    enum Action {
        case open(URL)
        case openApp(String)
        case copy(String)
        case reveal(String)
    }
    let id: String
    let symbol: String
    let color: Color
    let title: String
    let text: String
    let measure: String?
    let actions: [(String, Action)]
}

/// Things that need their own app or a setting, so Dustbunny shows the way instead of deleting.
struct TipsView: View {
    @Environment(AppModel.self) private var model
    @State private var sizes: [String: Int64] = [:]
    @State private var copied: String?

    private var tips: [Tip] { Self.tips }

    static let tips: [Tip] = [
        Tip(id: "sims", symbol: "iphone.gen3", color: Theme.lavender, title: "iOS Simulators",
            text: "Old simulators can take tens of GB. Remove the ones you don't use in Xcode → Window → Devices and Simulators, or clear out ones for iOS versions you no longer have. That command can't be undone, and it also takes simulators whose iOS version is only missing for now; Maintenance lists them by name first.",
            measure: "Library/Developer/CoreSimulator/Devices",
            actions: [("Copy command", .copy("xcrun simctl delete unavailable"))]),
        Tip(id: "docker", symbol: "cube.box.fill", color: Theme.sky, title: "Docker",
            text: "Images, stopped containers and build cache pile up. Prune them with Docker's own tools so it doesn't get confused.",
            measure: nil,
            actions: [("Copy command", .copy("docker system prune")), ("Copy cache command", .copy("docker builder prune"))]),
        Tip(id: "brew", symbol: "mug.fill", color: Theme.peach, title: "Homebrew",
            text: "Old versions of things you installed with brew.",
            measure: nil, actions: [("Copy command", .copy("brew cleanup"))]),
        Tip(id: "photos", symbol: "photo.on.rectangle.angled", color: Theme.pink, title: "Photos",
            text: "If you use iCloud Photos, turn on “Optimize Mac Storage” in Photos → Settings → iCloud. Full-size originals stay in iCloud.",
            measure: nil, actions: [("Open Photos", .openApp("com.apple.Photos"))]),
        Tip(id: "messages", symbol: "message.fill", color: Theme.mint, title: "Messages",
            text: "In Messages → Settings → General, set “Keep messages” to 1 year, or remove big attachments.",
            measure: nil, actions: [("Open Messages", .openApp("com.apple.MobileSMS"))]),
        Tip(id: "spotlight", symbol: "magnifyingglass", color: Theme.butter, title: "Spotlight index",
            text: "If Spotlight indexes your code folders, its index can grow to 10+ GB. Add folders like node_modules-heavy project roots to Spotlight's privacy list.",
            measure: nil,
            actions: [("Open Spotlight settings", .open(URL(string: "x-apple.systempreferences:com.apple.Spotlight-Settings.extension")!))]),
        Tip(id: "wallpapers", symbol: "mountain.2.fill", color: Theme.sky, title: "Aerial wallpapers",
            text: "Downloaded moving wallpapers can take several GB. Remove them in Wallpaper settings; macOS keeps only the one you use.",
            measure: nil,
            actions: [("Open Wallpaper settings", .open(URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension")!))]),
        Tip(id: "storage", symbol: "internaldrive.fill", color: Theme.lavender, title: "macOS storage overview",
            text: "Apple's own breakdown of what uses your disk, with its own recommendations.",
            measure: nil,
            actions: [("Open Storage settings", .open(URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!))]),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ScreenHeader(screen: .tips, subtitle: "Some space is best cleared with the app that owns it. I'll show you where.") { EmptyView() }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                    ForEach(tips) { tip in tipCard(tip) }
                }
            }
            .padding(28)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .task {
            for tip in tips {
                guard let rel = tip.measure else { continue }
                let url = model.home.appendingPathComponent(rel)
                let size = await Task.detached { DiskSize.allocated(url) }.value
                sizes[tip.id] = size
            }
        }
    }

    private func tipCard(_ tip: Tip) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    IconBlob(symbol: tip.symbol, color: tip.color, size: 34)
                    Text(tip.title).font(.rounded(15, .bold)).foregroundStyle(Theme.ink)
                    Spacer()
                    if let s = sizes[tip.id], s > 0 {
                        Text(Bytes.format(s)).font(.rounded(13, .bold)).foregroundStyle(tip.color)
                    }
                }
                Text(tip.text).font(.rounded(13)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack {
                    ForEach(Array(tip.actions.enumerated()), id: \.offset) { _, a in
                        Button(copied == "\(tip.id)\(a.0)" ? "Copied!" : a.0) { run(a.1, key: "\(tip.id)\(a.0)") }
                            .buttonStyle(SoftButtonStyle(tint: tip.color))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func run(_ action: Tip.Action, key: String) {
        switch action {
        case .open(let url): NSWorkspace.shared.open(url)
        case .openApp(let bid):
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
        case .copy(let cmd):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(cmd, forType: .string)
            copied = key
        case .reveal(let rel): model.reveal(model.home.appendingPathComponent(rel))
        }
    }
}

struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmEmpty = false
    @State private var expanded: Set<UUID> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ScreenHeader(screen: .history, subtitle: "Changed your mind? Put things back, as long as they're still in the Trash.") { EmptyView() }
                HStack {
                    Button { model.openTrash() } label: { Label("Open Trash", systemImage: "trash") }
                        .buttonStyle(SoftButtonStyle())
                    Button { confirmEmpty = true } label: { Label("Empty Trash…", systemImage: "trash.slash") }
                        .buttonStyle(SoftButtonStyle(tint: Theme.pink))
                        .offWhenTrashIsEmpty(model.trash)
                }
                if model.history.isEmpty {
                    EmptyState(mood: .sleepy, title: "No cleanups yet", text: "When you clean something, it shows up here so you can undo it.") { EmptyView() }
                }
                ForEach(model.history) { s in
                    let state = model.putBack[s.id] ?? .init()
                    let left = state.inTrash
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.rounded(15, .bold)).foregroundStyle(Theme.ink)
                                    Text("\(s.records.count) item\(s.records.count == 1 ? "" : "s") · \(Bytes.format(s.bytes))"
                                         + (!s.restored && left > 0 && left < s.records.count ? " · \(left) still in the Trash" : ""))
                                        .font(.rounded(13)).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                                Button(expanded.contains(s.id) ? "Hide" : "Show items") {
                                    if expanded.contains(s.id) { expanded.remove(s.id) } else { expanded.insert(s.id) }
                                }
                                .buttonStyle(.borderless)
                                if s.restored {
                                    // Not "Put back": that reads as an offer, and it's what the button says.
                                    Pill(text: "Already put back", color: Theme.mint)
                                        .help("You put these items back where they were, so there's nothing left to undo.")
                                } else if left == 0 && state.allOthersOut {
                                    // Emptied from the Trash (or taken out another way): no button that can't work.
                                    Pill(text: "No longer in the Trash", color: Theme.muted)
                                        .help("These items aren't in the Trash any more, so Dustbunny can't put them back. Emptying the Trash deletes them for good.")
                                } else if left == 0 {
                                    Pill(text: "Look in the Trash", color: Theme.muted)
                                        .help("Dustbunny doesn't know where these landed, so it can't put them back. If they're still in the Trash, drag them back or use Put Back in Finder.")
                                } else {
                                    Button { Task { await model.restore(s) } } label: { Label("Put back", systemImage: "arrow.uturn.backward") }
                                        .buttonStyle(SoftButtonStyle(tint: Theme.mint))
                                        .disabled(model.restoring)
                                }
                            }
                            if expanded.contains(s.id) {
                                ForEach(s.records.prefix(Wording.longList), id: \.self) { r in
                                    HStack {
                                        Text(URL(fileURLWithPath: r.originalPath).tildePath())
                                            .font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text(Bytes.format(r.bytes)).font(.rounded(12)).monospacedDigit()
                                    }
                                    .foregroundStyle(Theme.muted)
                                }
                                if let more = Wording.more(s.records.count) {
                                    Text(more).font(.rounded(12)).foregroundStyle(Theme.muted)
                                }
                            }
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .emptyTrashAlert(isPresented: $confirmEmpty) { Task { await model.emptyTrash() } }
        .onAppear { model.refreshTrash() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshTrash()
        }
    }
}
