# Phase 26: scheduled scan

## Resume here
- Stage: built, tested and reviewed (2026-12-23), not released. `/deep-test` round 2 on the review's fixes is done: 1 small bug fixed, all tests pass
- Next: commit round 2 (`/deep-ship`). A push or a release needs the maintainer's yes
- Open questions: none (every choice took the recommended option, see Decisions)
- Working tree: v2 at 93d5908; round 2's edits (`Rules.swift`, two test files, this document, ROADMAP) are uncommitted
- Maintainer checks still open, each described where it's linked:
  - The note comes by itself about 5 minutes after start, Show me opens Home with a new scan, and Settings then says "Last scan: now" (Tests in the plan, round 1)
  - The same as a notification, with the icon hidden, also clicked after quitting Dustbunny (plan)
  - No question from macOS without Full Disk Access: with a project folder in Documents, a tool's folder linked there such as `~/.nvm`, and a network folder mounted inside a project folder (plan, round 1, Review)
  - One full-screen app left open past a due time (round 1)
  - A clean of "Safe" finds while the note is up closes it (Review)
  - The Settings card by eye (plan)

## Flow
| Step | Status | Round | Outcome |
|------|--------|-------|---------|
| `/deep-plan` | done | 1 | this plan, no open questions |
| implement | done | 1 | as planned, small deviations noted; 12 new tests, 32 of 33 breaks caught (the last: unneeded code, removed) |
| `/deep-test` | done | 1 | 2 bugs fixed (links into guarded folders; an old note after a scan by hand), 4 tests added, 30 of 30 breaks caught |
| `/deep-ui-test` | done | 1 | rendered pictures, no browser: 11 rows, 2 wrong hints fixed, 3 tests added, 10 of 10 breaks caught |
| `/deep-ux` | done | 1 | 5 small changes to the card's name and texts; 5 suggestions left as they are or for later |
| `/deep-review` | done | 1 | 7 findings fixed (3 on what is read without Full Disk Access), 7 tests added, 24 breaks tried and all caught; ready after a short `/deep-test` on the fixes |
| `/deep-test` | done | 2 | the review's fixes only: 1 small bug fixed (leftovers skipped for a drive in a place the scan doesn't look), 5 tests made stricter, 28 of 28 breaks caught; the Scan button's finds differ from before only as intended |

## Plan

### Sources reviewed
- ROADMAP.md: ground rules, phases 19, 26, 27, 34, 38, Status log up to v2.6.0; AGENTS.md hard rules; README promises; PHASE-27-CLI.md
- Code: `StorageAlerts`, `LeftoverWatcher.swift` (`LeftoverWatcher`, `LeftoverAlert`, `LeftoverNotificationClicks`), `AppModel` (scan, clean, settings), `CLI`, `ScanEnvironment+Live`, `ScanReport`, `Scanner`, `SpaceMapScanner.asksFirst` / `avoided`, `SystemAccess`, `AppPresence`, `SettingsView`, `HomeView`, `DustbunnyApp`, `MonitorComponents` (`openMain`, `MenuBarPanelReader`)
- Tests: StorageAlertsTests, CLITests, LeftoverOfferTests, `temporaryDefaults`
- Measured on this Mac, read-only: `Dustbunny scan` (2.6.0) took 3.0 s the first time and 0.9 s right after, about 3 s of processor time, 57 MB; 122 items, 16.65 GB, 5 GB of it picked. No project folder is guarded there.
- Baseline at bfc659a: `swift build` complete; `swift test` 266 core (5 skipped), 266 monitor, 62 helper (1 skipped), 0 failures
- Not available: the trail tools weren't offered in this session; the code was read directly

### Goal
If the person asks for it, Dustbunny scans once a day, week or month while it runs and says how much could be cleaned. It only tells. Nothing is picked, listed or moved until the person looks, picks, presses Clean up and confirms.

### Requirements
- R1 A setting: never (default), every day, every week, every month. Acceptance: a fresh install and an update from 2.6.0 never scan by themselves.
- R2 The scan runs only while Dustbunny runs, and a missed one is made up later. Acceptance: the due rule, tested with dates.
- R3 Same scan as the Scan button (Smart Scan areas, hidden items, pre-picks). Acceptance: one shared function with `dustbunny scan`, tested on a fake home.
- R4 Only reads and only tells: the lists, picks and screen in the app stay as they are. Acceptance: the quiet scan returns totals only; the fake home is unchanged after it.
- R5 Never makes macOS ask for anything while nobody is there: no folder question, no notification question, no password. Acceptance: guarded project folders are left out without Full Disk Access; notifications are used only when already allowed.
- R6 Waits when it would be in the way: Low Power Mode, a hot Mac, a scan, a clean, a confirm or a Put back under way. Acceptance: tested per state.
- R7 Says something only when it's worth it: 1 GB or more that Smart Scan would pick. Acceptance: tested at the limit.
- R8 A click opens Home and scans again, so what's shown and cleaned is never the old finding. Acceptance: no path or finding is kept from the quiet scan.
- R9 Docs: README, roadmap (phase and Status log), FOR-AI-AGENTS settings table.
- Implicit: no network code, dependency, entitlement, permission, login item or background agent; Full Disk Access stays optional; the text names no file or app.
- Non-goals: cleaning by itself; scanning while Dustbunny is closed; choosing a time of day or the areas; Large Files, Downloads, Duplicates or Mail on a schedule; showing past scheduled scans; a scheduled command-line scan.

