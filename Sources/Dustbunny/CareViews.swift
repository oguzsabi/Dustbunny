import SwiftUI
import AppKit
import DustbunnyCore

/// Runs a fixed system tool. No shell, no user text in the arguments.
enum SystemTool {
    struct Result { let ok: Bool; let output: String }

    static func run(_ path: String, _ args: [String]) async -> Result {
        await Task.detached(priority: .userInitiated) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            let out = Pipe()
            p.standardOutput = out
            p.standardError = out
            do { try p.run() } catch { return Result(ok: false, output: error.localizedDescription) }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return Result(ok: p.terminationStatus == 0, output: String(decoding: data, as: UTF8.self))
        }.value
    }

    /// Runs one of the fixed maintenance commands with admin rights. macOS shows its own password dialog;
    /// Dustbunny never sees the password.
    static func runAsAdmin(_ command: String) async -> Result {
        let script = "do shell script \"\(command)\" with administrator privileges"
        return await run("/usr/bin/osascript", ["-e", script])
    }
}

// MARK: - Login & Background Items

struct LoginItemsView: View {
    @Environment(AppModel.self) private var model
    @State private var items: [LaunchItem] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenHeader(screen: .loginItems, subtitle: "Things that start on their own when you log in or your Mac starts.") {
                    Button("Login Items settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
                    }
                    .buttonStyle(SoftButtonStyle())
                }
                Callout(symbol: "info.circle.fill", color: Theme.sky,
                        text: "Apps you open at login, and background items apps add, are switched on and off in System Settings. Below are the launch agents behind them. Your own can go to the Trash here; the others belong to an installer, so remove their app instead.")
                section("Yours", items.filter { $0.scope == .user })
                section("For everyone on this Mac", items.filter { $0.scope == .allUsers })
                section("System helpers", items.filter { $0.scope == .system })
            }
            .padding(28)
            .frame(maxWidth: 880)
            .frame(maxWidth: .infinity)
        }
        .task { items = await Task.detached { LaunchItems.list(home: FileManager.default.homeDirectoryForCurrentUser) }.value }
    }

    @ViewBuilder
    private func section(_ title: String, _ list: [LaunchItem]) -> some View {
        if !list.isEmpty {
            Card(padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.rounded(15, .bold)).foregroundStyle(Theme.ink).padding(16)
                    Divider().overlay(Theme.cardLine)
                    ForEach(list) { item in
                        LaunchRow(item: item)
                        if item.id != list.last?.id { Divider().overlay(Theme.cardLine).padding(.leading, 56) }
                    }
                }
            }
        }
    }
}

struct LaunchRow: View {
    @Environment(AppModel.self) private var model
    let item: LaunchItem

    var body: some View {
        let picked = model.selected.contains(item.id)
        HStack(spacing: 12) {
            Button { toggle(picked) } label: {
                Image(systemName: !item.removable ? "lock.circle" : picked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(!item.removable ? Theme.muted.opacity(0.4) : picked ? Theme.peach : Theme.muted.opacity(0.5))
            }
            .buttonStyle(.plain)
            .disabled(!item.removable)
            .help(item.removable ? "Pick to move to the Trash" : "Not yours to remove here")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(LaunchItems.displayName(item)).font(.rounded(13.5, .semibold)).foregroundStyle(Theme.ink)
                    if item.isBroken { Pill(text: "its program is gone", color: Theme.peach) }
                    if item.runsAtLoad { Pill(text: "at login", color: Theme.sky) }
                    if item.keepsAlive { Pill(text: "always running", color: Theme.lavender) }
                    if item.disabled { Pill(text: "off", color: Theme.muted) }
                }
                Text(item.label).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted).lineLimit(1)
                if let p = item.program {
                    Text(p).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Theme.muted.opacity(0.8))
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            Button { model.reveal(item.plist) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless).help("Show in Finder")
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func toggle(_ picked: Bool) {
        if picked {
            model.selected.remove(item.id)
            model.extra.removeAll { $0.id == item.id }
            return
        }
        guard item.removable, model.trashRefusal(item.plist) == nil else { return }
        model.extra.removeAll { $0.id == item.id }
        model.extra.append(Finding(ruleID: "launch-agent", area: .loginItems, url: item.plist,
                                   title: LaunchItems.displayName(item), detail: item.plist.tildePath(home: model.home),
                                   bytes: DiskSize.allocated(item.plist), safety: .review,
                                   note: "Stops starting at your next login."))
        model.selected.insert(item.id)
    }
}

// MARK: - Maintenance

struct MaintenanceView: View {
    @Environment(AppModel.self) private var model
    @State private var running: Task_?
    @State private var results: [Task_: SystemTool.Result] = [:]
    @State private var snapshots: [String]?
    @State private var unavailableSims: Int?
    @State private var confirm: Task_?

