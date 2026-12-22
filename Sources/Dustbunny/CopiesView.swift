import SwiftUI
import AppKit
import ImageIO
import DustbunnyCore

/// Groups of files where one copy should stay: exact duplicates or look-alike photos.
@Observable
@MainActor
final class CopiesModel {
    enum Kind { case duplicates, similar }
    typealias Group = CopyGroup

    let kind: Kind
    var groups: [Group] = []
    var scanning = false
    var scanned = false
    var progress: DuplicateProgress?
    /// Similar Images stops at `SimilarImageFinder.maxImages`.
    var hitImageLimit = false
    var folders: [URL]
    private var task: Task<Void, Never>?

    init(kind: Kind, home: URL) {
        self.kind = kind
        let names = kind == .similar ? ["Pictures", "Desktop", "Downloads"]
                                     : ["Downloads", "Desktop", "Documents", "Pictures", "Movies", "Music"]
        folders = names.map { home.appendingPathComponent($0) }
    }

    var area: Area { kind == .duplicates ? .duplicates : .similarImages }

    func scan(model: AppModel) {
        guard !scanning else { return }
        scanning = true
        progress = nil
        let folders = self.folders
        let kind = self.kind
        let report: @Sendable (DuplicateProgress) -> Void = { p in Task { @MainActor in self.progress = p } }
        task = Task {
            let (found, hitLimit): ([Group], Bool) = await SpaceMapModel.cancellable {
                switch kind {
                case .duplicates: return (DuplicateFinder.find(in: folders, progress: report), false)
                case .similar: return SimilarImageFinder.search(in: folders, progress: report)
                }
            }
            guard !Task.isCancelled else { return }
            groups = found
            hitImageLimit = hitLimit
            scanning = false
            scanned = true
            show(in: model)  // nothing is picked for you: "Keep one" picks the extra copies
        }
    }

    private func show(in model: AppModel) {
        model.setExtra(area, groups.flatMap { g in
            zip(g.files, g.bytes).map { url, size in
                Finding(ruleID: kind == .duplicates ? ManualRule.duplicates : ManualRule.similarImages, area: area, url: url,
                        title: url.lastPathComponent, detail: url.deletingLastPathComponent().tildePath(home: model.home),
                        bytes: size, safety: .review)
            }
        })
    }

    /// Picks every copy of a group but the one `rule` keeps; with no rule, unpicks them all.
    func keep(_ rule: KeepRule?, of group: Group, model: AppModel) {
        guard let i = groups.firstIndex(where: { $0.id == group.id }),
              let kept = groups[i].kept(by: rule ?? .suggested) else { return }
        groups[i] = groups[i].keeping(kept)
        show(in: model)  // the sizes follow the copy that stays
        for f in groups[i].files {
            if rule == nil || f == kept { model.selected.remove(f.path) } else { model.selected.insert(f.path) }
        }
    }

    /// Picks the extra copies of every group of exact copies, keeping the suggested one of each.
    func keepOneOfEach(model: AppModel) {
        let picks = DuplicateFinder.keepOnePicks(groups, identical: kind == .duplicates)
        guard !picks.pick.isEmpty else { return }
        groups = groups.map { $0.keeping($0.suggested) }
        show(in: model)
        model.selected.subtract(picks.unpick)
        model.selected.formUnion(picks.pick)
    }

    func cancel() {
        task?.cancel()
        scanning = false
    }

    /// The group whose every copy would be gone if `path` were picked too.
    func wouldEmptyGroup(adding path: String, selected: Set<String>) -> Bool {
        groups.contains { g in g.files.contains { $0.path == path } && g.files.allSatisfy { $0.path == path || selected.contains($0.path) } }
    }

    func removeTrashed(_ paths: Set<String>, model: AppModel) {
        let before = groups
        groups = groups.compactMap { g in
            g.without({ Cleaner.isGone(PathGuard.resolveParent($0).path, in: paths) }, identical: kind == .duplicates)
        }
        // With a copy gone, the others may free something else.
        if groups != before { show(in: model) }
    }
}

