import SwiftUI
import AppKit
import DustbunnyCore

@Observable
@MainActor
final class UninstallerModel {
    var apps: [InstalledApp] = []
    /// Every app found, macOS's and Dustbunny too: what they use is never another app's data.
    var installed: [InstalledApp] = []
    var sizes: [String: Int64] = [:]
    var lastUsed: [String: Date] = [:]
    var traces: [String: [AppTrace]] = [:]
    var loading = false
    var loaded = false
    /// Sizes are all in; until then the list stays in name order so rows don't jump under the pointer.
    var measured = false

    /// Whether the Uninstaller offers the app: not macOS's own (unless it can go), and not Dustbunny itself, by its
    /// exact bundle ID. Another developer's app with "dustbunny" in its ID is listed like any other (code review,
    /// 2026-12-18).
    nonisolated static func listed(_ bundleID: String, own: String = Bundle.main.bundleIdentifier ?? CLI.domain) -> Bool {
        let id = bundleID.lowercased()
        return (!AppTraces.isApple(id) || AppTraces.removableApple.contains(bundleID))
            && id != own.lowercased() && id != CLI.domain
    }

    /// The apps asked for in Finder, the latest first: shown on top until Look again or another screen.
    private(set) var asked: [String] = []
    /// Counts the requests, so the view follows one for an app that is on top already.
    private(set) var askedCount = 0
    /// The app whose files show, by ID. Here and not in the view, so a view that opens on a request shows it from its
    /// first layout: opened right after that, the row left the search field and "Sort by" out of place.
    var open: String?
    /// Apps still to measure, by ID.
    private var toMeasure: Set<String> = []
    private var measuring = false
    /// The look through the folders under way: the next one waits for it, so an older list never replaces a newer one.
    private var listing: Task<Void, Never>?

    func load(folders: [URL], home: URL, fullDiskAccess: Bool) {
        guard !loading else { return }
        forgetAsked()
        loading = true
        measured = false
        Task {
            await list(folders: folders)
            measured = false
            toMeasure = Set(apps.map(\.id))
            await measureRest(home: home, fullDiskAccess: fullDiskAccess)
        }
    }

    /// Finds the apps again. What's known of those that are still the same stays.
    func list(folders: [URL]) async {
        loading = true
        let before = listing
        let task = Task {
            await before?.value
            let all = await Task.detached(priority: .userInitiated) { AppTraces.installedApps(in: folders) }.value
            let found = all.filter { UninstallerModel.listed($0.bundleID) }
            // One that wasn't there, or is another version, is measured; what an earlier one in its place had is forgotten.
            for app in Set(found).subtracting(apps) { measureAgain(app) }
            // After a Put back (`loaded` is off) what's known may miss what came back.
            if !loaded {
                measured = false
                toMeasure.formUnion(found.map(\.id))
            }
            installed = all
            apps = found
            loading = false
            loaded = true
        }
        listing = task
        await task.value
    }

    /// Forgets an app's size and files until it's measured: its row shows that, and can't be picked meanwhile.
    func measureAgain(_ app: InstalledApp) {
        sizes[app.id] = nil
        traces[app.id] = nil
        toMeasure.insert(app.id)
    }

    /// Sizes, last use and traces fill in as they're measured, one app at a time, in the list's order.
    func measureRest(home: URL, fullDiskAccess: Bool) async {
        // The one under way takes what was added since.
        guard !measuring else { return }
        measuring = true
        while let app = apps.first(where: { toMeasure.contains($0.id) }) {
            await measure(app, home: home, fullDiskAccess: fullDiskAccess)
        }
        measuring = false
        measured = true
    }