### Current state
- `StorageAlerts` (l. 53–62) already looks once an hour while the app runs, first 120 s after start, and tells through `LeftoverAlert.note`: a panel under the menu bar icon, or a notification only when the icon is hidden and notifications are already allowed. It returns false when another note is up.
- `LeftoverAlert.note` takes a `StorageAlerts.Kind` (l. 277) and remembers it in `storageKind` (l. 264), so a replaced storage note is told again. `LeftoverNotificationClicks` (l. 386) sends every ID it doesn't know to Leftovers.
- `AppModel.scan()` (l. 675) sets `phase`, `findings` and `selected`. Run in the background it would change the screen and drop picks made by hand, so the scheduled scan can't use it.
- `CLI.report` (l. 153) makes the same scan, filters and picks without touching the app, as `ScanReport` with totals. But it waits on a semaphore (`CLI.wait`): from the main actor it would freeze the app for the whole scan.
- `ScanEnvironment.fullDiskAccess` leaves out other apps' containers when off. `hasFullDiskAccess` follows macOS only while a window or System Settings is open (`SystemAccess.follow`), so in a menu-bar-only app it can be old.
- Project folders the person added may sit in Documents or Desktop. The default ones never do (`defaultProjectRoots`). Without Full Disk Access macOS asks when such a folder is read.
- Open at login exists (`AppPresence`, Settings → Permissions): only the menu bar helper starts.
- Nothing remembers when the last scan was.

### Approach
**A look once an hour inside the running app (recommended, chosen).** A small `ScheduledScan` has its own loop, like `StorageAlerts`. Each look asks, in this order: is it on, is it due, can it tell anyone, is now a good moment. Only then it runs the shared scan off the main thread, keeps the totals and tells.

Alternatives considered:
- A login agent (`SMAppService.agent`) or launchd job that scans with the app closed: a new background item that macOS announces, with its own Full Disk Access story. More to sign and explain, for a case Open at login already covers.
- `NSBackgroundActivityScheduler`: also works only while the app runs, and hides when and why it ran. The hourly look is easier to test and already used here.
- Calling `AppModel.scan()`: replaces what's on screen and the picks.
- Adding a third `StorageAlerts.Kind`: its setting is an on/off key and its "told until cleared" rule doesn't fit (see "How often it speaks").

The look, in one place:

```
every hour, first 5 minutes after start:
  every != never  and  due(last scan, now)     else wait
  refresh Full Disk Access
  someone can be told (icon shown and no note up, or notifications already allowed)   else wait
  not in the way (R6)                                                                 else wait
  totals = quiet scan (detached, .utility)
  a scan, clean, confirm or Put back started meanwhile → drop it, say nothing
  under 1 GB pickable → remember the date, say nothing
  tell; shown → remember the date; not shown → try at the next look
```

- **Due:** `now - last >= length - 30 min`, or no date yet, or a date in the future (the clock was set back), or a note still owed (below). Lengths are 1, 7 and 30 days. Looks are an hour apart: with the half hour, a Mac that stays on scans at about the same time each day, and one opened a few minutes earlier than yesterday isn't put off by an hour. One stored date covers sleep, a closed app and missed runs: a missed scan runs once, never several times.
- **Any Smart Scan counts:** `AppModel.scan()` stores the same date when it ends. `dustbunny scan` doesn't: it writes no settings (phase 27, R3).
- **Asking "can anyone be told" before scanning** means no scan runs for nobody, and a hidden icon with notifications off can't cause a scan every hour.
- **A note that was replaced before anyone answered is owed:** a separate flag (`scheduledScanOwed`) makes the next look due. The date stays, so Settings keeps showing the last scan. A shown note, a scan with nothing to tell and a scan by hand clear the flag.
- **Its own loop, not `StorageAlerts`'s:** a project folder on a dead network drive could hold a scan up for long; the storage alerts must keep working.

### Changes
| File | Change | Why |
|------|--------|-----|
| Sources/Dustbunny/ScheduledScan.swift (new) | `Every` (never, day, week, month; key `scheduledScan`), `lastKey` (`lastScan`), `owedKey` (`scheduledScanOwed`), pure `due`, `quietRoots`, `inTheWay` (takes plain booleans, like `AppPresence.wantsDockIcon`), `worthTelling`, `text`; `static quietScan(home:applicationFolders:settings:fullDiskAccess:running:…) async -> ScanReport.Totals`, detached at `.utility`; the hourly loop; `open()` for the click; `notificationID` `scheduled-scan` | R1–R8 |
| Sources/Dustbunny/CLI.swift | Split `report`: an `async` core `report(areas:env:hidden:running:protected:now:)`, and the present function builds the environment and waits for it. Same output | R3 |
| Sources/Dustbunny/AppModel.swift | `scan()` stores the date at its end; nothing else. The quiet scan is a function outside the model, so it can't touch lists or picks | R3, R4 |
| Sources/Dustbunny/LeftoverWatcher.swift | `LeftoverAlert.note` takes an `id` and a `replaced` closure instead of a `StorageAlerts.Kind`; a note can be marked as giving way, so a storage note can take the scheduled scan's place; `canTell()`; the click handler knows `scheduled-scan` | R5, R8 |
| Sources/Dustbunny/StorageAlerts.swift | The one call to `note` passes its `id` and `replaced` | needed by the line above |
| Sources/Dustbunny/DustbunnyApp.swift | `ScheduledScan.shared.start()` next to `StorageAlerts.shared.start()` | R2 |
| Sources/Dustbunny/SettingsView.swift | A card after "When space runs low" with a picker, when the last scan was, and a hint when it can't run or tell; the Notifications note names it too | R1, R5 |
| Tests/MonitorTests/ScheduledScanTests.swift (new) | see Tests | |
| README.md, docs/ROADMAP.md, docs/FOR-AI-AGENTS.md | "Alerts" and Smart Scan lines; phase 26 (it says "proposal" until then) and Status log; the settings keys | R9 |

Deliberately not changing (but see the Decisions from `/deep-test` and `/deep-review` on `Rules` and `Scanner`): `Scanner`, `Rules`, `PathGuard`, `Cleaner`, `HistoryStore`, the updater, the root helper, entitlements, Info.plist, build and release scripts, the JSON of `dustbunny scan`, the storage alerts' limits and rules.