struct CopiesView: View {
    @Environment(AppModel.self) private var model
    let screen: Screen
    private var copies: CopiesModel { screen == .duplicates ? model.duplicates : model.similar }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenHeader(screen: screen, subtitle: copies.kind == .duplicates
                             ? "Files with exactly the same contents. One copy always stays."
                             : "Photos that look almost the same. Pick the ones you don't need; one always stays.") {
                    if copies.scanned && !copies.scanning {
                        HStack {
                            if !copies.groups.isEmpty && copies.kind == .duplicates {
                                Button("Keep one of each") { copies.keepOneOfEach(model: model) }
                                    .help("Picks every copy except the suggested one of each file")
                                .buttonStyle(SoftButtonStyle())
                            }
                            Button("Look again") { copies.scan(model: model) }.buttonStyle(SoftButtonStyle())
                        }
                    }
                }
                if copies.scanning {
                    scanningState
                } else if !copies.scanned {
                    intro
                } else {
                    if copies.hitImageLimit {
                        Callout(symbol: "info.circle.fill", color: Theme.sky,
                                text: "Looked at the first \(SimilarImageFinder.maxImages.formatted()) photos only. Pick fewer or smaller folders to see the rest.")
                    }
                    if copies.groups.isEmpty {
                        EmptyState(mood: .happy, title: "No copies found", text: "Everything here is one of a kind.") { EmptyView() }
                    } else {
                        ForEach(copies.groups) { g in GroupCard(group: g, copies: copies) }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 880)
            .frame(maxWidth: .infinity)
        }
    }

    private var intro: some View {
        VStack(spacing: 14) {
            EmptyState(mood: .calm, title: copies.kind == .duplicates ? "Find duplicates" : "Find look-alike photos",
                       text: copies.kind == .duplicates
                        ? "I'll compare files in these folders and show the ones that are exact copies. This reads the files to compare them; nothing leaves your Mac. macOS will ask whether I may look in each folder."
                        : "I'll look at the photos in these folders with Apple's on-device image recognition and group the ones that look nearly the same. Nothing leaves your Mac. Photos in the Photos app aren't included; use Photos' own Duplicates album for those.") {
                Button(copies.kind == .duplicates ? "Find duplicates" : "Find look-alikes") { copies.scan(model: model) }
                    .buttonStyle(BubbleButtonStyle())
            }
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Folders").font(.rounded(14, .bold)).foregroundStyle(Theme.ink)
                    ForEach(copies.folders, id: \.self) { f in
                        HStack {
                            Image(systemName: "folder.fill").foregroundStyle(Theme.lavender)
                            Text(f.tildePath(home: model.home)).font(.system(size: 12, design: .monospaced))
                            Spacer()
                            Button { copies.folders.removeAll { $0 == f } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).help("Leave this folder out")
                        }
                    }
                    Button("Add a folder…") {
                        let chosen = chooseFolders()
                        if !chosen.isEmpty {
                            // Copies can only go to the Trash from your home folder, so only look there.
                            let home = PathGuard.resolveParent(model.home).path
                            let inHome = chosen.filter { let p = PathGuard.resolveParent($0).path; return p == home || p.hasPrefix(home + "/") }
                            copies.folders += inHome.filter { !copies.folders.contains($0) }
                            if inHome.count < chosen.count { model.notice = "Only folders inside your home folder can be cleaned, so the others were left out." }
                        }
                    }
                    .buttonStyle(SoftButtonStyle())
                }
            }
        }
    }

    private var scanningState: some View {
        VStack(spacing: 12) {
            DustBunny(mood: .busy, size: 110)
            Text(copies.progress?.stage ?? "Starting…").font(.rounded(18, .bold)).foregroundStyle(Theme.ink)
            if let p = copies.progress {
                if p.total > 0 {
                    ProgressView(value: Double(p.done), total: Double(max(p.total, 1))).frame(width: 280)
                } else {
                    Text("\(p.done.formatted()) files").font(.rounded(13)).foregroundStyle(Theme.muted).monospacedDigit()
                }
            }
            Button("Stop") { copies.cancel() }.buttonStyle(SoftButtonStyle(tint: Theme.pink))
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }
}

struct GroupCard: View {
    @Environment(AppModel.self) private var model
    let group: CopiesModel.Group
    let copies: CopiesModel

