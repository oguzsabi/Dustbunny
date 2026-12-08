# Dustbunny 2.0 roadmap

Goal: replace CleanMyMac for everyday use. Open source, downloaded from GitHub as a DMG. No network code, nothing collected, nothing sent.

Branch: `v2` (v1.0.0 is tagged on `main`).

Feature reference: [CLEANMYMAC-REFERENCE.md](CLEANMYMAC-REFERENCE.md) lists what CleanMyMac 5.7.5 does, how, and where Dustbunny stands on each.

## Ground rules (apply to every phase)

- Scanning only reads. Moving to the Trash goes through `Cleaner` + `PathGuard`, never anything else.
- Permanent actions (simctl delete, Time Machine snapshots, Empty Trash) get their own confirm that says it can't be undone. Admin tasks ask through macOS's password dialog.
- Works without Full Disk Access; a banner explains what more it can do with it.
- No `URLSession`/`Network` anywhere (a test enforces this).
- Tests use a fake home. On the real Mac use fixtures only.
- Commit after each phase.

## Sidebar

- Smart Scan
- Clean up: System Junk, Developer Junk, AI Clutter, Old Projects, Mail Attachments, Trash
- Applications: Uninstaller, Leftovers, Login & Background Items
- Clutter: Large Files, Downloads, Duplicates, Similar Images
- Space Map (folder explorer)
- Care: Maintenance, Privacy, Permissions, Screen Cleaning, Tips
- History
- Menu bar: Mac health monitor (storage, memory, CPU, battery, network) with detail windows

## Phases

1. [x] Scaffolding: sidebar sections, per-feature models, Full Disk Access check + banner, privacy note, no-network test, sensors target (follows freedomtan/sensors, BSD 3-Clause; see ThirdParty/)
2. [x] Space Map: browse any folder with sizes, off main thread, cancellable, "needs Full Disk Access" marks, trash via PathGuard only
3. [x] More rules: AI clutter, Application Support caches (Chrome/Discord/Teams/Stremio…), Chrome updater cache, nvm versions, old CLI versions, Xcode build folders, test output, Downloads tool, Trash screen
4. [x] Applications: uninstaller with leftovers (exact bundle ID match), orphaned leftovers (review only)
5. [x] Duplicates (hash, keep at least one, skip hardlinks/packages/iCloud placeholders), Similar Images (Vision feature prints)
6. [x] Login & Background Items, Maintenance (flush DNS, Spotlight reindex, Time Machine local snapshots; admin prompt), simulators remove (permanent, own confirm)
7. [x] Privacy (browser history/cookies, to the Trash). Mail attachments done in phase 3 (Full Disk Access; PathGuard allows only `Library/Mail/V*/…/Attachments/…`)
8. [x] Permissions viewer (read-only), Screen Cleaning mode
9. [x] Menu bar monitor: cards + detail windows (memory pressure/swap/top consumers; CPU load/top/uptime/temperature; battery; network)
10. [x] DMG with drag-to-Applications layout (`make-dmg.sh`), README update

## Next: CleanMyMac parity (from the 2026-12-05 runtime pass)

These come from the "Seen at runtime" blocks in [CLEANMYMAC-REFERENCE.md](CLEANMYMAC-REFERENCE.md). Each section of that doc also ends with a "Missing" line, the full gap list. Work through them top to bottom; the first three matter most.

11. [x] **AI Clutter: Claude folders.** Done 2026-12-08; decisions and tests in [PHASE-11-AI-CLUTTER.md](PHASE-11-AI-CLUTTER.md).
    - Add the Claude Code temp folder `/private/tmp/claude-<uid>` (7.9 GB on this Mac).
    - Add Claude desktop's `~/Library/Application Support/Claude/Cache` (1.4 GB) and `~/Library/Logs/Claude`.
    - Never touch `Claude/vm_bundles` or `~/.claude/projects`.
    - The temp folder is outside home: let `PathGuard` allow only that exact root.
    - Split each AI tool into Temp Files / Caches / Logs, as CleanMyMac does.
    - Also: the Codex, Gemini/Antigravity, Cursor and opencode cache and log paths and the Chrome DevTools MCP profile (reference 3.2).
