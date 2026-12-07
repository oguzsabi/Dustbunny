# Safety audit, 2026-12-07

Dustbunny moves files to the Trash and runs a few system tools. This audit checked two promises:

1. Nothing is moved or deleted before you act.
2. When you press Clean up or Run, only what you were shown and agreed to happens, and nothing you'd want to keep is lost by accident.

## How it was done

- A first pass over the rules, then two independent read-only reviews of branch `v2`:
  - **A: moving, trashing, restoring.** PathGuard, Cleaner, History, Duplicates, Uninstaller, Space Map, the confirm sheet. Checked with a probe that compiled the real core sources against a fake home and a fake Trash.
  - **B: everything that runs a process or touches system state.** Maintenance, admin commands, Privacy, Login Items, Permissions, Empty Trash, Screen Cleaning, the menu bar.
- No cleanup, Maintenance task or Privacy action ran on real files. Fixes come with tests (`Tests/DustbunnyCoreTests/AuditTests.swift`, plus additions in `CoreTests`, `RulesTests`, `SimulatorsTests` and `SelectionTests`).

Result: no critical findings. 3 high and 9 medium findings, fixed (one small part of B-M2 is still open). 17 low findings: 8 fixed, 9 open and listed below.

## Fixed

### High

| # | What could go wrong | Fix |
|---|---|---|
| H1 | Uninstalling an app could move its data while the app itself stayed (for example when the admin prompt was cancelled), leaving an app with no data. | Apps move first. A file that belongs to an app that didn't move stays, with "Its app stayed, so this stayed too." |
| H2 | "One copy always stays" was checked against the scan, not the disk. If the kept copy had changed or been deleted since, the last copy could go. | Right before moving, the copy that stays must still exist, and for exact duplicates still hash the same as a picked copy. Otherwise nothing moves. |
| H3 | Picks could grow while the confirm sheet was open (a scan finishing in the background), and "Move to Trash" acted on the live selection. | The picks are snapshotted when the sheet opens. Only those move. |

### Medium

| # | What could go wrong | Fix |
|---|---|---|
| A-M1 | PathGuard allowed a folder that *contains* a media library, and pieces inside app bundles, Final Cut, Logic, iMovie, GarageBand and Aperture libraries. | Such folders and bundle pieces are refused. |
| A-M2 | Personal Apple data (Contacts, Calendars, iPhone backups, call history, privacy database, Home, Photos, Wallet, Safari) wasn't protected. | Protected, as are all Apple app containers, except Mail's downloaded attachments, Safari's cookies file and Safari's history files. |
| A-M3 | The Uninstaller pre-picked an app's containers, which can hold documents made in that app. | Containers are "Check first", not pre-picked, with a note. |
| A-M4 | Two installed copies of the same app: uninstalling one took the data the other uses. | Traces are "Check first" and not pre-picked when another copy exists. |
| A-M5 | History could be lost (written only at the end; pruned to 50), so moved items couldn't be put back from the app. | History is saved after every move. Older sessions with items still in the Trash are kept. A failed save says so. |
| B-M1 | Screen Cleaning: a system shortcut could switch apps, and wiping the keyboard then typed into the app behind. | Cleaning mode ends as soon as Dustbunny stops being the active app. |
| B-M2 | Firefox Developer Edition, Nightly and Beta weren't seen as running, so their live cookie and form databases could be moved. | Any Firefox edition locks the shared profiles. The `-wal`/`-shm` companions of the form and cookie databases are included. |
| B-M3 | "Remove unavailable simulators" deleted whatever was unavailable at run time, including simulators whose iOS version was only missing for now. | The confirm names each simulator and warns about that case. Only those IDs are deleted. |
| B-M4 | The admin password dialog didn't say what would run. | Each admin task has a fixed prompt naming it. |

Also fixed, found in the first pass: Mail's downloaded attachments and JetBrains caches (which hold Local History) were "Safe". Both are now "Check first".

