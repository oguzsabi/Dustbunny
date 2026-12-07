# Phase 27: command-line scan (proposal)

## Resume here
- Stage: implemented and checked (`/deep-test`, `/code-review`, `/simplify`), committed on v2 (2026-12-07); not pushed, not released
- Next: maintainer compares the Scan button with `dustbunny scan`; then step 6 (release 2.1.0, cask `binary` line) after the maintainer's yes
- Open questions: none
- Working tree: v2, phase 27 commits on top of 1437e4c; clean

## Plan

### Sources reviewed
- docs/ROADMAP.md phase 27 ("decide before building"); AGENTS.md hard rules; docs/FOR-AI-AGENTS.md (where agents would use it)
- Sources/Dustbunny/DustbunnyApp.swift l. 5–19: `Main.main` already has command-line modes (`--render-icon`, `--render-dmg-background`) that run and exit before the app starts
- Sources/Dustbunny/AppModel.swift: `environment()` l. 284 (private; wires Spotlight dates, `appExists`, Full Disk Access), `scan()` l. 295 (Smart Scan rules, keeps finds that still exist or are links, `prePicks`), settings `projectRoots` l. 104, `ignored` l. 103, running apps l. 123
- Sources/DustbunnyCore: `Scanner.scan` (read-only), `ScanEnvironment` (`appExists` defaults to false), `Finding`, `Area.inSmartScan`, `FullDiskAccess.isGranted`
- scripts/build-app.sh: signs only the bundle (no `--deep`), then `codesign --verify --strict`; Package.swift (no dependencies)
- ../homebrew-tap/Casks/dustbunny.rb: `app` only, no `binary` yet
- Probes (scratchpad, nothing kept):
  - started through a symlink, `Bundle.main` is not the app (bundle id nil), so `UserDefaults.standard` misses the app's settings
  - `UserDefaults(suiteName: "com.oguzsabitay.dustbunny")` reads them from any process
  - a shell started by an agent host can't read `~/Library/Mail`, `Messages`, `Safari`: macOS gives a command-line tool its launcher's access (Terminal, the agent app), not Dustbunny's
- Baseline: `swift test` DustbunnyCoreTests 130 (3 opt-in skipped), MonitorTests 33, 0 failures (same commit, earlier today)

### Goal
`dustbunny scan --json` prints what the Scan button would find, as stable JSON, for scripts and AI agents. It only reads: no clean, no History, no settings written.

