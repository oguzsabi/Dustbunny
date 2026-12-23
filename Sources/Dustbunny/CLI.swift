import AppKit
import DustbunnyCore

/// `dustbunny scan`: the Smart Scan from the command line, for scripts and AI agents. It only reads: it never
/// cleans, writes History or changes settings. Homebrew links the app's own binary as `dustbunny`.
enum CLI {
    static let domain = "com.oguzsabitay.dustbunny"

    static let ok: Int32 = 0
    /// Bad arguments (EX_USAGE).
    static let usage: Int32 = 64
    static let failed: Int32 = 1

    enum Command: Equatable {
        case scan(json: Bool, areas: [Area])
        case help
        case version
    }

    struct UsageError: Error, Equatable {
        let message: String
    }

    /// Areas with rules, in the app's order. `--area` accepts these.
    static let scannable = Area.allCases.filter { a in Rules.all.contains { $0.area == a } }
    /// What the Scan button scans.
    static let defaultAreas = scannable.filter(\.inSmartScan)

    /// True when the command line, not the app, should run: started as `dustbunny` (Homebrew's link), or with a
    /// command first. Finder, the Dock and `open` start `Dustbunny` with no command, so the app starts as before.
    static func wants(_ argv: [String]) -> Bool {
        if let name = argv.first, (name as NSString).lastPathComponent == "dustbunny" { return true }
        guard argv.count > 1 else { return false }
        return ["scan", "help", "version", "--help", "-h", "--version"].contains(argv[1])
    }

    /// `args` without the program name.
    static func parse(_ args: [String]) throws -> Command {
        guard let first = args.first else { return .help }
        switch first {
        case "help", "--help", "-h": return .help
        case "version", "--version": return .version
        case "scan": break
        default: throw UsageError(message: "Unknown command \"\(first)\".")
        }
        var json = false
        var areas: [Area] = []
        var rest = args.dropFirst()[...]
        while let arg = rest.popFirst() {
            switch arg {
            case "--json": json = true
            case "--help", "-h": return .help
            case "--area":
                let name = rest.first.flatMap { $0.hasPrefix("-") ? nil : $0 }
                if name != nil { rest.removeFirst() }
                areas += try parseAreas(name)
            case let a where a.hasPrefix("--area="):
                areas += try parseAreas(String(a.dropFirst("--area=".count)))
            default: throw UsageError(message: "Unknown option \"\(arg)\".")
            }
        }
        let chosen = areas.isEmpty ? defaultAreas : scannable.filter(areas.contains)
        return .scan(json: json, areas: chosen)
    }

    /// `value` is nil when `--area` has no name after it (the next word is an option, or nothing).
    private static func parseAreas(_ value: String?) throws -> [Area] {
        guard let value, !value.isEmpty else { throw UsageError(message: "--area needs a name.") }
        return try value.split(separator: ",", omittingEmptySubsequences: false).flatMap { part -> [Area] in
            let name = part.trimmingCharacters(in: .whitespaces).lowercased()
            if name == "all" { return scannable }
            guard let area = Area(commandLineName: name), scannable.contains(area) else {
                throw UsageError(message: "Unknown area \"\(name)\". Areas: \(scannable.map(\.commandLineName).joined(separator: ", ")), all.")
            }
            return [area]
        }
    }

    static var help: String {
        """
        Dustbunny \(version): finds what can be cleaned on this Mac. It only reads; nothing is moved or changed.

        Usage:
          dustbunny scan [--json] [--area NAME]...
          dustbunny --version
          dustbunny --help

        scan         Runs the Smart Scan (the Scan button) and prints what it finds.
          --json     Prints JSON for scripts and agents (schema \(ScanReport.currentSchema)) instead of a summary.
          --area     Scans these areas instead: one or more, comma-separated, or "all".
                     Areas: \(scannable.map(\.commandLineName).joined(separator: ", ")).
                     Smart Scan: \(defaultAreas.map(\.commandLineName).joined(separator: ", ")).

        It uses the folders and hidden items you set in the app. To clean, open Dustbunny.
        Folders macOS guards need Full Disk Access for the app you run this from (Terminal or your agent),
        not for Dustbunny.

        Exit codes: 0 done, 64 bad arguments, 1 couldn't run.

        """
    }

    /// The app's version, also when started through a link outside the app.
    static var version: String {
        appBundle?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }

    private static var appBundle: Bundle? {
        if Bundle.main.bundleIdentifier == domain { return .main }
        // Started through a link: Bundle.main isn't the app. The real binary is Dustbunny.app/Contents/MacOS/Dustbunny.
        guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let app = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return Bundle(url: app).flatMap { $0.bundleIdentifier == domain ? $0 : nil }
    }

