import XCTest
@testable import Dustbunny
import DustbunnyCore

/// Phase 27: `dustbunny scan`. Scans a temporary home only; settings live in memory (never written to disk).
final class CLITests: XCTestCase {
    let fm = FileManager.default

    func parse(_ args: String...) throws -> CLI.Command { try CLI.parse(args) }

    func testArgumentsAreParsed() throws {
        XCTAssertEqual(try CLI.parse([]), .help)
        XCTAssertEqual(try parse("help"), .help)
        XCTAssertEqual(try parse("--help"), .help)
        XCTAssertEqual(try parse("scan", "-h"), .help)
        XCTAssertEqual(try parse("--version"), .version)
        XCTAssertEqual(try parse("scan"), .scan(json: false, areas: CLI.defaultAreas))
        XCTAssertEqual(try parse("scan", "--json"), .scan(json: true, areas: CLI.defaultAreas))
        // Several areas, any order or repeats: scanned once each, in the app's order.
        XCTAssertEqual(try parse("scan", "--area", "downloads,junk", "--area=junk", "--json"),
                       .scan(json: true, areas: [.junk, .downloads]))
        XCTAssertEqual(try parse("scan", "--area", "all"), .scan(json: false, areas: CLI.scannable))
        // Typed by people: any letter case, spaces after commas.
        XCTAssertEqual(try parse("scan", "--area", "JUNK, Large-Files"), .scan(json: false, areas: [.junk, .largeFiles]))
    }

    // `--area` with its name forgotten: the next option isn't taken for an area name.
    func testAreaWithoutANameSaysSo() {
        for args in [["scan", "--area", "--json"], ["scan", "--area"], ["scan", "--area="]] {
            XCTAssertThrowsError(try CLI.parse(args), "\(args)") { error in
                XCTAssertEqual(error as? CLI.UsageError, CLI.UsageError(message: "--area needs a name."), "\(args)")
            }
        }
    }

    func testBadArgumentsExitWithUsage() {
        for args in [["clean"], ["scan", "--yes"], ["scan", "--area"], ["scan", "--area", "nope"],
                     ["scan", "--area", "space-map"], ["scan", "--area", "junk,"], ["scan", "json"]] {
            XCTAssertThrowsError(try CLI.parse(args), "\(args)")
            var out = "", err = ""
            XCTAssertEqual(CLI.run(["dustbunny"] + args, out: { out += $0 }, err: { err += $0 }), CLI.usage, "\(args)")
            XCTAssertTrue(out.isEmpty, "\(args)")
            XCTAssertTrue(err.contains("dustbunny --help"), err)
        }
    }

    func testHelpAndVersionExitZero() {
        var out = ""
        XCTAssertEqual(CLI.run(["dustbunny"], out: { out += $0 }, err: { _ in }), CLI.ok)
        XCTAssertTrue(out.contains("dustbunny scan [--json]"), out)
        XCTAssertTrue(out.contains("ai-clutter"), out)
        out = ""
        XCTAssertEqual(CLI.run(["dustbunny", "--version"], out: { out += $0 }, err: { _ in }), CLI.ok)
        XCTAssertTrue(out.hasPrefix("dustbunny "), out)
    }

    // Finder, the Dock, `open` and Xcode start the app as before.
    func testGUILaunchIsNotTakenAsCLI() {
        let exe = "/Applications/Dustbunny.app/Contents/MacOS/Dustbunny"
        XCTAssertFalse(CLI.wants([exe]))
        XCTAssertFalse(CLI.wants([exe, "-NSDocumentRevisionsDebugMode", "YES"]))
        XCTAssertFalse(CLI.wants([exe, "--render-icon", "/tmp/x.png"]))
        XCTAssertFalse(CLI.wants([]))
        XCTAssertTrue(CLI.wants([exe, "scan", "--json"]))
        XCTAssertTrue(CLI.wants([exe, "--version"]))
    }

    // Homebrew's link is named `dustbunny`: that name alone means the command line.
    func testLowercaseNameIsTheCLI() {
        XCTAssertTrue(CLI.wants(["/opt/homebrew/bin/dustbunny"]))
        XCTAssertTrue(CLI.wants(["dustbunny", "scan"]))
        XCTAssertFalse(CLI.wants(["/opt/homebrew/bin/dustbunny-other"]))
    }

    func testEveryRuleAreaHasACommandLineName() throws {
        XCTAssertEqual(Set(CLI.scannable), Set(Rules.all.map(\.area)))
        XCTAssertEqual(CLI.defaultAreas, Area.smartScan, "the Scan button's areas")
        // Part of the JSON contract (schema 1): renaming an area breaks scripts, so it needs schema 2.
        XCTAssertEqual(CLI.scannable.map(\.commandLineName),
                       ["junk", "developer", "ai-clutter", "projects", "mail", "apps", "leftovers", "large-files",
                        "downloads", "privacy"])
        for a in CLI.scannable {
            XCTAssertEqual(try parse("scan", "--area", a.commandLineName), .scan(json: false, areas: [a]))
        }
    }

    // Inside the app the settings are the standard ones; through a link they're read by the app's id.
    func testSettingsComeFromTheAppsDomain() {
        XCTAssertEqual(CLI.domain, "com.oguzsabitay.dustbunny")
        XCTAssertTrue(CLI.settings(bundleID: CLI.domain) === UserDefaults.standard)
        XCTAssertFalse(CLI.settings(bundleID: nil) === UserDefaults.standard)
        XCTAssertFalse(CLI.settings(bundleID: "com.apple.dt.xctest.tool") === UserDefaults.standard)
    }

