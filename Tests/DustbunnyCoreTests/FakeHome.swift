import Foundation
@testable import DustbunnyCore

/// A fake home folder, Applications folder and Trash in a temporary folder, with one example of what each rule in
/// `Rules.all` looks for (`plantEveryRule`) and things no rule may ever offer (`plantPrivate`).
/// Big files are clones of one file, so on APFS they take almost no disk space or time (as scripts/demo-home.sh does).
struct FakeHome {
    let root: URL
    let home: URL
    let apps: URL
    let trash: URL
    /// Stands in for `/private/tmp`. `claudeTemp` in it is yours, private, like the one Claude Code makes.
    let tmp: URL
    var claudeTemp: URL { tmp.appendingPathComponent("claude-\(getuid())") }
    /// A year ahead, so everything planted counts as old, idle or unused, without changing file dates.
    let now = Date().addingTimeInterval(400 * 86_400)
    private let big: URL
    private let fm = FileManager.default

    /// Big enough for every rule's lower limit except Large Files' 50 MB (its installer limit, 20 MB, is used).
    static let bigBytes = 25_000_000

    init() throws {
        root = fm.temporaryDirectory.appendingPathComponent("dustbunny-fakehome-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        apps = root.appendingPathComponent("Applications")
        trash = root.appendingPathComponent("FakeTrash")
        tmp = root.appendingPathComponent("tmp")
        big = root.appendingPathComponent("big.bin")
        for d in [home, apps, trash, tmp] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        try fm.createDirectory(at: claudeTemp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data(count: FakeHome.bigBytes).write(to: big)
    }

    func remove() { try? fm.removeItem(at: root) }

    /// A file of `bytes` at `rel` in the home folder (or `base`). `big` makes it a clone of the 25 MB file.
    @discardableResult
    func put(_ rel: String, bytes: Int = 2_000_000, big isBig: Bool = false, in base: URL? = nil) throws -> URL {
        let u = (base ?? home).appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        if isBig { try fm.copyItem(at: big, to: u) } else { try Data(count: bytes).write(to: u) }
        return u
    }

    /// A settings file in Library/Preferences, last changed `days` before `now`.
    @discardableResult
    func putSettings(_ name: String, days: Double = 30) throws -> URL {
        let u = try put("Library/Preferences/\(name)", bytes: 42)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-days * 86400)], ofItemAtPath: u.path)
        return u
    }

    /// A symlink at `rel` in the home folder pointing at `target`.
    func link(_ rel: String, to target: URL) throws {
        let u = home.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: u, withDestinationURL: target)
    }

    @discardableResult
    func makeApp(_ name: String, id: String, big isBig: Bool = false) throws -> URL {
        let app = apps.appendingPathComponent("\(name).app")
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundleExecutable": name,
                                    "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "1.0"]
        try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        try put("Contents/MacOS/\(name)", bytes: 1000, big: isBig, in: app)
        return app
    }

    func env(fullDiskAccess: Bool = true) -> ScanEnvironment {
        var e = ScanEnvironment(home: home, applicationFolders: [apps], projectRoots: [home.appendingPathComponent("www")], now: now)
        e.fullDiskAccess = fullDiskAccess
        e.tempRoot = tmp
        return e
    }

    var pathGuard: PathGuard { PathGuard(home: home, applicationFolders: [apps], tempFolders: [claudeTemp]) }

    func scan(_ rules: [Rule] = Rules.all, fullDiskAccess: Bool = true) async -> [Finding] {
        await Scanner(env: env(fullDiskAccess: fullDiskAccess)).scan(rules)
    }

    /// One example for every rule. `RulesSafetyTests.testEveryRuleFindsItsExample` fails when a rule is added
    /// without one here.
    func plantEveryRule() throws {
        // System Junk
        try put("Library/Caches/com.example.Big/blob")
        try put("Library/Logs/com.example.app/log.txt")
        try put("Library/Application Support/Dustbunny/Usage History/usage-1765000000.json", bytes: 20_000)
        try put("Library/Application Support/discord/Cache/data_0")
        try put("Library/Application Support/discord/Local Storage/leveldb", bytes: 10)
        // Developer Junk
        try put("Library/Developer/Xcode/DerivedData/Proj-abc/Build/blob")
        try put("Library/Developer/CoreSimulator/Caches/dyld/blob")
        try put(".npm/_cacache/content/blob")
        try put(".gradle/caches/modules/blob")
        try put("Library/Application Support/Code/CachedExtensionVSIXs/ext.vsix")
        try put("Library/Application Support/Cursor/CachedData/blob")
        try put("Library/Caches/ms-playwright/chromium-1/blob")
        try put("Library/Developer/Xcode/iOS DeviceSupport/iPhone16,1 18.2/Symbols/blob")
        try put("Library/Developer/Xcode/Archives/2026-01-01/App.xcarchive/blob")
        try put(".nvm/versions/node/v18.0.0/bin/node", big: true)
        try put(".nvm/versions/node/v20.0.0/bin/node", big: true)
        try put(".nvm/alias/default", bytes: 0)
        try "v20".write(to: home.appendingPathComponent(".nvm/alias/default"), atomically: true, encoding: .utf8)
        // AI Clutter
        try put("-Users-me-www-site/tasks/out.txt", in: claudeTemp)
        try put("Library/Caches/claude-cli-nodejs/-Users-me-www-site/mcp-logs-x/log.txt")
        try put(".local/share/claude/versions/1.0.0", big: true)
        try put(".local/share/claude/versions/2.0.0", big: true)
        try link(".local/bin/claude", to: home.appendingPathComponent(".local/share/claude/versions/2.0.0"))
        try put("Library/Application Support/Claude/Cache/data_0")
        try put("Library/Application Support/Claude/Code Cache/js/blob")
        try put("Library/Logs/Claude/main.log")
        try put(".codex/cache/codex_apps_tools/tools.json")
        try put(".cache/codex-runtimes/codex-runtime-install-abc/blob")
        try put(".local/share/cursor-agent/versions/2026.01.01-aaa/cursor-agent", big: true)
        try put(".local/share/cursor-agent/versions/2026.02.01-bbb/cursor-agent", big: true)
        try link(".local/bin/cursor-agent", to: home.appendingPathComponent(".local/share/cursor-agent/versions/2026.02.01-bbb/cursor-agent"))
        try put(".local/share/opencode/log/2026-01-01.log")
        try put(".cache/chrome-devtools-mcp/chrome-profile/Default/GPUCache/data_0")
        try put(".cache/huggingface/hub/models--x/blob", big: true)
        try put(".cache/torch/hub/blob", big: true)
        try put(".cache/whisper/base.pt", big: true)
        try put(".ollama/models/blobs/sha256-x", big: true)
        try put(".lmstudio/models/x/model.gguf", big: true)
        // Leftovers, Old Projects, Unused Apps
        try put("Library/Application Support/com.example.gone/data")
        for _ in 0..<3 { try putSettings("SampleTests-\(UUID().uuidString).plist") }
        try put("www/site/package.json", bytes: 10)
        try put("www/site/node_modules/pkg/blob", big: true)
        try makeApp("Unused", id: "com.example.unused", big: true)
        // Downloads, Mail, Large Files
        try put("Downloads/old.zip")
        try put("Downloads/Setup.dmg", big: true)
        try put("Library/Containers/com.apple.mail/Data/Library/Mail Downloads/ABC/file.zip")
        try put("Library/Mail/V10/ACC/INBOX.mbox/UUID/Data/Attachments/1/2/report.pdf")
        // Privacy
        for f in ["History", "Cookies", "Web Data"] { try put("Library/Application Support/Google/Chrome/Default/\(f)", bytes: 100) }
        for f in ["cookies.sqlite", "formhistory.sqlite"] { try put("Library/Application Support/Firefox/Profiles/abc.default/\(f)", bytes: 100) }
        try put("Library/Safari/History.db", bytes: 100)
        try put("Library/Application Support/Google/Chrome/Default/Sessions/Tabs_1", bytes: 100)
        try put("Library/Application Support/Firefox/Profiles/abc.default/sessionstore.jsonlz4", bytes: 100)
        try put("Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.RecentDocuments.sfl3", bytes: 100)
        try put("Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies", bytes: 100)
    }

    /// Things no rule may offer, next to what the rules look for. Paths relative to home.
    static let privateFiles = [
        "Documents/report.pdf", "Desktop/notes.txt", ".ssh/id_ed25519", "Library/Keychains/login.keychain-db",
        "Library/Preferences/com.example.app.plist",
        "Library/Preferences/com.example.app.Flags-1B4E28BA-2FA1-41D2-883F-0016D3CCA427.plist",
        "Library/Preferences/ByHost/SampleTests-1B4E28BA-2FA1-41D2-883F-0016D3CCA427.plist",
        "Library/Mail/V10/ACC/INBOX.mbox/UUID/Data/Messages/1.emlx",
        "Library/Application Support/Google/Chrome/Default/Bookmarks",
        "Library/Application Support/Google/Chrome/Default/Login Data",
        "Library/Application Support/Firefox/Profiles/abc.default/places.sqlite",
        "Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.FavoriteItems.sfl3",
        "Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.FavoriteVolumes.sfl3",
        "Library/Safari/LastSession.plist", "Library/Safari/Bookmarks.plist", "Library/Mobile Documents/com~apple~CloudDocs/file.txt",
        "Library/Group Containers/group.com.apple.notes/NoteStore.sqlite",
        "Library/Caches/com.apple.Safari/blob", "Library/Caches/com.oguzsabitay.dustbunny/blob",
        "Library/Application Support/Dustbunny/history.json",
        "Library/Application Support/Dustbunny/Cache/blob",
        "Library/Application Support/com.oguzsabitay.dustbunny/blob",
        "Pictures/Photos Library.photoslibrary/database/blob",
        // AI tools: what you made with them, and what they need to run.
        "Library/Application Support/Claude/vm_bundles/claudevm.bundle/rootfs.img",
        "Library/Application Support/Claude/claude-code-sessions/abc/session.json",
        "Library/Application Support/Claude/Local Storage/leveldb/000003.log",
        "Library/Application Support/Claude/IndexedDB/https_claude.ai_0.indexeddb.leveldb/000003.log",
        "Library/Application Support/Claude/claude_desktop_config.json",
        ".claude/projects/-Users-me-www-site/session.jsonl", ".claude/settings.json", ".claude/history.jsonl",
        ".claude/file-history/abc/1", ".claude/shell-snapshots/snapshot-zsh.sh",
        ".codex/sessions/2026/01/01/rollout.jsonl", ".codex/auth.json", ".gemini/antigravity/brain/x.md",
        ".gemini/oauth_creds.json", ".local/share/opencode/storage/session/x.json",
        ".local/share/cursor-agent/versions/2026.02.01-bbb/index.js",
    ]

    func plantPrivate() throws {
        for rel in FakeHome.privateFiles { try put(rel) }
        try makeApp("Dustbunny", id: "com.oguzsabitay.dustbunny", big: true)
    }
}
