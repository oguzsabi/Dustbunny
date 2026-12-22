# CleanMyMac reference

What CleanMyMac does, how it does it as far as we could see, and where Dustbunny stands on each feature. Use it as the feature reference when building Dustbunny.

- **Studied:** CleanMyMac 5.7.5, Setapp build `50705.0.2612011637` (bundle `com.macpaw.CleanMyMac-setapp`), on 2026-12-05.
- **Method:** reading the app bundle without running it: its module list, English UI text, readable strings in each binary (paths, commands, SQL, class names), the privileged helper, the login-item apps, and its files under `~/Library`. Nothing was decrypted or patched.
- **Raw material:** `../../cleanmymac-research/` (outside this repo, not for publishing). `strings/` holds the English UI text per module and `filt/` the readable binary strings per module.
- **Runtime pass:** done on 2026-12-05. Every module was scanned and its review screens and Settings were read, but nothing was cleaned, removed or run. Findings are under "Seen at runtime" in each section. Full notes are in `../../cleanmymac-research/runtime-notes.md`.

## How sure each "how" is

| Mark | Meaning |
|---|---|
| **seen** | The path, command, SQL or class name is in the binary as written. |
| **inferred** | Follows from names and UI text, but the exact mechanism is not in the binary. |
| **unknown** | We could not tell. |
| **runtime** | Seen in the running app on this Mac (macOS 27). The UI shows names and sizes but no paths, so a path marked runtime was matched by size with `du` or `mdfind`. |

**Defaults seen at runtime:** a module's own review list opens with nothing ticked. Smart Care's review opens with the recommended set ticked (see section 2). Each category has a "Select: None" menu with Smartly, Select All and Deselect All. The big overview buttons (Clean, Run Tasks, Remove) probably act on the recommended set without opening the review; they were never pressed. A sparkle icon on a row marks a "smart insight", probably AI-generated through the network (inferred from the name).

Swift stores strings of 15 bytes or less inside the code, so `strings` misses short paths and arguments. A missing literal does not mean the app doesn't use it.

The real path rules (which cache folders, which logs, which app leftovers) live in an encrypted knowledge base, `Resources/info.cmmkb` (292 KB). The code refers to it as `CachesKnowledgeBase` and `LogsKnowledgeBase`. We write our own rules instead of reading theirs.

---

## 1. How the app is built

| Part | What it is |
|---|---|
| Main app | `CleanMyMac_5_Setapp`, about 150 frameworks, one per module (`JunkCleanupModule`, `SystemJunkScanning`, …). |
| Menu app | `Contents/Library/LoginItems/CleanMyMac_5_Setapp_Menu.app`: the menu bar item. |
| Health Monitor | `Contents/Library/LoginItems/CleanMyMac_5_Setapp_HealthMonitor.app`: a background login item that samples sensors, watches the Trash, drives, hung apps and malware, and posts notifications. Keeps `Issues.db` and `IssueIgnoreList.db` (SQLite). |
| Privileged helper | `com.macpaw.CleanMyMac-setapp.Agent`, installed as a LaunchDaemon at `/Library/PrivilegedHelperTools/` (SMJobBless style). It accepts only the main app, Menu and Health Monitor, checked by code signature and Team ID. All root work goes through it. |
| Finder extension | Adds an "Uninstall with CleanMyMac" item to Finder's context menu. |
| App Intents / Eney extensions | Shortcuts/Siri actions and the hook for MacPaw's AI assistant "Eney". |
| Knowledge base | `info.cmmkb` (encrypted rules) and `userInfo.cmmkb`. |
| Data | `~/Library/Group Containers/S8EX82NJP6.com.macpaw.CleanMyMac-setapp` (blocked without Full Disk Access; probably the history and stats databases), `~/Library/Application Support/CleanMyMac_5_Setapp*`, `~/Library/Preferences/com.macpaw.CleanMyMac-setapp*.plist`. |

Permissions it asks for: Full Disk Access (most features), Home and Applications folder access, Photos (similar images in the Photos library), Accessibility (Screen Cleaning Mode locks the keyboard), Location (Wi-Fi name and security rating), Bluetooth (device batteries), Automation, and admin rights for the helper.

---

## 2. Smart Care (one-button scan)

One scan across modules, then one "Run" button. Settings choose which modules take part.

| Part of Smart Care | Comes from |
|---|---|
| Cleanup | System Junk (section 3) |
| Protection | Malware scan (Moonlock) |
| Performance | Recommended maintenance tasks, login items to review |
| Applications | Vital updates |
| My Clutter | Large files, duplicate downloads |

Only one scan runs at a time across the app. Starting a module scan during Smart Care asks to abort one of them. After the run it shows a log per item: removed, failed, skipped, with the error.

**Seen at runtime:**
- Settings > Scanning confirms the modules Smart Care includes: Cleanup, Protection, Performance, Applications and My Clutter, all turned on here. Each module can be expanded down to its categories.
- **Smart Care scan (about 6 minutes, scan only):**
  - The overview shows one card per module: Cleanup "10.9 GB of junk", Protection "No threats", Performance "2 tasks", Applications "No vital updates" and My Clutter "No duplicate downloads". The Cleanup and Performance cards carry a ticked checkbox, and one Run button acts on all of them.
  - **The Cleanup review comes pre-ticked: 961 items, 10.9 GB.** That is every User Cache folder, every System Cache item (here `com.apple.coresymbolicationd` 3.3 GB, `com.apple.iconservices.store` 491 MB and `com.apple.InferenceProviderService`), Language Files, System Logs and User Logs.
  - **Never pre-ticked:** Xcode Junk (its menu reads "Smartly", but the 19 GB simulator runtime stays unticked), Universal Binaries ("None") and Document Versions.
  - This is CleanMyMac's "safe set": caches, unused languages and logs. The module's own "System Junk 7.1 GB" Clean card adds up to the same set.

