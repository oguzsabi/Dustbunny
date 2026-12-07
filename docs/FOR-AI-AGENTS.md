# Dustbunny for AI agents

This page is for AI agents (Claude, Codex and others) that help a person on their Mac: install Dustbunny, check it, keep it up to date, and help the person use it. If you are working on Dustbunny's own code, read [AGENTS.md](../AGENTS.md) instead.

## What to know first

- Dustbunny is a Mac app with a window and a menu bar helper. It has no command-line tool yet (proposed as roadmap phase 27), so cleaning happens in the app.
- It needs macOS 14 or later. One download runs on Apple silicon and Intel.
- It has no network code: no accounts, no analytics, no update checks. It never updates itself.
- Scanning only reads. Cleaning moves things to the Trash, never deletes them, and History can put them back.
- The person stays in charge. Help them scan and understand the results. Move nothing without their yes.

## Install

If the person uses Homebrew, this is the simplest way. Ask before you trust the tap: it lets Homebrew load this one cask from the maintainer's own tap.

```bash
brew tap oguzsabi/tap
brew trust --cask oguzsabi/tap/dustbunny
brew install --cask dustbunny
```

Homebrew checks the download against the checksum in the cask. You can still check the app as below, at `/Applications/Dustbunny.app`. Update with `brew upgrade --cask dustbunny`; uninstall with `brew uninstall --cask dustbunny` (ask first).

Without Homebrew, download the DMG from the latest GitHub release. With the GitHub CLI:

```bash
dir=$(mktemp -d)
gh release download --repo oguzsabi/Dustbunny --pattern 'Dustbunny-*.dmg' --dir "$dir"
```

Without it, ask GitHub's API for the download link:

```bash
dir=$(mktemp -d)
url=$(curl -fsSL https://api.github.com/repos/oguzsabi/Dustbunny/releases/latest | grep -o 'https://[^"]*Dustbunny-[^"]*\.dmg' | head -1)
curl -fL -o "$dir/$(basename "$url")" "$url"
```

Open the disk image without showing it in Finder:

```bash
dmg=$(ls "$dir"/Dustbunny-*.dmg)
hdiutil attach -nobrowse -readonly -mountpoint "$dir/mnt" "$dmg"
```

Newer macOS versions print a warning that `hdiutil attach` and `detach` are deprecated. They still work, and they also work on macOS 14.

Check the app before copying it:

```bash
spctl -a -vv "$dir/mnt/Dustbunny.app"
codesign --verify --deep --strict "$dir/mnt/Dustbunny.app" && echo "signature ok"
```

`spctl` must say `accepted`, `source=Notarized Developer ID` and `origin=Developer ID Application: Oguz Sabitay`. If it says anything else, stop, copy nothing, and tell the person.