Details that are easy to miss:
- **Project folders without Full Disk Access** (`quietRoots`): leave out each folder that is, is inside, or contains a place in `SpaceMapScanner.avoided(home:fullDiskAccess: false)` (Desktop, Documents, Downloads, iCloud Drive and other cloud folders), or is under `/Volumes` (macOS asks for removable and network drives too). Compare the plain paths first and drop those; only then resolve links (`SpaceMapScanner.realURL`) in the folders that are left and compare again, so a link into Documents counts and no path inside a guarded folder is touched. Do it in the detached task: a dead drive can be slow to answer. With Full Disk Access all folders stay in.
- **Full Disk Access** is read again right before each scan (`SystemAccess.refreshFullDiskAccess()`); an old "on" would walk other apps' containers and make macOS ask.
- **`quietScan` must not use** `pickLock` or `needsPassword` of the model: they fill `protectedPaths`, which the rows on screen use. Use the shared core with `AppModel.runningApps()` and `MoveCheck.needsPassword`, as the command line does.
- **Click:** `openMain`, then Home and `scan()`. While a clean, a confirm or its result, or a Put back is up, it only brings the window forward.

### The setting and the note (proposed text; the card's was changed in `/deep-ux`, see UX review)
- Card "Scan by itself", with a picker: Never, Every day, Every week, Every month.
- Card note: "Runs the same scan as the Scan button while Dustbunny is open or in the menu bar, and tells you when there's over 1 GB to clean. It looks once an hour whether it's time, and waits in Low Power Mode. It only looks: nothing is picked or moved until you do it."
- Under the picker, when it's on: "Last scan: yesterday" or "No scan yet".
- Hints, only when it's on: Open at login is off → "Dustbunny has to be running. Open at login, above, takes care of that."; no icon and notifications not allowed → "Dustbunny can't tell you: its menu bar icon is hidden and notifications are off."; a project folder is left out → "Without Full Disk Access it leaves out project folders in Documents, Desktop, Downloads, cloud folders and other drives."
- Note title: "5 GB can be cleaned". Body: "Your scheduled scan found caches, logs and build data that rebuild themselves. Another 11.6 GB is for you to look through. Nothing moves until you pick and confirm." The middle sentence goes when there's nothing else. Buttons: Not now, Show me.

### Implementation order
1. Split `CLI.report` → verify: CLITests and ScanReportTests unchanged and green
2. `LeftoverAlert.note` with `id`, `replaced` and giving way; `StorageAlerts` passes its own → verify: StorageAlertsTests, LeftoverOfferTests
3. `ScheduledScan`'s pure parts with their tests → verify: focused tests
4. `quietScan`, the date in `AppModel.scan()`, the loop, the click, the start → verify: build without warnings, focused tests
5. Settings card → verify: rendered pictures, light and dark, each hint shown
6. Docs → verify: `swift build` without warnings, all of `swift test`

### Cross-repo / ship order
N/A: one repo. Releasing needs the maintainer's yes; the cask changes only with a release.

### Edge cases
| Case | Handling |
|------|----------|
| Setting never touched, or a value this version doesn't know | Never |
| Turned on for the first time | No date yet, so it's due: runs within the hour. A recent Smart Scan by hand moves it |
| Changed from month to day | Due at the next look if a day has passed |
| Turned off during a scan | The setting is read again before telling; nothing is said |
| App closed when due | Runs 5 minutes after the next start, once |
| Mac asleep | Wall-clock dates; the hourly wait counts sleep time, so the look comes soon after waking |
| Clock set back, time zone or summer time | A date in the future is due; dates are absolute, so zones don't matter |
| Low Power Mode, or macOS says the Mac is hot (`thermalState` serious or critical) | Waits for the next look |
| On battery | Runs: about 3 s of processor time |
| Always in Low Power Mode | Never runs; the card's note says so |
| Scan, area scan, clean, confirm or its result, Put back under way | Waits for the next look |
| One of those starts during the quiet scan | The result is dropped, nothing said |
| Person presses Scan during it | Both only read; the person's scan stores the date |
| A clean starts and ends during it | The figure can be a little high; the click scans again |
| No Full Disk Access | Same as Smart Scan without it, less the guarded project folders |
| Full Disk Access turned off since the last look | Read again before the scan |
| Every project folder guarded | Old Projects finds nothing; the rest works |
| A project folder contains a guarded one (home itself) | Left out whole |
| Project folder on a drive that isn't there | Nothing found, as today |
| A dead network drive (with Full Disk Access) | This scan hangs; the storage alerts and the app go on; the next start begins again |
| Item vanishes during the scan | `stillThere` drops it |
| Another note is up | No scan; tries at the next look |
| Its own note is still up at the next due date | No scan and no second note; a click scans again anyway |
| Leftovers or storage note replaces it | It's owed: a new scan at the next look where it can be told. The last scan's date stays |
| Disk nearly full while its note is up | The storage note takes its place; it would otherwise be held back by a less important one |
| Menu bar window opened | The note closes, as the others do; it counts as told |
| Icon hidden, notifications not allowed or never asked | No scan, macOS isn't asked, Settings says so |
| Notification clicked after Dustbunny quit | macOS starts the app; the handler is set at launch (`listenForClicks`), then Home and a scan. `openMain` does nothing if `AppModel.shared` isn't there yet: maintainer check |
| Notification clicked days later | Scans again, so the figure on it doesn't matter |
| Picks made by hand, then Show me | Scans again, which picks anew, as "Scan again" does; picks from tools with their own scan stay |
| Update installs during it | The app quits; no date was stored, so it runs after the start |
| Another user logged in | Has settings of their own; both only read |
| Two copies running for one user (a build next to the installed app) | They share the settings, so both may scan and tell; both only read |
| Privacy | The note has sizes only, no names or paths; only a date and the owed flag are stored |
| Languages | N/A: English only, as the app; sizes through `Bytes.format` |
| Accessibility | A standard picker with a label; the note is the existing view |

Regression risks: `CLI.report`'s output (CLITests pin it, and its caller keeps the same function); the storage and leftovers notes after the change to `note` (existing tests, plus one on giving way); clicks on their notifications (test on the ID); `AppModel.scan()` gets one line that stores a date.

