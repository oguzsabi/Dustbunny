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
        self.exactlyProtected = exact
        self.mailRoot = h.appendingPathComponent("Library/Mail").path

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
        self.protectedTrees = trees.map { (h.appendingPathComponent($0.0).path, $0.1) }
    }

    static func resolve(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// Resolves the parent's symlinks but keeps the item itself, so a symlink is trashed as a link.
    static func resolveParent(_ url: URL) -> URL {
        let u = url.standardizedFileURL
        return resolve(u.deletingLastPathComponent()).appendingPathComponent(u.lastPathComponent)
    }

    static func isInside(_ child: String, _ parent: String) -> Bool {
        child.hasPrefix(parent.hasSuffix("/") ? parent : parent + "/")
    }

    /// Throws unless `url` is safe to move to the Trash. Returns the resolved URL to act on.
    @discardableResult
    public func check(_ url: URL) throws -> URL {
        let r = PathGuard.resolveParent(url)
        var st = stat()
        guard lstat(r.path, &st) == 0 else { throw GuardError.missing }
        let p = r.path
        guard allowedRoots.contains(where: { PathGuard.isInside(p, $0.path) }) else {
            throw GuardError.outsideAllowedFolders
        }
        if exactlyProtected.contains(p) { throw GuardError.protectedFolder("it's one of your main folders") }
        // Mail is off limits, except the attachment copies it downloaded (Library/Mail/V*/…/Attachments/…).
        if PathGuard.isInside(p, mailRoot) {
            let rel = p.dropFirst(mailRoot.count + 1).split(separator: "/")
            if rel.first?.hasPrefix("V") == true, let i = rel.firstIndex(of: "Attachments"), i < rel.count - 1 {
                return r
            }
            throw GuardError.protectedFolder("that's your mail")
        }
        for (tree, why) in protectedTrees where p == tree || PathGuard.isInside(p, tree) {
            throw GuardError.protectedFolder(why)
        }
        let ext = r.pathExtension.lowercased()
        if ["photoslibrary", "musiclibrary", "tvlibrary"].contains(ext) {
            throw GuardError.protectedFolder("it's a media library; clean it from inside its app")
        }
        return r
    }
}
