# Dustbunny

A small, friendly, open-source Mac cleaner. Dusty the dust bunny finds caches, dev leftovers, old downloads, duplicates and apps you don't use, and moves what you pick to the Trash. A menu bar helper shows storage, memory, CPU, battery and network at a glance.

## Install

Download `Dustbunny-<version>.dmg` from the [Releases](../../releases) page, open it, and drag Dusty into Applications.

## Privacy

- **Nothing leaves your Mac.** There is no network code at all: no analytics, no accounts, no update checks. A test (`PrivacyTests`) fails if networking APIs appear in the source, and `release.sh` won't build a release unless the tests pass.
- **It doesn't read your stuff.** It looks at file names, sizes and dates. It reads file contents only to compare duplicates and to recognise look-alike photos, on your Mac, with Apple's own Vision framework.
- **It keeps almost nothing:** your settings and a list of past cleanups (so you can put things back), both stored only on this Mac.
- **Open source.** Every line is here to check.

## Full Disk Access

Dustbunny works without it. With it, Dustbunny can also see Mail attachments, Safari data, other apps' containers, the Trash and the permissions list, and the Space Map can measure everything without macOS asking folder by folder. Turn it on in System Settings → Privacy & Security → Full Disk Access; the app's "Show me how" walks you through it.

Without it, Dustbunny skips the folders macOS guards (Desktop, Documents, Downloads, other apps' data, the Music and Photos libraries) until you choose to look inside one, so a scan never stalls on a permission dialog.

## Build and run

```bash
scripts/build-app.sh
open build/Dustbunny.app
```

Needs macOS 14+ and Xcode (or the Command Line Tools). Copy `build/Dustbunny.app` to `/Applications` if you want to keep it.

`build-app.sh` signs with the best certificate in your keychain: Developer ID Application, else Apple Development, else ad-hoc. With a real certificate macOS remembers folder permissions across rebuilds. `UNIVERSAL=1` builds for Apple silicon and Intel.

## Releasing on GitHub

Downloaded apps must be signed with a **Developer ID Application** certificate and notarized by Apple, or macOS blocks them.

One-time setup:

1. Create the certificate: Xcode → Settings → Accounts → your team → Manage Certificates → + → Developer ID Application. (Only the account holder can create one.)
2. Make an app-specific password at [account.apple.com](https://account.apple.com) → Sign-In and Security → App-Specific Passwords, then save it for notarization:
   ```bash
   xcrun notarytool store-credentials notary --apple-id <your Apple ID> --team-id <your team ID>
   ```
   Your team ID is in Xcode → Settings → Accounts, or at [developer.apple.com](https://developer.apple.com/account) → Membership details. To keep it out of the repo, put it in `scripts/release.local` (git-ignored) as `TEAM_ID=XXXXXXXXXX`; `release.sh` then prints this command with your ID filled in.

Each release:

1. Bump `VERSION`.
2. `scripts/release.sh` builds a universal app, signs it with hardened runtime, notarizes and staples the app, makes the drag-to-Applications DMG (`scripts/make-dmg.sh`), then notarizes and staples that too: `build/Dustbunny-<version>.dmg`. The first run may ask you to let Terminal control Finder, which arranges the DMG window.
3. Attach the DMG to a GitHub release (the script prints the `gh release create` command).

Not on the Mac App Store: App Store apps must be sandboxed, and a sandboxed app can't clean other apps' caches.

## Screens

- **Smart Scan**: System Junk, Developer Junk, AI Clutter, Old Projects, Unused Apps and Leftovers in one go. Only "Safe" items are picked for you.
- **Clean up**: System Junk (app caches, logs, caches inside app data), Developer Junk (Xcode, simulators, npm, Gradle, VS Code/Cursor, old nvm Node and Claude Code versions), AI Clutter (Hugging Face, PyTorch, Whisper, Ollama, LM Studio), Old Projects (node_modules and build folders in idle projects), Mail Attachments, Trash.
- **Applications**: Uninstaller (an app plus the files it keeps, matched by bundle ID), Unused Apps, Leftovers from removed apps, Login & Background items.
- **Clutter**: Large Files, old Downloads, Duplicates (one copy always stays), Similar Images, and the **Space Map**, a folder-by-folder explorer of any folder or the whole disk.
- **Care**: Maintenance (flush DNS, rebuild Spotlight and "Open With", remove Time Machine local snapshots and unavailable simulators), Privacy (browser history, cookies, form data; never bookmarks or passwords), Permissions (who may use your camera, microphone, screen, files; read-only), Screen Cleaning mode, Tips.
- **History**: your last 50 cleanups, with "Put back".
- **Menu bar**: storage, memory (pressure, swap, top apps), CPU (load, cores, temperature, uptime, top apps), battery (health, cycles, power) and network. It measures while you have it open. Next to the icon it can show one figure (free space, processor, memory, network or battery) or nothing. Turn it off in Settings.
- **Settings** (⌘,): project folders, menu bar, hidden items.

## How it stays safe

- **Scanning only reads.** Nothing changes until you press Clean up and confirm.
- **Nothing is deleted.** Everything goes to the Trash. History can put it back until you empty the Trash.
- **Only "Safe" things are picked for you**: caches and build data that rebuild themselves. Anything marked "Check first" (old projects, apps, archives, large files, duplicates) is never picked for you. The Uninstaller picks an app's files only when you pick the app.
- **Apps must be closed.** If the app that owns a cache is open, the item is locked ("Quit Xcode first"), and this is checked again right before moving.
- **Path guard.** Every move goes through `PathGuard`, which refuses anything outside your home folder and the Applications folders, your main folders themselves (Documents, Library, …), Keychains, iCloud Drive, Mail, Messages, Preferences, SSH keys and media libraries (and anything inside them). It resolves symlinks so a link can't point it elsewhere.
- **Duplicates keep one copy.** You can't pick every copy of a file; the check runs again right before cleaning.
- **Cleaning never uses `rm` or a shell.** Moving to the Trash is done by macOS's file APIs. The only commands are Maintenance's fixed system tools (tmutil, mdutil, simctl, dscacheutil…), with fixed arguments and no text from you in them. They change something only when you press Run; opening Maintenance just lists snapshots and simulators. The menu bar helper reads `ps` for its top-apps list. The ones that need admin rights go through `osascript`'s `do shell script … with administrator privileges`, so macOS shows its own password dialog and Dustbunny never sees the password. Anything that can't be undone says so and asks first.

## Layout

- `Sources/DustbunnyCore`: rules, scanner, path guard, cleaner, history. No UI.
- `Sources/Dustbunny`: the SwiftUI app. `Monitor/` is the menu bar helper.
- `Sources/DustbunnySensors`: reads temperature sensors through IOKit.
- `Tests`: run `swift test`. Tests use a fake home folder and a fake Trash.
- `scripts/build-app.sh` builds and signs the app; `scripts/make-dmg.sh` makes the drag-to-Applications disk image; `scripts/release.sh` does both and notarizes.

## Credits

Temperature reading follows the approach of [freedomtan/sensors](https://github.com/freedomtan/sensors) (BSD 3-Clause, see `ThirdParty/freedomtan-sensors-LICENSE.txt`), which [exelban/stats](https://github.com/exelban/stats) also builds on.

## License

Copyright (C) 2026 Oguz Sabitay

Dustbunny is free software under the [GNU General Public License v3.0](LICENSE). You may use, change and share it, including copies you charge for, as long as what you share stays open source under the same license.
