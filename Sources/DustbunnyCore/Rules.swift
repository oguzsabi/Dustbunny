import Foundation

/// Where to look and how to judge what's found. Paths are relative to the home folder.
public struct Rule: Sendable, Identifiable {
    public enum Kind: Sendable {
        /// Every item inside this folder is its own finding.
        case children(String)
        /// Each of these paths, if it exists, is a finding.
        case paths([String])
        /// node_modules and build folders in project folders.
        case projectArtifacts
        /// Apps in the Applications folders not opened lately.
        case unusedApps
        /// Big files in personal folders.
        case largeFiles
        /// Cache folders (Cache, GPUCache, crx_cache…) inside app data in Library/Application Support.
        case appSupportCaches
        /// Old installed versions of a tool. Keeps the newest and whatever the tool currently points at.
        case oldVersions(ToolVersions)
        /// Things in Downloads not opened in a while.
        case oldDownloads
        /// Attachments Mail downloaded.
        case mailAttachments
        /// Library items left by apps that are no longer on this Mac.
        case orphans
        /// Settings files left by test runs (`TestSettings`), one find per name.
        case testSettings
        /// The Apple menu's Recent Items lists.
        case recentItems
        /// Browser files of one kind ("history", "cookies", "forms", "sessions").
        case browserData(String)
        /// Every item inside your own folder `<prefix><uid>` in the system's temporary folder (`/private/tmp`).
        /// The only place outside home a rule looks; `PathGuard` allows it through `Rules.tempFolders`.
        case userTemp(String)
        /// Chromium cache folders (Cache, GPUCache…) inside these app or browser-profile folders, each with the name
        /// its rows are titled by.
        case chromiumCaches([ChromiumFolder])
    }

    public struct ChromiumFolder: Sendable {
        /// Relative to home.
        public let path: String
        /// The tool it belongs to, for titles ("Chrome DevTools MCP › Default · GPUCache").
        public let name: String
        public init(_ path: String, name: String) {
            self.path = path
            self.name = name
        }
    }

    public struct ToolVersions: Sendable {
        /// Folder whose children are versions.
        public let folder: String
        /// Symlinks (relative to home) that point at the version in use.
        public let links: [String]
        /// A file holding the version name in use (like nvm's default alias).
        public let aliasFile: String?
        public init(folder: String, links: [String] = [], aliasFile: String? = nil) {
            self.folder = folder
            self.links = links
            self.aliasFile = aliasFile
        }
    }

    public let id: String
    public let title: String
    public let why: String
    public let symbol: String
    public let area: Area
    public let safety: Safety
    public let kind: Kind
    /// Apps that must be closed first. For `.children`, each child's own name is also used.
    public let owners: [String]
    public let minBytes: Int64
    /// For `.children`: names to leave out (prefix match).
    public let skipPrefixes: [String]
    /// For `.children`: names to leave out, in any letter case (another rule lists them). Stored lowercased.
    public let skipNames: Set<String>
    /// For `.children`: if set, only names starting with one of these.
    public let onlyPrefixes: [String]

    public init(id: String, title: String, why: String, symbol: String, area: Area, safety: Safety,
                kind: Kind, owners: [String] = [], minBytes: Int64 = 1_000_000, skipPrefixes: [String] = [],
                skipNames: Set<String> = [], onlyPrefixes: [String] = []) {
        self.id = id
        self.title = title
        self.why = why
        self.symbol = symbol
        self.area = area
        self.safety = safety
        self.kind = kind
        self.owners = owners
        self.minBytes = minBytes
        self.skipPrefixes = skipPrefixes
        self.skipNames = Set(skipNames.map { $0.lowercased() })
        self.onlyPrefixes = onlyPrefixes
    }

