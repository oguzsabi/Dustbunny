import Foundation

/// Everything one removed app left behind (phase 15).
public struct LeftoverGroup: Identifiable, Sendable, Equatable {
    /// The app's bundle ID, or the shortest one its files are named after.
    public let id: String
    /// The app's name, when Dustbunny or macOS knows it.
    public let name: String?
    /// In the order of `LeftoverKind`, then by size.
    public let items: [Finding]
    public var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    /// One group per app, the biggest first. Files named after a part of an app ("com.app.id.helper") join the app's.
    public static func groups(_ items: [Finding]) -> [LeftoverGroup] {
        let named = items.map { (id: LeftoverKind.bundleID(of: $0.url), item: $0) }
        // The shortest first, so a helper's helper finds the app too.
        let bases = Set(named.map { $0.id.lowercased() }).sorted { ($0.count, $0) < ($1.count, $1) }
        let byBase = Dictionary(grouping: named) { n in
            let id = n.id.lowercased()
            return bases.first { id == $0 || id.hasPrefix($0 + ".") } ?? id
        }
        return byBase.values.map { group in
            let first = group.min { ($0.id.count, $0.id) < ($1.id.count, $1.id) }!
            let sorted = group.map(\.item).sorted {
                let (a, b) = (LeftoverKind(of: $0.url).rawValue, LeftoverKind(of: $1.url).rawValue)
                return a != b ? a < b : $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.id < $1.id
            }
            // The app's own name counts before a helper's.
            let name = group.sorted { ($0.id.count, $0.item.id) < ($1.id.count, $1.item.id) }.lazy.compactMap(\.item.appName).first
            return LeftoverGroup(id: first.id, name: name, items: sorted)
        }
        .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.id < $1.id }
    }
}

/// What a leftover is, told by the Library folder it's in.
public enum LeftoverKind: Int, CaseIterable, Sendable {
    case loginItem, appData, container, sharedContainer, scripts, webData, webStorage, cookies, savedWindows, other

    public init(of url: URL) {
        switch url.deletingLastPathComponent().lastPathComponent {
        case "LaunchAgents": self = .loginItem
        case "Application Support": self = .appData
        case "Containers": self = .container
        case "Group Containers": self = .sharedContainer
        case "Application Scripts": self = .scripts
        case "WebKit": self = .webData
        case "HTTPStorages": self = .webStorage
        case "Cookies": self = .cookies
        case "Saved Application State": self = .savedWindows
        default: self = .other
        }
    }

    public var title: String {
        switch self {
        case .loginItem: return "Login item"
        case .appData: return "App data"
        case .container: return "Container"
        case .sharedContainer: return "Shared container"
        case .scripts: return "Scripts"
        case .webData: return "Web data"
        case .webStorage: return "Web storage"
        case .cookies: return "Cookies"
        case .savedWindows: return "Saved windows"
        case .other: return "Other files"
        }
    }

    /// The bundle ID a leftover is named after, else its name.
    static func bundleID(of url: URL) -> String {
        let name = url.lastPathComponent
        let folder = "Library/" + url.deletingLastPathComponent().lastPathComponent
        return AppTraces.bundleID(fromEntry: name, folder: folder) ?? name
    }
}
