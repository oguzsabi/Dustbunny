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

    /// Without Full Disk Access, measuring other apps' containers makes macOS ask, so their size stays unknown.
    func load(folders: [URL], home: URL, fullDiskAccess: Bool) {
        guard !loading else { return }
        loading = true
        measured = false
        Task {
            let all = await Task.detached(priority: .userInitiated) { AppTraces.installedApps(in: folders) }.value
            let found = all.filter { UninstallerModel.listed($0.bundleID) }
            installed = all
            apps = found
            loading = false
            loaded = true
            // Sizes, last use and traces fill in as they're measured.
            for app in found {
                let (size, used, tr, traceSizes) = await Task.detached(priority: .utility) {
                    let tr = AppTraces.traces(of: app, home: home)
                    let ts = Dictionary(tr.compactMap { t -> (String, Int64)? in
                        let place = t.url.deletingLastPathComponent().lastPathComponent
                        if !fullDiskAccess && (place == "Containers" || place == "Group Containers") { return nil }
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
            measured = true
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
    @State private var sort = Sort.size
    @State private var open: String?

    enum Sort: String, CaseIterable { case size = "Size", name = "Name", used = "Last opened" }

    private var u: UninstallerModel { model.uninstaller }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScreenHeader(screen: .uninstaller,
                         subtitle: "Remove an app and, if you like, the files it keeps around your Mac. Everything goes to the Trash.") {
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
                        ForEach(Sort.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented).frame(width: 280)
                }
                Card(padding: 0) {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(sorted) { app in
                                AppRow(app: app, open: open == app.id) { open = open == app.id ? nil : app.id }
                                Divider().overlay(Theme.cardLine)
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

    private var sorted: [InstalledApp] {
        let list = search.isEmpty ? u.apps : u.apps.filter { $0.name.localizedCaseInsensitiveContains(search) }
        guard sort != .name, u.measured else { return list }
        switch sort {
        case .name: return list
        case .size:
            let totals = Dictionary(list.map { ($0.id, u.total($0) ?? 0) }, uniquingKeysWith: { a, _ in a })
            return list.sorted { totals[$0.id, default: 0] > totals[$1.id, default: 0] }
        case .used: return list.sorted { (u.lastUsed[$0.id] ?? .distantPast) < (u.lastUsed[$1.id] ?? .distantPast) }
        }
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
                           locked: protected ? ProtectedNote.lockHelp : nil, disabled: traces == nil || blocked) {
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
