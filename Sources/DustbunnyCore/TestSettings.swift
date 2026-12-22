import Foundation

/// The settings files test runs leave in `Library/Preferences` (phase 15): a test that makes its settings under a new
/// random name each time leaves a file on every run.
public enum TestSettings {
    static let folder = "Library/Preferences"
    /// So many files with one name, or it isn't a pattern.
    static let fewest = 3
    /// A file changed since then may belong to a test that's running now.
    static let quietFor: TimeInterval = 24 * 3600

    /// "MeasureTests-1B4E28BA-2FA1-41D2-883F-0016D3CCA427.plist" is ("MeasureTests", "-"). Nil for any other name.
    /// The only names `PathGuard` lets go from `Library/Preferences`, so it's strict: a whole random ID (UUID version
    /// 4) right before ".plist", and before it a name with no dot. Apps name their settings after their bundle ID, and
    /// a bundle ID has dots ("com.example.app.<ID>.plist" stays); a Mac's own hardware ID isn't version 4.
    public static func parse(_ fileName: String) -> (name: String, separator: String)? {
        let end = ".plist"
        guard fileName.utf8.count > 36 + end.utf8.count, fileName.lowercased().hasSuffix(end) else { return nil }
        let rest = fileName.dropLast(end.count)
        let id = String(rest.suffix(36)), before = rest.dropLast(36)
        guard id.utf8.count == 36, UUID(uuidString: id) != nil else { return nil }
        let digits = Array(id.lowercased().utf8)
        guard digits[14] == UInt8(ascii: "4"), "89ab".utf8.contains(digits[19]) else { return nil }
        let separator = before.last.flatMap { "-._".contains($0) ? String($0) : nil } ?? ""
        let name = before.dropLast(separator.count)
        guard name.contains(where: { $0.isLetter }), !name.contains("."), !name.contains("/") else { return nil }
        return (String(name), separator)
    }

    struct Group {
        let name: String
        /// "MeasureTests-*.plist"
        let pattern: String
        var files: [FoundFile]
    }

    /// Every name with files enough, without those an installed app is called and without files changed lately.
    /// Reads names, sizes and dates; opens nothing.
    static func groups(home: URL, installed: [InstalledApp], now: Date) -> [Group] {
        let dir = home.appendingPathComponent(folder)
        var st = stat()
        guard lstat(dir.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var apps = Set<String>()
        for app in installed {
            for n in [app.name, app.bundleID, app.bundleID.split(separator: ".").last.map(String.init) ?? ""] { apps.insert(plain(n)) }
        }
        var found: [String: Group] = [:]
        for file in names {
            guard let (name, separator) = parse(file), !apps.contains(plain(name)) else { continue }
            let path = dir.path + "/" + file
            guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
                  now.timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec) > quietFor else { continue }
            let pattern = "\(name)\(separator)*.plist"
            found[pattern, default: Group(name: name, pattern: pattern, files: [])].files
                .append(FoundFile(path: path, bytes: Int64(st.st_blocks) * 512))
        }
        return found.values.filter { $0.files.count >= fewest }.map { g in
            var g = g
            g.files.sort { $0.path < $1.path }
            return g
        }
    }

    /// "Paint Studio" and "paint-studio" are one name.
    private static func plain(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
}
