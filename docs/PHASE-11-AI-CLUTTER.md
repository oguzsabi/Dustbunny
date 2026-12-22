# Phase 11: AI Clutter, Claude folders and other AI tools

Work doc for phase 11 (branch `v2`). Scope is in [ROADMAP.md](ROADMAP.md), phase 11; the paths come from
[CLEANMYMAC-REFERENCE.md](CLEANMYMAC-REFERENCE.md) section 3.2.

## Why this phase now

Phases 21 to 23 and 27 are done. 24 and 25 are checks by hand, and 26 and 29 are proposals waiting for a decision, so
phase 11 was the next one to build.

## Decisions

The maintainer asked for the recommended answer to every open question, without being asked (2026-12-08). Each
choice below is that recommendation.

| # | Question | Decision |
|---|---|---|
| D1 | Loosen `PathGuard` for `/private/tmp/claude-<uid>`? | Yes, for that root only. Only what's inside it moves, never the folder itself. Allowed only while the folder is a real folder (not a link), owned by you, and not writable by group or others. This is checked on every move and Put back, not once at launch, because anyone can create folders in `/private/tmp`. Commit d92aebe. |
| D2 | Pre-pick Claude Code temp files? | No, they are "Check first". Running sessions keep their task output and scratch files there, and the open-app check sees only apps (the Claude app is listed as an owner), not a `claude` process in a terminal. |
| D3 | One finding for the temp folder, or one per item? | One per item, because the folder itself can't move (D1). A project's folder is named after its path, so the title drops your home's part: `-Users-me-www-site` shows as `www-site`. Items under 1 MB are left out. |
| D4 | Put back into the temp folder after macOS has emptied it (on restart)? | Refused. Making the folder again would leave it readable by others. The item stays in the Trash, where you can drag it out. |
| D5 | Where do the Claude app's caches and logs go? | AI Clutter, as "Claude caches" and "Claude logs". They were already found as Safe under System Junk (`app-data-caches`, `logs`), so `Claude` is now skipped there and each path is listed once. They stay Safe. |
| D6 | Which Claude app folders? | Only its Chromium cache folders (`Cache`, `Code Cache`, `GPUCache`, the Dawn caches…) at its top level and inside `Partitions/<name>` (and Chromium profiles, `Default` or `Profile N`, for the browser-profile rule). Its other folders are never walked, whatever they hold: `vm_bundles`, `claude-code-sessions`, `scratch-workspaces`, `local-agent-mode-sessions`. Local Storage, IndexedDB and config files are never offered (tests). |
| D7 | `~/Library/Caches/claude-cli-nodejs`? | AI Clutter, "Claude Code logs" (its MCP server logs). It was Safe under App caches and stays Safe. |
| D8 | Small `~/.claude` files the reference lists (shell snapshots, telemetry, stats cache)? | Left out. Running sessions read their shell snapshots, and together they are a few MB. `~/.claude/projects`, history, file history and settings are never offered (tests). |
| D9 | Old Claude Code versions and leftover Codex installs? | Moved from Developer Junk to AI Clutter, so each AI tool sits in one place. The rule IDs stay the same. In the command line they now show under `--area ai-clutter`. Since phase 12 (2026-12-22): "Check first". |
| D10 | Codex? | Only the two cache folders the reference names: `~/.codex/cache/codex_apps_server_info` and `codex_apps_tools` (Safe). Never `~/.codex/sessions` or `auth.json`. `~/.codex/log` was empty here and is left out. The Codex app's `~/Library/Caches/com.openai.codex` stays under App caches. |
| D11 | Cursor's agent? | `~/.local/share/cursor-agent` is the agent's installed versions, not a cache. Old versions only, keeping the one `~/.local/bin/cursor-agent` (or `agent`) points to and the newest, the same as old Claude Code versions. Safe. Since phase 12 (2026-12-22): "Check first". |
| D12 | opencode? | Only `~/.local/share/opencode/log` (Safe). Its `storage` holds your sessions. |
| D13 | Gemini/Antigravity and the Chrome DevTools MCP profile? | One rule, "Caches of browsers AI tools drive": the Chromium cache folders in `~/.gemini/antigravity-browser-profile` and `~/.cache/chrome-devtools-mcp/chrome-profile`, Safe as in System Junk. Owners are Antigravity and Chrome (and Chrome for Testing), because these tools drive Chrome with that profile: an open Chrome blocks them, which can be more than needed but never too little. The profile's folder name is never used as an owner. `~/.gemini/antigravity` (its brain and history) is never offered. |
| D14 | The Claude app's `~/Library/Caches/com.anthropic.claudefordesktop`? | Stays under App caches (System Junk). Moving it would need a second rule with the same title for 2 MB. |
| D15 | Show a tool's Temp Files, Caches and Logs separately, as the reference app does? | Yes, as separate rules with their own titles ("Claude Code temp files", "Claude caches", "Claude logs"…). No new screen. |
| D17 | Block Claude Code temp files while a terminal runs (a `claude` session there isn't an app macOS lists)? | No. Every terminal would then block them, even with no session running. They stay "Check first" (D2), and the rule's text says to finish running sessions first. |
| D16 | Per-model listing for Ollama and LM Studio with "can this Mac run it"? | Not in this phase. It stays on the reference's gap list. |

## What changed

- `PathGuard(home:applicationFolders:tempFolders:)`, `PathGuard.isOwnPrivateFolder`, `PathGuard.withoutPrivate`.
  `/tmp` and `/private/tmp` match either way, because Foundation drops `/private` from paths that exist and keeps it
  for paths that don't (the folder can appear after Dustbunny starts).
- `Rule.Kind.userTemp(prefix)` and `Rule.Kind.chromiumCaches(roots)`; `Rules.tempFolders(in:)` gives the guard the
  same folder the rule reads; `ScanEnvironment.tempRoot` (a fake one in tests; `CLI.report` takes it too).
- The Application Support cache walk is shared: `Scanner.cacheFolders`. `extensions_crx_cache` added to the cache names.
- New rules: `claude-code-temp`, `claude-code-logs`, `claude-desktop-caches`, `claude-desktop-logs`, `codex-caches`,
  `cursor-agent-versions`, `opencode-logs`, `ai-browser-caches`. Changed: `logs` skips `Claude`, `app-caches` skips
  `claude-cli-nodejs`, `app-data-caches` skips `Claude`, `claude-cli-versions` and `codex-runtime-leftovers` are in
  AI Clutter.

## Tests

- `TempFolderGuardTests` (16 after the unit test pass): what's inside may move; the folder itself never; other folders in the temp folder
  and no temp folder at all are refused; group- or other-writable, a link, someone else's (pure check) are refused;
  both spellings; a folder made after the guard; Put back while it's there and after it's gone; clean and Put back
  through `Cleaner`; letter case; a link in its place spelled in other letters; only folders named `…-<uid>` outside
  home and the Applications folders count as temp folders; folders compared on disk.
- `CaseSensitiveTempTests` (1, opt-in with `DUSTBUNNY_VOLUME_TESTS=1`): on a case-sensitive disk image, a
  `CLAUDE-<uid>` folder next to yours is refused.
- `AIClutterTests` (15 after the unit test pass): temp items Check first with titles, owners and the guard's yes; a temp folder that isn't only
  yours isn't read, and another account's isn't either; guard and rule use one folder; the Claude app's caches only
  under the new rule, Safe or Check first as above, `vm_bundles` never; Claude's logs and Claude Code's logs listed
  once; no path twice in Smart Scan areas; AI browser profiles give only caches, with owners Chrome doesn't match; a
  profile folder that is a link isn't read; Cursor Agent keeps linked and newest; Codex sessions and opencode storage
  stay.
- `FakeHome`: a fake temp folder, an example for every new rule (so `testEveryRuleFindsItsExample` and
  `testEveryFindIsSomethingTheGuardAllows` cover them), and AI tools' private files in `privateFiles`.
- `RulesSafetyTests.safeRules`: the seven new Safe rules.
- `CLITests.testScanReadsOnlyAndMatchesTheApp` caught `CLI.report` reading the real `/private/tmp` in a test; it now
  takes the temp root.

Proven by breaking the code: the ownership check (4 failures), `withoutPrivate` (the late folder and spelling tests),
`Claude` not skipped in app data, `Library/Logs/Claude` and `claude-cli-nodejs` not skipped, the temp folder read
without its ownership check, folder names as owner hints. Two can't fail in a test: a link in place of a profile
folder (Foundation doesn't list through one, so the extra check was removed and the test pins that) and a link
inside the temp folder (a link is under the 1 MB floor; the skip stays, as in every other rule).

## On this Mac (read-only scan, 2026-12-08)

Claude Code temp 1.1 GB (mostly the Claude app's scratch folder `s`), Claude caches 2.7 GB, Claude logs 67 MB,
Claude Code logs 29 MB, opencode logs 42 MB. All Claude items show as locked while the Claude app is open. No path is
listed twice.

## Checks only the maintainer can do

- In the app, AI Clutter shows the new groups, and Developer Junk no longer has old Claude Code versions.
- With the Claude app closed and no Claude Code session running: clean one old Claude Code temp item, then Put back
  from History.

## Review (2026-12-08)

An independent reviewer read the guard commit and the rules diff for correctness and safety. It found nothing high and
five medium items, all fixed, each with a test that fails without the fix:

1. **A link named `claude-<uid>` in `/private/tmp`, made by someone else before your folder exists** (after a
   restart). The guard resolved the link first, so a path through it looked like a path in home and skipped the
   temp-folder check. The scanner never offered such paths (it reads only your own private folder), but the guard now
   checks the folder from the path as written, before resolving links (`check` and `checkDestination`). Test:
   `TempFolderGuardTests.testAFolderThatIsALinkIsRefused`, now with the link pointing into home.
2. **That test passed without the check** (its target was outside home). Fixed as above.
3. **`logs` skipped every `Library/Logs/Claude…` folder** (prefix match), so a `ClaudeHelper` folder was found by no
   rule. Now an exact name (`Rule.skipNames`). Test: `AIClutterTests.testClaudeLogsAreListedOnce`.
4. **`app-caches` skipped `claude-cli-nodejs…` the same way.** Same fix and test.
5. **The browser profiles AI tools drive weren't blocked by an open Chrome.** Chrome is now an owner (D13). Test:
   `AIClutterTests.testBrowserProfilesOfAIToolsGiveOnlyTheirCaches`.

Its question about terminals is D17.

A second pass (an advisor reading the whole session) found three more, fixed with tests that fail without them:

6. **The Claude walk went into every folder of the Claude app**, so a cache-named folder inside sessions, workspaces
   or a VM folder not shaped as a package would have been offered Safe and picked. Now only Chromium's partitions and
   profiles are walked (D6). Test: `AIClutterTests.testClaudesCachesAreAIClutterAndItsDataStays`.
7. **Claude Code's logs lost their lock.** Under App caches the folder's own name (`claude-cli-nodejs`) matched an open
   Claude app; the new rule had no owners. It now has the Claude app as owner, and opencode's logs have opencode.
   Test: `AIClutterTests.testClaudeLogsAreListedOnce` checks that an open Claude locks every Claude find.
8. **The temp-folder match was case-sensitive** while the rest of the guard isn't. Test:
   `TempFolderGuardTests.testALinkSpelledInOtherLettersIsRefused` (a link named `CLAUDE-<uid>` into home).

A second independent reviewer read the final guard code. Nothing high; two medium items, fixed:

9. **On a case-sensitive disk, `CLAUDE-<uid>` next to your `claude-<uid>` passed as your folder**, because the name
   matches in any letter case and ownership was checked on your folder only. The guard now checks that the path goes
   through the temp folder itself (device and file number). Test: `CaseSensitiveTempTests` (opt-in, a case-sensitive
   disk image), which fails without the check. The letter-case tests skip themselves on a case-sensitive disk.
10. **Any folder could be given as a temp folder.** Only folders named for this account (`…-<uid>`) outside home and
    the Applications folders now count, judged by the path as written: resolving it would let a link in its place drop
    it from the list (found while fixing this, by `testAFolderThatIsALinkIsRefused`). Test:
    `TempFolderGuardTests.testOnlyAFolderNamedForYouOutsideHomeIsATempFolder`.

Its question (does Clean up move the path the guard checked?) was answered: `Cleaner` moves the URL `check` returns.

Also added: `AuditAppTests.testTheAppsGuardKnowsTheClaudeCodeTempFolder`, which fails if the app stops giving the guard
the temp folder (temp finds would then be refused at Clean up).

Not run in this session: the `/deep-test`, `/code-review`, `/simplify` and `/security-review` commands. The reviews
above covered the same diff for bugs and safety.

## Unit test pass (deep-test, 2026-12-08)

**Verdict:** proven. Six bugs fixed, each with a test that fails without the fix; nothing open.

### Scope
- Target: 74806ca..79ae5c6 plus this pass's changes. Units: 9 (below). Reference: decisions D1–D17 above.
- Baseline: full suite green before the pass (178 core, 4 skipped; 59 monitor).
- Independent edge-case pass: an agent given only the scope and the edge-case list. 7 cases kept (E7–E12 and the test
  setup), 4 already decided or by design, 1 wrong (below).

### Change model
| Unit | Purpose | Inputs and sources | Invariants | Callers / modes |
|---|---|---|---|---|
| `PathGuard.init` temp filter | D1 | `Rules.tempFolders()` (app), tests | only `…-<uid>` outside home and the Applications folders, judged as written | `AppModel`, every test guard |
| `PathGuard.checkTempSpelling` | D1 | finding URLs, History paths | a path written inside a temp folder needs that folder to be yours | `check`, `checkDestination` |
| `PathGuard.verdict` temp branch | D1, D4 | resolved path | inside, not the folder; own private folder; the same folder on disk | Clean up, Put back |
| `Scanner.userTemp` | D2, D3 | `/private/tmp/claude-<uid>` listing | reads only your private folder; rule owners only; ≥ 1 MB | Smart Scan, AI Clutter, command line |
| `Scanner.cacheFolders` | D5, D6, D13 | Application Support, Claude's folder, browser profiles | in app data: unchanged except `Claude` skipped; elsewhere only partitions and profiles walked | `app-data-caches`, `claude-desktop-caches`, `ai-browser-caches` |
| `Scanner.isChromiumProfilePath` | D6 | folder names | `Partitions/<x>`, `Default`, `Profile N`, Guest and System profiles | `cacheFolders` |
| `Scanner.children` skipNames | D5, D7 | Library/Logs, Library/Caches | exact names only | `logs`, `app-caches` |
| `Rules.tempFolders`, `userTempFolder` | D1 | `getuid()`, temp root | guard and rule use one folder | `AppModel`, `Scanner` |
| `CLI.report` `tempRoot` | — | tests | tests never read the real `/private/tmp` | `dustbunny scan`, CLITests |

### Edge cases
| # | Case | Real path that produces it | Test | Result |
|---|---|---|---|---|
| E1 | Put back into folders inside the temp folder that are gone, path spelled with `/private` | Foundation keeps `/private` on a path whose folders don't exist; a damaged or older History | `TempFolderGuardTests.testPutBackIntoFoldersThatAreGoneSpelledWithPrivate` | **bug fixed** |
| E2 | No temp folder yet (after a restart, before Claude Code runs) | macOS empties `/private/tmp` on restart | `AIClutterTests.testNoTempFolderMeansNoFinds` | pass |
| E3 | Caches in another Chromium profile (`Profile 1`) and at the profile's own top level (`GrShaderCache`) | a second Chrome profile; Chromium's shader cache | `testBrowserProfilesOfAIToolsGiveOnlyTheirCaches` | pass |
| E4 | A `Cache` folder inside an extension's files in a profile | extensions ship their own folders | same test | pass (not offered) |
| E5 | `extensions_crx_cache` in any Chromium app (new name in the shared walk) | Chrome keeps extension downloads there | `testExtensionDownloadCachesAreCaches` | pass |
| E6 | Temp folder gone during Put back; temp folder replaced by a link; another account's folder; another letter case | see TempFolderGuardTests | earlier tests | pass |
| E7 | An item gone with its temp folder by Clean up | macOS empties `/private/tmp` on restart between scan and clean | `AIClutterTests.testATempItemGoneWithItsFolderIsAlreadyGone` | **bug fixed**: was "isn't only yours", now "already gone" (the guard asks whether the item exists first) |
| E8 | A home path with `.`, `_` or other characters | Claude Code writes every character but ASCII letters and digits as `-` | `testProjectNamesMatchHomesWithDotsAndUnderscores`, `testClaudeCodeTempListsEachItemToCheckFirst` | **bug fixed**: titles kept the whole encoded path |
| E9 | The row for sessions started in home was titled "Home folder", which reads as your real home | — | same test | **fixed**: "Started in your home folder" |
| E10 | A `claude` logs folder in another letter case | on a case-insensitive disk it's the folder the Claude logs rule reads | `testALowercaseClaudeLogsFolderIsListedOnce` | **bug fixed**: was listed twice; skips ignore letter case |
| E11 | Codex caches under 1 MB | this Mac: 4 KB and 792 KB | `testCodexKeepsItsSessionsAndOpencodeItsStorage` | **bug fixed**: the rule could never show; its floor is 100 KB |
| E12 | Tests reading the real `/private/tmp/claude-<uid>` | `CoreTests` and `RulesTests` built their scan setup without a temp root | (read-only, so nothing failed) | **fixed**: both use a fake temp root |

By design or already decided: Claude Code in a terminal doesn't lock its temp files or logs (D17); `extensions_crx_cache`
is Safe in every Chromium app (a download cache); the area move changes the Developer and AI Clutter totals (D9);
CodexBar, a menu bar app, matches the "Codex" owner and locks the Codex rows (fails safe; the same owners as before).

Wrong: "Claude Code's logs were pre-picked before and are now locked while Claude is open". Under App caches the
folder's own name (`claude-cli-nodejs`) already matched an open Claude app.

Left: the Claude app's scratch folder in the temp folder is titled `s` (its path shows under it); a scratch folder
holding a Photos or Music library is listed but refused at Clean up, as anywhere.

Ruled out: a temp item owned by another account (the folder is yours and private, so only you or root can create items
in it; root-made items fall to `MoveCheck`, as anywhere); a uid that changes while the app runs (it can't).

### Test audit
| Test | Verdict | Mutation check |
|---|---|---|
| TempFolderGuardTests (16) | keep | ownership, spelling, filter, `/private` in the same-folder check, "already gone" first |
| CaseSensitiveTempTests (1, opt-in) | keep | same-folder check |
| AIClutterTests (15) | keep | skips (and their letter case), owners, ownership read, profile walk, crx cache name, project-name encoding, Codex floor |
| CoreTests, RulesTests scan setup | update | fake temp root (E12) |

### Checks
| Check | Command | Result |
|---|---|---|
| Build | `swift build` | no warnings |
| Tests | `swift test` | 184 core (4 skipped: opt-in disk images), 59 monitor, 0 failures |
| Opt-in | `DUSTBUNNY_VOLUME_TESTS=1 swift test --filter CaseSensitiveTempTests` | pass |

### For deep-ui-test
N/A: no web UI. By eye in the app (maintainer): the AI Clutter groups and titles, Developer Junk without Claude
versions.
| RulesSafetyTests (safe set, examples, private files) | keep, extended | earlier phases |
| AuditAppTests wiring test | keep | guard wiring |

## Code review (2026-12-08, `/code-review high --fix`)

Two minor findings, both fixed:

- Put back after a restart said "Dustbunny never touches this: its temporary folder is missing…", though Dustbunny
  moved the item itself. The guard now has its own error (`GuardError.tempFolderNotYours`), which says the folder is
  gone or isn't only yours and to drag the item out of the Trash. Test:
  `TempFolderGuardTests.testPutBackAfterTheFolderIsGoneIsRefused` checks the error and its text.
- AI browser cache rows were titled by folder name ("chrome-profile › Default · GPUCache"). `.chromiumCaches` now
  carries each folder's tool name: "Chrome DevTools MCP › …", "Antigravity › …". Test:
  `AIClutterTests.testBrowserProfilesOfAIToolsGiveOnlyTheirCaches`.

Traced clean: every caller of `check` and `checkDestination` (Clean up, journal companions, Put back, the Space
Map's pick check); the owner hints that moved with each rule; the removed skips and the area move.

## Simplify (2026-12-08, `/simplify`)

Four angles (reuse, simplification, efficiency, altitude). No behaviour change; applied:

- `PathGuard`: one comparison key for temp paths (`tempKey`: no `/private`, lowercased), worked out once per temp
  folder in `init`, and one lookup (`tempFolder(containing:)`) shared by the check on the path as written and the
  check on the resolved path. `check` asks whether the item exists once (`Cleaner.fileID`), not twice. The folder a
  path goes through is a string prefix, not a round trip through path components.
- `Rule.skipNames` is stored lowercased and looked up in the set; the cache walk reuses the folder listing it already
  has for the Chromium-marker test instead of listing the folder again for each cache.
- `ScanEnvironment.live` takes `tempRoot`, so the CLI builds its scan environment in one expression.
- `Rules.userTempFolder` lost a `uid` parameter nobody passed.
- Tests: one refusal helper instead of two; the Claude Code temp test uses `Scanner.claudeProjectName` (pinned by its
  own test); `testPutBackWhileTheFolderIsThere` removed (the spelled-with-`/private` Put back test covers it).

Mutation check after the refactor, each restored: the check on the path as written off (3 failures), the
through-folder keeping `/private` (1), the key not lowercased (1), the same-folder check off (caught by the opt-in
`CaseSensitiveTempTests`, 2 failures; a case-insensitive disk can't hold the twin folder).

Skipped, with reason:

- Building `userTemp` on `children` (titles, owner hints and the cache-with-your-work notes all differ; the closure
  flags would cost more than the short loop).
- A shared dev+inode helper with Duplicates and SimilarImages, and `FakeHome.link(in:)`: outside this change.
- Replacing `skipNames` and `appDataSkip` with a general "another rule lists it" pass in `Scanner.scan`: a bigger
  change to every rule's results; worth its own phase if more rules overlap.
- Splitting the `isAppData` flag of the cache walk, and gathering the temp-folder ideas into one type: two call
  sites, acceptable as is.
- One `lstat` of the temp folder for owner, mode and identity (three now): named helpers read better, and the cost is
  tiny next to a move.

Checks: `swift build` no warnings; `swift test` 183 core (4 skipped) and 59 monitor, 0 failures; opt-in
`CaseSensitiveTempTests` passes.

## Security review (2026-12-08, `/security-review`)

No findings. Checked against another account on the same Mac, which can make anything in `/private/tmp`:

- A link named `claude-<uid>` (or `CLAUDE-<uid>`) into home: the scan finds nothing (`lstat` sees a link), and Clean
  up and Put back refuse it on the path as written, before links are resolved.
- A folder of theirs, or one others can write to, made before yours: refused on owner and mode, at scan and at move.
- A twin folder in other letters on a case-sensitive disk: the folder a path goes through must be the temp folder
  itself (device and file number); lowercasing can't shift where that folder ends, and a mismatch refuses.
- `..` and `/private` spellings: removed or matched before any check.
- A swap between the check and the move: once the folder is yours and only you can write to it, no one else can
  change what's inside, or rename or replace it (`/private/tmp` is sticky).
- Put back after a restart into a folder someone else made: refused before any folder is made or anything moves.
- Every protected-folder check still runs on the resolved path; the temp folder only stands in for "inside home".
- The new pre-picked rules point only at caches and logs in home, and the Claude walk never enters its sessions,
  agent sessions, VM or shadow-git folders. Claude Code temp files stay Check first.

## Resume here

Built, tested, reviewed, simplified and security-reviewed. Committed on `v2`, not pushed and not released. Next: the maintainer's checks above.
