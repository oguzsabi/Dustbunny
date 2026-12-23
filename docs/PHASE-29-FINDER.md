# Phase 29: "Uninstall with Dustbunny" in Finder

## Resume here
- Stage: built and reviewed, not released. The last step, `/deep-test` round 2 on the review's fixes, is done (2026-12-23), not committed
- Next: commit. Then build and install, for the maintainer's checks: M0 and M1 first; if M1 fails, see "If the check fails". M0 to M9 are all open
- Open questions: none
- Working tree: v2 at c19947f (everything up to `/deep-review`) plus round 2's fixes and tests, uncommitted. The build of 3c084e1 is installed

## Flow
| Step | Status | Round | Outcome |
|------|--------|-------|---------|
| `/deep-plan` | done | 1 | a macOS service instead of a Finder extension; no open questions; M0 and M1 need a person |
| implement | done | 1 | steps 1 to 4 and 6; logic and UI changed; two bugs found and fixed on the way; M0 to M7 open |
| `/deep-test` | done | 1 | logic changed, UI a little (one sentence, the row while its app is measured); 7 bugs fixed, 1 of them a regression in the Uninstaller (its list after a Put back); 46 of 46 deliberate breaks caught; M0 to M7 open |
| `/deep-ui-test` | done | 1 | 9 scenarios in pictures, light and dark, two sizes; 2 bugs fixed (the busy sentence hidden by a sheet; sentences about one app said of several); M8 added |
| `/deep-ux` | done | 1 | logic changed a little, UI changed; the screen now says what was chosen and what to press, the card starts with how to use it, one sentence reworded; 5 suggestions left |
| `/deep-review` | done | 1 | ready once the fixes are committed; 18 findings fixed, 16 of them by changing code, each with a test; logic changed, UI a little (three sentences, the line under the title, apps first in the confirm); M9 added |
| `/deep-test` | done | 2 | the review's fixes only; logic changed a little, UI not; 4 bugs fixed, all small; 36 deliberate breaks caught |

## Plan