### Low, fixed

- Snapshot removal confirm gives the count. A failed snapshot listing says so and disables Run. The cancel check only applies when the command failed. (B-L1, B-L3, B-L4)
- Rebuilding Spotlight or the "Open With" list asks first and says what you lose for a while. (B-L2)
- The Tips card says its simulator command can't be undone. (B-L8)
- Put back refuses history entries from before file IDs were recorded, rather than guessing which Trash item is theirs. (A-L1)
- Mail's area text no longer says attachments always stay on the server; POP accounts are named. (A-L6)
- "Put back until you empty the Trash" now mentions that Finder's 30-day setting and iCloud's Trash empty it on their own. (A-L7)
- A running app's name matches a folder only at a word start, so "Code" no longer locks Xcode's data.

## Open

None of these moves or deletes something you didn't pick.

- **A-L2.** If macOS's Trash fallback doesn't report where an item went, it can't be put back from History. Restoring a root-owned app into Applications fails with Finder advice that doesn't fit a restore.
- **A-L3.** A race between the guard check and the move needs another process to swap a parent folder for a link in between. Not an accident scenario.
- **A-L4.** "Keep one of each" on Similar Images picks many different photos in one click. They're "Check first" and shown in the confirm.
- **A-L5.** Space counts can be too high for APFS clones and hard links, and ignore local snapshots.
- **B-M2, rest.** A single Firefox or Chromium database file can be picked without its companion files.
- **B-L5.** Leaving Maintenance while a password dialog waits loses the "running" state, so a second task can start.
- **B-L6.** Empty Trash also empties other volumes' Trash (as Finder does), and a very large Trash can time out and report failure while Finder keeps going.
- **B-L7.** Chromium's "Web Data" also holds custom search engines; the description doesn't say so.
- **B-L9.** The permissions reader can show slightly stale data, and its database path isn't escaped.
- **B-L10.** Return confirms "Quit" in the menu bar's quit dialog. Quit is graceful and names the app, so this stays.

## Checked and found sound

- **Consent.** Nothing moves without a click on Clean up and the confirm sheet. Opening a screen only reads. ⌘R and Return only scan. A double click on "Move to Trash" can't start two cleans.
- **Nothing is deleted.** There is no `removeItem` or `unlink` in the sources. Everything goes to the Trash through macOS's file APIs. The only permanent actions (Empty Trash, local snapshots, unavailable simulators) each have their own confirm that says it can't be undone; Return doesn't trigger them (checked on macOS 27).
- **PathGuard runs on every move**, on the same resolved path that's then moved. Symlinked parents, `..`, trailing slashes, letter case and Unicode forms are refused or normalised.
- **Put back** never overwrites, only moves items sitting directly in a Trash folder, checks the destination against the guard, and checks the item's file ID.
- **Processes.** Absolute executable paths, fixed arguments, a replaced environment, success judged by exit status. Admin tasks are a closed list with no outside text in them, and macOS shows its own password dialog.
- **Privacy** never touches bookmarks, saved passwords, Firefox `places.sqlite` or Keychains (tested). All privacy items are "Check first" and go through the normal Trash and History path.
- **Permissions** reads the privacy database read-only (tested: the file's bytes don't change).
- **Login Items** only lists; only your own `~/Library/LaunchAgents` items can be picked, and they go to the Trash.

- **The built app, end to end**, on a fake home without Full Disk Access: scan, confirm, Move to Trash (11 items, each with its file ID in History), Put back (all 11 back where they were). Rebuilding Spotlight asks first and Cancel runs nothing.

## Not verified

- Return on the permanent-action alerts on macOS 14 to 26 (checked on macOS 27 only).
- Volumes mounted inside the home folder, and volumes without a Trash.
- iCloud Desktop and Documents placeholders during a clean and a Put back.
- Whether Finder's own Put Back works for items Dustbunny moved.