    // R2, R3: same finds, hidden items and pre-picks as the app; nothing on disk changes.
    func testScanReadsOnlyAndMatchesTheApp() throws {
        // Resolved, as the scanner reports paths (/var is a link to /private/var).
        let tmp = try XCTUnwrap(realpath(fm.temporaryDirectory.path, nil))
        defer { free(tmp) }
        let home = URL(fileURLWithPath: String(cString: tmp)).appendingPathComponent("dustbunny-cli-\(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        func put(_ rel: String) throws {
            let u = home.appendingPathComponent(rel)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: 2_000_000).write(to: u)
        }
        try put("Library/Caches/com.example.Free/blob")
        try put("Library/Caches/com.example.Open/blob")
        try put("Library/Caches/com.example.Hidden/blob")
        try put(".npm/_cacache/content/blob")
        try put("Documents/keep.pdf")
        let caches = home.appendingPathComponent("Library/Caches")
        let saved = [
            AppModel.ignoredKey: [caches.appendingPathComponent("com.example.Hidden").path],
            AppModel.projectRootsKey: [home.appendingPathComponent("www").path],
        ]
        let settings: AppModel.SettingsReader = { saved[$0] }
        let apps = home.appendingPathComponent("Applications")
        try fm.createDirectory(at: apps, withIntermediateDirectories: true)
        let before = snapshot(home)

        let r = CLI.report(areas: CLI.defaultAreas, home: home, settings: settings, fullDiskAccess: false,
                           running: [RunningApp(bundleID: "com.example.Open", name: "Open")], applicationFolders: [apps],
                           tempRoot: home.appendingPathComponent("tmp"))

        XCTAssertEqual(snapshot(home), before, "a scan changes nothing")
        let byName = Dictionary(uniqueKeysWithValues: r.findings.map { (URL(fileURLWithPath: $0.path).lastPathComponent, $0) })
        XCTAssertTrue(r.findings.contains { $0.area == "developer" }, "npm cache found: \(byName.keys)")
        XCTAssertNotNil(byName["com.example.Free"])
        XCTAssertNotNil(byName["com.example.Open"])
        XCTAssertNil(byName["com.example.Hidden"], "hidden in the app")
        XCTAssertEqual(r.hiddenCount, 1)
        XCTAssertFalse(r.findings.contains { $0.path.hasPrefix(home.appendingPathComponent("Documents").path) })
        XCTAssertTrue(r.findings.allSatisfy { $0.path.hasPrefix(home.path + "/") }, "only the temporary home")
        XCTAssertEqual(byName["com.example.Free"]?.preselected, true)
        XCTAssertEqual(byName["com.example.Open"]?.preselected, false, "its app is open")
        XCTAssertEqual(byName["com.example.Open"]?.lockedBy, "Open")
        XCTAssertEqual(r.projectRoots, [home.appendingPathComponent("www").path])
        XCTAssertEqual(r.areas, CLI.defaultAreas.map(\.commandLineName))
        XCTAssertFalse(r.fullDiskAccess)

        // Pre-picked: Safe and its app closed, as the app picks.
        for f in r.findings {
            XCTAssertEqual(f.preselected, f.safety == "safe" && f.lockedBy == nil && !f.needsPassword, f.path)
        }
    }

    // Every project folder removed in Settings: Old Projects looks nowhere, as in the app; the defaults don't come back.
    func testAnEmptiedProjectFolderListStaysEmpty() {
        let home = URL(fileURLWithPath: "/Users/nobody")
        XCTAssertEqual(AppModel.savedProjectRoots({ $0 == AppModel.projectRootsKey ? [] : nil }, home: home), [])
    }

    // A cache made with `sudo` (root's ownership stood in for by `protected`): only Finder can move it, so
    // it's flagged and never pre-picked, as in the app.
    func testAProtectedFindIsFlaggedAndNotPicked() throws {
        let tmp = try XCTUnwrap(realpath(fm.temporaryDirectory.path, nil))
        defer { free(tmp) }
        let home = URL(fileURLWithPath: String(cString: tmp)).appendingPathComponent("dustbunny-cli-\(UUID().uuidString)")
        let cache = home.appendingPathComponent("Library/Caches/com.example.Sudo")
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data(count: 2_000_000).write(to: cache.appendingPathComponent("blob"))
        defer { try? fm.removeItem(at: home) }
        let apps = home.appendingPathComponent("Applications")
        try fm.createDirectory(at: apps, withIntermediateDirectories: true)
        let r = CLI.report(areas: [.junk], home: home, settings: { _ in nil }, fullDiskAccess: false, running: [],
                           applicationFolders: [apps], protected: { $0.lastPathComponent == "com.example.Sudo" })
        let item = try XCTUnwrap(r.findings.first { $0.path == cache.path })
        XCTAssertEqual(item.safety, "safe")
        XCTAssertTrue(item.needsPassword)
        XCTAssertFalse(item.preselected)
    }

    func testSettingsDefaultsWhenNeverSaved() throws {
        let home = URL(fileURLWithPath: "/Users/nobody-\(UUID().uuidString)")
        // An app id that never saved anything: read, never written.
        let empty = try XCTUnwrap(UserDefaults(suiteName: "dustbunny-cli-test-\(UUID().uuidString)"))
        XCTAssertEqual(AppModel.savedProjectRoots(empty.stringArray(forKey:), home: home),
                       ScanEnvironment.defaultProjectRoots(home: home))
        XCTAssertEqual(AppModel.savedIgnored(empty.stringArray(forKey:)), [])
    }

    /// Every path under `root` with its size and change date.
    func snapshot(_ root: URL) -> [String: [Double]] {
        var all: [String: [Double]] = [:]
        let e = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])!
        while let u = e.nextObject() as? URL {
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            all[u.path] = [Double(v?.fileSize ?? -1), v?.contentModificationDate?.timeIntervalSince1970 ?? 0]
        }
        return all
    }
}
