# Safety audit, 2026-12-07

Dustbunny moves files to the Trash and runs a few system tools. This audit checked two promises:

1. Nothing is moved or deleted before you act.
2. When you press Clean up or Run, only what you were shown and agreed to happens, and nothing you'd want to keep is lost by accident.

## How it was done

- A first pass over the rules, then two independent read-only reviews of branch `v2`:
  - **A: moving, trashing, restoring.** PathGuard, Cleaner, History, Duplicates, Uninstaller, Space Map, the confirm sheet. Checked with a probe that compiled the real core sources against a fake home and a fake Trash.
  - **B: everything that runs a process or touches system state.** Maintenance, admin commands, Privacy, Login Items, Permissions, Empty Trash, Screen Cleaning, the menu bar.
- No cleanup, Maintenance task or Privacy action ran on real files.
- **Every finding has a test** that fails without its fix; the table below names it. The key ones were checked by undoing the fix and watching the test fail.

Result: no critical findings. 3 high, 9 medium and 17 low findings, all fixed, plus 3 more found while fixing them.

## Fixed

### High

| # | What could go wrong | Fix |
|---|---|---|
| H1 | Uninstalling an app could move its data while the app itself stayed (for example when the admin prompt was cancelled), leaving an app with no data. | Apps move first. A file that belongs to an app that didn't move stays, with "Its app stayed, so this stayed too." |
| H2 | "One copy always stays" was checked against the scan, not the disk. If the kept copy had changed or been deleted since, the last copy could go. | Right before moving, the copy that stays must still exist, and for exact duplicates still hash the same as a picked copy. Otherwise nothing moves. |
| H3 | Picks could grow while the confirm sheet was open (a scan finishing in the background), and "Move to Trash" acted on the live selection. | The picks are snapshotted when the sheet opens. Only those move. |

### Medium

| # | What could go wrong | Fix |
|---|---|---|
| A-M1 | PathGuard allowed a folder that *contains* a media library, and pieces inside app bundles, Final Cut, Logic, iMovie, GarageBand and Aperture libraries. | Such folders and bundle pieces are refused. |
| A-M2 | Personal Apple data (Contacts, Calendars, iPhone backups, call history, privacy database, Home, Photos, Wallet, Safari) wasn't protected. | Protected, as are all Apple app containers, except Mail's downloaded attachments, Safari's cookies file and Safari's history files. |
| A-M3 | The Uninstaller pre-picked an app's containers, which can hold documents made in that app. | Containers are "Check first", not pre-picked, with a note. Since 2026-12-17 none of an app's files are pre-picked: a box in the confirm, off until ticked, takes them all, and says when they can include documents (`UninstallDataTests.testPickingAnAppPicksOnlyTheApp`, `AuditAppTests.testContainersSayTheyCanHoldDocuments`). |
| A-M4 | Two installed copies of the same app: uninstalling one took the data the other uses. | Traces are "Check first" and not pre-picked when another copy exists, nor taken by the confirm's box (`AuditAppTests.testDataSharedWithAnotherCopyIsNotPicked`). |
| A-M5 | History could be lost (written only at the end; pruned to 50), so moved items couldn't be put back from the app. | History is saved after every move. Older sessions with items still in the Trash are kept. A failed save says so. |
| B-M1 | Screen Cleaning: a system shortcut could switch apps, and wiping the keyboard then typed into the app behind. | Cleaning mode ends as soon as Dustbunny stops being the active app. |
| B-M2 | Firefox Developer Edition, Nightly and Beta weren't seen as running, so their live cookie and form databases could be moved. | Any Firefox edition locks the shared profiles. The `-wal`/`-shm` companions of the form and cookie databases are included. |
| B-M3 | "Remove unavailable simulators" deleted whatever was unavailable at run time, including simulators whose iOS version was only missing for now. | The confirm names each simulator and warns about that case. Only those IDs are deleted. |
| B-M4 | The admin password dialog didn't say what would run. | Each admin task has a fixed prompt naming it. |

Also fixed, found in the first pass: Mail's downloaded attachments and JetBrains caches (which hold Local History) were "Safe". Both are now "Check first".

### Low

