import SwiftUI
import DustbunnyCore

enum Screen: Hashable {
    case home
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

    var title: String {
        if let area { return area.title }
        switch self {
        case .home: return "Smart Scan"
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
        case .maintenance, .permissions, .history: return Theme.mint
        default: return Theme.butter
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

struct SidebarSection: Identifiable {
    let title: String
    let screens: [Screen]
    var id: String { title }

    static let all: [SidebarSection] = [
        SidebarSection(title: "Clean up", screens: [.area(.junk), .area(.developer), .area(.aiClutter), .area(.projects), .area(.mail), .trash]),
        SidebarSection(title: "Applications", screens: [.uninstaller, .area(.apps), .area(.leftovers), .loginItems]),
        SidebarSection(title: "Clutter", screens: [.area(.largeFiles), .area(.downloads), .duplicates, .similarImages, .spaceMap]),
        SidebarSection(title: "Care", screens: [.maintenance, .privacy, .permissions, .screenClean, .tips]),
        SidebarSection(title: "More", screens: [.history]),
    ]
}

/// The icon, title and subtitle at the top of a screen, with room for buttons or totals on the right.
struct ScreenHeader<Trailing: View>: View {
    let screen: Screen
    let subtitle: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            IconBlob(symbol: screen.symbol, color: screen.color, size: 54)
            VStack(alignment: .leading, spacing: 4) {
                Text(screen.title).font(.rounded(26, .bold)).foregroundStyle(Theme.ink)
                Text(subtitle).font(.rounded(14)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            trailing
        }
    }
}
