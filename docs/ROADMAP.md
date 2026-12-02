# Dustbunny 2.0 roadmap

Goal: replace CleanMyMac for everyday use. Open source, downloaded from GitHub as a DMG. No network code, nothing collected, nothing sent.

Branch: `v2` (v1.0.0 is tagged on `main`).

## Ground rules (apply to every phase)

- Scanning only reads. Moving to the Trash goes through `Cleaner` + `PathGuard`, never anything else.
- Permanent actions (simctl delete, Empty Trash, admin maintenance tasks, browser history) get their own confirm that says it can't be undone.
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

1. [ ] Scaffolding: sidebar sections, per-feature models, Full Disk Access check + banner, privacy note, no-network test, sensors target (vendored from exelban/stats, MIT)
2. [ ] Space Map: browse any folder with sizes, off main thread, cancellable, "needs Full Disk Access" marks, trash via PathGuard only
3. [ ] More rules: AI clutter, Application Support caches (Chrome/Discord/Teams/Stremio…), Chrome updater cache, nvm versions, old CLI versions, Xcode build folders, test output, Downloads tool, Trash screen
4. [ ] Applications: uninstaller with leftovers (exact bundle ID match), orphaned leftovers (review only)
5. [ ] Duplicates (hash, keep at least one, skip hardlinks/packages/iCloud placeholders), Similar Images (Vision feature prints)
6. [ ] Login & Background Items, Maintenance (flush DNS, Spotlight reindex, Time Machine local snapshots; admin prompt), simulators remove (permanent, own confirm)
7. [ ] Privacy (browser history/cookies, permanent) and Mail attachments (Full Disk Access)
8. [ ] Permissions viewer (read-only), Screen Cleaning mode
9. [ ] Menu bar monitor: cards + detail windows (memory pressure/swap/top consumers; CPU load/top/uptime/temperature; battery; network)
10. [ ] DMG with drag-to-Applications layout (`make-dmg.sh`), README update

## Left out on purpose

- App Updater, Cloud Cleanup, Email Cleanup, AI assistant: need the network.
- Malware/Protection: not wanted.
- Wi-Fi network name: needs Location permission; show throughput and interface instead.

## Status log

- 2026-12-02: v1.0.0 committed and tagged. CleanMyMac surveyed. Stats v3.1.2 chosen for temperature reading.