### Tests
New, `Tests/MonitorTests/ScheduledScanTests.swift` (settings through `temporaryDefaults`, files in a temporary home):
- `testOffUntilAskedFor`: no value and an unknown value are never due (R1)
- `testDueOncePerPeriod`: each length just under and at the limit, no date, a date in the future, a note owed, three months missed is due once (R2)
- `testQuietRootsLeaveOutWhatMacOSAsksAbout`: Documents, a folder in it, a link into it, home itself, iCloud Drive and `/Volumes` go; `~/www` and `~/Documents2` stay; with Full Disk Access all stay (R5)
- `testWaitsWhenInTheWay`: each busy state alone, Low Power Mode and heat, on the pure rule (R6)
- `testSpeaksOnlyFromOneGigabyte`: just under and at the limit; a lot to look through but little to pick stays quiet (R7)
- `testTextSaysWhatCanGoAndWhatToLookThrough`: with and without the second figure; no path or name (R7)
- `testQuietScanCountsWhatTheCommandLineDoes`: `quietScan` on a fake home with a free, an open-app and a hidden cache and a project in Documents: exact totals, equal to `CLI.report`'s for the same project folders; the home unchanged (R3, R4, R5)
- `testClickOpensTheRightPlace`: `scheduled-scan`, both storage IDs, `leftovers` and an unknown ID (R8)
- `testAStorageNoteTakesItsPlaceButNotTheOtherWay` (as a pure rule), `testAReplacedNoteIsOwedAndKeepsTheDate`

Updated: StorageAlertsTests only if `note`'s new shape needs it; its count of 6 keys stays, as no kind is added. CLITests: no change expected; a change there would be a regression.

E2E: no UI test setup in this repo, none added. Each test is proven by breaking the code it covers, as in earlier phases.

Run with: `swift test --filter ScheduledScanTests`, then `swift build` and `swift test`.

Maintainer checks (need a real run or eyes):
- With the setting on and no date stored, the note comes about 5 minutes after start and Show me opens Home with a new scan
- The same with the icon hidden and notifications allowed; the notification clicked after quitting Dustbunny
- Without Full Disk Access and with a project folder in Documents: no question from macOS
- The Settings card by eye

### Assumptions
- `Task.sleep` counts time asleep (it uses the continuous clock), as `StorageAlerts` already relies on. If not, the look comes up to an hour of awake time later.
- Running the quiet scan as `.utility` keeps the Mac responsive; not measured inside the app. `dustbunny scan` was measured at normal priority.
- Resolving a link whose target is in a guarded folder doesn't make macOS ask (listing its contents does). Covered by the third maintainer check.

### Out-of-scope observations
- The storage alerts use `hasFullDiskAccess` without reading it again first; a stale "on" there only measures the Trash as empty. Left as is.
- A manual scan with a project folder in Documents and no Full Disk Access makes macOS ask, as designed: the person is there.

## Implementation notes
2026-12-23, all six steps done in order.

- Results: a build from scratch and `swift build` without warnings; `swift test` 266 core (5 skipped), 278 monitor (12 new), 62 helper (1 skipped), 0 failures. CLITests, ScanReportTests, StorageAlertsTests and LeftoverOfferTests unchanged and green.
- Deliberate breaks: 33 tried, 32 caught. The one missed was a second spelling of the guarded folders for a home reached through a link: resolving links gives the same answer, so the code was removed and its test kept. With such a home (rare) a folder in Documents is resolved before it is left out, which only looks its path up and lists nothing (third assumption, third maintainer check). The 7 breaks on `quietRoots` were run again after that, all caught.
- Rendered pictures looked at, light and dark: the card off, with no scan yet, with each hint alone and with all three; the note with and without the second figure. Nothing cut off. Not in the repo.

Deviations from the plan, none changing scope:
- The look's order of questions is a function that is handed what it asks (`look(_:now:inTheWay:canTell:scan:tell:)`), so it is tested too: `testALookScansOnlyWhenItCanTell` and `testWhatHappensDuringTheScanDropsItsResult` are extra tests.
- After the scan the whole "in the way" rule is asked again, Low Power Mode and heat included, not only the busy states: the result is dropped and the next look tries again.
- Full Disk Access is read again right before the scan, after "can anyone be told" and "in the way" instead of before them.
- The date is stored as a number (seconds since 1970), so the Settings card follows it by itself on macOS 14.
- The picker is a segmented control, as the app's other pickers.
- `quietRoots` ignores letter case, as most Macs do.
- The "can't tell" hint also shows when macOS hides the icon behind the notch, as the scan itself decides by that. It is looked at when Settings opens and a second after the icon's switch changes.

Not tested by code: the loop's timing, `AppModel.scan()` storing the date (a test would scan the real home), a note really being replaced on screen (its rule and the owed flag are), and the click opening Home. They're in the maintainer checks or for `/deep-test`.

## Unit test pass (deep-test, 2026-12-23)

**Verdict:** proven at code level after two fixes; what needs a running app or macOS's own answer stays a maintainer check.

### Scope
- Target: 22a95f0 against bfc659a. Reference: this plan (R1–R9, edge cases).
- Baseline: 266 core (5 skipped), 278 monitor, 62 helper (1 skipped), 0 failures.
- Independent edge-case pass: 7 cases: 1 bug (B2), 1 for the maintainer checks (full screen), 1 wording fix (two copies), 4 as decided or as before (below).

### Change model
| Unit | Purpose | Inputs and sources | Invariants | Callers |
|------|---------|--------------------|------------|---------|
| `due`, `scanned`, `replaced` | R1, R2 | settings, the clock | never without the setting; a scan clears "owed" | `look`, `AppModel.scan`, `LeftoverAlert` |
| `look` | R2, R4, R6, R7 | the above, app state, Low Power Mode, heat | no scan unless due, tellable and not in the way; asked again after the scan | the hourly loop |
| `quietScan`, `quietRoots`, `quietRules` | R3–R5 | saved project and hidden folders, links on disk, Full Disk Access | same totals as `dustbunny scan`; opens no guarded folder without Full Disk Access | `look`; `quietRoots` also Settings |
| `CLI.report` | R3 | areas, environment | `dustbunny scan` unchanged | the command line, `quietScan` |
| `LeftoverAlert.note`, `show`, `canTell`, `dismiss` | R5, R8 | the icon's place, the note that's up | one note at a time; a replaced one is told to its owner | storage alerts, leftovers, scheduled scan, the menu bar window |