    enum Task_: String, CaseIterable, Identifiable {
        case flushDNS, spotlight, launchServices, snapshots, simulators, memory
        var id: String { rawValue }
        var title: String {
            switch self {
            case .flushDNS: return "Flush the DNS cache"
            case .spotlight: return "Rebuild the Spotlight index"
            case .launchServices: return "Rebuild the “Open With” list"
            case .snapshots: return "Remove Time Machine local snapshots"
            case .simulators: return "Remove unavailable simulators"
            case .memory: return "Free up inactive memory"
            }
        }
        var why: String {
            switch self {
            case .flushDNS: return "Fixes websites that won't load after a network change."
            case .spotlight: return "Fixes search that misses files. Spotlight re-reads your disk for a while afterwards."
            case .launchServices: return "Fixes duplicate apps in “Open With” and wrong default apps."
            case .snapshots: return "macOS keeps hourly copies on your disk until your next backup. They hold space that \"System Data\" shows. Your Time Machine backups on other drives stay."
            case .simulators: return "Simulators for iOS versions no longer installed. They can't run anymore."
            case .memory: return "Clears memory macOS keeps for files it read lately. Rarely needed; macOS does this itself."
            }
        }
        var symbol: String {
            switch self {
            case .flushDNS: return "network"
            case .spotlight: return "magnifyingglass"
            case .launchServices: return "square.grid.2x2"
            case .snapshots: return "clock.arrow.circlepath"
            case .simulators: return "iphone.slash"
            case .memory: return "memorychip"
            }
        }
        var needsAdmin: Bool { [.flushDNS, .spotlight, .snapshots, .memory].contains(self) }
        var permanent: Bool { self == .snapshots || self == .simulators }
    }

    private var hasDevTools: Bool {
        FileManager.default.fileExists(atPath: "/Applications/Xcode.app")
            || FileManager.default.fileExists(atPath: "/Library/Developer/CommandLineTools/usr/bin/simctl")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(screen: .maintenance, subtitle: "Small fixes macOS has tools for. Each runs only when you press it.") { EmptyView() }
                ForEach(Task_.allCases.filter { $0 != .simulators || hasDevTools }) { t in card(t) }
            }
            .padding(28)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .task { await refreshCounts() }
        .alert(confirm?.title ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { if let t = confirm { Task { await run(t) } } }
        } message: {
            Text("This can't be undone. They don't go to the Trash.")
        }
    }

    private func card(_ t: Task_) -> some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                IconBlob(symbol: t.symbol, color: Theme.mint, size: 40)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(t.title).font(.rounded(15, .bold)).foregroundStyle(Theme.ink)
                        if t.needsAdmin { Pill(text: "asks for your password", color: Theme.sky) }
                        if t.permanent { Pill(text: "can't be undone", color: Theme.peach) }
                    }
                    Text(t.why).font(.rounded(13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    if t == .snapshots, let snapshots {
                        Text(snapshots.isEmpty ? "No local snapshots right now." : "\(snapshots.count) on this Mac.")
                            .font(.rounded(12, .semibold)).foregroundStyle(Theme.ink)
                    }
                    if t == .simulators, let unavailableSims {
                        Text(unavailableSims == 0 ? "None right now." : "\(unavailableSims) found.")
                            .font(.rounded(12, .semibold)).foregroundStyle(Theme.ink)
                    }
                    if let r = results[t] {
                        Label(r.ok ? "Done." : "Didn't work: \(r.output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))",
                              systemImage: r.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.rounded(12, .semibold)).foregroundStyle(r.ok ? Theme.mint : Theme.peach)
                    }
                }
                Spacer()
                if running == t {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Run") { if t.permanent { confirm = t } else { Task { await run(t) } } }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(running != nil || (t == .snapshots && snapshots?.isEmpty == true)
                                  || (t == .simulators && unavailableSims == 0))
                }
            }
        }
    }

    private func refreshCounts() async {
        let snap = await SystemTool.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"])
        snapshots = snap.output.split(separator: "\n").map(String.init).filter { $0.contains("com.apple.TimeMachine") }
        if hasDevTools {
            let sims = await SystemTool.run("/usr/bin/xcrun", ["simctl", "list", "devices", "unavailable"])
            unavailableSims = sims.ok ? sims.output.split(separator: "\n").filter { $0.contains("(unavailable") }.count : nil
        }
    }

    private func run(_ t: Task_) async {
        running = t
        let r: SystemTool.Result
        switch t {
        case .flushDNS: r = await SystemTool.runAsAdmin("dscacheutil -flushcache; killall -HUP mDNSResponder")
        case .spotlight: r = await SystemTool.runAsAdmin("mdutil -E /")
        case .snapshots: r = await SystemTool.runAsAdmin("tmutil deletelocalsnapshots /")
        case .memory: r = await SystemTool.runAsAdmin("purge")
        case .launchServices:
            r = await SystemTool.run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                                     ["-kill", "-r", "-domain", "local", "-domain", "system", "-domain", "user"])
        case .simulators: r = await SystemTool.run("/usr/bin/xcrun", ["simctl", "delete", "unavailable"])
        }
        // osascript reports a cancelled password dialog as error -128.
        results[t] = r.output.contains("-128") ? SystemTool.Result(ok: false, output: "Cancelled.") : r
        running = nil
        await refreshCounts()
        model.refreshDisk()
    }
}
