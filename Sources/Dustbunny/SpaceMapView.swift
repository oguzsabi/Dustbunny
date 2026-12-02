import SwiftUI
import Charts
import AppKit
import DustbunnyCore

@Observable
@MainActor
final class SpaceMapModel {
    var root: SpaceNode?
    var current: SpaceNode?
    var scanning = false
    var progress: SpaceMapProgress? { didSet { lastProgressAt = Date() } }
    /// When the scan last moved; a long pause usually means macOS is showing a permission dialog.
    var lastProgressAt = Date()
    /// Bumped when the tree changes in place, so views refresh.
    var revision = 0
    /// Folders a scan doesn't walk into on its own.
    var avoid: [String: SpaceMapScanner.SkipReason] = [:]
    private var task: Task<Void, Never>?

    func start(_ url: URL) {
        cancel()
        scanning = true
        progress = nil
        lastProgressAt = Date()
        root = nil
        current = nil
        let avoid = self.avoid
        task = Task {
            let tree = await Task.detached(priority: .userInitiated) {
                SpaceMapScanner.scan(url, avoid: avoid) { p in Task { @MainActor in self.progress = p } }
            }.value
            guard !Task.isCancelled else { return }
            self.root = tree
            self.current = tree
            self.scanning = false
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        scanning = false
    }

    func open(_ node: SpaceNode) {
        guard node.isDirectory else { return }
        current = node
        // Skipped folders wait for "Look inside", since that's when macOS asks.
        if node.notExpanded && node.skipped == nil { deeper(node) }
    }

    func deeper(_ node: SpaceNode) {
        scanning = true
        progress = nil
        let url = node.url
        let avoid = self.avoid
        task = Task {
            let sub = await Task.detached(priority: .userInitiated) {
                SpaceMapScanner.scan(url, avoid: avoid) { p in Task { @MainActor in self.progress = p } }
            }.value
            guard !Task.isCancelled else { return }
            node.graft(sub)
            self.scanning = false
            self.revision += 1
        }
    }

    var trail: [SpaceNode] {
        var out: [SpaceNode] = []
        var n = current
        while let node = n { out.insert(node, at: 0); n = node.parent }
        return out
    }

    /// Drops items that went to the Trash from the map.
    func removeTrashed(_ paths: Set<String>) {
        guard let root else { return }
        for p in paths {
            if let node = root.node(at: URL(fileURLWithPath: p)), let parent = node.parent {
                parent.remove(node)
                if current === node { current = parent }
            }
        }
        revision += 1
    }
}

struct SpaceMapView: View {
    @Environment(AppModel.self) private var model
    private var map: SpaceMapModel { model.spaceMap }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScreenHeader(screen: .spaceMap, subtitle: "See what's taking up space, folder by folder.") {
                if map.root != nil && !map.scanning {
                    Menu {
                        startButtons
                    } label: {
                        Label("Map another place", systemImage: "scope")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
            if map.scanning {
                scanningState
            } else if let current = map.current {
                content(current)
            } else {
                intro
            }
        }
        .padding(28)
        .frame(maxWidth: 980)
        .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var startButtons: some View {
        Button("Home folder") { map.start(model.home) }
        Button("Whole disk (Macintosh HD)") { map.start(URL(fileURLWithPath: "/")) }
        Button("Choose a folder…") { chooseFolder() }
    }

    private var intro: some View {
        EmptyState(mood: .calm, title: "Map your disk",
                   text: "I'll measure every folder and show you where the space goes. Looking only; nothing moves unless you pick it.") {
            HStack {
                Button("Map my home folder") { map.start(model.home) }.buttonStyle(BubbleButtonStyle())
                Button("Whole disk") { map.start(URL(fileURLWithPath: "/")) }.buttonStyle(SoftButtonStyle())
                Button("Choose…") { chooseFolder() }.buttonStyle(SoftButtonStyle())
            }
        }
    }

    private var scanningState: some View {
        VStack(spacing: 14) {
            DustBunny(mood: .busy, size: 110)
            Text("Measuring…").font(.rounded(20, .bold)).foregroundStyle(Theme.ink)
            if let p = map.progress {
                Text("\(Bytes.format(p.bytes)) in \(p.items.formatted()) items")
                    .font(.rounded(14, .semibold)).foregroundStyle(Theme.muted).monospacedDigit()
                Text(URL(fileURLWithPath: p.currentFolder).tildePath(home: model.home))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 460)
            }
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                if ctx.date.timeIntervalSince(map.lastProgressAt) > 6 {
                    Callout(symbol: "hand.raised.fill", color: Theme.sky,
                            text: "Still waiting. If macOS is showing a permission dialog, answer it and I'll carry on.")
                        .frame(maxWidth: 460)
                }
            }
            Button("Stop") { map.cancel() }.buttonStyle(SoftButtonStyle(tint: Theme.pink))
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 30)
    }