12. [ ] **Smart Scan pre-ticks a safe set only.**
    - Ticked: all caches (user and system), unused language files, logs.
    - Never ticked: Xcode simulator runtimes, universal-binary stripping, document versions.
    - A module's own review opens with nothing ticked.
    - Check what Dustbunny ticks today and align it (reference section 2).
13. [ ] **Large Files limit and grouping.**
    - CleanMyMac lists from about 50 MB; ours is 500 MB (`minBytes` in `Rules.swift`). Decide the value.
    - Add groups: By Kind (archives, videos, documents, images, audio, other), By Size (50 MB–1 GB, over 1 GB), By Access Date (a year, a month, a week ago, last week).
    - Its overview card counts only files untouched for a year (reference section 6).
14. [ ] **Duplicates and Similar Images selection.**
    - Duplicates: per-file Select menu with Smartly / Oldest / Newest / Deselect All.
    - Overview counts only copies from the last 3 months.
    - Similar Images: mark a suggested best copy (reference section 6).
15. [ ] **Leftovers.**
    - Count orphaned `~/Library/Preferences/<id>.plist` files (bundle ID matches no installed app).
    - Name rows by app when known, else by bundle ID.
    - Group each app's files by kind: Binaries, Logs, Preferences, Supporting Files, Container (reference section 4).
    - Side finding on this Mac: about 49,000 test-suite plists (`SnappingSettingsTests.<UUID>`, `MeasureToolTests…`, ~199 MB) sit in `~/Library/Preferences`. They slow every scan. Consider a "test leftovers" rule for `*Tests.<UUID>.plist`.
16. [ ] **Installers anywhere in home.** Find DMG/PKG files with Spotlight across the home folder (`mdfind -onlyin ~ "kMDItemContentType == 'com.apple.disk-image-udif'"`), not only Downloads, when the app is installed.
17. [ ] **Maintenance list matches the Mac.**
    - Show only tasks that apply. For example, hide snapshot thinning when `tmutil listlocalsnapshots /` is empty, and periodic scripts when `/usr/sbin/periodic` is missing.
    - Candidates to add: Speed Up Mail (Envelope Index vacuum), Repair Disk Permissions, Free Up Purgeable Space.
18. [ ] **Privacy items per source.**
    - Recent Items lists (servers, apps, documents).
    - Tabs from last session.
    - Safari HTML5 local storage.
    - Ask to quit a running browser first (reference 8.2).
19. [ ] **Menu bar alerts.**
    - Trash over 2 GB.
    - Free space under 50 GB.
    - Offer leftover cleanup when an app is put in the Trash.
    - Hung apps (reference section 9).
20. [ ] **Ignore List per category**, with the user's own system languages added automatically to the language-files list (reference section 10).

Still unknown, so decide on our own: how Smartly chooses which duplicate to keep, Free Up RAM, purgeable space, and the exact paths behind most CleanMyMac categories.

## Next: reach and trust (from the 2026-12-07 competitor review)

Other free cleaners (a popular open-source command-line cleaner, two open-source GUI apps) cover much of the same ground, and one has far more users. Dustbunny's edge is safety (Trash only, Put back, `PathGuard`, a public audit) and developer and AI clutter. These phases make that easy to find, install and trust. Do 21–25 before 11.

