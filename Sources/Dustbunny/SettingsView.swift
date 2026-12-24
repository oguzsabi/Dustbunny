import SwiftUI
import AppKit
import DustbunnyCore

/// Settings (⌘,), drawn like the rest of the app: the pastel backdrop and a card per topic, on three pages. A setting has
/// at most one short line under it; the rest is behind its ⓘ.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showMenuBarMonitor") private var showMenuBarMonitor = true
    @AppStorage(AppPresence.showInDockKey) private var showInDock = false
    @AppStorage(UsageRecorder.enabledKey) private var recordsUsage = true
    @AppStorage(LeftoverWatcher.offerKey) private var offerLeftovers = true
    @AppStorage(StorageAlerts.Kind.trash.settingKey) private var alertTrash = true
    @AppStorage(StorageAlerts.Kind.space.settingKey) private var alertSpace = true
    @State private var confirmClearUsage = false
    @State private var openHidden: Set<String> = []
    @State private var leavesOut = false
    @State private var page: Page
    private let access = SystemAccess.shared

    enum Page: String, CaseIterable {
        case general = "General", cleaning = "Cleaning", permissions = "Permissions"
    }

    private static let width: CGFloat = 560

    init(page: Page = .general) { _page = State(initialValue: page) }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch page {
                    case .general:
                        UpdatesSettingsCard()
                        menuBar
                        usageHistory
                    case .cleaning:
                        scheduledScan
                        alerts
                        projects
                        FinderServiceCard()
                        hiddenItems
                    case .permissions:
                        permissions
                    }
                }
                // As wide on every page: a scroll bar that takes room comes and goes with a page's length.
                .frame(width: Self.width - 48)
                .padding([.leading, .bottom], 24).padding(.top, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(page) // each page starts at its top
        }
        .background(Backdrop())
        .toggleStyle(SettingsToggleStyle())
        .task { access.follow() }
        .onChange(of: showInDock) { AppPresence.update() }
        .onChange(of: showMenuBarMonitor) { AppPresence.update() }
        .confirmationDialog("Clear the usage history?", isPresented: $confirmClearUsage) {
            Button("Clear History", role: .destructive) { UsageHistoryModel.shared.clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The last day's readings are removed and can't be put back. Recording goes on if it's turned on.")
        }
        .frame(width: Self.width, height: 640)
    }

    private var header: some View {
        HStack(spacing: 12) {
            DustBunny(mood: .calm, size: 44, animated: false)
            VStack(alignment: .leading, spacing: 1) {
                Text("Settings").font(.rounded(20, .bold)).foregroundStyle(Theme.ink)
                Text("Dustbunny \(Bundle.main.shortVersion)").font(.rounded(12)).foregroundStyle(Theme.muted)
            }
            Spacer()
            Picker("Page", selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 14)
    }

    /// Every switch macOS keeps for Dustbunny, in one place and always as macOS has it now.
    private var permissions: some View {
        SettingsCard(symbol: "hand.raised.fill", color: Theme.mint, title: "Permissions",
                     more: "macOS keeps these switches too, in System Settings. They follow it while this window is open. Where macOS wants you to change one there yourself, Dustbunny opens the right page and shows you what to do.") {
            SystemSwitch(title: "Full Disk Access",
                         note: "Also cleans Mail attachments and browser data. Optional.",
                         more: "Lets Dustbunny measure and clean places macOS guards: Mail attachments, browser data, other apps' containers and the Trash. Dustbunny works without it and leaves those out.",
                         isOn: access.isOn(.fullDiskAccess)) { await access.press(.fullDiskAccess, on: $0) }
            ReopenRow()
            Divider()
            HelperSettingsRows()
            Divider()
            SystemSwitch(title: "Open at login", note: "Starts only the menu bar icon.",
                         isOn: access.isOn(.login)) { await access.press(.login, on: $0) }
            if access.now.login == .waitingForApproval {
                SettingsRow("Not allowed in Login Items.", muted: true) {
                    Button("Show me") { SettingsGuidePanel.show(.login) }.buttonStyle(SoftButtonStyle(tint: Theme.peach))
                }
            }
            if let problem = access.loginProblem { Text(problem).font(.rounded(12.5)).foregroundStyle(Theme.muted) }
            Divider()
            SystemSwitch(title: "Notifications", note: "Used only while the menu bar icon is hidden.",
                         more: "Dustbunny sends one when a deleted app left files behind, the Trash is big, the disk is nearly full or a scheduled scan found something. With the menu bar icon showing, a note under it says so instead.",
                         isOn: access.isOn(.notifications)) { await access.press(.notifications, on: $0) }
            if access.askingNotifications && !access.isOn(.notifications) {
                Text("macOS is asking in the top right corner of your screen. Choose Allow there.")
                    .font(.rounded(12.5, .bold)).foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            SystemSwitch(title: "Ask Finder to move things",
                         note: "Empties the Trash and moves protected items.",
                         more: "Finder moves items macOS protects only while the helper above is off, and asks for your password itself.",
                         isOn: access.isOn(.finder)) { await access.press(.finder, on: $0) }
        }
    }

    private var menuBar: some View {
        SettingsCard(symbol: "menubar.rectangle", color: Theme.lavender, title: "Menu bar and Dock",
                     more: "A quick look at storage, memory, CPU, battery and network. It measures while you have it open. Figures in the menu bar are read every few seconds (free space once a minute, battery every 30 seconds), and nothing at all when none is shown. Without “Show in the Dock”, the Dock icon shows only while a Dustbunny window is open\(showMenuBarMonitor ? "" : ", and always while the menu bar helper is off, so you can still reach the app").") {
            Toggle("Show Dustbunny in the menu bar", isOn: $showMenuBarMonitor)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                MenuBarChoices(hasBattery: MonitorSampler.shared.hasBattery)
            }
            .toggleStyle(ChipToggleStyle())
            .disabled(!showMenuBarMonitor)
            Toggle("Show in the Dock", isOn: $showInDock)
        }
    }

    private var alerts: some View {
        SettingsCard(symbol: "bell.fill", color: Theme.peach, title: "Tell me when",
                     more: "A note under the menu bar icon, or a notification when the icon is hidden and notifications are allowed. Nothing is cleaned or emptied until you confirm.\n\nDeleted apps: Dustbunny notices an app leaving the Applications folder, however you delete it, while it runs or at its next start, and offers to look at what the app left in your Library. With this off, those files are still listed in Leftovers.\n\nThe Trash and free space are looked at once an hour while Dustbunny runs, and told once.") {
            Toggle("A deleted app leaves files behind", isOn: $offerLeftovers)
            Toggle("The Trash holds over \(Bytes.format(StorageAlerts.trashLimit))", isOn: $alertTrash)
            if !model.hasFullDiskAccess {
                Text("Needs Full Disk Access, in Permissions.").font(.rounded(11.5)).foregroundStyle(Theme.muted)
            }
            Toggle("Less than \(Bytes.format(StorageAlerts.spaceLimit(total: model.disk?.total ?? .max))) is free", isOn: $alertSpace)
        }
    }

    private var scheduledScan: some View {
        ScheduledScanCard(opensAtLogin: access.isOn(.login), notificationsOn: access.isOn(.notifications),
                          leavesOut: leavesOut)
            .task(id: [model.projectRoots.map(\.path), [model.hasFullDiskAccess ? "on" : "off"]]) {
                let roots = model.projectRoots, home = model.home, fullDiskAccess = model.hasFullDiskAccess
                if let now = await ScheduledScan.leavesOutNow(roots, home: home, fullDiskAccess: fullDiskAccess) { leavesOut = now }
            }
    }

    private var usageHistory: some View {
        SettingsCard(symbol: "chart.xyaxis.line", color: Theme.mint, title: "Usage history",
                     more: "One quiet reading a minute, also while no window is open, so Memory, Processor, Battery and Network can show the last 24 hours and the apps that used the most. Kept in Library/Application Support/Dustbunny/Usage History; scans list it, so you can clean it up like anything else.") {
            Toggle("Keep a day of usage history", isOn: $recordsUsage)
                .disabled(!showMenuBarMonitor)
            SettingsRow("Saved on this Mac only", muted: true) {
                Button("Clear history…") { confirmClearUsage = true }.buttonStyle(SoftButtonStyle(tint: Theme.pink))
            }
        }
    }

    private var projects: some View {
        SettingsCard(symbol: "folder.fill", color: Theme.sky, title: "Project folders",
                     note: "Searched for build folders and node_modules you haven't used in 30 days.") {
            if model.projectRoots.isEmpty {
                Text("No folders yet.").font(.rounded(13)).foregroundStyle(Theme.muted)
            }
            ForEach(model.projectRoots, id: \.self) { url in
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill").foregroundStyle(Theme.peach)
                    Text(url.tildePath()).font(.rounded(13)).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { model.projectRoots.removeAll { $0 == url } } label: { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(Theme.muted)
                        .help("Stop looking in this folder").accessibilityLabel("Remove \(url.lastPathComponent)")
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Theme.wash.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            Button { addFolder() } label: { Label("Add folder…", systemImage: "plus") }
                .buttonStyle(SoftButtonStyle(tint: Theme.sky))
        }
    }

    private var hiddenItems: some View {
        SettingsCard(symbol: "eye.slash.fill", color: Theme.butter, title: "Hidden items") {
            if model.ignored.isEmpty {
                Text("Nothing is hidden.").foregroundStyle(Theme.muted)
            } else {
                SettingsRow("\(model.ignored.count) item\(model.ignored.count == 1 ? "" : "s") hidden with “Never show this again”") {
                    Button("Show all again") { model.ignored = [] }.buttonStyle(SoftButtonStyle())
                }
            }
            ForEach(model.hiddenGroups) { group in
                Divider()
                SettingsRow("\(group.title): \(group.paths.count)") {
                    let open = openHidden.contains(group.id)
                    Button(open ? "Close" : "List") { if open { openHidden.remove(group.id) } else { openHidden.insert(group.id) } }
                        .buttonStyle(.borderless).accessibilityLabel("\(open ? "Close" : "List") hidden items in \(group.title)")
                    Button("Show again") { model.ignored.subtract(group.paths) }.buttonStyle(SoftButtonStyle())
                        .accessibilityLabel("Show hidden items in \(group.title) again")
                }
                if openHidden.contains(group.id) {
                    ForEach(group.paths.prefix(Wording.longList), id: \.self) { path in
                        HStack(spacing: 10) {
                            Text(URL(fileURLWithPath: path).tildePath()).font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle).help(path)
                            Spacer()
                            Button { model.ignored.remove(path) } label: { Image(systemName: "eye") }
                                .buttonStyle(.borderless).help("Show this again").accessibilityLabel("Show \((path as NSString).lastPathComponent) again")
                        }
                    }
                    if let more = Wording.more(group.paths.count) { Text(more).font(.rounded(12)).foregroundStyle(Theme.muted) }
                }
            }
        }
    }

    private func addFolder() {
        for u in chooseFolders() where !model.projectRoots.contains(u) { model.projectRoots.append(u) }
    }
}

/// Where "Uninstall with Dustbunny" is in Finder, and where to turn it off: macOS lets an app neither read nor change that.
struct FinderServiceCard: View {
    var body: some View {
        SettingsCard(symbol: "contextualmenu.and.cursorarrow", color: Theme.lavender, title: "Uninstall from Finder",
                     more: "If you don't see the item, look under Services in the same menu. Dustbunny opens with the app picked, and nothing moves until you confirm. It works for the apps the Uninstaller lists.\n\nTo turn it off, open Keyboard settings, then Keyboard Shortcuts, then Services.") {
            SettingsRow("Right-click an app, then “Uninstall with Dustbunny”.") {
                Button("Keyboard settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                }
                .buttonStyle(SoftButtonStyle(tint: Theme.lavender))
            }
        }
    }
}

/// How often Dustbunny scans by itself, when it last did, and what would keep it from scanning or telling.
struct ScheduledScanCard: View {
    let opensAtLogin: Bool
    let notificationsOn: Bool
    let leavesOut: Bool
    /// When to look for the icon after something about it changed, in seconds after the look before. A figure just
    /// turned on can take 4 seconds to show (`MonitorSampler`), and only then is the icon wider.
    var iconLooks = [0.0, 1, 4]
    @AppStorage(ScheduledScan.key) private var every = ScheduledScan.Every.never
    /// 0 when there was none.
    @AppStorage(ScheduledScan.lastKey) private var last = 0.0
    @AppStorage(AppPresence.showMenuBarKey) private var showMenuBarIcon = true
    @AppStorage(MenuBarMetric.storageKey) private var menuBarFigures = MenuBarMetric.defaultValue
    @State private var iconShown = true

    /// As the scan decides it (`LeftoverAlert.canTell`).
    private var canTell: Bool { iconShown || notificationsOn }

    var body: some View {
        SettingsCard(symbol: "calendar", color: Theme.sky, title: "Scheduled scan",
                     note: "Tells you when \(Bytes.format(ScheduledScan.worthwhile)) or more is safe to clean. Never cleans by itself.",
                     more: "The same scan as the Scan button, while Dustbunny runs. It waits in Low Power Mode, and one missed while Dustbunny was closed is made up later.") {
            Picker("Scheduled scan", selection: $every) {
                ForEach(ScheduledScan.Every.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if every != .never {
                Text(ScheduledScan.lastScanText(last, canTell: canTell)).foregroundStyle(Theme.ink)
                if !canTell {
                    // Without this one nothing runs at all, so it stands out from the hints below.
                    Text("It won't scan now: the menu bar icon is hidden and notifications are off, so it couldn't tell you. Turn one of them on.")
                        .font(.rounded(12.5, .bold)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                }
                if !opensAtLogin { hint("Dustbunny has to be running. Open at login, in Permissions, takes care of that.") }
                if leavesOut {
                    hint("Without Full Disk Access it skips folders in Documents, Desktop, Downloads, the cloud and other drives.")
                }
            }
        }
        // The icon comes and goes a moment after its switch, and macOS can hide it behind the notch when its figures
        // make it wider.
        .task(id: "\(showMenuBarIcon) \(menuBarFigures)") {
            for wait in iconLooks {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                iconShown = LeftoverAlert.findIcon() != nil
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.rounded(11.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
    }
}

/// One topic in Settings: an icon and title, its controls, and a short line on what they do. `more` is behind an ⓘ.
struct SettingsCard<Content: View>: View {
    let symbol: String
    let color: Color
    let title: String
    var note: String?
    var more: String?
    @ViewBuilder var content: Content

    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    IconBlob(symbol: symbol, color: color, size: 28)
                    Text(title).font(.rounded(15, .bold)).foregroundStyle(Theme.ink)
                    if let more { MoreButton(title: title, text: more) }
                }
                VStack(alignment: .leading, spacing: 10) { content }
                    .font(.rounded(13))
                if let note {
                    Text(note).font(.rounded(11.5)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The ⓘ next to a setting: the whole explanation, only for who wants it.
struct MoreButton: View {
    let title: String
    let text: String
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "info.circle").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted)
                .contentShape(Rectangle().inset(by: -5))
        }
        .buttonStyle(.plain)
        .help("More about this").accessibilityLabel("More about \(title)")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            Text(text).font(.rounded(12.5)).foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 290, alignment: .leading)
                .padding(16)
        }
    }
}

/// A switch macOS also has a say in: it shows what's so now, and a press only asks for a change.
struct SystemSwitch: View {
    let title: String
    let note: String
    var more: String?
    let isOn: Bool
    /// Only the switch: its ⓘ still says what it's for.
    var usable = true
    let press: (Bool) async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(title, isOn: Binding(get: { isOn }, set: { on in Task { await press(on) } }))
                .disabled(!usable)
            HStack(spacing: 6) {
                Text(note).font(.rounded(11.5)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if let more { MoreButton(title: title, text: more) }
            }
            .padding(.trailing, 60)
        }
    }
}

/// A button that turns into a spinner without changing size, so nothing around it moves.
struct BusyButton: View {
    let title: String
    let busy: Bool
    var tint = Theme.lavender
    let action: () -> Void

    var body: some View {
        Button { if !busy { action() } } label: {
            Text(title).opacity(busy ? 0 : 1)
                .overlay { if busy { ProgressView().controlSize(.small) } }
        }
        .buttonStyle(SoftButtonStyle(tint: tint))
        .allowsHitTesting(!busy) // not disabled, which would fade the spinner
        .accessibilityLabel(busy ? "\(title), working" : title)
    }
}

/// Text on the left, a control on the right.
struct SettingsRow<Trailing: View>: View {
    let text: String
    var muted = false
    @ViewBuilder var trailing: Trailing

    init(_ text: String, muted: Bool = false, @ViewBuilder trailing: () -> Trailing) {
        self.text = text
        self.muted = muted
        self.trailing = trailing()
    }

    var body: some View {
        HStack {
            Text(text).font(.rounded(13)).foregroundStyle(muted ? Theme.muted : Theme.ink)
            Spacer(minLength: 12)
            trailing
        }
    }
}

/// A switch on the right of its label, in the app's colours. Drawn here because macOS greys its own switch while the
/// window isn't in front, so with System Settings open every switch looked turned off or disabled.
struct SettingsToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            HStack {
                configuration.label.font(.rounded(13)).foregroundStyle(enabled ? Theme.ink : Theme.muted)
                Spacer(minLength: 12)
                Button { configuration.isOn.toggle() } label: { knob }
                    .buttonStyle(.plain)
                    .contentShape(.focusEffect, Capsule())
            }
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
        }

        private var knob: some View {
            Capsule().fill(configuration.isOn ? Theme.lavender : Theme.switchOff)
                .frame(width: 36, height: 21)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).shadow(color: .black.opacity(0.25), radius: 1, y: 0.5).padding(2)
                }
                .contentShape(Capsule())
                .opacity(enabled ? 1 : 0.45)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isOn)
        }
    }
}

/// Small choices next to each other: a filled chip is on.
struct ChipToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { Chip(configuration: configuration) }

    private struct Chip: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            let on = configuration.isOn
            Button { configuration.isOn.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: on ? "checkmark" : "plus").font(.system(size: 9, weight: .bold))
                    configuration.label.font(.rounded(12, .semibold)).lineLimit(1)
                }
                .foregroundStyle(on ? Theme.lavender : Theme.muted)
                .frame(maxWidth: .infinity).padding(.vertical, 7)
                .background(on ? Theme.lavender.opacity(0.18) : Theme.wash.opacity(0.7), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .opacity(enabled ? 1 : 0.45)
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
        }
    }
}

extension Bundle {
    /// The version people see, such as 2.1.0.
    var shortVersion: String { object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
}