    /// Without Full Disk Access, measuring other apps' containers makes macOS ask, and so do your contacts, which an app
    /// named AddressBook would point at: the size of those stays unknown.
    func measure(_ app: InstalledApp, home: URL, fullDiskAccess: Bool) async {
        toMeasure.remove(app.id)
        let (size, used, tr, traceSizes) = await Task.detached(priority: .utility) {
            let tr = AppTraces.traces(of: app, home: home)
            let ts = Dictionary(tr.compactMap { t -> (String, Int64)? in
                if !fullDiskAccess && AppModel.asksFirst(t.url) { return nil }
                return (t.url.path, DiskSize.allocated(t.url))
            }, uniquingKeysWith: { a, _ in a })
            let used = NSMetadataItem(url: app.url)?.value(forAttribute: "kMDItemLastUsedDate") as? Date
            return (DiskSize.allocated(app.url), used, tr, ts)
        }.value
        sizes[app.url.path] = size
        for (k, v) in traceSizes { sizes[k] = v }
        lastUsed[app.url.path] = used
        traces[app.url.path] = tr
    }

    /// Shows these apps on top, before the ones asked for earlier.
    func ask(for apps: [InstalledApp]) {
        let ids = apps.map(\.id)
        asked = ids + asked.filter { !ids.contains($0) }
        open = ids.first
        askedCount += 1
    }

    func forgetAsked() {
        if !asked.isEmpty { asked = [] }
    }

    /// What the screen says instead of its usual line while apps asked for in Finder are on top: that they are, and what
    /// to press. Any program can send the request, so it never says that the person chose them, and says how to undo it.
    /// `hidden` are the apps hidden with "Never show this again": Clean up leaves those, ticked or not.
    func askedLine(selected: Set<String>, hidden: Set<String>) -> String? {
        let rows = apps.filter { asked.contains($0.id) }
        guard !rows.isEmpty else { return nil }
        let one = rows.count == 1, them = one ? "The app on top is" : "The apps on top are"
        let calm = "Nothing moves until you confirm."
        if rows.allSatisfy({ hidden.contains($0.id) }) {
            return "\(them) hidden with “Never show this again”, so Clean up leaves \(one ? "it" : "them"). You can change that in Settings."
        }
        if rows.contains(where: { traces[$0.id] == nil }) { return "\(them) here for “Uninstall with Dustbunny”, being measured. \(calm)" }
        let picked = rows.filter { selected.contains($0.id) && !hidden.contains($0.id) }.count
        if picked == 0 { return "\(them) here for “Uninstall with Dustbunny”, but not picked. \(calm)" }
        return (picked == rows.count ? "\(them) picked" : "Some of the apps on top are picked")
            + ", for “Uninstall with Dustbunny”. Want \(one ? "it" : "them") gone? Press Clean up. Didn't ask for this? Untick \(one ? "it" : "them")."
    }

    /// Whether an app's tick is off: until it's measured, or while it's open. One that's picked can always be unpicked.
    nonisolated static func tickIsOff(picked: Bool, measured: Bool, open: Bool) -> Bool { !measured || (open && !picked) }

    enum Sort: String, CaseIterable { case size = "Size", name = "Name", used = "Last opened" }

    /// The list as it's shown: what the search leaves, sorted, with the apps asked for in Finder on top.
    func shown(search: String, sort: Sort) -> [InstalledApp] {
        let list = sorted(search.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(search) }, by: sort)
        guard !asked.isEmpty else { return list }
        let byID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return asked.compactMap { byID[$0] } + list.filter { !asked.contains($0.id) }
    }

    private func sorted(_ list: [InstalledApp], by sort: Sort) -> [InstalledApp] {
        guard sort != .name, measured else { return list }
        switch sort {
        case .name: return list
        case .size:
            let totals = Dictionary(list.map { ($0.id, total($0) ?? 0) }, uniquingKeysWith: { a, _ in a })
            return list.sorted { totals[$0.id, default: 0] > totals[$1.id, default: 0] }
        case .used: return list.sorted { (lastUsed[$0.id] ?? .distantPast) < (lastUsed[$1.id] ?? .distantPast) }
        }
    }

    func total(_ app: InstalledApp) -> Int64? {
        guard let s = sizes[app.url.path], let tr = traces[app.url.path] else { return nil }
        return s + tr.reduce(0) { $0 + (sizes[$1.url.path] ?? 0) }
    }

    func removeTrashed(_ paths: Set<String>) {
        apps.removeAll { Cleaner.isGone(PathGuard.resolveParent($0.url).path, in: paths) }
        installed.removeAll { Cleaner.isGone(PathGuard.resolveParent($0.url).path, in: paths) }
        for (k, list) in traces { traces[k] = list.filter { !Cleaner.isGone(PathGuard.resolveParent($0.url).path, in: paths) } }
    }
}