| # | What could go wrong | Fix |
|---|---|---|
| A-L1 | Put back on history from before file IDs could move a later item that took the same name in the Trash. | Such entries are refused with "Look in the Trash and drag it back". |
| A-L2 | If Finder's fallback named the item by another spelling, Put back didn't know where it went; a refused Put back gave advice about moving *to* the Trash. | The item is found by its other spelling; a refused Put back says to drag it out of the Trash. |
| A-L3 | Another process could swap a folder above an item for a link between the guard's check and the move. | The file number is compared before and after; if something else moved, it's put back and reported. |
| A-L4 | "Keep one of each" on Similar Images picked many different photos in one click. | Offered only for exact duplicates. |
| A-L5 | Sizes were too high for APFS clones and hard links, and "space back when you empty the Trash" ignored local snapshots. | A clone of the kept copy frees nothing; hard links count once; the text mentions snapshots. |
| A-L6 | The Mail screen said attachments always stay on the server. | POP accounts are named. |
| A-L7 | "Put back until you empty the Trash" ignored Finder's 30-day setting and iCloud's Trash. | Both are named. |
| B-L1 | The snapshot confirm gave no count. | It does. |
| B-L2 | Spotlight and "Open With" rebuilds ran on one click. | They ask first and say what you lose for a while. |
| B-L3 | "-128" in a *successful* run's output showed "Cancelled". | Only a failed run can be a cancel. |
| B-L4 | A failed snapshot listing read as "none". | It stays unknown and Run stays off. |
| B-L5 | Leaving Maintenance while a password dialog waited let a second task start and lost the first result. | The running task and results live in the app, not the screen. |
| B-L6 | Empty Trash froze the app on a big Trash, then reported a failure while Finder kept going; the warning didn't name other drives. | Finder isn't waited for; a timeout isn't a failure; the warning names other drives and iCloud Drive. |
| B-L7 | Chromium's "Web Data" also holds search engines you added; the text didn't say so. | It does. |
| B-L8 | The Tips card copied a permanent simulator command with no warning. | It says it can't be undone. |
| B-L9 | The permissions reader could show stale grants, and a "?", "#" or "%" in the path opened the wrong file. | The path is escaped, and the journal is read. |
| B-L10 | Return quit an app from the menu bar's dialog; a process name with a line break could fake a row in the top list. | Quit is a destructive button (no Return); names come from the system by process ID, never from `ps` text. |
| — | A running app's name matched anywhere, so "Code" (VS Code) locked Xcode's data. | Matched only at a word start. |
| — | A second click on "Move to Trash" during the checks could start a second clean. | The clean is marked running before its first check. |
| — | Put back needed to read the Trash to record an item's file number. | It's read before the move too. |

## Tests