### Edge cases tested in this pass
| # | Case, and what produces it | Test | Result |
|---|----------------------------|------|--------|
| E1 | A tool's folder is a link into Documents, iCloud Drive or another drive (dotfiles, AI models on an external disk), no Full Disk Access | `testQuietScanFollowsNoLinkIntoAGuardedFolder`, `testQuietRulesLeaveOutOnlyWhatALinkLeadsAway` | bug B1, fixed |
| E2 | The note is up, the person scans by hand, then another note comes | `testWhatHappensToANoteThatIsUp` | bug B2, fixed |
| E3 | Storage note over the scheduled one, leftovers over either, "Not now", then another note | same | pass |
| E4 | Each busy state of the app itself, not only the rule: scan, area scan, clean, confirm, Put back | `testEachBusyStateOfTheAppIsInTheWay` | pass |

Ruled out or left as decided:
- Areas that list Documents, Downloads or Mail directly: not in Smart Scan, so never in this scan.
- `~/Applications` being a link into Documents or another drive: tried on a temporary home, it isn't followed, with or without Full Disk Access (Foundation doesn't list through a link in the folder's own place).
- Duplicates, Similar Images, Space Map or a Maintenance task under way: doesn't hold the scan up, see Decisions.
- Quitting with an unanswered note up, or a notification nobody looked at: shown counts as told (plan).
- The icon turned off while a note is up: a notification may come next to it, as for storage notes before this change.

### Test audit
- The 12 tests of the implementation: all kept. None removed or weakened; no test from before this phase was touched.
- Added 4: the ones in the table above. `ScheduledScanTests` now has 16.
- Small openings for tests: `LeftoverAlert.findIcon` (tests put the icon far off the screen, so no note shows) and `inTheWay(_ model:lowPower:heat:)`.
- Deliberate breaks: 30 tried, 30 caught, all restored. 29 were caught on the first run; the last (the date after a scan by hand) once its test was made stricter.

### Bugs
- **B1 (R5), fixed:** without Full Disk Access the scheduled scan followed a tool's folder that is a link into a guarded place (`~/.nvm` to dotfiles in Documents, `~/.ollama` to another drive, `~/Library/Developer`, `~/.cache`), where macOS can ask with nobody there. `quietRoots` covered project folders only. Now `quietRules` leaves those rules out, by the same definition of guarded; each rule says which fixed folders it looks in (`Rule.fixedFolders`, no default case, so a new kind has to answer). The Scan button and `dustbunny scan` are unchanged. Before the fix the test found 6 items instead of 2.
- **B2, fixed:** a scan by hand left the scheduled scan's note up with its old figure. It held back the next scan, and when another note took its place it was marked owed, so a scan and a note followed within the hour. `AppModel.scan()` now calls `scannedByHand()`, which also closes that note, and only that one.

### Checks
| Check | Result |
|-------|--------|
| `swift package clean`, `swift build` | complete, no warnings |
| `swift test` | 266 core (5 skipped), 282 monitor, 62 helper (1 skipped), 0 failures |

### For the next steps
- `/deep-ui-test`: the note now closes when a scan by hand ends. No layout or text changed, so the pictures of the card and the note still hold.
- `/deep-ux`: the Settings hint about Full Disk Access names project folders only (the README names linked tool folders too). With the icon hidden, an old notification stays in Notification Center after a scan by hand; a click on it scans again. "Another X is for you to look through" also counts caches of apps that are open.
- `/deep-review`: `Rules.swift` changed (one read-only property), so `/security-review` covers it too.

### Not verified (maintainer checks, besides those in the plan)
- That macOS really stays silent: the tests prove what is opened, not when macOS asks. Third check: also with a tool's folder linked into Documents (such as `~/.nvm`), no Full Disk Access.
- `AppModel.scan()` storing the date and closing the note: it always scans the real home, so no test calls it. Press Scan with a note up: it closes, and Settings says "Last scan: now".
- The loop's timing (5 minutes, then hourly) and the click opening Home with a scan: a test would only repeat the two numbers, or scan the real home.
- With an app in full screen or the menu bar hidden by itself, Dustbunny may not find its icon; with notifications off too, the scan would then wait. Leave one full-screen app open past a due time.

### Round 2 (2026-12-23): the review's fixes

**Verdict:** proven at code level after one small fix. The maintainer checks stay as they were.

**Scope:** 93d5908 against 7411bde. Baseline: 267 core (5 skipped), 291 monitor, 62 helper (1 skipped), 0 failures. No independent edge-case pass: one commit, made from what two reviewers had found.

**The Scan button and `dustbunny scan`.** Both commits were unpacked into temporary folders and ran every rule on the same made-up home: an example for each rule, private files, FaceTime's folder next to other apps' of the same shape, a leftover in each of the nine folders, and nine forms of nvm's alias file. Compared by rule, path, title, safety, size and owners:

- With Full Disk Access: the same, but for FaceTime's two caches.
- Without: the same, but for those two and the leftover in `Library/Cookies`.

The code after the scanner (picks, locks, hidden items) isn't in the commit. Round 2's own fix touches only `Rule.fixedFolders`, which nothing but `quietRules` reads.

**Edge cases**
| # | Case, and what produces it | Test | Result |
|---|----------------------------|------|--------|
| E5 | An ordinary Mac: home under `/Users`, this Mac's real list of drives, no links | `testOtherDrivesAreLeftOutWhereverTheyAre` | pass, nothing left out |
| E6 | Home on another drive, a project folder on the start-up disk | same | pass, both kept |
| E7 | The same for real: home on one small disk image, a project folder on a second, one on the start-up disk | run once, not kept: the images were mounted in a temporary folder and removed | pass: all 33 rules and three of four folders kept; only the second drive and a link to it left out |
| E8 | A drive mounted in `Library/Group Containers` or `Library/Containers` (some drive apps do that), or one of those folders is a link | same as E5, and `testQuietRulesLeaveOutOnlyWhatALinkLeadsAway` | bug B3, fixed |
| E9 | nvm's alias file is a link into Documents and names one that isn't | `testQuietRulesFollowTheFileNamingTheVersionInUse` | pass; no test covered it |

