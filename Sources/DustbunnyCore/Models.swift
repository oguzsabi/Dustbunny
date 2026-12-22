import Foundation

/// The screens findings are grouped into.
public enum Area: String, CaseIterable, Codable, Sendable, Identifiable {
    case junk
    case developer
    case aiClutter
    case projects
    case mail
    case apps
    case leftovers
    case largeFiles
    case downloads
    case spaceMap
    case uninstall
    case duplicates
    case similarImages
    case loginItems
    case privacy

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .junk: return "System Junk"
        case .developer: return "Developer Junk"
        case .aiClutter: return "AI Clutter"
        case .projects: return "Old Projects"
        case .mail: return "Mail Attachments"
        case .apps: return "Unused Apps"
        case .leftovers: return "Leftovers"
        case .largeFiles: return "Large Files"
        case .downloads: return "Downloads"
        case .spaceMap: return "Space Map"
        case .uninstall: return "Uninstaller"
        case .duplicates: return "Duplicates"
        case .similarImages: return "Similar Images"
        case .loginItems: return "Login & Background"
        case .privacy: return "Privacy"
        }
    }

    public var blurb: String {
        switch self {
        case .junk: return "Caches and logs that apps make again on their own."
        case .developer: return "Build output and download caches from your dev tools."
        case .aiClutter: return "Models and caches from AI tools. They download again when a tool needs them."
        case .projects: return "Dependencies and build folders in projects you haven't touched in a while."
        case .mail: return "Attachments Mail downloaded. With iCloud, Gmail, Exchange or IMAP they stay on the mail server and Mail fetches them again; with a POP account they may be the only copy."
        case .apps: return "Apps you haven't opened in months."
        case .leftovers: return "Data left behind by apps that are no longer on this Mac, and by test runs."
        case .largeFiles: return "Big files in your home folder. Only you know if you still need them."
        case .downloads: return "Things you downloaded a while ago and haven't opened since."
        // These have screens of their own, with their own header.
        case .spaceMap, .uninstall, .duplicates, .similarImages, .loginItems: return ""
        case .privacy: return "Browsing history and cookies your browsers keep."
        }
    }

    /// Part of the one-click Smart Scan. The other areas are scanned on their own screen: macOS asks
    /// permission for their folders, or they're tools (Space Map, Uninstaller, Duplicates…).
    public static let smartScan = allCases.filter(\.inSmartScan)

    public var inSmartScan: Bool {
        switch self {
        case .largeFiles, .downloads, .mail, .spaceMap, .uninstall, .duplicates, .similarImages, .loginItems, .privacy: return false
        default: return true
        }
    }
}

/// How careful the person needs to be.
public enum Safety: Int, Codable, Sendable {
    /// Rebuilt automatically. Pre-selected.
    case safe = 0
    /// Probably fine, but look first. Never pre-selected.
    case review = 1

    public var label: String {
        switch self {
        case .safe: return "Safe"
        case .review: return "Check first"
        }
    }
}

/// One thing that could be moved to the Trash.
public struct Finding: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let ruleID: String
    public let area: Area
    public let url: URL
    public let title: String
    public let detail: String
    public let bytes: Int64
    public let safety: Safety
    public let lastUsed: Date?
    /// Bundle IDs or app names that must not be running when this is cleaned.
    public let ownerHints: [String]
    public let note: String?
    /// For what a removed app left behind: the app's name, when it's known.
    public let appName: String?
    /// For a find that stands for many small files of one kind: each of them. `url` is then the pattern their names
    /// share ("…/MeasureTests-*.plist"), not a file. Empty for every other find.
    public let files: [FoundFile]

    public init(ruleID: String, area: Area, url: URL, title: String, detail: String,
                bytes: Int64, safety: Safety, lastUsed: Date? = nil, ownerHints: [String] = [], note: String? = nil,
                appName: String? = nil, files: [FoundFile] = []) {
        self.ruleID = ruleID
        self.area = area
        self.url = url
        self.title = title
        self.detail = detail
        self.bytes = bytes
        self.safety = safety
        self.lastUsed = lastUsed
        self.ownerHints = ownerHints
        self.note = note
        self.appName = appName
        self.files = files
    }

    /// What really moves: a find for each of its files, or the find itself.
    public var each: [Finding] {
        files.isEmpty ? [self] : files.map {
            Finding(ruleID: ruleID, area: area, url: URL(fileURLWithPath: $0.path, isDirectory: false), title: title, detail: $0.path,
                    bytes: $0.bytes, safety: safety, lastUsed: lastUsed, ownerHints: ownerHints, note: note, appName: appName)
        }
    }

    /// How many items it stands for.
    public var count: Int { max(1, files.count) }
    /// What to show in Finder.
    public var example: URL { files.first.map { URL(fileURLWithPath: $0.path) } ?? url }

    /// The find without what moved (or sat in a folder that moved); nil when nothing is left of it.
    public func without(_ gone: Set<String>) -> Finding? {
        guard !files.isEmpty else { return Cleaner.isGone(PathGuard.resolveParent(url).path, in: gone) ? nil : self }
        let folder = PathGuard.resolveParent(url).deletingLastPathComponent().path
        if Cleaner.isGone(folder, in: gone) { return nil }
        let left = files.filter { !gone.contains(folder + "/" + ($0.path as NSString).lastPathComponent) }
        if left.isEmpty { return nil }
        return left.count == files.count ? self
            : Finding(ruleID: ruleID, area: area, url: url, title: title, detail: detail, bytes: left.reduce(0) { $0 + $1.bytes },
                      safety: safety, lastUsed: lastUsed, ownerHints: ownerHints, note: note, appName: appName, files: left)
    }
}