21. [x] **Homebrew.** Cask in [oguzsabi/homebrew-tap](https://github.com/oguzsabi/homebrew-tap) (passes `brew style`, `brew audit --strict --online`, livecheck; tapped and fetched from GitHub). `brew install --cask dustbunny`. Homebrew also handles updates, so the app stays free of network code.
    - Homebrew's own cask list wants a well-known repo (a star minimum, higher for self-submitted casks). Until then, our own tap: `brew install oguzsabi/tap/dustbunny`.
    - Publishing the tap or a cask PR is an outward action: maintainer's yes first.
22. [x] **README leads with safety.** First lines: everything goes to the Trash, History puts it back, the audit is public. Then developer and AI clutter, which few other cleaners clean.
23. [x] **More tests where files move.** `Cleaner`, Put back, `PathGuard` and the rules that pick files. Done 2026-12-07: 25 new tests in the default run and 3 opt-in; plan and results in [PHASE-23-TESTS.md](PHASE-23-TESTS.md).
24. [ ] **What the audit couldn't check** ("Not verified" in [SECURITY-AUDIT.md](SECURITY-AUDIT.md)). Volumes inside home now have opt-in tests; the rest has manual steps there, to run by hand: Return on the permanent-action alerts on macOS 14–26, volumes inside the home folder or without a Trash, iCloud Desktop and Documents placeholders during a clean and a Put back, and Finder's own Put Back for items Dustbunny moved.
25. [ ] **Eye check** the DMG window and the menu bar popover (never checked by a person).
26. [ ] **Scheduled scan (proposal).** A scan on a schedule that only tells the user what it found. It never cleans on its own: "nothing changes until the user presses Clean up" stays a hard rule. Decide before building.
27. [x] **Command-line scan.** `dustbunny scan --json` reads only and prints what the Scan button finds, for scripts and AI agents (see [FOR-AI-AGENTS.md](FOR-AI-AGENTS.md)). A mode of the app's own binary, so signing and the DMG don't change; the cask links it as `dustbunny` from the release that has it (2.1.0). Plan, decisions and checks in [PHASE-27-CLI.md](PHASE-27-CLI.md).
    - Cleaning from the command line is not decided. If ever, only with a preview, then Trash through `Cleaner` and `PathGuard`, and listed in History.
28. [x] **First outside user's feedback (2026-12-07).** App Store apps (iMovie) failed to move with "macOS didn't allow it". They and other items macOS protects (files made with `sudo`, items the system locked) can't be picked now; **Remove with password** confirms, then asks Finder to move the item, and Finder asks for the password; Finder's own Put Back brings it back, since Dustbunny's can't write to the system's folder. It uses the Automation permission and Apple Events entitlement Dustbunny already had for Empty Trash; only the permission's explanation changed. Also: any number of menu bar figures, the bunny can hide while a figure shows, **Open at login** (only the menu bar helper starts), the Dock icon off by default (shown while a window is open), calmer monitor colours: no yellow, the Battery and Network cards green and teal, red only for what needs action now (an almost empty battery, critical memory pressure, a part close to its limit), a busy processor orange at most.
    - New framework, agreed by the maintainer: **ServiceManagement** (Apple's), for `SMAppService.mainApp`, macOS's own login item. No helper, no new entitlement or permission; the person can turn it off in System Settings → General → Login Items.
29. [ ] **Finder integration (proposal).** A Finder extension adding "Uninstall with Dustbunny" when you right-click an app, as other cleaners offer. Needs an app extension target (SwiftPM can't build one alone), its own sandboxed signing and notarization, and a new permission the person turns on in System Settings → Extensions. Decide before building.
30. [x] **Where a process comes from, and Quit on every row (maintainer's request, 2026-12-08).** The Memory and Processor lists label each process: "Part of Google Chrome" (a helper inside an app), "Part of Xcode, started by Terminal" (the app is closed), "Started by Terminal" (a command), "Part of macOS", "Runs for the system", "Runs in the background". Hovering the name shows its path. Every row that can be quit has Quit, after a confirm with no Return key: an app (Dock or menu bar, not macOS's own menu bar parts) is asked to quit normally; a helper quits its app, or stops alone when the app is closed or another app started it; your own other processes get SIGTERM, sent only while the process ID still has the start time that was listed, and an app is asked through the app object the row showed. No Quit for programs in macOS's folders (shells included), other accounts, or Dustbunny itself; no force quit. The maintainer agreed to SIGTERM for his own background tools (2026-12-08). The Battery window gains "Using the most energy": your apps with their helpers added in, in watts measured by macOS (`proc_pid_rusage`, Apple silicon); where the Mac doesn't measure (Intel), processor use instead. "Quit all" was offered and left out; it can come later if wanted. No new permission or framework.

Later, from the gap lists in [CLEANMYMAC-REFERENCE.md](CLEANMYMAC-REFERENCE.md): system (root) caches and logs, iOS backups, universal binaries, purgeable space, a visual map in the Space Map.

## Left out on purpose

- App Updater, Cloud Cleanup, Email Cleanup, AI assistant: need the network. The same goes for updating Dustbunny itself: Homebrew (phase 21) or a new download does it, never the app.
- Malware/Protection: not wanted.
- Wi-Fi network name: needs Location permission; show throughput and interface instead.

## Status log

- 2026-12-02: v1.0.0 committed and tagged. CleanMyMac surveyed. Stats v3.1.2 chosen for temperature reading (later replaced by freedomtan/sensors, BSD-3; see README).
- 2026-12-02: Space Map (SpaceMap.swift, realpath-based paths, opendir check for hidden folders). Trash screen.
- 2026-12-02: New rules: caches inside app data (Chromium/Electron cache folders, crx_cache, stremio-cache), old Node (nvm, keeps default alias + newest), old Claude Code versions (keeps linked + newest), Codex install leftovers, Hugging Face/PyTorch/Whisper/Ollama/LM Studio, Xcode `build/`, test output, old Downloads, Mail attachments. Uninstaller with exact bundle-ID traces (name matches marked "check"); orphaned leftovers skip Containers without Full Disk Access to avoid repeated prompts.
- 2026-12-02: Duplicates, Similar Images (Vision), Login & Background items (launch agents; yours can go to the Trash), Maintenance (fixed-argument tools; admin ones through osascript's password dialog), Privacy (Chromium/Firefox/Safari history, cookies, form data; never bookmarks, passwords or Firefox places.sqlite), Permissions viewer (TCC.db read-only, needs Full Disk Access), Screen Cleaning mode, menu bar monitor (tests in Tests/MonitorTests), DMG window (`scripts/make-dmg.sh`). Finder styling of the DMG and the menu bar popover not yet checked by eye.
- 2026-12-03: v2.0.1 after a full correctness, security and simplify review: stricter guard (any letter case, media libraries), Put back only from the Trash, nested picks moved once, Uninstaller matching tightened, admin tasks as a fixed list, about 30 cleanups.
- 2026-12-03: v2.0.2: picks inside a folder that stays are listed as staying; totals count them once; tests for the guard and the every-copy check in Clean.
- 2026-12-05: CleanMyMac 5.7.5 studied (static, then a live scan-only pass) into CLEANMYMAC-REFERENCE.md. Next targets listed above as phases 11–20.
- 2026-12-07: README rewritten for visitors: header, badges, why, install, screenshots from a demo home (`scripts/demo-home.sh`). Release steps moved to docs/RELEASING.md.
- 2026-12-07: Fix: a running app's name matches a folder or bundle ID only at a word start, so VS Code ("Code") no longer locks Xcode's data. README pitch wraps naturally.
- 2026-12-07: Safety audit (docs/SECURITY-AUDIT.md): 3 high, 9 medium and 8 low findings fixed. Apps move before their files; confirm acts only on what it showed; kept duplicate re-checked on disk; PathGuard protects Apple personal data, folders holding a media library and bundle pieces; containers and shared-ID traces not pre-picked; History saved per move; Firefox editions lock profiles; simulators removed by listed ID; admin prompts name the task; Screen Cleaning ends on app switch. 9 lows open.
- 2026-12-07: Every remaining audit finding fixed, each with a test (table in docs/SECURITY-AUDIT.md): database journals move with their database; a swapped folder during a move is put back; clones and hard links counted once; "Keep one of each" only for exact copies; Maintenance state kept in the app; Empty Trash doesn't wait on Finder; permissions reader escapes its path and reads the journal; `ps` names come from the system; Quit has no Return key. Rule added to AGENTS.md: every bug gets a test.
- 2026-12-07: v2.0.3 released (tag v2.0.3, notarized DMG on GitHub): the safety-audit fixes, each with its test.
- 2026-12-07: Competitor review. New phases 21–27 (Homebrew, README leads with safety, more tests, audit's unchecked cases, eye check, scheduled scan and command-line tool as proposals), done before 11. Added docs/FOR-AI-AGENTS.md: how an AI agent installs, checks and helps run the app.
- 2026-12-07: Phase 22 done: README opens with "A Mac cleaner you can undo" and lists safety first. Phase 21: cask for `oguzsabi/tap` written and checked locally; Homebrew 7 needs `brew trust` for other taps, so the install lines include it. README, FOR-AI-AGENTS.md and RELEASING.md show the Homebrew path; `release.sh` prints the cask's new version and sha256. The README's Homebrew lines work once `oguzsabi/homebrew-tap` exists on GitHub.
- 2026-12-07: Phase 21 done: `oguzsabi/homebrew-tap` published; tap, trust and fetch from GitHub work. A full `brew install` was not run here, so it would not replace the local build in /Applications.
- 2026-12-07: Phase 23 done: 25 new tests (fake home with every rule, the guard's every protection, cleaning and Put back failures, History, one pre-pick function) and 3 opt-in disk image tests (phase 24). Each test but the read-only volume one was proven by breaking the code it covers. Found: folders named like `com.example.app` are treated as app bundles by the guard (fails safe; left as is).
- 2026-12-07: Fix: Put back finds another volume's Trash (and an iCloud folder's) even when the item's original folder was deleted too: macOS is asked about the nearest folder that still exists. Found by `VolumeTests.testPutBackWhenItsFolderOnAVolumeIsGone`, which failed before the fix.
- 2026-12-07: `/deep-test` on phase 23: the nearest-folder lookup in Put back looped for ever on a History path holding `..` over missing folders (a damaged or hand-edited history.json), which would hang Put back. The path is now standardized first. Tests: `CleanerFlowTests.testTrashFoldersFinishForDamagedPaths` (hung before the fix) and `testTrashFoldersFindATrashWhenTheFolderIsGone` (the lookup, now in the default run). Never released: it came with the unreleased Put back fix above.
- 2026-12-07: v2.0.4 released (tag v2.0.4, notarized DMG on GitHub): Put back finds another drive's or iCloud's Trash when the original folder is gone, and no longer hangs on a damaged History; the phase 23 tests. Cask in `oguzsabi/homebrew-tap` set to 2.0.4; `brew audit --online` and a fetch with its sha256 pass.
- 2026-12-07: Phase 27 built, not released: `dustbunny scan [--json] [--area …]`, read-only, a mode of the app binary. The app and the command line share one scan setup (`ScanEnvironment.live`) and one reading of the settings, so both find and pre-pick the same items; JSON schema 1 (`ScanReport`). Started through a link, the binary reads the app's settings by its bundle ID. Tests: ScanReportTests (11), CLITests (11), the hidden-item, pre-pick, null-field and GUI-launch checks proven by breaking them. Run on this Mac, directly and through a link: same 69 finds, a plain launch still opens the app. Waiting: release 2.1.0, then the cask's `binary` line.
- 2026-12-07: `/deep-test` on phase 27 (unreleased) found and fixed: a file listed by two areas (Large Files and Downloads, with `--area all`) counted twice in the totals and hidden count (`ScanReportTests.testAFileInTwoAreasIsCountedOnce`); text mode printed control characters from folder and app names, so a name could send terminal escape codes (`testTextDoesntPrintControlCharacters`); `--area --json` read `--json` as an area name (`CLITests.testAreaWithoutANameSaysSo`). Each test failed before its fix.
- 2026-12-07: Phase 28 built, not released, from the first outside user. Protected items: `MoveCheck.needsPassword` greys them out in every list and the Space Map and keeps them out of pre-picks (app and command line, which gains `needsPassword`). It says yes only when what blocks the move belongs to another account: the item's folder, the item itself when it is a folder (its `..` changes), someone else's item in a sticky folder, or a system lock. Your own read-only or locked items stay with Clean up as before. Finder is never asked where the drive has no Trash (it would delete for good). Put back's refusal now points to Finder's Put Back. `FinderTrasher` sends Finder an Apple event carrying the file (no script text), after `PathGuard`, the open-app check and Dustbunny's own confirm, and finds where it landed by file number for History. Menu bar figures stored as `menuBarMetrics` (the old single choice carries over once). Tests: MoveCheckTests (10), MenuBarTests (6), DockIconTests (1), MonitorColourTests (3), CLITests protected find; the ownership rule, the command line's pre-pick and the Dock rule proven by breaking them. Not checked: a real App Store app through Finder's password prompt (and Cancel), Finder's Put Back for it, whether Clean up's macOS fallback moves your own read-only or locked items, a drive without a Trash, a real login launch, the Dock icon switching, all by the maintainer.
- 2026-12-08: `/deep-test` on phase 28 ([PHASE-28-TESTS.md](PHASE-28-TESTS.md)): Remove with password now opens the clean sheet, so its result (a cancelled password included) shows and the next Clean up opens on its confirm, not a stale result (maintainer check: needs Finder and a real item); an item in a linked folder is judged by the real folder (`MoveCheckTests.testAnItemInALinkedFolderIsJudgedByTheRealFolder`, failed before). Added FinderTrasherTests (2) and MonitorColourTests (3). `/code-review`: the sheet fix got `AuditAppTests.testRemoveWithPasswordOpensTheCleanSheet` (failed without it); the Space Map's protected text points to Finder; Pick all works over pickable items only; a battery figure on a desktop Mac no longer counts in the menu bar switches. `/simplify`: one lock rule for the app and the command line, Finder's refusals named, the protection cache kept after a clean. `/security-review` (phases 27 and 28): no high or medium finding; one low hardening item open (the swap check can't fire on the Finder path), in PHASE-28-TESTS.md.
- 2026-12-08: Phase 28 committed locally (74806ca), not pushed; its maintainer checks in PHASE-28-TESTS.md are still open. Phases 24 and 25 are checks by hand and 26 and 29 proposals, so the next build step was phase 11.
- 2026-12-08: Phase 11 built, not released ([PHASE-11-AI-CLUTTER.md](PHASE-11-AI-CLUTTER.md)). AI Clutter gains Claude Code temp files (`/private/tmp/claude-<uid>`, Check first), Claude Code logs, the Claude app's caches and logs, Codex caches, old Cursor Agent versions, opencode logs and the caches of the browser profiles Antigravity and the Chrome DevTools MCP server use; old Claude Code versions and leftover Codex installs move there from Developer Junk. The Claude app's caches, its logs and Claude Code's logs were already found (Safe) under System Junk; each path is now listed once. Agreed with the maintainer: `PathGuard` allows one root outside home, the user's own Claude Code temp folder, only what's inside, only while it's a private folder they own (checked on every move). Tests: TempFolderGuardTests (15), AIClutterTests (10), CaseSensitiveTempTests (1, opt-in), one app wiring test, new fake-home examples and private files; each check proven by breaking it, except two that can't fire (noted in the phase doc). Independent review: five medium items fixed with tests (a link named `claude-<uid>` made by someone else is refused before links are resolved; exact-name skips so other `Claude…` logs and caches stay listed; an open Chrome blocks the AI browser-profile caches); then three more: the Claude walk stays in Chromium's partitions and profiles, Claude Code's logs keep the Claude app's lock, the temp-folder match ignores letter case. A second security read of the guard: a path must go through the temp folder itself (on a case-sensitive disk `CLAUDE-<uid>` is another folder), and only folders named `…-<uid>` outside home and the Applications folders count as temp folders.
- 2026-12-08: `/deep-test` on phase 11 (unreleased; [PHASE-11-AI-CLUTTER.md](PHASE-11-AI-CLUTTER.md), Unit test pass): six bugs fixed, each with a test that failed first. Put back into folders inside the temp folder that are gone was refused (the path kept `/private`); an item gone with its temp folder was reported as refused, not "already gone"; temp titles broke for homes with `.` or `_`; a `claude` logs folder in other letters was listed twice; Codex caches could never show (under 1 MB); two test files read the real `/private/tmp`. Also: Chromium profiles other than Default, and `extensions_crx_cache`, have tests.
- 2026-12-08: Phase 11 `/code-review`, `/simplify` and `/security-review` ([PHASE-11-AI-CLUTTER.md](PHASE-11-AI-CLUTTER.md)). Code review: Put back after a restart now says the temp folder is gone (`GuardError.tempFolderNotYours`), not "never touches this"; AI browser cache rows are titled by tool. Simplify: one comparison key and lookup for temp paths in the guard, one existence check, `skipNames` stored lowercased, the cache walk lists each folder once, `ScanEnvironment.live` takes `tempRoot`; no behaviour change, guard lines proven again by breaking them. Security review: no findings. 183 core tests (4 skipped) and 59 monitor pass, no warnings. Committed on `v2`, not pushed. Waiting on the maintainer: look at AI Clutter in the app, clean and Put back one Claude Code temp item with Claude closed, and phase 28's checks.
- 2026-12-08: Phase 30 built, not released: process origin labels and a Quit on every row of the Memory and Processor lists, and the Battery window's energy list by app with Quit. Tests: ProcessOriginTests (14: paths, origins, what Quit does, the start-time check before SIGTERM, energy math, grouping); the start-time, uid, macOS-folder, own-bundle, `/usr/local` and system menu bar checks each proven by breaking them. Checked on this Mac's real processes (read only): Chrome helpers quit Chrome, macOS services and Dustbunny have no Quit. Not checked: the windows by eye, a real Quit of each kind, an Intel Mac's processor-use fallback, all by the maintainer.
- 2026-12-08: Review of phase 30 (unreleased), each fix with a test that failed without it: a helper another app started (Xcode's compiler run from Terminal with Xcode open) quit Xcode and kept running, now it stops alone (`ProcessOriginTests.testAHelperAnotherAppStartedStopsAlone`); "started by" compared names, which differ for apps like VS Code ("Code"), now bundles (`testAnAppWhoseNameDiffersFromItsBundleIsntItsOwnStarter`); a shell or tool in macOS's folders got SIGTERM though the README promised no Quit there (`testNoQuitForMacOSOtherAccountsOrDustbunny`); an app was looked up again by process ID at confirm, now the row's app object is asked (`testAppQuitAsksOnlyTheAppItShowed`). Added `testSignalStopsARealProcess` (a `sleep` the test starts). Bundle names cached; an update takes about 2 ms with 640 processes.
- 2026-12-08: `/security-review` of phase 30 (unreleased): no findings. Quit can only reach your own processes (Dustbunny runs as you, with no helper); `SIGTERM` goes only to a process ID above 1 whose start time still matches the list, read again right before the signal; the path that decides "macOS's folders" is the kernel's own (`proc_pidpath`: letter case, links and `..` can't fake it); an app is quit only through the object the row showed; no process name or path reaches a shell, AppleScript or `Process`. Noted, not a fix: "Part of macOS" is a label, not proof. A program of yours placed in a folder anyone can write to under `/private/var/db`, or inside a bundle you name `macOS.app`, is labelled so and gets no Quit; it gains nothing it didn't have. If the label ever decides anything, check Apple's code signature instead.
- 2026-12-08: `/code-review` and `/security-review` of phase 30 (unreleased). Security: no finding; hardening applied: another account's process inside an app is labelled as that account's, not "Part of" the app (`ProcessOriginTests.testAnotherAccountsProcessInAnAppIsntPartOfIt`). Code review, each fix with a test that failed without it: menu bar helpers inside an app (Chrome's, Claude's) showed as apps of their own and Quit asked only the helper (`testAMenuBarHelperInsideAnAppIsPartOfIt`; Xcode's Simulator stays an app); work another app started was added to the bundle's energy row (`testWorkAnotherAppStartedIsntInTheBundlesGroup`); energy readings kept across a gap made the first figure an average (`testEnergyStartsAfreshAfterAGap`); an app opened through a linked folder didn't match its helpers (`testAnAppsBundleIsMatchedWithLinksResolved`).