    private func content(_ node: SpaceNode) -> some View {
        let _ = map.revision
        return VStack(alignment: .leading, spacing: 14) {
            breadcrumbs
            if let reason = node.skipped {
                skippedCard(node, reason)
            } else if node.incomplete && !model.hasFullDiskAccess {
                Callout(symbol: "lock.fill", color: Theme.peach,
                        text: "Some folders here are hidden from Dustbunny, so the real size is bigger. Turn on Full Disk Access to see them.")
            }
            if node.skipped == nil {
            HStack(alignment: .top, spacing: 18) {
                Card {
                    VStack(spacing: 10) {
                        Donut(node: node)
                            .frame(width: 220, height: 220)
                        Text(node.name).font(.rounded(15, .bold)).foregroundStyle(Theme.ink).lineLimit(1)
                        Text(Bytes.format(node.bytes)).font(.rounded(13)).foregroundStyle(Theme.muted)
                        Button("Show in Finder") { model.reveal(node.url) }.buttonStyle(SoftButtonStyle())
                    }
                }
                .frame(width: 270)

                Card(padding: 0) {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            let kids = node.children
                            ForEach(kids) { child in
                                SpaceRow(node: child, parentBytes: max(node.bytes, 1))
                                Divider().overlay(Theme.cardLine)
                            }
                            if node.looseCount > 0 {
                                HStack {
                                    Image(systemName: "doc.on.doc").frame(width: 28).foregroundStyle(Theme.muted)
                                    Text("\(node.looseCount.formatted()) smaller files").font(.rounded(13)).foregroundStyle(Theme.muted)
                                    Spacer()
                                    Text(Bytes.format(node.looseBytes)).font(.rounded(13, .semibold)).foregroundStyle(Theme.muted)
                                }
                                .padding(.horizontal, 16).padding(.vertical, 10)
                            }
                            if kids.isEmpty && node.looseCount == 0 {
                                Text(node.incomplete ? "Dustbunny can't look inside this folder." : "This folder is empty.")
                                    .font(.rounded(13)).foregroundStyle(Theme.muted).padding(30)
                            }
                        }
                    }
                }
            }
            }
        }
    }

    private func skippedCard(_ node: SpaceNode, _ reason: SpaceMapScanner.SkipReason) -> some View {
        EmptyState(mood: .calm, title: reason == .cloud ? "This is in the cloud" : "macOS asks first",
                   text: reason == .cloud
                    ? "Files kept only in the cloud take no space on this Mac. Looking inside can make some of them download."
                    : "macOS will ask whether Dustbunny may look in \(node.name). Say OK and I'll measure it. With Full Disk Access on, it won't ask.") {
            HStack {
                Button(reason == .cloud ? "Look anyway" : "Look inside") { map.deeper(node) }.buttonStyle(BubbleButtonStyle())
                if reason == .asksFirst && !model.hasFullDiskAccess {
                    Button("Full Disk Access…") { model.showFullDiskAccessHelp = true }.buttonStyle(SoftButtonStyle())
                }
            }
        }
    }

    private var breadcrumbs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(map.trail.enumerated()), id: \.offset) { i, n in
                    if i > 0 { Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.muted) }
                    Button(i == 0 ? (n.url.tildePath(home: model.home) == "~" ? "Home" : n.url.tildePath(home: model.home)) : n.name) { map.current = n }
                        .buttonStyle(.plain)
                        .font(.rounded(13, i == map.trail.count - 1 ? .bold : .medium))
                        .foregroundStyle(i == map.trail.count - 1 ? Theme.ink : Theme.lavender)
                }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { map.start(url) }
    }
}

