# Validation - 1.7.0

## 1.7.0 private preview 2 (November 28, 2026)

Windows 11 Pro 26300, Windows PowerShell 5.1. Branch `claude/release-1-7-0-preview2-37ad9a`, cut from `main` at `3c555ea` (PR #39). The version is `1.7.0` with a `Channel` marker of `private preview 2` in `Version.json`; the package is built with `-Label preview2-private` as `C-Drive-Space-Analyzer-v1.7.0-preview2-private.zip`, for the GitHub prerelease `v1.7.0-preview.2`. v1.6.1 remains the latest stable release.

- **What this preview changes compared with `main`:** only the `Channel` value and documentation (release notes, roadmap and its overview, README and the status markers in DAILY-STORAGE). No code or behaviour change. Settings and history formats are untouched, so a 1.6.1 or preview 1 data folder is used as is.
- **What it contains since preview 1:** Scan-to-action increments 1–3 (PRs #30, #35, #38), increment 4, slice 1 (PR #39, `safety-review`), the Today reset after Safe Cleanup (PR #37) and the Top growing locations fixes (PRs #32, #33). Each was verified in its own PR; the sections below record that evidence.
- **Checks for this preview:** the parse check, every CI fixture script, Test-ReleaseConsistency, `-CleanupSelfTest`, `-ProgressSelfTest`, the Quick scan benchmark, Test-BuildRelease and the package build, plus `-TodayScanSelfTest`, `-TodayTrendSelfTest`, `-TodayGrowthSelfTest` and `-FindingsAppStorageSelfTest`, each with an isolated `CDSA_DATA_ROOT` or a disposable fixture. They run on the final commit of the release PR, which includes this file, so the commit, results, ZIP SHA-256 and file-list check are recorded in the PR description (a file cannot contain the hash of the commit that includes it).
- **Not checked:** 150% display scaling, a clean Windows VM, real third-party apps holding files during Safe Cleanup (OneDrive, browsers, sync clients), the packaged app on a real C: with a long real history, and the `-VerifyRecycle`, `-VerifyRemoval` and `Test-QuietSchedule` local-only checks.

## Scan-to-action increment 4, slice 1: apps using the files Safe Cleanup left in place (implemented 2026-11-27; on `main` once its PR is merged; not in any release or preview yet)

Windows 11 Pro 26300, Windows PowerShell 5.1 (x64). Branch `claude/s2a-inc4-inuse-results-dc9f24` from `main` at `fa8cb15` (PR #38). Code checks first ran on commit `db214ec`; after the tester's findings on PR #39 they ran again on `92545c0` and the test-only fix after it (see the last bullets). Every UI run used an isolated `CDSA_DATA_ROOT`, and every fixture lived in a disposable folder under `%TEMP%`.

- **What changed (Safe Cleanup results card only; deletion, allow-list, audit and totals unchanged):** after a run's result is shown, a read-only background process (`SafeCleanup-Worker.ps1 -Mode InUseCheck`, `Modules/InUseCheck.psm1`) re-validates the files the run recorded as in use and asks Windows Restart Manager about each one in its own session (50 files, 5 s; the app stops it after 30 s; the process ends itself after 45 s). A new "Apps using the files left in place" panel names each app, with a count and size of checked files and one step, or says plainly that Windows did not identify it, that coverage was partial, or that the check is unavailable. New contract: `InUse-Check.json` (`SchemaVersion` 1) in the run's report folder; `Result.json` is unchanged.
- **Fixture test: Test-InUseCheck, 75 checks (new; 58, then 64, before the PR #39 findings).** Pure view model: supported attribution, Windows service, critical process, unknown kind and unnamed holder (no close step), File Explorer, none reported, access denied and other errors, partial by file cap ("Checked 50 of 312"), partial by time ("Check stopped after 5 seconds"), only recorded examples, unavailable (timeout, missing, newer schema), a batch-only result that must not be counted per file, overlap between different apps, two processes of one app. Re-validation: outside the location, behind a junction, gone, not an approved root, the access-denied sample not checked, a literal `%USERNAME%.tmp` not expanded. **Real Restart Manager:** two helper `powershell.exe` processes each hold a different disposable file with `FileShare.None`; each file is attributed to its own helper by PID, and a file nobody holds gets no attribution. A two-file batch query lists both helpers without saying which holds which. File cap and time budget with real queries. Worker mode end to end, read-only (fixture files and helpers unchanged, no audit record), runs while the cleanup lock is held. Only the query functions are bound. Helpers are stopped in `finally`.
- **UI self-test: `-CleanupSelfTest`, 83 checks (was 60).** The real check of the run names the self-test process holding the in-use file (PID match); totals and reasons unchanged; re-showing the same run keeps the check; canned unknown and partial results through the same worker; a 3-second timeout and a failed lookup show "App check unavailable" with Review again still enabled; Review again stops a running check and still asks for confirmation of exactly the 2 files left; a run with no in-use files shows no panel. Screenshots: `Cleanup-InUse-Checking.png`, `-Attributed`, `-Unknown`, `-Partial`, `-Timeout`, `-Failed`.
- **Other checks on `db214ec`, all passed:** the parse check; Test-Maintenance (37), Test-ProgramReview (31), Test-Worker (12), Test-StorageCompanion (38), Test-CompanionWorker (10), Test-ReportsAndRetention (23), Test-SafeCleanup (94, 1 symbolic-link case skipped without administrator rights, as before), Test-SafeCleanupWorker (29), Test-SafeCleanupFastMode (34, 1 skipped as before), Test-CleanupResultsView (59), Test-ScanResultsView (170), Test-FreeSpaceTrend (61), Test-TopGrowers (105), Test-GrowthAttribution (54), Test-FindingsAppStorage (43), Test-AppData (55), Test-MigrationRetention (50), Test-ReleaseConsistency (12); `-ProgressSelfTest` (22), `-TodayScanSelfTest` (312). `-CleanupSelfTest` (73) also passed from the extracted release ZIP.
- **Tester findings on PR #39, both fixed:**
  1. *Re-validation timing.* The comments said each path was re-validated "immediately before its query", but all candidates were validated first and queried later. Fixed in code (option a): the same per-file checks (approved root, inside it, `Test-NoReparseAncestor`, no link in the chain, not a reparse point, still exists) now run again just before each file's own query, and a file that fails is excluded and not queried. New fixture: after selection, one file is deleted and another file's folder is replaced by a junction to an outside folder holding a same-named file. Only the unchanged file is queried; the others are counted as "not checked" (Gone, Link), and the outside file is untouched. Comments, SAFETY-MODEL and ROADMAP now describe the two checks.
  2. *Self-test replay mismatch.* The replayed Unknown and Partial panels said "Checked 3 of 3" and "50 of 312" under a card whose run recorded 1 in-use file. The replays now describe this run (1 recorded in-use file, 2 samples, 2 failures): Unknown is "Checked 1 of 1" and Partial is "Checked 0 of 1… Check stopped after 5 seconds; 1 file not checked". A new assertion checks the panel's checked and total counts against the card's in-use totals in every replayed state. Wider cases ("50 of 312") stay in Test-InUseCheck.
  - *Test stability:* the time-budget assertion expected exactly 2 of 3 files within 1 s. With the extra re-check it checked 1 once under load, so it now asserts that the check stops early and labels every file it did not reach (1 or 2 checked, the rest not checked). It then passed 3 times in a row.
  - *Checks on `92545c0`:* the parse check, Test-SafeCleanup (94, 1 skipped as before), Test-SafeCleanupWorker (29), Test-SafeCleanupFastMode (34, 1 skipped as before), Test-CleanupResultsView (59), Test-ReleaseConsistency (12), `-CleanupSelfTest` (74) passed; Test-InUseCheck failed once on the timing assertion above and passed (64) after the test-only fix. On the final commit the parse check, Test-InUseCheck (64) and Test-ReleaseConsistency (12) passed again, and `-CleanupSelfTest` (74) passed from the rebuilt ZIP.
- **Owner cases on PR #39 (2026-11-28), both fixed with fail-before / pass-after evidence:**
  1. *A stopped lookup was shown as still running.* Steps: a report is open while its app check runs ("Asking Windows…"); the report is dismissed, which stops the check (`Stop-SafeCleanupInUseCheck`); the same report is reopened from Today ("View cleanup results"). Before the fix, the panel still said "Asking Windows…" for ever. Now stopping the check shows what is known: the final result if it was written in time; otherwise the partial results the worker saves after every file (`InUse-Check-Partial.json`), with coverage such as "Checked 1 of 3… The app check was stopped before it finished; 2 files not checked."; otherwise "The app check was stopped before it finished; Windows did not report which apps use these files." The same applies to a timeout (with the reason) and to a worker that ends without a final result.
     - **Fail before** (`5354166`, tests only): `-CleanupSelfTest` failed after 42 checks with `FAILED: Case 1: the reopened report says the lookup was stopped, not that it is still asking. Panel: Asking Windows which apps are using the files left in place... The results above are complete; this only adds detail.`
     - **Pass after** (`55c5a82`): `-CleanupSelfTest` 83 checks passed. Screenshots `Cleanup-InUse-StoppedReopened.png` (nothing found before the stop) and `Cleanup-InUse-StoppedPartial.png` (the worker was stopped after its first file; its attribution and PID match are kept, with "these results cover only the files it had already checked"). Test-InUseCheck adds view cases (A14) and a worker run stopped after 1 of 3 files whose saved partial result keeps helper 1's attribution and labels 2 files not checked.
  2. *A file disappearing between its existence check and its later checks.* Before the fix, a file deleted after the existence check was reported as a link (the link-chain check fails for a missing file), and one deleted just before the attribute read threw and aborted the whole check. Now either counts as not checked (Gone); any other read failure is Unreadable; the other files continue. The fixture uses a test-only hook between the checks (`-RecheckHook`, never set by the app).
     - **Fail before** (`5354166`): Test-InUseCheck failed with `FAILED: C/vanish: a file disappearing mid-check does not abort the whole check (error: Exception calling "GetAttributes" with "1" argument(s): "Could not find file …")`.
     - **Pass after** (`55c5a82`): Test-InUseCheck 75 checks passed: both vanished files are Gone, the third is still queried (1 of 3), and nothing is thrown.
  - Cleanup totals are unchanged in both cases: the self-test checks the card's totals after each reopen.
- **Fresh-context AI review:** 10 findings, no blockers; all resolved (wording for critical, unknown-kind and unnamed holders; overlap only between different apps; re-showing a run keeps its check; no environment expansion of recorded paths; a self-deadline; a unique check folder; documented that Restart Manager opens the path itself). It is not independent human assurance.
- **Not checked here:** real third-party apps holding files (OneDrive, browsers, sync clients), Windows services holding files, other Windows display languages, x86 PowerShell in the UI (the reviewer checked the struct layout on x86 and x64 outside the UI), and a clean VM.

## Scan-to-action increment 3: Today scan summary block (implemented 2026-11-24; on `main` once its PR is merged; not in any release or preview yet)

Windows 11 Pro 26300, Windows PowerShell 5.1. Branch `claude/s2a-inc3-scan-summary-7259aa` from `main` at `6af172d` (PR #37). Code checks ran on commit `7e14f22`; the tester's time-format fix (below) was checked on its own commit. Every UI run used an isolated `CDSA_DATA_ROOT`, and every fixture lived in a disposable folder under `%TEMP%\cdsa-tests-inc3`.

- **What changed (display only; no scan-behaviour change, no new `Scan-Summary.json` fields):** Today's summary block above the two lists shows a headline, a scope line and a measured line, built only from the scan's own `Scan-Summary.json` (`Get-ScanSummaryView` / `ConvertFrom-ScanSummaryText` in `Modules/ScanResults.psm1`). For example: "Scan complete · Some folders couldn't be read" / "Scope: Standard C: scan · 3 levels deep · folders shown from 100 MB" / "Measured: 24 Nov 2026, 14:32 · 128 folders couldn't be read". Retained results during a new scan, or after it is cancelled or fails, are headed "Showing an earlier scan · …" with their original recorded time and scope. The "N findings in total" and "Sizes do not change until you scan again" sentences were removed from the block.
- **Fixture test: Test-ScanResultsView, 170 checks (was 111; 59 new for the summary block).** All expected strings are hand-written from the spec and the time zone is pinned to UTC. Cases: complete; partial (the owner's example, singular, 1,280); exhaustive; limited target (and Scoped wins over FullDriveTree); offset conversion and midnight; `Z`; missing time (missing, unparsable, numeric, empty, no offset); missing coverage (missing, text, negative, fractional); missing scope fields; malformed file (not JSON, array, number, empty, no or wrong SchemaVersion); extra fields; earlier results for running, cancelled and failed; input left unchanged.
- **UI self-test: `-TodayScanSelfTest`, 312 checks (was 262).** It checks each block against that scan's own record, with the time formatted by the test. States: complete (limited-target fixture); recorded time rewritten to 20 Nov 2026 09:05 UTC; missing record (amber, results kept); malformed record; hand-written standard (owner's example) and exhaustive records; earlier results while running, after cancelling and after failing (status line names the earlier scan by its recorded time); after Safe Cleanup (PR #37: lists and summary hidden, record cleared, no scan starts); the manual scan after cleanup; partial coverage. Screenshots: `Summary-1-Complete.png` … `Summary-8-Partial.png`.
- **Other checks on `7e14f22`, all passed:** the parse check; Test-CleanupResultsView (59), Test-FreeSpaceTrend (61), Test-TopGrowers (105), Test-GrowthAttribution (54), Test-FindingsAppStorage (43), Test-AppData (55), Test-ReportsAndRetention (23), Test-StorageCompanion (38), Test-SafeCleanup (94, 1 symbolic-link case skipped without administrator rights), Test-Maintenance (37), Test-ProgramReview (31), Test-Worker (12), Test-CompanionWorker (10), Test-MigrationRetention (50), Test-SafeCleanupFastMode (34, 1 skipped as before), Test-SafeCleanupWorker (29), Test-ReleaseConsistency (12); `-TodayTrendSelfTest` (65), `-TodayGrowthSelfTest` (272), `-FindingsAppStorageSelfTest` (83), `-CleanupSelfTest` (60), `-SettingsSelfTest` (44; the 200% whole-window check was skipped because this screen is too short), `-ProgressSelfTest` (22).
- **Tester finding on PR #38, fixed:** a valid ISO 8601 `Completed` with an offset but not exactly seven fraction digits (`2026-11-24T14:32:10Z`, `…10+00:00`, `…10.123+00:00`) showed "Measured: time unavailable", because only the exact round-trip form was parsed. Now any time with seconds, 0–7 fraction digits and an explicit offset or `Z` is read; a time without an offset still says "time unavailable". A present but invalid `MinimumSizeMB` (such as 0) now says "reporting threshold unavailable" (missing: "not recorded"). New hand-written cases: `Z` and `+00:00` without a fraction, a 3-digit fraction, `+02:00`, the 7-digit engine form, each in UTC (hand-written text) and in this machine's zone (computed with .NET from the fixed UTC instant), and two times without an offset. **Fail before / pass after:** the new Test-ScanResultsView against the `f360903` module failed at "ISO time (Z, no fraction) is read"; with the fix all 170 checks passed. `-TodayScanSelfTest` (312), the parse check and Test-ReleaseConsistency (12) passed again on the fix commit, and `-TodayScanSelfTest` passed from its extracted ZIP.
- **Not checked here:** a real full C: scan (the UI self-test scans a limited fixture; standard and exhaustive records are hand-written), non-English Windows display languages (the block uses English month names on purpose), high-DPI layouts other than the self-test's, and a clean VM.

## Unreleased: reset Today after Safe Cleanup (issue #36)

- After a Safe Cleanup run produces a report, Today hides its pre-cleanup scan results and shows the latest cleanup outcome with a link to the existing report. The next scan starts only when the user requests it. This also applies when the report records a partial result or no files deleted. Declining confirmation leaves the existing scan results intact.
- **Fail before / pass after:** On `ed8d5b9` with the revised Today UI test, `-TodayScanSelfTest` failed after 191 checks because Today did not clear and hide its pre-cleanup results. With the fix, all 262 checks passed in Windows PowerShell 5.1 with disposable data. The test checks the outcome and date against its fixture, verifies the separate Findings data and cleanup report remain available, returns to Today twice without starting a scan, then verifies fresh sizes after a manual scan of the same fixture. Only the two test files explicitly removed to simulate cleanup were changed.

## Unreleased: Top growing locations, small changes under 0.5 MB worded neutrally (November 23, 2026)

Windows 11 Pro, Windows PowerShell 5.1. Branch `claude/today-small-changes-neutral` from `main` at `c6b8f02` (PR #32). Source: owner decision 2026-11-23 (no linked issue). Every data path used an isolated `CDSA_DATA_ROOT` or a disposable fixture under `%TEMP%\cdsa-tests`.

- **What changed (display and counting of Today's growth card only; no measurement change, nothing written):** growth now means an increase of **524,288 bytes (0.5 MB, 1024-based) or more**, one constant (`$script:GrowthMinBytes`) in `Modules/TopGrowers.psm1`. An increase of 1 to 524,287 bytes is a small change: no row, not counted in "N locations grew", no red; it is listed in exact bytes on a new neutral line ("Small changes under 0.5 MB, not counted as growth: …", up to three, then "and N more"). With only small changes the headline is "No location grew by 0.5 MB or more". Ranking, completeness and skipped rules, the age sentence, Likely app and Open folder are unchanged for real growers. `Format-TrendSize` is unchanged.
- **Fixture tests, all passed:** the parse check, **Test-TopGrowers (105**, was 92: 524,287 and 524,288 bytes alone and side by side, the owner's 1,363-byte case 3 days old, a mixed pair with three growers and four small changes including a tie and "and 1 more", only-small, partial with only a small change, 1 byte, +500 bytes; one symbolic-link case skipped without administrator rights, as before), Test-GrowthAttribution (54), Test-FreeSpaceTrend (61), Test-ReleaseConsistency (12).
- **UI self-test, passed:** **`-TodayGrowthSelfTest` (272**, was 245): the former Stale state is now **MixedStale** (Downloads +2 GB as a red row; OneDrive logs +1,363 bytes on the neutral line, not counted) and a new **SmallOnly** state (the owner's 1,363-byte case and +524,287 bytes, 3 days old: neutral headline and colour, no rows, both changes listed exactly). Every state now also checks the headline colour (red only with growers) and the small-change line. Screenshots: `Today-Growth-MixedStale.png`, `Today-Growth-SmallOnly.png`.
- **Not checked here:** a real C: with real history, and non-English number grouping in the UI (the fixture test pins en-US; the UI follows the current culture, like the existing sizes).

## Unreleased: Top growing locations, honest about old and tiny comparisons (November 23, 2026)

Windows 11 Pro, Windows PowerShell 5.1. Branch `claude/focused-faraday-288720`, rebased onto `main` at `c074b3c` (PR #30). Every data path used an isolated `CDSA_DATA_ROOT` or a disposable fixture under `%TEMP%\cdsa-tests`. Refs #31 (Open folder re-enabled after an operation).

- **What changed (display only; rows, order, bytes, states and counts are unchanged):** when the newer saved check is 24 hours or more old, the period line adds "The newer check is from N days ago. Run Check watched locations for a current comparison." An increase under 1 MB, or one whose two sizes round to the same text, is shown in exact bytes ("+1,363 bytes", "1 byte"); when the two sizes round alike, both exact byte counts are shown too. After any operation releases the lock, Open folder is offered again only for a real folder that is not a link.
- **Fixture tests, all passed:** the parse check (52 files), **Test-TopGrowers (92**, was 71: old pair, under 24 hours, the exact 24-hour boundary, the owner's 1,363-byte case, 2 MB inside one rounded GB, under 1 MB with differing sizes, 1 byte, an MB change with unchanged wording; one symbolic-link case skipped without administrator rights, as before), Test-GrowthAttribution (54), Test-FreeSpaceTrend (61), Test-ReleaseConsistency (12).
- **UI self-tests, all passed:** **`-TodayGrowthSelfTest` (245**, was 209: a Stale state with the age sentence and an exact-bytes row, and an OpenAfterLock phase that calls `Set-ScanningState $true` then `$false`), `-TodayTrendSelfTest` (65). Screenshots: `Today-Growth-Stale.png`, `Today-Growth-OpenAfterLock.png`.
- **Fail before, pass after (Open folder bug):** with only the new `Set-ScanningState` line removed, `-TodayGrowthSelfTest` failed at "After the lock is released the missing folder's Open folder stays not available ... (IsEnabled True)"; with it restored, the same self-test passed.
- **Not checked:** the packaged ZIP, `-CompanionSelfTest` (local-only), a real C: with real history, and non-English number grouping in the UI (the fixture test pins en-US; the UI follows the current culture, like the existing sizes).

## Scan-to-action increment 2: Findings → App storage (merged to `main` in PR #35; not in any release or preview yet)

Windows 11 Pro 26300, Windows PowerShell 5.1. Branch `claude/s2a-inc2-findings-app-storage` from `main` at `5b2e855`. Every UI run used an isolated `CDSA_DATA_ROOT`, and every fixture lived in a disposable folder under `%TEMP%\cdsa-s2a`. Expected values come from each fixture's hand-written manifest, never from the code under test.

- **What changed:** Findings has a **View app storage** button beside the search box, enabled only for a finding whose path matches exactly one program in the newest saved program inventory (Today's *Likely app* rules, `Get-FindingAppTarget` in `Modules/GrowthAttribution.psm1`). It carries the program's inventory id and record, re-checks them on click, and opens Application storage with the app selected and nothing measured.
- **Passed on code commit `a5884b9`:**
  - parse check of every `.ps1` and `.psm1`
  - **Test-FindingsAppStorage: 29 checks (new).** Unique match (id carried), shared/ambiguous (two programs), installation folder, name-only (rejected), unmapped, `...\OneDrive` vs `...\OneDrivebar` and `...\Vendor.Thing_abc` vs `...\Vendor.Thing_abcd`, case and forward slashes, a real junction (never a match), no inventory, unreadable and empty inventory, duplicate id, record without an id, three stale cases (app removed, same name with a new id, a second program claims the folder), the leading-ellipsis path, `Get-GrowthAttribution`'s default output shape unchanged, every fixture file unchanged
  - Test-GrowthAttribution 54, Test-ScanResultsView 67, Test-TopGrowers 105, Test-StorageCompanion 38, Test-CompanionWorker 10, Test-FreeSpaceTrend 61, Test-AppData 55, Test-ReleaseConsistency 12 (1.7.0)
- **UI self-test `-FindingsAppStorageSelfTest`: 46 checks (new).** No selection → disabled; unmatched and shared rows → disabled with the explanation; a unique row → enabled; the click opens App storage with that app, the "Opened from Findings" line and no worker process, no report folder and no rows; app A's measured rows are cleared when handing off app B; Measure selected app measures the fixture (250,000 and 420,000 bytes, from the manifest); Choose program clears the line; two stale targets stay on Findings with an explanation; the operation lock disables the button; every fixture file keeps its SHA-256, length and last-write time across both handoffs and both measurements. Screenshots: `Findings-AppStorage-Enabled.png`, `Findings-AppStorage-Disabled.png`, `AppStorage-FromFindings.png`, `AppStorage-Measured.png`.
- **Also re-run:** `-TodayScanSelfTest` (239), `-TodayGrowthSelfTest` (272), `-TodayTrendSelfTest` (65), `-CompanionSelfTest` (pass) and `-ProgressSelfTest` (22), all passed.
- **Package:** the ZIP built from the final commit, its SHA-256 and the `-FindingsAppStorageSelfTest` run from a fresh extraction are recorded in the PR description, because this file is in the package.
- **Not checked:** a real program inventory on a real C: (the tests use fixtures), 150% display scaling, a clean Windows VM.
- **Owner review fixes (round 2, code commit `2697620`):**
  - **What changed:**
    - From Findings, Review supported cleanup appears only after the selected app's measurement succeeds.
    - A failed start or run shows a failure message and allows a retry.
    - Findings reads only the newest inventory (`-NewestOnly`): an unreadable one, exact-duplicate IDs and letter-case-variant IDs keep the handoff disabled, with **Open Installed Programs**.
    - Today's Likely app reports letter-case-variant IDs as `IdConflict` instead of "only a folder name matches".
  - **Fail-before / pass-after for the shared case-variant fix.** Two records `od` and `OD`, both "Microsoft OneDrive", with the OneDrive logs folder:
    - `Get-GrowthAttribution` at `dcb25f5` returned `Unknown | NameOnly | Only a folder with the same name as Microsoft OneDrive was found...`.
    - At `2697620` it returns `Unknown | IdConflict | The saved program inventory lists program IDs for this folder that differ only in letter case...`.
  - **Test-FindingsAppStorage: 43 checks.** New:
    - case-variant IDs, on Today and on Findings, both when both records claim the folder and when only one does;
    - IdConflict precedence over Ambiguous and over a loose-name claim;
    - exact duplicates and Id-less records;
    - newest-only vs Today's fallback (malformed newest inventory, a newer folder without a results file);
    - the click-time check.
    - One KNOWN DEVIATION: two Id-less records whose names differ only in letter case are refused with the pre-existing NameOnly wording; the expected result was NoId. This is safe (not carried), and the inventory builder always sets an Id.
  - **`-FindingsAppStorageSelfTest`: 83 checks.** New:
    - cleanup hidden before measuring, shown after success, hidden after a change of app, a failure while running (worker stopped), a cancellation and a start failure (report folder cannot be created);
    - each failure keeps the app and source line with empty results, and a retry succeeds;
    - the case-conflict, exact-duplicate and unreadable-newest states with Open Installed Programs;
    - Today still uses the older valid inventory;
    - coming back to Findings re-evaluates the selected row.
    - New screenshots: `AppStorage-MeasureFailed.png`, `Findings-AppStorage-Conflict.png`, `AppStorage-CleanupAfterMeasure.png`.
  - **Also passed:**
    - parse check; Test-GrowthAttribution 54, Test-ScanResultsView 67, Test-TopGrowers 105, Test-StorageCompanion 38, Test-CompanionWorker 10, Test-FreeSpaceTrend 61, Test-AppData 55, Test-ReleaseConsistency 12;
    - self-tests `-TodayScanSelfTest` 239, `-TodayGrowthSelfTest` 272, `-CompanionSelfTest` (pass), `-ProgressSelfTest` 22.
  - **Inventory builder:** on this PC, `Get-InstalledPrograms` returned 407 records with 0 exact and 0 case-insensitive ID collisions and 0 blank IDs, so no bug report was written.

## Scan-to-action increment 1: tell top consumers and cleanup opportunities apart (implemented 2026-11-23; merged to `main` in PR #30; not in any release or preview yet)

Windows 11 Pro 26300, Windows PowerShell 5.1. Branch `claude/scan-to-action-inc1-18e3b2` from `main` at `0de8d53`. Every UI run used an isolated `CDSA_DATA_ROOT`, and every fixture lived in a disposable folder under `%TEMP%\cdsa-tests`. Expected values come from each fixture's specification, written out by hand in the tests. No version change and no release.

- **What changed:** Today's two lists are renamed and visibly distinct (*Top space consumers* and *Eligible for Safe Cleanup*). A broad row shows *Largest inside, found by this scan* (`Get-ScanResultLargestInside`, `Modules/ScanResults.psm1`) with View finding and Open folder on that folder's own finding. Every row states its Safe Cleanup relation (`Get-ScanResultEligibility`). Only rows of the completed scan are used; the one file-system read is the read-only link-ancestor check (`Test-NoReparseAncestor`) on suggested paths. `Modules/SafeCleanup.psm1`, `Modules/CleanupPolicy.psm1` and `SafeCleanup-Worker.ps1` are unchanged.
- **Passed on the working tree of this change:**
  - the parse check of every `.ps1` and `.psm1`, plus an XML parse of `Views/Today.xaml`
  - **Test-ScanResultsView: 57 checks** (was 29). New: a broad parent leads to the right specific descendant, a listed row inside another gets its own suggestion, ties (sibling order, case, equal-size child), exactly 25% vs just below, a "descendant" larger than its parent, unreadable sizes, eligibility relations (eligible and listed, eligible beyond the shown options, part of an eligible location, contains eligible locations, not eligible), ranking unchanged by the suggestions, and a real junction in a disposable folder that is never suggested (with a control run that shows the filter is what blocks it)
  - Test-SafeCleanup: 94 checks, 1 skipped (the file-symlink case, which needs symlink rights), 0 known deviations
  - Test-ReleaseConsistency: 12 checks for 1.7.0
  - Test-BuildRelease: 146 checks (normal checkout and git worktree, 51 archive entries)
- **UI self-test `-TodayScanSelfTest`: 234 checks** (was 176). New: "Largest inside" for every listed fixture folder matches the specification (Main, Data and Videos lead to `Data\Videos\Raw`; Raw has none; Local leads to `Local\Temp`, which is eligible and is the same location as in the eligible list); the broad folder's "Contains 4 locations eligible for Safe Cleanup" line; Open folder and View finding on each suggestion select exactly that scan row; the top list offers no Review cleanup; a row for the fixture's real junction added to the loaded findings is never suggested; the fixture is unchanged after every action. New screenshots: `Today-LargestInside.png` and `Findings-From-LargestInside.png`, next to the existing ones.
- **Fixes after the separate tester's review (follow-up commit):**
  - *Speed.* The first version re-filtered every row on each drill step. "Largest inside" now walks a tree of the scan's rows, built once per summary (text and hashtable work only; each child list is sorted on first visit). Median of 3 for `Get-ScanResultsSummary` on 5,000 synthetic rows, this PC:

    | Version | Broad fixture | Deep fixture (50 chains of 100 nested folders) |
    |---|---|---|
    | `0de8d53` (before increment 1) | 1.33 s | 1.41 s |
    | `62fdcdd` (first version) | 1.72 s | 6.66 s |
    | this fix | 1.69 s | 2.02 s |

    `Test-ScanResultsView` now times both fixtures against the same summary without a top list and prints both timings. The bound is at most 3 times the baseline, or the baseline plus 2 s if larger; `62fdcdd` fails it on the deep fixture (6.66 s against a bound of 4.83 s). The new code gave identical results to `62fdcdd` on 120 random consistent row sets, with and without the link filter (a scratch comparison, not part of the suite).
  - *Rows larger than an enclosing row.* A row is suggested only if it is not larger than any enclosing row between it and the listed row. New fixture: `C:\Users` 110 MB, `Users\Foobar` 30 MB, `Users\Foobar\Big` 100 MB. The suggestion is `Foobar` (27%); `62fdcdd` suggested `Big` (91%). Also covered: a fitting row inside an oversized row is still found, and a row below an unmeasured row is still found.
  - *Out of date after Safe Cleanup.* After a Safe Cleanup run, Top space consumers shows "Out of date: a Safe Cleanup run finished at HH:mm, after this scan." This covers the sizes, the "Largest inside" folders and the eligibility notes. It is wording only: nothing is measured again. A failed scan keeps the notice; a new completed scan clears it. New screenshot: `Today-OutOfDate.png`.
  - After the fixes: **Test-ScanResultsView 67 checks**, **`-TodayScanSelfTest` 239 checks** (the counts above are from the first version).
- **Also re-run because `Views/Today.xaml` changed:** `-TodayTrendSelfTest` (65 checks), `-TodayGrowthSelfTest` (209) and `-ProgressSelfTest` (22), all passed.
- **Package:** the ZIP built from the final commit, its SHA-256 and the `-TodayScanSelfTest` run from a fresh extraction are recorded in the PR description, because this file is in the package.
- **Not checked:** 150% display scaling, a clean Windows VM, a real C: scan (the self-tests use fixtures), and the owner's own judgement of the two lists (the planned "ask testers" check was waived with the preview feedback on 2026-11-23).

## 1.7.0 private preview 1 (November 21, 2026)

Windows 11 Pro 26200, Windows PowerShell 5.1. Branch `claude/preview-1-7-67f531`, cut from `main` at `24dfb58` (PR #22). The version is `1.7.0` with a `Channel` marker of `private preview 1` in `Version.json`; the package is built with `-Label preview1-private`. Every data path used an isolated `CDSA_DATA_ROOT` or a disposable fixture under the worktree's gitignored `artifacts\` folder. The commit, ZIP name, SHA-256 and file list are in the PR description, because a file cannot contain the hash of the commit that includes it.

- **Suite, all passed on the code of this preview** (run on the working tree before the documentation commit; the only file that changed afterwards is this one):
  - the parse check of every `.ps1` and `.psm1`
  - Test-Maintenance (37), -ProgramReview (31), -Worker (12), -StorageCompanion (38), -CompanionWorker (10), -ReportsAndRetention (23), -SafeCleanup (94, 1 skipped, 0 known deviations), -SafeCleanupWorker (29), -SafeCleanupFastMode (34, 1 skipped; its stop-timing check passed on the first run), -CleanupResultsView (59)
  - Test-ScanResultsView (29), **Test-FreeSpaceTrend (61)**, **Test-TopGrowers (71)**, **Test-GrowthAttribution (54)**
  - Test-AppData (55) and Test-MigrationRetention (50)
  - Test-BuildRelease (146 checks, normal checkout and git worktree, 51 archive entries)
- **UI self-tests, all passed:** `-SettingsSelfTest` (44), **`-TodayScanSelfTest` (176)**, **`-TodayTrendSelfTest` (65)**, **`-TodayGrowthSelfTest` (209)**, `-ProgressSelfTest` (22) and `-CleanupSelfTest` (60).
- **Release consistency and the package check on the final commit, and the self-tests re-run from a fresh extraction of the ZIP,** are recorded in the PR description.
- **What the preview changes in code:** `Version.json` gains an optional `Channel` field. When it is present, the window title and About page add it, for example "Version 1.7.0 (private preview 1)". When it is absent, nothing changes. No other behaviour differs from `main`. Settings and history formats are untouched, so a 1.6.1 data folder is used as is.
- **Not checked:** 150% display scaling, a clean Windows VM, the packaged app on a real C: with real history (the self-tests use fixtures), and the `-VerifyRecycle`, `-VerifyRemoval` and `Test-QuietSchedule` local-only checks (nothing in this preview touches those paths).

## 1.6.1 release package (November 19, 2026)

The owner tested the candidate and accepted it. It was merged as `c70c1c5` (identical file contents to `61088d7`), and post-merge CI passed. The released ZIP was rebuilt from `c70c1c5` because the candidate file had been removed from the temp folder. Its 44 files are byte-identical to the commit. The ZIP's own hash differs from the candidate's only because the archive stores build timestamps. Checks on the released package:
- release consistency: 12 checks
- the Today scan self-test from a fresh extraction, with an isolated data folder: 175 checks

## 1.6.1 release candidate: Scan → understand → act (November 19, 2026)

Windows 11 Pro 26200, Windows PowerShell 5.1. Branch `release/1.6.1`, from `main` at `f05abb0` (PR #17). The code was tested at `4257b77`; the only commit after it adds this section (documentation only). Every data path used an isolated `CDSA_DATA_ROOT` and disposable fixtures.

- **Suite on `4257b77`, all passed:**
  - the parse check
  - Test-Maintenance, -ProgramReview, -Worker, -StorageCompanion, -CompanionWorker, -ReportsAndRetention, -SafeCleanup, -SafeCleanupWorker, -SafeCleanupFastMode, -AppData, -MigrationRetention and -CleanupResultsView
  - **Test-ScanResultsView** (29 checks, including the new coverage headline and details)
  - Test-ReleaseConsistency (12 checks for 1.6.1) and Test-BuildRelease
  - Benchmark-Scan Quick and Benchmark-Cleanup small
- **UI self-tests on `4257b77`, all passed:** `-CleanupSelfTest` (60 checks), `-ProgressSelfTest` (22), `-SettingsSelfTest` (44) and **`-TodayScanSelfTest` (175)**.
- **The coverage wording `-TodayScanSelfTest` checks:**
  - A completed scan with full coverage shows "Scan complete. No unreadable folders were recorded in the scanned areas."
  - A completed scan with an unreadable fixture folder shows "Scan complete. Some folders couldn't be read. Results reflect the locations scanned." in the calm default colour. The skipped-folder count is in the details line, and the status is the green "Scan finished".
  - A failed scan (red) and a cancelled scan (grey, with and without earlier results) keep their own wording. The earlier results' coverage line reads "Showing the earlier scan from HH:mm", never "Scan complete".
  - All five states render differently.
  - Ranking, the overlap rule, the cleanup total and every action are asserted exactly as in PR #17.
- **Review:** a fresh-context AI review of the wording diff found 5 issues and 2 nits. All were fixed except one pre-existing edge, which is noted in the PR. This is not independent human assurance.
- **Package:** the candidate ZIP, its SHA-256, the byte comparison with the commit and the run from the fresh extraction are recorded in the draft release PR. The package includes this file, so its hash cannot be stated here.
- **Not verified:** a human click-through of the candidate, 150% display scaling, and a clean Windows VM.

## 1.6.0 release package (November 17, 2026)

The owner accepted rc2 at `3d24ba4` on 2026-11-17, and it was merged as `68fc09a` (identical file contents). Post-merge CI passed. This package is built from `main` plus this documentation update.

- **Code unchanged since rc2:** apart from `RELEASE-NOTES.md`, `TEST-RESULTS.md` and `ROADMAP.md` (not packaged), every packaged entry is byte-identical to the rc2 package the owner tested. All of rc2's evidence below still applies.
- **Checks on this package:** parse check; release consistency 12; build with archive verification; a fresh extraction is byte-identical to the branch (41 files, empty `Reports` and `History`); `-ProgressSelfTest` from the extraction with an isolated data folder, 22 checks.
- **Not repeated:** the full suites and other UI self-tests. Only documentation changed since they passed on rc2.

## 1.6.0 private release candidate rc2: Safe Cleanup results page (November 17, 2026)

From the owner's rc1 test: 515,214 files and 565.6 MB deleted, 361.8 MB measured free-space increase, 1,056 failures, 458 skipped links, 4 min 10 s. Same PC and PowerShell as rc1; disposable fixtures and data folders only. The owner's real folders were not cleaned again; the owner's audit was copied and read, not changed.

- **Where the time went:**
  - The owner's run: 249.3 s of the 249.6 s was the Temp location (514,811 files), about 2,070 files/s.
  - A 100,000-file disposable fixture: 43.0 s at 2,325 files/s. Listing took 0.80 s (under 2%); nearly all the rest was the per-file safe delete.
  - Real Temp ran about 11% slower than the fixture (antivirus, deeper folders). No phase stood out as waste, so no optimization is in rc2.
  - The audit now records each location's listing, deletion, folder-removal and re-measure seconds.
- **The owner's run in the new results view** (`Test-CleanupResultsView.ps1`, built from the copied audit): it shows 515,214 files, 565.6 MB, 4m 10s, +361.8 MB and 1,056 left. The examples split into 21 "in use" and 5 "access denied", with the 458 links explained.
- **Final checks:**
  - **Full focused run on `7766916`:** Test-CleanupResultsView 58, Test-SafeCleanup 94 (1 symlink skip), Test-SafeCleanupWorker 29 (with the restart and close-race UI tests), Test-SafeCleanupFastMode 34 (1 skip), ReportsAndRetention 23, `-CleanupSelfTest` 60 (longest UI pause 376 ms), `-ProgressSelfTest` 22, `-SettingsSelfTest` 44, BuildRelease 123, ReleaseConsistency 12, cleanup benchmark 40.
  - **Same commit, from a fresh extraction of the ZIP:** `-SelfTest`, `-CleanupSelfTest` 60, `-SettingsSelfTest`, `-CompanionSelfTest`, `-ProgressSelfTest` 22, Test-CleanupResultsView 58, Test-SafeCleanup 94, Test-SafeCleanupFastMode 34, Test-SafeCleanupWorker 29.
  - **After the "interrupted shows Unknown" fix (`ae13fc5`), from its ZIP:** Test-CleanupResultsView 59, `-CleanupSelfTest` 60 (longest UI pause 381 ms), Test-SafeCleanupWorker 29 (restart and close race). Release consistency 12.
- **New UI evidence** (`-CleanupSelfTest`):
  - The fixture adds a file held open (in use), a read-only file (access denied) and a junction to an outside folder.
  - The results page shows "completed - some items remain", 2 left, both causes and the skipped link. The file behind the junction survives.
  - **Review again** asks for confirmation of exactly the 2 files, deletes them, and shows "Cleanup completed".
  - Stopped, failed and interrupted runs show their own results page.
  - No message box appears for any outcome.
- **Found and fixed during rc2:**
  - An empty sample list read back from JSON as `{}` became an "unknown cause" example.
  - The close-race test hung because the worker's first status update after creating `Status.json` failed for about 1 s ("in use"). Forced status updates now retry the replace for up to 2 s. Suspected cause: a real-time scanner briefly holding the just-created file; not proven.
- **Limits:**
  - The Settings 200% whole-window check is skipped on this screen.
  - One `-CleanupSelfTest` run (not the final ones) measured a 2.3 s UI pause after phase 1; the reruns measured 139–402 ms.
  - The upgrade check was not repeated: rc2 does not change data or settings handling.

## 1.6.0 private release candidate rc1 (November 17, 2026)

Windows 11 Pro 26200, Windows PowerShell 5.1. Tested commit `132c96b` (branch `release/1.6.0-rc`, from `main` at `880b245`, whose post-merge CI passed). Each run used its own disposable data folder (`CDSA_DATA_ROOT`); the real data folder was never used.

- **Regression suite, once, from the repository:** parse check; Test-Maintenance 37, ProgramReview 31, Worker 12, StorageCompanion 38, CompanionWorker 10, ReportsAndRetention 23, SafeCleanup 94 (1 file-symlink skip, needs admin; CI runs it), SafeCleanupWorker 29 (with the restart UI self-test), SafeCleanupFastMode 34 (same skip), AppData 55, MigrationRetention 50, BuildRelease 120, ReleaseConsistency 12. Quick scan benchmark: 62 verification checks; cleanup benchmark (3,000 files): 40 checks, stop seen after 2.05 ms.
- **Package:** `C-Drive-Space-Analyzer-v1.6.0-rc1-private.zip`, 42 entries (40 files, empty `Reports` and `History`). Every extracted file is byte-identical to the commit.
- **Customer journeys from a fresh extraction of that ZIP:**
  - *What consumes storage:* `-SelfTest` (scan of a 12 MB fixture, findings loaded), `-ProgressSelfTest` 22 checks.
  - *Findings and Safe Cleanup with progress and results:* `-CleanupSelfTest` 36 checks (20,050 files, longest UI gap 395 ms; running, stopping, cancelled, failed, interrupted and complete screens). Deletion safety: Test-SafeCleanupWorker 29 against the packaged runtime.
  - *Settings and monitoring:* `-SettingsSelfTest` 44 checks; `-CompanionSelfTest` (Today, application storage); Test-QuietSchedule registered a test-owned task, saw it run, and removed it.
  - *Programs:* `-MaintenanceSelfTest` and `-MaintenanceCancelSelfTest` (read-only inventory; nothing recycled or uninstalled).
  - *Upgrade keeps data and preferences:* the real `v1.5.1` program, with customized settings (large files 512 MB, log warning 3 GB, depth 4), two scans and a Keep decision, was upgraded by extracting the RC over it, and separately by importing from a new folder. 22 checks: settings, snapshots, reports and Keep decisions carried over unchanged; one verified backup; the old folder's data byte-identical afterwards; a second start changed nothing. Test-MigrationRetention 50 and Test-AppData 55 also passed against the packaged runtime.
- **Limits:** Settings' whole-window check at 200% scaling was skipped because this screen is too short at that scale (150% passed). Test-AppData needs the repository's development `Settings.json` beside the app (not packaged), so for the packaged run it was copied into the disposable copy. Not run: a clean VM, a OneDrive-redirected or non-English profile, real monitoring on the owner's account, and the owner's hands-on testing.

## Unreleased: 1.6.6 Essential Settings and per-user data folder (November 16, 2026)

These checks ran on Windows PowerShell 5.1 / Windows 11 on branch `feature/1.6.6-essential-settings`. Every run used an isolated data folder (`CDSA_DATA_ROOT`, or the automatic disposable folder self-tests get). The real `%LOCALAPPDATA%\CDriveSpaceAnalyzer` was checked afterwards and **does not exist**: nothing was migrated into it or changed.

- **`Tests/Test-AppData.ps1` (new): 55 checks passed.** Expected values come from the fixture specification in the test. It covers:
  - **Data folder:** resolution (default and override, absolute only) and layout.
  - **Validation:** ranges, decimals, warning above critical; atomic save with `.previous`; invalid values never saved; an unreadable file kept as a dated copy.
  - **1.5.x files:** read through aliases; out-of-range earlier values moved to the nearest allowed value (2000 to 1000 snapshots, 3 to 5 reports, 5 to 10 files, 1000 to 999 GB).
  - **Migration of a full earlier app folder:** every inventoried item copied with an identical SHA-256 (settings, quiet settings and state, Keep decisions, inventories, uninstall context, both audits with rotation files, registry backups, snapshots, recycle requests, the app's report folders). Self-test leftovers, foreign report folders and a junction skipped, never followed. Source unchanged (content, size, timestamps). Verified backup.
  - **Settings carried and kept:** customized values carried over; conflicting values (12 vs 15 GB) kept for a one-time choice; monitoring on/off, schedule and watches preserved exactly.
  - **Repeats and imports:** automatic migration runs once; an interrupted migration repeats safely; an import never overwrites an existing file.
  - **Refusals and errors:** a source inside the data folder is refused; a closed choice can't be applied twice; only offered values can be chosen.
  - **Locked file:** recorded as failed while the rest completes, then copied by a later import.
  - **Conflict choice:** choosing a critical value above the warning value raises the warning value (20 to 50 GB) and says so.
  - **Portable layout:** a data folder that is the app folder imports nothing.
  - **Real processes, from a scratch app copy:** CLI engine (also runs first-time migration), companion worker, monitor with `-DataRoot` and without it (as an older task would run it), Safe Cleanup worker (an unapproved folder is refused, nothing deleted, audit in the data folder), and the maintenance worker inventory.
- **`-SettingsSelfTest` (new): 44 checks passed, from the repository and a fresh ZIP.** It covers:
  - the paused-retention state: banner, Retry while still locked (stays paused), Retry after unlock (keep-all recovered), Save to confirm
  - three sections with the documented defaults, data folder and migration status shown, action bar visible
  - field errors and disabled Save, valid unsaved changes, Save
  - shared values used by the drive cards, Today and monitoring
  - Save and Reset leave monitoring, Keep decisions, registry backups and audits untouched, start no cleanup and change no scheduled task
  - monitoring thresholds read-only with links both ways; Discard; declined and confirmed Reset; Open folder
  - every field and enabled button reachable with Tab, with a visible focus border
  - import with a one-time choice (earlier folder unchanged)
  - 150% and 200% scaling (bar docked at the bottom of the page, no horizontal scrolling) and the minimum window size
  - **Not run at 200%:** the whole-window check, because Windows will not make a window larger than the screen. This PC allows 441 logical pixels of height at 200% and the CI runner even less, while a realistic check needs 540 (a 1080p screen at 200%). The 200% screenshot is still taken, and the check is recorded as skipped in `Result.txt`.

  Screenshots: Normal, Invalid, Unsaved, KeyboardFocus, Choice, Scale-150, Scale-200, MinimumSize.
- **Upgrade from the fresh ZIP extracted over an earlier folder:**
  - The package no longer contains `Settings.json`, so the earlier customized file survived the extraction.
  - The first CLI start then carried the minimum size 300 MB, critical 12 GB and 90 snapshots.
  - All earlier History files were copied identically, the earlier files were unchanged, and a backup was made.
- **Carried-forward UI checks, all passed from the repository and from the fresh ZIP:**
  - `-SelfTest` with a 9 MB fixture
  - `-ProgressSelfTest`
  - `-CompanionSelfTest`
  - `-MaintenanceSelfTest`
  - `-MaintenanceCancelSelfTest`
  - `-CleanupSelfTest`
- **`Tests/Test-QuietSchedule.ps1` (local-only):** the test-owned task was registered with `-DataRoot`, ran in the background, wrote its state to that data folder, and was removed. No CDSA task remains.
- **Existing suites:** Test-Maintenance 37, Test-ProgramReview 31, Test-Worker 12, Test-StorageCompanion 38, Test-CompanionWorker 10, Test-ReportsAndRetention 22, Test-SafeCleanup 94 (1 skipped), Test-SafeCleanupWorker 29, Test-SafeCleanupFastMode 34 (1 skipped). Both skips are symlink cases that need elevation; CI runs them.
- **Benchmarks, release consistency and build:** Quick scan benchmark 62 (now with its own scratch data folder), cleanup benchmark 40, release consistency 12. The build has 42 entries: Settings files added, `Settings.json` and `Maintenance-Settings.json` no longer shipped.
- **Issue #12 fix (migration with unreadable earlier settings pruned imported history): `Tests/Test-MigrationRetention.ps1` (new), 50 checks passed.**
  - **Fixture:** earlier settings say keep everything (0/0), with 61 snapshots and 31 report folders, one past each default limit. The expected values come from that scenario, not from the code.
  - **Fail before:** on `9e01145` (pre-fix) it fails as reported: snapshots 60/61, reports 30/31 (`artifacts/1.6.6/regression-before.txt`, local).
  - **Pass after:** it passes on the fix. It drives the real start-up path (`Invoke-StartupDataMaintenance`) and real `-NoUI` scans in separate processes:
    - locked file: nothing pruned, no defaults saved, no false backup claim, status says incomplete
    - unlock and restart: keep-all recovered, nothing lost
    - repeated starts and scans: no change, the earlier folder is unchanged
    - malformed file: data kept, a verified backup, no repeated runs or backups; the owner's Save then applies
    - existing data-folder settings: not overwritten, and they govern
  - **Review findings, also covered (each reproduced by the reviewer before the fix):**
    - Reset, importing another folder, and Retry after the earlier file disappeared all keep the pause.
    - A damaged hold file still pauses and is reported.
    - A locked or damaged data-folder `Settings.json` never prunes with defaults.
  - **The same test on the packaged runtime:** run on a fresh ZIP extraction of the final commit, with the dev-only test placed beside it. It ran together with the upgrade check and every UI self-test from that ZIP. The package SHA-256 and results are recorded in PR #11, because this file is inside the package.
  - `Test-ReportsAndRetention.ps1` (23) checks that an unreadable `Settings.json` beside the folders pauses report retention.
- **Final suite on the fix (`c6330f3`):**
  - **Fixture tests:** parse check; Test-Maintenance 37, ProgramReview 31, Worker 12, StorageCompanion 38, CompanionWorker 10, ReportsAndRetention 23, SafeCleanup 94 (1 symlink skip), SafeCleanupWorker 29, SafeCleanupFastMode 34 (1 symlink skip), AppData 55, MigrationRetention 50.
  - **Benchmarks:** Quick scan benchmark 62, cleanup benchmark 40.
  - **UI self-tests:** `-ProgressSelfTest`, `-SettingsSelfTest`, `-CleanupSelfTest`.
  - **Release:** release consistency 12; build with 42 entries.
  - **Flake:** one earlier `-SettingsSelfTest` run failed its Tab-reachability check, most likely because the window lost foreground focus while the desktop was in use. The rerun and the suite run passed. Recorded as a known flake.
- **Not run:** a clean-VM install, upgrade and uninstall; a OneDrive-redirected or non-English profile; screen-reader software (live-region announcements are wired but were not heard with Narrator); real monitoring on the owner's account.
## Unreleased: 1.6.5 Faster Safe Cleanup (November 16, 2026)

These checks ran on Windows PowerShell 5.1 / Windows 11 (16 logical processors). Old = `main` at `c4a3238` (1.6.4), extracted to a scratch folder. New = branch `feature/1.6.5-faster-safe-cleanup`. Both were measured with the same `Tests/Benchmark-Cleanup.ps1`, one after the other on the same PC. Antivirus settings were not changed. Only generated files in disposable fixtures were deleted.

**Fixture.** 20,000 files (46,019,760 bytes; 256–4,351 bytes each) in 200 folders of 100, under a redirected `LOCALAPPDATA\Temp`, plus a junction to an outside folder of 25 files. Each run builds a fresh fixture and checks afterwards that the deleted counts and bytes equal the spec, the root and junction are kept, and the outside folder is unchanged.

| Median of 5 (min–max) | 1.6.4 | 1.6.5 | Change |
|---|---|---|---|
| `Invoke-SafeCleanupLocation`, configured like the worker | 17.45 s (17.03–21.14) | **10.50 s** (9.74–10.95) | 1.66× faster |
| Files per second | 1,146 | 1,904 | |
| Listing only (read-only) | 2.83 s (2.71–3.70) | 0.22 s (0.18–0.23) | 12.9× faster |
| Worker process, start to exit | 20.66 s (19.84–25.07) | **11.65 s** (11.43–13.29) | 1.77× faster |
| Stop seen after `Stop.request` (5 trials, at 15–75% of the files) | 3.66 ms (3.13–3.79) | **2.67 ms** (2.01–3.16) | within the 100 ms target |
| Worker exit after its starting app is killed (2 trials) | 127 ms (86–168) | 250 ms (133–366) | within the 1 s target; the parent is checked every 500 ms in both |

- **Speed target missed:** the brief's target was at most 9.5 s for the location cleanup; the median is 10.50 s (best run 9.74 s). Where the time goes (same fixture, 2 runs each): the unchanged `TryDelete` alone in a tight loop takes 7.8–8.2 s; the new C# loop without a stop source takes 7.5–7.8 s (no measurable overhead); with the required stop check before every file it takes 9.2–9.8 s. So the per-file `Stop.request` existence check costs about 1.7–2.0 s per 20,000 files (about 90 µs each, likely file-system filter drivers). It was kept, as the owner required; no polling interval was added.
- The earlier profile (14.9 s for 1.6.4) used a different fixture, so it is not compared here.
- Stop latency is an upper bound: it is measured from just before `Stop.request` is created to the moment the C# loop sees it. In every trial no file was handled after the stop was seen.
- **Benchmark checks:** 90 (1.6.4) and 95 (1.6.5) checks passed, 0 failed, 0 inconclusive.

**Existing checks, unchanged files:**
- `Tests/Test-SafeCleanup.ps1`: 94 passed, 1 skipped locally (file symlink needs admin rights; CI runs it).
- `Tests/Test-SafeCleanupWorker.ps1`: 29 passed, including the restart and close-race UI checks. The worker now runs fast mode, so its exact-stop (120), parent-loss (20), injected-failure (25) and crash (15) checks exercise the production loop.
- `-CleanupSelfTest`: 36 passed. 20,050 files deleted in about 10 s (about 20 s in 1.6.2); longest UI gap 405 ms.

**New: `Tests/Test-SafeCleanupFastMode.ps1`** (fast mode, with `-StopSignal`): 34 passed, 1 skipped locally (the same symlink case; CI must run it). It covers:
- a junction swapped in for a folder whose file sits part-way through a chunk; a parent swapped before empty-folder removal; an app removing its own folder mid-chunk (vanished, not failures); a file replaced by a symlink mid-chunk
- stops through the C# signal only: exactly 250 files (inside the second chunk), before the first file, while listing, a reused parent id
- **a stop arriving while one single chunk is running** (chunk limits raised so PowerShell never gets control): Stop.request seen after 0.8 ms; parent loss seen after 447 ms
- failures part-way through a chunk: the caller's check failing at file 250 (audit and run totals keep 250), and an exception inside the C# loop at the 4th file (3 deletions kept, nothing after it touched)
- audit order, the three separate numbers and a stopped run in fast mode
- per-file vs fast mode on the same spec (300 files, a locked file, a read-only file, a junction, empty folders): identical counts, failure reasons and remaining tree
- fast mode really works in chunks

**Mutation checks** (each on a scratch copy, run in its own `powershell.exe` with `-AppDirectory` against `Test-SafeCleanup.ps1` and `Test-SafeCleanupFastMode.ps1`). An unmutated copy passed both (control). All six mutants were caught by a named assertion:
  - deleting the root (containment allows the root itself, root added to the folder pass): "Ordinary approved root ends empty but present"
  - listing through junctions (C# listing no longer skips folder links): failure counts and the per-file/fast equivalence spec
  - removing the real-location check on the handle: the SAFETY junction-swap checks in both suites
  - the C# loop ignoring the stop signal: "stops before file 251" (400 deleted instead of 250)
  - the stop checked only once per chunk: "A Stop.request written while one chunk runs stops it part-way" (all 10,000 deleted)
  - vanished files counted as deleted: the vanished-count checks in both suites
- A first mutation run was **not valid** evidence for three mutants: `if (false)` mutants do not compile under `Add-Type` (warnings are errors), so the suites failed for the wrong reason. They were rewritten as conditions that compile but never hold, and the runner now marks a compile failure as invalid. The run also showed that fast-mode case 1 did not exercise the real-location check (its junction target had no same-named file); the fixture now holds one, and mutant c is caught there too.

**Full local suite** (repository, after the review fixes): parse check clean; Test-Maintenance 37, Test-ProgramReview 31, Test-Worker 12, Test-StorageCompanion 38, Test-CompanionWorker 10, Test-ReportsAndRetention 22, Test-SafeCleanup 94 (+1 skip), Test-SafeCleanupWorker 29, Test-SafeCleanupFastMode 34 (+1 skip), release consistency 12, small cleanup benchmark 39 checks, Quick scan benchmark 62 checks, `-ProgressSelfTest` passed, `-CleanupSelfTest` 36 (20,050 files in about 11 s; longest UI gap 385 ms).

**Packaged app.** Built with `Build-Release.ps1` from a `git archive HEAD` export (inside a git worktree the build refuses `.git`, which is a file there; issue #8). 38 files; the benchmark and the fast-mode tests are not packaged; the packaged `SafeCleanup.psm1` is byte-identical to the commit. From the freshly extracted ZIP (`-AppDirectory` for the Safe Cleanup suites and both benchmarks; the UI self-tests launched from the extracted folder): every suite above passed with the same counts and the same two local symlink skips; `-CleanupSelfTest` 36 checks (20,050 files in about 13 s; longest UI gap 384 ms; screenshots Running, Stopping, Cancelled after exactly 200 files, Failed, Interrupted, Complete); full 20,000-file benchmark from the ZIP (3 runs): 9.53 s median (9.24–9.87), worker 10.79 s, stop seen after 1.88 ms, parent loss to exit 139 ms, 56 checks passed. The 3-run ZIP median is close to the target, but the 5-run comparison above is the reported result.

**Fresh-context review** (AI, not independent human assurance): no safety blockers. Two should-fix findings were fixed: no test proved the stop is checked inside a running chunk (added 5e/5f and mutation f), and the benchmark's stop and parent trials could flake on a fast machine (stops now trigger after a share of the files is gone; a parent trial that finishes first is reported as inconclusive). Nits fixed: clearer error text from the C# loop, robust chunk-count bound, mutation-process note, roadmap wording. Accepted as is: `Get-SafeCleanupInventory.Files` now holds paths (sizes in `.Lengths`; no caller used the old objects), and the `PauseAt` test seam lives in the shipped `CdsaStopSignal` (inactive unless the worker's test switches are set).

## Unreleased: 1.6.4 single-pass scan engine (November 16, 2026)

These checks ran on Windows PowerShell 5.1 / Windows 11 (16 logical processors). Old engine = `main` at `1e00e44`. New engine = branch `feature/1.6.4-single-pass-scan`. Both were run through the same `Tests/Benchmark-Scan.ps1`, one after the other, on the same PC.

**Reference fixture.** Fingerprint `500A48D92322BD15` (the same fixture as the 1.6.3 baseline): 359 folders, 20,355 files, 128 expected findings, 1 unreadable folder, 2 junctions, and threshold-boundary and Unicode folders. Depth 3, 1 MB threshold, large-file pass off for the timed runs. Both engines ran 5 timed runs and 3 cancel trials.

| Median (spread) | Old engine | New engine | New / old |
|---|---|---|---|
| Duration | 9.25 s (9.20–9.51) | **2.18 s** (2.17–2.19) | 0.24× (4.2× faster) |
| Time to first progress | 1.32 s | 1.15 s | 0.87× |
| Longest time without progress (incl. startup) | 2.16 s (2.15–2.19) | 1.15 s (1.12–1.16) | 0.53× |
| Longest gap after the first progress update | 2.16 s | 0.43 s | 0.20× |
| Peak working set | 163.8 MB (163.7–163.9) | 199.2 MB (199.0–215.1) | 1.22× |
| Peak private memory | 135.6 MB | 172.0 MB | 1.27× |
| CPU time | 9.56 s | 2.16 s | 0.23× |
| Cancellation (Stop-Process to exit), 3 trials | 18.5–25.7 ms (median 22.3) | 18.4–22.0 ms (median 20.8) | 0.93× |

**Accuracy and coverage** (from the fixture spec, never from the engine):

| Check | Old | New |
|---|---|---|
| Findings, paths and exact bytes, all runs | match | match |
| Every readable folder and file listed exactly once (engine counters vs manifest) | not reported | 358/358 folders, 20,355/20,355 files |
| Unreadable folder counted once (main run) | 3 reported (known deviation) | 1 |
| Overlapping targets (root + Special): findings / access issues | match / 5 | match / 1 |
| Target reached through a link inside another target | match / 3 issues | match / 1 issue |
| Path longer than 260 characters: findings / issues | match / 0 | match / 0 |
| Scoped large files (threshold 1 MB): list equals spec, nothing outside the target | not run (would walk all of C:) | match |
| Progress percentages monotonic, never 100% from the engine | yes | yes |
| Fixture and fake profile unchanged | yes | yes |

The new engine is checked in strict mode: any access-issue or coverage deviation is a failure for it. Verification: old engine 96 checks, 0 failed (3 known deviations); new engine 117 checks, 0 failed.

**Real drive, read-only, numbers only.** One run per engine, with dashboard defaults (depth 3, 100 MB, large-file pass over all of C:). These numbers are *not* independently verified. Reports and snapshots were deleted afterwards.

| Measure | Old engine | New engine |
|---|---|---|
| Duration | 802.0 s | **47.5 s** (about 17× faster) |
| Longest gap after the first progress update | 95.5 s (over the dashboard's 90 s warning) | 0.48 s |
| Progress updates | 655 | 120 |
| Peak working set / private memory | 139.1 / 113.4 MB | 236.9 / 212.8 MB |
| Findings / access issues reported | 132 / 133 | 132 / 130 |
| Top-level areas (Windows, Users, ProgramData, Program Files (x86), Program Files) | 70.7 / 66.7 / 37.1 / 26.6 / 19.6 GB | identical |
| Folders listed / files seen / inventory estimate (lower bound) | not reported | 252,279 / 958,962 / 40.5 MB |

The 1.6.3 real-drive baseline (981.5 s) overlapped with a review agent; the 802 s run here did not.

**Exhaustive scan (`-FullDriveTree`), real drive, read-only.** Both engines ran with dashboard defaults plus the exhaustive folder tree, one after the other (November 16, 2026). Findings were compared locally by path, and only counts were kept; scratch reports and snapshots were deleted afterwards.
- **Duration:** new 45 s, old 967 s.
- **Findings:** both reported exactly the same 1,022 paths (0 only-new, 0 only-old).
- **Bytes:** 981 identical. The other 41 differ by at most 2.4 MB (19.9 MB in total), which fits files changing during the old engine's 16-minute run.
- **Drive total:** `C:\` 229.99 GB in both.
- **Access issues:** new 132, old 135.
- **Pre-existing behaviour:** for 62 paths, the surviving finding type differs (for example "Exhaustive C: folder tree" vs "C: top-level area"). When two findings share a path, the de-duplication keeps either one. Classification depends only on the path, so Safety labels are unaffected.

A first comparison run filtered by finding type was misleading because of that de-duplication, and was replaced by this path-based comparison.

**Other checks.**
- **Mutation checks:** the 1.6.3 harness mutations still apply. The new strict checks also catch the review's H1 and H2 defects: a scan through a link crashed, and drive-root large-file search returned nothing. Both are now covered by the link-target scenario and `Test-Maintenance` (37 checks).
- **Regression suite:** passed. Fixture suites 37/31/12/38/10/22, `Test-SafeCleanup` 94 (1 skipped: the file symlink case needs elevation; CI runs it), `Test-SafeCleanupWorker` 29, Quick benchmark 62, release consistency 12. The package build has 40 entries (`Modules\ScanInventory.psm1` added, no benchmark files).
- **From the repository:** `-SelfTest` passed, with the storage dashboard driving the new engine on a 9 MB fixture: Temp still classified "Safe to clean", 1 access issue. `-ProgressSelfTest` passed (22 checks).
- **From a freshly extracted ZIP:** `-SelfTest`, `-ProgressSelfTest` (22 checks) and `-CleanupSelfTest` passed. The cleanup test deleted 20,050 files with a longest UI pause of 123 ms; its stop, failure and crash phases also passed.
- **Not run:**
  - `-MaintenanceSelfTest`, `-MaintenanceCancelSelfTest`, `-CompanionSelfTest` (the scan engine is not used there; still carried forward)
  - a non-English or OneDrive-redirected profile

## Unreleased: 1.6.3 scan benchmark baseline (November 15, 2026)

`Tests/Benchmark-Scan.ps1` (development-only, not packaged) ran the unchanged 1.5.1 scan engine (`main` at `4cb7efc`) the way the dashboard starts it, on Windows PowerShell 5.1 / Windows 11, 16 logical processors. Expected totals come from the generated fixture's manifest.

**Reference fixture** (fingerprint `500A48D92322BD15`): 359 folders, 20,355 readable files, 265.3 MB, 128 expected findings, 1 unreadable folder, 2 junctions, and folders exactly at and one byte below the 1 MB threshold. Depth 3, threshold 1 MB, large-file pass off (as in scoped dashboard scans).

| Median of 3 runs | Value |
|---|---|
| Duration | 10.34 s (runs: 9.75, 10.34, 10.83) |
| Time to first progress update | 1.38 s |
| Longest time without new progress | 2.46 s (the dashboard warns after 90 s) |
| Peak working set / peak private memory | 163.6 MB / 135.6 MB |
| CPU time | 10.64 s |
| Cancellation (Stop-Process to exit) at 25%, 50%, 75% | 29.0, 22.2, 19.6 ms; no snapshot left behind |

- **Verification:** 44 checks passed, 0 failed. Every finding's path and byte total matched the manifest exactly. No link was followed, the unreadable folder was reported, the fixture was unchanged afterwards, and the engine wrote nothing into the (fake) profile beyond what `powershell.exe` creates at startup.
- **Known deviation (for 1.6.4):** 1 unreadable folder is reported as 3 access issues, because each overlapping measurement that crosses it counts it again.
- **Observations:** the drill-down re-reads every file under a drilled folder once per level. From code reading, the large-file pass walks all of `C:\` even when a scan is scoped to `-TargetPaths`.
- **Mutation checks (all three caught, on scratch copies):**
  - following junctions in `Get-FolderStats`: totals wrong by about 10 MB
  - keeping 10 instead of 12 children per level: 8 expected findings missing
  - `>=` changed to `>` at the threshold: the exactly-1 MB folder went missing
- **Quick fixture** (CI profile; 149 folders, 3,145 files): about 3.5 s per run, 16 checks per run passed.
- Timings depend on the machine, disk cache and background load. Compare runs only on the same PC with the same fixture fingerprint; `-BaselineFile` marks other comparisons as not comparable. Run-to-run spread on this PC was up to about 10%.

**Real drive, read-only, numbers only** (one run with the dashboard defaults: depth 3, 100 MB, large-file pass on). These numbers are *not* independently verified, because a real drive has no manifest. The scratch reports and snapshot were deleted afterwards.

| Measure | Value |
|---|---|
| Duration | 981.5 s (about 16.4 min) |
| Time by phase | top-level areas 5.2 min, known locations 3.7 min, drill-down 3.5 min, large-file pass 3.9 min |
| Longest time without new progress | 145.7 s, while measuring `C:\Users` (longer than the dashboard's 90 s "no recent progress" warning) |
| Peak working set / peak private memory | 137.3 MB / 111.9 MB |
| CPU time | 933 s |
| Findings / access issues reported | 133 / 132 |

The fresh-context review ran while this measurement was in progress, so the real-drive duration may be slightly high.
## Unreleased: 1.6.2 Background Safe Cleanup (November 15, 2026)

These checks ran on Windows PowerShell 5.1 / Windows 11. The Windows session was locked during the run, so the cleanup self-tests start when the window has loaded rather than on first paint, and screenshots are rendered off-screen.

- **Test-SafeCleanup:** 94 checks passed and 0 known deviations remain; all six earlier deviations are now asserted as correct behaviour. One check was skipped locally: the file-symlink scenario, because this account cannot create symlinks. CI runs it as an administrator and fails if it cannot.
- **Test-SafeCleanupWorker:** 29 checks passed. They cover the read-only preview, the worker refusing unapproved or junction-routed requests, an exact stop at a safe boundary, one cleanup at a time (including direct and legacy callers), stopping when the app disappears, an injected failure, and a killed worker. The test also runs the restart report through the real app (9 checks) and the close-dialog race (4 checks).
- **-CleanupSelfTest:** 36 checks passed, from both the repository and a freshly extracted release ZIP:
  - 20,050 files deleted in about 20 s; the longest UI pause was 103–140 ms
  - declined confirmation, user stop after exactly 200 files, injected failure after 100, worker crash after 50 (reported as interrupted, no resume), window close after 30
- **Mutation checks:** all three were caught. They were run on scratch copies:
  - deleting the root folder
  - listing through junctions
  - removing the real-location check on the handle
- **Existing suites:** the fixture suites (36/31/12/38/10/22 checks), release consistency (12) and the package build (39 allow-listed entries) all passed.
- **Not run locally:** `-ProgressSelfTest`, `-SelfTest`, `-MaintenanceSelfTest`, `-MaintenanceCancelSelfTest` and `-CompanionSelfTest`. They wait for the window's first paint, which does not happen while the session is locked. CI runs `-ProgressSelfTest`.

Windows PowerShell 5.1 on Windows 11, November 8, 2026.

- **22 progress UI checks:** real WPF launch from Today through Start new scan, automatic page change, immediately visible pinned progress/cancel, estimated percentage and current work from a disposable worker, advancing elapsed time, working animation, pinned geometry while scrolling, stale-update warning, global cancellation, action restoration, cancellation without false 100%, dismiss, controlled worker failure, visible failure state, unknown-duration animation, verified completion and no forced cancellation for destructive work.
- **38 storage/Today/monitor assertions:** the existing 36 plus current-location/total progress and bounded running percentages.
- **10 companion-worker checks:** the existing 9 plus completed percentage/update-time schema.
- Five extracted-package WPF checks cover ProgressSelfTest, the original nonempty-fixture storage scan, MaintenanceSelfTest, MaintenanceCancelSelfTest and CompanionSelfTest. Rendered running, cancelled, failed and application-measurement states were inspected.
- Parser, ZIP source matching and runtime-data exclusion checks are included. Windows CI now also runs ProgressSelfTest. No cleanup or real uninstall was required to reproduce this UI defect; disposable progress/failure workers test its lifecycle without touching user files.

Reproduce the reported UI issue regression with:

    powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File C-Drive-Space-Analyzer-UI.ps1 -ProgressSelfTest

## Baseline validation retained from 1.5.0

Windows PowerShell 5.1 on Windows 11, November 8, 2026. A total of **142 fixture/integration/lifecycle checks passed**, plus four extracted-package WPF application checks and rendered layout inspection.

- **36 Today/storage/monitor checks passed:** recursive logical sizes and categories, caps/partial coverage, junction protection, no mutation, settings defaults/validation, baseline handling, low-space priority, synthetic 21 GB runaway-log detection, same-severity suppression, configurable thresholds, snooze, bounded 60-check history and non-mutating task WhatIf.
- **9 companion-worker checks passed:** exact measured bytes, CSV/HTML/JSON/status exports, HTML encoding, quick-check baseline, monitoring stays off and actionable missing-program failure.
- **6 native task lifecycle checks passed:** limited permission, exact installation-bound scheduled action, enabled persistence, actual background execution with a drive-only fixture, verified task removal and disabled persistence. The tests removed their temporary tasks; monitoring was not permanently enabled.

- **39 existing maintenance assertions passed:** registry metadata, external-drive sizes, command parsing and safety, temp/shortcut detection, junction protection, old storage measurement/cleanup, actual disposable-file recycling and a harmless fixture uninstaller.
- **40 program-review assertions passed:** mirrored registration merge and alias retention, genuine distinct scopes/paths/versions, sampled inactivity and unknown usage, shared runtime advice, numeric sizes, natural versions, literal search, all ten sort fields, folder ownership/reinstall guards, separate older-version residue handling, shared registry protection when a newer version remains, actual disposable-folder recycling, changed-tree rejection, verified registry backup/removal/restore with text/integer/binary/multi-string values, and overwrite refusal.
- **12 worker integration assertions passed:** corrupt settings/history handling, recommendation/sort fields, exports, repeated refresh, failure diagnostics, empty request, persistent Keep enforcement and a harmless WinGet stub enforcing the exact read-only argument list. No public update source was contacted during this test.
- Application UI self-tests cover completed maintenance scans, unmatched/cleared name searches, both sort directions for every displayed program column, safe bulk selection, cancelled review, and clean exit. Separate tests cover scan cancellation/control restoration and nonempty original storage results.
- Extracted 1.5.0 ZIP checks passed for MaintenanceSelfTest, MaintenanceCancelSelfTest, SelfTest with a nonempty 2 MB fixture, and CompanionSelfTest. The last checks Today/maximized startup, app-storage rows, quick-check persistence, monitoring-off state and action locking. Rendered Today, Application storage and Quiet monitoring screens were inspected; readable columns and selection/disabled states were verified.
- Parser/XAML loading and extracted release package checks are included in release verification.
- The ZIP had empty runtime History/Reports folders; source ignore rules reject inventories, reports, registry backups and local secrets. GitHub Actions is configured for Windows parser and non-destructive regression/worker checks. Native UI, task lifecycle and fixture removal checks remain explicit local verification.

No real installed application was uninstalled, and no user's application registry key was removed. Removal tests used unique test-owned keys and disposable folders; test keys were restored, verified and then removed by the fixture harness. Real vendor UAC/child-process behavior still depends on that vendor.

Notification condition selection/suppression and actual task execution were tested; delivery under every Windows notification policy or Do Not Disturb setting was not. Measurements report logical sizes and bounded known-location coverage; they do not guarantee physical or recoverable bytes. The 21 GB alert test used synthetic metadata, not a large allocated file. Quiet monitoring is opt-in and never cleans.

Coverage is bounded to known app locations and exact registry names; the scanner cannot guarantee complete ownership attribution everywhere. Machine/system/shared keys remain protected. Usage sampling cannot reconstruct a true historical last-used date. The optional live WinGet source lookup is not claimed as tested against every source/network environment.

Reproduce from the application folder:

    powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File Tests\Test-Maintenance.ps1 -TestDirectory C:\Path\To\DisposableTests -VerifyRecycle -VerifyUninstallFixture
    powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File Tests\Test-ProgramReview.ps1 -TestDirectory C:\Path\To\DisposableTests -VerifyRemoval
    powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File Tests\Test-Worker.ps1 -TestDirectory C:\Path\To\DisposableTests
    powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File Tests\Test-StorageCompanion.ps1 -TestDirectory C:\Path\To\DisposableTests
    powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File Tests\Test-CompanionWorker.ps1 -TestDirectory C:\Path\To\DisposableTests
    powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File Tests\Test-QuietSchedule.ps1 -TestDirectory C:\Path\To\DisposableTests
    powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File C-Drive-Space-Analyzer-UI.ps1 -MaintenanceSelfTest
    powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File C-Drive-Space-Analyzer-UI.ps1 -MaintenanceCancelSelfTest

Use -SelfTest -SelfTestTarget C:\Path\To\FixtureContainingAtLeast1MB for the storage UI regression. Release ZIPs exclude runtime history, reports, backups and test fixtures.

Use -CompanionSelfTest -SelfTestTarget C:\Path\To\FixtureContainingAtLeast1MB for the new WPF screens and worker flow. It isolates settings, never enables monitoring and saves layout previews under its test-only History/Companion-Test directory. Always supply absolute fixture paths to background UI tests.
