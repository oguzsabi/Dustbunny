# Phase 35 plan: the root helper

Work doc for phase 35 of [ROADMAP.md](ROADMAP.md) (scope agreed 2026-12-10). **Everything here is a proposal until the
maintainer says go.** No code exists yet.

## Resume here

- **Stage:** step 4 code done on 2026-12-18 (go the same day): a protected item goes to the Trash through the helper
  when it's on and takes the item, else through Finder as before; Put back sends items that belong to the system
  account to the helper. The step 3 hand check, Q10 included, passed (results below).
- **Step 5 code done** on 2026-12-18 (go the same day): Flush DNS, Rebuild Spotlight and Free memory run through the
  helper when it's on, with no password pill; snapshots keep the password dialog (Q2 A). Tests and mutations pass.
- **Next:** the maintainer's hand check of the Maintenance tasks through the helper (it runs them on the real Mac,
  so each needs his yes), then step 6 after a go. Install new builds the updater's way, which keeps the approval.
- **Step 6:** docs done; `/deep-test` done (above, Q11 to Q13 open); `/code-review` done (4 fixed in b8c2f68; Q11,
  Q12, the AGENTS.md admin-task rule and the Uninstaller's name match left for the maintainer); `/simplify` done
  (81a1a87); `/security-review` found one: a linked `~/Applications` made any folder an Applications folder for the
  helper. Fixed (see SECURITY-AUDIT). Q11 to Q14 decided (A each) and done. The two other review items done too:
  AGENTS.md names the helper's task list; the Uninstaller hides only Dustbunny's exact bundle ID.
- **Step 7, local part done (2026-12-18):** the universal build checks out (RELEASING.md, "First release with the root
  helper"), and the cask's new lines are written there. Next, each needing the maintainer's own yes: push `v2`,
  notarize and release, update the cask; then the rehearsal by hand.
- **Incident, 2026-12-18:** a mutation check made the code skip the helper while a test hadn't stubbed the password
  dialog, so macOS's real dialog came up three times ("a script started by xctest") and, with the password typed,
  ran Flush DNS, `mdutil -E /` and `purge` on the maintainer's Mac. Snapshots were not touched (no `tmutil` run).
  Fixed: `MaintenanceView.runAdmin` takes both ways with no default, and every test passes a stub.
- **Throwaway on the Mac now:** none. HelperProof and HelperProof2 are unregistered and removed. Left behind: a
  root-owned `/tmp/helperproof-control.txt` (gone at the next restart); five root-owned crash reports,
  `/Library/Logs/DiagnosticReports/HelperProofHelper-*.ips` (harmless; `sudo rm` them if wanted); launchd override
  entries and Background Task Management records for both labels. Leave those: `sfltool resetbtm` would wipe every
  approval on the Mac.
- **Kit:** build and case scripts for HelperProof2 are in the 2026-12-17 session's scratchpad, cleared by a restart.
- **Open questions:** none blocking.
- **Working tree:** clean after the step 1 commit.

## Unit test pass (deep-test, 2026-12-18)

**Verdict:** proven after the open items. Five bugs fixed with tests; three questions for the maintainer.

### Scope
- Target: `origin/v2..v2` (phase 35), 22 source files. Reference: Requirements R1 to R10, Edge cases, Decisions.
- Baseline: 213 monitor, 233 core, 56 helper tests passing, 5 skipped (opt-in volume tests and one other).
- Independent edge-case pass: 30 cases; 6 led to fixes or tests, 3 to questions, the rest already handled, low or
  ruled out (below).
- Tests never reach a real admin dialog, `osascript`, `simctl` or a Maintenance program: every such way is passed in.

### Edge cases (the ones that changed something)
| # | Case | Real path | Unit | Test | Result |
|---|---|---|---|---|---|
| E1 | `version` waited behind a long task (Free memory, Spotlight), the app took the silence for "stopped by macOS" and stored it | Run a task, then any check within its run | `HelperService.version` | `HelperServiceTests.testVersionDoesntWaitBehindALongTask` | bug fixed: `version` only reads, so it no longer waits its turn |
| E4 | A standard account on a Mac where an admin allowed the helper saw "on", lost the password paths, got `notAdmin` with no way on | Second account, helper on | `HelperService.version`, `HelperModel.decide` | `HelperServiceTests.testVersionSaysWhetherTheCallerIsServed` | bug fixed: `version` reports `notAdmin` / `unknownPerson`, the card says why, every way keeps the password |
| E5 | First start after an update or restart takes longer than 5 s: stored as "stopped by macOS" | Update, restart, busy Mac | `HelperModel.refreshNow` | `HelperModelTests.testOneSilenceIsAskedAgain` | bug fixed: asked once more before it counts |
| E6 | Idle quit and a new connection at the 10 s mark: connection accepted, then cut | Confirm read for about 10 s | `HelperActivity.change` | `testQuitsOnlyWhenIdle` (kept) | fixed: quits under the lock; no test can hit the window reliably |
| E8 | `refresh()` returned at once while another check ran, so Run or Put back used a stale state | Maintenance opening while Run is pressed, Settings card checking | `HelperModel.refresh` | none (`HelperModel` is the app's singleton over `SMAppService`) | fixed: waits for the check under way |
| E-X | Maintenance ran `simctl` while Xcode's setup wasn't done: macOS asked for a password | Open Maintenance after an Xcode update | `MaintenanceView.countSimulators` | `MaintenanceHelperTests.testSimulatorsArentCountedWhileXcodeNeedsSetup` | bug fixed (found by hand, step 5) |

Mutation checks: each fix above with a test was broken on purpose and its test failed (3 + 2 + 10 for step 5);
restored and checked with `cmp`.

### Known, not changed (low, or by design)
- A move queued behind a long task can run after the app gave up at 60 s (E2), and a batch Put back waits 60 s per
  item when the helper is silent (E10). Needs a long task and a move within a minute; Q12.
- The confirm said "no password", then the helper stopped before the move: Finder's dialog comes (E7). Finder's dialog
  is still the person's choice; with E5 and E8 fixed it needs the helper to stop in between.
- `uchg` on a root-owned item, a name near 255 bytes taken twice in the Trash, a home that can't be read, NFC/NFD
  spellings: refused with "macOS didn't allow the move" or the general reason (E14, E15, E24, E29); Finder still works.
- An edited `history.json` can send a root-owned item from the Trash to another allowed place (E20): no new right
  (the person could do it with the password), the helper checks owner, file number, guard and that the place is free.
  Written in SECURITY-AUDIT.
- Real notarized and App Store apps against App Management protection (E13): for the release rehearsal, by hand.

### Questions
- **Q11. Another account after an update (E9).** The "registered build" is kept per account, so after an update the
  first account to open Dustbunny registers the helper again, even a standard one.
  - **A (Recommended):** register again only when this account is an administrator; others just ask the helper.
  - **B:** leave it; the approval is usually kept.
- **Q12. Requests the app gave up on (E2, E10).**
  - **A (Recommended):** leave it, now that `version` doesn't wait; note it.
  - **B:** the helper drops a request whose app has gone, and Put back stops after the first silence.
- **Q13. Without Full Disk Access (E3, E11).** After a lost reply the app finds the item by listing the Trash, and
  Put back tells root-owned items by `lstat` in the Trash; both may fail without Full Disk Access.
  - **A (Recommended):** check by hand in the release rehearsal with Full Disk Access off; fix if it fails.
  - **B:** change it now to look at the exact names the app chose.
- **Q14. Put back checks the Trash item by path (security review).** The person's program can swap another item in
  under the Trash name between the check and the rename.
  - **A (Recommended):** hold the item in a folder only the helper can change, check it there, then move it.
  - **B:** leave it; with `~/Applications` no longer followed, the places are ones the person can already write.

**Decided by the maintainer, 2026-12-18: Q11 A, Q12 A, Q13 A, Q14 A.**
- Q11: done. The helper is registered again after an update only from an administrator's account
  (`HelperModel.needsRegisteringAgain(…, isAdmin:)`; `HelperModelTests`).
- Q12: left as it is, noted under "Known, not changed".
- Q13: for the release rehearsal: Put back and a lost reply, with Full Disk Access off.
- Q14: done. `SafeMove.putBack` moves the item into `/Library/Application Support/Dustbunny/Put back` (the helper's,
  `0700`, opened without following links), checks it again there, then moves it to its place; anything else goes
  back to the Trash, under another name if its own was taken. `PutBackPolicyTests.testASwappedItemNeverReachesThePlace`
  and `testAnOpenHoldingFolderIsRefused`. Mutation checks: 4 of 4 caught, and Q11's 1 of 1. If the helper stopped
  between the two moves, the item would wait in that folder; nothing takes it out yet (noted).

## Hand check (Put back through the holding folder), 2026-12-21

| Check | Result |
|---|---|
| Cleanup Test (root-owned dummy) to the Trash and back | Passed after restarting a stale running copy (three installs had replaced the app under a copy started on 2026-12-18; its own signature no longer matched, so it fell back to Finder). The helper moved it with no password and Put back brought it home: `/Applications/Cleanup Test.app` root:wheel again; `/Library/Application Support/Dustbunny/Put back` made by the helper, root, `0700`, empty afterwards |
| Fixed from the maintainer's notes | The protected row asks the helper when it appears (no "Remove with password" turning into "Move to Trash" on click), has one real button, a lock instead of a dead pick, and doesn't flash while the helper is asked again. After a Put back, the Uninstaller, Leftovers and every filled area look again when opened, picking nothing (`PutBackRefreshTests`). Checked by the maintainer: the app put back showed in the Uninstaller without Look again |
| The xcodebuild "install Apple software" prompt | Not Dustbunny: Xcode was updated on 2026-12-15 without finishing its first-launch setup (`-checkFirstLaunchStatus` exit 69); the maintainer ran `sudo xcodebuild -runFirstLaunch` (now exit 0). One more came from another app running `xcrun simctl help` |

## Hand check (step 3), 2026-12-18

| Check | Result |
|---|---|
| Turn on, allow in Login Items (approval 1, by the maintainer) | Card: "On. An administrator allowed it." The helper ran as root under launchd: its log says "serving version 2.3.0", two `version` requests from uid 501, result `none`, then "idle, quitting" 10 s later (launchd: not running, last exit code 0). `/Library/Application Support/Dustbunny/helper-version` made, root:admin, `-rw-r--r--`, `2003000`. No revoke or "disallowed" from Background Task Management |
| Off and on in the app (by the agent, through the card's switch) | Off: launchd dropped the helper. On again: straight to "On" with **no new approval** (macOS kept it), and the helper answered at once. "Open at login" unchanged (on) |
| Off in System Settings, then on again there (the maintainer) | The card showed "Allow Dustbunny in Login Items to finish" with the switch still on. The maintainer: "if not on, it should be off in Dustbunny too." Changed: the switch is on only while macOS has the helper allowed and not stopped; "Not allowed in Login Items" and its button show below an off switch |
| Login Items entry and notification (the maintainer) | No notification appeared when it was turned off or on after the first approval |
| A new build installed the updater's way, still on with no new approval | Passed: build 202612180121 put in place with `FileManager.replaceItemAt`, as `UpdateInstaller` does, the old copy to the Trash. At launch the app registered the helper again (Background Task Management: `registerLaunchItem`, still `allowed`); launchd lists it with the new bundle version; Settings showed "On" and the helper answered as root. No approval asked |
| Q10: swap the helper, follow the card (by the agent, with the maintainer's yes) | Apple's `true` put in the helper's slot: refused at launch (Launch Constraint Violation), approval taken back ("executable doesn't have a Team ID"). "Open at login" went off with it: the app and its helper share one Login Items entry. After a restart the card showed "macOS turned Dustbunny's helper off…" with the switch off and both buttons; "Turn the helper off" unregistered it and showed the fresh-copy advice |
| Q10: a fresh copy put in place the updater's way, turn on, allow (approval 2) | **Not enough.** Turned on: a new registration, but the same Background Task Management item (same UUID, still no team ID). After the allow, launchd spawned the genuine helper every 10 s and it failed each time ("Could not find and/or execute program… No such process", exit 78). The card showed the stopped help again. Changed: the fresh-copy advice no longer ends when the copy on disk changes; it stays until the helper answers, and both texts say to wait a few seconds after the Trash |
| Q10: the card's own sequence: turn off, quit, Dustbunny to the Trash, wait 15 s, copy in, turn on, allow (approval 3) | **Passed.** A new item (new UUID). After the allow the helper ran as root and answered ("serving version 2.3.0", `version` from uid 501: `none`); the card showed "On. An administrator allowed it." So the Q10 text is right, and an in-place replacement (updater, drag-over, likely `brew upgrade`) fixes nothing once macOS has stopped a changed helper. Untested: `brew reinstall`, which removes the app first |
| An open Settings window after a change in System Settings | Checks again when Dustbunny becomes active (proven from the helper's log). Earlier it seemed not to, but Dustbunny was already frontmost then, so no activation happened |

## Hand check (step 5), 2026-12-18

Build 202612181100, helper on. By the maintainer: Flush DNS's Run gave "Done." with no password dialog; the helper
logged "runTask 1 from uid 501: none". The other tasks weren't run again on purpose (Spotlight was already rebuilding
after the incident in Resume).

Found on the way (older than step 5): opening Maintenance, and each Run, counts simulators with `xcrun simctl`. With
Xcode's first-launch setup not done, `simctl` starts `xcodebuild -runFirstLaunch` and macOS asks for a password
("xcodebuild is trying to install Apple software"). Fixed: Maintenance first asks `xcodebuild
-checkFirstLaunchStatus` (only reads; exit 69 means setup is needed) and then skips the count, saying "Not counted:
Xcode hasn't finished setting up. Open Xcode once, then come back." Maintenance also asks the helper before the
counts now, so the pills don't wait on them.

## Hand check (step 4), 2026-12-18

A dummy app made by the maintainer with `sudo`: `/Applications/Cleanup Test.app`, only an `Info.plist`, owned by
root:wheel, mode 755. Build 202612181040, helper on.

| Check | Result |
|---|---|
| Listed in the Uninstaller as protected | Yes: "macOS protects this…" with "Remove with password…" (the helper's state isn't known before the first press in a launch, so the label is the old one until then) |
| Move to Trash through the helper | Pressing the button asked the helper (`version`); the confirm's Move to Trash asked again and sent `moveToTrash`: the helper logged "moveToTrash from uid 501: none". No password dialog. The result sheet: "Moved 4 KB to the Trash". The item left `/Applications` |
| Put back (the result's Undo, the same `restore` as History) | The helper logged "putBack from uid 501: none". Back at `/Applications/Cleanup Test.app` with the same owner (root:wheel), mode (755) and file number (R3) |
| Removed afterwards by the maintainer | `sudo rm -rf` |

Found on the way (not step 4's): the Uninstaller hides every app whose bundle ID contains "dustbunny", and the
open-app check matched an app named "Dustbunny Test" with the running Dustbunny, so the dummy got its own name and
ID. The Uninstaller keeps showing an app that was put back as gone until "Look again" (as before).

## Proof results, rerun (step 0, U3), 2026-12-17

macOS 27.2.1. A new throwaway (`HelperProof2`, its own bundle ID and label) whose helper answers only "who am I" and
the Q9 probe, and quits when its last client leaves. Each case: the helper stopped, the program in its slot replaced
(or the whole app), one request to start it, 60 s for Background Task Management, then launchd's state, a marker file
and the log. Four approvals in Login Items by the maintainer (one on HelperProof, three on HelperProof2).

| Case | Result |
|---|---|
| Genuine helper (Developer ID, hardened runtime) | Runs as root (uid 0) |
| Q9 probe: create, read back and remove a file in `/Library/Application Support/HelperProof/` as root | Works, no extra permission; the ratchet file can live there |
| Control: a same-team marker program, same identifier, swapped in | **Runs as root**, approval kept. The marker method works; and any program signed by the same team with the helper's identifier is trusted (the downgrade risk, answered by Q9 A) |
| A copy of Apple's `/usr/bin/true` swapped in | **Refused** by the kernel at the first start (AMFI "Launch Constraint Violation", spawn error 162); approval revoked 10 s later; every start after fails |
| The whole app replaced by an ad-hoc bundle with the same bundle ID; then that app registers itself | **Refused** the same way; the marker was never written. Registering again from the ad-hoc app only gets `requiresApproval` |

Not run: the "after a restart" leg (every refusal happened at the kernel's launch check before any of the program ran,
so a restart is not expected to change it), and case 3 of the method below, a valid signature from another
developer (no such certificate here; Apple's `true` is the nearest stand-in: validly signed, not our team).

**Found: a refused swap leaves the record broken; removing the app and installing it again cleared it.** When macOS
revokes the approval, Background Task Management likely records the swapped program as the item (its log says
"executable doesn't have a Team ID" for the item; that reading rests on this one line). After the genuine helper is
put back, byte for byte the registered build:

- approving it again in Login Items: shown as on, but launchd never submits the job; every start fails (error 111);
- the app's own unregister then register: the same record comes back ("found existing item"), and the genuine helper
  is refused at launch (Launch Constraint Violation) and the approval revoked again, with another notification;
- unregistering, deleting the app, waiting about 10 s, installing it again and registering: a **new** record; after
  one approval the genuine helper runs as root.

Not tested: an ordinary reinstall, a new copy dragged over the old one while it is still registered (or a Homebrew
reinstall). The evidence leans against it: every time today a copy replaced the app in place without the unregister
and delete (putting the genuine app back, and the first HelperProof install over the 12-14 one), the broken record
stayed. Also not tested: the person switching the helper off and on again in Login Items with an untouched helper.

This also explains the first try of the rerun: the record from 12-14, revoked then, was reused for HelperProof and
refused a correctly signed helper. So the "Turned off in System Settings" row below needs a recovery step (Q10).

## Proof results (step 0), 2026-12-14

Run with a throwaway app (`HelperProof`), its root helper, and a root-owned dummy (a copy of Amphetamine), all now
removed. The helper was limited to one fixed dummy and a few harmless reads; no Dustbunny code was written.

- **U3 — the go/no-go — the ad-hoc case is answered, and macOS does more than refuse.** A program running as the
  person (which owns the app bundle) swapped an ad-hoc-signed binary into the helper's slot. macOS's log, minute by
  minute:
  - 20:50:04, helper approved (`disposition=[enabled, allowed]`); stand-in in place.
  - 20:50:14, launchd tries to start it; Background Task Management runs `invalidateLaunchItem` on HelperProof and the
    spawn fails (`error=22`).
  - 20:50:24, the approval is **revoked** and the person **notified** (`disposition=[enabled, disallowed, notified]`).
  - From then on every start fails (`error=111`), the genuine helper's too, until an admin approves again with the
    password.

  The stand-in never ran: the marker the daemon would have written (`/tmp/helperproof-swap.txt`) was never created.
  This also explains the "failed control": it wasn't the copying, it was macOS turning the item off. It is also the
  "security" notification the maintainer saw. For the design: a tampered helper turns itself off and the app sees
  `requiresApproval`, so Dustbunny falls back to Finder and offers "Allow" again, which the states table already covers.
  (Contradicted by the 2026-12-17 rerun: allowing again doesn't bring a refused helper back; see Q10.)
  The Apple Development stand-in was swapped in after the revocation, so it tested nothing.

  **Still open, for the rerun (done 2026-12-17, see the rerun above):** Apple's own signed programs (a copy of `/usr/bin/true`, which needs no certificate)
  and replacing the whole app with an ad-hoc bundle of the same bundle ID. Each such swap is expected to revoke the
  approval, so each needs the maintainer to approve once more, at the Mac. A same-team stand-in goes first as the
  check that the marker works. The throwaway app (helper answers "who am I" only) is installed and registered, waiting
  for approval; the script is ready.
- **U1 — move into `/Applications` works.** The helper opens `/Applications` with `O_DIRECTORY | O_NOFOLLOW_ANY` and
  renames through that handle.
- **U2 — the person's Trash, without Full Disk Access.** The helper **cannot** `opendir` or list `~/.Trash`
  (sandbox: `deny file-read-data`), but it **can** rename an item into it **by path** with
  `renameatx_np(…, RENAME_EXCL | RENAME_NOFOLLOW_ANY)`, and `lstat` that one item afterwards. Moved the dummy to the
  Trash and back twice: same file number, owner kept, `RENAME_EXCL` means nothing is overwritten. So **branch A works
  and Full Disk Access is not needed.** The design must name the exact destination path itself, since it can't read
  the folder to find a landed item or to free a taken name (it reads one path at a time instead). FDA-on was not
  tried, because it isn't needed.
- **U4 — update.** Register right after unregister fails (`Operation not permitted`); after ~1 s it works. Approval
  held across three builds swapped in and re-registered, with no new password prompt. So: on an update, unregister,
  wait, register, one retry.
- **U5 — Maintenance.** `dscacheutil -flushcache`, `killall -HUP mDNSResponder`, `purge`, `mdutil -s /` and
  `tmutil listlocalsnapshots /` all ran as root, exit 0. (Only the reads; no rebuild or snapshot removal was run.)
- **U6 — build.** An un-notarized Developer ID build registered and ran as root after one approval. So test builds
  need no notarization; the shipped one still must be notarized (the SDK header requires it).
- **Lowest version works, but doesn't stop a downgrade on its own.** A requirement with `info [CFBundleVersion] >= "N"`
  refuses an older *client*. But in the "replaced only" run a same-team-signed older helper build *did* launch as root
  with the old approval intact and no re-register. So dropping in an old signed Dustbunny would bring its own old
  helper and its own old floor: a hole patched in the helper could be reopened. This is an open risk (Q9), not solved
  here.
- **Branch B (lend) was tried and is worse.** `fchown` of the item's folder to the person, then the normal Trash
  call, then `fchown` back: the move worked, but giving the owner back failed once the item was in the Trash the
  helper can't read. Branch A has none of that; drop branch B.

## Sources reviewed

ROADMAP items 6, 28 and 35 and the Status log; README (lines 84 and 88), SECURITY-AUDIT, FOR-AI-AGENTS, RELEASING and
PHASE-28-TESTS; the code named under Current state; the build, release and DMG scripts and the Homebrew cask; Apple's
SDK headers, `launchd.plist`, `renameatx_np` and `tmutil` manuals; the forum threads linked below.

## Goal

After one approval in System Settings, Dustbunny moves items macOS protects to the Trash, puts them back, and runs
the admin Maintenance tasks without asking for the password each time. Until then, and whenever the helper is off,
everything works as today.

## Requirements

| | Requirement | Done when |
|---|---|---|
| R1 | A helper runs as root through `SMAppService.daemon`, approved once by an admin in Login Items | `status` is `.enabled` after approval; no password dialog afterwards |
| R2 | Protected items go to the **person's** Trash, never deleted, never overwritten | The item is in their Trash with the same file number; History lists it |
| R3 | Put back in History returns such an item | It is back at its old path with the same owner, permissions and file number |
| R4 | Admin Maintenance tasks run through the helper | The same commands as today, with no dialog (but see Q2) |
| R5 | Offered when a protected item is removed, each time until allowed; Settings turns it on and off | Each state below has its text and button |
| R6 | The helper takes a fixed list of requests and checks each one itself | Tests for every refusal below |
| R7 | Only Dustbunny, signed by the same developer, can talk to it | A differently signed client is refused |
| R8 | Every request is logged | Operation, caller's user ID and result are in macOS's log |
| R9 | Today's password paths stay as the fallback | Helper off, not approved or failing: Finder and `osascript` work as now |
| R10 | Docs say the truth about the helper | README, FOR-AI-AGENTS, SECURITY-AUDIT and ROADMAP updated |

**Not in scope:** deleting anything as root, emptying the Trash, removing `/Library` launch items, stopping other
people's processes, clearing system locks (`schg`), picking protected items in Clean up (see Q5), new clean-up rules.

## Current state

- **Protected items.** `MoveCheck.needsPassword` decides by owner, folder and lock
  (`Sources/DustbunnyCore/MoveCheck.swift:36`). `ProtectedNote` shows "Remove with password…" and the confirm
  (`Sources/Dustbunny/AreaView.swift:203`). `AppModel.removeWithPassword` checks the guard and open apps, then runs
  `Cleaner` with `FinderTrasher` (`AppModel.swift:585`, `:33`). Finder shows the password dialog.
- **Put back.** `Cleaner.restore` (`Cleaner.swift:236`) uses `moveItem` as the person, so it can't move a root-owned
  folder; it points to Finder's Put Back.
- **Maintenance.** Four fixed commands (`CareViews.swift:28`) go through `osascript … with administrator privileges`
  (`:47`, `:51`), called at `:310` to `:313`. One of them is two commands joined with `;`, so a shell runs it.
- **PathGuard** takes home and the Applications folders as arguments. `getuid()` is used only for temp folders
  (`PathGuard.swift:50`, `:131`).
- **MoveCheck answers for whoever runs it:** `facts` uses `getuid()` and `access()` (`MoveCheck.swift:49` to `:51`).
  Inside the helper that is root, for whom everything is writable, so it can't be called there as it is.
- **Login item.** `SMAppService.mainApp` is used already (`AppPresence.swift:46`), with the "needs approval" state in
  Settings. No new framework is needed.
- **Updates** replace the bundle in one rename (`UpdateInstaller.swift:43`) and check nested code. The developer is
  read from the running app's own signature (`:120`, `:147`), so no team ID is written in the repo.
- **Build** signs only the app (`scripts/build-app.sh`). An installed copy belongs to the person, not to root: on this
  Mac `/Applications/Dustbunny.app` and its program are owned by the user.

## What Apple says, and what is not known

From the macOS SDK header `SMAppService.h`, unless another source is named:

- The daemon's plist sits in `Contents/Library/LaunchDaemons`, with `BundleProgram` relative to the bundle.
- "Apps that contain LaunchDaemons must be notarized", and the app should live in `/Applications`.
- The daemon doesn't start until an admin approves it. Turned off, the status is `requiresApproval`.
- After the program or plist changes it must be registered again; unregistering first is recommended, and registering
  again is safe once the unregister completion handler has run.
- `NSXPCListener.setConnectionCodeSigningRequirement` (macOS 13) refuses clients that don't match before any of our
  code sees them (`NSXPCConnection.h`).
- Apple support staff on the forums: a daemon generally does **not** inherit its app's privacy permissions
  ([853725](https://developer.apple.com/forums/thread/853725)); another reply says Full Disk Access *may* carry over
  when the daemon is embedded ([804548](https://developer.apple.com/forums/thread/804548)), and suggests
  `Contents/Helpers` for the program. Registering again right after unregistering sometimes fails
  ([783539](https://developer.apple.com/forums/thread/783539)); whether approval always survives isn't promised.

Not read (the site refused): threads 762901, 800574 and 708765.

**These were unknown before step 0; all are now answered above. Kept for the record:**

| | Question | Answer (step 0, 2026-12-14) |
|---|---|---|
| U1 | Can the helper move a root-owned app out of `/Applications`? | Yes, through an open directory handle |
| U2 | Can it move into `~/.Trash` without Full Disk Access? | Yes, by path; it can't list the folder, so the app names the destination |
| U3 | Does macOS refuse to run a swapped helper binary as root? | **Yes** for an ad-hoc program, Apple's own `true` and a whole ad-hoc app (2026-12-17): refused at launch, approval revoked, person notified. A same-team program runs (Q9). After a refusal, only a reinstall gives a working record (Q10) |
| U4 | Does approval survive an update? | Yes; unregister, wait ~1 s, register |
| U5 | Do the Maintenance commands work from it? | Yes, all tried ran as root |
| U6 | Does it register before notarization? | Yes; the shipped build must still be notarized |

**How U3 is decided.** Step 0 replaces the helper inside the throwaway app with a program that only writes its user ID
to the log, signed four ways, each tried with the helper stopped, then started by a request, and again after a restart:

1. not signed, 2. signed ad-hoc, 3. signed with a different certificate (an Apple Development one, if the Mac has it;
another team's Developer ID can't be tested here), 4. an older build signed by the same developer.

**Stop** if 1, 2 or 3 ever runs as root. Number 4 needs a real old Dustbunny, so it is judged apart: no version before
the helper has one, and later, a hole found in an old helper stays usable by putting that version back. Step 0 checks
whether a lowest version can be required; if not, SECURITY-AUDIT lists it as an accepted risk.

## Approach

Step 0 proved U1 to U6 with a throwaway app (results above): branch A works without Full Disk Access, and the binary
swap is refused. What follows is the build on that result.

Recommended: **prove U1 to U6 first with a throwaway app, then build the smallest helper that passes.** The benefit is
fewer password dialogs for rare actions; the cost is a root process in an app that has none today. So the
proof step is a real go/no-go, and a bad answer to U3 ends the phase.

### Branch A: the helper moves the item itself (chosen, proven in step 0)

The helper renames the item between its folder and the person's Trash in one step, by the exact paths it is given.
Ownership never changes, and no Full Disk Access is needed. It can't read the Trash folder, so Dustbunny names the
destination path and the helper checks that one path, never a listing.

### Rejected

- **Branch B (lend the item):** proven worse in step 0 (giving the owner back failed once the item was in the Trash
  the helper can't read). Dropped.
- **Giving the helper its own Full Disk Access or App Management permission:** a second, broader grant, and step 0
  showed it isn't needed.
- **`/Library/PrivilegedHelperTools` (`SMJobBless`):** deprecated, and its program is root-owned so no user process
  could swap it. Worth a second look only if the U3 rerun shows launchd does *not* protect the embedded helper from a
  swap.
- **Adding nothing:** today's paths work. Still the fallback whenever the helper is off or not approved.

### Requests the helper accepts

1. `version` → a protocol number.
2. `moveToTrash(path, device, fileNumber, trashName)` → where it landed, or a refusal code.
3. `putBack(trashedPath, originalPath, fileNumber)` → done, or a refusal code.
4. `run(task)`, where task is one of the fixed cases. No text, path or argument comes with it.

### Checks inside the helper

1. **Who:** the client must match a requirement built at start from the helper's *own* signature: Dustbunny's bundle
   ID, Developer ID, same team. No team ID in the repo. Without a Developer ID signature it refuses everyone. The app
   checks the helper the same way.
2. **Which person:** user ID from the XPC connection, home from macOS's user database. Never from the message.
3. **Admins only.** The approval covers the whole Mac, so without this a standard account could remove apps without an
   admin password. Others keep the Finder path.
4. **Which item:** `PathGuard.check` with that person's home and no temp folders. On top of that, only an item that
   root owns and that this person couldn't move, worked out from `stat` for their user ID (not `access()`); in `/Applications`, only a whole `.app` directly inside;
   never Dustbunny itself, a system-locked item, or one protected by System Integrity Protection.
5. **The same item:** as root, "check the path, then move the path" lets another program swap a folder in between. So
   the helper opens the `/Applications` side with `O_DIRECTORY | O_NOFOLLOW_ANY` and renames through that handle, and
   on the Trash side (which it can't open) renames by path with `renameatx_np` and `RENAME_EXCL | RENAME_NOFOLLOW_ANY`
   (no symlink in the path, nothing overwritten), then `lstat`s the one destination path and checks device and file
   number. Proven in step 0.
6. **Trash:** named by the app as `~/.Trash/<name>`, on the same volume (checked by device number); a cross-volume
   move is refused, since it would mean copy-and-delete. A taken name gets the time added. The helper can't list the
   folder, so the app hands it the name to use.
7. **Put back:** `history.json` can be edited by any program of the person's, so it's only a hint. The item must sit
   directly in their Trash, be owned by root and match the file number; the destination passes
   `PathGuard.checkDestination`, must be free, and its folder must exist (the helper never creates folders).
8. **Commands:** fixed program path and argument list, fixed environment, no shell. Flush DNS becomes two runs.

`PathGuard` itself doesn't change. One limit: its look for a media library inside a folder skips what it can't read,
and root may be refused there too. The app runs the same check first as the person.

The helper starts on demand, quits when its last client leaves, and keeps no files. If Dustbunny is driven by another
program (Accessibility), that program could now remove a protected app without a password. The limit is what the
helper can do: moves that can be undone, inside the guard.

### What the person sees

| State | Remove a protected item | Settings card "Without a password" |
|---|---|---|
| Never set up | Confirm offers **Move to Trash** (Finder asks, as now) and **Allow without a password…** | Off |
| Waiting for approval | Same; the second button opens Login Items | "Allow Dustbunny in Login Items to finish." + button |
| On | Confirm says Dustbunny moves it; History can put it back | On |
| Turned off in System Settings | As waiting for approval | As waiting for approval |
| Turned off by macOS after a changed helper (proposal, Q10) | As now (Finder asks), no offer | "macOS turned the helper off because its program was changed." Then the recovery Q10 settles |
| Not in `/Applications`, or not signed by a Developer ID | As now, no offer | Off, with the reason |

Allowing never moves anything by itself: the person presses Move to Trash again. Maintenance's "asks for your password"
pill shows only while that is true.

## Changes

| File | Change | For |
|---|---|---|
| `Package.swift` | Targets `DustbunnyHelperKit` (logic), `DustbunnyHelper` (root program), `HelperTests`. No dependencies | R1 |
| `Sources/DustbunnyHelperKit/HelperProtocol.swift` | XPC protocol, refusal codes, requirement text | R6, R7 |
| `Sources/DustbunnyHelperKit/HelperPolicy.swift` | Checks 2 to 4 and 7, with person, home and folders passed in for tests | R2, R3, R6 |
| `Sources/DustbunnyHelperKit/SafeMove.swift` | Checks 5 and 6 | R2, R3 |
| `Sources/DustbunnyHelperKit/AdminTask.swift` | The fixed commands as program and arguments | R4 |
| `Sources/DustbunnyHelperKit/VersionRatchet.swift` | Q9 A: the newest helper version that ran, in a root-only file; older helpers refuse | R6 |
| `Sources/DustbunnyHelper/main.swift` | Checks it runs as root, signed with a Developer ID, inside Dustbunny.app; the ratchet; then listens with the client requirement | R1, R7 |
| `Sources/DustbunnyHelperKit/HelperService.swift` | The requests one at a time, caller from the connection, log, quit when idle, its own app | R6, R8 |
| `Sources/Dustbunny/Helper.swift` (new) | Register, unregister, status, calls, register again after an update | R1, R5, R9 |
| `Sources/Dustbunny/HelperMoves.swift` (new, step 4) | The XPC client, `HelperRoute`, `HelperTrasher`, `HelperPutBack` | R2, R3, R9 |
| `Sources/Dustbunny/HelperViews.swift` (new) | The "Without a password" card, one look per state, Q10's guided reinstall | R5 |
| `Sources/Dustbunny/Monitor/ProcessOrigin.swift` | The root helper is "Part of Dustbunny" in the process lists; never a Quit button (it already had none) | Decisions |
| `Sources/Dustbunny/AppModel.swift` | `HelperTrasher` when on, else `FinderTrasher`; Put back sends root-owned items to the helper | R2, R3, R9 |
| `Sources/DustbunnyCore/Cleaner.swift` | `restore` takes the mover as an argument; its checks stay | R3 |
| `Sources/DustbunnyCore/MoveCheck.swift` | Facts for a given user ID and groups, from owner and mode bits, for the helper; the app's own check stays as it is | R6 |
| `AreaView.swift`, `SettingsView.swift`, `CareViews.swift` | Offer, card, pill, helper first | R4, R5 |
| `scripts/build-app.sh` | Put in the helper as `Contents/Helpers/Dustbunny` and its plist; sign the helper first (identifier `com.oguzsabitay.dustbunny.helper`, hardened runtime, no entitlements), then the app | R1 |
| README, FOR-AI-AGENTS, SECURITY-AUDIT, RELEASING, ROADMAP | The helper, what it can do, how to remove it | R10 |
| `homebrew-tap` cask | Check what uninstall and upgrade need (at release, separate yes) | R1 |

**Stays as it is:** `PathGuard`, `PrivacyTests` (XPC names don't match its banned words; the test isn't touched),
entitlements, the updater, `FinderTrasher`, `SmartTrasher`, the command line's output.

## Order

0. **Proof step** (needs Q1). A throwaway app outside the repo with its own bundle ID, answering U1 to U6 on a dummy
   root-owned app. Write the results here, pick A, B or stop. Remove it afterwards. Then ask for a go.
1. `DustbunnyHelperKit` and its tests. Nothing uses it yet. Check: `swift test`.
2. Helper program, build and signing. Check: `codesign --verify --strict`; the app behaves as before.
3. `Helper.swift` and the Settings card. Check: on, off, approval, by the maintainer.
4. Moving and Put back. Check: tests, then a dummy app.
5. Maintenance.
6. Docs, `/deep-test`, `/code-review`, `/security-review` with an independent reviewer.
7. Release: a rehearsal update from 2.2.0 to the new version, then from that to a later build. Each push, notarization
   and release needs its own yes.

Each step is its own commit on `v2` and leaves the app working.

## Edge cases

| Case | Handling |
|---|---|
| Item gone, or replaced since the scan | File number differs: refused, "It changed" or "It's already gone" |
| Folder swapped for a link, before or during the move | Check 5 refuses; nothing moves |
| Name taken in the Trash, or original place taken | Time added to the name; Put back refuses |
| Trash missing, a link, on another volume, or owned by someone else | Refused; Finder path offered |
| App open | The app checks right before each request, as now; the helper doesn't |
| Two requests at once | The helper runs moves one at a time |
| Dustbunny quits during a move | The rename is one step. History may miss it, as today |
| Helper crashes or doesn't answer | Time limit, then the app looks for the item by file number before reporting. It never falls back to Finder by itself after a request was sent |
| Standard account, several accounts, fast user switching | Admins only; each person gets their own home and Trash |
| Full Disk Access off | Depends on U2; must work or fall back |
| Approved, then turned off in System Settings | Status read again when the app becomes active and before each use |
| App updated | At launch, a build number different from the registered one: unregister, wait for completion, register; one retry after a short wait, else show "Allow" |
| Older version put back by hand | It knows nothing of the helper; Finder path. Old protocol number: refuse and register again |
| Dustbunny moved to the Trash while the helper is on | What macOS does is checked in step 0; README says to turn it off first if needed |
| Second copy (a build folder, the disk image) | Registers only from `/Applications/Dustbunny.app` |
| Locally built copy | No Developer ID: no offer, today's paths |
| Emptying the Trash afterwards | The item still belongs to root; Finder may ask for the password. Checked in step 0, said in the confirm |
| Finder's Put Back | Won't know items the helper moved; the text points to History |
| Space Map and Uninstaller | Space Map still has no button. An app moved by the helper is offered by Leftovers, as with the password today |
| Very long or odd names, other languages | Passed as data, never as script text |
| Languages, dates | N/A: the app is in English, and the helper sends codes, not text |
| Offline, network | N/A: no network code |
| Saved data | History's format doesn't change, so an older version still reads it |
| Finding out what went wrong | Refusal codes in the result sheet; the helper's log in Console (Q6) |
| Performance | One rename; media-library look as today. Nothing runs while idle |

**Regressions to watch:** normal Clean up, Put back of the person's own items, "Open at login" (the same Login Items
entry may cover both), updating from 2.2.0, notarization with a nested program, Homebrew upgrades.

## Tests

`swift test`, on the fake home and fake Trash. Owner and admin checks are given made-up facts, since tests don't run
as root.

| Test | Proves |
|---|---|
| `HelperPolicyTests.testOnlyRootOwnedProtectedItems` | R6: the person's own or another person's items are refused |
| `…testOnlyWholeAppsInApplications`, `…testNeverDustbunnyItself`, `…testLockedAndSystemItemsStay` | R6 |
| `MoveCheckTests.testFactsForAnotherUserDontUseMyAccess` | The facts are the caller's, not root's |
| `…testGuardRunsWithTheCallersHome` | R6: another person's home is outside |
| `…testStandardAccountIsRefused` | Admins only |
| `SafeMoveTests.testMovesIntoTheTrashAndKeepsTheFileNumber` | R2 |
| `…testSwappedItemIsRefused`, `…testLinkInThePathIsRefused`, `…testTrashThatIsALinkIsRefused` | Check 5 |
| `…testTakenNameIsNotOverwritten`, `…testOtherVolumeIsRefused` (opt-in, like `VolumeTests`) | R2 |
| `PutBackPolicyTests.testEditedHistoryCantMoveOtherFiles`, `…testTakenPlaceIsRefused`, `…testNoFoldersAreMade` | R3 |
| `AdminTaskTests.testFixedProgramsAndNoShell`, `…testSnapshotsAreNotTheHelpers`, `…testTaskNumbersAreStable` | R4, Q2 |
| `MaintenanceHelperTests` (step 5, 5 tests: which tasks go to the helper, the password pill, helper on, the password dialog otherwise and never both, what each answer means). The password dialog is always a stub | R4, Q2 |
| `VersionRatchetTests` (6: first run, raise, older refused, untrustworthy record, not root's, folder a link) | Q9 |
| `SigningRequirementTests` (the text parses, names the right code, Developer ID only; only a team ID gets in) | R7 |
| `SafeMoveTests.testAnItemSwappedDuringTheMoveIsPutBackAndReported`, `…testMissingOrForeignTrashIsRefused`, `…testBadNamesAreRefused` | Check 5, 6 |

Step 1 (2026-12-17): 43 tests in `HelperTests` (one opt-in, other volume) and
`MoveCheckTests.testFactsForAnotherUserDontUseMyAccess`. Tests don't run as root, so in `HelperWorld` the test's own
user stands for root and the person is a made-up user ID; the test folder is reached by its real path
(`/private/var/…`), because the temporary folder's usual spelling goes through the `/var` link, which the moves
refuse (that refusal has its own test). Each protection was broken once to see its test fail (list in the Status log).
| `HelperServiceTests.testOtherSignatureIsRefused` (anonymous listener in the test; done in step 2) | R7 |
| `HelperServiceTests` (8, over XPC: move and put back, logged without paths; refused helper; unknown caller; tasks for admins only; no system account; own app; quit when idle) | R6, R8 |
| `HelperVersionTests` (the helper's version equals `VERSION`; versions compare as numbers) | Q9 |
| `HelperModelTests.testStates`, `…testRegistersAgainAfterAnUpdate`, `…testOnlyTheSignedCopyInApplications`, `…testAFreshCopyIsAnotherCopy`, `…testTheSwitch`, `…testAnUnsignedCopyGetsNoAnswer` (step 3) | R5 |
| `ProcessOriginTests.testTheRootHelperIsPartOfDustbunny` (step 3) | Decisions |
| `HelperMovesTests` (9, step 4: through the helper, a refusal explained, `…testNoFinderFallbackAfterASentRequest`, Put back only for system items and in the helper's spelling, with the helper off, without an answer, which way, what the confirm says) | R2, R3, R5, R9 |
| `SafeMoveTests.testWouldMoveSpellsThePathAsTheHelperTakesIt`, `…testWouldMoveRefusesWhatTheHelperRefuses` (step 4) | R6, R9 |
| `CleanerFlowTests.testPutBackUsesTheGivenMoverAfterItsChecks` (step 4) | R3 |
| `CleanerFlowTests`: Put back uses the given mover, with the same checks before it | R3 |

`AuditAppTests.testAdminPromptsNameTheTask` stays, because the fallback stays. Each test is checked by breaking its
code once. The app has no UI test setup, so these are **by hand, by the maintainer**: each state in the table above,
the real, signed Dustbunny being accepted by the helper (test programs have no Developer ID), a dummy root-owned app there and back, every Maintenance task, an update, turning it off in both places, and a second
(standard) account if there is one. Results go here and in the roadmap's Status log.

## Assumptions

- Everything under "Unknown" until step 0.
- Checks on macOS 27 stand for 14 to 26 until someone runs them there.
- The login item and the helper appear as one Dustbunny entry in Login Items; step 0 shows it.

- What the throwaway app shows holds for Dustbunny too, although macOS ties permissions and approval to the bundle ID.

## Out-of-scope observations

- The roadmap says the README promises "runs as you, with no helper". The README doesn't have that sentence; it is in
  a Status log entry. What changes is README lines 84 and 88.
- "Helper" already means the menu bar helper in the README and Settings, so the new one needs another name in the app.
  Proposed: "Without a password".

## Decisions

- 2026-12-10, maintainer: the phase and its scope, as written in the roadmap.
- 2026-12-14, maintainer: proof step, yes, on this Mac (Q1).
- 2026-12-17, maintainer: the recommended answers. Q2 A (removing Time Machine snapshots keeps the password dialog),
  Q3 A (stop the phase if the rerun shows a swapped helper runs as root), Q9 A (version ratchet in the helper). Q4 to
  Q7 as their defaults. Q8: 2.3.0 shipped without the helper, so it ships in the next minor version (2.4.0), off
  until turned on.
- 2026-12-17, maintainer: Q10 A, the guided reinstall, for the rare case it happens. The exact reinstall sequence is
  checked with real Dustbunny builds in step 3, not with another throwaway.
- 2026-12-17, maintainer: the helper carries the app's name, so people recognise it wherever macOS shows it (Login
  Items, its notifications, Activity Monitor): the program is `Contents/Helpers/Dustbunny`, label and identifier
  `com.oguzsabitay.dustbunny.helper`. Activity Monitor then shows two "Dustbunny" processes, one run by root; Dustbunny's
  own lists (Quit buttons, "Part of Dustbunny") must treat the helper as part of Dustbunny and never offer to quit it.
  The look of the Login Items entry and the notification is checked in step 3.
- 2026-12-17, maintainer: go for step 1.
- 2026-12-17, **proposals from step 1, for the maintainer to confirm** (built this way; easy to change before step 4):
  - The app names the item in the Trash (`trashName` in `moveToTrash`). The helper takes only one plain name (no
    `/`, `.` or `..`), tries it, then once with the time added as Finder does, else refuses: it can't list the Trash.
  - If what landed in the Trash isn't the item that was checked (something swapped it between check and rename),
    the helper moves it straight back, never overwriting, and reports "it changed".
  - Put back's destination follows the same place rule as removing: in an Applications folder only a whole app
    directly inside, elsewhere only in the person's home under the guard. Its folder is opened before the checks,
    which only reads.
  - The person's write access is worked out from owner, group and mode bits (`MoveCheck.facts(item:parent:uid:groups:)`);
    access lists are left out (see its comment). The app's own check is unchanged.
  - Refusals are codes (`HelperRefusal`), with the app's text for each kept beside them.
  - The ratchet compares a number the helper is given. Step 2 must compile that number into the signed helper as a
    constant: the app's `Info.plist` can be edited by the person, so reading it at run time would defeat Q9 A. It
    fails closed: text that isn't a number, a link, or a file or folder others can write.
  - A path must be spelled exactly as macOS names the folder that was opened (`F_GETPATH` on the handle, plus the
    name); anything else (`..` or `.` inside, a doubled slash, other letter case) is refused as an unusual path,
    for moving and for Put back. The app sends real paths, so nothing it does today is refused.
  - "Never Dustbunny itself" compares the item's device and file number with the app the helper sits in, which
    the helper reads from its own bundle in step 2; a renamed copy is still itself, another app named Dustbunny
    is not.
  - If something swapped in during a move can't be moved back either, the helper says so with its own code
    (`swappedAndStuck`) instead of "it changed".
- 2026-12-17, maintainer: go for step 2.
- 2026-12-17, **proposals from step 2, for the maintainer to confirm:**
  - The ratchet's number is the app's version, written by hand in `VersionRatchet.currentVersion` and compiled into
    the helper; `HelperVersionTests` fails until it equals `VERSION`, and RELEASING.md says to bump both. Not the
    build number: it is a date, so each local build would raise the record and lock out the released build here.
    The cost: a fix shipped without a version bump doesn't raise the record (every release bumps it).
  - A refused helper (older, or a record it can't trust) keeps listening and answers every request with the reason,
    so the app can say it; `version` still answers.
  - The system account (user ID 0) and user IDs macOS doesn't know get "couldn't tell who asked" (`unknownPerson`):
    Dustbunny never runs as root.
  - Maintenance tasks are for administrators only, as moves are.
  - Requests from all connections run one at a time. The helper quits 10 seconds after the last connection closes
    and no request is running; launchd starts it again on the next one.
  - The log has the request's name, the caller's user ID and the result code; never paths.
  - It refuses to start (and logs why) if it isn't root, isn't signed with a Developer ID matching its own
    identifier, or doesn't sit in an app as `Contents/Helpers/Dustbunny`. So test and ad-hoc builds carry a helper
    that serves nobody.
- 2026-12-17, maintainer: the proposals from steps 1 and 2 confirmed ("all good"), and go for step 3.
- 2026-12-17, **proposals from step 3, for the maintainer to confirm:**
  - The card is called "Without a password", in Settings after "Starting up"; its switch reads "Remove protected
    items without a password". It stays on from the moment it's turned on until the person (or macOS) turns it off.
  - The helper is offered only to the copy at exactly `/Applications/Dustbunny.app`, signed with a Developer ID of
    the team the helper expects; any other copy shows why, with the switch off and greyed.
  - "Allowed, but no answer within 5 seconds" is read as macOS having turned off a changed helper (Q10), with "Check
    again" next to "Turn the helper off". After turning it off from there, the card asks for a fresh copy until the
    app on disk is another item (a new file number), because a reinstall of the same build has the same build number.
  - `version` now also returns the refusal the helper gives every request, so the card can show "a newer Dustbunny
    was on this Mac" without trying a move.
  - At launch the app registers the helper again only when it was on and the build changed; it starts nothing.
    The helper is asked (which starts it for a moment) only while Settings is open, and later before each use.
  - Turning it on opens Login Items when macOS asks for approval.
  - Changed after the Q10 check (2026-12-18): the fresh-copy advice is kept, whatever copy is installed, until the
    helper answers again (`reinstallStillAdvised`), because a copy replaced in place keeps macOS's broken record.
  - Changed after the hand check (maintainer, 2026-12-18): the switch shows on only while macOS has the helper
    allowed and it isn't stopped. Once a copy of Dustbunny found its helper allowed but silent, the card keeps the
    "macOS turned it off" help even after macOS takes the approval back (which otherwise looks like "not allowed
    yet", where allowing again fails), until the helper answers, is turned off, or another copy is installed. If
    nothing asked the helper in the seconds before macOS took the approval back, the card can't tell, and shows "Not
    allowed in Login Items"; step 4 asks before each use, which narrows that.

- 2026-12-18, maintainer: go for step 4.
- 2026-12-18, **proposals from step 4, for the maintainer to confirm:**
  - The way is decided twice: when the button is pressed (for the confirm's text) and again right before the move.
    The helper is used only when it answers `version` at that moment (state "on") and the app's own run of the
    helper's checks (`SafeMove.wouldMove`, the same code the helper runs, as the person) says it would take the
    item; anything else goes through Finder as before. Pressing the button asks the helper, so it starts for a
    moment.
  - Once `moveToTrash` or `putBack` is sent, there is no other way: no answer within 60 s, and Dustbunny looks for
    the item by its file number (where it was, then the Trash) and says what it found. A refusal is shown with its
    reason; the person can then drag it in Finder.
  - The path sent is spelled as macOS names the opened folder (`wouldMove` returns it), so a finding spelled
    another way still goes through the helper. Put back sends the destination with its folder's real path and
    never asks the helper when that folder is gone.
  - Put back: an item in the Trash owned by the system account goes to the helper when it's on. With the helper
    off it's tried as the person first, as before; refused, the message says to turn the helper on or drag it back
    in Finder. Everything else moves as the person, as before. `Cleaner.restore` is now async and takes the mover;
    its checks are unchanged and run first.
  - The protected note reads "macOS protects this. Dustbunny's helper can move it to the Trash without your
    password." with a "Move to Trash…" button while the helper is on; the confirm says no password is needed, that
    History can put it back, and that emptying the Trash may still ask for the password. While it's off or waiting
    for approval, and would take the item, the confirm adds "Allow without a password…" (turn on, or open Login
    Items). Not offered when macOS's record needs a fresh copy (Q10), nor for items the helper would refuse.
  - The card's fresh-copy advice also shows while waiting for approval, worded "If you haven't already".
- 2026-12-18, maintainer: go for step 5.
- 2026-12-18, **proposals from step 5, for the maintainer to confirm:**
  - Run asks the helper right before the task, as moving does: it goes through the helper only when it answers then,
    and once it's asked, the password dialog is never shown as well. No answer within 180 s (Spotlight and `purge`
    can be slow): "Dustbunny's helper didn't answer, so it may not have run. Try again."
  - A refusal shows its reason. A task that failed shows what the tool printed, as the password path does.
  - The "asks for your password" pill shows only on tasks that will ask: all four with the helper off, and
    snapshots always. Opening Maintenance asks the helper once, so the pills are right.
  - Rebuild "Open With" and Remove simulators run as the person, as before.

## Questions

**Blocking**

- **Q1. Proof step.** May I build a throwaway app outside the repo, signed with your Developer ID, and run it on this Mac?
  It registers a background program that runs as root until it is removed. You would:
  create one dummy root-owned app with a command I give you; approve the program in Login Items; and, for the second
  half of U1 and U2, turn on Full Disk Access and perhaps App Management for the throwaway app, since it doesn't share
  Dustbunny's. Afterwards I unregister it, and you turn those permissions off and remove the dummy. If U6 fails,
  notarizing it needs a separate yes.
  - **A (Recommended):** yes, on this Mac. It decides everything else, and only the dummy is moved.
  - **B:** yes, but in a macOS virtual machine. Cleaner, but slower, and privacy rules may differ from a real Mac.
  - **C:** no. Then the phase stays on hold: I don't recommend building on guesses here.
- **Q2. Time Machine snapshots.** Removing them is the only admin task that can't be undone.
  - **A (Recommended):** it keeps the password dialog. Then the README can say the helper does nothing that loses data.
  - **B:** it goes through the helper, with only Dustbunny's own confirm.
- **Q3. If the U3 rerun shows macOS would run a swapped helper as root.**
  - **A (Recommended):** stop the phase and keep today's password dialogs.
  - **B:** plan again around a root-owned install location, with a password at each update.
- **Q9. Downgrade (new, from step 0).** An old signed Dustbunny carries an old helper with an old lowest-version
  floor, and step 0 showed an older same-team helper launches as root with the approval intact. So a patched hole
  could be reopened by putting an old copy back.
  - **A (Recommended): a version ratchet in the helper.** Each helper, as it starts, reads the highest helper version
    that ever ran on this Mac from a file only root can write (in `/Library/Application Support/Dustbunny/`). Lower
    than its own: it raises it. Higher: it refuses every request and says "a newer Dustbunny was here; reinstall it".
    Since the very first helper release has this, no helper without it ever exists. No network, no team ID. Cost: one
    small root-owned file that stays after an uninstall (the README says how to remove it). Assumption to check in
    the rerun: a root daemon may write there without extra permissions.
  - **B:** accept the risk, written in SECURITY-AUDIT (an attacker who can drop an old app in `/Applications` and get
    it approved could already do a lot).
  - **C:** stop the phase.
- **Q10. Recovery after macOS turns a changed helper off (new, from the 2026-12-17 rerun; answered: A).** When it
  can happen: something changes the program inside Dustbunny's bundle, which the person owns, so any program they
  run can write there: malware or a tool tampering with it, a copy re-signed by someone else, or a build from source
  (signed ad-hoc) copied over an installed copy whose helper was allowed. Dustbunny's own updates and our own
  Developer ID builds don't cause it (same team: the control case ran). Allowing again and
  registering again both fail on the broken record. What worked: unregister, delete the app, wait about 10 s, install
  it again, register, allow. A plain reinstall over the old copy is untested and likely not enough (rerun above).
  Telling the states apart: "`enabled` but the helper doesn't answer" is the only clear sign; "was `enabled`, now
  `requiresApproval`" also fits the person switching it off themself.
  - **A (Recommended): say so, and guide the sequence that worked.** The Settings card says macOS turned the helper
    off because its program was changed, which can mean something tampered with Dustbunny. A button has Dustbunny
    unregister the helper itself, then the card asks the person to move Dustbunny to the Trash, install a fresh copy
    from the DMG or Homebrew, and allow it again. Until then, everything uses today's password paths. A changed
    helper is rare and a warning sign, and a fresh copy from a trusted source is the right answer to it anyway.
    Before building it: test this exact sequence with a Homebrew-style reinstall, and the plain replace-in-place,
    with a throwaway (two approvals).
  - **B:** ship a second helper label and switch to it when the first record is broken. Works without a reinstall, but
    adds a second daemon plist, and a tampered copy would get a fresh approval prompt, which is the wrong reaction.
  - **C:** say only "allow it again" (the current plan). Proven not to work.

**Defaults I'll assume unless you object**

- **Q4. Who may use it:** admin accounts only. Alternative: everyone on the Mac once approved.
- **Q5. Picking:** protected items stay out of Clean up's picks and go one at a time, with their own confirm.
  Alternative: pickable while the helper is on.
- **Q6. Log:** operation, user ID and result are readable in Console; paths are hidden there, since History has them.
  Alternative: paths too.
- **Q7. Offer:** inside the remove confirm, as a second button. Maintenance only mentions Settings. Alternative: a
  separate sheet first.
- **Q8. Version:** ships as 2.3.0, off until turned on. (Answered 2026-12-17: 2.4.0, see Decisions.)
