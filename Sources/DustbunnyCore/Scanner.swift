import Foundation

public struct ScanEnvironment: Sendable {
    public var home: URL
    public var applicationFolders: [URL]
    public var projectRoots: [URL]
    public var now: Date
    /// When an app was last opened (Spotlight). nil = no record.
    public var appLastUsed: @Sendable (URL) -> Date?
    /// When an app arrived on this Mac.
    public var appAdded: @Sendable (URL) -> Date?
    public var idleProjectDays: Int = 30
    public var unusedAppDays: Int = 90

    public init(home: URL, applicationFolders: [URL], projectRoots: [URL], now: Date = Date(),
                appLastUsed: @escaping @Sendable (URL) -> Date? = { _ in nil },
                appAdded: @escaping @Sendable (URL) -> Date? = { _ in nil }) {
        self.home = home
        self.applicationFolders = applicationFolders
        self.projectRoots = projectRoots
        self.now = now
        self.appLastUsed = appLastUsed
        self.appAdded = appAdded
    }

    public static let likelyProjectFolders = [
        "Developer", "Projects", "projects", "Code", "code", "src", "dev", "www", "Personal",
        "GitHub", "Github", "repos", "Repos", "workspace", "Workspace", "Sites",
    ]

    /// Project folders that exist in this home. Leaves out the TCC-protected ones (Documents, Desktop).
    public static func defaultProjectRoots(home: URL) -> [URL] {
        likelyProjectFolders
            .map { home.appendingPathComponent($0) }
            .filter { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: $0.path, isDirectory: &d) && d.boolValue }
    }
}

public struct Scanner: Sendable {
    public let env: ScanEnvironment
    private var fm: FileManager { .default }

    public init(env: ScanEnvironment) { self.env = env }

    /// Read-only. Never changes anything on disk.
    public func scan(_ rules: [Rule], progress: @escaping @Sendable (Rule) -> Void = { _ in }) async -> [Finding] {
        await withTaskGroup(of: [Finding].self) { group in
            for rule in rules {
                group.addTask {
                    let found = self.run(rule)
                    progress(rule)
                    return found
                }
            }
            var all: [Finding] = []
            for await batch in group { all += batch }
            return all.sorted { $0.bytes > $1.bytes }
        }
    }

    func run(_ rule: Rule) -> [Finding] {
        switch rule.kind {
        case .children(let rel): return children(rule, env.home.appendingPathComponent(rel))
        case .paths(let rels): return paths(rule, rels.map { env.home.appendingPathComponent($0) })
        case .projectArtifacts: return projectArtifacts(rule)
        case .unusedApps: return unusedApps(rule)
        case .largeFiles: return largeFiles(rule)
        }
    }

    // MARK: rules