| Finding | Test |
|---|---|
| H1 | `AuditTests.testAppDataStaysWhenTheAppStays`, `testAppDataGoesWithTheApp` |
| H2 | `AuditTests.testKeptCopyMustStillMatch`, `testGroupsWithNothingPickedAreLeftAlone` |
| H3 | `AuditTests.testOnlyConfirmedPicksAreCleaned`, `AuditAppTests.testConfirmCleansOnlyWhatItShowed` |
| A-M1 | `AuditTests.testGuardRefusesFoldersHoldingAMediaLibrary`, `testGuardRefusesPiecesOfBundles` |
| A-M2 | `AuditTests.testGuardProtectsPersonalAppleData` |
| A-M3 | `AuditAppTests.testContainersAreNeverPickedForYou` |
| A-M4 | `AuditAppTests.testDataSharedWithAnotherCopyIsNotPicked` |
| A-M5 | `AuditTests.testHistoryIsRecordedAsItemsMove`, `testOldSessionsWithItemsInTheTrashAreKept` |
| B-M1 | `AuditAppTests.testScreenCleaningEndsWhenAnotherAppTakesOver` |
| B-M2 | `RulesTests.testAnyFirefoxEditionLocksTheSharedProfiles`, `testBrowserDataOffersDatabasesNotTheirJournals`; `AuditTests.testDatabaseCompanionsMoveAndComeBackWithIt`, `testACompanionPickedWithItsDatabaseMovesOnce`, `testACompanionPickedAloneStillMoves` |
| B-M3 | `SimulatorsTests.testOnlyUnavailableDevicesWithRealIDs`, `AuditAppTests.testSimulatorsAreRemovedOnlyByListedID` |
| B-M4 | `AuditAppTests.testAdminPromptsNameTheTask` |
| Mail Downloads, JetBrains | `RulesTests.testMailDownloadsAreAllowed`, `testCachesThatHoldYourWorkAreCheckFirst` |
| A-L1 | `CoreTests.testOldHistoryWithoutAFileIDIsNotPutBackBlindly` |
| A-L2 | `AuditAppTests.testFinderTrashFallbackFindsWhereItWent`, `AuditTests.testRefusedPutBackPointsToFindersPutBack` |
| A-L3 | `AuditTests.testSomethingSwappedInDuringTheMoveIsPutBack` |
| A-L4 | `AuditTests.testKeepOneOfEachIsForExactCopiesOnly` |
| A-L5 | `AuditTests.testClonesOfTheKeptCopyFreeNothing`, `testHardLinksCountOnceInAFolder`, `testSimilarImagesSkipHardLinks`; `AuditAppTests.testSpaceBackMentionsSnapshots` |
| A-L6 | `RulesTests.testMailBlurbNamesPOPAccounts`, `AuditAppTests.testMailIntroNamesPOPAccounts` |
| A-L7 | `AuditAppTests.testTrashPromiseNamesAutomaticEmptying` |
| B-L1 | `AuditAppTests.testSnapshotConfirmGivesTheCount` |
| B-L2 | `AuditAppTests.testRebuildsAskFirst` |
| B-L3 | `AuditAppTests.testCancelIsOnlyAFailedRun` |
| B-L4 | `AuditAppTests.testFailedSnapshotListingIsNotNone` |
| B-L5 | `AuditAppTests.testOneMaintenanceTaskAtATime` |
| B-L6 | `AuditAppTests.testEmptyTrashDoesntWaitOrMisreport` |
| B-L7 | `RulesTests.testFormHistorySaysWhatElseGoes` |
| B-L8 | `AuditAppTests.testTipsWarnBeforeAPermanentCommand` |
| B-L9 | `AuditTests.testPermissionsReadEscapesThePathAndSeesTheJournal` |
| B-L10 | `AuditAppTests.testReturnDoesntQuitAnApp`, `MonitorMathTests.testProcessNamesCantFakeRows` |
| App name matching | `CoreTests.testLongAppNamesMatchOnlyAtWordStart` |
| Second clean | `AuditAppTests.testCleanIsMarkedRunningBeforeItsFirstWait` |
| File number before the move | `AuditTests.testFileIDIsKeptWhenTheTrashCantBeRead` |
| Every copy picked | `SelectionTests.testCleanRefusesWhenEveryCopyIsPicked` |

## Checked and found sound

- **Consent.** Nothing moves without a click on Clean up and the confirm sheet. Opening a screen only reads. ⌘R and Return only scan. A double click on "Move to Trash" can't start two cleans.
- **Nothing is deleted.** There is no `removeItem` or `unlink` in the sources. Everything goes to the Trash through macOS's file APIs. The only permanent actions (Empty Trash, local snapshots, unavailable simulators) each have their own confirm that says it can't be undone; Return doesn't trigger them (checked on macOS 27).
- **PathGuard runs on every move**, on the same resolved path that's then moved. Symlinked parents, `..`, trailing slashes, letter case and Unicode forms are refused or normalised.
- **One root outside home (phase 11, agreed 2026-12-08):** what's inside your own `/private/tmp/claude-<uid>`, never the folder itself, and only while it's a real folder you own that others can't write to, checked on every move and Put back, on the path as written and on the folder it really goes through (`TempFolderGuardTests`, opt-in `CaseSensitiveTempTests`).
- **Put back** never overwrites, only moves items sitting directly in a Trash folder, checks the destination against the guard, and checks the item's file ID.
- **Processes.** Absolute executable paths, fixed arguments, a replaced environment, success judged by exit status. Admin tasks are a closed list with no outside text in them, and macOS shows its own password dialog.
- **Privacy** never touches bookmarks, saved passwords, Firefox `places.sqlite` or Keychains (tested). All privacy items are "Check first" and go through the normal Trash and History path.
- **Permissions** reads the privacy database read-only (tested: the file's bytes don't change).
- **Login Items** only lists; only your own `~/Library/LaunchAgents` items can be picked, and they go to the Trash.

- **The built app, end to end**, on a fake home without Full Disk Access: scan, confirm, Move to Trash (11 items, each with its file ID in History), Put back (all 11 back where they were). Rebuilding Spotlight asks first and Cancel runs nothing. After the follow-up fixes, a Firefox cookies database with its `-wal` and `-shm` files: Privacy lists only the database, all three move together, and Put back returns all three.

## Root helper (phase 35, 2026-12-18)

