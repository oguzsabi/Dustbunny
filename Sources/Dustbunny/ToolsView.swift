import SwiftUI
import DustbunnyCore

/// Every tool, in groups of cards, each with a line on what it does. A card opens its tool with a way back here.
struct ToolsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ScreenHeader(screen: .tools, subtitle: "Everything I can help with, in one place. Pick one to open it.") { EmptyView() }
                ForEach(ToolGroup.all) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(group.title).font(.rounded(15, .bold)).foregroundStyle(Theme.muted)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 3),
                                  spacing: 14) {
                            ForEach(group.screens, id: \.self) { ToolCard(screen: $0) }
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
    }
}

struct ToolCard: View {
    @Environment(AppModel.self) private var model
    let screen: Screen

    var body: some View {
        Button { model.go(screen) } label: {
            Card(padding: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center) {
                        IconBlob(symbol: screen.symbol, color: screen.color, size: 38)
                        Spacer(minLength: 4)
                        if let found { Pill(text: found, color: screen.color) }
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.muted.opacity(0.5))
                    }
                    Text(screen.title).font(.rounded(15, .bold)).foregroundStyle(Theme.ink)
                    Text(screen.explanation).font(.rounded(12.5)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(3, reservesSpace: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint(screen.explanation)
    }

    /// What a scan found here, as the sidebar rows showed it.
    private var found: String? {
        guard case .area(let a) = screen else { return nil }
        let bytes = model.foundBytes(in: a)
        return bytes > 0 ? Bytes.format(bytes) : nil
    }
}
