# Phase 28 tests: protected items, menu bar, Dock, colours

Work doc for `/deep-test` on phase 28 (branch `v2`, on top of 54e6683, uncommitted when written). Phase scope is in
[ROADMAP.md](ROADMAP.md), phase 28.

## Requirements

- **R1** Items macOS protects (owned by another account: App Store apps, files made with `sudo`, system-locked items)
  can't be picked, in any list, the Space Map, pre-picks or the command line.
- **R2** Your own read-only or locked items are not treated as protected.
- **R3** Remove with password asks Finder (Apple event, no script text), after `PathGuard`, the open-app check and
  Dustbunny's confirm; only a real move is recorded; never on a drive without a Trash; the result is shown.
- **R4** Any number of menu bar figures; the old single choice carries over once; the bunny can hide only while a
  figure shows; sampling follows the quickest figure shown.
- **R5** Dock icon off by default, shown while a window is open or the menu bar item is hidden.
- **R6** Open at login starts only the menu bar helper.
- **R7** Monitor colours: no yellow; red only for what needs action now.
- **R8** Put back's refusal points to Finder's Put Back.

## Units

| Unit | Serves | Inputs (source) | Tests |
|---|---|---|---|
| `MoveCheck.needsPassword(Facts)` | R1, R2 | `lstat` of the item, `stat` of its real folder, `access` | MoveCheckTests |
| `MoveCheck.landed` | R3 | Trash folder listing, file number | MoveCheckTests |
| `FinderTrasher` | R3 | Finder's reply, file numbers | FinderTrasherTests (messages only) |
| `AppModel.pickLock`, `needsPassword` cache | R1 | findings from scans and tools | through CLI and pre-pick tests |
| `AppModel.removeWithPassword` | R3 | a protected finding | `startPasswordRemoval` in AuditAppTests; the rest needs a real home item and Finder |
| `CLI.report` `protected` | R1 | scan results | CLITests |
| `ScanReport.needsPassword` | R1 | report | ScanReportTests |
| `MenuBarMetric` list, toggle, migrate, interval | R4 | `UserDefaults` | MenuBarTests |
| `AppPresence.wantsDockIcon` | R5 | setting, windows, menu bar setting | DockIconTests |
| `AppPresence` login launch | R6 | launch Apple event | maintainer check |
| `MonitorTheme` | R7 | samples | MonitorColourTests |
| `Cleaner.explainRestore` | R8 | restore error | AuditTests |

## Unit test pass (2026-12-08)

Baseline before the pass: full suite green (151 core, 3 skipped; 55 monitor).

Independent edge-case agent: skipped; the units are small and pure, and each was traced by hand.

### Bugs found and fixed

1. **Remove with password never showed its result** (`AppModel.removeWithPassword`). It set `showResult` without
   opening the clean sheet, so a cancelled password or a refusal was silent, and the next Clean up opened on that
   stale result instead of its confirm. Now it opens the sheet (wait, then result). Found by reading the sheet flow
   (`CleanFlowSheet` shows the result while `showResult` is set). Test (added in `/code-review`):
   `AuditAppTests.testRemoveWithPasswordOpensTheCleanSheet` on `startPasswordRemoval`, which failed without
   `showConfirm`. The whole flow with Finder is a maintainer check below.
2. **An item in a linked folder was judged by the link** (`MoveCheck.facts`). `lstat` on the folder read the link's
   own owner and mode, missing a sticky folder behind it (as `/tmp` is `/private/tmp`). The folder is now read with
   `stat`. Test: `MoveCheckTests.testAnItemInALinkedFolderIsJudgedByTheRealFolder`, which failed with `lstat`.

### Tests added

- `MoveCheckTests.testAnItemInALinkedFolderIsJudgedByTheRealFolder` (bug 2).
- `FinderTrasherTests` (2): every Finder refusal says what happened; a drive with no Trash leaves the item.
- `MonitorColourTests` (3): a busy processor is never red; memory pressure red only when critical; battery red only
  when almost empty and not plugged in.
- `AuditTests.testRefusedPutBackPointsToFindersPutBack` (renamed and updated from the drag-out wording).

### Proven by breaking the code

Each test failed with the code broken and passed once restored: the ownership rule (`itemOwner != me` dropped),
the command line's pre-pick using `lockedBy` instead of the lock, the Dock rule without `!menuBarShown`, the folder
read with `lstat`, the busy processor red again.

### Code review (2026-12-08, `/code-review high --fix`)

Fixed: the sheet fix above got its test; the Space Map no longer promises a password button it doesn't have
(`MoveCheck.protectedInFinder`); a stale comment; Pick all / Pick none works over what can be picked and is
disabled when nothing can; a battery figure carried over to a desktop Mac no longer counts in the menu bar switches.
Left: Finder's 5-minute wait. If the password prompt stays open longer, Dustbunny reports a timeout ("Look in the
Trash") while Finder may still move the item; a longer wait could hang the clean.

### Simplify (2026-12-08)

Applied: one lock rule (`AppModel.lock`) for the app and the command line, which asks each path once; one open-app
check for the move (`AppModel.openAppNow`); Finder's refusals named (`noTrash`, `notMoved`, `finder(code)`) instead
of made-up codes; Pick all stops at the first answer again; the protection cache is no longer cleared after every
clean. The command line's use of the shared rule was proven by breaking it (`CLITests.testAProtectedFindIsFlaggedAndNotPicked`).
Left: protection checked on the main thread while pre-picking after a scan (a few syscalls per find, once); every
figure read each tick when several are shown; Login status read a few times when Settings opens; the login launch
read at both launch points (which one macOS fills can only be seen on a real login launch).

### Security review (2026-12-08, `/security-review`)

Phases 27 and 28 against `origin/v2`: no high or medium finding. Checked: Finder is only handed the target `PathGuard`
already checked (parents resolved), with the open-app check and History as in Clean up; the Apple event carries a
file reference, no script text; `landed` and Put back can't be steered to another file; the command line runs no
process, writes nothing and prints control characters as `?`; no new entitlement.
Open (hardening, low): on the Finder path, `Cleaner.move`'s swap check can't fire, because `FinderTrasher` finds what
landed by the file number it read before the move. A folder swapped for a link during the password prompt would be
recorded as moved instead of put back. It needs a same-user attacker winning a race during the prompt, a protected
item under a folder that attacker can rename, and it only reaches the Trash. Possible fix: compare the parent
folder's file number before and after, or take the landed item from Finder's reply.

### Ruled out or left

- The protected-path cache going stale when someone changes ownership outside the app: cleared at every scan and
  clean; the move itself still fails safely.

### Checks only the maintainer can do

- An App Store app through Finder's password prompt, then Cancel (the result sheet must say "You cancelled"), then
  again with the password, then Finder's Put Back.
- After that, Clean up opens on its confirm list, not an old result (bug 1).
- Your own read-only or locked files still move with Clean up (the macOS fallback).
- A real login launch: no window, menu bar only.
- The Dock icon: hidden with only the menu bar popover open, shown with a window, hidden after closing it.
- Several figures in the menu bar, and the new colours by eye.

## Resume here

Unit test pass done. Committed on `v2` (74806ca, 2026-12-08, not pushed) when the maintainer asked to move on to the
next phase. Still open: the maintainer's checks above.