**Dustbunny:** has Smart Scan on Home (junk, developer, AI, apps). It has no single Run button with a per-item log across all modules.

---

## 3. Cleanup

### 3.1 System Junk

Each row below is a scan task. The names come from the identifiers in `SystemJunkScanning` and the UI text.

| Category | What it finds | How (mark) |
|---|---|---|
| User cache files | `~/Library/Caches/*` per app | KB rules (seen: `UserCachesCompoundTask`) |
| Sandboxed app caches | `~/Library/Containers/*/Data/Library/Caches` | seen: `Data/Library/Caches`, `SandboxContainersCache` |
| Darwin user cache | `/var/folders/…/C` (the `getconf DARWIN_USER_CACHE_DIR` folder) | seen: `DarwinUserCachesScanTask`, `/var/folders` in helper |
| System cache files | `/Library/Caches`, root-owned caches, removed through the helper | seen: `SystemCachesScanTask`, `/Library/Caches` |
| App-specific caches with fixed paths | Spotify `PersistentCache/Storage` (reads `prefs` for a custom location), Telegram `tdata/user_data` and `postbox/media`, WeChat, QQ Music, Tencent Video, Youku, Photos Desktop cache, Adobe Premiere/Common Media Cache Files | seen: each path is in the binary (`HardcodedPathCache`) |
| Electron app caches | Finds Electron apps by `Contents/Frameworks/Electron Framework.framework`, then cleans their cache folders in Application Support | seen: `ElectronAppsCache` + the framework path |
| Dropbox cache | Finds the Dropbox folder from `~/.dropbox/info.json`, then its cache folder | seen: `DropboxCache`, `.dropbox/info.json`; cache folder name inferred |
| Gradle cache | `~/.gradle/caches` | seen |
| App Store downloads cache | App Store's leftover download folder | seen: `AppStoreDownloadsCache` |
| CoreSymbolication cache | `/System/Library/Caches/com.apple.coresymbolicationd` | seen |
| Documentation cache | Xcode and system documentation caches | seen: `DocumentationCache` |
| System Migration cache | `/Library/SystemMigration/History/Migration-*` | seen |
| User logs | `~/Library/Logs`, sandboxed apps' `Data/Library/Logs` | seen |
| System logs | `/Library/Logs`, `/var/log` (`system.log.N.gz`, `wifi.log.N.bz2`, `install.log`, `fsck_apfs.log`, `fsck_hfs.log`, `daily/weekly/monthly.out`), `/var/log/asl` (stops and restarts `syslogd`/`aslmanager` to empty it), `/private/var/log/DiagnosticMessages`, and the unified log stores `/private/var/db/diagnostics` and `/var/db/uuidtext` | seen |
| Apple / diagnostic / quarantine logs | `DiagnosticReports`, Apple's own logs, and the download-quarantine history (`LSQuarantineEvent` table in `~/Library/Preferences/com.apple.LaunchServices.QuarantineEventsV2`) | seen |
| Language files | `.lproj` folders inside apps for languages you don't use; checks `.strings`/`.stringsdict`; skips some apps on error | seen: `ApplicationLanguages`, `languagesForApplicationAtPath` |
| Universal binaries | Strips the CPU slice the Mac doesn't need from fat Mach-O binaries (keeps arm64 on Apple silicon). Reads `fat_arch`, writes a thinned copy, keeps owner and mode, refuses hard-linked or setuid files. Done by the app or by the helper for root-owned apps. | seen: the helper's fat-file reader and "remove thin" errors. **Risk:** breaks code signatures; CleanMyMac re-signing is not visible. |
| Broken preferences | `.plist` files in `~/Library/Preferences` that fail to parse | seen: `BrokenPreferences`, "Failed to read pref file" |
| Broken login items / launch agents / startup items | Login items and LaunchAgents whose program no longer exists | seen: `BrokenLoginItems`, `BrokenLaunchdAgents`, `BrokenStartupItems` |
| Document versions | Old saved versions of documents from iWork, Sketch and other autosaving apps (UTIs listed for Keynote, Numbers, Pages, Sketch) | seen: UTIs; inferred: through `NSFileVersion`, stored in `/.DocumentRevisions-V100` |
| Deleted users | Home folders left in `/Users/Deleted Users` after removing an account | seen |
| iOS device backups | `~/Library/Application Support/MobileSync/Backup/*`; reads `Info.plist`/`Status.plist`/`Manifest.plist` for device name, product type and last backup date; flags broken backups; warns before removing a device's newest backup | seen |
| iOS device logs | Logs synced from iPhones (`iOS Device Logs`) | seen |
| Xcode junk | DerivedData, Archives, module caches (`ModuleCache.noindex`, `SymbolCache.noindex`, `org.llvm.clang.*`), iOS/watchOS/tvOS/macOS DeviceSupport, CoreSimulator caches, device logs, unavailable simulators, downloaded simulator runtimes (`xcrun simctl runtime list -j`, removed with `simctl`), `com.apple.dt.Xcode.InstallCheckCache_*` | seen; finds Xcode with `xcode-select -p` |
| Old updates | Downloaded installers of past updates | seen only as an Ignore List category |

