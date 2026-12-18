import SwiftUI
import AppKit
import DustbunnyHelperKit

/// Settings card for the root helper (phase 35): "Without a password".
struct HelperSettingsCard: View {
    private let helper = HelperModel.shared

    var body: some View {
        SettingsCard(symbol: "lock.open.fill", color: Theme.mint, title: "Without a password",
                     note: "After an administrator allows it once in System Settings, a small helper moves apps and files macOS protects to your Trash, puts them back from History, and runs Maintenance's tasks, without asking for your password each time. It runs as macOS's system account, does only those things, checks every request itself, and never deletes anything. Only administrators of this Mac can use it. Turn it off here or in System Settings → General → Login Items; with it off, Dustbunny asks for your password as before.") {
            Toggle("Remove protected items without a password", isOn: Binding(
                get: { HelperSettingsCard.looksOn(helper.state) },
                set: { on in Task { if on { await helper.turnOn() } else { await helper.turnOff() } } }))
                .disabled(helper.busy || HelperSettingsCard.isUnavailable(helper.state) || helper.state == .stoppedByMacOS)
            status
            if let problem = helper.problem { Text(problem).font(.rounded(12.5)).foregroundStyle(Theme.muted) }
        }
        .task { await helper.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await helper.refresh() }
        }
    }

    /// The switch is on only while macOS has the helper allowed and nothing says it's stopped: waiting for approval
    /// (or turned off in Login Items) shows off, with the way to allow it below.
    static func looksOn(_ state: HelperModel.State) -> Bool {
        switch state {
        case .checking, .on, .refusing, .otherVersion: return true
        case .unavailable, .off, .waitingForApproval, .stoppedByMacOS: return false
        }
    }

    static func isUnavailable(_ state: HelperModel.State) -> Bool {
        if case .unavailable = state { return true }
        return false
    }

    /// After macOS stopped a changed helper, until it answers again: allowing alone doesn't bring it back (Q10).
    private var reinstallAdvice: some View {
        Text("If you haven't already: move Dustbunny to the Trash, wait a few seconds, then install a fresh copy from its GitHub page or Homebrew, and allow it. A copy put over the old one isn't enough: macOS keeps refusing its helper.")
            .font(.rounded(12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var status: some View {
        switch helper.state {
        case .unavailable(let why):
            Text(why).font(.rounded(12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        case .off:
            if helper.reinstallAdvised { reinstallAdvice }
        case .waitingForApproval:
            SettingsRow("Not allowed in Login Items.", muted: true) {
                Button("Open Login Items") { helper.openLoginItems() }.buttonStyle(SoftButtonStyle(tint: Theme.mint))
            }
            if helper.reinstallAdvised { reinstallAdvice }
        case .checking:
            SettingsRow("Checking…", muted: true) { ProgressView().controlSize(.small) }
        case .on:
            SettingsRow("On. An administrator allowed it.", muted: true) { EmptyView() }
        case .stoppedByMacOS:
            VStack(alignment: .leading, spacing: 8) {
                Text("macOS turned Dustbunny's helper off, most likely because its program was changed after it was allowed. That can mean something tampered with Dustbunny. Until it's set up again, Dustbunny asks for your password as before.")
                    .font(.rounded(12.5)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                Text("To set it up again: turn the helper off, move Dustbunny to the Trash, wait a few seconds, install a fresh copy from its GitHub page or Homebrew, then turn this on and allow it.")
                    .font(.rounded(12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Turn the helper off") { Task { await helper.turnOffChangedHelper() } }
                        .buttonStyle(SoftButtonStyle(tint: Theme.pink))
                    Button("Check again") { Task { await helper.refresh() } }.buttonStyle(SoftButtonStyle(tint: Theme.mint))
                }
            }
        case .refusing(let refusal):
            Text(refusal.explanation).font(.rounded(12.5)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        case .otherVersion:
            Text("The helper is from another version of Dustbunny. Turn this off and on again.")
                .font(.rounded(12.5)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
    }
}
