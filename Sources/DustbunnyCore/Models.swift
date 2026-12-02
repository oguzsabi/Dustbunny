import Foundation

/// The screens findings are grouped into.
public enum Area: String, CaseIterable, Codable, Sendable, Identifiable {
    case junk
    case developer
    case projects
    case apps
    case largeFiles

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .junk: return "System Junk"
        case .developer: return "Developer Junk"
        case .projects: return "Old Projects"
        case .apps: return "Unused Apps"
        case .largeFiles: return "Large Files"
        }
    }

    public var blurb: String {
        switch self {
        case .junk: return "Caches and logs that apps make again on their own."
        case .developer: return "Build output and download caches from your dev tools."
        case .projects: return "Dependencies and build folders in projects you haven't touched in a while."
        case .apps: return "Apps you haven't opened in months."
        case .largeFiles: return "Big files in your personal folders. Only you know if you still need them."
        }
    }
}

/// How careful the person needs to be.
public enum Safety: Int, Codable, Sendable, Comparable {
    /// Rebuilt automatically. Pre-selected.
    case safe = 0
    /// Probably fine, but look first. Never pre-selected.
    case review = 1

    public static func < (a: Safety, b: Safety) -> Bool { a.rawValue < b.rawValue }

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

    public init(ruleID: String, area: Area, url: URL, title: String, detail: String,
                bytes: Int64, safety: Safety, lastUsed: Date? = nil, ownerHints: [String] = [], note: String? = nil) {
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
    }
}

/// A running app, as far as the cleaner cares.
public struct RunningApp: Sendable, Hashable {
    public let bundleID: String
    public let name: String
    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

public enum RunningAppMatcher {
    /// Returns the name of a running app that owns one of the hints, if any.
    public static func blockingApp(for hints: [String], running: [RunningApp]) -> String? {
        for raw in hints {
            let hint = raw.lowercased()
            guard hint.count >= 3 else { continue }
            for app in running {
                let bid = app.bundleID.lowercased()
                let name = app.name.lowercased()
                if bid == hint || bid.hasPrefix(hint + ".") || hint.hasPrefix(bid + ".") { return app.name }
                // Short names ("Pen") only match whole words at the start ("pen-updater").
                if name.count >= 3 && (name == hint || ["-", ".", " ", "_"].contains(where: { hint.hasPrefix(name + $0) })) {
                    return app.name
                }
                if hint.count >= 4 && name.count >= 4 && (name.contains(hint) || hint.contains(name)) { return app.name }
            }
        }
        return nil
    }
}

public enum Bytes {
    public static func format(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        return f.string(fromByteCount: bytes)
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