Ruled out: a project folder saved as `/Volumes/Macintosh HD/…` (the folder panel gives the short path).

**Bug**
- **B3 (R5), low, fixed:** `quietRules` left out the rule for deleted apps' leftovers when a drive was mounted inside `Library/Containers`, `Library/Group Containers` or `Library/Cookies`, or one of them was a link. Without Full Disk Access the scanner doesn't look there at all since V4, so nothing would have been asked. The leftovers were missing from "Another X is for you to look through", and Settings said something was left out. `Rule.fixedFolders` no longer names those three. The scan opens nothing more than before.

**Test audit:** nothing removed or weakened, no new test function; five tests check more:
- `testOtherDrivesAreLeftOutWhereverTheyAre` (E5, E6, E8), `testQuietRulesLeaveOutOnlyWhatALinkLeadsAway` (E8), `testQuietRulesFollowTheFileNamingTheVersionInUse` (E9)
- `testACleanOfWhatSmartScanFoundClosesTheNote`: what went isn't picked any more
- `RulesSafetyTests.testAppDataMacOSAsksAboutIsLeftOut`: a leftover in each of the nine folders. With Full Disk Access all are found, without it all but the three
- 28 deliberate breaks, all caught in the end and restored. Two were missed at first: a linked alias file being read all the same (E9), and picks kept for what went.

**Checks:** `swift build` from scratch in a folder of its own and in the repo: complete, no warnings. `swift test`: 267 core (5 skipped), 291 monitor, 62 helper (1 skipped), 0 failures.

**Not verified:** as in round 1 and the Review. The comparison ran on a made-up home, not on this Mac's real files.

## UI test pass (deep-ui-test, 2026-12-23)

**Verdict:** what a picture or the code can show holds after two fixes; the running app stays a maintainer check.

### Scope
- Pictures drawn from the app's own views by a temporary test (removed), with made-up settings; not in the repo. No app was started.
- Contexts: light and dark. Settings has one size, 560 x 640, so there is no wide window: the card is 512 wide, or 497 with a scroll bar that always shows. The note is always 330 wide. English only.
- Neighbours: every other card in Settings, looked at in the same pictures. The app's other pickers were compared in the code: the same control.
- Independent scenario pass: skipped, one card and one note.

### Scenario matrix
| ID | R# | Scenario | Context | Expected | Status |
|----|----|----------|---------|----------|--------|
| S1 | R1 | Card never touched | card, light and dark, 512 and 497 wide | Never is chosen, no last scan, no hint | pass |
| S2 | R1 | Turned on, no scan stored | same | says what comes next | pass after U4 |
| S3 | R2 | Last scan seconds, a day, weeks, over a year ago, and in the future | same | plain words, never "in 2 hours" | pass |
| S4 | R2 | Open at login off | same | says Dustbunny has to run, and what helps | pass |
| S5 | R5 | Icon hidden and notifications off | same | says it won't scan, and what to do | pass after U2 |
| S6 | R5 | A project folder or a linked tool folder left out | same | says so; nothing with Full Disk Access | pass after B3 |
| S7 | R1, R5 | All hints at once | same | nothing cut off, the important one stands out | pass after U2 |
| S8 | R1 | Card in the whole Settings screen, off and on | 560 x 640, light and dark | in its place, lined up with its neighbours | pass |
| S9 | R5 | Notifications row | same | names the scheduled scan, not cut off | pass |
| S10 | R7 | Note: both figures, only the first, very long ones (123.45 GB and 1.11 TB) | 330 wide, light and dark | right figures, no name, nothing cut off | pass |
| S11 | R5 | The hints follow the state the scan itself decides by | code, compared with `look`, `canTell`, `quietScan` | same answer | pass after B3 and B4 |

R3, R4, R6, R8 and R9 have nothing to see in a picture: tests and the maintainer checks cover them. In S4 to S7 the card was handed the state. In S8 it came from the test process itself (no icon, Open at login and notifications off), and the card showed the matching hints.

### Bugs
- **B3 (S6, S11), fixed:** Settings looked only at project folders, so a tool's folder left out because it links into Documents or another drive went unsaid. `ScheduledScan.leavesOut` now asks the same two functions as the scan. Test: `testSettingsSaysWhenSomethingIsLeftOut`.
- **B4 (S11), fixed:** whether the icon shows was looked at again only when its own switch changed. More figures make the icon wider and macOS can hide it behind the notch, so the "can't tell you" hint could be wrong until Settings opened again. Now the card looks itself, also when the figures change: at once, a second later and 4 seconds after that, as a figure just turned on can take that long to show. It uses `LeftoverAlert.findIcon`, as the scan does. Test: `testSettingsLooksForTheIconAgain`.

Notifications: Settings counts provisional permission as allowed and `canTell` doesn't, but Dustbunny never asks for that kind, so they can't differ.

### Tests
- Added 3 to `ScheduledScanTests` (now 19): the two above and `testLastScanInSettings`. 10 deliberate breaks, 10 caught, all restored.
- E2E: none in this repo, none added.

### Checks
| Check | Result |
|-------|--------|
| `swift build` from scratch, in a folder of its own | complete, no warnings |
| `swift test` | 266 core (5 skipped), 285 monitor, 62 helper (1 skipped), 0 failures |

### Not verified (maintainer checks, besides those above)
- The picker with the window in front (pictures always show it as in a window behind), by keyboard and with VoiceOver.
- The real note under the icon, and B4 on a Mac with a notch: turn on figures until the icon goes, with notifications off.

## UX review (deep-ux, 2026-12-23)

**Summary:** the card is quick to understand and fits its neighbours. The biggest problem was that the one hint that means "nothing will happen" looked like small print and didn't say so.

### Scope
- Screens: the card, the Notifications row, the note. Compared with "When you delete an app", "When space runs low", "Usage history" and the app's other pickers. Persona: someone who opens Settings for the first time.
- Independent pass: skipped, one small component.

### Tasks
| Task | Done? | Friction |
|------|-------|----------|
| Have it scan every week | yes | "No scan yet" didn't say when, and was wrong after an update from 2.6.0 with scans by hand |
| Find out why no note ever comes | partly | the hint didn't say that no scan runs, nor what to do |
| Know that nothing gets cleaned | yes | it was the last of three lines |
| Recognise the note as this setting | partly | the note says "scheduled scan", the card said "Scan by itself" |

