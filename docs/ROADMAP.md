# Dustbunny 2.0 roadmap

Goal: replace CleanMyMac for everyday use. Open source, downloaded from GitHub as a DMG. No network code, nothing collected, nothing sent.

Branch: `v2` (v1.0.0 is tagged on `main`).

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

## Left out on purpose

- App Updater, Cloud Cleanup, Email Cleanup, AI assistant: need the network.
- Malware/Protection: not wanted.
- Wi-Fi network name: needs Location permission; show throughput and interface instead.

## Status log

- 2026-12-02: v1.0.0 committed and tagged. CleanMyMac surveyed. Stats v3.1.2 chosen for temperature reading (later replaced by freedomtan/sensors, BSD-3; see README).
- 2026-12-02: Space Map (SpaceMap.swift, realpath-based paths, opendir check for hidden folders). Trash screen.
- 2026-12-02: New rules: caches inside app data (Chromium/Electron cache folders, crx_cache, stremio-cache), old Node (nvm, keeps default alias + newest), old Claude Code versions (keeps linked + newest), Codex install leftovers, Hugging Face/PyTorch/Whisper/Ollama/LM Studio, Xcode `build/`, test output, old Downloads, Mail attachments. Uninstaller with exact bundle-ID traces (name matches marked "check"); orphaned leftovers skip Containers without Full Disk Access to avoid repeated prompts.
- 2026-12-02: Duplicates, Similar Images (Vision), Login & Background items (launch agents; yours can go to the Trash), Maintenance (fixed-argument tools; admin ones through osascript's password dialog), Privacy (Chromium/Firefox/Safari history, cookies, form data; never bookmarks, passwords or Firefox places.sqlite), Permissions viewer (TCC.db read-only, needs Full Disk Access), Screen Cleaning mode, menu bar monitor (tests in Tests/MonitorTests), DMG window (`scripts/make-dmg.sh`). Finder styling of the DMG and the menu bar popover not yet checked by eye.
- 2026-12-03: v2.0.1 after a full correctness, security and simplify review: stricter guard (any letter case, media libraries), Put back only from the Trash, nested picks moved once, Uninstaller matching tightened, admin tasks as a fixed list, about 30 cleanups.
- 2026-12-03: v2.0.2: picks inside a folder that stays are listed as staying; totals count them once; tests for the guard and the every-copy check in Clean.