**Seen at runtime:**
- **Scan time:** about 5 minutes. Most of it went to reading every plist in `~/Library/Preferences` for the broken-preferences check, which had about 49,000 files on this Mac.
- **Overview cards:** System Junk 7.1 GB (the only card with a Clean button), AI Clutter 9.5 GB, Extra Binaries 2.3 GB, Xcode Junk 19.1 GB, Document Versions 1.1 MB.
- **Review order:** Xcode Junk, User Cache Files, Universal Binaries, Language Files, System Cache Files, System Log Files, User Log Files, Document Versions, iOS Device Backups, Deleted Users, Broken Preferences, Broken Login Items.
- **What each category showed:**
  - Xcode Junk includes downloaded simulator runtimes (an iOS 27 `.simruntime`, 19.1 GB).
  - User Cache Files are listed per folder in `~/Library/Caches`.
  - Universal Binaries are listed per app and include App Store apps.
  - Language Files are grouped by language. The user's own languages are in the Ignore List, so they are never offered.
  - System Logs include `DiagnosticReports`, `wifi`, `DiagnosticMessages`, `install` and `asl`.
  - Document Versions are listed per app.
- **Valid files are not "broken":** none of the 49,000 test plists was flagged as a broken preference, because they all parse.

**Dustbunny has:** user caches, logs, caches inside app data (Chromium/Electron folders), DerivedData, Archives, simulator caches, iOS DeviceSupport, Gradle, npm, VS Code/Cursor caches, test browsers, unavailable simulators (Maintenance).
**Missing:** sandboxed container caches, Darwin user cache, system (root) caches and logs, fixed-path app caches (Spotify, Telegram, …), Dropbox and App Store caches, quarantine history, language files, universal binaries, broken prefs/login items/agents, document versions, deleted users, iOS backups, iOS device logs, Xcode module caches, other DeviceSupport kinds, simulator runtimes, migration cache.

### 3.2 AI Clutter

| Part | Paths (seen) |
|---|---|
| Claude | `~/Library/Logs/Claude`, `~/.claude/shell-snapshots`, `~/.claude/telemetry`, `~/.claude/stats-cache.json`, `~/.claude/mcp-needs-auth-cache.json`, `~/.claude/plugins/install-counts-cache.json`, old versions under `~/.local/share/claude/versions` (keeps the one `~/.local/bin/claude` points to), `claude-cli-nodejs` caches, Claude desktop (`com.anthropic.claudefordesktop`) caches |
| Codex | `~/.codex/cache/codex_apps_server_info`, `~/.codex/cache/codex_apps_tools`, `codex-browser-use`, Codex app (`com.openai.codex`, `com.openai.sky.CUAService`) caches |
| Gemini / Antigravity | `~/.gemini/antigravity-browser-profile/…` Chromium cache folders, Antigravity IDE (`com.google.antigravity`) |
| Cursor | `~/.local/share/cursor-agent`, Cursor app (`com.todesktop.230313mzl4w4u92`) caches |
| opencode | `~/.local/share/opencode/log` |
| Chrome DevTools MCP | `~/.cache/chrome-devtools-mcp/chrome-profile/…` cache folders |
| Chromium cache folder names it cleans inside those profiles | `Cache`, `Code Cache`, `GPUCache`, `DawnCache`, `GraphiteDawnCache`, `DawnGraphiteCache`, `DawnWebGPUCache`, `GrShaderCache`, `Service Worker/CacheStorage`, `component_crx_cache`, `extensions_crx_cache` |
| Local models | Ollama (reads `models/manifests` to tie blobs to model names) and LM Studio. Groups similar versions of one model and says whether this Mac can run each one (inferred: compares model size to RAM). Warns that projects may still use them. |

**Seen at runtime:**
- **Size:** AI Junk Files came to 9.5 GB. Each tool is split into Temp Files, Caches and Logs.
- **Claude Code, 8 GB:** its Temp Files (7.9 GB) are `/private/tmp/claude-<uid>`, a path the static strings did not show.
- **Claude desktop, 1.5 GB:** Caches (1.4 GB) are `~/Library/Application Support/Claude/Cache`; Logs are `~/Library/Logs/Claude`.
- **Smaller tools:** OpenCode 47 MB, Codex 13 MB, Cursor 2 MB, Gemini/Antigravity 29 KB.
- **Not flagged:** `~/Library/Application Support/Claude/vm_bundles` (13 GB) and `~/.claude/projects`.
- **Local Models:** none found on this Mac.

**Dustbunny has:** Hugging Face, PyTorch, Whisper, Ollama, LM Studio models, old Claude Code versions, Codex install leftovers.
**Missing:** the Claude Code temp folder (`/private/tmp/claude-<uid>`), the Claude desktop `Cache` folder, the Claude/Codex/Gemini/Cursor/opencode cache and log files above, the DevTools MCP profile, per-model listing with "can this Mac run it".

### 3.3 Mail Attachments

Removes local copies of attachments that can be downloaded again from the server, and keeps attachments you changed. Looks in `~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads/` and in `~/Library/Mail/V*/…/Attachments/` (folders named by UUID, matched by regex). Needs Full Disk Access.