    var body: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                HStack {
                    Text("\(group.files.count) \(copies.kind == .duplicates ? "copies" : "look-alikes")")
                        .font(.rounded(14, .bold)).foregroundStyle(Theme.ink)
                    Text(Bytes.format(group.bytes.max() ?? 0) + (copies.kind == .duplicates ? " each" : ""))
                        .font(.rounded(12)).foregroundStyle(Theme.muted)
                    Spacer()
                    Menu {
                        Button("Keep the suggested one") { copies.keep(.suggested, of: group, model: model) }
                        Button("Keep the oldest") { copies.keep(.oldest, of: group, model: model) }
                            .disabled(group.kept(by: .oldest) == nil)
                        Button("Keep the newest") { copies.keep(.newest, of: group, model: model) }
                            .disabled(group.kept(by: .newest) == nil)
                        Divider()
                        Button("Unpick all") { copies.keep(nil, of: group, model: model) }
                    } label: {
                        HStack(spacing: 5) {
                            Text("Keep one")
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                        }
                    }
                    .menuStyle(.button).buttonStyle(SoftButtonStyle()).fixedSize()
                    .help("Choose which copy stays; the others are picked")
                }
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 6)
                ForEach(Array(zip(group.files, zip(group.info, group.bytes))), id: \.0) { url, about in
                    CopyRow(url: url, bytes: about.1, facts: facts(about.0), suggested: url == group.suggested, copies: copies)
                }
            }
            .padding(.bottom, 6)
        }
    }

    /// The photo's size in pixels and the date the menu goes by.
    private func facts(_ info: CopyInfo) -> String {
        var parts: [String] = []
        if info.width > 0 { parts.append("\(info.width) × \(info.height)") }
        if let added = info.added, group.sameCreationDate {
            parts.append("Added \(added.formatted(date: .abbreviated, time: .shortened))")
        } else if let created = info.created {
            parts.append("Created \(created.formatted(date: .abbreviated, time: .shortened))")
        }
        return parts.joined(separator: " · ")
    }
}

struct CopyRow: View {
    @Environment(AppModel.self) private var model
    let url: URL
    let bytes: Int64
    let facts: String
    let suggested: Bool
    let copies: CopiesModel
    @State private var thumb: NSImage?

    var body: some View {
        let picked = model.selected.contains(url.path)
        HStack(spacing: 12) {
            PickButton(picked: picked, name: url.lastPathComponent, tint: Theme.lavender) { toggle(picked) }
            Group {
                if let thumb { Image(nsImage: thumb).resizable().scaledToFill() }
                else { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable() }
            }
            .frame(width: copies.kind == .similar ? 64 : 30, height: copies.kind == .similar ? 48 : 30)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(url.lastPathComponent).font(.rounded(13, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                    if suggested {
                        Pill(text: "suggested", color: Theme.mint)
                            .help(copies.kind == .duplicates
                                  ? "The copy outside Downloads and Desktop, without “copy” or “(1)” in its name; then the oldest"
                                  : "The photo with the most pixels; then the biggest file")
                    }
                }
                Text(url.deletingLastPathComponent().tildePath(home: model.home))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                if !facts.isEmpty { Text(facts).font(.rounded(11)).foregroundStyle(Theme.muted).lineLimit(1) }
            }
            Spacer()
            RevealButton(url: url)
            Text(Bytes.format(bytes)).font(.rounded(12, .semibold)).monospacedDigit().foregroundStyle(Theme.muted)
                .frame(width: 70, alignment: .trailing)
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { toggle(picked) }
        .task(id: url) {
            guard copies.kind == .similar else { return }
            let u = url
            thumb = await Task.detached(priority: .utility) { () -> NSImage? in
                guard let src = CGImageSourceCreateWithURL(u as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                            kCGImageSourceThumbnailMaxPixelSize: 160,
                                                                            kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
                else { return nil }
                return NSImage(cgImage: cg, size: .zero)
            }.value
        }
    }

    private func toggle(_ picked: Bool) {
        if picked { model.selected.remove(url.path); return }
        if copies.wouldEmptyGroup(adding: url.path, selected: model.selected) {
            model.notice = "One copy always stays. Unpick another copy first if you'd rather keep this one."
            return
        }
        model.selected.insert(url.path)
    }
}
