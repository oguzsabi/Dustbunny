import Foundation

public enum GuardError: Error, LocalizedError, Equatable {
    case missing
    case outsideAllowedFolders
    case protectedFolder(String)
    /// Its temporary folder is gone (macOS empties `/private/tmp` on restart) or isn't a private folder of yours.
    case tempFolderNotYours

    public var errorDescription: String? {
        switch self {
        case .tempFolderNotYours:
            return "Its temporary folder is gone (macOS empties it when the Mac restarts) or isn't only yours. If it's in the Trash, drag it out in Finder."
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
    /// Your own temporary folders outside home (`/private/tmp/claude-<uid>`). Only what's inside may move, and only
    /// while the folder is a real folder that you own and no one else can write to.
    public let tempFolders: [URL]
    /// `tempFolders` as `tempKey` spells them.
    private let tempKeys: [String]
    /// Lowercased: on a case-insensitive disk "~/documents" is Documents.
    private let exactlyProtected: Set<String>
    private let protectedTrees: [(String, String)]
    private let mailRoot: String
    private let preferencesRoot: String
    private let allowsTestSettings: Bool
    private let safariRoot: String
    private let appleContainerRoots: [String]
    /// The only places inside Apple's own app data that a rule may touch, exactly.
    private let appleContainerExceptions: [String]

    /// `testSettings`: whether settings files of test runs may go. The root helper never needs them, so it says no.
    public init(home: URL, applicationFolders: [URL], tempFolders: [URL] = [], testSettings: Bool = true) {
        self.allowsTestSettings = testSettings
        let h = PathGuard.resolve(home)
        self.home = h
        self.allowedRoots = [h] + applicationFolders.map(PathGuard.resolve)
        // Only folders named for this account (`…-<uid>`) outside home and the Applications folders, judged by the
        // path as written: resolving it would let a link in its place drop it from the list, and a path through that
        // link would then look like a path in home.
        let inside = self.allowedRoots.map { PathGuard.tempKey($0.path) }
        self.tempFolders = tempFolders.map(\.standardizedFileURL).filter { t in
            let written = PathGuard.tempKey(t.path)
            return t.lastPathComponent.hasSuffix("-\(getuid())")
                && !inside.contains { written == $0 || PathGuard.isInside(written, $0) || PathGuard.isInside($0, written) }
        }
        self.tempKeys = self.tempFolders.map { PathGuard.tempKey($0.path) }

        let topLevel = ["Library", "Library/Application Support", "Library/Caches", "Library/Logs",
                        "Library/Developer", "Library/Developer/Xcode", "Library/Preferences",
                        "Library/Containers", "Library/Group Containers",
                        "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public",
                        "Applications", "Developer", ".Trash", ".config", ".local", ".cache"]
        var exact = Set(topLevel.map { h.appendingPathComponent($0).path })
        exact.insert(h.path)
        for app in applicationFolders.map(PathGuard.resolve) { exact.insert(app.path) }
        self.exactlyProtected = Set(exact.map { $0.lowercased() })
        self.preferencesRoot = h.appendingPathComponent(TestSettings.folder).path.lowercased()
        self.mailRoot = h.appendingPathComponent("Library/Mail").path.lowercased()
        self.safariRoot = h.appendingPathComponent("Library/Safari").path.lowercased()
        self.appleContainerRoots = ["Library/Containers", "Library/Group Containers"].map { h.appendingPathComponent($0).path.lowercased() }
        self.appleContainerExceptions = [
            "Library/Containers/com.apple.mail/Data/Library/Mail Downloads",
            "Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies",
        ].map { h.appendingPathComponent($0).path.lowercased() }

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
            ("Library/Application Support/AddressBook", "those are your contacts"),
            ("Library/Calendars", "those are your calendars"),
            ("Library/Application Support/MobileSync", "those are your iPhone and iPad backups"),
            ("Library/Application Support/CallHistoryDB", "that's your call history"),
            ("Library/Application Support/com.apple.TCC", "those are your privacy settings"),
            ("Library/HomeKit", "that's your home setup"),
            ("Library/Photos", "those are your photo libraries"),
            ("Library/Passes", "those are your Wallet passes"),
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

    /// `/tmp` and `/var` are links to `/private/tmp` and `/private/var`, and Foundation drops the `/private` when
    /// it resolves a path that exists. Both spellings name the same place, so temp folders compare without it.
    static func withoutPrivate(_ path: String) -> String {
        for top in ["/private/tmp", "/private/var"] where path == top || isInside(path, top) {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    /// How temp folders and the paths in them are compared: without `/private`, and lowercased, as everywhere in the
    /// guard (on a case-insensitive disk CLAUDE-501 is claude-501).
    static func tempKey(_ path: String) -> String { withoutPrivate(path).lowercased() }

    /// The temp folder `path` lies inside, if any.
    private func tempFolder(containing path: String) -> URL? {
        let key = PathGuard.tempKey(path)
        return tempKeys.firstIndex { PathGuard.isInside(key, $0) }.map { tempFolders[$0] }
    }

    /// True for a real folder (not a link) owned by `uid` that only its owner can write to. In a folder everyone
    /// can write to, like `/private/tmp`, anyone could make a `claude-<uid>` first; a folder like that is never used.
    public static func isOwnPrivateFolder(_ url: URL, uid: uid_t = getuid()) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return ownsPrivateFolder(mode: st.st_mode, owner: st.st_uid, uid: uid)
    }

    static func ownsPrivateFolder(mode: mode_t, owner: uid_t, uid: uid_t) -> Bool {
        (mode & S_IFMT) == S_IFDIR && owner == uid && (mode & (S_IWGRP | S_IWOTH)) == 0
    }

    /// True when both paths are the same folder on disk (device and file number), whatever their spelling.
    static func isSameFolder(_ a: String, _ b: String) -> Bool {
        var sa = stat(), sb = stat()
        guard lstat(a, &sa) == 0, lstat(b, &sb) == 0 else { return false }
        return sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino
    }

    public static let mediaLibraryExtensions: Set<String> = ["photoslibrary", "musiclibrary", "tvlibrary"]
    /// Bundles that only make sense whole: apps and creative projects.
    static let wholeOnlyExtensions: Set<String> = ["app", "fcpbundle", "logicx", "imovielibrary", "band", "aplibrary"]

    /// True if a real folder (not a link) holds a media library within three levels.
    static func holdsMediaLibrary(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [.skipsPackageDescendants],
                                                     errorHandler: { _, _ in true }) else { return false }
        while let child = e.nextObject() as? URL {
            if mediaLibraryExtensions.contains(child.pathExtension.lowercased()) { return true }
            if e.level >= 3 { e.skipDescendants() }
        }
        return false
    }

    /// Throws unless `url` is safe to move to the Trash. Returns the resolved URL to act on.
    /// `lookingInside` false leaves out the one check that reads what's in a folder: only for listing one macOS would
    /// ask about, never for a move.
    @discardableResult
    public func check(_ url: URL, lookingInside: Bool = true) throws -> URL {
        // Gone is gone, whatever folder it was in (the temp folder may be gone with it): "already gone", not refused.
        guard Cleaner.fileID(url.standardizedFileURL.path) != nil else { throw GuardError.missing }
        try checkTempSpelling(url)
        return try verdict(PathGuard.resolveParent(url), destination: false, lookingInside: lookingInside)
    }

    /// Throws unless something may be put back at `url`, which doesn't need to exist yet.
    /// Putting a piece back into a media library repairs it, so that's allowed.
    @discardableResult
    public func checkDestination(_ url: URL) throws -> URL {
        try checkTempSpelling(url)
        return try verdict(PathGuard.resolveParent(url), destination: true)
    }

    /// A path written inside a temp folder needs that folder to be yours before its links are resolved: someone else
    /// can put a link named `claude-<uid>` in `/private/tmp`, and resolving it would make the path look like a
    /// path in home.
    private func checkTempSpelling(_ url: URL) throws {
        if let temp = tempFolder(containing: url.standardizedFileURL.path), !PathGuard.isOwnPrivateFolder(temp) {
            throw GuardError.tempFolderNotYours
        }
    }

    private func verdict(_ r: URL, destination: Bool, lookingInside: Bool = true) throws -> URL {
        let p = r.path
        let temp = tempFolder(containing: p)
        guard temp != nil || allowedRoots.contains(where: { PathGuard.isInside(p, $0.path) }) else {
            throw GuardError.outsideAllowedFolders
        }
        // Checked on every call, not once: the folder can be gone (macOS empties /private/tmp on restart) or replaced.
        if let temp {
            // The name matches in any letter case, so the folder the path goes through must be the temp folder
            // itself: on a case-sensitive disk, CLAUDE-501 next to claude-501 is someone else's.
            // Both without "/private": Foundation keeps it on a path whose folders are gone (Put back).
            let through = String(PathGuard.withoutPrivate(p).prefix(PathGuard.withoutPrivate(temp.path).count))
            guard PathGuard.isOwnPrivateFolder(temp), PathGuard.isSameFolder(through, temp.path) else {
                throw GuardError.tempFolderNotYours
            }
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
        // Your settings stay, except files named the way test runs name theirs (`TestSettings.parse`), directly in the
        // folder. Only a real file may go: never a folder or a link with such a name.
        if allowsTestSettings, (lp as NSString).deletingLastPathComponent == preferencesRoot, TestSettings.parse(r.lastPathComponent) != nil {
            guard destination || Cleaner.isRegularFile(p) else { throw GuardError.protectedFolder("those are your settings") }
            return r
        }
        for (tree, why) in protectedTrees where lp == tree || PathGuard.isInside(lp, tree) {
            throw GuardError.protectedFolder(why)
        }
        // Safari keeps bookmarks, reading list and passwords' metadata here; only its history files may go.
        if lp == safariRoot || PathGuard.isInside(lp, safariRoot) {
            let rel = lp.dropFirst(safariRoot.count + 1)
            guard ["history.db", "history.db-wal", "history.db-shm"].contains(String(rel)) else {
                throw GuardError.protectedFolder("that's Safari's data: bookmarks, reading list, settings")
            }
        }
        // Apple's own apps (Notes, Calendar, Reminders, Voice Memos, Journal…) keep what you made in their
        // containers. None of it is touched, except the exact places a rule cleans.
        for root in appleContainerRoots where PathGuard.isInside(lp, root) {
            let name = lp.dropFirst(root.count + 1).split(separator: "/").first.map(String.init) ?? ""
            let isApple = name.hasPrefix("com.apple.") || name.hasPrefix("group.com.apple.")
            if isApple && !appleContainerExceptions.contains(where: { lp == $0 || PathGuard.isInside(lp, $0) }) {
                throw GuardError.protectedFolder("it's data of an Apple app, like your notes or calendars")
            }
        }
        // A piece of an app or a project bundle breaks the whole thing; only the whole bundle may go.
        if !destination, r.pathComponents.dropLast().contains(where: {
            PathGuard.wholeOnlyExtensions.contains(($0 as NSString).pathExtension.lowercased())
        }) {
            throw GuardError.protectedFolder("it's inside an app or a project; remove the whole thing")
        }
        // The library itself and anything inside it: removing a piece breaks the whole library.
        if !destination, r.pathComponents.contains(where: { PathGuard.mediaLibraryExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) {
            throw GuardError.protectedFolder("it's a media library; clean it from inside its app")
        }
        // A folder that holds a media library would take the library with it.
        if !destination, lookingInside, PathGuard.holdsMediaLibrary(r) {
            throw GuardError.protectedFolder("a media library is inside it; clean that from inside its app")
        }
        return r
    }
}
