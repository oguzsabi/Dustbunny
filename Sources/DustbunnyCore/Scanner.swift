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
    /// Whether macOS knows an app with this bundle ID (anywhere on disk).
    public var appExists: @Sendable (String) -> Bool = { _ in false }
    /// The name of an app that is gone, by its bundle ID; nil when nobody knows it any more.
    public var goneAppName: @Sendable (String) -> String? = { _ in nil }
    /// Every disk image and installer package in the home folder, as Spotlight knows them.
    public var installers: @Sendable () -> [URL] = { [] }
    /// Without Full Disk Access, looking inside other apps' containers makes macOS ask each time, so those are left out.
    public var fullDiskAccess = true
    /// Where `.userTemp` rules look: `/private/tmp`, or a fake one in tests.
    public var tempRoot = Rules.systemTemp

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
                    // The rules already run side by side, so each walks its folders on its own thread.
                    let found = Walks.$sideBySide.withValue(true) { autoreleasepool { self.run(rule) } }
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
        case .appSupportCaches: return appSupportCaches(rule)
        case .oldVersions(let t): return oldVersions(rule, t)
        case .oldDownloads: return oldDownloads(rule)
        case .mailAttachments: return mailAttachments(rule)
        case .orphans: return orphans(rule)
        case .testSettings: return testSettings(rule)
        case .recentItems: return recentItems(rule)
        case .browserData(let kind): return browserData(rule, kind)
        case .userTemp(let prefix): return userTemp(rule, Rules.userTempFolder(prefix, in: env.tempRoot))
        case .chromiumCaches(let folders):
            return folders.flatMap { chromiumCaches(rule, env.home.appendingPathComponent($0.path), name: $0.name) }
        }
    }

    // MARK: rules

    func children(_ rule: Rule, _ dir: URL) -> [Finding] {
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: []) else { return [] }
        return items.compactMap { item in
            let name = item.lastPathComponent
            // Names another rule lists, in any letter case: on most Macs "claude" and "Claude" are one folder.
            if name == ".DS_Store" || rule.skipNames.contains(name.lowercased())
                || rule.skipPrefixes.contains(where: { name.hasPrefix($0) }) { return nil }
            if !rule.onlyPrefixes.isEmpty && !rule.onlyPrefixes.contains(where: { name.hasPrefix($0) }) { return nil }
            if isSymlink(item) { return nil }
            let size = DiskSize.allocated(item)
            guard size >= rule.minBytes else { return nil }
            let keeps = Scanner.cachesWithYourWork[name]
            return finding(rule, item, title: prettyName(name), bytes: size, safety: keeps == nil ? nil : .review,
                           ownerHints: rule.owners + [name], note: keeps)
        }
    }

    /// Each item in your own temp folder, which must be a private folder you own (`PathGuard` checks it again).
    /// Owners are the rule's only: item names are project paths, not app names.
    func userTemp(_ rule: Rule, _ dir: URL) -> [Finding] {
        guard PathGuard.isOwnPrivateFolder(dir),
              let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [])
        else { return [] }
        // Claude Code names a project's folder after its path, every character but letters and digits as "-":
        // /Users/me/www/site is -Users-me-www-site.
        let homeName = Scanner.claudeProjectName(env.home.path)
        return items.compactMap { item in
            let name = item.lastPathComponent
            if name == ".DS_Store" || isSymlink(item) { return nil }
            let size = DiskSize.allocated(item)
            guard size >= rule.minBytes else { return nil }
            let title = name == homeName ? "Started in your home folder"
                : name.hasPrefix(homeName + "-") ? String(name.dropFirst(homeName.count + 1)) : name
            return finding(rule, item, title: title, bytes: size, ownerHints: rule.owners)
        }
    }

    static func claudeProjectName(_ path: String) -> String {
        String(path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// Folders in Library/Caches that also hold something you made, so they're never picked for you.
    static let cachesWithYourWork: [String: String] = [
        "JetBrains": "JetBrains IDEs keep Local History (your past edits) here, next to their caches. Quit the IDE first.",
    ]

    func paths(_ rule: Rule, _ urls: [URL]) -> [Finding] {
        urls.compactMap { url in
            guard fm.fileExists(atPath: url.path), !isSymlink(url) else { return nil }
            let size = DiskSize.allocated(url)
            guard size >= rule.minBytes else { return nil }
            let title = urls.count == 1 ? rule.title : "\(rule.title.replacingOccurrences(of: " caches", with: "")): \(url.lastPathComponent)"
            return finding(rule, url, title: title, bytes: size, ownerHints: rule.owners)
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
        ("build", ["*.xcodeproj", "*.xcworkspace"], true, "Xcode build output"),
        ("test-results", ["package.json"], false, "Test output"),
        (".test-results", ["package.json"], false, "Test output"),
        ("playwright-report", ["package.json"], false, "Test report"),
    ]
    /// A folder is a project when it has what one of the artifact kinds needs (package.json, Package.swift, *.xcodeproj…).
    static func hasMarker(_ names: Set<String>) -> Bool {
        artifactFolders.contains { meets($0.needs, names) }
    }

    /// `needs` entries like "*.xcodeproj" match by extension.
    static func meets(_ needs: [String], _ names: Set<String>) -> Bool {
        needs.contains { need in
            need.hasPrefix("*.") ? names.contains { $0.hasSuffix(String(need.dropFirst())) } : names.contains(need)
        }
    }
    static let neverDescend: Set<String> = [
        "node_modules", ".git", ".build", "target", ".angular", ".next", ".nuxt", "Pods", "DerivedData",
        "build", "dist", "vendor", "Library", ".venv", "venv", ".Trash",
    ]

    func projectArtifacts(_ rule: Rule) -> [Finding] {
        var results: [Finding] = []
        var seen = Set<String>()
        let idleCutoff = env.now.addingTimeInterval(-Double(Scanner.idleProjectDays) * 86_400)

        func visit(_ dir: URL, depth: Int) {
            guard depth <= 5 else { return }
            // Listing makes Foundation objects that would otherwise pile up until the whole scan ends.
            let subfolders: [URL] = autoreleasepool {
                guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [])
                else { return [] }
                let names = Set(items.map(\.lastPathComponent))
                if Scanner.hasMarker(names) && seen.insert(dir.path).inserted {
                    results += artifacts(in: dir, names: names, idleCutoff: idleCutoff, rule: rule)
                }
                return items.filter { item in
                    let n = item.lastPathComponent
                    if n.hasPrefix(".") || Scanner.neverDescend.contains(n) { return false }
                    guard let v = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
                    return v.isDirectory == true && v.isSymbolicLink != true
                }
            }
            for item in subfolders { visit(item, depth: depth + 1) }
        }
        for root in env.projectRoots { visit(root, depth: 0) }
        return results
    }

    private func artifacts(in project: URL, names: Set<String>, idleCutoff: Date, rule: Rule) -> [Finding] {
        let skip = Set(Scanner.artifactFolders.map(\.name)).union([".git", "dist", ".DS_Store", "DerivedData"])
        let lastTouched = DiskSize.newestModification(in: project, depth: 4, skipping: skip)
        let isIdle = (lastTouched ?? .distantPast) < idleCutoff
        var out: [Finding] = []
        for a in Scanner.artifactFolders where names.contains(a.name) {
            guard Scanner.meets(a.needs, names) else { continue }
            if a.idleOnly && !isIdle { continue }
            let url = project.appendingPathComponent(a.name)
            if isSymlink(url) { continue }
            let size = DiskSize.allocated(url)
            guard size >= rule.minBytes else { continue }
            var note: String?
            if a.name == "node_modules" && fm.fileExists(atPath: url.appendingPathComponent(".pnpm").path) {
                note = "pnpm shares these files with its store. Run `pnpm store prune` afterwards to really free the space."
            }
            out.append(finding(rule, url, title: "\(project.lastPathComponent) · \(a.label)", bytes: size,
                               lastUsed: lastTouched, note: note))
        }
        return out
    }

    static let appleAppsYouCanReinstall: Set<String> = [
        "com.apple.iMovieApp", "com.apple.garageband10", "com.apple.iWork.Keynote",
        "com.apple.iWork.Pages", "com.apple.iWork.Numbers", "com.apple.FinalCut", "com.apple.logic10",
        "com.apple.motionapp", "com.apple.Compressor",
    ]

    static let idleProjectDays = 30
    static let unusedAppDays = 90
    static let oldDownloadDays = 90

    func unusedApps(_ rule: Rule) -> [Finding] {
        let cutoff = env.now.addingTimeInterval(-Double(Scanner.unusedAppDays) * 86_400)
        var out: [Finding] = []
        for folder in env.applicationFolders {
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for app in items where app.pathExtension == "app" && !isSymlink(app) {
                let bid = Bundle(url: app)?.bundleIdentifier ?? ""
                if AppTraces.isApple(bid.lowercased()) && !Scanner.appleAppsYouCanReinstall.contains(bid) { continue }
                if bid.lowercased().contains("dustbunny") { continue }
                let used = env.appLastUsed(app)
                if let used, used > cutoff { continue }
                if used == nil, let added = env.appAdded(app), added > cutoff { continue }
                let size = DiskSize.allocated(app)
                guard size >= rule.minBytes else { continue }
                let name = app.deletingPathExtension().lastPathComponent
                out.append(finding(rule, app, title: name, bytes: size, lastUsed: used,
                                   ownerHints: [bid, name].filter { !$0.isEmpty },
                                   note: used == nil ? "No record of you opening it." : nil))
            }
        }
        return out
    }

    static let largeFileFolders = ["Downloads", "Desktop", "Documents", "Movies", "Music", "Pictures"]
    static let installerExtensions: Set<String> = ["dmg", "pkg", "xip", "iso", "mpkg"]

    /// In the home folder but not looked in for large files: the first have their own tools, the rest are above.
    static let notLargeFileFolders: Set<String> = Set(["Library", "Applications"] + largeFileFolders)

    /// The personal folders, then the rest of home without apps, which the Uninstaller lists. Folders tools fill by
    /// themselves (dependencies, build output) are left out: Old Projects lists those.
    func largeFiles(_ rule: Rule) -> [Finding] {
        var out: [Finding] = []
        var projects: [String: String?] = [:]
        let apps = AppTraces.installedApps(in: env.applicationFolders).map(\.name)
        func installed(_ url: URL) -> String? {
            guard Scanner.installerExtensions.contains(url.pathExtension.lowercased()) else { return nil }
            return Installers.app(for: url.lastPathComponent, among: apps).map { "Named like an installer of \($0), which is installed. Check what's in it if you aren't sure." }
        }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .contentAccessDateKey, .contentModificationDateKey,
                                      .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        for folder in Scanner.largeFileFolders + [""] {
            let restOfHome = folder.isEmpty
            let root = restOfHome ? env.home : env.home.appendingPathComponent(folder)
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: keys,
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                        errorHandler: { _, _ in true }) else { continue }
            while let url = e.nextObject() as? URL { autoreleasepool {
                guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true else { return }
                let ext = url.pathExtension.lowercased()
                let above = restOfHome ? e.level - 1 : e.level   // folders from here up to home
                if v.isDirectory == true {
                    let name = url.lastPathComponent
                    // In a personal folder, "build" or "vendor" may be a folder of your own: only a project's are left out.
                    if (Scanner.neverDescend.contains(name)
                            && (restOfHome || project(holding: url.deletingLastPathComponent(), below: above, known: &projects) != nil))
                        || (restOfHome && e.level == 1 && Scanner.notLargeFileFolders.contains(name)) {
                        e.skipDescendants()
                        return
                    }
                    if restOfHome, ext == "app" { return }
                }
                if PathGuard.mediaLibraryExtensions.contains(ext) { return }
                let isInstaller = folder == "Downloads" && Scanner.installerExtensions.contains(ext)
                var size: Int64
                if v.isDirectory == true {
                    guard v.isPackage == true else { return }
                    size = DiskSize.allocated(url)
                } else {
                    size = v.allocatedBytes
                }
                let threshold: Int64 = isInstaller ? 20_000_000 : rule.minBytes
                guard size >= threshold else { return }
                // When it was last opened, as Spotlight knows it. The access date also moves when a backup or a search
                // for duplicates reads the file. Spotlight misses programs that write to it (a virtual machine's disk).
                let opened = env.appLastUsed(url) ?? v.contentAccessDate
                let changed = v.isDirectory == true ? DiskSize.newestModification(in: url, depth: 2, skipping: []) : v.contentModificationDate
                out.append(finding(rule, url, title: url.lastPathComponent, bytes: size, detail: url.deletingLastPathComponent(),
                                   lastUsed: [opened, changed].compactMap { $0 }.max(),
                                   note: isInstaller ? installed(url) ?? "Installer. Once the app is installed you don't need this."
                                       : project(holding: url.deletingLastPathComponent(), below: above, known: &projects)
                                           .map { "Part of the project “\($0)”, which may need it." } ?? installed(url)))
            } }
        }
        // Smaller installers anywhere in home, only of apps that are installed.
        var listed = Set(out.map { PathGuard.resolveParent($0.url).path })
        let home = PathGuard.resolve(env.home).path
        for url in env.installers().map(PathGuard.resolveParent) where PathGuard.isInside(url.path, home) {
            let folders = url.path.dropFirst(home.count + 1).split(separator: "/").dropLast().map(String.init)
            guard let note = installed(url), !url.lastPathComponent.hasPrefix("."),
                  !folders.contains(where: { $0.hasPrefix(".") || Scanner.neverDescend.contains($0) || $0.lowercased().hasSuffix(".app") }),
                  folders.first != "Applications", !insidePackage(url, below: folders.count),
                  // One a project makes or needs is the project's.
                  project(holding: url.deletingLastPathComponent(), below: folders.count, known: &projects) == nil,
                  let v = try? url.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true,
                  listed.insert(url.path).inserted else { continue }
            let size = v.isDirectory == true ? DiskSize.allocated(url) : v.allocatedBytes
            guard size > 0 else { continue }                      // only in the cloud
            out.append(finding(rule, url, title: url.lastPathComponent, bytes: size, detail: url.deletingLastPathComponent(),
                               lastUsed: [env.appLastUsed(url) ?? v.contentAccessDate, v.contentModificationDate].compactMap { $0 }.max(),
                               note: note))
        }
        return out
    }

    /// Whether one of the `below` folders above `url` is a package: what's in it is part of one document or app.
    private func insidePackage(_ url: URL, below: Int) -> Bool {
        var folder = url
        return (0..<below).contains { _ in
            folder.deleteLastPathComponent()
            return (try? folder.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
        }
    }

    /// The name of the nearest project folder at or above `folder`, inside home: one with a Git repository or a project
    /// file. `below` is how many folders there are up to home, which itself never counts (some keep their settings files
    /// in Git there). `known` remembers the answers, as big files often sit together.
    func project(holding folder: URL, below: Int, known: inout [String: String?]) -> String? {
        guard below > 0 else { return nil }
        if let answer = known[folder.path] { return answer }
        let names = Set((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
        let answer = names.contains(".git") || Scanner.hasMarker(names) ? folder.lastPathComponent
            : project(holding: folder.deletingLastPathComponent(), below: below - 1, known: &known)
        known[folder.path] = .some(answer)
        return answer
    }

    // MARK: caches inside app data

    /// Folder names that only ever hold caches, in Chromium/Electron apps and a few others.
    static let appDataCacheNames: Set<String> = [
        "Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache",
        "GraphiteDawnCache", "GrShaderCache", "ShaderCache", "crx_cache", "component_crx_cache", "extensions_crx_cache",
        "stremio-cache",
    ]
    static let chromiumMarkers: Set<String> = ["Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "Local Storage", "Session Storage"]
    /// Folders inside a Chromium app's or profile's folder that hold more cache folders: `Partitions/<name>` (Electron)
    /// and the profiles (`Default`, `Profile 1`…).
    static func isChromiumProfilePath(_ name: String, parent: String?) -> Bool {
        name == "Partitions" || parent == "Partitions" || name == "Default" || name.hasPrefix("Profile ")
            || name == "Guest Profile" || name == "System Profile"
    }

    /// App data folders handled by their own rules, or never looked into.
    static let appDataSkip: Set<String> = ["Code", "Cursor", "Claude", "Dustbunny", "MobileSync", "AddressBook", "CallHistoryDB",
                                           "Knowledge", "FaceTime", "FileProvider", "CloudDocs"]

    func appSupportCaches(_ rule: Rule) -> [Finding] {
        cacheFolders(rule, in: env.home.appendingPathComponent("Library/Application Support"), owners: [], isAppData: true)
    }

    /// The cache folders inside one app's or browser profile's folder. A link in its place isn't followed
    /// (Foundation doesn't list through one; `AIClutterTests.testAProfileFolderThatIsALinkIsNotLookedIn`).
    func chromiumCaches(_ rule: Rule, _ base: URL, name: String) -> [Finding] {
        cacheFolders(rule, in: base, owners: [name], isAppData: false)
    }

    /// Cache folders up to four levels down. In Application Support (`isAppData`) the first level is apps, some
    /// skipped; elsewhere `base` is one app's folder and its own cache folders count.
    private func cacheFolders(_ rule: Rule, in base: URL, owners top: [String], isAppData: Bool) -> [Finding] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        var out: [Finding] = []

        func visit(_ dir: URL, depth: Int, owners: [String]) {
            guard depth <= 4,
                  let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [])
            else { return }
            let here = Set(items.map(\.lastPathComponent))
            for item in items {
                let name = item.lastPathComponent
                if name.hasPrefix(".") { continue }
                guard let v = try? item.resourceValues(forKeys: Set(keys)),
                      v.isDirectory == true, v.isSymbolicLink != true, v.isPackage != true else { continue }
                if isAppData && depth == 1 && (name.hasPrefix("com.apple.") || Scanner.appDataSkip.contains(name)
                                               || name.lowercased().contains("dustbunny")) { continue }
                if Scanner.appDataCacheNames.contains(name) {
                    guard depth > 1 || !isAppData else { continue }  // a top-level "Cache" belongs to no app we can name
                    let size = DiskSize.allocated(item)
                    guard size >= rule.minBytes else { continue }
                    // Chromium's cache folders are certain. A plain "Cache" is only certain next to them.
                    let sure = name != "Cache" || !here.isDisjoint(with: Scanner.chromiumMarkers)
                    out.append(finding(rule, item, title: "\(owners.joined(separator: " › ")) · \(name)", bytes: size,
                                       safety: sure ? .safe : .review,
                                       ownerHints: isAppData ? Array(owners.prefix(2)) : rule.owners))
                    continue
                }
                // In one app's folder, only where Chromium keeps a profile's caches: its partitions and profiles.
                // Never its other folders (sessions, workspaces, a virtual machine), whatever they hold.
                if !isAppData && !Scanner.isChromiumProfilePath(name, parent: owners.last) { continue }
                visit(item, depth: depth + 1, owners: owners + [name])
            }
        }
        visit(base, depth: 1, owners: top)
        return out
    }

    // MARK: old tool versions

    /// The version an alias file names, following alias-to-alias links (nvm's "lts/iron", "lts/*") a few steps.
    /// `mayRead` is asked about each file first; nil when it says no.
    public static func resolvedAlias(_ aliasFile: String, home: URL, mayRead: (URL) -> Bool = { _ in true }) -> String? {
        func read(_ url: URL) -> String? { mayRead(url) ? try? String(contentsOf: url, encoding: .utf8) : nil }
        let aliases = home.appendingPathComponent(aliasFile).deletingLastPathComponent()
        var value = read(home.appendingPathComponent(aliasFile))
        for _ in 0..<4 {
            guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
            if v.first == "v" || v.first?.isNumber == true { return v }
            guard !v.contains(".."), !v.hasPrefix("/") else { return nil }
            value = read(aliases.appendingPathComponent(v))
        }
        return nil
    }

    func oldVersions(_ rule: Rule, _ t: Rule.ToolVersions) -> [Finding] {
        let dir = SpaceMapScanner.realURL(env.home.appendingPathComponent(t.folder))
        // The folder may live elsewhere through a symlink (dotfiles), but it must still be the tool's folder:
        // a link from the versions folder to Documents must not turn your files into "old versions".
        let tail = "/" + t.folder.split(separator: "/").dropFirst().joined(separator: "/")
        guard dir.path.hasSuffix(tail) else { return [] }
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        else { return [] }
        let versions = items.filter { !isSymlink($0) }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
        guard versions.count > 1 else { return [] }

        var keep: Set<String> = [versions.last!.lastPathComponent]
        for link in t.links {
            let target = SpaceMapScanner.realURL(env.home.appendingPathComponent(link)).path
            if PathGuard.isInside(target, dir.path) || target == dir.path {
                let rest = target.dropFirst(dir.path.count + 1)
                if let first = rest.split(separator: "/").first { keep.insert(String(first)) }
            }
        }
        if let aliasFile = t.aliasFile, let alias = Scanner.resolvedAlias(aliasFile, home: env.home) {
            let bare = alias.hasPrefix("v") ? String(alias.dropFirst()) : alias
            if let match = versions.last(where: {
                let n = $0.lastPathComponent
                let nb = n.hasPrefix("v") ? String(n.dropFirst()) : n
                return nb == bare || nb.hasPrefix(bare + ".")
            }) { keep.insert(match.lastPathComponent) }
        }

        return versions.compactMap { v in
            let name = v.lastPathComponent
            guard !keep.contains(name) else { return nil }
            let size = DiskSize.allocated(v)
            guard size >= rule.minBytes else { return nil }
            return finding(rule, v, title: name, bytes: size, ownerHints: rule.owners)
        }
    }

    // MARK: downloads

    func oldDownloads(_ rule: Rule) -> [Finding] {
        let dir = env.home.appendingPathComponent("Downloads")
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .addedToDirectoryDateKey, .contentModificationDateKey]
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        else { return [] }
        let cutoff = env.now.addingTimeInterval(-Double(Scanner.oldDownloadDays) * 86_400)
        return items.compactMap { item in
            guard let v = try? item.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true else { return nil }
            let added = v.addedToDirectoryDate ?? v.contentModificationDate
            if let added, added > cutoff { return nil }
            let used = env.appLastUsed(item)
            if let used, used > cutoff { return nil }
            let size = DiskSize.allocated(item)
            guard size >= rule.minBytes else { return nil }
            return finding(rule, item, title: item.lastPathComponent, bytes: size, lastUsed: used ?? added,
                           note: Scanner.installerExtensions.contains(item.pathExtension.lowercased())
                               ? "Installer. Once the app is installed you don't need this." : nil)
        }
    }

    // MARK: mail

    static let mailAttachmentLimit = 400

    func mailAttachments(_ rule: Rule) -> [Finding] {
        let mail = env.home.appendingPathComponent("Library/Mail")
        guard let stores = try? fm.contentsOfDirectory(at: mail, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return [] }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        var out: [Finding] = []
        for store in stores where store.lastPathComponent.hasPrefix("V") {
            guard let e = fm.enumerator(at: store, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles],
                                        errorHandler: { _, _ in true }) else { continue }
            while let url = e.nextObject() as? URL { autoreleasepool {
                guard url.pathComponents.contains("Attachments"),
                      let v = try? url.resourceValues(forKeys: Set(keys)),
                      v.isRegularFile == true, v.isSymbolicLink != true else { return }
                let size = v.allocatedBytes
                guard size >= rule.minBytes else { return }
                out.append(finding(rule, url, title: url.lastPathComponent, bytes: size, detail: url.deletingLastPathComponent(),
                                   ownerHints: rule.owners))
            } }
        }
        return Array(out.sorted { $0.bytes > $1.bytes }.prefix(Scanner.mailAttachmentLimit))
    }

    // MARK: leftovers

    func testSettings(_ rule: Rule) -> [Finding] {
        let dir = env.home.appendingPathComponent(TestSettings.folder)
        return TestSettings.groups(home: env.home, installed: AppTraces.installedApps(in: env.applicationFolders),
                                   now: env.now).map { g in
            let url = dir.appendingPathComponent(g.pattern, isDirectory: false)
            return Finding(ruleID: rule.id, area: rule.area, url: url, title: g.name, detail: url.tildePath(home: env.home),
                           bytes: g.files.reduce(0) { $0 + $1.bytes }, safety: rule.safety, files: g.files)
        }
    }

    func orphans(_ rule: Rule) -> [Finding] {
        let ids = Set(AppTraces.installedApps(in: env.applicationFolders).map(\.bundleID))
        let skip = env.fullDiskAccess ? [] : Set(SpaceMapScanner.asksFirst)
        return AppTraces.orphans(home: env.home, installedIDs: ids, skip: skip, appExists: env.appExists).compactMap { url in
            guard !isSymlink(url) else { return nil }
            let folder = url.deletingLastPathComponent().lastPathComponent
            let size = DiskSize.allocated(url)
            // Launch agents are tiny but matter: they try to start the missing app at every login.
            let isAgent = folder == "LaunchAgents"
            // A launch agent counts only when the program it starts is really gone; your own scripts stay.
            let agent = isAgent ? LaunchItems.read(url, scope: .user) : nil
            if isAgent && agent?.isBroken != true { return nil }
            guard isAgent || size >= max(rule.minBytes, 10_000) else { return nil }
            let id = LeftoverKind.bundleID(of: url)
            let name = env.goneAppName(id) ?? agent.flatMap(LaunchItems.appName)
            return finding(rule, url, title: "\(name ?? id) · \(LeftoverKind(of: url).title)", bytes: size, ownerHints: [url.lastPathComponent],
                           appName: name, note: isAgent ? "Starts at login, but its app is gone." : folder == "Containers" || folder == "Group Containers"
                               ? "Can hold documents you made in that app. macOS may ask before Dustbunny can move this." : nil)
        }
    }

    // MARK: browsers

    /// Chromium-based browsers: data folder under Application Support, name, bundle ID.
    static let chromiumBrowsers: [(String, String, String)] = [
        ("Google/Chrome", "Chrome", "com.google.Chrome"),
        ("BraveSoftware/Brave-Browser", "Brave", "com.brave.Browser"),
        ("Microsoft Edge", "Edge", "com.microsoft.edgemac"),
        ("Arc/User Data", "Arc", "company.thebrowser.Browser"),
        ("Vivaldi", "Vivaldi", "com.vivaldi.Vivaldi"),
        ("Chromium", "Chromium", "org.chromium.Chromium"),
    ]
    /// Every Firefox edition shares the one Profiles folder, so any of them being open locks its files.
    static let firefoxOwners = ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
                                "org.mozilla.firefoxbeta", "Firefox"]
    /// Databases only: their -journal, -wal and -shm files always go with them (`Cleaner.companions`), so
    /// they're never offered on their own.
    static let browserFiles: [String: [String]] = [
        "history": ["History", "Visited Links", "Top Sites"],
        "cookies": ["Cookies", "Network/Cookies"],
        "forms": ["Web Data"],
        // The open tabs and windows, for "continue where you left off". "Sessions" is a folder; older versions kept files.
        "sessions": ["Sessions", "Current Session", "Current Tabs", "Last Session", "Last Tabs"],
    ]

    static let sessionNote = "Pinned tabs and tab groups that aren't saved elsewhere go too."
    /// What else a Chromium browser keeps in the files of a kind.
    static let chromiumNotes = [
        "forms": "Also holds saved addresses and cards for autofill, and search engines you added.",
        "sessions": sessionNote,
    ]

    /// The lists behind the Apple menu's Recent Items, by the start of their file names. The same folder holds the
    /// Finder sidebar's favourites, which are never offered.
    static let recentLists: [(file: String, title: String)] = [
        ("RecentApplications", "Recent apps"), ("RecentDocuments", "Recent documents"),
        ("RecentServers", "Recent servers"), ("RecentHosts", "Recent servers (by address)"),
    ]

    func recentItems(_ rule: Rule) -> [Finding] {
        // macOS guards this folder; without Full Disk Access it can't be read.
        guard env.fullDiskAccess else { return [] }
        let dir = env.home.appendingPathComponent("Library/Application Support/com.apple.sharedfilelist")
        guard !isSymlink(dir) else { return [] }
        let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        return Scanner.recentLists.flatMap { list in
            names.filter { n in
                let parts = n.split(separator: ".", omittingEmptySubsequences: false)
                return parts.count == 5 && n.hasPrefix("com.apple.LSSharedFileList.\(list.file).sfl")
                    && parts[4].dropFirst(3).allSatisfy(\.isNumber)
            }.compactMap { n in
                let url = dir.appendingPathComponent(n)
                guard Cleaner.isRegularFile(url.path) else { return nil }
                return finding(rule, url, title: list.title, bytes: DiskSize.allocated(url),
                               note: "The Apple menu may show the old list until you log out.")
            }
        }
    }

    func browserData(_ rule: Rule, _ kind: String) -> [Finding] {
        let support = env.home.appendingPathComponent("Library/Application Support")
        var out: [Finding] = []
        func add(_ url: URL, _ title: String, _ owners: [String], note: String? = nil) {
            guard fm.fileExists(atPath: url.path), !isSymlink(url) else { return }
            out.append(finding(rule, url, title: title, bytes: DiskSize.allocated(url), ownerHints: owners, note: note))
        }
        for (folder, name, bid) in Scanner.chromiumBrowsers {
            let base = support.appendingPathComponent(folder)
            let profiles = ((try? fm.contentsOfDirectory(atPath: base.path)) ?? [])
                .filter { $0 == "Default" || $0.hasPrefix("Profile ") }.sorted()
            for profile in profiles {
                for file in Scanner.browserFiles[kind] ?? [] {
                    let label = profiles.count > 1 ? "\(name) (\(profile))" : name
                    add(base.appendingPathComponent(profile).appendingPathComponent(file), "\(label) · \(file)", [bid],
                        note: Scanner.chromiumNotes[kind])
                }
            }
        }
        // Firefox keeps history and bookmarks in one file, so only cookies and form history are offered.
        let firefox = support.appendingPathComponent("Firefox/Profiles")
        let ffFiles = ["cookies": ["cookies.sqlite"], "forms": ["formhistory.sqlite"],
                       "sessions": ["sessionstore.jsonlz4", "sessionstore-backups"]][kind] ?? []
        for profile in ((try? fm.contentsOfDirectory(atPath: firefox.path)) ?? []).sorted() {
            for file in ffFiles {
                add(firefox.appendingPathComponent(profile).appendingPathComponent(file), "Firefox · \(file)", Scanner.firefoxOwners,
                    note: kind == "sessions" ? Scanner.sessionNote : nil)
            }
        }
        // Safari: only with Full Disk Access. Without it, peeking into Safari's container makes macOS ask.
        guard env.fullDiskAccess else { return out }
        if kind == "history" {
            add(env.home.appendingPathComponent("Library/Safari/History.db"), "Safari · History.db", ["com.apple.Safari"])
        }
        if kind == "cookies" {
            add(env.home.appendingPathComponent("Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies"),
                "Safari · Cookies", ["com.apple.Safari"])
        }
        return out
    }

    // MARK: helpers

    /// A finding for `rule`: its area and safety, and the item's path (or `detail`'s) shown under the title.
    private func finding(_ rule: Rule, _ url: URL, title: String, bytes: Int64, detail: URL? = nil, safety: Safety? = nil,
                         lastUsed: Date? = nil, ownerHints: [String] = [], appName: String? = nil, note: String? = nil) -> Finding {
        Finding(ruleID: rule.id, area: rule.area, url: url, title: title, detail: (detail ?? url).tildePath(home: env.home),
                bytes: bytes, safety: safety ?? rule.safety, lastUsed: lastUsed, ownerHints: ownerHints, note: note, appName: appName)
    }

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

