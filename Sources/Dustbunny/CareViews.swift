import SwiftUI
import DustbunnyHelperKit
import AppKit
import DustbunnyCore

/// Runs a fixed system tool. No shell, no user text in the arguments.
enum SystemTool {
    struct Result: Equatable { let ok: Bool; let output: String }

    static func run(_ path: String, _ args: [String]) async -> Result {
        await Task.detached(priority: .userInitiated) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            // A fixed environment, so variables set from outside (launchctl setenv DEVELOPER_DIR=…) can't
            // point xcrun and friends at other programs.
            p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory()]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = out
            do { try p.run() } catch { return Result(ok: false, output: error.localizedDescription) }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return Result(ok: p.terminationStatus == 0, output: String(decoding: data, as: UTF8.self))
        }.value
    }

    /// The only commands that run with admin rights. A closed list, so no text ever reaches the AppleScript.
    enum AdminCommand: String, CaseIterable {
        case flushDNS = "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder"
        case reindexSpotlight = "/usr/bin/mdutil -E /"
        case deleteLocalSnapshots = "/usr/bin/tmutil deletelocalsnapshots /"
        case purge = "/usr/sbin/purge"

        /// What macOS's password dialog says, so it's clear what will run. Fixed text, no quotes.
        var prompt: String {
            switch self {
            case .flushDNS: return "Dustbunny wants to flush the DNS cache."
            case .reindexSpotlight: return "Dustbunny wants to rebuild the Spotlight index of your startup disk."
            case .deleteLocalSnapshots: return "Dustbunny wants to remove the Time Machine local snapshots on your startup disk. This can't be undone."
            case .purge: return "Dustbunny wants to free up inactive memory."
            }
        }
    }

    /// Runs one of the fixed maintenance commands with admin rights. macOS shows its own password dialog;
    /// Dustbunny never sees the password.
    static func runAsAdmin(_ command: AdminCommand) async -> Result {
        await run("/usr/bin/osascript", ["-e", adminScript(command)])
    }

    static func adminScript(_ command: AdminCommand) -> String {
        "do shell script \"\(command.rawValue)\" with prompt \"\(command.prompt)\" with administrator privileges"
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
        .task { items = await Task.detached { LaunchItems.list(home: AppModel.home) }.value }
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
            PickButton(picked: picked, name: LaunchItems.displayName(item), tint: Theme.peach,
                       locked: item.removable ? nil : "Not yours to remove here") { toggle(picked) }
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
            RevealButton(url: item.plist)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func toggle(_ picked: Bool) {
        if picked { return model.unpick([item.id], in: .loginItems) }
        guard item.removable, model.trashRefusal(item.plist) == nil else { return }
        model.pick(Finding(ruleID: ManualRule.launchAgent, area: .loginItems, url: item.plist,
                           title: LaunchItems.displayName(item), detail: item.plist.tildePath(home: model.home),
                           bytes: DiskSize.allocated(item.plist), safety: .review,
                           note: "Stops starting at your next login."))
    }
}

// MARK: - Maintenance

