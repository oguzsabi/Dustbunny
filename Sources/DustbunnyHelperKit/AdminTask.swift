import Foundation

/// The Maintenance tasks the helper runs as root: a closed list of programs and arguments, run with a fixed
/// environment and no shell. Removing Time Machine snapshots isn't here: it can't be undone, so it keeps macOS's
/// password dialog (phase 35, Q2).
public enum AdminTask: Int32, CaseIterable, Sendable {
    case flushDNS = 1
    case reindexSpotlight = 2
    case purge = 3

    public struct Run: Equatable, Sendable {
        public let program: String
        public let arguments: [String]
    }

    /// What runs, in order. Flush DNS is two programs, where the password path joins them with `;` in a shell.
    public var runs: [Run] {
        switch self {
        case .flushDNS:
            return [Run(program: "/usr/bin/dscacheutil", arguments: ["-flushcache"]),
                    Run(program: "/usr/bin/killall", arguments: ["-HUP", "mDNSResponder"])]
        case .reindexSpotlight:
            return [Run(program: "/usr/bin/mdutil", arguments: ["-E", "/"])]
        case .purge:
            return [Run(program: "/usr/sbin/purge", arguments: [])]
        }
    }

    /// The only environment the programs get.
    public static let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]

    /// Runs the task's programs one after the other, stopping at the first that fails. Returns whether all worked
    /// and what they printed.
    public func run() -> (ok: Bool, output: String) {
        var output = ""
        for step in runs {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: step.program)
            p.arguments = step.arguments
            p.environment = AdminTask.environment
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do { try p.run() } catch { return (false, output + error.localizedDescription) }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            output += String(decoding: data, as: UTF8.self)
            if p.terminationStatus != 0 { return (false, output) }
        }
        return (true, output)
    }
}