### Sources reviewed
- ROADMAP.md: ground rules, phases 28, 29, 34 to 38, Status log up to phase 26; AGENTS.md hard rules; RELEASING.md; PHASE-35-ROOT-HELPER.md (updates and the approval); PHASE-26-SCHEDULED-SCAN.md (window opening, busy rule)
- Code at 93d5908: `UninstallerView.swift`, `AppModel.swift`, `DustbunnyApp.swift`, `LeftoverWatcher.swift` (`openMain`), `MonitorComponents.swift` (`MonitorWindows`), `MonitorScenes.swift`, `ScheduledScan.swift`, `UpdateInstaller.swift`, `Helper.swift`, `AppTraces.swift`, `PathGuard.swift`, `SettingsView.swift`, `build-app.sh`, `release.sh`, `Dustbunny.entitlements`, `Package.swift`
- Apple: [Services Properties](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/SysServices/Articles/properties.html), [Providing a Service](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/SysServices/Articles/providing.html), [Finder Sync](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/Finder.html), [Mac User Guide on services](https://support.apple.com/en-in/guide/mac-help/mchlp1012/26/mac/26), the `FinderSync.h` and `NSApplication.h` headers of the macOS 27 SDK
- Apple's developer forums: [806607](https://developer.apple.com/forums/thread/806607) read; 756711, 766680 and 819937 only as search excerpts (the site refused more reads)
- macOS 27.2.1 on this Mac, only read: Info.plists of Apple's own services, the services cache, Finder's strings

### Goal
Right-click an app in Finder, choose "Uninstall with Dustbunny", and Dustbunny opens its Uninstaller with that app at the top and picked. Nothing moves until the person presses Clean up and confirms, as today.

### Requirements
- R1 The item is on an app's right-click menu in Finder, without turning anything on. Acceptance: M1, by a person.
- R2 It opens the Uninstaller with that app shown first and picked, whether Dustbunny runs, runs only in the menu bar, or is closed. Acceptance: tests for the picking, M2 and M3 for the windows.
- R3 A request can come from any program. It can only show and pick apps the Uninstaller lists itself. It never confirms, moves, quits an app, or unpicks. Acceptance: tests.
- R4 Odd requests (not an app, a link, an app inside an app, macOS's own, Dustbunny, another drive, several, gone) end in a plain sentence, or in the apps that can be shown. Acceptance: a test per case.
- R5 It never disturbs a clean, a confirm or its result, or a Put back. Acceptance: tested per state.
- R6 Updates bring the item along and don't touch the root helper's approval. Acceptance: no nested code added; M5.
- R7 The person can find it and turn it off. Acceptance: a card in Settings, README.
- R8 Docs: README, roadmap (phase and Status log), FOR-AI-AGENTS if it lists ways in.
- Implicit: no network code, dependency, framework, entitlement or permission; nothing about the path is stored or logged.
- Non-goals: an item for folders or files other than apps; other actions in Finder; uninstalling apps outside the Applications folders; a toolbar button or badges in Finder; translations.

### Current state
- The Uninstaller lists apps in `/Applications` and `~/Applications` and one folder below (`AppTraces.installedApps`), without links, macOS's own apps and Dustbunny (`UninstallerModel.listed`).
- `UninstallerModel.load` lists, then measures app by app in name order. A row can be picked only once its traces are in, which for a late name can take a while.
- `AppModel.toggleUninstall` picks an app and lists its files unpicked. Called for a picked app it **unpicks** it. It refuses an app that is open or that macOS protects (`pickLock`); the row then says why, with Quit or Remove with password.
- The search text and the opened row are private to the view, so nothing outside can point at a row today.
- `LeftoverAlert.openMain` opens the main window from outside SwiftUI. It needs `MonitorWindows.opener`, set by the main window or the menu bar label. With neither on screen it does nothing.
- `ScheduledScan.clickScans` already holds the rule for "may this take over the screen".
- `scan()` keeps picks that are in `extra`, so an app picked during a Smart Scan stays picked.
- `build-app.sh` writes Info.plist itself. The app isn't sandboxed and has one entitlement (Apple Events).
- Dustbunny offers no service, URL scheme or document type today.

### Approach
**A macOS service (`NSServices` in Info.plist), chosen.** It is one Info.plist entry and one method in the app. macOS puts the item in Finder's right-click menu for apps, starts Dustbunny if needed, and hands over the file's location.

| | Service (chosen) | Finder Sync extension (the roadmap's idea) | Quick Action |
|---|---|---|---|
| What is built | An Info.plist entry and a handler in the app | A second program (`.appex`), sandboxed, always running next to Finder and again for each Open or Save dialog | An action extension (`.appex`), or a workflow file put in the person's Library |
| Signing | Nothing new | Its own signature and sandbox entitlement, signed before the app | As the extension, or an unsigned file outside the app |
| What the person turns on | Nothing: implied by Apple's documentation, not stated (M0, M1) | A switch in System Settings | A switch, or nothing for the workflow |
| Place in the menu | At the bottom, or in the **Services** submenu when several services fit | In the menu itself | In the Quick Actions submenu |
| Which apps | Any app Finder shows | Only in folders it watches | Any |
| Purpose, says Apple | Offering an app's function to other apps | Showing sync status; "not intended as a general tool for modifying the Finder's user interface" | Quick edits of files |
| Known trouble | The list is built at login; see "After an update" | Its switch vanished from System Settings in macOS 15.0 and came back in another place; watching broad folders such as `/` clashes with other sync extensions (Apple's engineers, thread 806607); device management can block it | |

**The price, said plainly:** with a service the item is often one step deeper. macOS shows services directly in the menu when only a few fit and in the Services submenu otherwise. The limit is about five by an old Automator guide; the setting for it (`NSServicesMinimumItemCountForContextSubmenu`) still exists in macOS 27.2.1. Terminal's two folder services accept any directory, and an app is one, so if they are on, many Macs will be near the limit. The extension would do better here, and only here. It isn't worth a second program, a sandbox entitlement and a switch most people never find.

What was checked, and how sure it is:
- Apple's documentation: a service must have `NSRequiredContext`, even an empty one, or macOS registers it but doesn't show it by itself. That implies one with the key shows by default, but the page never says so. Terminal's folder services have the key too, so whether they show on a Mac where nobody changed them is a first hint (M0). `NSSendFileTypes` takes file types only. The person can turn services off in System Settings → Keyboard → Keyboard Shortcuts → Services.
- Apple's own "Encode Selected Video Files" and "Encode Selected Audio Files" use exactly this form: `NSSendFileTypes` plus `NSRequiredContext` naming Finder. Copy that form.
- Apps have the type `com.apple.application-bundle` (asked of macOS here). A link to an app is `public.symlink`, so the item shouldn't show on one.
- The reports that Finder Sync doesn't work on macOS 26 don't hold as a general claim: Apple traced the one that was read to a device management profile. It isn't a reason against the extension.

**If the check fails** (M1: the item doesn't show, or only after turning it on by hand on macOS 14 to 27): fall back to the Finder Sync extension, already agreed by the maintainer. It would replace only the menu item; everything the app does with a request stays. In short:
- It watches `/Applications` and `~/Applications` only, never `/` or home.
- A new SwiftPM executable target linked with `-e _NSExtensionMain` and `-application-extension`, put in `Contents/PlugIns/`, with its own Info.plist (`com.apple.FinderSync`) and one entitlement, `com.apple.security.app-sandbox`. A throwaway one built this way with `swiftc`, universal and with the hardened runtime, passed `codesign --verify --strict` (ad-hoc, never registered or run). Not tried through SwiftPM.
- `build-app.sh` signs helper, extension, then the app. `release.sh` stays: notarization covers nested code, and `UpdateInstaller.verify` already checks it.
- How it reaches the app from its sandbox is still to settle; that and the switch in System Settings need a plan round of their own.

### How it works
```
Finder: right-click an app → Uninstall with Dustbunny
  macOS starts Dustbunny if needed, then calls uninstallApp on its service provider
handler:  copy file URLs off the pasteboard, return at once
then, on the main actor:
  bring the main window forward
  clean, confirm, result or Put back up  → stop here, say so once
  open the Uninstaller
  list the installed apps again
  drop locations outside the Applications folders, unread
  match the others to that list by file identity
  measure the matched apps first
  busy meanwhile?  → stop
  show them on top, pick those that aren't picked and can be
  say why, for what wasn't matched
```

- **The Info.plist entry:** `NSMessage` `uninstallApp`; `NSPortName` `Dustbunny`; `NSMenuItem` default "Uninstall with Dustbunny"; `NSSendFileTypes` `com.apple.application-bundle`; `NSRequiredContext` with `NSApplicationIdentifier` `com.apple.finder`. No `NSReturnTypes`. No `NSRestricted`: the request opens a window and nothing else.
- **The provider** is a small object with that one method, set as `NSApp.servicesProvider` last in `applicationDidFinishLaunching`, since a request can arrive the moment it's set. macOS allows one provider per app.
- **The handler returns at once.** Finder waits for it. It reads only file URLs (`urlReadingFileURLsOnly`), at most 100, and leaves the rest to a task. A program can promise the data and never hand it over, so reading gets one second on a thread of its own; after one that took longer nothing is read for 30 seconds, nor while it's still stuck (`/deep-review`).
- **One look through the folders at a time.** Requests that come in meanwhile are answered together after it, the latest first, and an app that's being measured for one isn't measured again for the next (`/deep-review`).
- **A location is a question, never an answer.** It is only compared with the apps the Uninstaller found itself. No `InstalledApp` or `Finding` is ever made from it, so a request can't bring in a path, name or bundle ID of its own.
- **No location outside the Applications folders is touched, not even looked at.** What a tick by hand reads is read for a request too: the app's own files in the Library, but without Full Disk Access nothing inside another app's container, and whether macOS knows another copy of the app, without a look at network drives (`/deep-review`). The path as written must start with one of the two folders (any letter case, no `..` in it); anything else gets its sentence unread. Otherwise any program could make macOS ask about Documents or a drive in Dustbunny's name, or hold the look up on a dead network drive.
- **Inside them, compared by device and file number** (`lstat` on `url.path`), not by spelling. Letter case, `//` and linked subfolders then lead to the same app, and a link in an app's place is itself, so it matches nothing. `url.path` drops a trailing slash; keep it so, because `lstat` follows a link written with one.
- **Off the main thread**, as `~/Applications` can itself be a link to a slow drive.
- **No text from the request in the UI.** Names shown come from the list. The sentences for what wasn't matched name nothing.

### Changes
| File | Change | Why |
|------|--------|-----|
| scripts/build-app.sh | The `NSServices` entry in Info.plist, and a check like the helper label's: stop if `FinderService.swift` has no `func uninstallApp(` | R1 |
| Sources/Dustbunny/FinderService.swift (new) | The provider; reading the pasteboard; pure `match(asked, installed, listed)` giving the apps and one sentence; the sentences; `refreshOnce` (below) | R1, R3, R4, R6 |
| Sources/Dustbunny/AppModel.swift | `uninstallFromFinder(_:)`: the steps above; `pickAsked(_:)`, which skips an app already picked and then uses `toggleUninstall` | R2, R3, R5 |
| Sources/Dustbunny/UninstallerView.swift | Model: `asked` (IDs shown on top), listing and measuring one app split out of `load`, so asked apps go first. View: asked apps first, one of them opened, the search cleared, scrolled to the top; `asked` is forgotten on Look again and on leaving the screen | R2 |
| Sources/Dustbunny/DustbunnyApp.swift | Set the provider at the end of `applicationDidFinishLaunching` | R2 |
| Sources/Dustbunny/LeftoverWatcher.swift or MonitorComponents.swift | A fallback in the way to the main window, only for this request: when Dustbunny isn't in front or has no window, it asks macOS to open Dustbunny, as a double-click would (`NSWorkspace.openApplication`) | R2 |
| Sources/Dustbunny/SettingsView.swift | A card "Uninstall from Finder" (below) | R7 |
| Tests/MonitorTests/FinderServiceTests.swift (new) | see Tests | |
| README.md, docs/ROADMAP.md, docs/FOR-AI-AGENTS.md | The Uninstaller line; what is picked for you (choosing the item is the person's pick); phase 29 with the change of design and why; Status log | R8 |

Deliberately not changing: `Dustbunny.entitlements`, `Package.swift`, `release.sh`, `RELEASING.md`'s steps, the cask, the root helper, `UpdateInstaller`, `Cleaner`, `PathGuard`, `AppTraces`, the confirm.

Details that are easy to miss:
- **Never call `toggleUninstall` for a picked app**: it would unpick it. Right-clicking the same app twice must leave it picked.
- **The size** in the confirm comes from `uninstaller.sizes`; pick only after the app is measured, or it says 0.
- **Measuring** must pass `fullDiskAccess`, as `load` does: without it, other apps' containers make macOS ask.
- **The window on a cold start.** `NSApplication.h` says a launch to perform a service isn't a "default" launch, so SwiftUI may open no window. With the menu bar icon hidden there's no `opener` either. Hence the fallback. It must not end in two main windows (M3).
- **In front.** Since macOS 14 `NSApp.activate()` is only a request, and Finder is in front. The same fallback covers it (M2).
- **After an update.** Apple says the list of services is built at login. Call `NSUpdateDynamicServices()` once per build and place (stored, like `helperRegisteredBuild`; opened from its disk image first, the copy in Applications asks again), only from a real app bundle. It asks nothing of the person.

### What is said
Shown as the usual note at the top of the window. One sentence, for the first reason that fits, and only when something asked for can't be shown. While a confirm, a clean or its result is up, the busy one shows at the top of that sheet, and goes with it:

| Case | Sentence |
|------|----------|
| Busy | "Dustbunny is busy, so nothing was added. Choose the app in Finder again after this." |
| Not read in time | "That request couldn't be read. Wait half a minute, then choose the app in Finder again." |
| Gone | "That app isn't there any more." |
| Replaced while it was measured (an update) | "That app has just changed. Choose it in Finder again." |
| Dustbunny | "Dustbunny can't uninstall itself. Quit it and drag it to the Trash in Finder." |
| macOS's own | "That app is part of macOS, so it stays." |
| Apple's, in an Applications folder, but not listed | "That app is from Apple, and Dustbunny doesn't uninstall it." |
| Anything else not listed | "Dustbunny only uninstalls apps in your Applications folders." |
| Some of several | "Some of those apps can't be uninstalled here." |
| None of several, unless all are outside the Applications folders | "None of those apps can be uninstalled here." |

While the apps asked for in Finder are on top, the line under the Uninstaller's title says so instead of its usual text. Any program can send the request, so it never says that the person chose the app (`/deep-review`):

| Case | Line |
|------|------|
| Being measured | "The app on top is here for “Uninstall with Dustbunny”, being measured. Nothing moves until you confirm." |
| Picked | "The app on top is picked, for “Uninstall with Dustbunny”. Want it gone? Press Clean up. Didn't ask for this? Untick it." |
| Some picked | "Some of the apps on top are picked, for “Uninstall with Dustbunny”. Want them gone? Press Clean up. Didn't ask for this? Untick them." |
| None picked (open, protected, or unpicked) | "The app on top is here for “Uninstall with Dustbunny”, but not picked. Nothing moves until you confirm." |
| Hidden with "Never show this again" | "The app on top is hidden with “Never show this again”, so Clean up leaves it. You can change that in Settings." |

Settings card "Uninstall from Finder", after "When you delete an app": "Right-click an app in Finder and choose “Uninstall with Dustbunny”. If you don't see it, look under Services in the same menu." Then "To turn it off: Keyboard Shortcuts, then Services.", and as the note "Dustbunny opens with the app picked, and nothing moves until you confirm. It works for the apps the Uninstaller lists." With a button "Keyboard settings", which opens that page (`x-apple.systempreferences:com.apple.Keyboard-Settings.extension`; the ID was read on macOS 27.2.1). No switch: macOS gives apps no way to read or change this one (`NSSetShowsServicesMenuItem` "has no effect").

### Implementation order
1. `FinderService.swift` with reading, matching and sentences, and its tests → verify: `swift test --filter FinderServiceTests`
2. The Uninstaller's model: listing and measuring split, `asked`, `pickAsked`, `uninstallFromFinder` → verify: focused tests, UninstallDataTests unchanged and green
3. View, window fallback, provider at launch → verify: build without warnings
4. Info.plist entry and the check in `build-app.sh` → verify: `scripts/build-app.sh`, then `plutil -lint` and `plutil -extract NSServices` on the built app; `codesign --verify --strict --deep` passes in the script
5. M1 by the maintainer, before polishing. If it fails, stop and plan the fallback
6. Settings card, docs → verify: rendered picture, `swift build` without warnings, all of `swift test`
7. `/security-review`: this is a new way in from outside

### Cross-repo / ship order
N/A: one repo, no cask change. Releasing needs the maintainer's yes.

### Edge cases
| Case | Handling |
|------|----------|
| Dustbunny open | The window comes forward on the Uninstaller |
| Only in the menu bar | The main window opens |
| Closed | macOS starts it, then as above |
| Closed, menu bar icon hidden | No `opener`: the fallback opens the window |
| First start ever, welcome sheet up | The Uninstaller is behind it, with the app picked |
| Full Disk Access, privacy or update sheet up | The same: the sheet stays |
| Smart Scan or an area scan running | Goes ahead; both only read and the pick survives |
| Clean, confirm or its result, Put back up | Window forward, the busy sentence, nothing picked. The confirm's list is frozen anyway |
| One of those starts while the app is being measured | Checked again before picking |
| Update about to relaunch Dustbunny | The request is lost with the old copy; choose the item again |
| App list still loading | Waits for it |
| App installed since the list was made | The list is read again on each request |
| Second request while the first waits | Both are shown and picked |
| Same app twice | Stays picked |
| Other picks from Smart Scan | They stay, as when picking by hand; the confirm lists all |
| App open | Shown on top, not picked; its row has Quit |
| App macOS protects (App Store) | Shown on top, not picked; its row has Remove with password |
| App hidden with "never show" | Shown on top, not picked, and the line says why: Clean up would leave it |
| Several apps | All that are listed are shown and picked; one sentence for the rest |
| Apps and other files together | macOS may not offer the item; anything not an app isn't matched |
| Not an app, a web address, empty | Not a file URL: nothing happens but the window. A file: the "anything else" sentence |
| A link to an app, an alias file | Not matched; macOS shouldn't offer the item on one |
| Safari | In `/Applications` it is a link into `/System/`. If the item shows on it: the link's target is read, for the sentence only, and it gets the macOS one |
| An app inside another app | Not matched: only the outer app is listed |
| macOS's own app | Its sentence. Apple's removable ones (Pages, Xcode) are listed and work |
| A location under `/System/` | The macOS sentence, from the path alone |
| Dustbunny itself, a second copy too | Its sentence, by bundle ID as `listed` does |
| In Downloads, on the Desktop, on another drive or a disk image | "Only … in your Applications folders" |
| Two folders deep in Applications | Same sentence, as it isn't listed today either |
| A subfolder is a link | The file number matches when the list has the app |
| `~/Applications` is a link | The Uninstaller lists nothing there, as before this phase, and a request doesn't look there |
| Gone before or while it's measured | In an Applications folder: "isn't there any more"; checked again before picking, and `Cleaner` checks again at the move |
| Replaced by another app with the same name meanwhile | Another file number: listed again, then matched as the new app |
| Two copies of one app | Exactly the one right-clicked |
| On a dead network drive | Never looked at |
| A program sending requests over and over | Shows and picks listed apps, nothing more; nothing moves without the confirm, which lists them first. They're answered together, but the Uninstaller keeps opening while it lasts |
| A program that promises its data and never hands it over | One second at most, then a sentence |
| The app has another copy on a network drive | It counts as a copy, without a look |
| Very long or misleading file name | Never shown |
| Two copies of Dustbunny (a local build and the installed one) | Both offer the item and macOS chooses. Only on a developer's Mac |
| Another user account | Has its own Dustbunny process and Finder; nothing shared |
| Device management turns services off | No item; the Uninstaller works as before |
| Removing Dustbunny | The item goes with it; macOS may show it until the next login. Nothing left behind but the stored build number, in its settings file |
| Accessibility, languages | A standard menu item; English, as the app |

Regression risks: the split of `load` (sizes, order while measuring, "Look again"); sorting with asked apps first must change nothing when there are none; `applicationShouldHandleReopen` now also runs after a service request.

### Updates and the root helper
The updater swaps the whole bundle as before. No new program is nested in it, the signing order and the helper's launch file are untouched, and the app re-registers its helper after an update as today, which kept the approval in phase 35's checks. So this phase gives macOS no new reason to ask for it again.

### Tests
New, `Tests/MonitorTests/FinderServiceTests.swift`, with made-up apps in a temporary folder and a pasteboard of its own (`NSPasteboard.withUniqueName()`), never the person's:
- `testTheProviderAnswersTheNameInInfoPlist`: the message named in `build-app.sh` is a method the provider has (R1)
- `testReadsOnlyFileURLs`: a web address and text are dropped; more than 100 are cut (R3)
- `testMatchesByFileNotSpelling`: letter case (skipped on a case-sensitive disk), a trailing slash, a linked subfolder (R4)
- `testLocationsOutsideAreNeverLookedAt`: with the look replaced by one that records: Documents, `/Volumes`, `/Applications2`, and `/Applications/../Users/…` never reach it (R3)
- `testALinkIsNotTheAppItPointsTo`, with and without a trailing slash (R4)
- `testOnlyListedAppsAreMatched`: an app inside an app, two deep, in another folder, a plain file (R3, R4)
- `testEachRefusalHasItsSentence`: gone, Dustbunny, macOS's own, `/System/`, a link into `/System/`, elsewhere, some of several; none contains the asked name (R4)
- `testAskedAppIsPickedWithItsFilesUnpicked`: traces listed, not picked; the confirm isn't open (R2, R3)
- `testAskingTwiceKeepsItPicked` (R3)
- `testAnOpenOrProtectedAppIsShownNotPicked` (R3)
- `testNothingIsPickedWhileBusy`: clean, confirm, Put back, each alone, and one that starts during the measuring (R5)
- `testOtherPicksStay` (R3)
- `testAskedAppsComeFirst`: in each sort order; no change with none asked (R2)
- `testServicesAreRefreshedOncePerBuild`: same build no, other build yes (R6)

Updated: none expected. UninstallDataTests must pass unchanged. PrivacyTests: no change.

E2E: no UI test setup in this repo, none added. Each test is proven by breaking the code it covers. UI-visible cases for the later steps: the row on top and open, each sentence, the Settings card.

Run with: `swift test --filter FinderServiceTests`, then `swift build` and `swift test`.

Maintainer checks (a real Finder; pick any app, and stop before confirming):
- **M0** Today, no build needed: right-click a folder in Finder. Is Terminal's "New Terminal at Folder" there, in the menu or under Services? No service was ever turned on or off by hand on this Mac (`NSServicesStatus` is empty). If it's missing, the key alone may not be enough and M1 may fail
- **M1** With the new build in Applications, right-click an app: is "Uninstall with Dustbunny" there without turning anything on, and is it in the menu itself or under Services? Then the same on an app in Downloads
- **M2** Dustbunny only in the menu bar: the window comes in front of Finder, on the Uninstaller, the app picked
- **M3** Dustbunny quit, with the menu bar icon shown and then hidden: exactly one main window, the app picked
- **M4** An open app, an App Store app, a macOS app, three apps at once; Safari: does the item show, and what is said
- **M5** After an update through Check now: the item is there without logging out, and the helper is still on
- **M6** The card's button opens Keyboard settings (the page, not the Services list itself); the item turned off under Keyboard Shortcuts → Services is gone from the menu
- **M7** M1 on macOS 14, 15 or 26, if a Mac with one is at hand
- **M8** Uninstall something small, leave the result open, and choose the item on another app: the busy sentence is at the top of the result, once, and readable
- **M9** Without Full Disk Access, choose the item on an app that has a folder in `~/Library/Containers`: macOS asks nothing

### Assumptions (not verified)
- That the item shows by default, and where, on any macOS version (M1, M7). Apple's page implies it and doesn't state it; nobody has seen it with this app.
- That macOS 14 to 27 behave alike. Only 27.2.1 was looked at.
- That macOS starts Dustbunny for a request and delivers it after the provider is set. Apple's page only says the provider must be registered; a blog on services says macOS starts the app.
- That opening Dustbunny through macOS brings its window in front of Finder (M2).
- That the Keyboard settings link works on macOS 14 to 26; its ID was read on 27.2.1 only.
- That a Quick Action from an app is always an extension. From a 2019 article, not from Apple; it wasn't looked into further, since either form costs more than a service.

### Out-of-scope observations
- An app hidden with "never show" in Unused Apps can be ticked in the Uninstaller but isn't counted (`selectedFindings` leaves out `ignored`). Read in the code, not tried. True today without this phase.
- After a click on a notification with the menu bar icon hidden and no window, `LeftoverAlert.openMain` may open nothing (phase 26 lists it as a check). The fallback here could serve it later.

## Decisions
All taken on the maintainer's standing answer of 2026-12-23 ("pick suggested solutions, don't ask unless absolutely needed").

| Question | Options | Taken |
|----------|---------|-------|
| How the item gets into Finder | A service / B Finder Sync extension / C Quick Action | **A.** Smallest that meets the goal: no new program, entitlement or switch. B stays the fallback after M1 |
| Where the item shows | A only in Finder / B in every app where an app file is selected | **A.** The form Apple's own file services use; no clutter elsewhere |
| Tick the app or only show it | A tick / B show on top, unticked | **A.** AGENTS.md says only "Safe" finds are pre-picked and an app is "Check first", never picked for the person. Choosing the item in Finder is the person's own pick, so the rule holds. The weak spot: a program can forge the request and tick a listed app; the row on top and the confirm show it, and nothing moves without them. B closes that for one more click, if the maintainer prefers it |
| Apps outside the Applications folders | A a sentence / B add a row for them | **A.** B would let a request add an entry from outside |
| While a clean, confirm or Put back is up | A drop the request and say so / B do it afterwards | **A.** The screen never changes by itself later |
| Several apps | A all that are listed / B only the first | **A.** Same as ticking them by hand |
| Turning it off | A in System Settings, with a card that says where / B a switch in Dustbunny | **A.** macOS offers apps no way to do B |
| The person leaves the Uninstaller, or presses Look again, before the app is measured (`/deep-test`) | A not picked / B picked all the same | **A.** The defence for the tick is that the app is on top and seen; here it isn't. Also when they come back meanwhile. Choosing the item again costs one click |
| A location sent as a file number (`/deep-test`) | A compare the number with the listed apps' own / B refuse it / C let macOS turn it into a path | **A.** C looks up any file on any drive, on the main thread; B would break the item if Finder sends numbers, which only M1 can show |
| What is said of an Apple app that isn't listed but isn't part of macOS (`/deep-test`) | A a sentence of its own / B the macOS one / C list it | **A.** B isn't true; C widens what can be uninstalled, which is the maintainer's call |
| Which apps are open, for a request (`/deep-test`) | A ask macOS again right before picking, leave other picks alone / B the list Dustbunny keeps / C refresh as after a scan | **A.** B can be old for apps without a Dock icon; C can unpick other things (R3) |
| `/System/Volumes/Data/Applications` (`/deep-test`) | A read as `/Applications` / B refuse it | **A.** It is the same folder, and every check still follows |
| An empty or unreadable request (`/deep-test`) | A the window, no word / B a sentence | **A.** Finder doesn't send one for an app, and there's nothing true to say about it |
| Bringing the list up to date after an update | A once per build / B leave it to the next login | **A.** Otherwise the item may be missing until the next login |
| The busy sentence behind an open sheet (`/deep-ui-test`) | A show that one sentence in the sheet / B show every note there / C leave it | **A.** R5 asks for it to be said, and hidden it isn't. B changes what other screens say, outside this phase; listed as a suggestion |
| Several apps, none of which can be shown (`/deep-ui-test`) | A a sentence of its own / B the first reason, as planned | **A.** "That app is part of macOS" about three apps isn't true of all. When all are outside the Applications folders, that sentence fits and stays |
| Telling what was chosen and what to press (`/deep-ux`) | A in the line under the title / B a note or box of its own / C a mark on the row / D leave it | **A.** First thing read, no new element, nothing moves. B pushes the list down; C doesn't say what to press |
| The Apple sentence (`/deep-ux`) | A "That app is from Apple, and Dustbunny doesn't uninstall it." / B as it was | **A.** "uninstall that app from Apple" can be read as removing it from Apple |
| The Settings card (`/deep-ux`) | A first how to use it, then how to turn it off / B as it was | **A.** Its first line told how to turn off something not yet explained |
| A request another program sent, and "you chose in Finder" (`/deep-review`) | A say what the app is picked for, and to untick it if you didn't ask / B don't tick, only show / C leave it | **A.** True of both; B costs every honest request a click, and the confirm still stands between |
| Data promised and never handed over (`/deep-review`) | A one second, then a sentence, and no reading for 30 seconds / B read after the handler returned / C leave it | **A.** B could find the pasteboard gone, which only a real Finder can show; C lets any program stop Dustbunny |
| An app hidden with "Never show this again" (`/deep-review`) | A show it, not picked, and say why / B pick it and count it / C unhide it | **A.** B and C change what "never show" means everywhere |
| What's inside a folder macOS asks about, without Full Disk Access (`/deep-review`) | A list it without a look, the move checks / B leave it out of the list / C look, as before | **A.** B would leave most sandboxed apps' data behind unsaid. The guard at the move is unchanged |
| The order in the confirm (`/deep-review`) | A apps first, always / B only what a request picked | **A.** Apps weigh the most, and one order is simpler |
| Which requests go when more than 100 locations wait at once (`/deep-test`, round 2) | A the oldest / B the newest, as before | **A.** The newest is the one the person just chose. The latest is also on top and open, as when requests come one by one |
| What counts as a folder macOS asks about, for an app's files (`/deep-test`, round 2) | A only the ones in the Library / B any of that name | **A.** An app's files are all looked for in the Library, and the test says so if that changes. B took any folder called Downloads for the person's own |
| An app ticked or unticked by hand while a request waits to pick it (`/deep-test`, round 2) | A the click counts, the request leaves it / B picked all the same | **A.** A request never undoes what the person did |
| The card's button (`/deep-ux`) | A keep "Keyboard settings" / B "Show me", as its neighbours / C "Open Settings" | **A.** It names the page, like "Login Items settings" on the Login Items screen; "Show me" opens Dustbunny's own guide |

## Implementation notes
2026-12-23, steps 1 to 4 and 6. Step 5 (M1) waits for the installed build, step 7 for the review.

- Results: no warnings; 267 core (5 skipped), 316 monitor (25 new), 62 helper (1 skipped), 0 failures. UninstallDataTests unchanged and green.
- Built app: `plutil -lint` passes, `NSServices` is as planned, `codesign --verify --strict --deep` passes, one entitlement as before, no program added. Not launched or registered.
- Deliberate breaks: 60 of 60 caught, on the final code. Three were missed at first (`..` in a path, macOS's own apps in the list, Look again measuring anew); their tests are stricter now. Not among them: `MonitorWindows.raiseMain`, `FinderService.start` and the card's button, which reach macOS itself (M2, M3, M5, M6).
- Rendered pictures looked at, light and dark: the asked app on top, open and picked; the same for an app that is open; the list with nothing asked for; each sentence; the Settings card. Not in the repo.

Bugs found and fixed on the way:
- A screen that opened on a request, as when the request starts Dustbunny, had its search field and "Sort by" out of place: the row was opened right after the first layout. Which row is open is now kept in the model (`testAScreenThatOpensOnARequestIsLaidOutAsUsual`).
- With a search typed in, the list didn't end at the asked app: it scrolled before the whole list was back (`testTheListGoesToTheAskedApp`).

Deviations from the plan, none changing scope:
- Asked apps go on top before they're measured, not after: a big app can take a while, and the row shows it's being measured. They're still picked only after. If a clean starts in between, they stay on top, unpicked.
- A linked subfolder is followed only when it leads to another place in the Applications folders, and never through a second link. The plan's rule on the path alone would have let a link in `~/Applications` lead the look into Documents or a dead drive (`testALinkedSubfolderIsNotFollowedOutside`).
- Before picking, the app must still be the same file, not only still be there.
- `asked` and the open row are forgotten in `AppModel.noteShown`, when another screen shows, not in the view. Sorting moved from the view to the model, to test it.
- The provider takes its two actions (raise the window, hand over the locations) from outside, so its tests never raise a window.
- The window: it waits half a second when there's none yet, so SwiftUI's own can open first; requests close together raise it once.
- In the Settings card, where to turn it off stands next to the button, the rest in the note below.
- Extra tests: the request's two actions, two copies of an app, two requests at once, an app that changed meanwhile, what is forgotten when, what listing again keeps, containers without Full Disk Access.

For the reviews (the file number and leaving early were settled in `/deep-test`):
- When the request comes in and `AppModel.shared` isn't there yet, it is dropped without a word. The model is made before the provider is set, so it shouldn't happen (M3).

Seen, not changed (out of scope): macOS keeps an app's Info.plist in memory for as long as Dustbunny runs (`Bundle(url:)`), so an app replaced in place by another, or updated, is listed with its old version and bundle ID until Dustbunny restarts, also after Look again. Tried in a small program. The Uninstaller did this before this phase; reading Info.plist from the disk in `AppTraces.installedApps` would fix it.

## Unit test pass (deep-test, 2026-12-23)

**Verdict:** proven at code level. What only a real Finder can show (M0 to M7) is open.

### Scope
- Target: 3c084e1 against 2b8ab00. Units: the request (`FinderService`), `UninstallerModel`, `uninstallFromFinder` and `pickAsked`, `refreshOnce`. Reference: this plan
- Baseline: 267 core (5 skipped), 316 monitor, 62 helper (1 skipped), 0 failures
- Independent edge-case pass: 12 cases; 5 fixed, 7 noted below
- Seen on this Mac, read-only (`pbs -dump`): the build of 3c084e1 is in Applications and macOS lists its service, with `NSMessage` uninstallApp, `NSPortName` Dustbunny, `com.apple.application-bundle` and the Finder context, as planned. Whether the item shows on a right-click (M1) is still open

### Change model
| Unit | Purpose | Inputs and sources | Must hold |
|------|---------|--------------------|-----------|
| `files(on:)`, `Asked` | R3 | the pasteboard of any program: paths, file numbers, old path lists, other addresses, nothing | reads only file locations; looks nothing up |
| `match` | R3, R4 | those, and the apps found in the folders | only listed apps; nothing outside looked at |
| `list`, `measureRest`, `measure`, `measureAgain` | R2 | opening the screen, Look again, Put back, requests, in any order | the newest list counts; in the end `loading` is off, `measured` on, every app measured |
| `uninstallFromFinder`, `pickAsked` | R2, R3, R5 | the match; the screen, picks and open apps, which change at each wait | picks only what's on top; never unpicks; not while busy |

### Edge cases
| Case | Real path | Test |
|------|-----------|------|
| Leaves, leaves and comes back, or Look again before the pick | a slow listing or a big app | `testNothingIsPickedOnceItIsNotOnTop` |
| A file number: listed app, outside, inside an app, a link, macOS's own, no such file | Finder may send one; any program can | `testAFileNumberIsComparedNotLookedUp` |
| Old path list, nothing at all | older programs, a forged request | `testReadsOnlyFileURLs`, `testTheRequestRaisesTheWindowAndHandsOverTheFiles` |
| Request after a Put back | History, then Finder, without opening the Uninstaller | `testARequestAfterAPutBackMeasuresEverythingAgain` |
| Opening, Look again and requests on top of each other; an app removed meanwhile | clicks during a long measuring | `testTheListIsCompleteWhateverOverlaps`, `testAnOlderListNeverReplacesANewerOne`, `testOnlyOneMeasuresTheList` |
| The same app twice at once | a double choice | `testTwoRequestsAtOnce` |
| App replaced or gone while measured | an update, another tool | `testAnAppThatChangedMeanwhileIsNotPicked` |
| App quit or opened without macOS saying so | menu bar apps | `testAnOpenOrProtectedAppIsShownNotPicked` |
| Unpicked while measured again | choosing a picked app once more | `testOneUnpickedMeanwhileStaysUnpicked` |

### Bugs fixed
Each test failed without its fix.
- After a Put back, a request opened the Uninstaller without looking again: an app kept its short file list, so uninstalling it left the put-back files behind. Brought by this phase's split of `load` (`testARequestAfterAPutBackMeasuresEverythingAgain`)
- An app was picked unseen after the person had moved on (`testNothingIsPickedOnceItIsNotOnTop`)
- A file number was turned into a path, wherever the file is, on the main thread, before any check (`testAFileNumberIsComparedNotLookedUp`)
- An app just quit was shown as open, or an open one picked, when it has no Dock icon: per Apple's documentation macOS doesn't tell of those. The open apps are read again right before picking, without changing other picks (`testAnOpenOrProtectedAppIsShownNotPicked`, `testOtherPicksStay`)
- A picked app that the person unpicked while it was measured was picked again (`testOneUnpickedMeanwhileStaysUnpicked`), and an app measured before didn't show that it was being measured again (`testTheRowShowsThatTheAppIsMeasured`)
- "That app is part of macOS" was said of Apple's App Store apps that Dustbunny doesn't list (`testEachRefusalHasItsSentence`)
- An app named by the long form of its folder, `/System/Volumes/Data/Applications`, was called macOS's own (`testMatchesByFileNotSpelling`)

### Test audit
- Kept: all 25. Stricter: `testReadsOnlyFileURLs` (old path lists, an empty pasteboard; its file-number part moved), `testMatchesByFileNotSpelling`, `testLocationsOutsideAreNeverLookedAt`, `testEachRefusalHasItsSentence` (an Apple app in the folders now has its own sentence), `testAnOpenOrProtectedAppIsShownNotPicked`, `testOtherPicksStay`, `testTwoRequestsAtOnce` (the same app twice), `testAScreenThatOpensOnARequestIsLaidOutAsUsual` (the app's files coming in after the first layout)
- Added, 9: the five new ones above, `testARefusalIsSaid`, `testTheListIsCompleteWhateverOverlaps`, `testAnOlderListNeverReplacesANewerOne`, `testOnlyOneMeasuresTheList`. Removed: none
- Sorting with nothing asked for is unchanged: compared with the code before the split, and `testAskedAppsComeFirst` covers each order
- Deliberate breaks: 46 of 46 caught in the end. Five were missed at first; tests were added or made stricter for them. All restored

### Ruled out
A request that moves, quits or confirms anything; endless "Measuring…"; an app that went or was replaced while it was measured (another file number, not picked); an older measurement left for an app that came back (cleared when it's listed again).

### Noted, not changed
- An app already picked in Unused Apps or the Space Map stays picked when it's chosen in Finder, but its files can't be picked and the confirm has no "Also move its data" box. The same by hand today; Leftovers offers the data afterwards
- The result of the last uninstall still open counts as busy, and the sentence shows behind that sheet for six seconds. For the look by eye
- "Protected by macOS" is remembered per path until the next Smart Scan. Older than this phase
- Of more than 100 apps chosen at once, the rest are dropped without a word
- A request while Maintenance asks about a permanent action changes the screen under the question. Nothing runs
- The new Pages ("Pages Creator Studio", `com.apple.Pages`) isn't in `AppTraces.removableApple`, so it isn't listed. Adding it widens what can be uninstalled: the maintainer's call
- An app that is gone and was sent by its number gets the "Applications folders" sentence, as the number says nothing about where it was

### For the look by eye
- An asked app that was measured before: spinner for its size, tick disabled, files closed until it's measured, then open. For a small app this may flicker
- The new sentence, and the busy one behind an open result

### Not verified
- The new sentence and the row while it's measured were not looked at in a rendered picture; only where the search field stays is tested
- Which form Finder sends, a path or a file number: both work here
- `MonitorWindows.raiseMain`, `FinderService.start` and the card's button, which reach macOS itself (M2, M3, M5, M6)
- That macOS says nothing when an app without a Dock icon opens or quits: from Apple's documentation, not tried

### Checks
| Check | Command | Result |
|-------|---------|--------|
| Build | `swift build --build-tests` | no warnings |
| Core | `xcrun xctest .build/out/Products/Debug/DustbunnyCoreTests.xctest` | 267, 5 skipped, 0 failures |
| Monitor | the same with `MonitorTests.xctest` | 325 (34 in FinderServiceTests), 0 failures |
| Helper | the same with `HelperTests.xctest` | 62, 1 skipped, 0 failures |

The app bundle wasn't built again: `build-app.sh` and the Info.plist entry are unchanged.

### Round 2 (2026-12-23): the review's fixes only
**Verdict:** proven at code level. Target: c19947f against 4770dc8. No independent pass: a small, scoped round.

| Checked | Result | Test |
|---------|--------|------|
| Three requests at once while a clean, a confirm, another screen, Look again or a Put back starts, during the listing and during the measuring | nothing left waiting: the next request is answered, measured and picked | `testNothingStaysBlockedWhateverComesInBetween` |
| Several requests answered together | two bugs, below | `testTheLatestOfSeveralWaitingIsOnTop`, `testARequestAfterALongOneIsNotDropped` |
| Data that is slow but in time; too late; the pause after it; a good request after that | as planned; requests turned away don't make the pause longer | `testASlowRequestInTimeIsAnsweredAndALateOneOnlyPauses` |
| Data that never comes | nothing is read until it ends, then requests work again | `testARequestThatHoldsItsDataBackDoesNotStopDustbunny` (kept) |
| A folder with a media library, listed without a look | `Cleaner` and the root helper's `SafeMove` refuse it; the check that is left out is the only one | `testAFolderListedWithoutALookIsLookedInAtTheMove`, `testAnAppThatHoldsAMediaLibraryStays`, `testARequestReadsNoContainerWithoutFullDiskAccess` (now up to the move, with a made-up Trash) |
| The Uninstaller by hand, with and without Full Disk Access | one bug, below; otherwise only guarded folders differ | `testOnlyGuardedFoldersAreLeftOutWithoutFullDiskAccess` |
| Another copy of the app, on this Mac | as before: also compared with the old code on 112 apps of this Mac, only read, without three copies elsewhere: no difference | `testCopiesOnThisMacAreJudgedByWhatIsThere` |
| A picked app that was opened since | its tick unpicks it, and doesn't pick it again | `testAPickedAppCanAlwaysBeUnpicked` (stricter) |
| The confirm's order | every area once, apps first | `testTheConfirmListsAppsFirst` (kept) |

Phase 34's question about deleted apps (`copyOutsideTrash`) has its own code, which the review didn't change.

Bugs fixed, each with a test that failed without the fix:
- Of several requests answered together, the first was on top and open, not the latest (`testTheLatestOfSeveralWaitingIsOnTop`)
- A request that came in while one for a hundred things was waiting was dropped without a word. Now the oldest go over the limit (`testARequestAfterALongOneIsNotDropped`)
- Without Full Disk Access, the files of an app named Downloads, Desktop or Documents counted as guarded: no size, and listed without the guard's look. With a home folder of that name, every app's (`testOnlyGuardedFoldersAreLeftOutWithoutFullDiskAccess`)
- Asked for together with a big app, a small one can be measured with the rest of the list first. Ticked and unticked by hand by then, it was picked again when its turn came (`testOneUntickedBeforeItsTurnStaysUnticked`)

Noted, not changed:
- A program that never hands its data over keeps the item from working until it quits, while the sentence says to wait half a minute. Accepted in the review (SECURITY-AUDIT.md)
- An app asked for, then a Put back of its files, then asked for again, all while it's still being measured: it's picked with the files known before the Put back. The same as for an app picked before a Put back; Leftovers offers the rest afterwards. Read in the code, not tried

Not verified: that the confirm's view uses the tested order (read in the code); a copy on a real network drive; M0 to M9. `testASlowRequestInTimeIsAnsweredAndALateOneOnlyPauses` works with real waits, with 0.3 seconds to spare: it passed on every run here, also beside the other bundles, but a very slow machine could fail it.

| Check | Result |
|-------|--------|
| `swift build --build-tests` | no warnings |
| DustbunnyCoreTests | 268 (1 new), 5 skipped, 0 failures, twice |
| MonitorTests | 348 (57 in FinderServiceTests, 7 new), 0 failures, twice |
| HelperTests | 63 (1 new), 1 skipped, 0 failures, twice |
| Deliberate breaks | 36 tried, all caught in the end, all restored; one was missed at first, and its test is stricter now |

## UI test pass (deep-ui-test, 2026-12-23)

**Verdict:** what a picture can show holds after two fixes. The real window, Finder and its menu stay maintainer checks.

### Scope
- Pictures drawn from the app's own views by a temporary test (removed), with made-up apps; not in the repo. No app was started, no request sent
- Drawn: the Uninstaller with the Clean up bar and the note, as the main window puts them together, without the sidebar: 690 x 680 (the smallest window, 940 x 680) and 1150 x 860. Settings at its one size, 560 x 640. English only
- Neighbours: the Uninstaller with nothing asked for, which also stands for every other screen that uses the changed header; every card around the new one; the confirm, the clean and the result
- Independent scenario pass: skipped, one screen, one card and a sentence; `/deep-test` had one

### Requirements
| R# | Rows | Status |
|----|------|--------|
| R2 | S1, S2, S3, S5, S8 | verified in pictures; the window itself is M2, M3 |
| R3 | S3, S4 | verified in pictures and tests |
| R4 | S3, S6 | verified in pictures and tests |
| R5 | S6, S9 | verified after a fix; over the real window it's M8 |
| R7 | S7 | verified in pictures; the button is M6 |
| R1, R6, R8 | none | nothing to see in a picture: M1, M5, and the docs |

### Scenario matrix
All light and dark, with made-up apps.

| ID | R# | Scenario | Context | Expected | Status |
|----|----|----------|---------|----------|--------|
| S1 | R2 | The asked app while it's measured | smallest and wide | on top, spinner, tick disabled, files closed | pass |
| S2 | R2 | Measured and picked | same | ticked, files open below it, Clean up at the bottom | pass |
| S3 | R2, R3, R4 | Two asked, both picked; three asked: one picked, one open, one protected | same | on top in that order, each says why it isn't picked | pass |
| S4 | R3 | An open app alone; a protected app alone | same | not picked, no Clean up bar, the row says why and has its button | pass |
| S5 | R2 | Asked with a search typed, sorted by name, list scrolled down | same | search cleared, list at the top, sort kept | pass |
| S6 | R4, R5 | Each of the eight sentences as the note at the top | same | whole, on one line, off the list | pass after U1 |
| S7 | R7 | The card between its neighbours; also 497 wide, as with a scroll bar that always shows | 560 x 640 | lined up, nothing cut off | pass |
| S8 | R2 | The Uninstaller with nothing asked for | smallest and wide | as before these two steps | pass, the same picture to the pixel |
| S9 | R5 | The busy sentence while a confirm, a clean or a result is up | the sheet alone | readable, no button covered | pass after U2, the sheet over the window not seen |

### Bugs fixed
- **U1 (S6):** of several apps, none of which can be shown, a sentence about one was said ("That app is part of macOS"). Now "None of those apps can be uninstalled here." Test: `testEachRefusalHasItsSentence`
- **U2 (S9):** the busy sentence was in the window, behind the sheet that made Dustbunny busy, and gone after six seconds. It now shows at the top of that sheet instead (`AppModel.noticeIsInSheet`), and goes when the sheet closes. Test: `testTheBusyNoteShowsInTheSheet`

Found while making the change below: a line shorter than the usual one moved the search field and the list up by 14 points when a request came in. The line now keeps at least the usual one's height (`ScreenHeader.instead`). `testAScreenThatOpensOnARequestIsLaidOutAsUsual` caught it.

### E2E
None in this repo, none added.

### Not verified
- The sheet over the real window (M8), and whether macOS puts the note where the picture has it
- That the window shows or leaves out the note by `noticeIsInSheet`: read in the code; the answer itself is tested
- That the list stays put at every width: tested at one, seen at two. A line that wraps where the usual one doesn't would still move it by a line
- The flicker of a small app's row while it's measured: a picture can't show it
- With "always show scroll bars", only the card's width was drawn, not the whole screen

### Checks
| Check | Result |
|-------|--------|
| `swift build --build-tests`, from scratch in a folder of its own | no warnings |
| DustbunnyCoreTests | 267, 5 skipped, 0 failures |
| MonitorTests | 327 (36 in FinderServiceTests, 2 new), 0 failures |
| HelperTests | 62, 1 skipped, 0 failures |
| Deliberate breaks | 12 of 12 caught, all restored |

## UX review (deep-ux, 2026-12-23)

**Summary:** the right app was plainly picked, but nothing said it came from Finder, nor that "Clean up" is the button that uninstalls. One line under the title now does.

### Scope
- The Uninstaller after a request, the sentences, the Settings card. Compared with: the other cards, the Login Items screen, the confirm
- Persona: someone who right-clicked an app and never saw the Uninstaller. Same pictures as above. Independent pass: skipped, one line, one card and the sentences

### First impressions
| Screen | What it seems to be for | Main action seen | Matches intent? |
|--------|-------------------------|------------------|-----------------|
| Uninstaller, picked | uninstalling; my app is on top with a tick | Clean up 150 MB | the app yes; "Clean up" isn't "uninstall": fixed with the line |
| Uninstaller, measuring | a list; my app on top, greyed | none | unclear that anything will happen: fixed with the line |
| Uninstaller, app open | my app is open | Quit | yes; that it isn't picked had to be guessed: fixed with the line |
| Settings card | turning something off | Keyboard settings | no: it should tell how to use it. Fixed |

### Suggestions, ranked
Done, all small:
1. **Friction:** say what was chosen in Finder, whether it's picked and what to press, under the title. It changes as apps are measured, picked, unpicked or uninstalled (`testTheScreenSaysWhatWasChosenInFinder`)
2. **Friction:** the card starts with how to use the item; turning it off comes second, and says what to press on the page the button opens
3. **Polish:** the Apple sentence reworded

Kept as is: the card's place (after "When you delete an app") and its button's label; see Decisions.

For `/security-review`: any program can send a request, and the line then says "you chose in Finder" of an app the person didn't choose. It names nothing from the request, says the app is picked, and nothing moves without the confirm.

Left, for the maintainer or a later phase:
1. **Friction, S:** every note set while the clean-up sheet is up is hidden the same way, among them "Moved to the Trash, but History couldn't be saved". Showing all of them there means dropping one condition in `noticeIsInSheet`, but other screens' notes need a look first
2. **Friction, S:** once an open app has quit, the person ticks it by hand. Picking it by itself would go against "nothing is picked unseen"; the line says it isn't picked
3. **Polish, S:** with several apps, mark each row chosen in Finder; today only their place on top tells
4. **Polish, S:** VoiceOver isn't told when the line changes or a note shows, here or on any screen
5. **Polish, S:** the confirm says "1 of these are marked" for one app. Older than this phase

## Review (deep-review, 2026-12-23)

**Verdict:** ready for the maintainer's checks once the fixes are committed. No request could confirm, move, quit or untick anything; several could make Dustbunny read or wait where it shouldn't.

### How
- Range 2b8ab00..4770dc8. Two passes: one with this plan in hand, and an independent reviewer who got the range and the plan but no conclusions
- `/code-review` (high) ran on the range with the first fixes in it: 7 findings, 6 right, 1 wrong
- `/security-review` loaded everything back to phase 35 and `/simplify` wanted four agents, as in phase 26. Both were done by hand on the range
- What a request can and can't do is in [SECURITY-AUDIT.md](SECURITY-AUDIT.md)

### Requirements
| R# | Where | Status |
|----|-------|--------|
| R1, R6 | `build-app.sh`, `FinderService.start` | in place; M1, M5 |
| R2 | `uninstallFromFinder`, `UninstallerModel.ask`, `MonitorWindows.raiseMain` | tested; the window is M2, M3 |
| R3, R4 | `FinderService.match`, `pickAsked` | tested |
| R5 | `busyForFinder`, `noticeIsInSheet` | tested; M8 |
| R7, R8 | the Settings card, README, FOR-AI-AGENTS, ROADMAP | in place; M6 |

### Fixed
All tests are in `FinderServiceTests`, and fail without the fix.

| # | Finding | Test |
|---|---------|------|
| 1 | Without Full Disk Access, picking read inside another app's container | `testARequestReadsNoContainerWithoutFullDiskAccess`, `testWithFullDiskAccessAContainerIsLookedIn` |
| 2 | The same for contacts and other guarded folders, for an app with their name | `testFoldersMacOSAsksAboutAreNotReadForAnAppNamedLikeThem` |
| 3 | A linked `~/Applications` was looked through | `testALinkedApplicationsFolderIsNotFollowed` |
| 4 | Another copy of the app was looked at on a network drive, on the main thread | `testACopyOnANetworkDriveCountsWithoutALook` |
| 5 | Data promised and never handed over stopped Dustbunny | `testARequestThatHoldsItsDataBackDoesNotStopDustbunny`, `testAfterALateOneNothingIsReadForAWhile`, `testAFinishedReadDoesNotHideAStuckOne`, `testALateRequestIsSaid` |
| 6 | Each request of a flood read the folders and measured on its own | `testAFloodOfRequestsIsAnsweredTogether` |
| 7 | A second request ticked again what was just unticked | `testASecondRequestDoesNotUndoAnUntick` |
| 8 | "The app you chose in Finder is picked. Press Clean up next", also of a request another program sent | `testTheScreenSaysWhatWasChosenInFinder` |
| 9 | The same line for an app hidden with "Never show this again", which Clean up leaves | the same, `testAHiddenAppIsShownNotPicked` |
| 10 | In a long confirm the app was below the fold | `testTheConfirmListsAppsFirst` |
| 11 | "Finish what Dustbunny is doing first", over a confirm | reworded; `testEachRefusalHasItsSentence` checks only that each sentence is its own |
| 12 | The busy sentence took the place of a note that matters | `testTheBusyNoteShowsInTheSheet` |
| 13 | "That app isn't there any more" of one that was just updated | `testAnAppThatChangedMeanwhileIsNotPicked` |
| 14 | A picked app that was opened since couldn't be unpicked | `testAPickedAppCanAlwaysBeUnpicked` |
| 15 | Opened from its disk image first, the installed copy never had macOS read its services again | `testServicesAreRefreshedOncePerBuild` |
| 16 | A request dropped for being late said nothing | `testALateRequestIsSaid` |
| 17 | Test gaps: the sentence during a Put back; several apps when a clean starts | `testNothingIsPickedWhileBusy` |
| 18 | "Resume here" and two lines of the plan were out of date | |

Findings 1, 2 and 4 were there before this phase for a tick by hand, and are fixed for both.

### Rejected or left
- "Apps in a linked `~/Applications` are refused though they're listed": wrong, the Uninstaller lists nothing there. Tried; it led to finding 3
- An app picked while the person types another name in the search: the line says it's picked, and the confirm lists it
- A request brings an open confirm to the front, where Return means Move to Trash: any program can do that by opening Dustbunny, and only what that confirm lists goes
- A flood keeps opening the Uninstaller: the same
- A pick stays when the person leaves the Uninstaller, as one made by hand; the confirm lists it first

### Checks
| Check | Result |
|-------|--------|
| `swift build --build-tests`, from scratch in a folder of its own | no warnings |
| DustbunnyCoreTests | 267, 5 skipped, 0 failures, twice |
| MonitorTests | 341 (50 in FinderServiceTests, 14 new), 0 failures, twice |
| HelperTests | 62, 1 skipped, 0 failures, twice |
| Deliberate breaks | 42 tried, all caught in the end; 4 were missed at first, and their tests are stricter now |
| Pictures | the line at the smallest size (two lines, as the usual text) and the confirm with 41 items, dark only; not in the repo |

### Not verified
- Whether macOS really asks when a container is read (M9): the tests show what is read
- A stuck promise through a real service request: tried with two small programs on a pasteboard of their own
- Whether macOS asks when Dustbunny checks that another copy, on a local drive or in Documents, is still there. It only asks for its existence, and did so before this phase
- M0 to M9
