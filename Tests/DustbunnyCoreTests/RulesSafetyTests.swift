import XCTest
@testable import DustbunnyCore

/// Phase 23: the rules as a whole. What may be picked for you, that every rule's finds can really be moved,
/// and that scanning never changes anything. Runs on a fake home with an example for every rule.
final class RulesSafetyTests: XCTestCase {
    var h: FakeHome!
    let fm = FileManager.default

    override func setUpWithError() throws { h = try FakeHome() }
    override func tearDownWithError() throws { h.remove() }

    /// The only rules whose finds are picked for you: data that rebuilds itself. Adding one here must be a decision.
    static let safeRules: Set<String> = [
        "app-caches", "logs", "app-data-caches", "derived-data", "simulator-caches", "npm-cache", "gradle-cache",
        "vscode-caches", "cursor-caches",
        // Phase 11, AI tools. Claude's caches, its logs and Claude Code's logs were Safe before under app-data-caches,
        // logs and app-caches. Claude Code's temp files are not: running sessions use them.
        "claude-code-logs", "claude-desktop-caches", "claude-desktop-logs", "codex-caches",
        "opencode-logs", "ai-browser-caches",
    ]

    func testOnlyRebuildableRulesAreSafe() {
        XCTAssertEqual(Set(Rules.all.filter { $0.safety == .safe }.map(\.id)), RulesSafetyTests.safeRules)
    }

    /// Phase 12: old versions and half-done installs don't come back by themselves, and a session in Terminal may still
    /// run on one, which the open-app check can't see.
    func testOldVersionsAndInstallsAreCheckFirst() async throws {
        try h.plantEveryRule()
        let found = await h.scan()
        for rule in ["claude-cli-versions", "cursor-agent-versions", "codex-runtime-leftovers", "nvm-versions"] {
            let finds = found.filter { $0.ruleID == rule }
            XCTAssertFalse(finds.isEmpty, rule)
            XCTAssertTrue(finds.allSatisfy { $0.safety == .review }, rule)
        }
    }

    /// A tool's own screen opens with nothing picked: only Smart Scan's areas may have Safe rules.
    func testOnlySmartScanAreasHaveSafeRules() {
        XCTAssertEqual(Rules.all.filter { $0.safety == .safe && !$0.area.inSmartScan }.map(\.id), [])
    }

    func testEveryRuleFindsItsExample() async throws {
        try h.plantEveryRule()
        let found = await h.scan()
        let missing = Set(Rules.all.map(\.id)).subtracting(found.map(\.ruleID))
        XCTAssertEqual(missing, [], "Add an example for these rules to FakeHome.plantEveryRule")
    }

    // A find the guard refuses could be picked, then fail at Clean up.
    func testEveryFindIsSomethingTheGuardAllows() async throws {
        try h.plantEveryRule()
        try h.plantPrivate()
        let found = await h.scan()
        XCTAssertFalse(found.isEmpty)
        for f in found.flatMap(\.each) { XCTAssertNoThrow(try h.pathGuard.check(f.url), f.url.path) }
    }

    func testPrivateThingsAreNeverOffered() async throws {
        try h.plantEveryRule()
        try h.plantPrivate()
        // Enough of each for the test settings rule, which wants several files with one name.
        var settings: [String] = []
        for name in ["com.example.app.Flags-", "ByHost/SampleTests-", "Unused-", "Fresh-"] {
            for _ in 0..<5 {
                settings.append("Library/Preferences/\(name)\(UUID().uuidString).plist")
                try h.putSettings(String(settings.last!.dropFirst("Library/Preferences/".count)), days: name == "Fresh-" ? 0 : 30)
            }
        }
        let found = await h.scan().flatMap(\.each)
        for rel in FakeHome.privateFiles + settings {
            let p = h.home.appendingPathComponent(rel).path
            let hit = found.first { p == $0.url.path || PathGuard.isInside(p, $0.url.path) }
            XCTAssertNil(hit, "\(rel) is offered by \(hit?.ruleID ?? "")")
        }
        // The fake home's own path says "dustbunny", so only what's below it counts.
        // The one exception: the monitor's usage history readings, offered as Check first so they can be removed.
        let mine = found.filter { $0.url.path.dropFirst(h.root.path.count).lowercased().contains("dustbunny") }
        let other = mine.filter { !($0.ruleID == "dustbunny-usage-history" && $0.url.lastPathComponent.hasPrefix("usage-")) }
        XCTAssertEqual(other.map(\.url.path), [], "Dustbunny's own data")
    }

    // Scanner can lower a find to Check first, never raise it: Safe finds come only from Safe rules.
    func testSafeFindsComeOnlyFromSafeRules() async throws {
        try h.plantEveryRule()
        try h.put("Library/Caches/JetBrains/IntelliJIdea/blob")           // Local History lives here
        try h.put("Library/Application Support/SomeTool/Cache/blob")      // a plain "Cache" with no Chromium next to it
        let found = await h.scan()
        for f in found where f.safety == .safe {
            XCTAssertTrue(RulesSafetyTests.safeRules.contains(f.ruleID), "\(f.ruleID): \(f.url.path)")
        }
        XCTAssertEqual(found.first { $0.url.lastPathComponent == "JetBrains" }?.safety, .review)
        XCTAssertEqual(found.first { $0.title == "SomeTool · Cache" }?.safety, .review)
        XCTAssertTrue(found.contains { $0.safety == .safe })
    }