    /// The folders in home this rule lists or looks into by a fixed name, relative to home, for leaving the rule out
    /// when one is a link to a place macOS asks about (`ScheduledScan.quietRules`). None for rules that take their
    /// folders from the environment, never follow a link there, or aren't part of Smart Scan. An alias file
    /// (`ToolVersions.aliasFile`) isn't among them: it names others to read, so `quietRules` follows it.
    public var fixedFolders: [String] {
        switch kind {
        case .children(let folder): return [folder]
        // The path itself isn't followed when it's a link; the folders above it are.
        case .paths(let paths): return paths.map { ($0 as NSString).deletingLastPathComponent }
        case .oldVersions(let tool): return [tool.folder]
        case .chromiumCaches(let folders): return folders.map(\.path)
        case .appSupportCaches: return ["Library/Application Support"]
        // Without Full Disk Access, when this is asked, the scanner looks in no guarded one (`Scanner.orphans`).
        case .orphans: return AppTraces.orphanFolders.subtracting(SpaceMapScanner.asksFirst).sorted()
        case .testSettings: return [TestSettings.folder]
        case .projectArtifacts, .unusedApps, .userTemp, .largeFiles, .oldDownloads, .mailAttachments, .recentItems, .browserData:
            return []
        }
    }
}

public enum Rules {
    /// From this size a file is listed in Large Files.
    public static let largeFileBytes: Int64 = 50_000_000
    static let testBrowserFolders = ["ms-playwright", "Cypress", "puppeteer"]
    static let editorCacheFolders = ["CachedExtensionVSIXs", "Cache", "CachedData", "Code Cache", "GPUCache", "CachedProfilesData"]