### Requirements
- R1 `dustbunny scan --json` runs the Smart Scan rules and prints one JSON document on stdout — acceptance: output parses; same finds as the app's Scan on the same Mac
- R2 Same results as the app: same environment (Spotlight dates, installed-app lookup, Full Disk Access), same filters (still there or a link; hidden items left out), same pre-pick answer — acceptance: one shared environment builder and `prePicks`, tested
- R3 Reads only — acceptance: a fake-home snapshot is unchanged after a CLI scan; no file output option; no History or settings writes
- R4 Stable contract: `schemaVersion`, documented fields, absolute paths, bytes as integers, safety as a string, ISO 8601 dates — acceptance: a test pins the key set and value shapes
- R5 Usable from a shell: `--help`, `--version`, clear errors on stderr, exit codes 0 (ran), 64 (bad arguments), 1 (couldn't run) — acceptance: tests per case
- R6 On PATH: Homebrew installs `dustbunny`; DMG users get a documented path — acceptance: cask `binary` line passes `brew audit`; docs show both
- R7 Docs: README section, FOR-AI-AGENTS.md (scan with the CLI instead of guessing), roadmap — acceptance: updated in the same change
- Implicit: no network code (PrivacyTests walks `Sources/`, so the code must live there); no new dependency (arguments parsed by hand); the GUI launch is unchanged
- Non-goals: cleaning from the command line (separate decision, Q4); Duplicates, Similar Images, Uninstaller, Space Map, Login items (not rule scans; Duplicates reads file contents); progress bars; Windows/Linux

### Current state
- The app binary already runs build-time modes from the command line and exits before SwiftUI starts (DustbunnyApp.swift l. 7–19). Matching is `firstIndex(of:)` anywhere in the arguments.
- The scan environment is built only inside `AppModel.environment()` (private). `appExists` must be wired or installed apps' data shows up as Leftovers.
- Findings the app shows: `results.filter { exists || isSymlink }`, minus `ignored` (AppModel l. 155, 313).
- Full Disk Access is a probe (Access.swift), so in a command-line process it reports the launcher's access.
- Tests: CoreTests has FakeHome (every rule planted, private files, snapshot helper in RulesSafetyTests); MonitorTests can test the app target (`@testable import Dustbunny`).

### Approach
**A. A `scan` mode of the existing app binary (Recommended).** `Main.main` hands off to a small CLI when the first argument is `scan`, `help`, `--help` or `--version`, or when the program is started by the lowercase name `dustbunny`. Homebrew links it with `binary "#{appdir}/Dustbunny.app/Contents/MacOS/Dustbunny", target: "dustbunny"` (Tailscale's cask does the same). One binary: signing, notarizing, the universal build and the DMG don't change. Cost: starting it loads AppKit and SwiftUI (a fraction of a second).

Alternatives considered:
- B. A second executable (`dustbunny-cli` in `Contents/Helpers`): smaller and never loads UI code, but `build-app.sh` must build, place and sign it (hardened runtime, before the bundle), twice for universal builds. It can't be named `dustbunny` next to `Dustbunny` (one file on a case-insensitive disk). More release work for little gain.
- C. A separate Homebrew formula: another build, signing and release path. No.

### Changes
| File | Change | Why |
|------|--------|-----|
| Sources/DustbunnyCore/ScanReport.swift (new) | `ScanReport` (Codable, `schemaVersion: 1`) built from findings + context; `json()` with sorted keys, ISO dates; text summary | R1, R4 |
| Sources/Dustbunny/ScanEnvironment+Live.swift (new) | `ScanEnvironment.live(home:applicationFolders:projectRoots:fullDiskAccess:)` with the Spotlight, `appExists` wiring from `AppModel.environment()` | R2 |
| Sources/Dustbunny/AppModel.swift | `environment()` calls `.live(...)`; no behaviour change | R2 |
| Sources/Dustbunny/CLI.swift (new) | argument parsing, settings read by suite name (or `.standard` when run inside the bundle), scan, filters, `prePicks`, output, exit codes | R1–R5 |
| Sources/Dustbunny/DustbunnyApp.swift | `Main.main`: CLI first when `CLI.wants(arguments)`; existing render flags unchanged | R1 |
| Tests/DustbunnyCoreTests/ScanReportTests.swift (new) | report shape, safety strings, dates, pre-pick flag, hidden count | R4 |
| Tests/MonitorTests/CLITests.swift (new) | parsing, exit codes, mode detection, areas, settings domain, read-only run on a temp home | R2, R3, R5 |
| ../homebrew-tap/Casks/dustbunny.rb | `binary` line, in the cask update for the release that has the CLI | R6 |
| README.md, docs/FOR-AI-AGENTS.md, docs/ROADMAP.md | command-line section; agents scan with it; phase 27 and Status log | R7 |

Deliberately not changing: `Scanner`, `Rules`, `PathGuard`, `Cleaner`, History, build and release scripts, entitlements.

### Implementation order
1. `ScanEnvironment.live` + AppModel uses it → verify: `swift build`, all tests
2. `ScanReport` + ScanReportTests → verify: focused tests
3. `CLI` + `Main` hook + CLITests → verify: focused tests, `swift build` no warnings
4. Manual: build the app; run `build/Dustbunny.app/Contents/MacOS/Dustbunny scan --json` and through a symlink on this Mac (read-only, allowed by AGENTS.md); parse with `python3 -m json.tool`; no Dock icon or window; GUI still opens normally
5. Docs → verify: README, FOR-AI-AGENTS, roadmap read right
6. After the maintainer's yes: release (2.1.0), then the cask `binary` line → verify: `brew style`, `brew audit --online`

### Cross-repo / ship order
App release with the CLI first; then the tap's cask update (version + `binary` line) in one commit. A `binary` line pointing at an older app would start the GUI instead.

### Output (proposal)
```json
{
  "schemaVersion": 1,
  "app": "dustbunny", "version": "2.1.0",
  "scannedAt": "2026-12-07T19:00:00Z",
  "home": "/Users/me",
  "fullDiskAccess": false,
  "areas": ["junk", "developer", "ai-clutter", "projects", "apps", "leftovers"],
  "projectRoots": ["/Users/me/www"],
  "hiddenCount": 2,
  "totals": { "count": 41, "bytes": 12345678901, "preselectedBytes": 4567890123 },
  "findings": [
    { "path": "/Users/me/Library/Developer/Xcode/DerivedData", "rule": "derived-data", "area": "developer",
      "title": "Xcode build data", "detail": "…", "bytes": 3456789012, "safety": "safe",
      "preselected": true, "lockedBy": null, "lastUsed": null, "note": null }
  ]
}
```
`safety` is `"safe"` or `"check-first"`. `preselected` is the app's pre-pick (Safe, not locked, not hidden). `lockedBy` names the running app that must quit first. Findings sorted by bytes, largest first. New fields can be added in schema 1; renaming or removing one needs schema 2.

### Edge cases
| Case | Handling |
|------|----------|
| Started through Homebrew's symlink | Settings read by suite name; mode chosen by the lowercase program name |
| Started inside the bundle | `.standard` (suite name equal to the app's own id is invalid) |
| Settings never saved | Default project roots, as the app does |
| GUI launch (Finder, Dock, `open`) | No arguments and the program name is `Dustbunny`: app starts as today |
| `dustbunny` with no arguments | Help on stdout, exit 0 |
| Unknown command, unknown or repeated flag, bad area | Message and usage on stderr, exit 64 |
| No Full Disk Access (usual for a terminal or agent) | Same as the app without it: Safari and containers left out; `fullDiskAccess: false` in the output; docs say the grant follows the terminal or agent app |
| Guarded areas (Downloads, Large Files, Mail, Privacy) | Only with `--area` (Q3); macOS may ask the terminal for folder access |
| A project root set to Documents or Desktop | Same as the app: macOS may ask; documented |
| Item vanishes during the scan | Dropped by the exists-or-link filter |
| App open at the same time | Separate process, reads only; no conflict |
| Output piped to `head` | Ends on SIGPIPE like other tools; nothing to clean up |
| Paths with odd characters | JSON escapes them; text mode prints them as they are |
| Running as root (sudo) | Scans root's home; documented as not useful. No special handling |
| Locale | Bytes as integers, dates ISO 8601, so the output doesn't depend on locale |
| Network, History, settings writes | None; tests and the privacy test check |

Regression risks: the GUI start path (`Main.main`) and `AppModel.environment()`. Mitigation: CLI matching only on the first argument or the lowercase name; the environment builder moves without changes and the existing scan tests keep running through it.

### Tests
- New unit: Tests/DustbunnyCoreTests/ScanReportTests.swift — `testReportHasTheDocumentedFields` (pins keys and types, R4); `testSafetyAndDatesAreWrittenAsStrings`; `testFindingsAreSortedAndTotalled`; `testHiddenItemsAreLeftOutAndCounted`
- New unit: Tests/MonitorTests/CLITests.swift — `testArgumentsAreParsed` (scan, --json, --area, help, version); `testBadArgumentsExitWithUsage` (64); `testGUILaunchIsNotTakenAsCLI` (no args, `Dustbunny`, `-NSDocumentRevisionsDebugMode`); `testLowercaseNameIsTheCLI`; `testEveryRuleAreaHasACommandLineName`; `testSettingsComeFromTheAppsDomain`; `testScanReadsOnlyAndMatchesTheApp` (temp home with a few rule examples: same ids as `Scanner` + filters, snapshot unchanged)
- Updated: none expected; AppModel scan tests run through the moved environment builder
- E2E: no browser UI. Manual step 4 instead (real binary, symlink, no window)
- Run with: `swift test`; manual: `scripts/build-app.sh && build/Dustbunny.app/Contents/MacOS/Dustbunny scan --json | python3 -m json.tool >/dev/null`
- Documented in: this file; README "Command line"; FOR-AI-AGENTS.md

### Assumptions
- `NSWorkspace.runningApplications` and Spotlight's `NSMetadataItem` work in a process that never starts `NSApplication` (to check in step 4)
- Homebrew accepts a `binary` that is an app's main executable (Tailscale's cask does; `brew audit` checks it)

### Out-of-scope observations
- `Main.main` matches `--render-icon` anywhere in the arguments; harmless (writes only new files), left as is.

## Decisions
Answered 2026-12-07: "all recommended".
- **Build it now**: yes, the read-only scan as planned.
- **One binary or two**: a `scan` mode of the app binary, linked by the cask's `binary` stanza.
- **Default areas**: Smart Scan areas; Downloads, Large Files, Mail and Privacy only with `--area`.
- **CLI cleaning**: not in this phase; a separate decision later.
- **Text output**: without `--json`, a short summary per area plus the largest finds.
- **Hidden items**: left out, counted in `hiddenCount`.
- **Version**: 2.1.0.
- **DMG users**: docs give the full path and a one-line `ln -s`; no installer step in the app.
- **Area names**: kebab-case (`ai-clutter`, `large-files`).

## Questions
### Blocking
**Q1. Build it now?** Roadmap marks phase 27 "decide before building".
- **A. Yes, the read-only scan as planned (Recommended)**: small, reads only, helps agents follow FOR-AI-AGENTS.md
- B. Not now: phase stays a proposal

**Q2. One binary or two?**
- **A. A `scan` mode of the app binary, linked by the cask (Recommended)**: no signing, release or DMG changes
- B. A separate helper binary in the bundle: smaller start, more build and signing work

**Q3. Which areas by default?**
- **A. Smart Scan areas only; Downloads, Large Files, Mail and Privacy only with `--area` (Recommended)**: same as the Scan button, never stops on a folder-access prompt
- B. Smart Scan only, no `--area` at all
- C. Everything with rules by default

**Q4. Cleaning from the command line?**
- **A. Not in this phase; separate decision later (Recommended)**: a CLI clean needs its own preview and confirm design
- B. Plan it now as phase 27b

### Defaults I'll assume unless you object
- **Q5.** Text output without `--json` → default: a short summary per area plus the largest finds, because people type it too
- **Q6.** Hidden items → default: left out, with `hiddenCount`, as the app hides them
- **Q7.** Version → default: 2.1.0, a new feature
- **Q8.** DMG users → default: docs show the full path and a one-line `ln -s` into `~/.local/bin` or `/usr/local/bin`; no installer step in the app
- **Q9.** Area names → default: kebab-case (`ai-clutter`, `large-files`), matching the JSON

## Implementation notes (2026-12-07)
- Files: `ScanEnvironment+Live.swift` (the scan setup moved out of `AppModel.environment()` unchanged), `ScanReport.swift` (Core), `CLI.swift`, one line in `Main.main`, `AppModel` settings helpers (`ignoredKey`, `projectRootsKey`, `applicationFolders(home:)`, `savedIgnored`, `savedProjectRoots`) used by both the app and the CLI, `prePicks` made `nonisolated` (pure function).
- Deviation: settings reach `CLI.report` as a reader function (`(String) -> [String]?`), not a `UserDefaults`. Tests can then pass values without writing a preferences file; `register(defaults:)` would have leaked into every other test in the process.
- Deviation: `--area` may repeat and takes comma lists (`--area junk,downloads`, `--area=all`); areas run once each, in the app's order. Unknown commands, options and areas exit 64.
- Async scan from the synchronous start: a detached task and a semaphore (`CLI.wait`); the main thread only waits.
- Checks run:
  - `swift build`: no warnings. `swift test`: DustbunnyCoreTests 137 (3 opt-in skipped), MonitorTests 42, 0 failures.
  - Break-proofs: removing the hidden filter in `ScanReport` fails `testHiddenItemsAreLeftOutAndCounted` and `testScanReadsOnlyAndMatchesTheApp`; marking every find pre-picked fails `testScanReadsOnlyAndMatchesTheApp`. Restored after.
  - Manual on this Mac (read-only): `build/Dustbunny.app/Contents/MacOS/Dustbunny scan --json` and the same through a symlink named `dustbunny`: exit 0, valid JSON, the same 69 paths, ~3 s, no window. Text mode, `--area downloads`, `--version` through the link (reads the app's Info.plist), `| head` all fine. A plain launch with no arguments still opened the app (quit after 4 s). The app's settings had no `projectRoots` or `ignored`, so the link's reading by bundle ID was seen only through the earlier probe and the unit test of `CLI.settings(bundleID:)`.
- `CLI.report` takes `applicationFolders` (default: the real ones), so the read-only test scans a temporary Applications folder, never the real one.
- Waiting for the maintainer: press Scan in the app on this Mac and compare with the command line (69 items, 31.59 GB on 2026-12-07); settings through the link with saved project folders or hidden items, seen end to end.
- Assumptions checked: `NSWorkspace.runningApplications` and Spotlight work without `NSApplication` (30 finds came back locked by open apps). Still open: `brew audit` on the `binary` line (step 6).

## Unit test pass (deep-test, 2026-12-07)

**Verdict:** proven after two fixes; the open items below need a real run or the maintainer.

### Scope
- Target: c020731 (CLI.swift, ScanReport.swift, ScanEnvironment+Live.swift, AppModel settings helpers and `prePicks`, the `Main` hook)
- Baseline: Core 137 (3 opt-in skipped), Monitor 42, 0 failures
- Independent edge-case pass: one read-only agent, about 70 cases; 2 bugs and 3 doc gaps kept, the rest already handled or ruled out

### Change model
| Unit | Purpose | Inputs (source) | Invariants | Callers / modes |
|------|---------|-----------------|------------|-----------------|
| `CLI.wants` | R1 mode choice | argv (shell, Homebrew link, Finder/Dock/`open`) | GUI launches never match | `Main.main` |
| `CLI.parse` | R5 | argv typed by people and scripts | bad input → 64, never a scan | `CLI.run` |
| `CLI.settings(bundleID:)` | R2 | `Bundle.main` (inside the app or through a link) | the app's own domain | `CLI.run` |
| `CLI.report` | R1–R3 | settings reader, home, running apps, FDA probe | reads only; same filters and pre-picks as `AppModel.scan` | `CLI.run`, tests |
| `ScanReport` | R4 | `[Finding]` from the scanner | every key present; totals count a path once; text shows no control characters | `CLI.report` |
| `ScanEnvironment.live`, `AppModel.saved*` | R2 | Spotlight, NSWorkspace, UserDefaults | unchanged app behaviour | `AppModel`, `CLI` |

### Edge cases
| # | Case | Real path | Test | Result |
|---|------|-----------|------|--------|
| E1 | Same file in Large Files and Downloads | `--area all` with an old big download (the app's own comment names it) | `ScanReportTests.testAFileInTwoAreasIsCountedOnce` | bug fixed: totals and `hiddenCount` counted it twice |
| E2 | Control characters in a folder or app name | any app names its cache folder | `ScanReportTests.testTextDoesntPrintControlCharacters` | bug fixed: text mode printed them raw (terminal escape codes); JSON was already escaped |
| E3 | `--area` followed by an option, or `--area=` | typing `--area --json` | `CLITests.testAreaWithoutANameSaysSo` | fixed: said "Unknown area \"--json\"" |
| E4 | Area names in any letter case, spaces after commas | people typing | `CLITests.testArgumentsAreParsed` | pass |
| E5 | Every project folder removed in Settings | Settings → remove all | `CLITests.testAnEmptiedProjectFolderListStaysEmpty` | pass (stays empty, as in the app) |
| E6 | Nothing found | a clean Mac | `ScanReportTests.testNothingFound` | pass |
| E7 | More than 10 finds in text mode | usual | `ScanReportTests.testTextListsOnlyTheLargestTen` | pass |
| E8 | Area names renamed | a refactor of `Area` | `CLITests.testEveryRuleAreaHasACommandLineName` pins the list | pass |
| E9 | Empty `mail`/`privacy` without Full Disk Access; a folder prompt waits for an answer | terminal or agent without the grant | docs (FOR-AI-AGENTS) | documented |
| E10 | Names reach agents as data | file and app names | docs (FOR-AI-AGENTS) | documented |

Ruled out: stderr closed (an uncatchable exception only if the caller closes stderr; not a real use); `CFFIXED_USER_HOME` (only `scripts/demo-home.sh` sets it, for the GUI; the scan only reads); relative paths in saved settings (the app saves absolute paths); repeated `--json` (harmless, accepted; the plan's "repeated flag → 64" is dropped).

### Test audit
| Test | Verdict | Reason | Mutation check |
|------|---------|--------|----------------|
| ScanReportTests.testReportHasTheDocumentedFields | keep | pins keys and nulls | `encodeIfPresent` for `lockedBy` → fails |
| ScanReportTests.testHiddenItemsAreLeftOutAndCounted | keep | R2 | hidden filter removed → fails |
| CLITests.testGUILaunchIsNotTakenAsCLI | keep | GUI regression guard | case-insensitive name match → fails |
| CLITests.testScanReadsOnlyAndMatchesTheApp | keep | R2, R3 | hidden filter removed, every find pre-picked → fails |
| other new tests | keep | each traces to E# or R# | E1–E3 failed before their fixes |

### Checks
| Check | Command | Result |
|-------|---------|--------|
| Build | `swift build` | 0 warnings |
| Tests | `swift test` | Core 141 (3 opt-in skipped), Monitor 44, 0 failures |

### Not verified
- Headless sessions (ssh, cron, launchd): `NSWorkspace` may return no running apps or installed apps there. Checked only from an agent app's shell, where it worked (30 finds locked).
- `CLI.report` and `AppModel.scan` now share the setup, the still-there filter (`AppModel.stillThere`, after `/simplify`) and `prePicks`, but each makes its own calls; tests compare with the scanner, not with `AppModel.scan`. The maintainer's Scan-button comparison covers it.
- Rule ids in the JSON (`rule`) are not pinned; renaming one would change the output.

