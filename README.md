<p align="center">
  <img src="docs/screenshots/icon.webp" width="128" height="128" alt="Dusty, the Dustbunny mascot">
</p>

<h1 align="center">Dustbunny</h1>

<p align="center">
  <b>A Mac cleaner you can undo.</b><br>
  Finds caches, Xcode and npm leftovers, AI model downloads, old projects and apps you don't use, then moves only what you pick to the Trash, where you can put it back. Free, open source, and nothing leaves your Mac.
</p>

<p align="center">
  <a href="https://github.com/oguzsabi/Dustbunny/releases/latest"><img src="https://img.shields.io/github/v/release/oguzsabi/Dustbunny?label=download&color=b48cf2" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-555" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-555" alt="Universal app">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-555" alt="GPL-3.0"></a>
</p>

<p align="center">
  <img src="docs/screenshots/02-results.webp" width="820" alt="Smart Scan results: System Junk, Developer Junk, AI Clutter, Old Projects, Unused Apps and Leftovers, with only safe items picked">
</p>

## Why Dustbunny

- **Safe first.** Scanning only looks. Cleaning moves things to the Trash, never deletes them, and History puts them back. Only caches that rebuild themselves are picked for you; old projects, apps, large files and duplicates wait for you to choose. A [safety audit](docs/SECURITY-AUDIT.md) checked every way it moves files, and each finding is fixed and has a test.
- **Developer and AI clutter.** Xcode DerivedData and device support, simulators, npm, Gradle, VS Code and Cursor caches, old Node versions, `node_modules` in idle projects; Claude Code's temp files, logs and old versions, the Claude app's caches and logs, Codex, Cursor Agent, opencode and AI browser-profile caches, and Hugging Face, Whisper, Ollama and LM Studio models.
- **Private by design.** No analytics, no accounts, nothing about you ever sent. The only thing that talks to the internet is the updater, and only if you say yes: it asks GitHub whether there's a new version. A test fails if networking code appears anywhere else, and no release is built unless it passes. The menu bar helper's day of usage history stays on your Mac, and you can turn it off, clear it, or clean it up like any other item.
- **Free and open source.** No subscription, no trial, no upsell. Every line is here to read.
- **A menu bar helper** shows storage, memory, CPU, battery and network at a glance.

## Install

With Homebrew:

```bash
brew tap oguzsabi/tap
brew trust --cask oguzsabi/tap/dustbunny
brew install --cask dustbunny
```

Homebrew loads casks from other people's taps only after you trust them; the second line trusts only this one. The app can update itself (see [Updates](#updates)); `brew upgrade --cask dustbunny` works too.

Or download it:

1. Download `Dustbunny-<version>.dmg` from the [latest release](https://github.com/oguzsabi/Dustbunny/releases/latest).
2. Open it and drag Dusty into Applications.
3. Open Dustbunny and press **Scan**.

The app is signed with a Developer ID and notarized by Apple, so it opens like any other app. It runs on macOS 14 or later, on Apple silicon and Intel.

Asking an AI agent to set it up? Point it at [docs/FOR-AI-AGENTS.md](docs/FOR-AI-AGENTS.md): how to install, check, update and use the app, and what to ask you first.

## Screenshots

<table>
  <tr>
    <td><img src="docs/screenshots/01-home.webp" alt="Start screen with Dusty and the Scan button"></td>
    <td><img src="docs/screenshots/03-system-junk.webp" alt="System Junk: app caches and logs marked Safe and picked; the Chrome cache is locked until Chrome is quit"></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/04-ai-clutter.webp" alt="AI Clutter: Hugging Face, Whisper and Ollama models, each marked Check first"></td>
    <td><img src="docs/screenshots/05-space-map.webp" alt="Space Map: a ring chart and folder list of the home folder"></td>
  </tr>
</table>

<p align="center">
  <img src="docs/screenshots/06-menu-bar.webp" width="380" alt="Menu bar helper: storage, memory, processor, battery and network">
</p>

Screenshots show a demo home folder, not a real one.

## Privacy

- **Nothing about you leaves your Mac.** No analytics, no accounts, no crash reports. The only network code is the updater, in one file ([Updater.swift](Sources/Dustbunny/Updater.swift)): it asks GitHub for the latest release, and downloads it when you press Install. It asks first, on the home screen, whether to check once a day; until you say yes it sends nothing unless you press Check now. GitHub sees your network address, as with any download. A test (`PrivacyTests`) fails if networking APIs appear in any other file or the updater names any host but GitHub, and `release.sh` won't build a release unless the tests pass.
- **It doesn't read your stuff.** It looks at file names, sizes and dates. It reads file contents only to compare duplicates and to recognise look-alike photos, on your Mac, with Apple's own Vision framework.
- **It keeps almost nothing:** your settings and a list of past cleanups (so you can put things back), both stored only on this Mac.
- **Open source.** Every line is here to check.

## How it stays safe

- **Scanning only reads.** Nothing changes until you press Clean up and confirm. Only what the confirm showed moves, even if a scan adds more while it's open.
- **Nothing is deleted.** Everything goes to the Trash. History can put it back until the Trash is emptied (Finder's 30-day setting and iCloud's Trash can do that on their own).
- **Only "Safe" things are picked for you**: caches, logs and build data that rebuild themselves or that nothing needs, and only by Smart Scan, never while their app is open. Every tool with its own scan opens with nothing picked. Anything marked "Check first" (old projects, old versions of tools, apps, archives, large files, duplicates) is never picked for you. The Uninstaller picks only the app, when you tick it or choose “Uninstall with Dustbunny” for it in Finder. The confirm has a box, off until you tick it, to move the app's data too; the list then shows every file that goes, and data another installed app uses is left out. The app moves first: if it stays, its files stay too.
- **What macOS protects needs your password.** App Store apps (iMovie, Keynote) and files made with `sudo` belong to macOS's system account. They can't be picked (a lock shows instead); their own "Move to Trash…" button names the item, then asks Finder to move it to the Trash, and Finder asks for your password. Dustbunny never sees it. Your own read-only or locked files aren't greyed out and go through Clean up as before. To bring a protected item back, use Put Back in Finder's Trash. With Dustbunny's helper on (below), the button reads "Move to Trash…", no password is needed, and History can put it back.
- **The helper, only if you allow it.** Settings → Permissions → “Remove protected items without a password” can register a small helper, also named Dustbunny, that runs as root. macOS asks an administrator to allow it once in System Settings → General → Login Items & Extensions; after that, protected items go to your own Trash and come back from History, and Flush DNS, Rebuild Spotlight and Free memory run, without the password. What it can do is a fixed list, and it checks every request itself:
  - It only answers Dustbunny signed by the same developer, and only for an administrator account.
  - It moves a whole app inside an Applications folder, or an item in your home folder the same guard allows, that belongs to macOS's system account, to your Trash on the same disk. It never deletes, never overwrites, never touches Dustbunny itself, and refuses links, items that change while it works, and what macOS locks or protects.
  - Put back only returns an item from your Trash to the place History names, after the same checks, and never replaces what's there.
  - Maintenance runs the same programs with fixed arguments and no shell. Removing Time Machine snapshots can't be undone, so it always asks for the password.
  - Every request is logged with who asked and the result: `log show --last 1h --info --predicate 'subsystem == "com.oguzsabitay.dustbunny.helper"'`.
  - It starts only when Dustbunny asks it something and quits when idle. Turn it off with the same switch, or in Login Items; everything then works with the password as before. Turn it off before you delete Dustbunny, so macOS forgets it.
- **Apps must be closed.** If the app that owns a cache is open, the item is locked ("Xcode is open") with a button right there to quit it, and this is checked again right before moving. The button asks the app to quit the normal way, so it can ask you to save; nothing is force quit. If the app stays open, Dustbunny says so and can bring it forward. One exception: background extensions (Finder, widgets, sharing), which macOS runs on its own and you can't quit, don't stop you from removing their app or a deleted app's data. The app and its menu bar helpers do.
- **Path guard.** Every move goes through `PathGuard`, which refuses anything outside your home folder and the Applications folders (one exception: what's inside your own Claude Code temp folder, `/private/tmp/claude-<your user number>`, never the folder itself, and only while it's a real folder that you own and no one else can write to), your main folders themselves (Documents, Library, …), Keychains, iCloud Drive, Mail, Messages, Preferences (one exception: files named the way automated tests name their settings, a name with no dot and a random ID), SSH keys, your Contacts, Calendars, iPhone backups, Safari and other Apple app data (and anything inside them; the exceptions are Safari's history and cookies files and the attachments Mail downloaded, which Privacy and Mail Attachments offer as "Check first"), and the Photos, Music and TV libraries (and anything inside them), plus any folder that holds one of those libraries. Apps and Final Cut, Logic, iMovie and GarageBand libraries can only move whole, never a piece from inside. It resolves symlinks so a link can't point it elsewhere.
- **Duplicates keep one copy.** You can't pick every copy of a file. Each group suggests which one to keep, and you can keep the oldest or newest instead. Right before cleaning, the copy that stays must still be on disk and unchanged, or nothing moves.
- **Cleaning never uses `rm` or a shell.** Moving to the Trash is done by macOS's file APIs. The only commands are Maintenance's fixed system tools (tmutil, mdutil, simctl, dscacheutil…), with fixed arguments and no text from you in them. They change something only when you press Run; opening Maintenance just lists snapshots and simulators. The menu bar helper only reads, with fixed arguments: `ps` for its top-apps lists, `top` for the memory of macOS's own processes, `nettop` for each app's network traffic and `system_profiler` for the battery's health. Its Quit button sends only the normal stop request, to your own processes, after checking the process is still the one listed. The ones that need admin rights go through `osascript`'s `do shell script … with administrator privileges`, so macOS shows its own password dialog and Dustbunny never sees the password. With Dustbunny's helper on (Settings → Permissions), Flush DNS, Rebuild Spotlight and Free memory run through it instead, as the same fixed programs and arguments with no shell; removing snapshots can't be undone, so it always asks for the password. Anything that can't be undone says so and asks first, naming what goes (the snapshot count, each simulator). The Spotlight and "Open With" rebuilds ask first too.
- **Databases go with their journals.** A browser database picked for cleaning takes its `-wal`, `-shm` and `-journal` files along, and Put back brings them all back.
- **History is saved as items move**, so a crash mid-clean doesn't lose track of what went to the Trash.
- **Audited.** See [docs/SECURITY-AUDIT.md](docs/SECURITY-AUDIT.md) for what was checked, what was fixed, and the test that keeps each fix in place.

## What's inside

- **Smart Scan**: System Junk, Developer Junk, AI Clutter, Old Projects, Unused Apps and Leftovers in one go. Only "Safe" items are picked for you.
- **Clean up**: System Junk (app caches, logs, caches inside app data, Dustbunny's own usage history), Developer Junk (Xcode, simulators, npm, Gradle, VS Code/Cursor, old nvm Node versions), AI Clutter (each tool's temp files, caches and logs: Claude Code temp files, logs and old versions, the Claude app's caches and logs, Codex, Cursor Agent, opencode, the browsers Antigravity and the Chrome DevTools MCP server drive; and Hugging Face, PyTorch, Whisper, Ollama, LM Studio models; never their sessions, projects, chats, history or settings, and Claude Code's temp files are "Check first" because running sessions use them), Old Projects (node_modules and build folders in idle projects), Mail Attachments, Trash.
- **Applications**: Uninstaller (an app and, if you tick the box, the files it keeps, matched by bundle ID), Unused Apps, Leftovers (data of apps you deleted, a card per app, and settings files that automated tests left behind; there whenever you want to clean it; the Uninstaller shows how much there is), Login & Background items. Right-click an app in Finder and choose **Uninstall with Dustbunny** (in the menu itself or under Services) to open the Uninstaller with that app on top and picked; nothing moves until you confirm. It only works for apps the Uninstaller lists (macOS lets other programs send the same request, and that's all it can do: untick the app if you didn't ask), and you can turn it off in System Settings → Keyboard → Keyboard Shortcuts → Services. Delete an app any way you like (drag it to the Trash, another tool) and Dustbunny notices it leaving the Applications folders, while it runs, or at its next start. If the app left files in your Library, a note under the menu bar icon offers to review them (a macOS notification when the icon is hidden, the one time Dustbunny asks to send notifications). Review lists them on the Leftovers screen as "Check first", none picked (an app's data doesn't rebuild itself, so only you pick it); nothing moves until you clean up and confirm. An app uninstalled in Dustbunny without its data gets the same offer. Settings can turn the note off; Leftovers still lists the files.
- **Clutter**: Large Files (over 50 MB, anywhere in your home folder but Library, hidden folders and what tools build or download by themselves; a file in a project says which; grouped by kind, size or when you last used them; and installers of apps you already have, wherever they are), old Downloads, Duplicates (one copy always stays), Similar Images (with a suggested best photo), and the **Space Map**, a folder-by-folder explorer of any folder or the whole disk.
- **Care**: Maintenance (flush DNS, rebuild Spotlight and "Open With", remove Time Machine local snapshots and unavailable simulators), Privacy (browser history, cookies, form data, the tabs from last time, and the Apple menu's recent items; never bookmarks or passwords), Permissions (who may use your camera, microphone, screen, files; read-only), Screen Cleaning mode, Tips.
- **History**: your last 50 cleanups, with "Put back" while their items are still in the Trash. Once its items are out of the Trash (it was emptied, say) a cleanup says "No longer in the Trash" instead of offering a Put back that can't work: Dustbunny keeps no copy anywhere else. One you put back says "Already put back". Empty Trash is off when there's nothing to empty, in your Trash, iCloud Drive's or another drive's; without Full Disk Access Dustbunny can't tell, so it stays on.
- **Alerts**: a note when the Trash holds over 2 GB or the disk is nearly full, told once; each can be turned off in Settings.
- **Scheduled scan**, off until you turn it on in Settings: the Smart Scan every day, week or month while Dustbunny runs (one missed while it was closed is made up later), and a note when it finds 1 GB or more of the "Safe" kind. It only tells: nothing is picked or listed, and "Show me" scans again in front of you. It keeps the date of the last scan, not what it found. It waits in Low Power Mode, while the Mac is hot and while you scan or clean, and never makes macOS ask for anything: without Full Disk Access it leaves out project folders in Documents, Desktop, Downloads, cloud folders and other drives, and tools' folders that are links into one of those.
- **Menu bar**: storage, memory (pressure, swap, top apps), CPU (load, cores, temperature, uptime, top apps), battery (macOS's own maximum capacity and condition, cycles, power, the apps using the most energy) and network (the apps sending and receiving the most). The figures are macOS's own: memory as in Activity Monitor, battery health as in System Settings. How each was checked, and what can't be, is in [docs/PHASE-39-ACCURATE-FIGURES.md](docs/PHASE-39-ACCURATE-FIGURES.md). Each process in the top lists says where it comes from ("Part of Google Chrome", "Started by Terminal", "Part of macOS") and has a Quit button when it can be quit: an app is asked to quit normally, so it can ask you to save first; a helper quits its app (or stops alone when another app started it, like a compiler run from Terminal); your own background tools get the normal request to stop. Programs in macOS's own folders (its services, shells, system tools) and other accounts' processes have no Quit, and nothing is force quit. Freeze keeps a list's rows in place while their figures keep updating. The live figures are measured while a window or the menu is open. Usage history, on by default, takes one quiet reading a minute in the background (about 50 ms of processor time, and 0.4 s more every tenth minute, for the memory of macOS's own processes) and keeps a day of it on your Mac, so the Memory, Processor, Battery and Network windows show the last hour, 6 hours or day: the whole Mac's line and the apps that used the most; click an app to see its own line. It's saved in `~/Library/Application Support/Dustbunny/Usage History`, listed in System Junk as "Check first", and Settings can turn it off or clear it. A window opened from one of its cards is placed beside the menu bar window, never under it; if the screen has no room for both, the menu bar window closes. Any of free space, processor, memory, network and battery can show in the menu bar, side by side, with or without the bunny. Turn it off in Settings.
- **Getting around**: the sidebar keeps Smart Scan, Space Map, Uninstaller and History, then **Tools**, a page of every tool as a card with a line on what it does, and the three tools you used last. Those rows stay where they are while the app is open, so clicking one never moves it; a tool not listed yet goes on top, in place of the one used longest ago. A screen opened from another one (a Smart Scan card, a tool card) has a back button at the top left (⌘[); past two steps a breadcrumb shows the way back.
- **Settings** (⌘, or the bottom of the sidebar): updates, open at login (only the menu bar helper starts), the Dock icon (off by default: it shows while a window is open), menu bar figures, uninstalling from Finder, scheduled scan, usage history, project folders, hidden items.
- **Updates**: one click. See [Updates](#updates).
- **Command line**: `dustbunny scan` prints what a scan finds, for scripts and AI agents. It only reads.
- **Light on your Mac**: Dusty, the scan button and the sparkles move with Core Animation, which the system draws, so an open main window costs next to nothing. With Reduce Motion on (in Accessibility settings), Dusty and the scan button hold still. With only the menu bar item running, Dustbunny reads just the figures it shows there and redraws nothing else, and closed monitor windows let go of their views.

## Updates

When a new version is out, "Update to …" shows in the sidebar, the menu bar window and Settings. **Install and restart** downloads it from this repository's GitHub release, checks that it is signed by the same developer as the copy you're running (and is the version GitHub listed), puts it in place of the old one and opens it again. Settings and History stay.

- Dustbunny asks once, on the home screen, whether to check once a day. Change it in Settings → Updates, where **Check now** always works.
- It can't replace itself when it runs from the disk image or a folder you can't write to; it says so, and **Download it myself** opens the release page.
- A copy you built yourself isn't signed by the developer, so it can't check a download and won't update itself.
- To install it, Dustbunny opens the disk image with macOS's `hdiutil` (fixed arguments, read-only, hidden from Finder) and detaches it again.

## Command line

`dustbunny scan` runs the Smart Scan from Terminal and prints what it finds. It only reads; to clean, open the app.

```bash
dustbunny scan                               # a summary per area and the largest finds
dustbunny scan --json                        # every find, as JSON for scripts and AI agents
dustbunny scan --area downloads,large-files  # other areas, or --area all
```

From version 2.1.0, Homebrew puts `dustbunny` on your PATH. With the DMG, link it once (add `~/.local/bin` to your PATH if it isn't):

```bash
mkdir -p ~/.local/bin && ln -s /Applications/Dustbunny.app/Contents/MacOS/Dustbunny ~/.local/bin/dustbunny
```

It uses the project folders and hidden items you set in the app. macOS gives it the access of the app you run it from (Terminal, iTerm or an agent's app), not Dustbunny's Full Disk Access. The JSON carries a `schemaVersion`; within one version, fields are only added. [docs/FOR-AI-AGENTS.md](docs/FOR-AI-AGENTS.md#scan-from-the-command-line) lists them.

## Full Disk Access

Dustbunny works without it. With it, Dustbunny can also see Mail attachments, Safari data, other apps' containers, the Trash and the permissions list, and the Space Map can measure everything without macOS asking folder by folder. Turn it on in Settings → Permissions: Dustbunny opens the right page of System Settings with a small guide next to it, and you drag its icon into the list (or turn it on if it's already there).

The same card has every other switch macOS keeps for Dustbunny: the helper, open at login, notifications and asking Finder. They show what macOS has now, also when you change one in System Settings while Dustbunny is open. macOS lets an app change only some of them itself; for the others the guide shows what to do. The guide reads where the System Settings window is, never what's in it, and needs no permission.

Without it, Dustbunny skips the folders macOS guards (Desktop, Documents, Downloads, other apps' data, the Music and Photos libraries) until you choose to look inside one, so a scan never stalls on a permission dialog.

## Build from source

```bash
scripts/build-app.sh
open build/Dustbunny.app
```

Needs macOS 14+ and Xcode (or the Command Line Tools). Copy `build/Dustbunny.app` to `/Applications` if you want to keep it.

`build-app.sh` signs with the best certificate in your keychain: Developer ID Application, else Apple Development, else ad-hoc. With a real certificate macOS remembers folder permissions across rebuilds. `UNIVERSAL=1` builds for Apple silicon and Intel.

To make a signed, notarized release, see [docs/RELEASING.md](docs/RELEASING.md).

## Layout

- `Sources/DustbunnyCore`: rules, scanner, path guard, cleaner, history. No UI.
- `Sources/Dustbunny`: the SwiftUI app. `Monitor/` is the menu bar helper; `CLI.swift` is `dustbunny scan`.
- `Sources/DustbunnySensors`: reads the temperature sensors and the processor's temperature through IOKit.
- `Tests`: run `swift test`. Tests use a fake home folder and a fake Trash. `DUSTBUNNY_VOLUME_TESTS=1 swift test --filter VolumeTests` also runs the disk image tests, which mount a small image inside the fake home and use its own Trash.
- `scripts/build-app.sh` builds and signs the app; `scripts/make-dmg.sh` makes the drag-to-Applications disk image; `scripts/release.sh` does both and notarizes. `scripts/demo-home.sh` builds a fake home folder for screenshots.

## Credits

Dustbunny builds on other people's work and ideas. Thank you to:

- **[CleanMyMac](https://macpaw.com/cleanmymac)** by MacPaw, the feature and behaviour reference for Dustbunny 2: which tools a Mac cleaner should have and how each one works. We studied the app and wrote everything in Dustbunny ourselves; no code, images, sounds, text or cleanup rules come from it. What we learned, and where Dustbunny does things differently, is in [docs/CLEANMYMAC-REFERENCE.md](docs/CLEANMYMAC-REFERENCE.md). CleanMyMac is a trademark of MacPaw; Dustbunny is not affiliated with or endorsed by MacPaw.
- **[freedomtan/sensors](https://github.com/freedomtan/sensors)** by Koan-Sin Tan. Dustbunny's temperature reader (`Sources/DustbunnySensors/Temperatures.m`) is based on it, reduced to temperatures only. BSD 3-Clause License; the full text is in [ThirdParty/freedomtan-sensors-LICENSE.txt](ThirdParty/freedomtan-sensors-LICENSE.txt), and the app carries it too, in Dustbunny > About Dustbunny.
- **[Stats](https://github.com/exelban/stats)** by Serhiy Mytrovtsiy, the open-source menu bar monitor. It was our first choice for reading temperatures and led us to freedomtan/sensors, which Stats builds on too.

## License

Copyright (C) 2026 Oguz Sabitay

Dustbunny is free software under the [GNU General Public License v3.0](LICENSE). You may use, change and share it, including copies you charge for, as long as what you share stays open source under the same license.
