import Foundation

/// An app Dustbunny saw in an Applications folder, remembered so it can tell when the app is gone.
public struct KnownApp: Codable, Hashable, Sendable {
    public let bundleID: String
    public let name: String
    public let path: String

    public init(bundleID: String, name: String, path: String) {
        self.bundleID = bundleID
        self.name = name
        self.path = path
    }
}

/// Tells which apps were deleted since Dustbunny last looked, however they went (dragged to the Trash,
/// deleted by another tool), so it can offer to clean up what they left in the Library. Read-only.
public enum RemovedApps {
    /// The apps worth remembering: the ones the Uninstaller would list. macOS's own apps and Dustbunny
    /// itself are left out.
    public static func snapshot(_ apps: [InstalledApp]) -> [KnownApp] {
        apps.filter { offerable($0.bundleID) }
            .map { KnownApp(bundleID: $0.bundleID, name: $0.name, path: $0.url.path) }
    }

    /// Whether files left by an app with this bundle ID may be offered. Not macOS's own apps or Dustbunny,
    /// and only an ID shaped like one ("com.example.App"): a short one like "com.google" would match every
    /// "com.google.…" folder, other apps' included.
    public static func offerable(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        guard AppTraces.bundleID(fromEntry: bundleID, folder: "") == bundleID else { return false }
        return (!AppTraces.isApple(id) || AppTraces.removableApple.contains(bundleID)) && !id.contains("dustbunny")
    }

    /// The apps in `known` that are gone. An app counts as gone only when no app with its bundle ID is in the
    /// Applications folders now and `copyElsewhere` (macOS, asked about copies outside a Trash) knows of
    /// none either. So an app that was updated in place, renamed, or moved to another folder is not gone.
    /// `skip` holds paths Dustbunny moved itself: the person chose what to remove there already.
    public static func gone(known: [KnownApp], now: [InstalledApp], skip: Set<String> = [],
                            copyElsewhere: (String) -> Bool) -> [KnownApp] {
        let present = Set(now.map { $0.bundleID.lowercased() })
        // Paths compared with their folder's links resolved: the same app may be named through /var or /private/var.
        func key(_ path: String) -> String { PathGuard.resolveParent(URL(fileURLWithPath: path)).path }
        let skipped = Set(skip.map(key))
        var seen = Set<String>()
        return known.filter { app in
            let id = app.bundleID.lowercased()
            guard offerable(app.bundleID), !present.contains(id), !skipped.contains(key(app.path)),
                  seen.insert(id).inserted else { return false }
            return !copyElsewhere(app.bundleID)
        }
    }

    /// True for a path inside a Trash: the home Trash or a volume's `.Trashes`. A copy there is deleted.
    public static func isInTrash(_ path: String) -> Bool {
        path.contains("/.Trash/") || path.contains("/.Trashes/")
    }

    /// What a deleted app left in the Library, found the way the Uninstaller finds an app's files, without
    /// anything that belongs to an app still installed: an entry named after its bundle ID (or a helper or
    /// parent of it, as the leftovers rule reads them) or, for a match by name, after its name.
    public static func leftovers(of app: KnownApp, home: URL, installed: [InstalledApp]) -> [AppTrace] {
        withoutOthers(AppTraces.traces(of: InstalledApp(url: URL(fileURLWithPath: app.path), name: app.name,
                                                        bundleID: app.bundleID, version: nil), home: home),
                      others: installed)
    }

    /// `traces` without the ones that belong to an app in `others`. The Uninstaller asks it with the apps that
    /// stay, so "also move its data" takes what would be offered once the app is gone, and no more.
    /// Also asked about files already listed as left behind, when an app comes back.
    public static func withoutOthers(_ traces: [AppTrace], others: [InstalledApp]) -> [AppTrace] {
        let ids = others.map { $0.bundleID.lowercased() }
        return traces.filter { t in
            let name = t.url.lastPathComponent
            let folder = t.url.deletingLastPathComponent().path
            let place = AppTraces.places.map(\.folder).first { folder.hasSuffix("/" + $0) }
                ?? (folder.hasSuffix("/Library/Group Containers") ? "Library/Group Containers" : "")
            if let entry = AppTraces.bundleID(fromEntry: name, folder: place)?.lowercased(),
               ids.contains(where: { entry == $0 || entry.hasPrefix($0 + ".") || $0.hasPrefix(entry + ".") }) {
                return false
            }
            // A folder named only like the app may be one its editions share: every Firefox keeps its profiles in
            // "Firefox". Another app with that word in its name or bundle ID keeps it.
            return t.exact || !others.contains {
                RunningAppMatcher.startsWord(name, in: $0.name) || RunningAppMatcher.startsWord(name, in: $0.bundleID)
            }
        }
    }
}