### Changes made
| ID | Severity | Change |
|----|----------|--------|
| U1 | friction | One name: the card is "Scheduled scan", as in the note and the Notifications row. README and roadmap follow |
| U2 | friction | "It won't scan now, as it couldn't tell you: the menu bar icon is hidden and notifications are off. Turn on Notifications, above, or bring the icon back.", first and in the bold used for other urgent lines in Settings |
| U3 | friction | The Full Disk Access hint names project and tool folders (with B3) |
| U4 | friction | With no date stored: "The first scan is due within the hour.", or "No scan yet." while it can't tell anyone |
| U5 | polish | The card's text is two lines instead of three: "The same scan as the Scan button, while Dustbunny runs. A note tells you when 1 GB or more is safe to clean. It waits in Low Power Mode and never cleans by itself." "1 GB or more" is the real limit; it said "over". The hourly look isn't needed to use it |

### Left as they are, or for later
- **The picker's grey selection when the window isn't in front** (polish): kept. It still reads as chosen, unlike a grey switch, which reads as off; the app's three other pickers do the same. If changed, change all four.
- **"Show me" in peach on the light note** (polish): low contrast, from `SoftButtonStyle`, used all over the app. For a pass over the whole app.
- **The Notifications row** gets longer with every kind of note (polish): fine for now; with a fifth kind, reword it.
- **"Last scan: 30 seconds ago"** stays as it was drawn while Settings is open (polish): the Updates card does the same.
- **Home itself as a project folder** is left out whole, while the hint speaks of folders kept in Documents and the like (polish): rare, kept short.

## Review (deep-review, round 1, 2026-12-23)

**Verdict:** ready after a short `/deep-test` on the fixes. Every requirement is built and nothing was added that wasn't asked for. The gaps were in R5 (what is read without Full Disk Access), and all found are closed. One rare case stays, under "Not verified".