    func testAFullScanChangesNothing() async throws {
        try h.plantEveryRule()
        try h.plantPrivate()
        let before = try snapshot(h.root)
        _ = await h.scan()
        _ = await h.scan(fullDiskAccess: false)
        XCTAssertEqual(try snapshot(h.root), before)
    }

    /// Found in review: FaceTime's folder was looked through for caches, and Library/Cookies listed without Full Disk
    /// Access, though Dustbunny itself counts both as places macOS asks about.
    func testAppDataMacOSAsksAboutIsLeftOut() async throws {
        let guarded = SpaceMapScanner.asksFirst.filter { $0.hasPrefix("Library/Application Support/") }
        XCTAssertGreaterThan(guarded.count, 3)
        for folder in guarded { try h.put(folder + "/Profile/GPUCache/blob", bytes: 3_000_000) }
        try h.put("Library/Application Support/Example/GPUCache/blob", bytes: 3_000_000)
        let caches = await h.scan([Rules.rule("app-data-caches")!])
        XCTAssertEqual(caches.map(\.title), ["Example · GPUCache"])

        try h.put("Library/Cookies/com.example.gone.binarycookies", bytes: 20_000)
        // One in every other folder too: those are still looked in.
        let agent = ["Label": "com.example.gone", "Program": "/Applications/Gone.app/Contents/MacOS/Gone"]
        try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0)
            .write(to: h.put("Library/LaunchAgents/com.example.gone.plist"))
        try h.put("Library/Saved Application State/com.example.gone.savedState/blob")
        for folder in ["Application Support", "HTTPStorages", "WebKit", "Containers", "Group Containers", "Application Scripts"] {
            try h.put("Library/\(folder)/com.example.gone/blob")
        }
        func folders(fullDiskAccess: Bool) async -> Set<String> {
            let found = await h.scan([Rules.rule("orphans")!], fullDiskAccess: fullDiskAccess)
            return Set(found.map { "Library/" + $0.url.deletingLastPathComponent().lastPathComponent })
        }
        let with = await folders(fullDiskAccess: true), without = await folders(fullDiskAccess: false)
        XCTAssertEqual(with, AppTraces.orphanFolders)
        XCTAssertEqual(with.subtracting(without), ["Library/Containers", "Library/Group Containers", "Library/Cookies"])
    }

    func testWithoutFullDiskAccessSafariAndContainersAreLeftOut() async throws {
        try h.plantEveryRule()
        try h.put("Library/Containers/com.example.gone2/Data/blob")
        let found = await h.scan(fullDiskAccess: false)
        let safari = h.home.appendingPathComponent("Library/Safari").path
        let containers = h.home.appendingPathComponent("Library/Containers").path
        XCTAssertFalse(found.contains { PathGuard.isInside($0.url.path, safari) })
        XCTAssertFalse(found.contains { $0.ruleID == "orphans" && PathGuard.isInside($0.url.path, containers) })
        // With access, both are there.
        let all = await h.scan()
        XCTAssertTrue(all.contains { PathGuard.isInside($0.url.path, safari) })
        XCTAssertTrue(all.contains { $0.ruleID == "orphans" && PathGuard.isInside($0.url.path, containers) })
    }

    // A rule's folder that is a link (an Ollama models folder moved to another disk, say) is never offered:
    // moving the link frees nothing, and the size would be the target's.
    func testRuleFoldersThatAreLinksAreNeverOffered() async throws {
        let elsewhere = try h.put("elsewhere/blob", big: true, in: h.root).deletingLastPathComponent()
        var rules: [Rule] = []
        for rule in Rules.all {
            guard case .paths(let rels) = rule.kind else { continue }
            rules.append(rule)
            for rel in rels { try h.link(rel, to: elsewhere) }
        }
        XCTAssertGreaterThan(rules.count, 5)
        let found = await h.scan(rules)
        XCTAssertEqual(found.map(\.url.path), [])
    }

    // MARK: helpers

    struct Entry: Equatable {
        let size: Int64
        let modified: timespec
        let inode: UInt64
        let link: String?
        static func == (a: Entry, b: Entry) -> Bool {
            a.size == b.size && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
                && a.inode == b.inode && a.link == b.link
        }
    }

    /// Every item under `dir` (links not followed): size, modification time, file number, link target.
    func snapshot(_ dir: URL) throws -> [String: Entry] {
        var out: [String: Entry] = [:]
        let e = try XCTUnwrap(fm.enumerator(atPath: dir.path))
        while let rel = e.nextObject() as? String {
            let p = dir.appendingPathComponent(rel).path
            var st = stat()
            guard lstat(p, &st) == 0 else { continue }
            let isLink = (st.st_mode & S_IFMT) == S_IFLNK
            out[rel] = Entry(size: st.st_size, modified: st.st_mtimespec, inode: UInt64(st.st_ino),
                             link: isLink ? try fm.destinationOfSymbolicLink(atPath: p) : nil)
        }
        return out
    }
}