struct UninstallerView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var sort = UninstallerModel.Sort.size

    private var u: UninstallerModel { model.uninstaller }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScreenHeader(screen: .uninstaller,
                         subtitle: "Remove an app and, if you like, the files it keeps around your Mac. Everything goes to the Trash.",
                         instead: u.askedLine(selected: model.selected, hidden: model.ignored)) {
                if u.measured {
                    Button("Look again") { u.load(folders: model.applicationFolders, home: model.home, fullDiskAccess: model.hasFullDiskAccess) }
                        .buttonStyle(SoftButtonStyle())
                }
            }
            OldAppDataNote()
            if !u.loaded {
                EmptyState(mood: u.loading ? .busy : .calm, title: u.loading ? "Finding your apps…" : "Your apps",
                           text: "") { if u.loading { ProgressView().controlSize(.small) } }
            } else {
                HStack {
                    TextField("Search apps", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                    if !u.measured {
                        ProgressView().controlSize(.small)
                        Text("Measuring…").font(.rounded(12)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Picker("Sort by", selection: $sort) {
                        ForEach(UninstallerModel.Sort.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented).frame(width: 280)
                }
                Card(padding: 0) {
                    ScrollViewReader { list in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(u.shown(search: search, sort: sort)) { app in
                                    AppRow(app: app, open: u.open == app.id) { u.open = u.open == app.id ? nil : app.id }
                                    Divider().overlay(Theme.cardLine)
                                }
                            }
                        }
                        // A view that opens on a request has nothing to clear and starts at the top.
                        .onChange(of: u.askedCount) {
                            search = ""
                            // Once the whole list is back.
                            DispatchQueue.main.async {
                                if let first = u.asked.first { list.scrollTo(first, anchor: .top) }
                            }
                        }
                    }
                }
            }
        }
        .padding(28)
        .frame(maxWidth: 880)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // On opening, and again after a Put back (which may have brought an app back) while it's on screen.
        .task(id: model.putBackCount) { if !u.loaded { u.load(folders: model.applicationFolders, home: model.home, fullDiskAccess: model.hasFullDiskAccess) } }
    }
}

struct AppRow: View {
    @Environment(AppModel.self) private var model
    let app: InstalledApp
    let open: Bool
    let toggleOpen: () -> Void
    @State private var hover = false

