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

    var title: String {
        switch self {
        case .home: return "Smart Scan"
        case .area(let a): return a.title
        case .trash: return "Trash"
        case .uninstaller: return "Uninstaller"
        case .loginItems: return "Login & Background"
        case .duplicates: return "Duplicates"
        case .similarImages: return "Similar Images"
        case .spaceMap: return "Space Map"
        case .maintenance: return "Maintenance"
        case .privacy: return "Privacy"
        case .permissions: return "Permissions"
        case .screenClean: return "Screen Cleaning"
        case .tips: return "Tips"
        case .history: return "History"
        }
    }

    var symbol: String {
        switch self {
        case .home: return "sparkle.magnifyingglass"
        case .area(let a): return Theme.symbol(a)
        case .trash: return "trash.fill"
        case .uninstaller: return "xmark.app.fill"
        case .loginItems: return "power"
        case .duplicates: return "square.on.square.fill"
        case .similarImages: return "photo.stack.fill"
        case .spaceMap: return "chart.pie.fill"
        case .maintenance: return "wrench.and.screwdriver.fill"
        case .privacy: return "eye.slash.fill"
        case .permissions: return "checkmark.shield.fill"
        case .screenClean: return "display"
        case .tips: return "lightbulb.fill"
        case .history: return "clock.arrow.circlepath"
        }
    }

    var color: Color {
        switch self {
        case .home: return Theme.pink
        case .area(let a): return Theme.color(a)
        case .trash: return Theme.pink
        case .uninstaller: return Theme.sky
        case .loginItems: return Theme.peach
        case .duplicates: return Theme.lavender
        case .similarImages: return Theme.pink
        case .spaceMap: return Theme.lavender
        case .maintenance: return Theme.mint
        case .privacy: return Theme.sky
        case .permissions: return Theme.mint
        case .screenClean: return Theme.butter
        case .tips: return Theme.butter
        case .history: return Theme.mint
        }
    }

    var isArea: Bool { if case .area = self { return true }; return false }

    /// Screens that show the shared "Clean up" bar at the bottom.
    var showsCleanBar: Bool {
        switch self {
        case .area, .duplicates, .similarImages, .spaceMap, .uninstaller: return true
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

/// Header used at the top of every tool screen.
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

struct ComingSoonView: View {
    let screen: Screen
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ScreenHeader(screen: screen, subtitle: "Dusty is still building this one.") { EmptyView() }
            EmptyState(mood: .sleepy, title: "Coming soon", text: "This tool isn't ready yet.") { EmptyView() }
        }
        .padding(28)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