/// One file of a find that stands for many.
public struct FoundFile: Hashable, Sendable {
    public let path: String
    public let bytes: Int64
    public init(path: String, bytes: Int64) {
        self.path = path
        self.bytes = bytes
    }
}

/// A running app, as far as the cleaner cares.
public struct RunningApp: Sendable, Hashable {
    public let bundleID: String
    public let name: String
    /// A background extension (Finder, widget, share) that macOS runs on its own, not an app you opened. There's
    /// no way to quit one like an app, and it can keep running while its app is closed.
    public let isExtension: Bool
    /// Its process, to ask it to quit.
    public let pid: Int32?
    /// Whether Dustbunny offers to quit it: not Dustbunny itself, an extension, or a part of macOS like Finder.
    public let canQuit: Bool
    /// Lowercased once here: the matcher runs for every row on every redraw.
    let lowerBundleID: String
    let lowerName: String
    public init(bundleID: String, name: String, isExtension: Bool = false, pid: Int32? = nil, canQuit: Bool = false) {
        self.bundleID = bundleID
        self.name = name
        self.isExtension = isExtension
        self.pid = pid
        self.canQuit = canQuit && pid != nil && !isExtension
        lowerBundleID = bundleID.lowercased()
        lowerName = name.lowercased()
    }
}

public enum RunningAppMatcher {
    /// Returns the name of a running app that owns one of the hints, if any.
    public static func blockingApp(for hints: [String], running: [RunningApp]) -> String? {
        for raw in hints {
            let hint = raw.lowercased()
            if let app = running.first(where: { matches(raw, hint, $0) }) { return app.name }
        }
        return nil
    }

    /// Every running app that owns one of the hints, the one `blockingApp` names first: all of them have to quit.
    public static func blockingApps(for hints: [String], running: [RunningApp]) -> [RunningApp] {
        var out: [RunningApp] = []
        for raw in hints {
            let hint = raw.lowercased()
            for app in running where matches(raw, hint, app) && !out.contains(app) { out.append(app) }
        }
        return out
    }

    /// Bundle ID endings that say nothing about whose app it is (com.spotify.client).
    private static let genericEndings: Set<String> = ["agent", "client", "desktop", "helper", "launcher", "macos", "main", "updater"]

    /// `hint` is `raw` in lowercase.
    private static func matches(_ raw: String, _ hint: String, _ app: RunningApp) -> Bool {
        guard hint.count >= 3 else { return false }
        let bid = app.lowerBundleID, name = app.lowerName
        if bid == hint || bid.hasPrefix(hint + ".") || hint.hasPrefix(bid + ".") { return true }
        // A folder named like the end of a bundle ID: the ChatGPT app is com.openai.codex and keeps "Codex" folders.
        if hint.count >= 4 && !genericEndings.contains(hint) && bid.hasSuffix("." + hint) { return true }
        // Short names ("Pen") only match whole words at the start ("pen-updater").
        if name.count >= 3 && (name == hint || ["-", ".", " ", "_"].contains(where: { hint.hasPrefix(name + $0) })) {
            return true
        }
        // Longer names match inside each other only at a word start, so "Code" (VS Code) doesn't
        // match "com.apple.dt.Xcode" while "Spotify" still matches "com.example.SpotifyHelper".
        return hint.count >= 4 && name.count >= 4 && (startsWord(app.name, in: raw) || startsWord(raw, in: app.name))
    }

    /// True when `needle` appears in `text`, ignoring case, at a word start: the beginning, after a character
    /// that isn't a letter or digit, or at a capital right after a lowercase letter ("GoogleChrome").
    static func startsWord(_ needle: String, in text: String) -> Bool {
        let original = Array(text), lower = Array(text.lowercased()), n = Array(needle.lowercased())
        guard !n.isEmpty, n.count <= lower.count else { return false }
        let caseKnown = original.count == lower.count
        for i in 0...(lower.count - n.count) where lower[i..<(i + n.count)].elementsEqual(n) {
            if i == 0 { return true }
            let prev = caseKnown ? original[i - 1] : lower[i - 1]
            if !(prev.isLetter || prev.isNumber) { return true }
            if caseKnown && original[i].isUppercase && prev.isLowercase { return true }
        }
        return false
    }
}

public enum Bytes {
    public static func format<T: BinaryInteger>(_ bytes: T) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        return f.string(fromByteCount: Int64(clamping: bytes))
    }
}

public extension URL {
    /// Path with the home folder shown as ~.
    func tildePath(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let h = home.standardizedFileURL.path
        let p = standardizedFileURL.path
        if p == h { return "~" }
        if p.hasPrefix(h + "/") { return "~" + p.dropFirst(h.count) }
        return p
    }
}