Dustbunny can register a helper that runs as root (`SMAppService.daemon`, approved once in Login Items). It's how
protected items move without a password, so it's held to these rules, each with tests in `HelperTests` and
`MonitorTests` (listed in [PHASE-35-ROOT-HELPER.md](PHASE-35-ROOT-HELPER.md)):

- **Who may talk to it.** The XPC listener takes only clients that meet a code requirement: Dustbunny's bundle ID,
  signed with a Developer ID by the same team. The caller's user ID comes from the connection, never the message, and
  only members of the admin group are served (the approval covers the whole Mac).
- **What it does.** A closed list: report its version, move an item to the caller's Trash, put one back, and run three
  fixed Maintenance tasks as program and argument arrays with a fixed environment. Snapshots stay with the password
  dialog because they can't be undone (Q2 A).
- **How it moves.** Everything is opened with `O_NOFOLLOW_ANY` and checked through the handles: owned by root,
  inside the guard (an Applications folder holds only whole apps), not Dustbunny, not locked or system-protected,
  the file number the app saw, and the caller's Trash on the same volume. The move is `renameatx_np` with
  `RENAME_EXCL` relative to the opened folders, then the result is checked again; an item swapped mid-move is put
  back and reported. Put back checks the same and never replaces what's there.
- **Downgrades.** A version ratchet in a root-only file makes an older helper refuse everything once a newer one ran
  (Q9 A).
- **A swapped helper.** macOS's launch constraint refuses to run a helper that isn't the one in the signed app, and
  takes the approval back (checked by hand, Q10). The card then guides a fresh install.
- **History is only a hint.** Any program of the person's can edit `history.json`, so Put back checks owner, file
  number, guard and a free place again. An edited record can still send a root-owned item in the Trash to another
  allowed place: no new right, since the person could do that with the password.
- **The person's own Applications folder is never followed** (security review, 2026-12-18). The helper took
  `realpath` of `~/Applications`, which the person owns: a link there to a folder only the system account can
  change made that folder an Applications folder, so the helper would move root-owned apps out of it and, with a
  race on the person's own Trash during Put back, could leave the person's item in it. That's root without the
  password. Now `~/Applications` counts only when it opens as a real folder with no link on the way and macOS spells
  it exactly `home/Applications`. Test: `HelperServiceTests.testALinkedOwnApplicationsFolderIsLeftOut` (fails
  without the fix). Put back also checked the Trash item by path before renaming it, so a swap in the person's own
  Trash could put another item at the destination. Now the item first goes into a folder only the helper can change,
  is checked there, and only then moves to its place (Q14 A). Tests:
  `PutBackPolicyTests.testASwappedItemNeverReachesThePlace`, `testAnOpenHoldingFolderIsRefused`.
- **Its own logs.** Every request is logged with its operation, the caller's user ID and the result.
- **Incident, 2026-12-18:** during step 5 a mutation check reached macOS's real admin password dialog through a test
  that hadn't stubbed it; with the password typed, Flush DNS, a Spotlight rebuild and `purge` ran on the
  maintainer's Mac. `MaintenanceView.runAdmin` now has no default way, so every test passes a stub.

## The permission switches and their guide (phase 38)

Read through on 2026-12-22 by the same agent that wrote it (no independent reviewer); no finding. What it touches:

- It opens only fixed System Settings pages, and never changes a privacy permission: macOS doesn't let an app, and the
  switch moves only when macOS says so. It registers or unregisters only Dustbunny's own login item.
- Checking whether Finder may be asked never makes macOS ask the person; only turning that switch on does.
- The guide reads the position and size of System Settings' window (`CGWindowListCopyWindowInfo`), not its title or
  content. An app with no permissions gets those too, so no new permission or entitlement. Checked with a throwaway app.
- It listens for macOS's undocumented "a permission changed" signal while it's open. The signal says neither which app
  nor which permission, and only makes the guide read the switches again and close.
- The icon it offers to drag is Dustbunny's own app, never as a move.
- "Quit and reopen" is the updater's own reopening, and is off during a clean.

## Duplicates: an edited copy that stays (phase 14, 2026-12-22)

The check from H2 hashed as many bytes as removing the group's first file frees. For an APFS clone that is 0, and Finder's Duplicate makes clones named "x copy", which sort before "x". With 0 bytes compared, every copy matched, so a copy that stays and was edited after the scan passed as unchanged. The picked copies went to the Trash, so Put back could still return them. The check now hashes the file's whole size (`CopyInfo.size`). Test: `CopyGroupTests.testAnEditedKeptCopyIsNoticedWhenTheFirstCopyIsAClone`.