If `/Applications/Dustbunny.app` is already there, follow [Update](#update) instead. Otherwise, copy it in, then close the disk image:

```bash
ditto "$dir/mnt/Dustbunny.app" /Applications/Dustbunny.app
hdiutil detach "$dir/mnt"
```

Open it:

```bash
open -b com.oguzsabitay.dustbunny
```

The app is notarized, so it opens like any other app. Never remove its quarantine flag (`xattr -d com.apple.quarantine`) and never turn off Gatekeeper to open it. If macOS refuses to open it, something is wrong: tell the person.

## Check the version

```bash
defaults read /Applications/Dustbunny.app/Contents/Info CFBundleShortVersionString
gh release view --repo oguzsabi/Dustbunny --json tagName --jq .tagName
```

The first prints the version installed, the second the latest release (`v` plus the version).

## Update

Dustbunny never checks for updates. If it came from Homebrew, run `brew upgrade --cask dustbunny`. Otherwise:

1. Download and check the new DMG as in [Install](#install).
2. Quit the app if it is running:
   ```bash
   pgrep -x Dustbunny >/dev/null && osascript -e 'tell application id "com.oguzsabitay.dustbunny" to quit'
   ```
3. Ask the person before you replace the old copy. Then move it to the Trash with Finder, so it can be put back:
   ```bash
   osascript -e 'tell application "Finder" to delete POSIX file "/Applications/Dustbunny.app"'
   ```
4. Copy the new app in, close the disk image and open the app, as in [Install](#install).

Settings and History live outside the app, so an update keeps them.

## Help the person use it

You can open the app, explain each screen, and walk the person through a cleanup. If you can see and control the screen (computer use or similar), you can press Scan and read the results for them.

1. **Scan.** Press **Scan** on the start screen. A Smart Scan covers System Junk, Developer Junk, AI Clutter, Old Projects, Unused Apps and Leftovers. Scanning only reads, so it's always safe.
2. **Review.** Only items marked **Safe** are picked: caches and build data that rebuild themselves. Items marked **Check first** (old projects, apps, archives, large files, duplicates, AI models) are never picked for the person. Tell them what each one is and let them decide.
3. **Clean.** **Clean up** opens a confirm sheet listing what will move. **Move to Trash** moves it.
4. **Undo.** **History** lists the last 50 cleanups. **Put back** returns an item from the Trash until the Trash is emptied.

Rules for agents:

- **Ask before every action that changes something**, and say what it changes: **Clean up** and **Move to Trash** on any screen (the Uninstaller and Privacy included), Maintenance **Run**, removing simulators or snapshots, and **Empty Trash**. A yes covers only what you named.
- **Never pick a Check first item on your own.** Name it and its size, and let the person choose.
- **Removing simulators, removing Time Machine snapshots and emptying the Trash can't be undone.** Say so when you ask.
- **Passwords are the person's.** Some Maintenance tasks show macOS's own password dialog. The person types the password, never you.
- **Locked items** ("Quit Xcode first") unlock when the person quits that app. Don't quit their apps without asking.

## Full Disk Access

Dustbunny works without it. With it, it can also see Mail attachments, Safari data, other apps' containers, the Trash and the permissions list, and scans don't stop at folders macOS guards.

Only the person can grant it. You may open the right settings page and explain what to do:

```bash
open "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
```

They turn on Dustbunny in the list, and macOS may ask them to reopen the app. In the app, **Show me how** walks through the same steps. Never run `tccutil`, never edit the TCC database, and never change this grant for them.

## Settings

The person can change settings in the app (⌘,): project folders, the menu bar helper, hidden items. These are stored with the bundle ID `com.oguzsabitay.dustbunny`. The keys below are internal and may change between versions. Quit the app before you change them, or it may write over your change.

| Key | Type | Meaning |
|---|---|---|
| `projectRoots` | array of paths | Folders Old Projects looks in |
| `showMenuBarMonitor` | bool | Show the menu bar helper |
| `menuBarMetric` | string | The figure next to the menu bar icon: `none`, `freeSpace`, `cpu`, `memory`, `network`, `battery` |

For example, to make Old Projects look in `~/code` and `~/work`:

```bash
defaults write com.oguzsabitay.dustbunny projectRoots -array "$HOME/code" "$HOME/work"
```

## Where it keeps things

- Settings: `~/Library/Preferences/com.oguzsabitay.dustbunny.plist`
- History of cleanups: `~/Library/Application Support/Dustbunny/history.json`

Nothing else, and nothing leaves the Mac.

## Uninstall

Ask the person first. Quit the app, then move it to the Trash:

```bash
pgrep -x Dustbunny >/dev/null && osascript -e 'tell application id "com.oguzsabitay.dustbunny" to quit'
osascript -e 'tell application "Finder" to delete POSIX file "/Applications/Dustbunny.app"'
```

To remove its settings and History too, also move those two files to the Trash. Without History, Put back no longer knows where items came from, so ask before you remove it.

## Build from source instead

Only if the person asks. It needs Xcode or the Command Line Tools. See [Build from source](../README.md#build-from-source) in the README.
