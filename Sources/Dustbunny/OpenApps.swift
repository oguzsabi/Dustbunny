import SwiftUI
import AppKit
import DustbunnyCore

/// An open app as `AppCloser` uses it; tests give their own.
@MainActor
protocol ClosableApp {
    var isTerminated: Bool { get }
    /// The normal quit request, the same as choosing Quit in the app's menu.
    func terminate() -> Bool
    func bringForward()
}

extension NSRunningApplication: ClosableApp {
    func bringForward() { activate() }
}

/// Quits the apps that keep something from moving, when the person presses Quit on the row. They're asked
/// normally, so each can ask to save first; nothing is ever force quit. Kept in the model, not the row, so a row
/// scrolled away and back still shows how it's going.
@MainActor @Observable
final class AppCloser {
    enum State { case quitting, stayed }
    /// By process.
    private(set) var states: [Int32: State] = [:]

    @ObservationIgnored var find: (RunningApp) -> (any ClosableApp)? = AppCloser.live
    /// How long an app gets before the row says it hasn't quit (it may be asking to save).
    @ObservationIgnored var patience: Duration = .seconds(8)

    /// The process listed, only while it's still that app: a process number can be used again.
    static func live(_ app: RunningApp) -> (any ClosableApp)? {
        guard app.canQuit, let pid = app.pid, pid != getpid(), let found = NSRunningApplication(processIdentifier: pid),
              found.bundleIdentifier == app.bundleID, !found.isTerminated else { return nil }
        return found
    }

    /// Asks each app to quit and waits for them.
    func quit(_ apps: [RunningApp]) async {
        var waiting: [(pid: Int32, app: any ClosableApp)] = []
        for a in apps {
            guard a.canQuit, let pid = a.pid, states[pid] != .quitting, let found = find(a) else { continue }
            states[pid] = .quitting
            // False only means the request wasn't taken; the wait below tells whether it's gone.
            _ = found.terminate()
            waiting.append((pid, found))
        }
        let clock = ContinuousClock(), end = clock.now + patience
        while !waiting.isEmpty {
            for w in waiting where w.app.isTerminated { states[w.pid] = nil }
            waiting.removeAll { $0.app.isTerminated }
            if waiting.isEmpty || clock.now >= end { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        for w in waiting { states[w.pid] = .stayed }
    }

    func show(_ apps: [RunningApp]) {
        for a in apps { find(a)?.bringForward() }
    }

    /// Forgets apps that are gone, so a new process with the same number starts afresh.
    func keep(_ running: [RunningApp]) {
        let pids = Set(running.compactMap(\.pid))
        let left = states.filter { pids.contains($0.key) }
        if left.count != states.count { states = left }
    }
}

/// Says which open apps keep something from moving, with the button that quits them right there.
struct OpenAppNote: View {
    @Environment(AppModel.self) private var model
    let apps: [RunningApp]

    var body: some View {
        let closer = model.closer
        let quittable = apps.filter(\.canQuit)
        let quitting = quittable.contains { $0.pid.map { closer.states[$0] == .quitting } ?? false }
        let stayed = quittable.filter { $0.pid.map { closer.states[$0] == .stayed } ?? false }
        HStack(spacing: 10) {
            Label(Self.text(apps, quitting: quitting, stayed: stayed), systemImage: "hand.raised.fill")
                .font(.rounded(12, .semibold)).foregroundStyle(Theme.peach)
                .fixedSize(horizontal: false, vertical: true)
            if quitting {
                ProgressView().controlSize(.small)
            } else if !quittable.isEmpty {
                if !stayed.isEmpty {
                    Button("Show \(Self.names(stayed))") { closer.show(stayed) }
                        .buttonStyle(QuitButtonStyle(tint: Theme.sky))
                }
                Button(stayed.isEmpty ? "Quit \(Self.names(quittable))" : "Try again") {
                    Task { await closer.quit(quittable); model.refreshRunning() }
                }
                .buttonStyle(QuitButtonStyle(tint: Theme.peach))
                .help("Asks \(Self.names(quittable)) to quit the normal way, so you can still save your work")
            } else if apps.contains(where: \.isExtension) {
                Button("Open Settings") { AppPresence.openLoginItemsSettings() }
                    .buttonStyle(QuitButtonStyle(tint: Theme.peach))
                    .help("Login Items & Extensions, where extensions are turned off")
            }
        }
    }

    static func names(_ apps: [RunningApp]) -> String {
        var seen = Set<String>()
        return apps.map(\.name).filter { seen.insert($0).inserted }.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }

    static func text(_ apps: [RunningApp], quitting: Bool, stayed: [RunningApp]) -> String {
        if quitting { return "Quitting \(names(apps.filter(\.canQuit)))…" }
        if !stayed.isEmpty { return "\(names(stayed)) didn't quit. It may be asking you something." }
        if apps.allSatisfy(\.isExtension) { return "\(names(apps)) is running. macOS runs this extension on its own." }
        return "\(names(apps)) \(Set(apps.map(\.name)).count == 1 ? "is" : "are") open"
    }
}

/// A filled little button, easy to spot in a row.
struct QuitButtonStyle: ButtonStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.rounded(12, .bold)).foregroundStyle(Color(hex: 0x2A2438))
            .lineLimit(1)
            .padding(.horizontal, 11).padding(.vertical, 4)
            .background(tint.opacity(configuration.isPressed ? 0.7 : 1), in: Capsule())
            .contentShape(Capsule())
    }
}
