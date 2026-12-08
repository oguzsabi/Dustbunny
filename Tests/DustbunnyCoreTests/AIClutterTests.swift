import XCTest
@testable import DustbunnyCore

/// Phase 11: AI tools' temp files, caches and logs. Fake home and fake temp folder only.
final class AIClutterTests: XCTestCase {
    var h: FakeHome!
    let fm = FileManager.default

    override func setUpWithError() throws { h = try FakeHome() }
    override func tearDownWithError() throws {
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.claudeTemp.path)
        h.remove()
    }

    func scan(_ ids: String...) async -> [Finding] { await h.scan(ids.map { Rules.rule($0)! }) }

    // MARK: Claude Code temp files

    func testClaudeCodeTempListsEachItemToCheckFirst() async throws {
        let homeName = h.home.path.replacingOccurrences(of: "/", with: "-")
        try h.put("\(homeName)-www-site/tasks/out.txt", in: h.claudeTemp)
        try h.put("\(homeName)/tasks/out.txt", in: h.claudeTemp)
        try h.put("s/scratch/notes.md", in: h.claudeTemp)
        try h.put("tiny/out.txt", bytes: 10, in: h.claudeTemp)                 // under 1 MB: not worth a row
        try fm.createSymbolicLink(at: h.claudeTemp.appendingPathComponent("link"), withDestinationURL: h.home)
        let found = await scan("claude-code-temp")
        XCTAssertEqual(Set(found.map(\.title)), ["www-site", "Home folder", "s"])
        XCTAssertTrue(found.allSatisfy { $0.safety == .review && $0.area == .aiClutter })
        XCTAssertTrue(found.allSatisfy { $0.ownerHints == ["com.anthropic.claudefordesktop", "Claude"] })
        for f in found { XCTAssertNoThrow(try h.pathGuard.check(f.url), f.url.path) }
    }

    // In /private/tmp anyone can make a folder first. One that isn't a private folder of yours is never looked in.
    func testATempFolderThatIsntOnlyYoursIsNotLookedIn() async throws {
        try h.put("a/out.txt", in: h.claudeTemp)
        try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: h.claudeTemp.path)
        let open = await scan("claude-code-temp")
        XCTAssertEqual(open.map(\.title), [])
        try h.put("b/out.txt", in: h.tmp.appendingPathComponent("claude-0"))   // another account's
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.claudeTemp.path)
        let mine = await scan("claude-code-temp")
        XCTAssertEqual(mine.map(\.title), ["a"])
    }

    func testTheGuardGetsTheSameTempFolderTheRuleLooksIn() {
        XCTAssertEqual(Rules.tempFolders(in: h.tmp), [h.claudeTemp])
        XCTAssertEqual(Rules.tempFolders().map(\.path), ["/private/tmp/claude-\(getuid())"])
    }

    // MARK: Claude app

    func testClaudesCachesAreAIClutterAndItsDataStays() async throws {
        try h.put("Library/Application Support/Claude/Cache/data_0")
        try h.put("Library/Application Support/Claude/Local Storage/leveldb/000003.log")
        try h.put("Library/Application Support/Claude/Partitions/preview/Code Cache/js/a")
        try h.put("Library/Application Support/Claude/vm_bundles/claudevm.bundle/Cache/a")       // inside the VM
        // Cache-named folders in Claude's own folders, not Chromium's: sessions, workspaces, a VM folder.
        try h.put("Library/Application Support/Claude/claude-code-sessions/x/Cache/a")
        try h.put("Library/Application Support/Claude/scratch-workspaces/p/GPUCache/a")
        try h.put("Library/Application Support/Claude/vm_bundles/vm/Code Cache/a")
        try h.put("Library/Application Support/Claude/local-agent-mode-sessions/s/Cache/a")
        let found = await h.scan()
        let claude = found.filter { $0.url.path.contains("/Application Support/Claude/") }
        XCTAssertEqual(Set(claude.map(\.ruleID)), ["claude-desktop-caches"], "never also under app-data-caches")
        XCTAssertEqual(Set(claude.map(\.title)), ["Claude · Cache", "Claude › Partitions › preview · Code Cache"])
        XCTAssertTrue(claude.allSatisfy { $0.safety == .safe })
        for folder in ["vm_bundles", "sessions", "workspaces"] {
            XCTAssertFalse(found.contains { $0.url.path.contains(folder) }, folder)
        }
        XCTAssertTrue(claude.allSatisfy { $0.ownerHints == ["com.anthropic.claudefordesktop", "Claude"] })
    }

    // Each path is listed once, by its AI rule, not also by the general Logs and App caches rules.
    func testClaudeLogsAreListedOnce() async throws {
        try h.put("Library/Logs/Claude/main.log")
        try h.put("Library/Logs/com.example.app/log.txt")
        try h.put("Library/Logs/ClaudeHelper/log.txt")                         // not the Claude app's: Logs keeps it
        try h.put("Library/Caches/claude-cli-nodejs/-Users-me/mcp-logs-x/log.txt")
        try h.put("Library/Caches/claude-cli-nodejs2/blob")
        try h.put("Library/Caches/com.example.Big/blob")
        let found = await h.scan()
        XCTAssertEqual(found.filter { $0.url.lastPathComponent == "ClaudeHelper" }.map(\.ruleID), ["logs"])
        XCTAssertEqual(found.filter { $0.url.lastPathComponent == "claude-cli-nodejs2" }.map(\.ruleID), ["app-caches"])
        XCTAssertEqual(found.filter { $0.url.lastPathComponent == "Claude" }.map(\.ruleID), ["claude-desktop-logs"])
        XCTAssertEqual(found.filter { $0.url.lastPathComponent == "claude-cli-nodejs" }.map(\.ruleID), ["claude-code-logs"])
        // An open Claude app locks all of them, as App caches did through the folder's name.
        let claude = [RunningApp(bundleID: "com.anthropic.claudefordesktop", name: "Claude")]
        for f in found where f.url.path.lowercased().contains("claude") && f.url.lastPathComponent != "ClaudeHelper"
            && f.url.lastPathComponent != "claude-cli-nodejs2" {
            XCTAssertEqual(RunningAppMatcher.blockingApp(for: f.ownerHints, running: claude), "Claude", f.url.path)
        }
        XCTAssertTrue(found.contains { $0.ruleID == "logs" && $0.url.lastPathComponent == "com.example.app" })
        XCTAssertTrue(found.contains { $0.ruleID == "app-caches" && $0.url.lastPathComponent == "com.example.Big" })
    }

    // Smart Scan totals add up its areas. (Large Files and Downloads, opened on their own, may share an installer.)
    func testNoPathIsListedTwiceInSmartScan() async throws {
        try h.plantEveryRule()
        let found = await h.scan().filter(\.area.inSmartScan)
        let paths = found.map(\.url.path)
        XCTAssertEqual(paths.count, Set(paths).count, Dictionary(grouping: found, by: \.url.path).filter { $0.value.count > 1 }.description)
    }

    // MARK: other tools

    func testBrowserProfilesOfAIToolsGiveOnlyTheirCaches() async throws {
        try h.put(".cache/chrome-devtools-mcp/chrome-profile/Default/GPUCache/a")
        try h.put(".cache/chrome-devtools-mcp/chrome-profile/Default/Cookies")
        try h.put(".gemini/antigravity-browser-profile/Default/Code Cache/js/a")
        try h.put(".gemini/antigravity-browser-profile/Default/History")
        let found = await scan("ai-browser-caches")
        XCTAssertEqual(Set(found.map(\.title)), ["chrome-profile › Default · GPUCache",
                                                 "antigravity-browser-profile › Default · Code Cache"])
        // These tools drive Chrome, so an open Chrome (or Chrome for Testing) blocks them; the profile's folder name
        // is no app's and isn't used.
        for f in found {
            XCTAssertFalse(f.ownerHints.contains { $0.contains("profile") }, "\(f.ownerHints)")
            XCTAssertEqual(RunningAppMatcher.blockingApp(for: f.ownerHints,
                                                         running: [RunningApp(bundleID: "com.google.Chrome", name: "Google Chrome")]),
                           "Google Chrome")
            XCTAssertNotNil(RunningAppMatcher.blockingApp(for: f.ownerHints,
                running: [RunningApp(bundleID: "com.google.chrome.for.testing", name: "Google Chrome for Testing")]))
            XCTAssertNil(RunningAppMatcher.blockingApp(for: f.ownerHints, running: [RunningApp(bundleID: "com.apple.Safari", name: "Safari")]))
        }
    }

    func testAProfileFolderThatIsALinkIsNotLookedIn() async throws {
        let elsewhere = try h.put("elsewhere/Default/GPUCache/a", in: h.root).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        try h.link(".cache/chrome-devtools-mcp/chrome-profile", to: elsewhere)
        let found = await scan("ai-browser-caches")
        XCTAssertEqual(found.map(\.url.path), [])
    }

    func testOldCursorAgentVersionsKeepTheLinkedAndNewest() async throws {
        let versions = ".local/share/cursor-agent/versions"
        for v in ["2026.01.01-aaa", "2026.02.01-bbb", "2026.03.01-ccc"] { try h.put("\(versions)/\(v)/cursor-agent", big: true) }
        try h.link(".local/bin/cursor-agent", to: h.home.appendingPathComponent("\(versions)/2026.01.01-aaa/cursor-agent"))
        let found = await scan("cursor-agent-versions")
        XCTAssertEqual(found.map(\.title), ["2026.02.01-bbb"])
    }

    func testCodexKeepsItsSessionsAndOpencodeItsStorage() async throws {
        try h.put(".codex/cache/codex_apps_tools/tools.json")
        try h.put(".codex/cache/remote_plugin_catalog/x.json")
        try h.put(".codex/sessions/2026/01/01/rollout.jsonl")
        try h.put(".local/share/opencode/log/run.log")
        try h.put(".local/share/opencode/storage/session/x.json")
        let found = await scan("codex-caches", "opencode-logs")
        XCTAssertEqual(Set(found.map(\.url.path)), [h.home.appendingPathComponent(".codex/cache/codex_apps_tools").path,
                                                    h.home.appendingPathComponent(".local/share/opencode/log").path])
    }
}
