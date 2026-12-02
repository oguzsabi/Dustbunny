import SwiftUI
import AppKit

/// The round pick mark in every list. With `locked`, it shows a lock and says why.
struct PickButton: View {
    let picked: Bool
    /// What it picks, for VoiceOver.
    let name: String
    let tint: Color
    var size: CGFloat = 18
    var locked: String? = nil
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: locked != nil ? "lock.circle" : picked ? "checkmark.circle.fill" : "circle")
                .font(.system(size: size))
                .foregroundStyle(locked != nil ? Theme.muted.opacity(0.4) : picked ? tint : Theme.muted.opacity(0.5))
        }
        .buttonStyle(.plain)
        .disabled(locked != nil || disabled)
        .help(locked ?? "Pick to move to the Trash")
        .accessibilityLabel("\(picked ? "Picked" : "Not picked"): \(name)")
    }
}

/// The magnifier that shows an item in Finder.
struct RevealButton: View {
    @Environment(AppModel.self) private var model
    let url: URL
    var body: some View {
        Button { model.reveal(url) } label: { Image(systemName: "magnifyingglass") }
            .buttonStyle(.borderless).help("Show in Finder").accessibilityLabel("Show in Finder")
    }
}

/// Asks for folders with the standard Open panel. Empty if cancelled.
@MainActor
func chooseFolders(multiple: Bool = true) -> [URL] {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = multiple
    return panel.runModal() == .OK ? panel.urls : []
}
