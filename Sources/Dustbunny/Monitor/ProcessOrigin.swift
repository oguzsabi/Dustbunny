import AppKit
import Darwin
import DustbunnyHelperKit

/// Where a process comes from, shown under its name in the monitor's lists.
enum ProcessOrigin: Equatable {
    /// An app you can see, in the Dock or the menu bar.
    case app
    /// A helper inside an app's bundle (a browser's tab, an editor's language server). `startedBy` names the
    /// open app that started it when that is another app (Xcode's compiler run from Terminal).
    case partOf(app: String, bundle: String, startedBy: String? = nil)
    /// Started by an open app, such as a command run in Terminal.
    case startedBy(app: String, pid: Int32)
    /// One of macOS's own programs.
    case macOS
    /// Runs as another account; `root` is the system's own.
    case otherAccount(root: Bool)
    /// Yours, but no app could be found for it (a login item's helper, a tool started at login).
    case background

    var label: String? {
        switch self {
        case .app: nil
        case .partOf(let app, _, let starter?): "Part of \(app), started by \(starter)"
        case .partOf(let app, _, nil): "Part of \(app)"
        case .startedBy(let app, _): "Started by \(app)"
        case .macOS: "Part of macOS"
        case .otherAccount(let root): root ? "Runs for the system" : "Another account's"
        case .background: "Runs in the background"
        }
    }

    /// What the lists need to know about the Mac to find a process's origin. Injected so tests can fake it.
    struct Context {
        var me: UInt32
        /// Parent process ID of every process.
        var parents: [Int32: Int32]
        /// The name of the visible app running as this process ID (Dock or menu bar), else nil.
        var appName: (Int32) -> String?
        /// That app's bundle folder.
        var appBundle: (Int32) -> String?
        /// The display name of an app bundle.
        var bundleName: (String) -> String
    }

    /// One of your processes inside an app is named by the outermost app around it; then the first open app among the process's
    /// parents; then macOS's own folders; then the account it runs as.
    static func of(_ p: ProcessSample, in c: Context) -> ProcessOrigin {
        if p.uid == c.me, c.appName(p.pid) != nil { return .app }
        let starter = openAppAmongParents(of: p, in: c)
        if p.uid == c.me, let path = p.path, !ProcessPaths.isSystem(path), let bundle = ProcessPaths.outermostApp(path),
           !ProcessPaths.isMainExecutable(path, of: bundle) {
            // Started by its own app (a browser's tab): said once. By another (Xcode's compiler run from
            // Terminal): both, compared by bundle, since an app's name and its bundle's can differ.
            let other = starter.flatMap { c.appBundle($0.pid) == bundle ? nil : $0.name }
            return .partOf(app: c.bundleName(bundle), bundle: bundle, startedBy: other)
        }
        if let starter { return .startedBy(app: starter.name, pid: starter.pid) }
        if let path = p.path, ProcessPaths.isSystem(path) { return .macOS }
        // Dustbunny's root helper (phase 35) carries the app's name, so it is said to be part of it. Like every
        // process of another account, it never gets a Quit button.
        if p.uid == 0, let path = p.path, path.hasSuffix("/" + HelperNames.bundleProgram),
           let bundle = ProcessPaths.outermostApp(path), path == bundle + "/" + HelperNames.bundleProgram {
            return .partOf(app: c.bundleName(bundle), bundle: bundle)
        }
        if p.uid != c.me { return .otherAccount(root: p.uid == 0) }
        return .background
    }

    private static func openAppAmongParents(of p: ProcessSample, in c: Context) -> (name: String, pid: Int32)? {
        var pid = p.ppid
        var steps = 0
        while pid > 1, steps < 64 {
            if let name = c.appName(pid) { return (name, pid) }
            guard let next = c.parents[pid], next != pid else { break }
            pid = next
            steps += 1
        }
        return nil
    }
}

enum ProcessPaths {
    /// Folders only macOS installs into. `/usr/local` is Homebrew's and other installers', so not one of them.
    static let systemFolders = ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/", "/private/var/db/"]

    static func isSystem(_ path: String) -> Bool {
        if path.hasPrefix("/usr/local/") { return false }
        return systemFolders.contains { path.hasPrefix($0) }
    }

    /// The outermost `.app` folder on the path, e.g. "/Applications/Google Chrome.app" for one of its helpers.
    static func outermostApp(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        for i in parts.indices.dropLast() where parts[i].lowercased().hasSuffix(".app") {
            return parts[...i].joined(separator: "/")
        }
        return nil
    }

    /// True when `path` is the bundle's own program (`<bundle>/Contents/MacOS/<name>`), not a helper inside it.
    static func isMainExecutable(_ path: String, of bundle: String) -> Bool {
        guard path.hasPrefix(bundle) else { return false }
        let rest = path.dropFirst(bundle.count)
        let macOS = "/Contents/MacOS/"
        return rest.hasPrefix(macOS) && !rest.dropFirst(macOS.count).contains("/")
    }
}