    /// The app's settings. Inside the app they're the standard ones; started through a link, the process has no
    /// bundle id, so they're read by the app's id (a suite named after a process's own id isn't allowed).
    static func settings(bundleID: String?) -> UserDefaults {
        bundleID == domain ? .standard : UserDefaults(suiteName: domain) ?? .standard
    }

    /// Runs the command and returns the exit code. `argv` includes the program name.
    static func run(_ argv: [String], out: (String) -> Void = { print($0, terminator: "") },
                    err: (String) -> Void = { FileHandle.standardError.write(Data($0.utf8)) }) -> Int32 {
        let command: Command
        do {
            command = try parse(Array(argv.dropFirst()))
        } catch {
            err("dustbunny: \((error as? UsageError)?.message ?? "\(error)")\nRun \"dustbunny --help\" for usage.\n")
            return usage
        }
        switch command {
        case .help: out(help); return ok
        case .version: out("dustbunny \(version)\n"); return ok
        case .scan(let json, let areas):
            let home = AppModel.home
            let saved = settings(bundleID: Bundle.main.bundleIdentifier)
            let r = report(areas: areas, home: home, settings: saved.stringArray(forKey:),
                           fullDiskAccess: FullDiskAccess.isGranted(home: home), running: AppModel.runningApps(),
                           appNames: LeftoverWatcher.loadNames(saved))
            guard json else { out(r.text()); return ok }
            do {
                out(String(decoding: try r.json(), as: UTF8.self) + "\n")
                return ok
            } catch {
                err("dustbunny: couldn't write the report: \(error)\n")
                return failed
            }
        }
    }

    /// `report` for the command line, which has nothing else to do meanwhile: it waits for the scan.
    static func report(areas: [Area], home: URL, settings: AppModel.SettingsReader, fullDiskAccess: Bool,
                       running: [RunningApp], applicationFolders: [URL]? = nil, tempRoot: URL = Rules.systemTemp,
                       appNames: [String: String] = [:],
                       protected: @escaping @Sendable (URL) -> Bool = { MoveCheck.needsPassword($0) }, now: Date = Date()) -> ScanReport {
        let hidden = AppModel.savedIgnored(settings)
        let env = ScanEnvironment.live(home: home,
                                       applicationFolders: applicationFolders ?? AppModel.applicationFolders(home: home),
                                       projectRoots: AppModel.savedProjectRoots(settings, home: home),
                                       fullDiskAccess: fullDiskAccess, tempRoot: tempRoot, appNames: appNames)
        return wait { await report(areas: areas, env: env, hidden: hidden, running: running, protected: protected, now: now) }
    }

    /// The same scan, filters and picks as the app's Scan button (`AppModel.scan`). Reads only. Never needs the main
    /// thread, which the command line blocks while it waits. `rules` narrows the areas' rules (`ScheduledScan`).
    static func report(areas: [Area], env: ScanEnvironment, hidden: Set<String>, running: [RunningApp],
                       rules narrow: @Sendable ([Rule]) -> [Rule] = { $0 },
                       protected: @Sendable (URL) -> Bool = { MoveCheck.needsPassword($0) }, now: Date = Date()) async -> ScanReport {
        let rules = narrow(Rules.all.filter { areas.contains($0.area) })
        let found = AppModel.stillThere(await Scanner(env: env).scan(rules))
        let lockedBy = { (f: Finding) in AppModel.blockingApp(for: f, running: running) }
        // Each path asked once, for the pre-picks and the report.
        let isProtected = Dictionary(found.map { ($0.url.path, protected($0.url)) }, uniquingKeysWith: { a, _ in a })
        let needsPassword = { (f: Finding) in isProtected[f.url.path] ?? false }
        // As the app picks.
        let lock = { (f: Finding) in AppModel.lock(f, blockedBy: lockedBy, needsPassword: { isProtected[$0.path] ?? false }) }
        return ScanReport(found: found, hidden: hidden,
                          preselected: AppModel.prePicks(found, blockedBy: lock, ignored: hidden),
                          lockedBy: lockedBy, needsPassword: needsPassword, areas: areas, projectRoots: env.projectRoots, home: env.home,
                          fullDiskAccess: env.fullDiskAccess, version: version, scannedAt: now)
    }

    /// Runs async work from the synchronous start of the program. The scan runs off the main thread.
    private static func wait<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
        let box = Box<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await work()
            done.signal()
        }
        done.wait()
        return box.value!
    }

    private final class Box<T>: @unchecked Sendable {
        var value: T?
    }
}
