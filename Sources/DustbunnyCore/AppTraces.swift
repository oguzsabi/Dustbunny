import Foundation

/// An app in one of the Applications folders.
public struct InstalledApp: Identifiable, Hashable, Sendable {
    public let url: URL
    public let name: String
    public let bundleID: String
    public let version: String?
    public var id: String { url.path }
}

/// Something an app keeps in the Library.
public struct AppTrace: Hashable, Sendable {
    public let url: URL
    /// Matched by bundle ID, so it surely belongs to the app. Name matches are only likely.
    public let exact: Bool
}

/// Finds the files an app spreads around ~/Library, and files left by apps that are gone.
/// Read-only. Library/Preferences is never offered (PathGuard protects it).
public enum AppTraces {
    /// Library folders apps keep data in, and the suffix their entries carry.
    static let places: [(folder: String, suffix: String, helpers: Bool, byName: Bool)] = [
        ("Library/Application Support", "", false, true),
        ("Library/Caches", "", true, true),
        ("Library/Logs", "", false, true),
        ("Library/HTTPStorages", "", true, false),
        ("Library/HTTPStorages", ".binarycookies", false, false),
        ("Library/Cookies", ".binarycookies", false, false),
        ("Library/WebKit", "", false, false),
        ("Library/Containers", "", true, false),
        ("Library/Application Scripts", "", true, false),
        ("Library/Saved Application State", ".savedState", false, false),
        ("Library/LaunchAgents", ".plist", true, false),
    ]
    /// Where orphans are looked for. Caches and Logs are left to the junk rules.
    static let orphanFolders: Set<String> = [
        "Library/Application Support", "Library/HTTPStorages", "Library/Cookies", "Library/WebKit",
        "Library/Containers", "Library/Group Containers", "Library/Application Scripts",
        "Library/Saved Application State", "Library/LaunchAgents",
    ]

    /// Apps in these folders and one level of subfolders (like Utilities or Setapp).
    public static func installedApps(in folders: [URL]) -> [InstalledApp] {
        let fm = FileManager.default
        var out: [InstalledApp] = []
        func add(_ dir: URL, depth: Int) {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                          options: [.skipsHiddenFiles]) else { return }
            for item in items {
                if (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
                if item.pathExtension == "app" {
                    let b = Bundle(url: item)
                    guard let bid = b?.bundleIdentifier else { continue }
                    out.append(InstalledApp(url: item, name: item.deletingPathExtension().lastPathComponent, bundleID: bid,
                                            version: b?.infoDictionary?["CFBundleShortVersionString"] as? String))
                } else if depth == 0, (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    add(item, depth: 1)
                }
            }
        }
        for f in folders { add(f, depth: 0) }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Library items that belong to `app`.
    public static func traces(of app: InstalledApp, home: URL) -> [AppTrace] {
        let fm = FileManager.default
        let id = app.bundleID
        let lid = id.lowercased()
        let lname = app.name.lowercased()
        var found: [String: AppTrace] = [:]

        for place in places {
            let dir = home.appendingPathComponent(place.folder)
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in names {
                let l = name.lowercased()
                var exact = l == lid + place.suffix.lowercased()
                if !exact && place.helpers && l.hasPrefix(lid + ".") { exact = true }
                let byName = place.byName && name.count >= 3 && l == lname
                guard exact || byName else { continue }
                let url = dir.appendingPathComponent(name)
                if found[url.path] == nil { found[url.path] = AppTrace(url: url, exact: exact) }
            }
        }
        // Group containers are named "TEAMID.bundle.id" or "group.bundle.id".
        let groups = home.appendingPathComponent("Library/Group Containers")
        for name in (try? fm.contentsOfDirectory(atPath: groups.path)) ?? [] {
            let l = name.lowercased()
            if l == "group." + lid || l.hasSuffix("." + lid) {
                let url = groups.appendingPathComponent(name)
                found[url.path] = AppTrace(url: url, exact: true)
            }
        }
        return found.values.sorted { $0.url.path < $1.url.path }
    }

    /// A name shaped like a bundle ID ("com.example.App"), with the folder's suffix and any team or group prefix removed.
    static func bundleID(fromEntry name: String, folder: String) -> String? {
        var n = name
        for suffix in [".savedState", ".binarycookies", ".plist"] where n.hasSuffix(suffix) { n.removeLast(suffix.count) }
        if folder == "Library/Group Containers" {
            if n.hasPrefix("group.") { n.removeFirst(6) }
            else if let dot = n.firstIndex(of: "."), n[..<dot].count == 10, n[..<dot].allSatisfy({ $0.isUppercase || $0.isNumber }) {
                n = String(n[n.index(after: dot)...])
            }
        }
        let parts = n.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts.allSatisfy({ !$0.isEmpty }),
              parts[0].count <= 6, parts[0].allSatisfy({ $0.isLowercase || $0.isNumber }),
              n.allSatisfy({ $0.isLetter || $0.isNumber || "-_.".contains($0) })
        else { return nil }
        return n
    }

    /// Library items whose app is no longer on this Mac.
    /// `appExists` asks macOS whether any app with that bundle ID is known.
    public static func orphans(home: URL, installedIDs: Set<String>, appExists: (String) -> Bool) -> [URL] {
        let fm = FileManager.default
        let installed = installedIDs.map { $0.lowercased() }
        var out: [URL] = []
        for folder in orphanFolders.sorted() {
            let dir = home.appendingPathComponent(folder)
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                guard let id = bundleID(fromEntry: name, folder: folder) else { continue }
                let l = id.lowercased()
                if l.hasPrefix("com.apple.") || l.hasPrefix("group.com.apple.") || l.contains("dustbunny") { continue }
                // Belongs to an installed app, or to one of its helpers.
                if installed.contains(where: { l == $0 || l.hasPrefix($0 + ".") || $0.hasPrefix(l + ".") }) { continue }
                if appExists(id) { continue }
                out.append(dir.appendingPathComponent(name))
            }
        }
        return out
    }
}