The "Keep one" menu only changes what is picked; both checks before cleaning go by the picks, whichever rule made them. Similar Images still has no button that picks in every group (A-L4).

## Settings files of test runs (phase 15, 2026-12-22)

The maintainer agreed to loosen `PathGuard` for one kind of file in `Library/Preferences`. It may go only when all of this holds, on the resolved path:

- it's directly in `Library/Preferences`, not in `ByHost` or another folder below;
- it's a regular file, not a folder or a link;
- its name is a name without a dot, then a whole random ID (UUID version 4), then `.plist`. Apps name their settings after their bundle ID, which has dots, so `com.example.app.<ID>.plist` stays.

The guard can't tell a test's file from an app's file with the same kind of name. The rule narrows it further (at least 3 files with one name, unchanged for a day, no installed app with that name), and the finds are "Check first", never picked. A file with such a name that is big enough for the Space Map to list can also be picked there by hand.

The root helper uses the same guard, so the exception would have let it put a root-owned item from the Trash into `Library/Preferences` under such a name. A security review of the change found no way to gain anything from that, but the helper never needs it: its guard has no exception (`PutBackPolicyTests.testTheHelperNeverTouchesSettings`).

One row can stand for tens of thousands of files. Each is checked and moved on its own, and has its own line in History. Saving History after every move would take hours there, so once a save takes over 10 ms it's done less often, using about a tenth of the time. A quit or crash in between can leave the last few seconds' items in the Trash without a line in History; Finder's own Put Back is then the way back.

## The scheduled scan (phase 26, 2026-12-23)

It scans with nobody there, so without Full Disk Access it must not open a place macOS asks about. It only reads, keeps a date and a flag, and its note has sizes only: no name or path. It adds no network code, `Process` call, permission or background item. Found and fixed, each with a test in `ScheduledScanTests` that fails without the fix:

- **A tool's folder linked into Documents, a cloud folder or another drive was followed** (`~/.nvm` to dotfiles). Such rules are left out (`ScheduledScan.quietRules`). Tests: `testQuietScanFollowsNoLinkIntoAGuardedFolder`, `testQuietRulesLeaveOutOnlyWhatALinkLeadsAway`.
- **The file naming the Node version in use was read wherever it led** (`.nvm/alias/default`, and the files it names). Test: `testQuietRulesFollowTheFileNamingTheVersionInUse`.
- **Only `/Volumes` counted as another drive.** One mounted elsewhere, inside a project folder or a tool's folder, was walked. macOS's list of mounted drives counts now. Test: `testOtherDrivesAreLeftOutWhereverTheyAre`.
- **FaceTime's folder and `Library/Cookies`** were looked in without Full Disk Access, by every scan. FaceTime's is now left alone always, Cookies without it. Test: `RulesSafetyTests.testAppDataMacOSAsksAboutIsLeftOut`.

The tests prove what is opened, not when macOS asks: that is a check by hand, listed in the phase's plan.

## "Uninstall with Dustbunny" in Finder (phase 29, 2026-12-23)

A macOS service, and the first way into Dustbunny from outside: any program on the Mac can send the request, with anything in it, as often as it likes. Reviewed by two readers, one of them independent.

**The boundary.** A request can open the Uninstaller and tick apps the Uninstaller lists itself. It can't confirm, move, quit or untick anything, and can't add to a confirm that's open or a clean under way (`testNothingIsPickedWhileBusy`; what the confirm shows is frozen when it opens). A location in it is only compared with the apps found: outside the Applications folders by its text alone (`testLocationsOutsideAreNeverLookedAt`), a file number without turning it into a path (`testAFileNumberIsComparedNotLookedUp`). Nothing in it is shown, stored or logged. No permission, entitlement, network code or `Process` call came with it.

Found and fixed, each with a test in `FinderServiceTests` that fails without the fix:

