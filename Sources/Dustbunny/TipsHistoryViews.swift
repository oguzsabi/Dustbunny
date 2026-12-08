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
                }
                if model.history.isEmpty {
                    EmptyState(mood: .sleepy, title: "No cleanups yet", text: "When you clean something, it shows up here so you can undo it.") { EmptyView() }
                }
                ForEach(model.history) { s in
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.rounded(15, .bold)).foregroundStyle(Theme.ink)
                                    Text("\(s.records.count) item\(s.records.count == 1 ? "" : "s") · \(Bytes.format(s.bytes))")
                                        .font(.rounded(13)).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                                Button(expanded.contains(s.id) ? "Hide" : "Show items") {
                                    if expanded.contains(s.id) { expanded.remove(s.id) } else { expanded.insert(s.id) }
                                }
                                .buttonStyle(.borderless)
                                if s.restored {
                                    Pill(text: "Put back", color: Theme.mint)
                                } else {
                                    Button { model.restore(s) } label: { Label("Put back", systemImage: "arrow.uturn.backward") }
                                        .buttonStyle(SoftButtonStyle(tint: Theme.mint))
                                }
                            }
                            if expanded.contains(s.id) {
                                ForEach(s.records, id: \.self) { r in
                                    HStack {
                                        Text(URL(fileURLWithPath: r.originalPath).tildePath())
                                            .font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text(Bytes.format(r.bytes)).font(.rounded(12)).monospacedDigit()
                                    }
                                    .foregroundStyle(Theme.muted)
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
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showMenuBarMonitor") private var showMenuBarMonitor = true
    @AppStorage(AppPresence.showInDockKey) private var showInDock = false
    @AppStorage(UsageRecorder.enabledKey) private var recordsUsage = true
    @State private var confirmClearUsage = false
    @State private var opensAtLogin = AppPresence.opensAtLogin || AppPresence.loginNeedsApproval
    @State private var loginNeedsApproval = AppPresence.loginNeedsApproval
    @State private var loginError: String?

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                ForEach(model.projectRoots, id: \.self) { url in
                    HStack {
                        Image(systemName: "folder.fill").foregroundStyle(Theme.peach)
                        Text(url.tildePath())
                        Spacer()
                        Button(role: .destructive) { model.projectRoots.removeAll { $0 == url } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                Button("Add folder…") { addFolder() }
            } header: {
                Text("Where your projects live")
            } footer: {
                Text("Dustbunny looks here for node_modules and build folders in projects you haven't touched in 30 days.")
            }
            Section {
                Toggle("Show Dustbunny in the menu bar", isOn: $showMenuBarMonitor)
                MenuBarChoices(hasBattery: MonitorSampler.shared.hasBattery)
                    .disabled(!showMenuBarMonitor)
            } header: {
                Text("Menu bar")
            } footer: {
                Text("A quick look at storage, memory, CPU, battery and network. It measures while you have it open. Figures in the menu bar are read every few seconds (free space once a minute, battery every 30 seconds), and nothing at all when none is shown.")
            }
            Section {
                Toggle("Keep a day of usage history", isOn: $recordsUsage)
                    .disabled(!showMenuBarMonitor)
                HStack {
                    Text("Saved on this Mac only").foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear history…") { confirmClearUsage = true }
                }
            } header: {
                Text("Usage history")
            } footer: {
                Text("One quiet reading a minute, also while no window is open, so Memory, Processor, Battery and Network can show the last 24 hours and the apps that used the most. Kept in Library/Application Support/Dustbunny/Usage History; scans list it, so you can clean it up like anything else.")
            }
            Section {
                Toggle("Open at login", isOn: $opensAtLogin)
                    .onChange(of: opensAtLogin) { _, on in setOpensAtLogin(on) }
                if loginNeedsApproval {
                    HStack {
                        Text("Allow Dustbunny in Login Items to finish.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Login Items") { AppPresence.openLoginItemsSettings() }
                    }
                }
                if let loginError { Text(loginError).foregroundStyle(.secondary) }
                Toggle("Show in the Dock", isOn: $showInDock)
            } header: {
                Text("Starting up")
            } footer: {
                Text("At login only the menu bar helper starts; click it to open Dustbunny. Without “Show in the Dock”, the Dock icon shows only while a Dustbunny window is open\(showMenuBarMonitor ? "" : ", and always while the menu bar helper is off, so you can still reach the app").")
            }
            Section("Hidden items") {
                HStack {
                    Text("\(model.ignored.count) item\(model.ignored.count == 1 ? "" : "s") hidden with “Never show this again”")
                    Spacer()
                    Button("Show them again") { model.ignored = [] }.disabled(model.ignored.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: showInDock) { AppPresence.update() }
        .onChange(of: showMenuBarMonitor) { AppPresence.update() }
        .confirmationDialog("Clear the usage history?", isPresented: $confirmClearUsage) {
            Button("Clear History", role: .destructive) { UsageHistoryModel.shared.clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The last day's readings are removed and can't be put back. Recording goes on if it's turned on.")
        }
        .frame(width: 480, height: 420)
    }

    private func setOpensAtLogin(_ on: Bool) {
        guard on != (AppPresence.opensAtLogin || AppPresence.loginNeedsApproval) else { return }
        do {
            try AppPresence.setOpensAtLogin(on)
            loginError = nil
        } catch {
            loginError = "macOS didn't allow it: \(error.localizedDescription)"
            opensAtLogin = AppPresence.opensAtLogin
        }
        loginNeedsApproval = AppPresence.loginNeedsApproval
    }

    private func addFolder() {
        for u in chooseFolders() where !model.projectRoots.contains(u) { model.projectRoots.append(u) }
    }
}
