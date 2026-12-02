import SwiftUI
import AppKit
import DustbunnyCore

@Observable
@MainActor
final class UninstallerModel {
    var apps: [InstalledApp] = []
    var sizes: [String: Int64] = [:]
    var lastUsed: [String: Date] = [:]
    var traces: [String: [AppTrace]] = [:]
    var loading = false
    var loaded = false
    /// Sizes are all in; until then the list stays in name order so rows don't jump under the pointer.
    var measured = false

    /// Apple apps that come with macOS can't be removed; these can, and the App Store brings them back.
    nonisolated static let removableApple: Set<String> = [
        "com.apple.iMovieApp", "com.apple.garageband10", "com.apple.iWork.Keynote", "com.apple.iWork.Pages",
        "com.apple.iWork.Numbers", "com.apple.FinalCut", "com.apple.logic10", "com.apple.motionapp",
        "com.apple.Compressor", "com.apple.dt.Xcode", "com.apple.configurator.ui",
    ]

    /// Without Full Disk Access, measuring other apps' containers makes macOS ask, so their size stays unknown.
    func load(folders: [URL], home: URL, fullDiskAccess: Bool) {
        guard !loading else { return }
        loading = true
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                AppTraces.installedApps(in: folders).filter {
                    (!$0.bundleID.hasPrefix("com.apple.") || Self.removableApple.contains($0.bundleID))
                        && !$0.bundleID.lowercased().contains("dustbunny")
                }
            }.value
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
        apps.removeAll { paths.contains(PathGuardResolved.path($0.url)) }
        for (k, list) in traces { traces[k] = list.filter { !paths.contains(PathGuardResolved.path($0.url)) } }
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
                         subtitle: "Remove an app and the files it keeps around your Mac. Everything goes to the Trash.") { EmptyView() }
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
        .onAppear { if !u.loaded { u.load(folders: model.applicationFolders, home: model.home, fullDiskAccess: model.hasFullDiskAccess) } }
    }

    private var sorted: [InstalledApp] {
        let list = search.isEmpty ? u.apps : u.apps.filter { $0.name.localizedCaseInsensitiveContains(search) }
        switch sort {
        case .name: return list
        case _ where !u.measured: return list
        case .size: return list.sorted { (u.total($0) ?? 0) > (u.total($1) ?? 0) }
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
        let blocked = model.running.contains { $0.bundleID == app.bundleID } ? app.name : nil
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { if let traces { model.toggleUninstall(app, traces: traces) } } label: {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(picked ? Theme.sky : Theme.muted.opacity(0.5))
                }
                .buttonStyle(.plain)
                .disabled(traces == nil || blocked != nil)
                .accessibilityLabel("\(picked ? "Picked" : "Not picked"): \(app.name)")

                Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(app.name).font(.rounded(14, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                        if let v = app.version { Text(v).font(.rounded(11)).foregroundStyle(Theme.muted) }
                    }
                    if let blocked {
                        Label("Quit \(blocked) first", systemImage: "hand.raised.fill")
                            .font(.rounded(12, .semibold)).foregroundStyle(Theme.peach)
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
            Button {
                if picked { model.selected.remove(id) } else if inList { model.selected.insert(id) }
            } label: {
                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(picked ? Theme.sky : Theme.muted.opacity(0.5))
            }
            .buttonStyle(.plain)
            .disabled(!inList || label != nil)
            VStack(alignment: .leading, spacing: 1) {
                Text(label ?? url.lastPathComponent).font(.rounded(12.5, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(url.deletingLastPathComponent().tildePath(home: model.home))
                    .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
            }
            if !exact { Pill(text: "Same name, check", color: Theme.peach) }
            Spacer()
            Button { model.reveal(url) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless).help("Show in Finder")
            Text(bytes > 0 ? Bytes.format(bytes) : "–").font(.rounded(12, .semibold)).monospacedDigit().foregroundStyle(Theme.muted)
                .frame(width: 70, alignment: .trailing)
        }
        .padding(.leading, 60).padding(.trailing, 16).padding(.vertical, 6)
    }
}