- **Another app's container was read without Full Disk Access.** Picking an app asks the guard about its files, and the guard looks for a media library inside each folder. macOS can ask about that in Dustbunny's name, now without a click in Dustbunny. Without Full Disk Access a container is listed without that look; the move still checks it, and `PathGuard` is as strict as before there (`PathGuard.check(_:lookingInside:)`). By hand it was the same before this phase. Tests: `testARequestReadsNoContainerWithoutFullDiskAccess` (up to the move), `testWithFullDiskAccessAContainerIsLookedIn`, and for the moves `testAFolderListedWithoutALookIsLookedInAtTheMove` (AuditTests) and `testAnAppThatHoldsAMediaLibraryStays` (SafeMoveTests, the root helper).
- **Your contacts were measured for an app named AddressBook**, and other folders macOS asks about (`SpaceMapScanner.asksFirst`) for an app with their name. Left alone now without Full Disk Access. Older than this phase too. Test: `testFoldersMacOSAsksAboutAreNotReadForAnAppNamedLikeThem`.
- **A linked `~/Applications` was looked through**, into Documents or a drive that may no longer answer. The Uninstaller lists nothing there, and a request doesn't look there now. Test: `testALinkedApplicationsFolderIsNotFollowed`.
- **A network drive could be looked at.** Picking asks whether macOS knows another copy of the app, and looked at each one, also on a drive that may no longer answer. A copy on a network drive now counts without a look. Test: `testACopyOnANetworkDriveCountsWithoutALook`.
- **A request could stop Dustbunny.** A program can promise the pasteboard's data and never hand it over; tried with two small programs, the reader waited until it was stopped. Reading now gets one second, and after a late one nothing is read for 30; the window says so. Tests: `testARequestThatHoldsItsDataBackDoesNotStopDustbunny`, `testAfterALateOneNothingIsReadForAWhile`, `testAFinishedReadDoesNotHideAStuckOne`, `testALateRequestIsSaid`.
- **Requests in a loop piled up work.** They're answered together now. Test: `testAFloodOfRequestsIsAnsweredTogether`.
- **The screen said "The app you chose in Finder is picked. Press Clean up next"**, also for an app another program sent. It now says that the app is picked for “Uninstall with Dustbunny” and to untick it if you didn't ask. The busy sentence over a confirm said to finish that first; it now says that nothing was added. Tests: `testTheScreenSaysWhatWasChosenInFinder`, `testEachRefusalHasItsSentence`.
- **In a long confirm the app could be below the fold**, after a scan's finds. Apps are listed first now. Test: `testTheConfirmListsAppsFirst`.
- **A second request could tick again what the person had just unticked.** Test: `testASecondRequestDoesNotUndoAnUntick`.

Accepted:

- A program can tick a listed app, and right before the person presses Clean up. The confirm then shows it at the top, marked "Check first", and nothing moves without that.
- A program can bring Dustbunny to the front over and over, also with a confirm open whose Return key means Move to Trash. It can do that without this service, by opening the app, and only what that confirm lists can go.
- While a program keeps a promise open, Finder's own requests only open the window and get a sentence.
- A program that can write to your own Applications folder can put an app with any name there, and then ask for it.

Not tried: sending a real request to the running app, and when macOS asks about a container. The tests show what is read.

## Not verified

Updated in phase 23 (2026-12-07). What could be automated now has tests; the rest is checked by hand.

- **Volumes mounted inside the home folder, and volumes Dustbunny can't move things on:** now tested by `VolumeTests` (opt-in: `DUSTBUNNY_VOLUME_TESTS=1 swift test --filter VolumeTests`). Moving and Put back work on a volume inside home, and a read-only volume is reported with nothing moved. Put back also works when the item's original folder on that volume was deleted: fixed 2026-12-07, when this test found it (`testPutBackWhenItsFolderOnAVolumeIsGone`).
- **Volumes without a Trash** (network shares, some external drives): not tested. A read-only volume is a different case.
- **Return on the permanent-action alerts and the Quit dialog on macOS 14 to 26** (checked on macOS 27 only). By hand, on each version, on a Mac or virtual machine where losing local snapshots or unavailable simulators doesn't matter: if the check fails, they are removed for good. In Maintenance, click Run next to "Remove Time Machine local snapshots" (or "Remove unavailable simulators"), and press Return when the alert shows: it must close without removing anything. In the menu bar helper, click Quit next to an app in the top list and press Return: the app must keep running.
- **iCloud Desktop and Documents placeholders during a clean and a Put back.** By hand, with Desktop and Documents in iCloud and "Optimize Mac Storage" on: pick a file that shows the cloud icon in the Space Map, clean it up, then Put back from History. It must go to the Trash without downloading, and come back to the same folder, still in iCloud.
- **Whether Finder's own Put Back works for items Dustbunny moved.** By hand: make a test folder (`mkdir -p ~/Library/Caches/dustbunny-check && echo x > ~/Library/Caches/dustbunny-check/a`), clean it up from the Space Map, then in Finder's Trash right-click it and choose Put Back. It must return to `~/Library/Caches`.
