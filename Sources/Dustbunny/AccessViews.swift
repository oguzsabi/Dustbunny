import SwiftUI
import AppKit
import DustbunnyCore

/// Thin banner at the top of screens that see more with Full Disk Access.
struct FullDiskAccessBanner: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.open.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Theme.peach, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text("Let Dustbunny see everything").font(.rounded(13, .bold)).foregroundStyle(Theme.ink)
                Text("Some folders (Mail, Messages, browser data, other apps' containers) are hidden until you give Full Disk Access.")
                    .font(.rounded(12)).foregroundStyle(Theme.muted).lineLimit(2)
            }
            Spacer()
            Button("Show me how") { model.showFullDiskAccessHelp = true }
                .buttonStyle(SoftButtonStyle(tint: Theme.peach))
            Button { withAnimation { model.fdaBannerDismissed = true } } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Hide for now")
                .accessibilityLabel("Hide for now")
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(Theme.peach.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct FullDiskAccessSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            DustBunny(mood: model.hasFullDiskAccess ? .happy : .calm, size: 90)
            Text(model.hasFullDiskAccess ? "Full Disk Access is on" : "Give Dustbunny Full Disk Access")
                .font(.rounded(22, .bold)).foregroundStyle(Theme.ink)
            Text("Dustbunny works without it. With it, it can also measure and clean protected places: Mail attachments, browser data, Messages, and other apps' containers. Other Mac cleaners ask for it too.")
                .font(.rounded(13)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            if !model.hasFullDiskAccess {
                VStack(alignment: .leading, spacing: 12) {
                    step(1, "Open System Settings. A small guide with Dustbunny's icon comes with it.") {
                        Button("Open and guide me") { Task { await SystemAccess.shared.press(.fullDiskAccess, on: true) } }
                            .buttonStyle(SoftButtonStyle(tint: Theme.lavender))
                    }
                    step(2, "Drag the icon into the list, or turn Dustbunny on if it's already there.") { EmptyView() }
                    step(3, "If macOS asks to quit and reopen Dustbunny, say yes.") { EmptyView() }
                    ReopenRow()
                }
                .padding(16)
                .background(Theme.wash.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
            }

            Callout(symbol: "hand.raised.fill", color: Theme.mint,
                    text: "Full Disk Access lets Dustbunny read file names and sizes in those places. It still only moves what you pick, and nothing ever leaves your Mac.")

            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(BubbleButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(26)
        .frame(width: 520)
        .background(Theme.card)
    }

    private func step<A: View>(_ n: Int, _ text: String, @ViewBuilder action: () -> A) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text("\(n)").font(.rounded(13, .heavy)).foregroundStyle(.white)
                .frame(width: 24, height: 24).background(Theme.brand, in: Circle())
            Text(text).font(.rounded(13)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            action()
        }
    }
}

/// Under the Full Disk Access switch: what to do while the guide is open, then, only if it was changed and this running
/// copy can't see it, a button to reopen.
struct ReopenRow: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if SystemAccess.shared.fullDiskAccessPending {
            SettingsRow("Changed in System Settings. Reopen Dustbunny to finish.", muted: true) {
                Button("Quit and reopen") { UpdateInstaller.relaunch() }
                    .buttonStyle(SoftButtonStyle(tint: Theme.peach)).disabled(model.cleaning)
            }
        } else if case .fullDiskAccess(let on) = SettingsGuidePanel.shown {
            Text("Opening System Settings, which can take a moment. Turn Dustbunny \(on ? "on" : "off") in its list there.")
                .font(.rounded(12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What Dustbunny does and doesn't do with your data.
struct PrivacyPromise: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            promise("wifi.slash", "Nothing about you leaves your Mac", "No analytics, no accounts. The only thing that goes online is the update check, if you allow it: it asks GitHub for the latest version and nothing else.")
            promise("eye.slash", "It doesn't read your stuff", "It looks at file names, sizes and dates to find clutter. It reads file contents only to compare duplicates and similar photos, on your Mac.")
            promise("externaldrive.badge.checkmark", "It keeps almost nothing", "Only your settings and the list of past cleanups (so you can put things back). Both stay on this Mac.")
            promise("chevron.left.forwardslash.chevron.right", "Open source", "Every line is public, so anyone can check these promises.")
        }
    }

    private func promise(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.mint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.rounded(14, .bold)).foregroundStyle(Theme.ink)
                Text(text).font(.rounded(12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct PrivacySheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 18) {
            DustBunny(mood: .happy, size: 80)
            Text("Private by design").font(.rounded(22, .bold)).foregroundStyle(Theme.ink)
            PrivacyPromise()
            HStack {
                Spacer()
                Button("Got it") { dismiss() }.buttonStyle(BubbleButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(26)
        .frame(width: 480)
        .background(Theme.card)
    }
}

/// Shown once, on first launch.
struct WelcomeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 18) {
            DustBunny(mood: .happy, size: 110)
            Text("Hi, I'm Dusty!").font(.rounded(26, .bold)).foregroundStyle(Theme.ink)
            Text("I help you find what's filling up your Mac, and I only move what you pick. Everything goes to the Trash first, so you can always change your mind.")
                .font(.rounded(14)).foregroundStyle(Theme.muted).multilineTextAlignment(.center).frame(maxWidth: 420)
            PrivacyPromise()
                .padding(16)
                .background(Theme.wash.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
            HStack {
                if !model.hasFullDiskAccess {
                    Button("Set up Full Disk Access") {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { model.showFullDiskAccessHelp = true }
                    }
                    .buttonStyle(SoftButtonStyle(tint: Theme.peach))
                }
                Spacer()
                Button("Let's go") { dismiss() }.buttonStyle(BubbleButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 520)
        .background(Theme.card)
        .onDisappear { UserDefaults.standard.set(true, forKey: "welcomed") }
    }
}
