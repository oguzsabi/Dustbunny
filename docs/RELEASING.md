# Releasing Dustbunny on GitHub

Downloaded apps must be signed with a **Developer ID Application** certificate and notarized by Apple, or macOS blocks them.

One-time setup:

1. Create the certificate: Xcode → Settings → Accounts → your team → Manage Certificates → + → Developer ID Application. (Only the account holder can create one.)
2. Make an app-specific password at [account.apple.com](https://account.apple.com) → Sign-In and Security → App-Specific Passwords, then save it for notarization:
   ```bash
   xcrun notarytool store-credentials notary --apple-id <your Apple ID> --team-id <your team ID>
   ```
   Your team ID is in Xcode → Settings → Accounts, or at [developer.apple.com](https://developer.apple.com/account) → Membership details. To keep it out of the repo, put it in `scripts/release.local` (git-ignored) as `TEAM_ID=XXXXXXXXXX`; `release.sh` then prints this command with your ID filled in.

Each release:

1. Bump `VERSION`, and set `VersionRatchet.currentVersion` in `Sources/DustbunnyHelperKit/VersionRatchet.swift` to the same (the root helper's version; `swift test` fails until they match).
2. `scripts/release.sh` builds a universal app, signs it with hardened runtime, notarizes and staples the app, makes the drag-to-Applications DMG (`scripts/make-dmg.sh`), then notarizes and staples that too: `build/Dustbunny-<version>.dmg`. The first run may ask you to let Terminal control Finder, which arranges the DMG window.
3. Attach the DMG to a GitHub release (the script prints the `gh release create` command). The in-app updater depends on it, so keep to this exactly:
   - the tag is `v<version>` and the release is a normal one (not a draft or pre-release), so GitHub's "latest release" points at it;
   - the DMG asset is named `Dustbunny-<version>.dmg`, with `Dustbunny.app` at its top level, signed with the same Developer ID;
   - `CFBundleShortVersionString` in the app equals the tag's version.
   Publishing the release is what offers it to every copy that checks, so release notes are what people read in the update window.
   Copies older than the updater (2.0.4 and before) don't check: they still update through Homebrew or a new download.
   Every version must keep accepting `--wait-for-exit <pid>` at launch: the previous version opens the new one with it.
4. Update the Homebrew cask in [oguzsabi/homebrew-tap](https://github.com/oguzsabi/homebrew-tap): set `version` and `sha256` in `Casks/dustbunny.rb` (the script prints both), check with `brew style oguzsabi/tap` and `brew audit --cask --online oguzsabi/tap/dustbunny`, then push.

Not on the Mac App Store: App Store apps must be sandboxed, and a sandboxed app can't clean other apps' caches.

## README screenshots

Screenshots in `docs/screenshots/` come from a fake home folder, never a real one.

1. `scripts/demo-home.sh /tmp/screens/dusty` builds the folder (about 30 GB of clutter made of APFS clones, so it takes almost no real space).
2. Start the app on it, in English: `CFFIXED_USER_HOME=/tmp/screens/dusty build/Dustbunny.app/Contents/MacOS/Dustbunny -AppleLocale en_US -AppleLanguages '(en)'`
   - Quit your own copy first. The demo copy shares its settings: save them before with `defaults export com.oguzsabitay.dustbunny <file>` and put them back after with `defaults import`.
   - AI Clutter also looks in the real `/private/tmp/claude-<uid>`, whose folder names give away your projects. Hide them by passing every path in it: `-ignored '("/private/tmp/claude-501/…","…")'`.
   - `-recentScreens '("area.junk","area.developer","area.aiClutter")'` sets the Recently used rows, `-updateChecks manual` and `-recordUsageHistory NO` keep it quiet.
3. Capture one window at a time with `screencapture -x -l <window id>`, which keeps the window shadow and leaves out the pointer. Keep the pointer off the window, or the row under it shows its hover buttons.
4. Convert to WebP at 1600 px wide: `cwebp -q 88 -alpha_q 100 -resize 1600 0 shot.png -o docs/screenshots/<name>.webp` (760 px for the menu bar window). Plain 256-colour PNGs band on the background gradient.

Unused Apps lists the real apps in `/Applications`, so keep that screen out of shots.
