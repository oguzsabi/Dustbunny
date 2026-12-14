import SwiftUI
import DustbunnyCore

/// What's waiting in the Trash, and a careful way to empty it.
struct TrashView: View {
    @Environment(AppModel.self) private var model
    @State private var info: (bytes: Int64, count: Int)?
    @State private var measuring = false
    @State private var confirmEmpty = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ScreenHeader(screen: .trash, subtitle: "Things in the Trash still take up space until you empty it.") { EmptyView() }
            Card {
                HStack(spacing: 22) {
                    DustBunny(mood: info?.count == 0 ? .happy : .calm, size: 96)
                    VStack(alignment: .leading, spacing: 8) {
                        if !model.hasFullDiskAccess {
                            Text("Dustbunny can't look inside").font(.rounded(20, .bold)).foregroundStyle(Theme.ink)
                            Text("macOS keeps the Trash private unless Full Disk Access is on. Dustbunny can still empty it for you.")
                                .font(.rounded(14)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        } else if measuring {
                            Text("Measuring…").font(.rounded(20, .bold)).foregroundStyle(Theme.ink)
                        } else if let info {
                            Text(info.count == 0 ? "The Trash is empty" : Bytes.format(info.bytes))
                                .font(.rounded(26, .heavy)).foregroundStyle(Theme.ink)
                            if info.count > 0 {
                                Text("in \(info.count.formatted()) \(info.count == 1 ? "item" : "items")")
                                    .font(.rounded(14)).foregroundStyle(Theme.muted)
                            } else if model.trash == .hasItems {
                                Text("iCloud Drive or another drive still has things in its Trash.")
                                    .font(.rounded(14)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        HStack {
                            Button("Open Trash") { model.openTrash() }.buttonStyle(SoftButtonStyle())
                            Button {
                                confirmEmpty = true
                            } label: { Label("Empty Trash", systemImage: "trash") }
                                .buttonStyle(BubbleButtonStyle())
                                .offWhenTrashIsEmpty(model.trash)
                        }
                        .padding(.top, 4)
                    }
                    Spacer()
                }
            }
            Callout(symbol: "arrow.uturn.backward", color: Theme.mint,
                    text: "Until you empty it, you can put anything back from the Trash, or from History for things Dustbunny moved.")
        }
        .padding(28)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: model.hasFullDiskAccess) { await measure() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await measure() }
        }
        .emptyTrashAlert(isPresented: $confirmEmpty) {
            Task {
                await model.emptyTrash()
                await measure()
            }
        }
    }

    private func measure() async {
        model.refreshTrash()
        guard model.hasFullDiskAccess else { info = nil; return }
        // Coming back to the app measures again; the last figure stays until then.
        measuring = info == nil
        let trash = model.home.appendingPathComponent(".Trash")
        info = await Task.detached(priority: .userInitiated) {
            let items = (try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil))?
                .filter { !TrashContents.finderFiles.contains($0.lastPathComponent) } ?? []
            return (items.reduce(0) { $0 + DiskSize.allocated($1) }, items.count)
        }.value
        measuring = false
    }
}