    func children(_ rule: Rule, _ dir: URL) -> [Finding] {
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: []) else { return [] }
        return items.compactMap { item in
            let name = item.lastPathComponent
            if name == ".DS_Store" || rule.skipPrefixes.contains(where: { name.hasPrefix($0) }) { return nil }
            if isSymlink(item) { return nil }
            let size = DiskSize.allocated(item)
            guard size >= rule.minBytes else { return nil }
            return Finding(ruleID: rule.id, area: rule.area, url: item, title: prettyName(name),
                           detail: item.tildePath(home: env.home), bytes: size, safety: rule.safety,
                           ownerHints: rule.owners + [name])
        }
    }

    func paths(_ rule: Rule, _ urls: [URL]) -> [Finding] {
        urls.compactMap { url in
            guard fm.fileExists(atPath: url.path), !isSymlink(url) else { return nil }
            let size = DiskSize.allocated(url)
            guard size >= rule.minBytes else { return nil }
            let title = rule.kindIsSinglePath ? rule.title : "\(rule.title.replacingOccurrences(of: " caches", with: "")): \(url.lastPathComponent)"
            return Finding(ruleID: rule.id, area: rule.area, url: url, title: title,
                           detail: url.tildePath(home: env.home), bytes: size, safety: rule.safety,
                           ownerHints: rule.owners)
        }
    }

    static let artifactFolders: [(name: String, needs: [String], idleOnly: Bool, label: String)] = [
        ("node_modules", ["package.json"], true, "JavaScript dependencies"),
        (".angular", ["angular.json"], false, "Angular build cache"),
        (".next", ["package.json"], false, "Next.js build output"),
        (".nuxt", ["package.json"], false, "Nuxt build output"),
        (".turbo", ["package.json"], false, "Turborepo cache"),
        (".parcel-cache", ["package.json"], false, "Parcel cache"),
        (".build", ["Package.swift"], true, "Swift build output"),
        ("target", ["Cargo.toml"], true, "Rust build output"),
    ]
    static let projectMarkers: Set<String> = ["package.json", "Package.swift", "Cargo.toml", "angular.json"]
    static let neverDescend: Set<String> = [
        "node_modules", ".git", ".build", "target", ".angular", ".next", ".nuxt", "Pods", "DerivedData",
        "build", "dist", "vendor", "Library", ".venv", "venv", ".Trash",
    ]

    func projectArtifacts(_ rule: Rule) -> [Finding] {
        var results: [Finding] = []
        var seen = Set<String>()
        let idleCutoff = env.now.addingTimeInterval(-Double(env.idleProjectDays) * 86_400)

        func visit(_ dir: URL, depth: Int) {
            guard depth <= 5,
                  let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [])
            else { return }
            let names = Set(items.map(\.lastPathComponent))
            if !names.isDisjoint(with: Scanner.projectMarkers) && seen.insert(dir.path).inserted {
                results += artifacts(in: dir, names: names, idleCutoff: idleCutoff, rule: rule)
            }
            for item in items {
                let n = item.lastPathComponent
                if n.hasPrefix(".") || Scanner.neverDescend.contains(n) { continue }
                guard let v = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      v.isDirectory == true, v.isSymbolicLink != true else { continue }
                visit(item, depth: depth + 1)
            }
        }
        for root in env.projectRoots { visit(root, depth: 0) }
        return results
    }

    private func artifacts(in project: URL, names: Set<String>, idleCutoff: Date, rule: Rule) -> [Finding] {
        let skip = Set(Scanner.artifactFolders.map(\.name)).union([".git", "build", "dist", ".DS_Store"])
        let lastTouched = DiskSize.newestModification(in: project, depth: 2, skipping: skip)
        let isIdle = (lastTouched ?? .distantPast) < idleCutoff
        var out: [Finding] = []
        for a in Scanner.artifactFolders where names.contains(a.name) {
            guard !a.needs.allSatisfy({ !names.contains($0) }) else { continue }
            if a.idleOnly && !isIdle { continue }
            let url = project.appendingPathComponent(a.name)
            if isSymlink(url) { continue }
            let size = DiskSize.allocated(url)
            guard size >= rule.minBytes else { continue }
            var note: String?
            if a.name == "node_modules" && fm.fileExists(atPath: url.appendingPathComponent(".pnpm").path) {
                note = "pnpm shares these files with its store. Run `pnpm store prune` afterwards to really free the space."
            }
            out.append(Finding(ruleID: rule.id, area: rule.area, url: url,
                               title: "\(project.lastPathComponent) · \(a.label)",
                               detail: url.tildePath(home: env.home), bytes: size, safety: rule.safety,
                               lastUsed: lastTouched, note: note))
        }
        return out
    }

    static let appleAppsYouCanReinstall: Set<String> = [
        "com.apple.iMovieApp", "com.apple.garageband10", "com.apple.iWork.Keynote",
        "com.apple.iWork.Pages", "com.apple.iWork.Numbers", "com.apple.FinalCut", "com.apple.logic10",
        "com.apple.motionapp", "com.apple.Compressor",
    ]

    func unusedApps(_ rule: Rule) -> [Finding] {
        let cutoff = env.now.addingTimeInterval(-Double(env.unusedAppDays) * 86_400)
        var out: [Finding] = []
        for folder in env.applicationFolders {
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for app in items where app.pathExtension == "app" && !isSymlink(app) {
                let bid = Bundle(url: app)?.bundleIdentifier ?? ""
                if bid.hasPrefix("com.apple.") && !Scanner.appleAppsYouCanReinstall.contains(bid) { continue }
                if bid.lowercased().contains("dustbunny") { continue }
                let used = env.appLastUsed(app)
                if let used, used > cutoff { continue }
                if used == nil, let added = env.appAdded(app), added > cutoff { continue }
                let size = DiskSize.allocated(app)
                guard size >= rule.minBytes else { continue }
                let name = app.deletingPathExtension().lastPathComponent
                out.append(Finding(ruleID: rule.id, area: rule.area, url: app, title: name,
                                   detail: app.tildePath(home: env.home), bytes: size, safety: rule.safety,
                                   lastUsed: used, ownerHints: [bid, name].filter { !$0.isEmpty },
                                   note: used == nil ? "No record of you opening it." : nil))
            }
        }
        return out
    }

    static let largeFileFolders = ["Downloads", "Desktop", "Documents", "Movies", "Music", "Pictures"]
    static let installerExtensions: Set<String> = ["dmg", "pkg", "xip", "iso", "mpkg"]
    static let mediaLibraries: Set<String> = ["photoslibrary", "musiclibrary", "tvlibrary"]

    func largeFiles(_ rule: Rule) -> [Finding] {
        var out: [Finding] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .contentAccessDateKey,
                                      .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        for folder in Scanner.largeFileFolders {
            let root = env.home.appendingPathComponent(folder)
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: keys,
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                        errorHandler: { _, _ in true }) else { continue }
            while let url = e.nextObject() as? URL {
                guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true else { continue }
                let ext = url.pathExtension.lowercased()
                if Scanner.mediaLibraries.contains(ext) { continue }
                let isInstaller = folder == "Downloads" && Scanner.installerExtensions.contains(ext)
                var size: Int64
                if v.isDirectory == true {
                    guard v.isPackage == true else { continue }
                    size = DiskSize.allocated(url)
                } else {
                    size = Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
                }
                let threshold: Int64 = isInstaller ? 20_000_000 : rule.minBytes
                guard size >= threshold else { continue }
                out.append(Finding(ruleID: rule.id, area: rule.area, url: url, title: url.lastPathComponent,
                                   detail: url.deletingLastPathComponent().tildePath(home: env.home), bytes: size,
                                   safety: rule.safety, lastUsed: v.contentAccessDate,
                                   note: isInstaller ? "Installer. Once the app is installed you don't need this." : nil))
            }
        }
        return out
    }

    // MARK: helpers

    private func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    private func prettyName(_ name: String) -> String {
        // com.company.App -> App (com.company.App)
        let parts = name.split(separator: ".")
        if parts.count >= 3, ["com", "org", "net", "io", "dev", "app", "co"].contains(parts[0].lowercased()) {
            return "\(parts.last!) (\(name))"
        }
        return name
    }
}

extension Rule {
    var kindIsSinglePath: Bool {
        if case .paths(let p) = kind { return p.count == 1 }
        return false
    }
}