### How
- Range bfc659a..7411bde. Two passes: this one and an independent reviewer that got the plan, not the conclusions. `/code-review` (high) ran as well and found V1 and V2 on its own.
- `/code-review` (high) ran again on the fixes alone and named four things: two were real and are part of V2 and V5 below (a drive mounted inside a tool's folder; a leftover moved closed the note for a month). The other two are under "Left as they are".
- `/simplify` and `/security-review` were done by hand, in one read of the whole change with the fixes, against AGENTS.md: the security skill took a much longer range, back to phase 35, and the simplify skill's four agents were too much for a change this size. Simplify: the two path checks became one (`touches`). Security: V1, V2 and V4, nothing else of high or medium weight.

### Findings, all fixed
| ID | Severity | Finding | Test |
|----|----------|---------|------|
| V1 (R5) | medium | The rule for old Node versions also reads `.nvm/alias/default` and the files it names. With one of those linked into Documents, the scan opened a file there. Now each is looked at before it's read | `testQuietRulesFollowTheFileNamingTheVersionInUse` |
| V2 (R5) | medium | Only `/Volumes` counted as another drive. One mounted elsewhere (a network folder in home or in a project folder) was walked, also when mounted at or inside a tool's folder, and a link through `/System/Volumes/Data` hid where it leads. Now macOS's list of mounted drives counts | `testOtherDrivesAreLeftOutWhereverTheyAre` |
| V3 | low | The loop ran at the priority of whoever started it, which raised the scan above `.utility`. Now it's `.utility` itself | `testTheLoopLooksAtLowPriority` |
| V4 (R5) | low | FaceTime's folder was looked through for caches, and `Library/Cookies` listed without Full Disk Access, though the app counts both as places macOS asks about. Not known whether macOS asks or only refuses | `RulesSafetyTests.testAppDataMacOSAsksAboutIsLeftOut` |
| V5 | low | A clean left the note up with its old figure, where it held back the next scan. Now it closes once a "Safe" find went (B2 did it for a scan by hand); any other find leaves it up | `testACleanOfWhatSmartScanFoundClosesTheNote` |
| V6 | low | Settings: on a slow drive, the answer from before Full Disk Access was turned on could replace the new one, and the hint stayed | `testAnOldAnswerForSettingsIsDropped` |
| V7 | low, tests | Nothing covered what the loop hands the scan and the note: "Full Disk Access always on" passed every test. The two are functions of their own now (`scan`, `tell`) | `testTheScanReadsFullDiskAccessAgain`, `testWhatHappensToANoteThatIsUp` |

- This document's "Resume here" was out of date; corrected.
- That macOS lists a drive mounted outside `/Volumes` was checked with a small disk image, mounted in a temporary folder and removed again.
- 24 deliberate breaks, all caught in the end and restored. One was missed at first (a drive mounted above a tool's folder); its test was added.
- One fix was wrong at first: with a home kept on a drive in `/Volumes`, every rule with a folder of its own was left out. Fixed, and in `testOtherDrivesAreLeftOutWhereverTheyAre`.

Left as they are:
- **A drive mounted in an Applications folder** is read by the scan. `LeftoverWatcher` already lists those folders in the background from the start, so the scan adds no new question; leaving the folder out would make its apps look deleted.
- **`Library/Cookies` in `LeftoverWatcher` and the Uninstaller** is read without Full Disk Access, as before this phase (`AppTraces.traces`). Out of scope; if the maintainer check shows that macOS asks there, close it the same way.

### Requirements
| R# | Where | Proven by | Status |
|----|-------|-----------|--------|
| R1, R2 | `Every`, `due`, `scanned`, `loop` | `testOffUntilAskedFor`, `testDueOncePerPeriod`, `testALookScansOnlyWhenItCanTell` | done |
| R3, R4 | `quietScan`, `CLI.report` | `testQuietScanCountsWhatTheCommandLineDoes` | done |
| R5 | `quietRoots`, `quietRules`, `scan`, `LeftoverAlert.canTell` | the tests on them, V1, V2, V4 | done; macOS's silence is a maintainer check |
| R6, R7 | `inTheWay`, `look`, `worthTelling` | `testWaitsWhenInTheWay`, `testEachBusyStateOfTheAppIsInTheWay`, `testSpeaksOnlyFromOneGigabyte` | done |
| R8 | `open`, `clickScans`, `told(by:)` | `testClickOpensTheRightPlace` | done; the click itself is a maintainer check |
| R9 | README, roadmap, FOR-AI-AGENTS | read against the code | done |

### Checks
| Check | Result |
|-------|--------|
| `swift build` from scratch, in a folder of its own | complete, no warnings |
| `swift test` | 267 core (5 skipped), 291 monitor, 62 helper (1 skipped), 0 failures |

### Not verified (maintainer checks, besides those above)
- Whether macOS asks or only refuses in V1, V2 and V4: the tests prove what is opened. Third check of the plan: also with a network folder mounted inside a project folder, no Full Disk Access.
- A drive mounted into a project folder in the seconds the scan runs is walked: the list is read when it starts.
- `AppModel.clean()` reaching `forget` (V5): it uses the real Trash, so no test calls it.

## Decisions
The maintainer's standing answer (2026-12-23): "pick suggested solutions, don't ask me anything unless absolutely needed". Each line is the recommended option taken on the maintainer's standing answer; none was answered one by one. No choice needs a new permission or touches a hard rule.

| Question | Options | Taken |
|----------|---------|-------|
| **Build it now** (roadmap: "decide before building") | A. yes; B. leave it as a proposal | A: the maintainer asked for this phase |
| **What starts it** | A. a look once an hour inside the running app; B. a login agent that also works when closed; C. `NSBackgroundActivityScheduler` | A: no new background item |
| **App not running** | A. made up once after the next start, and Settings points to Open at login; B. skip missed scans | A |
| **On or off at first** | A. off; B. on, weekly | A: a scan nobody asked for would surprise |
| **How often** | A. a picker: never, day, week, month; B. a switch, always weekly; C. day and time | A: one control, no clock to manage |
| **Which areas** | A. Smart Scan's; B. also Large Files and Downloads; C. let the person choose | A: same as the Scan button, never asks about Downloads or Documents |
| **Battery** | A. wait in Low Power Mode and when the Mac is hot; B. only when plugged in | A: about 3 s of work; some laptops are rarely plugged in |
| **No Full Disk Access** | A. scan without it, leaving out project folders macOS would ask about; B. don't scan; C. let macOS ask | A: no question appears with nobody there |
| **Something already running** | A. wait for the next look; B. queue it right after | A |
| **When it speaks** | A. 1 GB or more that Smart Scan would pick; B. any find; C. everything found counts | A: small caches always come back, and "Check first" finds aren't a promise |
| **How often it speaks** | A. after each scheduled scan over the limit; B. once until cleared, like the storage alerts | A: the period chosen is the limit on notes. With B, caches on a developer's Mac rarely fall far enough, so it would speak once and never again |
| **How it's told** | A. the existing note under the icon, or a notification when that's hidden and already allowed; B. always a notification | A: never asks for a permission |
| **What the click opens** | A. Home with a new scan; B. the stored finds | A: nothing old can reach Clean up |
| **What is kept** | A. only the date of the last scan and whether a note is owed; B. also the finds or a log | A: the README says Dustbunny keeps almost nothing |
| **Scans by hand** | A. count, so the next one moves; B. don't count | A |
| **A tool's folder that links into a guarded place** (found in `/deep-test`) | A. leave out just those rules, by the same definition as project folders; B. follow no linked folder at all; C. say so in the README | A: the README promises no question. It adds a property to `Rule`, though `Rules` was not meant to change |
| **Other tools at work** (Duplicates, Similar Images, Space Map, Maintenance; found in `/deep-test`) | A. don't wait for them; B. count them as a scan under way | A: the plan's list names scans of findings, a clean, a confirm and Put back; these only read or don't touch what is scanned, and the quiet scan takes seconds |
| **A scan by hand while the note is up** (found in `/deep-test`) | A. close the note; B. leave it, only don't mark it owed | A: its figure is old, and it would hold back the next scan |
| **Two notes at once** | A. a storage note takes the scheduled scan's place, not the other way round; B. first come, first served | A: a full disk matters more |
| **The card's name** (`/deep-ux`) | A. "Scheduled scan", as the note and the Notifications row say; B. "Scan by itself" everywhere; C. keep both | A: one thing, one name |
| **The hint that it can't tell you** (`/deep-ux`) | A. say that it won't scan and what to turn on, in bold; B. only reword it; C. keep | A: it's the one state where nothing happens at all |
| **Tool folders left out** (`/deep-ui-test`) | A. Settings says so too; B. only the README | A: the hint should follow what the scan does |
| **No date stored** (`/deep-ux`) | A. say when the first scan is due; B. keep "No scan yet" | A: B is wrong for someone who scanned with an older version |
| **The card's length** (`/deep-ux`) | A. two lines, without the hourly look; B. keep three | A |
| **`Scanner` changes after all** (V1, V4, `/deep-review`) | A. leave FaceTime's folder alone always, `Library/Cookies` without Full Disk Access; B. only for the scheduled scan; C. only a maintainer check | A: only stricter, and FaceTime's neighbours were left out already. This also changes the Scan button and `dustbunny scan`: no cache in FaceTime's folder is listed any more, and without Full Disk Access no leftover in `Library/Cookies`. Containers were left out without it before; now they aren't even listed. Whether macOS asks there or only refuses is not verified |
| **A project folder with a drive mounted inside** (V2, `/deep-review`) | A. leave it out whole, a tool's folder too; B. walk it but not the drive | A: as for one that holds a guarded folder, and `Scanner`'s walk stays as it is |
| **A clean while the note is up** (V5, `/deep-review`) | A. close the note once a "Safe" find was moved; B. after any clean; C. leave it | A: its figure is old then. With B, moving one leftover would silence a monthly scan for a month |
| **The picker's look** (`/deep-ux`) | A. macOS's own, as elsewhere in the app; B. draw one, as the switches | A: still readable, and four pickers would have to change |

## Questions
None open.
