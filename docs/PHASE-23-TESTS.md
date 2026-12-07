# Phase 23: more tests where files move (and what of phase 24 can be automated)

## Resume here
- Stage: deep-test — done (2026-12-07); one bug fixed (lookup hang on `..` paths)
- Security review (2026-12-07): no findings. The walk-up adds no Trash folder the old lookup couldn't reach (asking about "/" gives `~/.Trash`); where items come from and go to is checked as before; only same-user code can write history.json.
- Next: commit the deep-test fix and tests (needs the maintainer's yes to push); then release v2.0.4 when asked
- Open questions: none
- Working tree: v2, deep-test fix and tests not committed yet

## Plan

### Sources reviewed
- docs/ROADMAP.md phases 23–24; docs/SECURITY-AUDIT.md ("Tests", "Not verified"); AGENTS.md (test rules, hard promises)
- Sources/DustbunnyCore: PathGuard.swift, Cleaner.swift (Cleaner, restore, HistoryStore), Rules.swift, Scanner.swift
- Sources/Dustbunny/AppModel.swift: pre-pick (l. 311, 164), clean (l. 350), restore trash folders (l. 410), SmartTrasher (l. 7)
- All 13 test files (names and fixtures read; guard, clean, restore, mail and app-data bodies read)
- scripts/demo-home.sh: plants clutter as APFS clones of one file (`cp -c`); FakeHome reuses the idea (`FileManager.copyItem` clones on APFS), so big findings cost almost no disk or time
- Baseline: `swift test` → DustbunnyCoreTests 101, MonitorTests 32, 0 failures (2026-12-07)

### Goal
Every behaviour that decides what moves, where it lands and how it comes back has a test that fails if it breaks. No change to what the app does.

### Requirements
- R1 PathGuard: each protected folder, tree and exception is pinned by a test, from a list written in the test (not read from PathGuard), so removing a protection fails a test.
- R2 Cleaner: partial failure, a pick already gone, an unknown landing place, a symlink pick and a missing owner each behave as designed.
- R3 Put back: recreates a missing original folder, reports an emptied Trash, never overwrites what's now at the spot (a dangling link included).
- R4 History: old sessions with nothing left in the Trash are dropped; a failed write reports false.
- R5 Rules: the set of rules that are "Safe" is pinned, on the rules and on the findings a scan returns (Scanner lowers some to Check first); every rule in `Rules.all` finds something in FakeHome, so a new rule can't skip the checks; every finding is something the guard allows; a full scan changes nothing on disk; rule targets that are symlinks are never offered.
- R6 Pre-pick: a scan picks only Safe, not-blocked, not-ignored findings.
- R7 Phase 24: the "Not verified" cases that can run on this Mac without touching real files are automated; the rest get written manual steps.
- Implicit: tests use the fake home and fake Trash (AGENTS.md); no test touches the real home or real Trash; suite stays fast (under ~5 s, excluding opt-in tests).
- Non-goals: changing any rule, the guard or cleaning behaviour; UI tests; phases 25–27.

### Current state (what's already covered)
- Guard: main folders, Trash and app folders themselves, 4 of 18 protected trees, outside home, symlinked parent, media library (in, holding, letter case), bundle pieces, personal Apple data, Mail Downloads and Safari history allowed (CoreTests l. 50–125, AuditTests l. 100–140).
- Cleaner: move and Put back, forged finding, blocked app, nested picks, stays-with-folder, app-before-data, companions, swap during move, file ID kept, History saved per move (CoreTests l. 188–300, AuditTests, AuditFollowUpTests).
- Put back: no overwrite, only from the Trash, only to allowed places, same-name later item, old history without ID, keeps failed for retry.
- History: round trip, old versions load, unreadable kept aside, old sessions with items in the Trash kept.
- Rules: most rule kinds have behaviour tests (RulesTests); `testScanIsReadOnly` checks one cache file only (CoreTests l. 144).
- App: confirm acts on shown picks, containers never pre-picked, one clean at a time (AuditAppTests).

### Gaps found
| # | Gap | Where |
|---|-----|-------|
| G1 | About 10 of 18 protected trees and 9 of 22 exact main folders are tested (CoreTests l. 55–77, AuditTests l. 100); the rest aren't, nor `Library/Mail` itself or a non-`V` Mail store | PathGuard.swift l. 36–72, 133 |
| G2 | `..` in a picked path; names that only start like a protected folder (`.sshfoo`) | PathGuard.swift l. 87 |
| G4 | Apple container exceptions are exact: a sibling of Cookies.binarycookies, or `Cookies.binarycookies-old` (`group.com.apple.*` is already tested) | PathGuard.swift l. 152–158 |
| G5 | `checkDestination` on its own (non-existent paths, protected, outside) | PathGuard.swift l. 121 |
| G6 | A symlink pick moves the link only; its target stays | Cleaner.swift l. 91, PathGuard l. 82 |
| G7 | One failed move doesn't stop the rest; its reason is shown | Cleaner.swift l. 122 |
| G8 | A pick already gone: "already gone", and picks inside it aren't called "stayed" | Cleaner.swift l. 125 |
| G9 | Trasher returns no landing place: record without trashedPath; Put back says so | Cleaner.swift l. 163, 229 |
| G10 | Owner in `dependsOn` that wasn't picked: its data stays | Cleaner.swift l. 80 |
| G11 | Put back recreates a deleted original folder | Cleaner.swift l. 259 |
| G12 | Put back after the Trash was emptied: right message | Cleaner.swift l. 262 |
| G13 | A dangling symlink now at the original spot isn't replaced | Cleaner.swift l. 254 (`fileExists` follows links) |
| G14 | History drops old sessions with nothing left in the Trash; a failed write returns false | Cleaner.swift l. 344–349 |
| G15 | Nothing pins which rules are Safe | Rules.swift |
| G16 | No check that every rule's findings pass the guard | Scanner + PathGuard |
| G17 | Read-only scan is checked for one file, not for every rule | CoreTests l. 144 |
| G18 | `.paths` rule targets that are symlinks (npm, Ollama, Hugging Face…); only `.children` and old versions have symlink tests | Scanner.swift l. 103 |
| G19 | Dustbunny's own caches are never offered | Rules.swift l. 84, Scanner.swift l. 264 |
| G20 | Scan pre-pick is an inline expression in `scan()`, separate from `setExtra`'s copy; no test | AppModel.swift l. 164, 311 |
| G21 | Volumes inside home and volumes without a Trash (phase 24). The trash folders Put back searches are worked out inside `AppModel.restore` (app target), so a core test can't reach them | AppModel.swift l. 410, FileManagerTrasher |

### Approach
Tests only, in two new core test files and one shared fake-home fixture, plus one small refactor in the app (Q1) so pre-pick has a single function to test. No behaviour change. The guard tests use their own expected lists, so a protection removed from PathGuard fails a test.
Alternatives: (a) extend the existing files instead of new ones: they're already long and grouped by audit round; (b) property-based fuzzing of paths: no package dependencies allowed (AGENTS.md), and table-driven cases cover the known boundaries.

### Changes
| File | Change | Why |
|------|--------|-----|
| Tests/DustbunnyCoreTests/FakeHome.swift (new) | Builds a fake home with one example for every rule in `Rules.all` (files, links, app bundles, dates) | R5 |
| Tests/DustbunnyCoreTests/GuardBoundaryTests.swift (new) | G1, G2, G4, G5 | R1 |
| Tests/DustbunnyCoreTests/CleanerFlowTests.swift (new) | G6–G14 | R2–R4 |
| Tests/DustbunnyCoreTests/RulesSafetyTests.swift (new) | G15–G19 | R5 |
| Sources/Dustbunny/AppModel.swift | `static func prePicks(_:blockedBy:ignored:)` used by `scan()` and `setExtra` (if Q1 = A) | R6 |
| Tests/MonitorTests/AuditAppTests.swift | One pre-pick test (if Q1 = A) | R6 |
| Sources/DustbunnyCore/Cleaner.swift (if Q2 = A) | `static func trashFolders(for:home:)`, moved out of `AppModel.restore` unchanged; AppModel calls it | R7 |
| Tests/DustbunnyCoreTests/VolumeTests.swift (new, if Q2 = A) | G21, opt-in with `DUSTBUNNY_VOLUME_TESTS=1` | R7 |
| docs/SECURITY-AUDIT.md | "Not verified": mark what's now automated; manual steps for the rest | R7 |
| docs/ROADMAP.md | Phases 23–24 status, Status log | AGENTS.md |

Deliberately not changing: PathGuard, Cleaner, Scanner, Rules, HistoryStore (any bug a test finds is handled per Q5). The `FakeTrasher` in CoreTests is reused, not copied.

### Implementation order
1. FakeHome fixture + RulesSafetyTests (G15–G19) → `swift test --filter RulesSafetyTests`
2. GuardBoundaryTests (G1, G2, G4, G5) → `swift test --filter GuardBoundaryTests`
3. CleanerFlowTests (G6–G14) → `swift test --filter CleanerFlowTests`
4. Pre-pick refactor + test (G20) → `swift test --filter AuditAppTests`, then `swift build` with no warnings
5. VolumeTests, opt-in (G21) → `DUSTBUNNY_VOLUME_TESTS=1 swift test --filter VolumeTests`
6. Docs → full `swift test`

Each step is one commit. Each test file is also checked the audit's way: break the code on purpose (remove one protected tree, flip one rule to Safe, drop the `fileExists` check in restore, move the pre-pick filter), watch the test fail, then revert. Recorded per step in Implementation notes.

### Edge cases (sweep)
| Category | Handling |
|----------|----------|
| Data/input | `..` paths, letter case, names that only start like a protected folder, dangling links, empty Trash (G2, G13, G12) |
| State/timing | Pick gone between scan and clean (G8); Trash emptied before Put back (G12); swap during move already tested |
| Users/contexts | Without Full Disk Access: FakeHome scan runs with `fullDiskAccess` true and false; Safari and containers must drop out when false |
| Contracts | History JSON shape unchanged; `prePicks` is internal to the app target |
| UI | N/A: no UI change; pre-pick is model logic |
| Locale/time | Date-based rules (old downloads, idle projects, unused apps) use a fixed `now` in FakeHome, never the clock |
| Errors | Trasher permission error (G7), unwritable History (G14), read-only volume (G21) |
| Performance | FakeHome uses files just above each rule's `minBytes` (about 300 MB in all, AI model rules need 20 MB each); suite must stay fast |
| Security | Guard tests use expected lists written in the tests (R1); tests run only in temp folders |
| Observability | N/A: no logging or analytics exist |
| Delivery | Opt-in volume tests stay out of the default `swift test` run; `release.sh` runs the default suite |

Regression risks: the pre-pick refactor (Q1) touches `scan()` and `setExtra`; the new test pins today's behaviour first, then both call sites switch to the function.

Re-sweep after round 1:
- `trashFolders(for:home:)` keeps today's logic exactly: home's `.Trash` plus `url(for: .trashDirectory, appropriateFor: <original folder>)` per record. Its home becomes a parameter, so tests pass the fake home; the app passes `AppModel.home`.
- That lookup needs the original folder to exist. On another volume, if the original folder was deleted, it may find no Trash and Put back says "isn't in the Trash". The volume test will show whether this happens. Changing it decides which folders count as a Trash, so per Q5 I stop and ask before fixing it.
- Pre-pick: `prePicks` returns ids; `scan()` still unions the picks of on-demand areas as today (AppModel.swift l. 312).

### Tests
- New: ~30 tests across the four new files (one per gap row, some table-driven).
- Updated: none expected. `testScanIsReadOnly` stays; the new full-scan test extends it.
- E2E: not needed: no UI change, and the app has no UI test setup.
- Run with: `swift test` (default), `DUSTBUNNY_VOLUME_TESTS=1 swift test --filter VolumeTests` (opt-in).
- Documented in: this file, then a "Tests" note in SECURITY-AUDIT.md for R7.

### Assumptions
- FakeHome writes real bytes (as the existing tests do; `testLargeFilesRule` writes 1.2 GB). To keep it fast, Large Files is covered by a 25 MB installer in Downloads (its lower limit), not a 500 MB file; the 500 MB limit stays covered by `testLargeFilesRule`.
- `hdiutil` can create and attach a small disk image without admin rights (true on macOS 14+); only used in opt-in tests.

### Out-of-scope observations
- Mail exception allows any store folder starting with "v" (`Library/Mail/vanything/…/Attachments/…`), not only `V2`–`V10`. Fails safe enough (still only attachment files), but could be pinned to `V` + digits.
- A media library deeper than three levels inside a picked folder isn't detected (`holdsMediaLibrary`, PathGuard.swift l. 104). It would still go to the Trash, not be deleted.
- The allowed-roots check is case-sensitive while protected checks aren't: a path spelled in another case is refused (fails closed).

## Decisions
- Volume Put back gap → fix with the nearest existing folder (after implementation)
- Pre-pick refactor → A: one `AppModel.prePicks` used by `scan()` and `setExtra`, with a test (round 1)
- Volume tests → A: opt-in `DUSTBUNNY_VOLUME_TESTS=1`; trash-folder lookup moved from `AppModel.restore` into core unchanged (round 1)
- Safe rule list → the 11 rules as listed (round 1)
- Work doc → this file, committed, linked from the roadmap (round 1)
- Bugs found → fixed in the same step with the test, in the Status log; guard loosening or pick changes → ask first (round 1)
- Manual checks → steps in SECURITY-AUDIT.md "Not verified" (round 1)

## Questions (round 1)

### Blocking
**Q1. Pre-pick refactor.** The Smart Scan pre-pick is an inline expression in `scan()` (AppModel.swift l. 311); `setExtra` has its own copy (l. 164). Neither is tested.
- **A. Extract `AppModel.prePicks(_:blockedBy:ignored:)`, used by both, plus one test (Recommended)**: a one-function app change; both copies can't drift.
- B. Test only `setExtra(preselectSafe:)`, no source change: Smart Scan's own copy stays untested.
- C. No app-level test.

**Q2. Volume tests (phase 24).** Volumes inside home and volumes without a Trash can be tested on a small disk image made with `hdiutil`, mounted inside the fake home. Moving to the Trash there uses the real trash API, but the item lands in the image's own `.Trashes`, never in your Trash. `hdiutil` prints a deprecation warning on this macOS and takes a few seconds.
- **A. Opt-in test (`DUSTBUNNY_VOLUME_TESTS=1`), and move the trash-folder lookup out of `AppModel.restore` into core unchanged, so the test covers it (Recommended)**: the risky lookup is tested; the default run stays fast.
- B. Manual steps only, no automated test.
- C. Opt-in test without the move: tests moving and Put back in core, but not the lookup the app really uses.

### Defaults I'll assume unless you object
- **Q3.** Safe rules pinned as: app-caches, logs, app-data-caches, derived-data, simulator-caches, npm-cache, gradle-cache, vscode-caches, cursor-caches, claude-cli-versions, codex-runtime-leftovers. Adding a Safe rule then means changing this test on purpose.
- **Q4.** This file stays as the phase's record in `docs/`, committed with the work, and linked from the roadmap.
- **Q5.** A bug a new test finds: fixed in the same step with that test, and listed in the roadmap's Status log. Anything that would loosen the guard or change what's picked: I stop and ask.
- **Q6.** What can't run here (Return on alerts on macOS 14–26, iCloud placeholders, Finder's own Put Back) gets short manual steps in SECURITY-AUDIT.md "Not verified", for you to run by hand.

