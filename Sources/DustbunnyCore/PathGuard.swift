import Foundation

public enum GuardError: Error, LocalizedError, Equatable {
    case missing
    case outsideAllowedFolders
    case protectedFolder(String)

    public var errorDescription: String? {
        switch self {
        case .missing: return "It's already gone."
        case .outsideAllowedFolders: return "It's outside the folders Dustbunny is allowed to touch."
        case .protectedFolder(let why): return "Dustbunny never touches this: \(why)."
        }
    }
}

/// The last check before anything moves. Every path that gets trashed goes through here,
/// whatever rule found it.
public struct PathGuard: Sendable {
    public let home: URL
    public let allowedRoots: [URL]
    /// Lowercased: on a case-insensitive disk "~/documents" is Documents.
    private let exactlyProtected: Set<String>
    private let protectedTrees: [(String, String)]
    private let mailRoot: String

    public init(home: URL, applicationFolders: [URL]) {
        let h = PathGuard.resolve(home)
        self.home = h
        self.allowedRoots = [h] + applicationFolders.map(PathGuard.resolve)

        let topLevel = ["Library", "Library/Application Support", "Library/Caches", "Library/Logs",
                        "Library/Developer", "Library/Developer/Xcode", "Library/Preferences",
                        "Library/Containers", "Library/Group Containers",
                        "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public",
                        "Applications", "Developer", ".Trash", ".config", ".local", ".cache"]
        var exact = Set(topLevel.map { h.appendingPathComponent($0).path })
        exact.insert(h.path)
        for app in applicationFolders.map(PathGuard.resolve) { exact.insert(app.path) }
        self.exactlyProtected = Set(exact.map { $0.lowercased() })
        self.mailRoot = h.appendingPathComponent("Library/Mail").path.lowercased()

        let trees: [(String, String)] = [
            ("Library/Keychains", "your passwords live there"),
            ("Library/Mobile Documents", "that's iCloud Drive"),
            ("Library/CloudStorage", "that's cloud storage"),
            ("Library/Mail", "that's your mail"),
            ("Library/Messages", "that's your messages"),
            ("Library/Preferences", "those are your settings"),
            ("Library/Accounts", "those are your accounts"),
            (".ssh", "your SSH keys live there"),
            (".gnupg", "your signing keys live there"),
            (".Trash", "it's already in the Trash"),
        ]
        self.protectedTrees = trees.map { (h.appendingPathComponent($0.0).path.lowercased(), $0.1) }
    }

    static func resolve(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// Resolves the parent's symlinks but keeps the item itself, so a symlink is trashed as a link.
    /// This is the path the guard checks and the Cleaner records.
    public static func resolveParent(_ url: URL) -> URL {
        let u = url.standardizedFileURL
        return resolve(u.deletingLastPathComponent()).appendingPathComponent(u.lastPathComponent)
    }

    static func isInside(_ child: String, _ parent: String) -> Bool {
        child.hasPrefix(parent.hasSuffix("/") ? parent : parent + "/")
    }

    public static let mediaLibraryExtensions: Set<String> = ["photoslibrary", "musiclibrary", "tvlibrary"]

    /// Throws unless `url` is safe to move to the Trash. Returns the resolved URL to act on.
    @discardableResult
    public func check(_ url: URL) throws -> URL {
        let r = PathGuard.resolveParent(url)
        var st = stat()
        guard lstat(r.path, &st) == 0 else { throw GuardError.missing }
        return try verdict(r, destination: false)
    }

    /// Throws unless something may be put back at `url`, which doesn't need to exist yet.
    /// Putting a piece back into a media library repairs it, so that's allowed.
    @discardableResult
    public func checkDestination(_ url: URL) throws -> URL {
        try verdict(PathGuard.resolveParent(url), destination: true)
    }

    private func verdict(_ r: URL, destination: Bool) throws -> URL {
        let p = r.path
        guard allowedRoots.contains(where: { PathGuard.isInside(p, $0.path) }) else {
            throw GuardError.outsideAllowedFolders
        }
        let lp = p.lowercased()
        if exactlyProtected.contains(lp) { throw GuardError.protectedFolder("it's one of your main folders") }
        // Mail is off limits, except the attachment copies it downloaded (Library/Mail/V*/…/Attachments/…).
        if PathGuard.isInside(lp, mailRoot) {
            let rel = lp.dropFirst(mailRoot.count + 1).split(separator: "/")
            if rel.first?.hasPrefix("v") == true, let i = rel.firstIndex(of: "attachments"), i < rel.count - 1 {
                return r
            }
            throw GuardError.protectedFolder("that's your mail")
        }
        for (tree, why) in protectedTrees where lp == tree || PathGuard.isInside(lp, tree) {
            throw GuardError.protectedFolder(why)
        }
        // The library itself and anything inside it: removing a piece breaks the whole library.
        if !destination, r.pathComponents.contains(where: { PathGuard.mediaLibraryExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) {
            throw GuardError.protectedFolder("it's a media library; clean it from inside its app")
        }
        return r
    }
}
