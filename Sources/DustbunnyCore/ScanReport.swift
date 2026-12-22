import Foundation

/// What `dustbunny scan` prints: the finds of one scan in a fixed, versioned shape for scripts and AI agents.
/// Fields may be added in schema 1; renaming or removing one needs schema 2.
public struct ScanReport: Codable, Equatable, Sendable {
    public static let currentSchema = 1

    /// Each path once, even when two areas list it (Large Files and Downloads can).
    public struct Totals: Codable, Equatable, Sendable {
        public let count: Int
        public let bytes: Int64
        /// Bytes of the finds the app would pick for you.
        public let preselectedBytes: Int64
    }

    public struct Item: Codable, Equatable, Sendable {
        public let path: String
        public let rule: String
        public let area: String
        public let title: String
        public let detail: String
        public let bytes: Int64
        /// "safe" (rebuilds itself) or "check-first".
        public let safety: String
        /// The app would pick it for you: Safe, its app closed, not hidden.
        public let preselected: Bool
        /// The open app that must quit before this can be cleaned.
        public let lockedBy: String?
        /// macOS protects it (an App Store app, a file made with sudo): only Finder can move it, with a password.
        public let needsPassword: Bool
        public let lastUsed: Date?
        public let note: String?
        /// For a find that stands for many files, how many; `path` is then the pattern their names share.
        public let files: Int?

        // Missing values are written as null, so every item has every key.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(path, forKey: .path)
            try c.encode(rule, forKey: .rule)
            try c.encode(area, forKey: .area)
            try c.encode(title, forKey: .title)
            try c.encode(detail, forKey: .detail)
            try c.encode(bytes, forKey: .bytes)
            try c.encode(safety, forKey: .safety)
            try c.encode(preselected, forKey: .preselected)
            try c.encode(lockedBy, forKey: .lockedBy)
            try c.encode(needsPassword, forKey: .needsPassword)
            try c.encode(lastUsed, forKey: .lastUsed)
            try c.encode(note, forKey: .note)
            try c.encode(files, forKey: .files)
        }
    }

    public let schemaVersion: Int
    public let app: String
    public let version: String
    public let scannedAt: Date
    public let home: String
    public let fullDiskAccess: Bool
    public let areas: [String]
    public let projectRoots: [String]
    /// Paths you hid in the app ("never show") that this scan found. They are left out of `findings`.
    public let hiddenCount: Int
    public let totals: Totals
    /// Largest first.
    public let findings: [Item]

    /// `found` is what the scan returned and still exists; `hidden` holds the ids you hid in the app;
    /// `preselected` holds the ids the app would pick for you.
    public init(found: [Finding], hidden: Set<String>, preselected: Set<String>, lockedBy: (Finding) -> String?,
                needsPassword: (Finding) -> Bool = { _ in false }, areas: [Area], projectRoots: [URL], home: URL, fullDiskAccess: Bool, version: String, scannedAt: Date) {
        let shown = found.filter { !hidden.contains($0.id) }
            .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.url.path < $1.url.path }
        let items = shown.map { f in
            Item(path: f.url.path, rule: f.ruleID, area: f.area.commandLineName, title: f.title, detail: f.detail,
                 bytes: f.bytes, safety: f.safety.commandLineName, preselected: preselected.contains(f.id),
                 lockedBy: lockedBy(f), needsPassword: needsPassword(f), lastUsed: f.lastUsed, note: f.note,
                 files: f.files.isEmpty ? nil : f.files.count)
        }
        schemaVersion = ScanReport.currentSchema
        app = "dustbunny"
        self.version = version
        self.scannedAt = scannedAt
        self.home = home.path
        self.fullDiskAccess = fullDiskAccess
        self.areas = areas.map(\.commandLineName)
        self.projectRoots = projectRoots.map(\.path)
        hiddenCount = Set(found.map(\.id)).intersection(hidden).count
        var seen = Set<String>()
        let once = items.filter { seen.insert($0.path).inserted }
        totals = Totals(count: once.count, bytes: once.reduce(0) { $0 + $1.bytes },
                        preselectedBytes: once.filter(\.preselected).reduce(0) { $0 + $1.bytes })
        findings = items
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public func json() throws -> Data { try ScanReport.encoder().encode(self) }

    /// A short summary for people: totals, each area, then the largest finds.
    public func text(largest limit: Int = 10) -> String {
        let homeURL = URL(fileURLWithPath: home)
        var lines = ["Dustbunny \(version): \(totals.count) items, \(Bytes.format(totals.bytes)) "
                     + "(\(Bytes.format(totals.preselectedBytes)) Safe, picked for you)"]
        if !fullDiskAccess {
            lines.append("No Full Disk Access for this terminal: some folders were skipped.")
        }
        if hiddenCount > 0 { lines.append("\(hiddenCount) hidden in the app, left out.") }
        lines.append("")
        for name in areas {
            let inArea = findings.filter { $0.area == name }
            let title = Area(commandLineName: name)?.title ?? name
            lines.append(Self.pad(title, 20) + Self.pad("\(inArea.count) items", 12)
                         + Bytes.format(inArea.reduce(0) { $0 + $1.bytes }))
        }
        if !findings.isEmpty {
            lines.append("")
            lines.append("Largest:")
            for f in findings.prefix(limit) {
                var line = Self.pad(Bytes.format(f.bytes), 11) + Self.pad(f.safety, 12)
                    + Self.printable(URL(fileURLWithPath: f.path).tildePath(home: homeURL))
                if let app = f.lockedBy { line += " (quit \(Self.printable(app)) first)" }
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Any app can name a folder: control characters (terminal escape codes) are shown as "?".
    private static func printable(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { $0.properties.generalCategory == .control ? "?" : $0 }))
    }

    private static func pad(_ s: String, _ width: Int) -> String {
        s.count >= width ? s + " " : s + String(repeating: " ", count: width - s.count)
    }
}

public extension Area {
    /// The area's name on the command line and in `ScanReport`: "ai-clutter", "large-files".
    var commandLineName: String {
        rawValue.reduce(into: "") { s, c in
            if c.isUppercase { s += "-" + c.lowercased() } else { s.append(c) }
        }
    }

    init?(commandLineName name: String) {
        guard let a = Area.allCases.first(where: { $0.commandLineName == name }) else { return nil }
        self = a
    }
}

public extension Safety {
    var commandLineName: String {
        switch self {
        case .safe: return "safe"
        case .review: return "check-first"
        }
    }
}