**Dustbunny:** has both folders. Does not check whether an attachment was modified.

**Seen at runtime:** nothing found here, and nothing in Trash Bins either.

### 3.4 Trash Bins

Empties every trash: `~/.Trash`, each mounted volume's `/Volumes/*/.Trashes`, iCloud Drive's trash (`Mobile Documents/.Trash`, `Mobile Documents/com~apple~CloudDocs/.Trash`, `CloudStorage/iCloud Drive/.Trash`), file-provider trashes (`com.apple.fileprovider.trash`), and Mail's local trash mailbox.

**Dustbunny:** Trash screen for `~/.Trash` with Put Back. **Missing:** external volume trashes, iCloud Drive trash, Mail trash.

---

## 4. Applications

### 4.1 Uninstaller

- **Lists apps** from Launch Services and `/Applications`, `~/Applications`, `/System/Applications`. Groups them by vendor (Apple, Adobe, Google, JetBrains, Microsoft, MacPaw, other) and by store: App Store (has `Contents/_MASReceipt/receipt`), Setapp, Steam (`libraryfolders.vdf`, `steam_appid.txt`, launched with `open steam://run/<id>`), Battle.net. Also: unused for over 6 months (last-opened date), 32-bit apps, apps flagged as suspicious, and audio plugins (`/Library/Audio/Plug-Ins/*`, Avid's `/Library/Application Support/Avid/Audio/Plug-Ins`, presets).
- **Plugins** it lists and removes (seen, in `/Library` and `~/Library`): `PreferencePanes`, `Address Book Plug-Ins`, `Contextual Menu Items`, `Dictionaries`, `InputManagers`, `Internet Plug-ins`, `Mail/Bundles`, `QuickLook`, `QuickTime`, `Safari/Extensions`, `Screen Savers`, `ScriptingAdditions`, `Services`, `Spotlight`, `iTunes/iTunes Plug-ins` and `iTunes/Scripts`, `ColorPickers`, `Extensions`, `SystemExtensions`.
- **Finding an app's files:** by bundle ID and name in `Library/Application Support`, `Caches`, `Preferences`, `Logs`, `Cookies/<id>.binarycookies`, `Saved Application State`, `Containers/<id>`, `Group Containers` (from the app's `application-groups` entitlement), `Application Scripts`, crash reports (`Logs/DiagnosticReports`, `CrashReporter`, `HangReporter`), `LaunchAgents`, `LaunchDaemons`, `PrivilegedHelperTools`, `/Library/PDF Services`, `/Library/Documentation/Applications`, and package receipts (`/var/db/receipts/`, `pkgutil`, the `.bom` file list via `lsbom`). Skips `.DS_Store` and container metadata. Reads a sandboxed container's `.com.apple.containermanagerd.metadata.plist` to learn its owner. (seen)
- **Uninstall steps:** quits the app (or asks), unloads its launch agents (`launchctl`), removes its Dock icon (seen: reads `com.apple.dock` `persistent-apps` and writes a temp plist; inferred: restarts the Dock), forgets its pkg receipts, moves files to the Trash or removes root files through the helper.
- **Reset:** removes an app's data (caches, preferences, support files) but keeps the app. Allowed for protected Apple apps too.
- **Limits:** some App Store apps can't be removed by it; system apps can only be reset.
- **Trashed apps:** Health Monitor watches the Trash. When an app lands there, it offers to remove the app's leftovers (setting "Offer to uninstall applications correctly"). (seen: `TrashedAppsMonitor`)
- **Finder:** "Uninstall with CleanMyMac" in Finder's context menu (Finder Sync extension).

### 4.2 Leftovers

Files whose bundle ID matches no installed app: preferences and support files of apps already removed. Runs in the background and can take a while. (seen: `allBundleIDsAppropriateToContainers`)

**Dustbunny has** (phase 15): a card per removed app, named when it is known, with what each file is; and settings files left by test runs. Settings of removed apps are left alone on purpose.

### 4.3 Installation files

DMG and PKG files (`com.apple.disk-image-udif`, `com.apple.installer-package-archive`) whose app is installed. At runtime it found them anywhere in the home folder through Spotlight, not only in Downloads and on the Desktop. Uses `hdiutil` to read disk images. (seen: `UnusedDiskImagesScanning`)

### 4.4 Updater (network)

Checks app versions against Sparkle feeds and the App Store, notes quarantined apps not yet approved by Gatekeeper, and lists macOS updates. Updates run through Sparkle, the App Store or Software Update.

**Seen at runtime:**
- **Uninstaller (56 apps):** columns are name, last opened and size, sortable by any of them. The groups with counts were:
  - All 56, Unused 4, Suspicious 0, Selected 0.
  - Stores: App Store 12, Setapp 4, Other 40.
  - Vendors: Apple 5, Google 2, MacPaw 3, Microsoft 2, Other 44.
  - Audio Plugins 2, which were HAL drivers in `/Library/Audio/Plug-Ins/HAL`.