## Implementation notes
- Step 1 (2026-12-07): FakeHome.swift and RulesSafetyTests.swift, 8 tests, pass. Proven by breaking the code: Hugging Face flipped to Safe → `testOnlyRebuildableRulesAreSafe`, `testSafeFindsComeOnlyFromSafeRules` fail; own-cache skip removed → `testPrivateThingsAreNeverOffered`; Safari Full Disk Access check removed → `testWithoutFullDiskAccess…`; JetBrains downgrade removed → `testSafeFinds…`. Links in `.paths` rules are stopped by two checks (`!isSymlink` and the size of the link itself); `testRuleFoldersThatAreLinksAreNeverOffered` fails only when both go, which was checked.
- Step 2 (2026-12-07): GuardBoundaryTests.swift, 6 tests, pass. Proven by breaking the guard: CloudStorage tree removed, Public removed from main folders, `isInside` made a plain prefix, `..` no longer cleaned up (needed the new "ends in `..`" cases: `Library/Caches/..` would otherwise reach the home folder itself), the Cookies exception made a prefix, `checkDestination` skipped; each fails its test. One test fix on the way: Preferences and `.Trash` are whole protected trees, so their insides are refused (the test, not the guard, was wrong).
- Step 3 (2026-12-07): CleanerFlowTests.swift, 10 tests, pass. Reuses `FakeTrasher`, `RefusingTrasher` and `SilentTrasher` from the earlier test files. Proven by eleven breaks, each failing its test: Put back overwriting, no parent folders, stop at first failure, "gone" counted as "stayed", owner check removed, file number not read before the move, emptied-Trash message, History keeping everything, save always reporting success, History saved only at the end, and the guard following a picked link.
- Found on the way (not changed, per Q5): PathGuard treats any folder whose name ends in `.app` as an app bundle, so something inside `Library/Caches/com.example.app/` is refused as "inside an app". It fails safe; the folder itself can still go. Making the check look for a real bundle would loosen the guard, so it waits for the maintainer.
- Step 4 (2026-12-07): `AppModel.prePicks(_:blockedBy:ignored:)` now used by `scan()` and `setExtra(preselectSafe:)`; same filter as before. Test `testScansPickOnlySafeClosedAndShownFinds` went into SelectionTests.swift (picks live there) instead of AuditAppTests.swift. Proven: dropping the open-app check, and `setExtra` picking everything, each fail it. `swift build`: no warnings.
- Step 5 (2026-12-07): `Cleaner.trashFolders(for:home:)` moved out of `AppModel.restore` unchanged. VolumeTests.swift, 3 tests, opt-in (`DUSTBUNNY_VOLUME_TESTS=1`, about 6 s; skipped in the default run). Each makes a 40 MB APFS image, mounts it at `<fake home>/External`, cleans with the real trash API and checks the item landed in the image's own `.Trashes`. Checked after the runs: no test volume left mounted, no temp folders left, nothing new in `~/.Trash`. Proven: with the volume's Trash left out of the lookup, `testAVolumeInsideHomeCleansAndPutsBack` fails. The read-only test isn't proven by a break (making a read-only volume writable isn't a code change).
- **Found, waiting for the maintainer:** Put back can't find another volume's Trash when the item's original folder was deleted too: it says "It isn't in the Trash, so Dustbunny left it alone." (`testPutBackWhenItsFolderOnAVolumeIsGone`, marked `XCTExpectFailure` until decided). The home Trash case works, because home's `.Trash` is always in the list.
- Step 6 (2026-12-07): SECURITY-AUDIT.md "Not verified" rewritten (volumes now tested; manual steps for Return on alerts, iCloud placeholders, Finder's Put Back); roadmap phase 23 done, 24 open with manual steps. Full `swift test`: DustbunnyCoreTests 128 (3 opt-in skipped), MonitorTests 33, 0 failures; `swift build` no warnings. With `DUSTBUNNY_VOLUME_TESTS=1`: 3 pass, one of them an expected failure.
- Advisor review fixes (2026-12-07): three more tests proven by breaks (a plant removed from FakeHome → `testEveryRuleFindsItsExample`; the Mail attachment exception dropped → `testEveryFindIsSomethingTheGuardAllows`; the scanner writing a file → `testAFullScanChangesNothing`). Manual steps checked against the code (task titles, Run, Cancel/Remove, menu bar Quit) and now warn that a failed Return check removes snapshots for good. "Volumes without a Trash" put back as not tested.
- Volume gap, fix tried and reverted: looking up the Trash from the nearest folder of the original path that still exists makes `testPutBackWhenItsFolderOnAVolumeIsGone` pass. The same lookup serves iCloud-synced folders, so the gap may reach them too.
- `.app`-named folders: the scanner never offers anything inside one (it treats them as packages, checked with a probe); only a hand pick inside one, in the Space Map, is refused. Left as is (default; fails safe).
- Fix (2026-12-07, maintainer said yes): `Cleaner.trashFolders` asks macOS about the nearest folder of the original path that still exists. `testPutBackWhenItsFolderOnAVolumeIsGone` no longer expects a failure and also checks the item is back; it failed before the fix. Put back's other checks are unchanged: the item must sit directly in a folder macOS calls a Trash, and its destination must pass the guard. Volume tests 3/3, full suite 128 + 33, 0 failures.

## Unit test pass (deep-test, 2026-12-07)

**Verdict:** proven

### Scope
- Target: 112d68f..ef419c7 on v2 · Units: 2 (`AppModel.prePicks`, `Cleaner.trashFolders`) plus the new test files · Reference: this doc (R1–R7, edge cases, implementation notes)
- Baseline: `swift test` DustbunnyCoreTests 128 (3 opt-in skipped), MonitorTests 33, 0 failures
- Independent edge-case pass: skipped: two small units, and every test file was already proven by breaks during implementation

### Change model
| Unit | Purpose (R#) | Inputs and sources | Invariants | Callers / modes |
|------|--------------|--------------------|------------|-----------------|
| `AppModel.prePicks` | pick only Safe, closed, shown finds (R6) | scan results; `blockedBy` (running apps); `ignored` (Settings) | never picks Check first, locked or hidden | `scan()`, `setExtra(preselectSafe:)` |
| `Cleaner.trashFolders` | Trash folders Put back may take items from (R4, phase 24) | `history.json` records (`originalPath` written from the resolved target, or edited by hand) | always home `.Trash` first; ends for any path; adds only folders macOS calls a Trash | `AppModel.restore`, VolumeTests |

### Edge cases
| # | Case | Real path that produces it | Unit | Test | Result |
|---|------|----------------------------|------|------|--------|
| E1 | `originalPath` with `..` over missing folders | damaged or hand-edited history.json | Cleaner.swift `trashFolders` | CleanerFlowTests: `testTrashFoldersFinishForDamagedPaths` | bug fixed (looped for ever) |
| E2 | original folder deleted on the boot volume | user deletes the folder after cleaning | same | `testTrashFoldersFindATrashWhenTheFolderIsGone` | pass (the walk now has a default-run test) |
| E3 | original folder deleted on another volume | same, on a disk inside home | same | VolumeTests: `testPutBackWhenItsFolderOnAVolumeIsGone` | pass (opt-in) |
| E4 | walk reaches "/" | nothing on the path exists | same | E1 test (`/..`, `/dustbunny-missing/...`) | pass; macOS returns `~/.Trash`, already trusted (checked with a probe) |
| E5 | relative or empty path | damaged history.json | same | E1 test | pass (resolved against the working folder, ends) |
| E6 | pre-pick with open app, hidden, Check first | user state | `prePicks` | SelectionTests: `testScansPickOnlySafeClosedAndShownFinds` | pass |

Ruled out: a symlinked ancestor widening trust: `restore` resolves both the item's folder and each Trash folder, and still needs a matching file ID and a destination the guard allows.

### Test audit
| Test | Verdict | Reason | Mutation check |
|------|---------|--------|----------------|
| RulesSafetyTests (8), GuardBoundaryTests (6), CleanerFlowTests (10), SelectionTests pre-pick (1), VolumeTests (2 of 3) | keep | each traces to an R# and asserts what moves or stays | proven during implementation (see Implementation notes) |
| VolumeTests read-only | keep | only a mount option makes it fail | not provable by a code break |
| CleanerFlowTests `testTrashFolders…` (2, new) | keep | E1, E2 | walk removed → E2 test fails; without the standardize step → E1 test times out |

### Bugs
- Fixed: Cleaner.swift `trashFolders`: `deleteLastPathComponent` on a path ending in `..` never reaches "/", so Put back hung → path standardized before the walk; regression test `testTrashFoldersFinishForDamagedPaths`

### Checks
| Check | Command | Result |
|-------|---------|--------|
| Build | `swift build` | no warnings |
| Unit tests | `swift test` | DustbunnyCoreTests 130 (3 opt-in skipped), MonitorTests 33, 0 failures |
| Volume tests | `DUSTBUNNY_VOLUME_TESTS=1 swift test --filter VolumeTests` | 3 of 3 pass; no test volume left mounted |

### For deep-ui-test
- N/A: native app, no web UI. Put back's messages are checked by eye.

### Not verified
- Volumes without a Trash (network shares), as before.