    public static let all: [Rule] = [
        Rule(id: "app-caches", title: "App caches",
             why: "Files apps keep so they load faster. Each app makes them again when it needs them.",
             symbol: "shippingbox", area: .junk, safety: .safe, kind: .children("Library/Caches"),
             skipPrefixes: ["com.apple.", "CloudKit", "FamilyCircle", "GeoServices", "Dustbunny", "dev.dustbunny", "com.oguzsabitay.dustbunny"]
                 + testBrowserFolders,
             skipNames: ["claude-cli-nodejs"]),
        Rule(id: "logs", title: "Logs",
             why: "Records apps write about what they did. Nothing needs the old ones.",
             symbol: "doc.text", area: .junk, safety: .safe, kind: .children("Library/Logs"),
             minBytes: 500_000, skipNames: ["Claude"]),
        Rule(id: "dustbunny-usage-history", title: "Dustbunny usage history",
             why: "The last day of what Dustbunny's menu bar monitor recorded about each app's processor, memory, energy and network use. Recording starts a new file; turn it off in Settings.",
             symbol: "chart.xyaxis.line", area: .junk, safety: .review,
             kind: .children("Library/Application Support/Dustbunny/Usage History"),
             minBytes: 8192, onlyPrefixes: ["usage-"]),   // not a cleared file ("[]")

        Rule(id: "app-data-caches", title: "Caches inside app data",
             why: "Browser-style caches that Chrome, Discord, Teams, Slack and other apps keep next to their data. They fill up again as you use the app.",
             symbol: "square.stack.3d.down.right", area: .junk, safety: .safe, kind: .appSupportCaches),

        Rule(id: "derived-data", title: "Xcode build data",
             why: "Xcode's DerivedData. Xcode rebuilds it the next time you build a project.",
             symbol: "hammer", area: .developer, safety: .safe,
             kind: .children("Library/Developer/Xcode/DerivedData"), owners: ["com.apple.dt.Xcode"]),
        Rule(id: "simulator-caches", title: "Simulator caches",
             why: "Caches the iOS Simulator rebuilds on its own.",
             symbol: "iphone", area: .developer, safety: .safe,
             kind: .paths(["Library/Developer/CoreSimulator/Caches"]),
             owners: ["com.apple.iphonesimulator", "com.apple.dt.Xcode"]),
        Rule(id: "npm-cache", title: "npm download cache",
             why: "Copies of packages npm already downloaded. npm fetches them again when needed.",
             symbol: "arrow.down.circle", area: .developer, safety: .safe,
             kind: .paths([".npm/_cacache"])),
        Rule(id: "gradle-cache", title: "Gradle caches",
             why: "Downloaded build dependencies. Gradle fetches them again on the next build.",
             symbol: "arrow.down.circle", area: .developer, safety: .safe,
             kind: .paths([".gradle/caches"]), owners: ["com.google.android.studio"]),
        Rule(id: "vscode-caches", title: "VS Code caches",
             why: "Extension installers and caches. VS Code makes them again.",
             symbol: "chevron.left.forwardslash.chevron.right", area: .developer, safety: .safe,
             kind: .paths(editorCacheFolders.map { "Library/Application Support/Code/\($0)" }),
             owners: ["com.microsoft.VSCode"]),
        Rule(id: "cursor-caches", title: "Cursor caches",
             why: "Extension installers and caches. Cursor makes them again.",
             symbol: "chevron.left.forwardslash.chevron.right", area: .developer, safety: .safe,
             kind: .paths(editorCacheFolders.map { "Library/Application Support/Cursor/\($0)" }),
             owners: ["com.todesktop.230313mzl4w4u92", "Cursor"]),
        Rule(id: "test-browsers", title: "Test browsers",
             why: "Browsers that Playwright, Cypress or Puppeteer downloaded for tests. Your tests need them; they download again on the next install.",
             symbol: "globe", area: .developer, safety: .review,
             kind: .paths(testBrowserFolders.map { "Library/Caches/\($0)" } + [".cache/puppeteer"])),
        Rule(id: "device-support", title: "iPhone debug symbols",
             why: "Xcode copies these from every device you plug in. It copies them again when you reconnect a device.",
             symbol: "cable.connector", area: .developer, safety: .review,
             kind: .children("Library/Developer/Xcode/iOS DeviceSupport"), owners: ["com.apple.dt.Xcode"]),
        Rule(id: "xcode-archives", title: "Xcode archives",
             why: "Builds you archived for release. Keep the ones you still need crash reports for.",
             symbol: "archivebox", area: .developer, safety: .review,
             kind: .children("Library/Developer/Xcode/Archives"), owners: ["com.apple.dt.Xcode"]),

        Rule(id: "nvm-versions", title: "Old Node versions (nvm)",
             why: "Node versions nvm installed. Keeps your default and the newest one; nvm install brings any back.",
             symbol: "n.circle", area: .developer, safety: .review,
             kind: .oldVersions(.init(folder: ".nvm/versions/node", aliasFile: ".nvm/alias/default")), minBytes: 20_000_000),

        // AI tools, each split into temp files, caches and logs. Never their sessions, projects, history or settings
        // (~/.claude/projects, ~/.codex/sessions, Claude's vm_bundles): those are your work.
        Rule(id: "claude-code-temp", title: "Claude Code temp files",
             why: "Scratch files and task output Claude Code keeps for each project while it works. Running sessions use theirs, so finish them first.",
             symbol: "terminal", area: .aiClutter, safety: .review, kind: .userTemp("claude-"),
             owners: ["com.anthropic.claudefordesktop", "Claude"]),
        Rule(id: "claude-code-logs", title: "Claude Code logs",
             why: "Logs Claude Code writes about its MCP servers. Nothing reads the old ones.",
             symbol: "doc.text", area: .aiClutter, safety: .safe, kind: .paths(["Library/Caches/claude-cli-nodejs"]),
             owners: ["com.anthropic.claudefordesktop", "Claude"]),
        Rule(id: "claude-cli-versions", title: "Old Claude Code versions",
             why: "Earlier versions the Claude Code CLI kept after updating. The current one stays. A session still open in Terminal may run on an older one, so finish it first.",
             symbol: "terminal", area: .aiClutter, safety: .review,
             kind: .oldVersions(.init(folder: ".local/share/claude/versions", links: [".local/bin/claude"])),
             minBytes: 20_000_000),
        Rule(id: "claude-desktop-caches", title: "Claude caches",
             why: "Browser-style caches the Claude app keeps next to its data. They fill up again as you use it. Your chats, settings and its virtual machine stay.",
             symbol: "bubble.left.and.text.bubble.right", area: .aiClutter, safety: .safe,
             kind: .chromiumCaches([.init("Library/Application Support/Claude", name: "Claude")]),
             owners: ["com.anthropic.claudefordesktop", "Claude"]),
        Rule(id: "claude-desktop-logs", title: "Claude logs",
             why: "Records the Claude app writes about what it did. Nothing needs the old ones.",
             symbol: "doc.text", area: .aiClutter, safety: .safe, kind: .paths(["Library/Logs/Claude"]),
             owners: ["com.anthropic.claudefordesktop", "Claude"], minBytes: 500_000),
        Rule(id: "codex-caches", title: "Codex caches",
             why: "What Codex keeps about its app servers and tools. It fetches them again.",
             symbol: "terminal", area: .aiClutter, safety: .safe,
             kind: .paths([".codex/cache/codex_apps_server_info", ".codex/cache/codex_apps_tools"]),
             owners: ["Codex", "com.openai.codex"], minBytes: 100_000),
        Rule(id: "codex-runtime-leftovers", title: "Leftover Codex installs",
             why: "Half-finished install folders. An install under way uses one too. Codex runs from codex-primary-runtime, which stays.",
             symbol: "terminal", area: .aiClutter, safety: .review, kind: .children(".cache/codex-runtimes"),
             owners: ["Codex", "com.openai.codex"], onlyPrefixes: ["codex-runtime-install-"]),
        Rule(id: "cursor-agent-versions", title: "Old Cursor Agent versions",
             why: "Earlier versions the Cursor command-line agent kept after updating. The current one stays. A session still open in Terminal may run on an older one, so finish it first.",
             symbol: "terminal", area: .aiClutter, safety: .review,
             kind: .oldVersions(.init(folder: ".local/share/cursor-agent/versions",
                                      links: [".local/bin/cursor-agent", ".local/bin/agent"])),
             minBytes: 20_000_000),
        Rule(id: "opencode-logs", title: "opencode logs",
             why: "Records opencode writes about each run. Your sessions stay.",
             symbol: "doc.text", area: .aiClutter, safety: .safe, kind: .paths([".local/share/opencode/log"]),
             owners: ["opencode"]),
        Rule(id: "ai-browser-caches", title: "Caches of browsers AI tools drive",
             why: "Browser caches in the profiles Antigravity and the Chrome DevTools MCP server open. They fill up again on the next run. Quit Chrome first: these tools drive it.",
             symbol: "globe", area: .aiClutter, safety: .safe,
             kind: .chromiumCaches([.init(".gemini/antigravity-browser-profile", name: "Antigravity"),
                                    .init(".cache/chrome-devtools-mcp/chrome-profile", name: "Chrome DevTools MCP")]),
             owners: ["com.google.antigravity", "Antigravity", "com.google.Chrome", "Google Chrome",
                      "com.google.chrome.for.testing", "Google Chrome for Testing"]),
        Rule(id: "huggingface", title: "Hugging Face downloads",
             why: "Models and datasets Hugging Face tools downloaded. They download again when a script needs them. Your sign-in stays.",
             symbol: "face.smiling", area: .aiClutter, safety: .review,
             kind: .paths([".cache/huggingface/hub", ".cache/huggingface/datasets", ".cache/huggingface/xet"]),
             minBytes: 20_000_000),
        Rule(id: "torch-cache", title: "PyTorch models",
             why: "Model weights PyTorch downloaded. They download again when needed.",
             symbol: "flame", area: .aiClutter, safety: .review, kind: .paths([".cache/torch"]), minBytes: 20_000_000),
        Rule(id: "whisper-cache", title: "Whisper models",
             why: "Speech-to-text models Whisper downloaded. They download again when needed.",
             symbol: "waveform", area: .aiClutter, safety: .review, kind: .paths([".cache/whisper"]), minBytes: 20_000_000),
        Rule(id: "ollama-models", title: "Ollama models",
             why: "All the local AI models Ollama downloaded. ollama pull gets any back. Your Ollama keys stay.",
             symbol: "cpu", area: .aiClutter, safety: .review, kind: .paths([".ollama/models"]),
             owners: ["Ollama", "com.electron.ollama"], minBytes: 20_000_000),
        Rule(id: "lmstudio-models", title: "LM Studio models",
             why: "Local AI models LM Studio downloaded. Download them again from LM Studio.",
             symbol: "cpu", area: .aiClutter, safety: .review, kind: .paths([".lmstudio/models", ".cache/lm-studio/models"]),
             owners: ["LM Studio", "ai.elementlabs.lmstudio"], minBytes: 20_000_000),

        Rule(id: "orphans", title: "Left by removed apps",
             why: "Data from apps that are no longer on this Mac, as far as macOS knows. Command-line tools can keep data here too, so check the names.",
             symbol: "puzzlepiece.extension", area: .leftovers, safety: .review, kind: .orphans, minBytes: 0),

        Rule(id: "test-settings", title: "Left by test runs",
             why: "Settings files that automated tests seem to leave behind: at least \(TestSettings.fewest) with the same name and a random ID, untouched for a day, and no app here has that name. An app could name its files this way too, so check the names.",
             symbol: "testtube.2", area: .leftovers, safety: .review, kind: .testSettings, minBytes: 0),

        Rule(id: "project-artifacts", title: "Dependencies and build folders",
             why: "node_modules and build output in projects untouched for 30+ days, and caches like .next or .turbo in any project. Reinstall with npm install, swift build or cargo build.",
             symbol: "folder.badge.gearshape", area: .projects, safety: .review, kind: .projectArtifacts,
             minBytes: 20_000_000),

        Rule(id: "unused-apps", title: "Apps you don't open",
             why: "Not opened in 90+ days, going by Spotlight. Their settings stay behind, so reinstalling brings you back where you were.",
             symbol: "app.dashed", area: .apps, safety: .review, kind: .unusedApps, minBytes: 20_000_000),

        Rule(id: "old-downloads", title: "Old downloads",
             why: "Not opened in 3 months. Downloads are usually copies of something online, but check before you let go.",
             symbol: "arrow.down.circle", area: .downloads, safety: .review, kind: .oldDownloads, minBytes: 100_000),
        Rule(id: "mail-downloads", title: "Attachments you opened",
             why: "Copies Mail saved when you opened an attachment. The original stays in the email, but if you edited one and saved it, your changes live only here.",
             symbol: "paperclip", area: .mail, safety: .review,
             kind: .children("Library/Containers/com.apple.mail/Data/Library/Mail Downloads"),
             owners: ["com.apple.mail"], minBytes: 0),
        Rule(id: "mail-attachments", title: "Downloaded attachments",
             why: "Attachments Mail keeps on this Mac. With iCloud, Gmail, Exchange or IMAP accounts they stay on the server and Mail fetches them again. With a POP account they may be the only copy, so leave those.",
             symbol: "paperclip", area: .mail, safety: .review, kind: .mailAttachments, owners: ["com.apple.mail"]),

        Rule(id: "browser-history", title: "Browsing history",
             why: "The sites you visited and what you downloaded, as your browsers remember them. Bookmarks and passwords stay.",
             symbol: "clock", area: .privacy, safety: .review, kind: .browserData("history"), minBytes: 0),
        Rule(id: "browser-cookies", title: "Cookies",
             why: "Small files websites keep to remember you. Removing them signs you out of websites.",
             symbol: "birthday.cake", area: .privacy, safety: .review, kind: .browserData("cookies"), minBytes: 0),
        Rule(id: "browser-forms", title: "Form history",
             why: "Things you typed into forms, which browsers suggest again. In Chrome, Edge, Brave and Arc the same file holds saved addresses and cards and the search engines you added, so those go too. Passwords stay.",
             symbol: "character.cursor.ibeam", area: .privacy, safety: .review, kind: .browserData("forms"), minBytes: 0),

        Rule(id: "browser-sessions", title: "Tabs from last time",
             why: "The windows and tabs your browsers had open, so they can open them again. Without them a browser starts with a new window. Safari's stay.",
             symbol: "square.on.square", area: .privacy, safety: .review, kind: .browserData("sessions"), minBytes: 0),
        Rule(id: "recent-items", title: "Recent items",
             why: "The apps, documents and servers in the Apple menu's Recent Items. Only the lists go, never what's in them.",
             symbol: "clock.arrow.circlepath", area: .privacy, safety: .review, kind: .recentItems, minBytes: 0),

        Rule(id: "large-files", title: "Large files",
             why: "Files over \(Bytes.format(largeFileBytes)), installers in Downloads, and installers of apps you already have. Check each one: this may be the only copy.",
             symbol: "doc.zipper", area: .largeFiles, safety: .review, kind: .largeFiles, minBytes: largeFileBytes),
    ]

    public static func rule(_ id: String) -> Rule? { all.first { $0.id == id } }

    /// The system's temporary folder, where `.userTemp` rules look.
    public static let systemTemp = URL(fileURLWithPath: "/private/tmp")

    /// Your own folder in `tempRoot` that a `.userTemp` rule names.
    public static func userTempFolder(_ prefix: String, in tempRoot: URL) -> URL {
        tempRoot.appendingPathComponent("\(prefix)\(getuid())")
    }

    /// Every folder outside home the rules look in, for `PathGuard`.
    public static func tempFolders(in tempRoot: URL = systemTemp) -> [URL] {
        all.compactMap { if case .userTemp(let prefix) = $0.kind { return userTempFolder(prefix, in: tempRoot) } else { return nil } }
    }
}
