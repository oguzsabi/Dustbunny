import SwiftUI
import AppKit
import DustbunnyCore

/// Asked once, on the home screen: may Dustbunny check for new versions on its own?
struct UpdateConsentCard: View {
    private let updates = UpdateModel.shared

    var body: some View {
        if updates.consent == .unanswered {
            Card(padding: 16) {
                HStack(alignment: .top, spacing: 14) {
                    IconBlob(symbol: "arrow.down.circle.fill", color: Theme.sky, size: 38)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Keep Dustbunny up to date?").font(.rounded(15, .bold)).foregroundStyle(Theme.ink)
                        Text("I can ask GitHub once a day whether there's a new version, and tell you when there is. Only the question goes out: nothing about you or your Mac. You can change this in Settings.")
                            .font(.rounded(12.5)).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            Button("Check automatically") { updates.answer(automatic: true) }
                                .buttonStyle(BubbleButtonStyle())
                            Button("Not now") { updates.answer(automatic: false) }
                                .buttonStyle(SoftButtonStyle())
                        }
                        .padding(.top, 4)
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: 560)
        }
    }
}

/// The update sheet: what's new, and one button that installs it and restarts.
struct UpdateSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private let updates = UpdateModel.shared

    var body: some View {
        VStack(spacing: 16) {
            DustBunny(mood: mood, size: 80, animated: false)
            Text(title).font(.rounded(22, .bold)).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
            if let subtitle {
                Text(subtitle).font(.rounded(13.5)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let offer = updates.offer, !offer.notes.isEmpty, updates.state != .upToDate {
                SheetScroll(maxHeight: 180) {
                    Text(offer.notes).font(.rounded(12.5)).foregroundStyle(Theme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .padding(12)
                .background(Theme.wash.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            HStack {
                if let offer = updates.offer, case .failed = updates.state {
                    Button("Download it myself") { NSWorkspace.shared.open(offer.page) }
                        .buttonStyle(SoftButtonStyle(tint: Theme.sky))
                }
                Spacer()
                Button(updates.state == .installing ? "Close" : "Later") { dismiss() }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(updates.state == .installing)
                primary
            }
        }
        .padding(26)
        .frame(width: 480)
        .background(Theme.card)
        .task { if updates.offer == nil, updates.state != .checking { await updates.check() } }
    }

    @ViewBuilder
    private var primary: some View {
        switch updates.state {
        case .available:
            installButton
        case .failed where updates.offer != nil:
            installButton
        case .installing, .checking:
            ProgressView().controlSize(.small).padding(.horizontal, 12)
        default:
            Button("Check again") { Task { await updates.check() } }.buttonStyle(BubbleButtonStyle())
        }
    }

    private var installButton: some View {
            Button("Install and restart") { Task { await updates.install() } }
                .buttonStyle(BubbleButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(model.cleaning)
    }

    private var mood: DustBunny.Mood {
        switch updates.state {
        case .checking, .installing: return .busy
        case .failed: return .sleepy
        default: return .happy
        }
    }

    private var title: String {
        switch updates.state {
        case .checking: return "Looking for a new version…"
        case .upToDate: return "You have the latest version"
        case .installing: return "Installing \(updates.offer?.version.description ?? "")…"
        case .failed: return "That didn't work"
        case .available(let offer): return "Dustbunny \(offer.version) is here"
        case .idle: return "Updates"
        }
    }

    private var subtitle: String? {
        switch updates.state {
        case .upToDate: return "Dustbunny \(Bundle.main.shortVersion) is the newest one."
        case .installing: return "Downloading and checking it's really from Dustbunny's developer. Dustbunny restarts when it's done."
        case .failed(let why): return why
        case .available: return "You have \(Bundle.main.shortVersion). Installing takes a few seconds, then Dustbunny opens again."
        default: return nil
        }
    }
}

/// Updates in Settings: the daily check switch, how the last look went, Check now and Install.
struct UpdatesSettingsCard: View {
    private let updates = UpdateModel.shared

    var body: some View {
        SettingsCard(symbol: "arrow.down.circle.fill", color: Theme.sky, title: "Updates",
                     more: "Dustbunny asks GitHub, where it's published, for the latest version: only that question, with nothing about you or your Mac. New versions are checked to be signed by Dustbunny's developer before they're installed.") {
            Toggle("Check once a day", isOn: Binding(
                get: { updates.consent == .automatic },
                set: { updates.answer(automatic: $0) }))
            UpdateRow(state: updates.state, lastCheck: updates.lastCheck) {
                Task { await updates.check() }
            } install: {
                Task { await updates.install() }
            }
        }
        .task { await updates.checkOnOpen() }
    }
}

/// How the last look went, and the button for what comes next. It stays as tall while Dustbunny looks, finds something
/// or fails, and the button turns into a spinner of its own size: the window under it used to jump.
struct UpdateRow: View {
    let state: UpdateModel.State
    let lastCheck: Date?
    let check: () -> Void
    let install: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(Self.status(state, lastCheck: lastCheck)).font(.rounded(13)).foregroundStyle(Theme.muted)
                .lineLimit(2).minimumScaleFactor(0.85).help(Self.status(state, lastCheck: lastCheck))
            Spacer(minLength: 0)
            switch state {
            case .available, .installing:
                BusyButton(title: "Install and restart", busy: state == .installing, tint: Theme.pink, action: install)
            default:
                BusyButton(title: "Check now", busy: state == .checking, tint: Theme.sky, action: check)
            }
        }
        .frame(height: 34) // two lines of text
    }

    static func status(_ state: UpdateModel.State, lastCheck: Date?) -> String {
        let ago = lastCheck.map { $0.formatted(.relative(presentation: .named)) }
        switch state {
        case .checking: return "Looking…"
        case .installing: return "Installing…"
        case .upToDate: return "Up to date" + (ago.map { ", checked \($0)" } ?? "") + "."
        case .available(let offer): return "Version \(offer.version) is ready."
        case .failed(let why): return why
        case .idle: return ago.map { "Last checked \($0)." } ?? "Not checked yet."
        }
    }
}

/// A notice for the sidebar and the menu bar while a new version waits.
struct UpdateAvailableButton: View {
    let action: () -> Void
    private let updates = UpdateModel.shared

    var body: some View {
        if case .available(let offer) = updates.state {
            Button(action: action) {
                Label("Update to \(offer.version.description)", systemImage: "arrow.down.circle.fill")
                    .font(.rounded(12, .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Theme.brand, in: Capsule())
            }
            .buttonStyle(.plain)
            .help("A new version of Dustbunny is ready to install")
        }
    }
}
