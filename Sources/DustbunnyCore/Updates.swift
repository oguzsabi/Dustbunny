import Foundation

// What the updater decides, kept apart from the code that talks to GitHub (Sources/Dustbunny/Updater.swift,
// the only file with network code or web addresses) so it can be tested without a network.

/// A version such as 2.0.5. Only digits and dots, so text from the internet can't pass for one.
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]

    /// "2.0.5" or "v2.0.5": one to four numbers of up to six digits.
    public init?(_ text: String) {
        var t = Substring(text)
        if t.first == "v" { t = t.dropFirst() }
        let pieces = t.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(pieces.count) else { return nil }
        var parts: [Int] = []
        for p in pieces {
            guard (1...6).contains(p.count), p.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(p) else { return nil }
            parts.append(n)
        }
        self.parts = parts
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0, y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }
}

/// Whether Dustbunny may ask GitHub for new versions on its own. Asked once; until then, and when the person says
/// no, nothing is sent unless they press Check now.
public enum UpdateConsent: String, Sendable {
    case unanswered
    case automatic
    case manual

    public static let key = "updateChecks"
    public static let lastCheckKey = "updateLastCheck"
    public static let interval: TimeInterval = 24 * 60 * 60

    public static func read(_ defaults: UserDefaults = .standard) -> UpdateConsent {
        defaults.string(forKey: key).flatMap(UpdateConsent.init(rawValue:)) ?? .unanswered
    }

    /// An automatic check is due: only with consent, and a day after the last one (or when the clock went back).
    public static func isDue(_ consent: UpdateConsent, lastCheck: Date?, now: Date) -> Bool {
        guard consent == .automatic else { return false }
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval || lastCheck > now
    }
}

/// Why this copy of the app can't replace itself, if it can't.
public enum UpdatePlace: Equatable, Sendable {
    case ok
    /// macOS runs a downloaded app from a hidden read-only copy until it's moved to a folder of its own.
    case translocated
    /// On a disk image or a read-only disk.
    case readOnly
    /// The folder belongs to someone else.
    case notWritable

    public static func check(_ bundle: URL, fileManager: FileManager = .default) -> UpdatePlace {
        let path = bundle.resolvingSymlinksInPath().path
        if path.contains("/AppTranslocation/") { return .translocated }
        let values = try? bundle.deletingLastPathComponent().resourceValues(forKeys: [.volumeIsReadOnlyKey])
        if values?.volumeIsReadOnly == true { return .readOnly }
        let folder = bundle.deletingLastPathComponent().path
        guard fileManager.isWritableFile(atPath: folder), fileManager.isWritableFile(atPath: bundle.path) else {
            return .notWritable
        }
        return .ok
    }

    public var explanation: String? {
        switch self {
        case .ok: return nil
        case .translocated, .readOnly:
            return "Move Dustbunny to your Applications folder first, then open it from there."
        case .notWritable:
            return "Dustbunny can't replace itself in this folder. Download the new version and drag it to Applications."
        }
    }
}
