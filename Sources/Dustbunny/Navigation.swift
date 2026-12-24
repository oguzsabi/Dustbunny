import SwiftUI
import DustbunnyCore

enum Screen: Hashable {
    case home
    case tools
    case area(Area)
    case trash
    case uninstaller
    case loginItems
    case duplicates
    case similarImages
    case spaceMap
    case maintenance
    case privacy
    case permissions
    case screenClean
    case tips
    case history

    /// Every screen the main window can show.
    static let all: [Screen] = [.home, .tools, .history]
        + ToolGroup.all.flatMap(\.screens)

    /// Screens that show one Area's findings take its title, symbol and colour.
    private var area: Area? {
        switch self {
        case .area(let a): return a
        case .uninstaller: return .uninstall
        case .loginItems: return .loginItems
        case .duplicates: return .duplicates
        case .similarImages: return .similarImages
        case .spaceMap: return .spaceMap
        case .privacy: return .privacy
        default: return nil
        }
    }

    /// A name that stays the same between versions, for the recently used list in the settings.
    var id: String {
        switch self {
        case .area(let a): return "area." + a.rawValue
        case .home: return "home"
        case .tools: return "tools"
        case .trash: return "trash"
        case .uninstaller: return "uninstaller"
        case .loginItems: return "loginItems"
        case .duplicates: return "duplicates"
        case .similarImages: return "similarImages"
        case .spaceMap: return "spaceMap"
        case .maintenance: return "maintenance"
        case .privacy: return "privacy"
        case .permissions: return "permissions"
        case .screenClean: return "screenClean"
        case .tips: return "tips"
        case .history: return "history"
        }
    }

    init?(id: String) {
        guard let screen = Screen.all.first(where: { $0.id == id }) else { return nil }
        self = screen
    }

    var title: String {
        if let area { return area.title }
        switch self {
        case .home: return "Smart Scan"
        case .tools: return "Tools"
        case .trash: return "Trash"
        case .maintenance: return "Maintenance"
        case .permissions: return "Permissions"
        case .screenClean: return "Screen Cleaning"
        case .tips: return "Tips"
        default: return "History"
        }
    }

    var symbol: String {
        if let area { return Theme.symbol(area) }
        switch self {
        case .home: return "sparkle.magnifyingglass"
        case .tools: return "circle.grid.2x2.fill"
        case .trash: return "trash.fill"
        case .maintenance: return "wrench.and.screwdriver.fill"
        case .permissions: return "checkmark.shield.fill"
        case .screenClean: return "display"
        case .tips: return "lightbulb.fill"
        default: return "clock.arrow.circlepath"
        }
    }

    var color: Color {
        if let area { return Theme.color(area) }
        switch self {
        case .home, .trash: return Theme.pink
        case .tools: return Theme.lavender
        case .maintenance, .permissions, .history: return Theme.mint
        default: return Theme.butter
        }
    }

    /// What a tool does, in a few plain words, for its card on the Tools screen.
    var explanation: String {
        switch self {
        case .area(.junk): return "Caches and logs apps make again on their own. Safe to clear."
        case .area(.developer): return "Leftovers from Xcode, simulators, npm, Gradle and other dev tools."
        case .area(.aiClutter): return "Downloaded AI models, caches and logs from AI apps and tools."
        case .area(.projects): return "node_modules and build folders in projects you haven't opened for a while."
        case .area(.mail): return "Files Mail saved from your emails, which it can usually download again."
        case .trash: return "See what's in the Trash and empty it to get the space back."
        case .uninstaller: return "Remove an app along with the settings and files it leaves around."
        case .area(.apps): return "Apps you haven't opened in months."
        case .area(.leftovers): return "Files left behind by apps that are no longer on your Mac."
        case .loginItems: return "Apps and helpers that start on their own when you log in."
        case .area(.largeFiles): return "The biggest files in your folders, so you can decide what to keep."
        case .area(.downloads): return "Old things in Downloads you haven't opened since."
        case .duplicates: return "Exact copies of the same file. One copy always stays."
        case .similarImages: return "Photos that look nearly the same, like bursts and retakes."
        case .spaceMap: return "See what's taking up space, folder by folder."
        case .maintenance: return "Small fixes like flushing DNS or rebuilding Spotlight, run when you press them."
        case .privacy: return "Browser history, cookies and form data. Never passwords or bookmarks."
        case .permissions: return "Which apps may use your camera, microphone, screen and files."
        case .screenClean: return "Turns the screen dark and ignores the keyboard while you wipe it."
        case .tips: return "Space best cleared from the app that owns it, and where to find it."
        default: return ""
        }
    }

    /// Screens that show the shared "Clean up" bar at the bottom.
    var showsCleanBar: Bool {
        switch self {
        case .area, .duplicates, .similarImages, .spaceMap, .uninstaller, .loginItems, .privacy: return true
        default: return false
        }
    }

    /// Screens that can see more with Full Disk Access, so they show the banner.
    var benefitsFromFullDiskAccess: Bool {
        switch self {
        case .home, .spaceMap, .privacy, .permissions: return true
        case .area(let a): return a == .mail || a == .junk || a == .leftovers
        default: return false
        }
    }
}