struct SpaceRow: View {
    @Environment(AppModel.self) private var model
    let node: SpaceNode
    let parentBytes: Int64
    @State private var hover = false

    var body: some View {
        let refusal = model.trashRefusal(node.url)
        let picked = model.selected.contains(node.url.path)
        HStack(spacing: 12) {
            Button { model.toggleSpaceItem(node) } label: {
                Image(systemName: refusal != nil ? "lock.circle" : picked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(refusal != nil ? Theme.muted.opacity(0.4) : picked ? Theme.lavender : Theme.muted.opacity(0.5))
            }
            .buttonStyle(.plain)
            .disabled(refusal != nil)
            .help(refusal ?? "Pick to move to the Trash")
            .accessibilityLabel("\(picked ? "Picked" : "Not picked"): \(node.name)")

            Image(nsImage: NSWorkspace.shared.icon(forFile: node.url.path))
                .resizable().frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(node.name).font(.rounded(13.5, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                    if node.skipped == .asksFirst { Pill(text: "macOS asks first", color: Theme.sky) }
                    else if node.skipped == .cloud { Pill(text: "in the cloud", color: Theme.sky) }
                    else if node.incomplete { Pill(text: "partly hidden", color: Theme.peach) }
                }
                GeometryReader { g in
                    Capsule().fill(Theme.wash)
                        .overlay(alignment: .leading) {
                            Capsule().fill(LinearGradient(colors: [Theme.lavender, Theme.pink], startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(3, g.size.width * Double(node.bytes) / Double(parentBytes)))
                        }
                }
                .frame(height: 5)
            }
            Spacer(minLength: 8)
            if hover {
                Button { model.reveal(node.url) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless).help("Show in Finder").accessibilityLabel("Show in Finder")
            }
            Text(node.skipped != nil ? "–" : Bytes.format(node.bytes)).font(.rounded(13, .bold)).monospacedDigit().foregroundStyle(Theme.ink)
                .frame(width: 80, alignment: .trailing)
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                .foregroundStyle(node.isDirectory ? Theme.muted : .clear)
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(hover ? Theme.wash.opacity(0.6) : .clear)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.spaceMap.open(node) }
        .contextMenu {
            Button("Show in Finder") { model.reveal(node.url) }
            if node.isDirectory { Button("Open") { model.spaceMap.open(node) } }
        }
    }
}

/// Ring chart of the biggest things in a folder.
struct Donut: View {
    let node: SpaceNode
    private static let palette: [Color] = [Theme.lavender, Theme.pink, Theme.sky, Theme.mint, Theme.peach, Theme.butter, Color(hex: 0xC6A8FF)]

    var body: some View {
        let kids = node.children
        let top = Array(kids.prefix(7))
        let rest = node.bytes - top.reduce(0) { $0 + $1.bytes }
        let slices: [(String, Int64, Color)] = top.enumerated().map { ($1.name, $1.bytes, Self.palette[$0 % Self.palette.count]) }
            + (rest > 0 ? [("Everything else", rest, Theme.muted.opacity(0.35))] : [])
        ZStack {
            Chart(Array(slices.enumerated()), id: \.offset) { _, s in
                SectorMark(angle: .value("Size", max(s.1, 1)), innerRadius: .ratio(0.62), angularInset: 1.5)
                    .cornerRadius(4)
                    .foregroundStyle(s.2)
            }
            .chartLegend(.hidden)
            VStack(spacing: 0) {
                Text(Bytes.format(node.bytes)).font(.rounded(18, .heavy)).foregroundStyle(Theme.ink)
                Text("\(kids.count) items").font(.rounded(11)).foregroundStyle(Theme.muted)
            }
        }
    }
}
