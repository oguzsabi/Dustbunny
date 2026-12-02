# Dustbunny

A small, friendly Mac cleaner. Dusty the dust bunny scans for caches, dev leftovers and things you don't use, and moves what you pick to the Trash.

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
   xcrun notarytool store-credentials notary --apple-id <your Apple ID> --team-id DT5FMCGT6G
   ```

Each release:

1. Bump `VERSION`.
2. `scripts/release.sh` builds a universal app, signs it with hardened runtime, puts it in a DMG, notarizes and staples it: `build/Dustbunny-<version>.dmg`.
3. Attach the DMG to a GitHub release (the script prints the `gh release create` command).

Not on the Mac App Store: App Store apps must be sandboxed, and a sandboxed app can't clean other apps' caches.

## Screens

- **Smart Scan**: scans System Junk, Developer Junk, Old Projects and Unused Apps in one go. Only "Safe" items are picked for you.
- **Large Files**: separate scan of Downloads, Desktop, Documents, Movies, Music and Pictures (macOS asks for permission per folder).
- **Tips**: space that's better cleared by the app that owns it (simulators, Docker, Homebrew, Photos, Messages, Spotlight, wallpapers).
- **History**: every cleanup, with "Put back".
- **Settings** (⌘,): which folders hold your projects; un-hide items you hid.

## How it stays safe

- **Scanning only reads.** Nothing changes until you press Clean up and confirm.
- **Nothing is deleted.** Everything goes to the Trash. History can put it back until you empty the Trash.
- **Only "Safe" things are picked for you**: caches and build data that rebuild themselves. Anything marked "Check first" (old projects, apps, archives, large files) is never picked for you.
- **Apps must be closed.** If the app that owns a cache is open, the item is locked ("Quit Xcode first"), and this is checked again right before moving.
- **Path guard.** Every move goes through `PathGuard`, which refuses anything outside your home folder and the Applications folders, your main folders themselves (Documents, Library, …), Keychains, iCloud Drive, Mail, Messages, Preferences, SSH keys and media libraries. It resolves symlinks so a link can't point it elsewhere.
- **No sudo, no `rm`, no shell commands.** Tips copy a command for you to run yourself.

## Layout

- `Sources/DustbunnyCore`: rules, scanner, path guard, cleaner, history. No UI.
- `Sources/Dustbunny`: the SwiftUI app.
- `Tests/DustbunnyCoreTests`: run `swift test`. Tests use a fake home folder and a fake Trash.
