import Foundation

/// Something launchd starts at login or boot.
public struct LaunchItem: Identifiable, Hashable, Sendable {
    public enum Scope: String, Sendable { case user = "Just you", allUsers = "All users", system = "System helper" }
    public let plist: URL
    public let label: String
    public let program: String?
    public let scope: Scope
    public let runsAtLoad: Bool
    public let keepsAlive: Bool
    public let disabled: Bool
    public var id: String { plist.path }
    /// The program it starts no longer exists. A bare name ("python3") is looked up on PATH by launchd, so it isn't judged.
    public var isBroken: Bool { program.map { $0.hasPrefix("/") && !FileManager.default.fileExists(atPath: $0) } ?? false }
    /// Only your own agents can be moved; the others belong to the system or an installer.
    public var removable: Bool { scope == .user }
}

/// Reads launch agents and daemons. Read-only.
public enum LaunchItems {
    public static func folders(home: URL) -> [(URL, LaunchItem.Scope)] {
        [(home.appendingPathComponent("Library/LaunchAgents"), .user),
         (URL(fileURLWithPath: "/Library/LaunchAgents"), .allUsers),
         (URL(fileURLWithPath: "/Library/LaunchDaemons"), .system)]
    }

    public static func list(home: URL) -> [LaunchItem] {
        folders(home: home).flatMap { dir, scope in
            ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "plist" }
                .compactMap { read($0, scope: scope) }
        }
        .sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    static func read(_ url: URL, scope: LaunchItem.Scope) -> LaunchItem? {
        guard let data = try? Data(contentsOf: url),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        let label = dict["Label"] as? String ?? url.deletingPathExtension().lastPathComponent
        let program = dict["Program"] as? String ?? (dict["ProgramArguments"] as? [String])?.first
        let keepAlive: Bool = (dict["KeepAlive"] as? Bool) ?? (dict["KeepAlive"] is [String: Any])
        return LaunchItem(plist: url, label: label, program: program, scope: scope,
                          runsAtLoad: dict["RunAtLoad"] as? Bool ?? false, keepsAlive: keepAlive,
                          disabled: dict["Disabled"] as? Bool ?? false)
    }

    /// The name of the app bundle its program is in, if it's in one.
    static func appName(_ item: LaunchItem) -> String? {
        guard let p = item.program, let r = p.range(of: ".app/") else { return nil }
        return URL(fileURLWithPath: String(p[..<r.lowerBound])).lastPathComponent
    }

    /// A friendlier name: the app bundle it lives in, else the last part of the label.
    public static func displayName(_ item: LaunchItem) -> String {
        if let name = appName(item) { return name }
        let parts = item.label.split(separator: ".")
        return parts.count >= 3 ? parts.dropFirst(2).joined(separator: ".") : item.label
    }
}