- **Unused:** means last opened more than 6 months ago. Apple apps count too (Keynote was listed).
- **An app's files:** expanding an app groups them as Binaries, Logs, Preferences and Supporting Files, each with its folder names. App size includes support data; Claude shows as 19.4 GB because of `vm_bundles`.
- **Installers ("Unused DMG Files"):** found exactly what `mdfind -onlyin ~ "kMDItemContentType == 'com.apple.disk-image-udif'"` returns. That is four Dustbunny DMGs inside project `build/` folders, so it searches the whole home folder with Spotlight, not only Downloads and the Desktop.
- **Leftover Files (5.2 MB, scanned in the background for several minutes):**
  - One row per removed app, sorted by size. A row is named by the app when it is known and otherwise by the bundle ID or plist name.
  - Expanding a row shows the kind of file (for example "Container").
  - It also listed hundreds of test-suite plists (`SnappingSettingsTests.<UUID>`, 4.1 KB each). Inferred: a preference plist whose ID matches no installed app counts as a leftover.
  - Some rows show 0 KB (possibly empty folders; not opened).
- **Updater:** shows the source (App Store or Sparkle), the old and new version, the release date, the update size and the release notes.

**Dustbunny has:** uninstaller with exact bundle-ID leftovers (name matches marked "check"), orphaned leftovers (review only), unused apps, installers of apps you already have anywhere in home (phase 16) and old ones in Downloads.
**Missing:** vendor/store groups, 32-bit and suspicious groups, audio plugins, plugin types, Dock icon removal, launch agent unload, pkg receipts, reset, Finder menu item. **Left out on purpose:** updater.

---

## 5. Performance

### 5.1 Maintenance tasks

| Task | What it does | How (mark) |
|---|---|---|
| Free Up RAM | Pushes unused data out of memory | unknown (`CMRAMCleaner`); `purge` is the usual tool |
| Free Up Purgeable Space | Makes macOS release purgeable space now | unknown, run as a script, can be cancelled midway; likely fills the disk with a temp file so macOS purges, then deletes it |
| Flush DNS Cache | Clears the DNS cache | seen: `dscacheutil` and `killall` in the helper; inferred arguments: `-flushcache`, `-HUP mDNSResponder` |
| Speed Up Mail | Rebuilds Mail's Envelope Index database ("vacuum"); Mail must be closed | seen: "Mail Vacuum", `Envelope Index`; inferred: SQLite `VACUUM` on `~/Library/Mail/V*/MailData/Envelope Index` |
| Reindex Spotlight | Rebuilds the Spotlight index | inferred (`mdutil -E /`); `mdimport` is seen |
| Repair Disk Permissions | Resets permissions in the home folder | seen: `diskutil resetUserPermissions`; inferred arguments: `/ <uid>` |
| Run Periodic Scripts | Runs macOS's daily, weekly and monthly scripts | seen: `/usr/sbin/periodic` (`daily weekly monthly`) |
| Thin Time Machine Snapshots | Shrinks local snapshots without removing backups | seen: `tmutil thinlocalsnapshots`; inferred arguments: `/ <bytes> <urgency>` |

Recommendations: offers a "weekly" set, and hides tasks run recently ("You’ve run your performance tasks recently").

### 5.2 Login items and background items

Lists apps that open at login and background items (LaunchAgents, LaunchDaemons, helpers), grouped per app. Removing one disables or removes it; root items go through the helper (`launchctl`, files in `/Library/LaunchDaemons`). The helper also edits `crontab` entries (`/usr/lib/cron/tabs`) and configuration profiles (`profiles`), mostly for malware cleanup.

**Seen at runtime (scan about 20 s):**
- **Tasks shown:** five, all recommended — Flush DNS Cache, Free Up Purgeable Space ("Up to 4.2 GB"), Reindex Spotlight, Repair Disk Permissions and Speed Up Mail. Each has an (i) info button.
- **Not shown:** Free Up RAM, Run Periodic Scripts and Thin Time Machine Snapshots. They are hidden when they don't apply. On this Mac `tmutil listlocalsnapshots /` lists no snapshots and `/usr/sbin/periodic` doesn't exist. Free Up RAM's rule is unknown.
- **Selection:** nothing is ticked in the full list. "Run Tasks" on the overview probably runs the recommended set; it was not pressed.
- **Login Items (5):** apps that open at login, shown by app name.
- **Background Items (18):**
  - Every plist in `~/Library/LaunchAgents` and `/Library/LaunchDaemons`, except CleanMyMac's own.
  - Shown by app name when the plist belongs to a known app (GoogleUpdater, Setapp, …), otherwise by plist file name.
  - One third-party helper daemon was not listed.

**Dustbunny has:** flush DNS, reindex Spotlight, delete local snapshots, `purge`, remove unavailable simulators, launch agents list (yours to the Trash).
**Missing:** Speed Up Mail, periodic scripts, repair permissions, thinning instead of deleting snapshots, purgeable space, a recommended weekly set, login items (SMAppService/BTM) next to launch agents, disabling instead of deleting.

---

## 6. My Clutter