    var body: some View {
        let u = model.uninstaller
        let picked = model.selected.contains(app.id)
        let traces = u.traces[app.id]
        // The same check the pick makes, so a row that can't be picked always says why.
        let openApps = model.openApps(for: model.uninstallFinding(app))
        let blocked = !openApps.isEmpty
        let protected = !blocked && model.needsPassword(app.url)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                PickButton(picked: picked, name: app.name, tint: Theme.sky, size: 20,
                           locked: protected ? ProtectedNote.lockHelp : nil,
                           disabled: UninstallerModel.tickIsOff(picked: picked, measured: traces != nil, open: blocked)) {
                    if let traces { model.toggleUninstall(app, traces: traces) }
                }

                Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(app.name).font(.rounded(14, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                        if let v = app.version { Text(v).font(.rounded(11)).foregroundStyle(Theme.muted) }
                    }
                    if blocked {
                        OpenAppNote(apps: openApps)
                    } else if protected {
                        ProtectedNote(finding: model.uninstallFinding(app), findData: { model.movableData(of: app, traces: traces ?? []) })
                    } else if let used = u.lastUsed[app.id] {
                        Text("Last opened \(used.formatted(.relative(presentation: .named)))")
                            .font(.rounded(12)).foregroundStyle(Theme.muted)
                    } else if traces != nil {
                        Text("No record of you opening it").font(.rounded(12)).foregroundStyle(Theme.muted)
                    }
                }
                Spacer()
                if let traces, !traces.isEmpty {
                    Button(action: toggleOpen) {
                        Label("\(traces.count) related", systemImage: open ? "chevron.up" : "chevron.down")
                            .font(.rounded(12, .semibold))
                    }
                    .buttonStyle(.borderless)
                }
                if let total = u.total(app) {
                    Text(Bytes.format(total)).font(.rounded(14, .bold)).monospacedDigit().foregroundStyle(Theme.ink)
                        .frame(width: 80, alignment: .trailing)
                } else {
                    ProgressView().controlSize(.mini).frame(width: 80, alignment: .trailing)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(hover ? Theme.wash.opacity(0.6) : .clear)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture(perform: toggleOpen)
            .contextMenu { Button("Show in Finder") { model.reveal(app.url) } }

            if open, let traces {
                VStack(spacing: 0) {
                    TraceRow(url: app.url, label: "The app", bytes: u.sizes[app.id] ?? 0, exact: true)
                    ForEach(traces, id: \.url) { t in
                        TraceRow(url: t.url, label: nil, bytes: u.sizes[t.url.path] ?? 0, exact: t.exact)
                    }
                    Text("Settings files in Library/Preferences stay, so a reinstall picks up where you left off.")
                        .font(.rounded(11)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 60).padding(.vertical, 8)
                }
                .background(Theme.wash.opacity(0.35))
            }
        }
    }
}

/// Data of apps deleted earlier, with the way to it: the list itself is on the Leftovers screen.
struct OldAppDataNote: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = model.items(in: .leftovers)
        Group {
            if !items.isEmpty {
                let bytes = items.reduce(0) { $0 + $1.bytes }
                Card(padding: 14) {
                    HStack(spacing: 12) {
                        IconBlob(symbol: Theme.symbol(.leftovers), color: Theme.color(.leftovers), size: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Data from apps you deleted").font(.rounded(14, .semibold)).foregroundStyle(Theme.ink)
                            Text("\(items.count) item\(items.count == 1 ? "" : "s"), \(Bytes.format(bytes)), still on your Mac")
                                .font(.rounded(12)).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Button("Show") { model.go(.area(.leftovers)) }
                            .buttonStyle(SoftButtonStyle(tint: Theme.color(.leftovers)))
                            .accessibilityLabel("Show data from apps you deleted")
                    }
                }
            }
        }
        .task { await model.lookForLeftovers() }
    }
}

/// One file that belongs to an app. Can be picked on its own once the app is picked.
struct TraceRow: View {
    @Environment(AppModel.self) private var model
    let url: URL
    let label: String?
    let bytes: Int64
    let exact: Bool

    var body: some View {
        let id = url.path
        let inList = model.extra.contains { $0.area == .uninstall && $0.id == id }
        let picked = model.selected.contains(id)
        HStack(spacing: 10) {
            PickButton(picked: picked, name: label ?? url.lastPathComponent, tint: Theme.sky, size: 14, disabled: !inList || label != nil) {
                if picked { model.selected.remove(id) } else if inList { model.selected.insert(id) }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(label ?? url.lastPathComponent).font(.rounded(12.5, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(url.deletingLastPathComponent().tildePath(home: model.home))
                    .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
            }
            if !exact { Pill(text: "Check first", color: Theme.peach) }
            Spacer()
            RevealButton(url: url)
            Text(bytes > 0 ? Bytes.format(bytes) : "–").font(.rounded(12, .semibold)).monospacedDigit().foregroundStyle(Theme.muted)
                .frame(width: 70, alignment: .trailing)
        }
        .padding(.leading, 60).padding(.trailing, 16).padding(.vertical, 6)
    }
}