// MARK: - Quitting

/// What a Quit button in the monitor's lists does. Apps are asked to quit normally (they can ask to save
/// first); a helper quits its app; your own other processes get SIGTERM, the normal request to stop. A helper
/// another app started (Xcode's compiler run from Terminal) is stopped alone: quitting its app wouldn't stop it.
/// Programs in macOS's folders and other accounts' processes have no Quit at all, and nothing is force quit.
enum QuitAction: Equatable {
    case app(pid: Int32)
    case ownerApp(pid: Int32, bundle: String)
    case signal(pid: Int32, start: UInt64)

    /// `ownBundle` is Dustbunny's bundle, which never quits itself from here; `selfPID` its process.
    /// `appPID` finds the open app running from a bundle.
    static func of(_ p: ProcessSample, origin: ProcessOrigin, me: UInt32, selfPID: Int32, ownBundle: String,
                   appPID: (String) -> Int32?) -> QuitAction? {
        guard p.uid == me, p.pid != selfPID else { return nil }
        if let path = p.path, path == ownBundle || path.hasPrefix(ownBundle + "/") { return nil }
        switch origin {
        case .app:
            return .app(pid: p.pid)
        case .partOf(_, let bundle, let starter):
            if bundle == ownBundle { return nil }
            if starter == nil, let pid = appPID(bundle), pid != selfPID { return .ownerApp(pid: pid, bundle: bundle) }
        case .startedBy, .background:
            break
        case .macOS, .otherAccount:
            return nil
        }
        // Never a program in macOS's folders (a shell, a system tool), nor one whose path is unknown.
        guard let path = p.path, !ProcessPaths.isSystem(path), let start = p.startTime else { return nil }
        return .signal(pid: p.pid, start: start)
    }
}

enum ProcessQuitter {
    /// Asks an app to quit normally, or a helper's app. `app` is the app object read when the row was shown, so
    /// a process ID reused since then can't make another app quit.
    @MainActor static func quit(_ action: QuitAction, app: NSRunningApplication?) -> Bool {
        switch action {
        case .app(let pid):
            guard let app, app.processIdentifier == pid else { return false }
            return app.terminate()
        case .ownerApp(let pid, let bundle):
            guard let app, app.processIdentifier == pid, app.bundleURL?.path == bundle else { return false }
            return app.terminate()
        case .signal(let pid, let start):
            return signal(pid: pid, start: start, currentStart: { ProcessReader.usage($0)?.start },
                          send: { Darwin.kill($0, $1) })
        }
    }

    /// Sends SIGTERM only while `pid` is still the process that was listed: same start time. The start time can
    /// only be read for this account's processes, so another account's process is never signalled either.
    static func signal(pid: Int32, start: UInt64, currentStart: (Int32) -> UInt64?,
                       send: (Int32, Int32) -> Int32) -> Bool {
        guard pid > 1, currentStart(pid) == start else { return false }
        return send(pid, SIGTERM) == 0
    }
}

// MARK: - Grouping by app

/// Processes of one app (the app and its helpers), or a single process with no app around it.
struct ProcessGroup: Identifiable, Equatable {
    var id: String
    /// The app's own process when it is open, else the first member.
    var lead: ProcessSample
    var leadOrigin: ProcessOrigin
    var members: [ProcessSample]
    var energyWatts: Double { members.reduce(0) { $0 + ($1.energyWatts ?? 0) } }
    var cpu: Double { members.reduce(0) { $0 + $1.cpu } }
    var netDown: Double { members.reduce(0) { $0 + ($1.netDown ?? 0) } }
    var netUp: Double { members.reduce(0) { $0 + ($1.netUp ?? 0) } }

    static func byApp(_ processes: [ProcessSample], origin: (ProcessSample) -> ProcessOrigin) -> [ProcessGroup] {
        var order: [String] = []
        var groups: [String: ProcessGroup] = [:]
        for p in processes {
            let o = origin(p)
            let key: String
            switch o {
            case .app: key = p.path.flatMap(ProcessPaths.outermostApp) ?? "pid:\(p.pid)"
            // Work another app started stays on its own row: quitting the bundle's app wouldn't stop it.
            case .partOf(_, let bundle, nil): key = bundle
            default: key = "pid:\(p.pid)"
            }
            if var g = groups[key] {
                g.members.append(p)
                if o == .app, g.leadOrigin != .app { g.lead = p; g.leadOrigin = o }
                groups[key] = g
            } else {
                order.append(key)
                groups[key] = ProcessGroup(id: key, lead: p, leadOrigin: o, members: [p])
            }
        }
        return order.compactMap { groups[$0] }
    }
}