| Feature | What it does | How (mark) |
|---|---|---|
| Large & Old Files | Files over a size limit, grouped by kind (archives, documents, images, videos, audio, other), by size (Small 50 MB–1 GB; Huge over 1 GB) and by last opened (under a week, over a week, a month, six months, a year) | inferred: Spotlight last-used date; seen: size groups and date groups in UI |
| Duplicates | Same file in several places. UI text says it keeps "one of the best" and never selects all copies; at runtime nothing was ticked until a Select option was chosen. Skips `.DS_Store`, Time Machine `backups.backupdb`, and files inside app or web bundles (license, credits, Info.plist, WEB-INF). Also cleans "Gemini Duplicates" folders in all languages. | seen: skip patterns; hash method unknown |
| Similar Images | Near-identical photos, in folders and in the Photos library (asks for Photos access, works on `PHAsset`). Marks images with visible flaws (blurry, noisy) and suggests the best one to keep. | seen: links Photos, ImageIO and Accelerate, not Vision; inferred: its own image fingerprint |
| Downloads | Files per source: Safari (`Downloads.plist`), Chrome (`downloads` table in each profile's `History` database), Slack (`storage/root-state.json`, in and out of the sandbox). Finds duplicate downloads. | seen |
| Folder Intelligence | Watches folders over time (file-system events per folder: writes, renames, deletes) and sorts them into regularly used and rarely changed folders, to point at "dormant" space. | seen: database columns such as `quiet_for_days`, `lifetime_writes`, `bytes_media_video` |

**Seen at runtime (home folder, about 2 min; a folder picker chooses the target and defaults to home):**
- **Overview:** "8113 files to sort through", with cards for:
  - Fresh Duplicates, 2.9 GB: only copies from the last 3 months.
  - Fresh Similar Images, 293 MB: only images from the past 30 days.
  - Large and Old Files, 659 MB: only the "One Year Ago" bucket.
  - Chrome Downloads, 82 KB.
- **Large & Old Files:**
  - The smallest file listed was about 52 MB, so the size limit is about **50 MB**. Dustbunny's is the same since phase 13.
  - Rows show name, path, last access date and size.
  - Groups: By Kind (Archives, Videos, Other, plus Documents, Images and Audio when present); By Size (Huge over 1 GB, Small 50 MB–1 GB); By Access Date (One Year Ago, One Month Ago, One Week Ago, Last Week).
  - Project folders and model files are included.
- **Duplicates:**
  - One row per file with its copy count; the right side lists each copy with its path and date.
  - "Show: All Files" filter.
  - It does not skip project or build folders; one simulator file had 38 copies.
  - Each file has a Select menu: Smartly, Oldest, Newest, Deselect All. On a two-copy file with the same date, Smartly kept the copy in one project folder and ticked the one in another. The rule behind that is unknown.
- **Similar Images:**
  - Groups of near-identical images, with a filmstrip and a green mark on the suggested best copy.
  - A preview shows path, created and modified dates, size and type.
  - It found over a thousand near-identical video frames in a project folder, so it is not limited to Photos.
- **Downloads:** grouped by source (Chrome, Slack, Safari). Only files that still exist and appear in the browser's download history are listed.

**Dustbunny has:** large files (from 50 MB, by kind, size or last use), old downloads, duplicates (hash, keep at least one; keep the suggested, oldest or newest, skips hardlinks, packages, iCloud placeholders), similar images (Vision feature prints).
**Missing:** blur and noise marks (the suggested best photo goes by pixels, then file size), Photos library, downloads by source, duplicate downloads, folder activity tracking.

---

## 7. Space Lens

A bubble map of any folder or the whole disk with sizes. Works without full access but shows more with it. Shows purgeable space with a link to the purgeable task. Marks system folders it won't delete (`/private/var/vm`, `/System/Volumes/Data`, `/Library/Reminders`), notes hidden files, and treats cloud-only files apart (they belong to Cloud Cleanup). Asks you to review the list before removing.

**Seen at runtime:**
- **Scan:** the default target is "Macintosh HD". The whole disk took about 1 minute: 292 GB in 2M items.
- **Layout:** a list on the left sorted by size, and a bubble map on the right whose circle area follows size, with small items merged into "Other items".
- **Navigation:** back and forward buttons and a breadcrumb path. Double-click a row or bubble to go in.
- **Disk bar:** "337 GB of 494 GB used". The ~45 GB gap to the 292 GB scanned is probably purgeable space and folders it can't read (inferred; there are no local snapshots here).
- **Protected items:** system folders, `/Users`, the home folder itself and `/Users/Shared` show an (i) instead of a checkbox. Plain files get a checkbox.
- **Removing:** a "Review and Remove" button.

**Dustbunny has:** Space Map with sizes, cancellable, "needs Full Disk Access" marks, Trash through PathGuard. **Missing:** a visual map, purgeable figure, cloud-only marks.

---

## 8. Protection

### 8.1 Malware (Moonlock)

Signature engine (`PANEngine`: YARA rules plus size-and-hash matches) with quick, balanced and full scan depths. Optionally scans archives, DMGs, USB drives and email attachments. Background monitoring in Health Monitor. Removes launch agents, cron jobs, configuration profiles, Safari extensions and browser start-page hijacks through the helper. **Left out on purpose.**

### 8.2 Privacy

| Item | Browsers | How |
|---|---|---|
| Browsing history | Safari, Chrome (and other Chromium), Firefox | seen: deletes rows from Safari `history_visits`/`history_items`; Chromium `visits`/`urls`; Firefox `moz_historyvisits` |
| Cookies | all three | seen: Chromium `cookies` table, Firefox `moz_cookies`, Safari `Cookies.binarycookies` |
| Autofill / form values | all three | seen: Chromium `autofill`, Firefox `moz_formhistory` (`formhistory.sqlite`) |
| Saved logins | Chromium, Firefox (runtime) | seen: Chromium `logins` table; Firefox listed at runtime (file unknown, likely `logins.json`) |
| Downloads history | all three (runtime) | seen: Chromium `downloads` table; Safari `Downloads.plist` |
| Search terms | Chromium | seen: `keyword_search_terms`, `keywords` |
| Last session and open tabs | Safari `LastSession.plist`, Firefox `sessionstore*` files, Chromium `Current Session`/`Current Tabs` | seen: file names |
| HTML5 local storage | Safari (only Safari listed it at runtime) | inferred: Safari's LocalStorage folder |
| Recent items | Recent apps, documents and servers in the Apple menu | inferred: the shared file lists in `~/Library/Application Support/com.apple.sharedfilelist` |
| Wi-Fi networks | Saved networks with last-connected dates; removal needs admin and Location | unknown |

Warns that Chrome data synced to a Google account comes back. Edits databases row by row instead of deleting files.

**Seen at runtime:**
- **Before scanning:** it asks you to quit a running browser. Answering "Ignore" still listed Chrome's cookies.
- **What each source offers** (an item with 0 found shows an (i) instead of a checkbox):
  - **Firefox:** Autofill Values, Browsing History (per site), Cookies, Downloads History, **Saved Passwords** (so saved logins are offered for Firefox too, not only for Chromium), Tabs From Last Session.
  - **Chrome:** Autofill Values, Browsing History, Cookies, Downloads History, Saved Passwords, Search Queries, Tabs From Last Session. History showed 0 although Chrome is in use; probably Chrome was running or only one profile was read.
  - **Safari:** Autofill Values, Browsing History, Cookies, Downloads History, HTML5 Local Storage, Tabs From Last Session.
  - **Recent Items Lists:** Recently Accessed Servers, Recently Launched Applications and Recently Opened Documents.
  - **Wi-Fi Networks:** Open Networks and Secure Networks.

### 8.3 App Permissions

Reads `TCC.db` (`access` table) for camera, microphone, screen recording, accessibility, input monitoring, Full Disk Access, files and folders, automation, contacts, calendars, reminders, photos, speech recognition. Revokes with `tccutil` (seen; inferred arguments `reset <service> <bundle-id>`). Full Disk Access for system extensions can only be turned off in System Settings; on newer macOS some permissions are system-managed.

**Seen at runtime (macOS 27):**
- **Services listed:** only Accessibility (7 apps), Full Disk Access (3) and Screen Recording (12).
- **The rest:** the screen says Camera, Microphone and other permissions are managed by the system, and links to Privacy & Security.
- **Removing:** each app has a checkbox and there is one Remove button.
- **Malware Removal:** reported nothing, after a scan of 461K files.

**Dustbunny has:** history, cookies, form data for Chromium, Firefox, Safari, last tabs for Chromium and Firefox, and recent items (to the Trash; never bookmarks, passwords or Firefox `places.sqlite`), a read-only permissions viewer. **Missing:** row-level history deletion, Safari's last tabs and local storage, Wi-Fi list, revoking permissions with `tccutil`. **Left out on purpose:** malware, saved logins.

---

## 9. Menu bar and Health Monitor

| Card | Readings | Source |
|---|---|---|
| Storage | Used/free, purgeable, Trash size, warnings when low | `StorageMonitoring` |
| Memory | Pressure, app/wired/compressed, swap, top consumers, low-RAM alert, Free Up button | host statistics |
| CPU | Load, top processes, uptime, temperature (SMC), restart reminder after a week | `SystemResourcesMonitor` |
| Battery | Charge, time left/to full, cycles, health, temperature | IOKit power sources |
| Energy use | Energy per app since last charge | reads `/var/db/powerlog/…/CurrentPowerlog.PLSQL` (root) |
| Network | Connection type, interface, traffic in/out, speed test (downloads a test file), Wi-Fi name and security rating (needs Location) | `SystemConfiguration`, CoreWLAN |
| Bluetooth devices | Battery level of connected devices, low-battery alert | Bluetooth |
| iPhone/iPad | Battery and storage of connected devices | private `MobileDevice.framework` |
| External drives | List, eject, free space, junk cleanup on eject, offer to clean when full | DiskArbitration |
| Drive health | SMART status for NVMe | IOKit |
| Hung apps | Detects non-responding apps, offers Force Quit (one or all) | `HungAppsMonitor` |
| Chrome | Tab memory via a companion Chrome extension over a local socket | network-ish, extension |

Notifications (each can be turned off): hung apps, Trash over a size you set, Chrome memory, drive connected, low RAM, low disk, regular Smart Care reminder (every 3 days, week, 2 weeks…). Snoozed or ignored alerts are kept in `IssueIgnoreList.db`.

**Values seen at runtime (Settings > Notifications and Menu).** These are this Mac's current settings; most are likely the defaults, but the user may have changed some:
- **On:**
  - Trash over 2 GB.
  - Free space under 50 GB.
  - Low device batteries.
  - Drive connected.
  - Suggest cleaning full external drives.
  - Offer to uninstall correctly when an app is put in the Trash.
  - Hung apps.
  - Menu recommendations.
  - On external drives: clean up junk automatically on ejection, and scan disks larger than 128 GB.
- **Off:**
  - Regular Smart Care reminder (Weekly when turned on).
  - Low free RAM.

**Dustbunny has:** storage, memory (pressure, swap, top), CPU (load, top, uptime, temperature), battery, network (throughput, interface), notes when the Trash is over 2 GB or free space is low (phase 19). **Missing:** energy per app, Bluetooth and iPhone batteries, external drives card, SMART, hung apps.

---

## 10. Smaller features

| Feature | Notes | Dustbunny |
|---|---|---|
| Screen Cleaning Mode | Black screen, keyboard and trackpad locked (needs Accessibility), exit with a key combination, reminder every 2 weeks | Has (no reminder) |
| Statistics dashboard | Local GB cleaned, time saved, counts per category (junk, large files, duplicates, apps removed, login items removed, maintenance tasks run…), monthly change | History screen only |
| Ignore List | Per category: apps, cache groups, system cache/log files, broken launch agents/login items/preferences, document versions, deleted user data, language files (all or per app), universal binaries, mail attachments, large & old files, downloads (per app or per sender), local AI models, AI tool junk, old updates, unused disk images. Reset per category or all. | One "hidden" list, reset all |
| Scan settings | Exclude downloaded iCloud files, ignore system apps, Smart Care module choice | Partly |
| External drives | Clean junk on eject (inferred: the drive's `.Trashes`, `._*` and `.DS_Store` files), list in menu | Missing |
| Cleanup log | Per run, per item, with failure reasons, copyable | History screen |
| Guided Cleanup | Step by step through the home folder and then the Mac ("Continue with your home folder"). Seen only as UI text; the steps are unknown. | Missing |

**Settings seen at runtime.** These are this Mac's current values, not necessarily the defaults:
- **Tabs:** General, Scanning, Notifications, Menu, Protection, Email Cleanup, Ignore List.
- **General:**
  - On: sounds, Assistant recommendations, special-occasion themes, Smart Insights, Finder integration.
  - Off: Dock icon when the window is closed, analytics.
- **Scanning:** turns whole modules and single categories in or out of the scan. All were on here.
- **Protection:**
  - Off: Malware Monitor and the background threat scan.
  - On: scanning DMGs, email attachments, archives and USB drives, and excluding downloaded iCloud files.
  - Scan mode: Deep Scan by default.
- **Ignore List:**
  - Kept per category: System Junk, Mail Attachments, Malware Removal, Uninstaller, Updater, Downloads, Similar, Duplicates, AI Clutter, Other. Each has +/- buttons.
  - System Junk holds the user's languages ("Language files of all applications"); the user never added them, so CleanMyMac adds them itself.
  - The window notes that changes apply after the next scan.

---

## 11. How the helper keeps deletions safe (seen)

Worth copying into `PathGuard`/`Cleaner`:

- Resolves symlinks and refuses a path that lands outside the allowed roots.
- Refuses: a file with several hard links, an item that changed during the operation, a folder on another volume, a folder nested too deep, a protected folder, a file too large to handle, a non-regular file where a regular one is expected.
- Clears the immutable flag (`uchg`) before removing a locked file.
- Takes a distributed lock so two operations don't touch one path.
- Accepts commands only from its own signed apps (code requirement with Team ID).
- The helper also has MD5/SHA-256 hashing and a `DYLD_INSERT_LIBRARIES` string, probably for malware detection; their role in deletions is unknown.

Dustbunny already resolves the parent's symlinks, refuses protected folders, and checks each item's file number before Put back. Missing: refusing items that changed since the scan, items on another volume, deep nesting, hard-linked files, and clearing the immutable flag.

---

## 12. Left out on purpose (need the network or not wanted)

Cloud Cleanup (iCloud Drive, Google Drive, Dropbox, OneDrive), Email Cleanup (Gmail, Outlook), App Updater, the AI assistant and Eney (its result schemas name scan, clean, select, disk space, folders, dormant space, app footprint, battery, file-type profile, recent changes and run; the App Intents list could not be read), Moonlock malware, Browser Care (Chrome extension), AI tips, CleanMyPhone and CleanMyDrive promotion, feedback form, analytics.

---

## 13. Open questions and the runtime pass

**Runtime pass: done on 2026-12-05, scan only.**
- **Modules covered:** Cleanup, Applications (Uninstaller, Updater, Leftovers, Installers), Performance, My Clutter, Protection (Malware, Privacy, App Permissions), Space Lens on the whole disk, and every Settings tab.
- **Also scanned:** Smart Care, as one scan whose run was not pressed.
- **Not done:** Cloud Cleanup.
- **Nothing was cleaned**, so what happens after a clean (logs, failures, put back) was not seen.

**Answered at runtime:**
- **Pre-selection:** a module's review list opens with nothing ticked. Smart Care pre-ticks the safe set: caches, unused languages and logs, but not Xcode runtimes, Universal Binaries or Document Versions.
- **Large Files limit:** about 50 MB.
- **"Unused" apps:** last opened more than 6 months ago.
- **Installers:** found with Spotlight across the whole home folder.
- **Leftovers:** include preference plists whose ID matches no installed app (inferred from the test plists it listed).
- **Language files:** the user's own languages are kept through the Ignore List.
- **Maintenance:** the tasks shown depend on the Mac (five on macOS 27).
- **App Permissions:** on macOS 27 it lists only Accessibility, Full Disk Access and Screen Recording.

**Still unknown:**
- **Paths:** the exact folders behind most categories, because the UI shows names and sizes but no paths.
- **Mechanisms:** how Free Up RAM and Free Up Purgeable Space work, the duplicate hash, which copy Smartly keeps, the similar-image fingerprint, how "Smartly" chooses outside the Smart Care set, and how Universal Binaries keeps apps' signatures valid.

Once CleanMyMac is gone, treat these as open and decide them for Dustbunny on their own merits.