struct MaintenanceView: View {
    @Environment(AppModel.self) private var model
    @State private var snapshots: [String]?
    @State private var unavailableSims: [Simulators.Device]?
    /// Xcode hasn't finished its first-launch setup: `simctl` would start it, and macOS would ask for a password.
    @State private var xcodeNeedsSetup = false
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
        var needsAdmin: Bool { adminCommand != nil }
        /// The root helper's task for this, when it may run it. Not removing snapshots: that can't be undone, so it
        /// keeps macOS's password dialog (phase 35, Q2).
        var helperTask: AdminTask? {
            switch self {
            case .flushDNS: return .flushDNS
            case .spotlight: return .reindexSpotlight
            case .memory: return .purge
            case .launchServices, .snapshots, .simulators: return nil
            }
        }
        /// What runs through macOS's password dialog when the helper doesn't.
        var adminCommand: SystemTool.AdminCommand? {
            switch self {
            case .flushDNS: return .flushDNS
            case .spotlight: return .reindexSpotlight
            case .snapshots: return .deleteLocalSnapshots
            case .memory: return .purge
            case .launchServices, .simulators: return nil
            }
        }
        /// Whether Run shows macOS's password dialog: admin tasks, unless the helper is on and runs this one.
        func asksForPassword(helperOn: Bool) -> Bool { needsAdmin && !(helperOn && helperTask != nil) }
        var permanent: Bool { self == .snapshots || self == .simulators }
        /// Permanent tasks, and the rebuilds that leave search or "Open With" incomplete for a while, ask first.
        var asksFirst: Bool { permanent || self == .spotlight || self == .launchServices }
    }

    /// Checked once per launch.
    private static let hasDevTools: Bool = {
        FileManager.default.fileExists(atPath: "/Applications/Xcode.app")
            || FileManager.default.fileExists(atPath: "/Library/Developer/CommandLineTools/usr/bin/simctl")
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(screen: .maintenance, subtitle: "Small fixes macOS has tools for. Each runs only when you press it.") { EmptyView() }
                let shown = Self.shown(hasDevTools: Self.hasDevTools, snapshots: snapshots, sims: unavailableSims,
                                       keep: Self.kept(results: Set(model.maintenanceResults.keys), running: model.maintenanceRunning))
                ForEach(shown) { t in card(t) }
                if let line = Self.hiddenLine(shown: shown, hasDevTools: Self.hasDevTools) {
                    Text(line).font(.rounded(12)).foregroundStyle(Theme.muted)
                }
            }
            .padding(28)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .task {
            // The helper first: the counts can wait on Xcode (simctl), and the pills shouldn't.
            await HelperModel.shared.refresh()
            await refreshCounts()
        }
        .alert(confirm?.title ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button("Cancel", role: .cancel) {}
            if confirm?.permanent == true {
                Button("Remove", role: .destructive) { if let t = confirm { Task { await run(t) } } }
            } else {
                Button("Rebuild") { if let t = confirm { Task { await run(t) } } }
            }
        } message: {
            Text(Self.confirmMessage(confirm, snapshots: snapshots, sims: unavailableSims))
        }
    }

    private func card(_ t: Task_) -> some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                IconBlob(symbol: t.symbol, color: Theme.mint, size: 40)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(t.title).font(.rounded(15, .bold)).foregroundStyle(Theme.ink)
                        if t.asksForPassword(helperOn: HelperModel.shared.state == .on) {
                            Pill(text: "asks for your password", color: Theme.sky)
                        }
                        if t.permanent { Pill(text: "can't be undone", color: Theme.peach) }
                    }
                    Text(t.why).font(.rounded(13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    if t == .snapshots, let snapshots {
                        Text(snapshots.isEmpty ? "No local snapshots right now." : "\(snapshots.count) on this Mac.")
                            .font(.rounded(12, .semibold)).foregroundStyle(Theme.ink)
                    }
                    if t == .simulators, xcodeNeedsSetup {
                        Text("Not counted: Xcode hasn't finished setting up. Open Xcode once, then come back.")
                            .font(.rounded(12, .semibold)).foregroundStyle(Theme.ink)
                    } else if t == .simulators, let unavailableSims {
                        Text(unavailableSims.isEmpty ? "None right now." : "\(unavailableSims.count) found: \(unavailableSims.map(\.name).joined(separator: ", ")).")
                            .font(.rounded(12, .semibold)).foregroundStyle(Theme.ink)
                    }
                    if let r = model.maintenanceResults[t] {
                        Label(r.ok ? "Done." : "Didn't work: \(r.output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))",
                              systemImage: r.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.rounded(12, .semibold)).foregroundStyle(r.ok ? Theme.mint : Theme.peach)
                    }
                }
                Spacer()
                if model.maintenanceRunning == t {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Run") { if t.asksFirst { confirm = t } else { Task { await run(t) } } }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(!Self.canRun(t, running: model.maintenanceRunning, snapshots: snapshots, sims: unavailableSims))
                }
            }
        }
    }

    /// The tasks with something to do on this Mac. A removal goes once it's known there's nothing to remove; while that
    /// isn't known (or couldn't be found out) it stays, and so does one that ran, with its result.
    static func shown(hasDevTools: Bool, snapshots: [String]?, sims: [Simulators.Device]?, keep: Set<Task_>) -> [Task_] {
        Task_.allCases.filter { t in
            switch t {
            case .snapshots: return snapshots?.isEmpty != true || keep.contains(t)
            case .simulators: return hasDevTools && (sims?.isEmpty != true || keep.contains(t))
            default: return true
            }
        }
    }

    /// Tasks shown whatever the counts say: those with a result, and the one that's running.
    static func kept(results: Set<Task_>, running: Task_?) -> Set<Task_> { results.union([running].compactMap { $0 }) }

    static func hiddenLine(shown: [Task_], hasDevTools: Bool) -> String? {
        // Without Apple's developer tools there are no simulators to speak of.
        let none = [(Task_.snapshots, "local snapshots")] + (hasDevTools ? [(.simulators, "unavailable simulators")] : [])
        let names = none.filter { !shown.contains($0.0) }.map(\.1)
        return names.isEmpty ? nil : "Nothing to remove on this Mac: \(names.joined(separator: ", "))."
    }

    /// Run is off while another task runs (here or from an earlier visit to this screen), and for the
    /// removals until it's known there's something to remove.
    static func canRun(_ t: Task_, running: Task_?, snapshots: [String]?, sims: [Simulators.Device]?) -> Bool {
        guard running == nil else { return false }
        if t == .snapshots { return snapshots?.isEmpty == false }
        if t == .simulators { return sims?.isEmpty == false }
        return true
    }

    /// Local snapshot names from `tmutil listlocalsnapshots /`; nil if it failed, so a failure never reads as
    /// "none".
    static func snapshots(from r: SystemTool.Result) -> [String]? {
        r.ok ? r.output.split(separator: "\n").map(String.init).filter { $0.contains("com.apple.TimeMachine") } : nil
    }

    /// `simctl delete` arguments for exactly the devices the confirm listed; nil when there are none.
    static func deleteArguments(_ sims: [Simulators.Device]?) -> [String]? {
        let ids = (sims ?? []).map(\.udid)
        return ids.isEmpty ? nil : ["simctl", "delete"] + ids
    }

    /// Runs an admin task: through the root helper when it's on and may run it, else through macOS's password
    /// dialog. Once the helper is asked, it's never asked of the password dialog as well. Both ways are passed in,
    /// with no default, so a test can't reach the real password dialog by leaving one out.
    static func runAdmin(_ t: Task_, helperOn: Bool,
                         viaHelper: (AdminTask) async -> (Int32, String)?,
                         viaPassword: (SystemTool.AdminCommand) async -> SystemTool.Result) async -> SystemTool.Result {
        if helperOn, let task = t.helperTask { return helperResult(await viaHelper(task)) }
        guard let command = t.adminCommand else { return SystemTool.Result(ok: false, output: "Not an admin task.") }
        return await viaPassword(command)
    }

    /// What the helper's answer means for the card.
    static func helperResult(_ reply: (Int32, String)?) -> SystemTool.Result {
        guard let (code, output) = reply else {
            return SystemTool.Result(ok: false, output: "Dustbunny's helper didn't answer, so it may not have run. Try again.")
        }
        let refusal = HelperRefusal(code: code)
        if refusal == .none { return SystemTool.Result(ok: true, output: output) }
        let said = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return SystemTool.Result(ok: false, output: refusal == .failed && !said.isEmpty ? said : refusal.explanation)
    }

    /// osascript reports a cancelled password dialog as error -128. Only a failed run can be a cancel.
    static func outcome(_ r: SystemTool.Result) -> SystemTool.Result {
        !r.ok && r.output.contains("-128") ? SystemTool.Result(ok: false, output: "Cancelled.") : r
    }

    static func confirmMessage(_ t: Task_?, snapshots: [String]?, sims: [Simulators.Device]?) -> String {
        let unavailableSims = sims
        switch t {
        case .snapshots:
            let n = snapshots?.count ?? 0
            return "\(n) local snapshot\(n == 1 ? "" : "s") will be removed. This can't be undone; they don't go to the Trash. Your backups on other drives stay."
        case .simulators:
            let list = (unavailableSims ?? []).map(\.name)
            let names = list.prefix(8).joined(separator: ", ") + (list.count > 8 ? " and \(list.count - 8) more" : "")
            return "These will be removed with their apps and data: \(names). This can't be undone. If an iOS version is only missing for now (on a drive that isn't connected, or still downloading), they come back with it, so leave them."
        case .spotlight:
            return "Spotlight forgets its index and reads your disk again. Search, Mail search included, misses things for a few hours. Your files don't change."
        case .launchServices:
            return "macOS forgets which apps open which files and learns it again. Apps outside Applications (on another drive, or ones you built) are learned again when you next open them. Your files don't change."
        default:
            return "This can't be undone. It doesn't go to the Trash."
        }
    }

    private func refreshCounts() async {
        snapshots = Self.snapshots(from: await SystemTool.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"]))
        if Self.hasDevTools {
            let r = await Self.countSimulators(hasXcode: FileManager.default.fileExists(atPath: "/Applications/Xcode.app"),
                                               run: SystemTool.run)
            xcodeNeedsSetup = r.xcodeNeedsSetup
            unavailableSims = r.sims
        }
    }

    /// Unavailable simulators, from `simctl`. With Xcode's first-launch setup not done, `simctl` would start it and
    /// macOS would ask for a password, so it isn't run then: `-checkFirstLaunchStatus` only reads Xcode's state.
    static func countSimulators(hasXcode: Bool, run: (String, [String]) async -> SystemTool.Result)
        async -> (xcodeNeedsSetup: Bool, sims: [Simulators.Device]?) {
        if hasXcode, !(await run("/usr/bin/xcrun", ["xcodebuild", "-checkFirstLaunchStatus"])).ok { return (true, nil) }
        let sims = await run("/usr/bin/xcrun", ["simctl", "list", "devices", "unavailable", "-j"])
        return (false, sims.ok ? Simulators.unavailable(fromJSON: Data(sims.output.utf8)) : nil)
    }

    private func run(_ t: Task_) async {
        guard model.beginMaintenance(t) else { return }
        let r: SystemTool.Result
        switch t {
        case .flushDNS, .spotlight, .snapshots, .memory:
            // The helper only if it answers right now; else macOS's password dialog, as before.
            if t.helperTask != nil { await HelperModel.shared.refresh() }
            r = await Self.runAdmin(t, helperOn: HelperModel.shared.state == .on,
                                    viaHelper: HelperClient.runTask, viaPassword: SystemTool.runAsAdmin)
        case .launchServices:
            r = await SystemTool.run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                                     ["-kill", "-r", "-domain", "local", "-domain", "system", "-domain", "user"])
        case .simulators:
            // Only the devices shown in the confirm, by ID; never "unavailable", which acts on whatever is
            // unavailable at that moment.
            if let args = Self.deleteArguments(unavailableSims) {
                r = await SystemTool.run("/usr/bin/xcrun", args)
            } else {
                r = SystemTool.Result(ok: true, output: "")
            }
        }
        model.endMaintenance(t, Self.outcome(r))
        await refreshCounts()
        model.refreshDisk()
    }
}