/// The tools on the Tools screen, in groups.
struct ToolGroup: Identifiable {
    let title: String
    let screens: [Screen]
    var id: String { title }

    static let all: [ToolGroup] = [
        ToolGroup(title: "Clean up", screens: [.area(.junk), .area(.developer), .area(.aiClutter), .area(.projects), .area(.mail), .trash]),
        ToolGroup(title: "Applications", screens: [.uninstaller, .area(.apps), .area(.leftovers), .loginItems]),
        ToolGroup(title: "Clutter", screens: [.area(.largeFiles), .area(.downloads), .duplicates, .similarImages, .spaceMap]),
        ToolGroup(title: "Care", screens: [.maintenance, .privacy, .permissions, .screenClean, .tips]),
    ]
}

/// Where the main window is: the screen opened from the sidebar, then each screen reached from it. A back
/// button and, past two steps, a breadcrumb lead back.
struct NavTrail: Equatable {
    private(set) var screens: [Screen] = [.home]

    var current: Screen { screens.last ?? .home }
    var root: Screen { screens.first ?? .home }
    /// The screen Back leads to: nil on the first one.
    var previous: Screen? { screens.dropLast().last }

    /// From the sidebar: starts a new trail.
    mutating func open(_ screen: Screen) { screens = [screen] }

    /// From inside a screen. Going to a screen already on the trail goes back to it, so the trail never loops.
    mutating func go(_ screen: Screen) {
        if let i = screens.firstIndex(of: screen) { screens.removeSubrange((i + 1)...) } else { screens.append(screen) }
    }

    /// One step back, or back to the screen at `index`.
    mutating func back(to index: Int? = nil) {
        let keep = index.map { $0 + 1 } ?? screens.count - 1
        guard keep >= 1, keep < screens.count else { return }
        screens.removeSubrange(keep...)
    }
}

/// The sidebar: the screens always there, then the last three tools used that aren't, then Tools for the rest.
enum SidebarLayout {
    static let pinned: [Screen] = [.home, .spaceMap, .uninstaller, .history]
    static let recentCount = 3
    static let recentsKey = "recentScreens"

    /// Whether a screen can be listed under Recently used: one that isn't always in the sidebar.
    static func canBeRecent(_ screen: Screen) -> Bool { !pinned.contains(screen) && screen != .tools }

    /// The row to highlight: where the trail started, never the screen on show. A list reports no click on the
    /// row already picked, so highlighting the screen on show would make its row dead while a trail leads back.
    static func highlighted(_ trail: NavTrail, recents: [Screen]) -> Screen? {
        (pinned + [.tools] + recents).contains(trail.root) ? trail.root : nil
    }

    static func loadRecents(_ defaults: UserDefaults = .standard) -> [Screen] {
        let ids = defaults.stringArray(forKey: recentsKey) ?? []
        return ids.compactMap(Screen.init(id:)).reduce(into: []) { list, s in
            if canBeRecent(s), !list.contains(s), list.count < recentCount { list.append(s) }
        }
    }

    static func save(_ recents: [Screen], _ defaults: UserDefaults = .standard) {
        defaults.set(recents.map(\.id), forKey: recentsKey)
    }
}

/// The sidebar's recently used tools. A row stays where it is while the app runs, so clicking one never moves
/// it, or the others, under the pointer. A tool not listed yet goes on top, in place of the one used longest
/// ago (not the bottom row, which may be the one used most). The order of use is what's saved, so the rows are
/// newest first again at the next launch.
struct RecentTools: Equatable {
    /// In the sidebar's order.
    private(set) var shown: [Screen]
    /// The same screens, newest use first.
    private(set) var used: [Screen]

    init(used: [Screen]) {
        self.used = used
        shown = used
    }

    mutating func note(_ screen: Screen) {
        guard SidebarLayout.canBeRecent(screen) else { return }
        used = [screen] + used.filter { $0 != screen }
        guard !shown.contains(screen) else { return }
        if used.count > SidebarLayout.recentCount {
            let oldest = used.removeLast()
            shown.removeAll { $0 == oldest }
        }
        shown.insert(screen, at: 0)
    }
}

/// The icon, title and subtitle at the top of a screen, with room for buttons or totals on the right.
struct ScreenHeader<Trailing: View>: View {
    let screen: Screen
    let subtitle: String
    /// Shown for now in the subtitle's place, which stays at least as tall as the subtitle, so a shorter line moves nothing.
    var instead: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            IconBlob(symbol: screen.symbol, color: screen.color, size: 54)
            VStack(alignment: .leading, spacing: 4) {
                Text(screen.title).font(.rounded(26, .bold)).foregroundStyle(Theme.ink)
                ZStack(alignment: .topLeading) {
                    Text(subtitle).opacity(instead == nil ? 1 : 0).accessibilityHidden(instead != nil)
                    if let instead { Text(instead) }
                }
                .font(.rounded(14)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            trailing
        }
    }
}
