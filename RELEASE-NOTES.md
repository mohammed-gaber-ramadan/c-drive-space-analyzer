# C Drive Space Analyzer 1.7.0

## 1.7.0 private preview 2: Scan to action

Package: `C-Drive-Space-Analyzer-v1.7.0-preview2-private.zip`, for the GitHub prerelease `v1.7.0-preview.2`. This is a **private preview** of 1.7 for testers, not the final 1.7.0 release; **v1.6.1 remains the latest stable release**. It contains everything in private preview 1 plus the changes below, and was checked on one machine (see Known limits). The app says "private preview 2" in its window title and on the About page. The final 1.7.0 will use the same version number without that marker.

### What's new since private preview 1
- **Clearer Today results.** The two lists after **Scan C: drive** are now visibly different: **Top space consumers** (where the space is; large does not mean safe to delete) and **Eligible for Safe Cleanup** (what the Safe Cleanup policy recognizes). A broad row such as `C:\Users` shows the largest folder the same scan found inside it, with **View finding** and **Open folder**, and every row says how it relates to Safe Cleanup. Nothing new is measured.
- **Findings → App storage.** On Findings, **View app storage** opens Application storage with the app already selected, when the newest saved program inventory ties the selected folder to exactly one app (the same rules as Today's *Likely app*). Otherwise the button stays disabled and says why. Nothing is measured until you click **Measure selected app**.
- **Scan scope and coverage on Today.** Above the two lists, three lines say what the last scan covered, when it finished and what it could not read, taken only from that scan's own record. Missing details say "unavailable" or "not recorded" instead of guessing. Results kept from an earlier scan are labelled as such.
- **Today resets after Safe Cleanup.** After a Safe Cleanup run, Today hides the results measured before the cleanup and shows the cleanup outcome with a link to its report. A new scan starts only when you click **Scan C: drive**.
- **Top growing locations are more honest.** Increases under 0.5 MB are listed neutrally as small changes in exact bytes and are not counted as growth. When the newer watched-folder check is a day or more old, the card says how old it is. **Open folder** stays unavailable for a folder that no longer exists or is a link, also after another operation finishes.
- **Which apps use the files Safe Cleanup left in place.** After a cleanup result is shown, the results card can name the apps Windows Restart Manager reports using the files the run recorded as in use, with one step ("Close <App> normally, then choose Review again."). Files used by Windows say they usually clear after a restart. The check is read-only and bounded (up to 50 of the recorded files, a few seconds), re-checks each file before asking, and says plainly when coverage is partial or the check is unavailable. **The app never closes, stops or restarts another program**, and the cleanup totals, Review again and every deletion safety check are unchanged.

Nothing here adds a way to delete anything. The Safe Cleanup allow-list, action-time revalidation, audit, recycling, registry and uninstall paths are unchanged.

### Later, not in this preview
- A prompt **before** cleaning that names apps holding files (Check again / Clean what's available now), program-specific steps for sync apps and browsers, and a runaway-log warning for Google Drive logs are planned for a later increment.
- The **treemap**, opening App storage from Today's *Likely app* label, and app-level next actions beyond Open folder are not built yet.

### Trying it
1. Close any running copy. Extract the ZIP to a new folder and run `Run C Drive Space Analyzer.cmd`.
2. On Today, click **Scan C: drive** and look at the two lists and the summary lines above them. Select a large folder on Findings and try **View app storage** (it needs **Refresh programs and leftovers** once).
3. To see the in-use explanation, run Safe Cleanup on a location while an app that writes there is open.
4. Please report anything that looks wrong or overclaims.

### Upgrading from 1.6.1 or private preview 1
Your data folder (`%LOCALAPPDATA%\CDriveSpaceAnalyzer`) is used as is: no migration, and settings and history stay valid. If you extract into a **new** folder, first click **Disable monitoring** on Quiet monitoring in the old copy, then turn it on again in the new one.

### Known limits
- Only the in-use files the cleanup run recorded as examples (up to 20 per location) can be checked, so the app list may not cover every file left in place. Real third-party apps (OneDrive, browsers, sync clients) and Windows services holding files were not part of the automated checks.
- Today's scan results are kept for the current session only.
- Checked at 100% display scaling only, on one Windows 11 machine with fixtures. Not yet checked at 150%, on a clean Windows VM or against a long real-world history.

## 1.7.0 private preview 1: See what changed

Package: `C-Drive-Space-Analyzer-v1.7.0-preview1-private.zip`. This is a **private preview** of 1.7 for testers, not the final 1.7.0 release. It contains the three Today increments below and was checked on one machine (see Known limits). The app says "private preview 1" in its window title and on the About page. The final 1.7.0 will use the same version number without that marker.

### What's in this preview
Three increments on **Today**, each read-only, each below the Scan C: drive card:
- **C: free-space trend.** How C: free space changed between the first and the last *saved* measurement (full-scan snapshots and watched-folder checks): the amount and direction, the period, the free space at each end, the time of the last measurement and a small chart. It says when there is no measurement, only one, or a gap of more than 7 days, and counts any saved records it skipped as unusable.
- **Top growing locations.** Up to three watched locations with the largest measured increase between the last two saved watched-folder checks, with their sizes and the time of both checks. A location counts only when it was measured completely in both checks. "No comparable checks yet", "No growth found" and partial results are different messages. Each row has **Open folder**.
- **Likely app.** Under each growing location, a separate grey box names a *likely* application, with one line of evidence, only when App storage's existing app-to-location links point to exactly one program. Otherwise it says "not named" and why (shared, ambiguous, name only, unmapped, incomplete, link). It is an inference, never proof, and it never changes the measured numbers.

Nothing here adds a way to delete anything. Safe Cleanup, recycling, registry and uninstall paths are unchanged from 1.6.1.

### Later, not in this preview
- The **treemap** with breadcrumbs (1.7 increment 2) is not built yet.
- Recommendations beyond the "Likely app" label, a wider test group and a public release are later. The preview is meant for private testing only.

### Trying it
1. Close any running copy. Extract the ZIP to a new folder and run `Run C Drive Space Analyzer.cmd`.
2. The trend and growth cards need saved data. Run **Scan C: drive** on Today at least twice on different days (or a Full storage analysis), and for growth turn on quiet monitoring and run **Check watched locations** twice. For a "Likely app", also use **Refresh programs and leftovers** once.
3. Please report anything that looks wrong or overclaims.

### Upgrading from 1.6.1
Your data folder (`%LOCALAPPDATA%\CDriveSpaceAnalyzer`) is used as is: no migration, and settings and history from 1.6.1 stay valid. The preview keeps the 1.6.1 settings format; it only reads existing history. If you extract into a **new** folder, first click **Disable monitoring** on Quiet monitoring in the old copy, then turn it on again in the new one.

### Known limits
- The trend and growth cards show nothing useful until at least two saved measurements (or two watched-folder checks) exist.
- Growth compares only the last two checks, because the app keeps location sizes for exactly two.
- The "Likely app" is an inference from existing app-to-location links, not proof that the app caused the growth.
- Checked at 100% display scaling only, on one Windows 11 machine with fixtures. Not yet checked at 150%, on a clean Windows VM or against a long real-world history.

## 1.6.1: Scan → understand → act

Package: `C-Drive-Space-Analyzer-v1.6.1.zip`. The owner tested the candidate and accepted it on 2026-11-19. Open the app, scan C:, see what is taking up space, and know what to do next, without leaving Today.

### What's new
- **One-click Scan C: drive on Today.** It runs the same read-only scan as Full storage analysis, using your saved scan settings (Settings > Scan preferences). Progress and **Cancel scan** appear at the top of the window, and you stay on Today. **Advanced scan options** opens Full storage analysis for one-off changes.
- **Two ranked lists when the scan finishes:**
  - **What uses the most space:** the five largest areas, with name, size and path. A folder inside a larger listed folder is marked "Part of … above - not extra space", and these sizes are never added together.
  - **Safe cleanup options:** only locations the existing Safe Cleanup rules allow. The total reads "Up to … in N locations" and counts a location inside another one once.
- **A next step on every result:**
  - **Open folder** opens exactly that folder.
  - **View finding** selects that row on Findings.
  - **Review cleanup** ticks only that location on Safe Cleanup and starts nothing. You still review, confirm, and every safety check runs again before anything is deleted.
- **Calmer coverage wording.** When some folders can't be read (normal for Windows system folders without administrator rights), Today says "Scan complete. Some folders couldn't be read. Results reflect the locations scanned." The number of skipped folders is in the details line. A cancelled or failed scan keeps its own wording and colour.
- The scan report CSV has a new last column, `Bytes`. Each scan folder also gets a small `Scan-Summary.json` (coverage and options).

### Upgrading from 1.6.0
Close the app, then extract 1.6.1 over the old folder. Your data folder (`%LOCALAPPDATA%\CDriveSpaceAnalyzer`) carries over unchanged and there is no migration. Quiet monitoring keeps working, because its task belongs to that app folder. If you extract into a **new** folder instead, first click **Disable monitoring** on Quiet monitoring in the old copy, then turn it on again in 1.6.1. To go back, extract 1.6.0 again; it ignores the new report files.

### Known limits
- Today's scan results are kept for the current session only. After a restart, scan again (or open the earlier report under Reports & History).
- Checked at 100% display scaling only. Not yet checked at 150% or on a clean Windows VM.
- On real drives, "What uses the most space" is led by broad areas (Users, Windows, ProgramData). A drill-down view is planned for "See what changed".

## 1.6.0

Package: `C-Drive-Space-Analyzer-v1.6.0.zip`. The owner tested it as private release candidates rc1 and rc2 and accepted it on 2026-11-17. The results page below was added after rc1 testing.

### What you get
- **A clear Safe Cleanup result.** When a cleanup ends, the Safe Cleanup page shows the result instead of a message box:
  - the outcome: completed, completed with items remaining, stopped, failed or interrupted
  - files and data deleted, duration, and the measured free-space change, with the review's estimate shown separately
  - each location's deleted files, remaining size, files that could not be removed, and skipped links
  - why items remain: recorded examples sorted into in use, access denied, skipped for safety and unknown. The examples are a sample (up to 20 per location) and are never presented as totals.
  - why links are skipped (they are never followed), and what you can do next
  - **Review again** for locations with items left. It uses the same review, confirmation and safety checks; nothing is forced.
  
  The cleanup list underneath shows what is left. An earlier run that the app did not see finish is shown the same way at the next start.
- **Much faster full scans.** On the owner's PC, a read-only scan of all of C: went from about 13 minutes to under a minute, with live progress throughout.
- **Safe Cleanup in the background.** The window stays responsive. You see live progress, can **Stop after current file** at any time, and get an honest result: the estimate, bytes deleted and free-space change are kept separate. Deletion is about 1.7× faster. Every file is still checked again just before it is deleted, and links are never followed.
- **A Settings page.** Scan preferences, one shared set of warning thresholds (scans, Today, monitoring and drive cards), and history retention, all checked as you type.
- **Your data is kept apart from the app.** Settings, history, Keep decisions, registry backups, audits and reports now live in `%LOCALAPPDATA%\CDriveSpaceAnalyzer`. Extracting a new version no longer replaces them.

### Upgrading from 1.5.x
1. In the old version, open **Quiet monitoring** and click **Disable** if monitoring is on.
2. Keep a copy of your old app folder (or extract 1.6.0 into a new folder).
3. Start 1.6.0, either extracted over the old folder or from a new folder:
   - **Over the old folder:** on first start it copies your earlier settings, history, Keep decisions, registry backups and reports into the data folder once. Every copy is verified, a backup is kept under `Migration\Backup-<time>`, and the old files are left untouched. The package contains no `Settings.json`, so your old one survives the extraction.
   - **From a new folder:** use **Settings > Import from an earlier app folder** and pick the old folder.
4. Check **Settings > Data and retention**. It shows the data folder and the migration status. If it says the migration is incomplete (for example, a file was in use), close the program using it and click **Retry**. Until then, old snapshots and reports are not removed.
5. Turn quiet monitoring on again from 1.6.0 if you use it.

### If something goes wrong
- **Go back to 1.5.1:** run your copy of the old folder. It still has its own settings and history, because 1.6.0 only reads from it. Changes made in 1.6.0 stay in the data folder and are not visible to 1.5.1.
- **Start the data folder again:** close the app and rename `%LOCALAPPDATA%\CDriveSpaceAnalyzer` (do not delete it). On the next start, 1.6.0 creates a new data folder and imports again from the app folder it runs from.
- **Interrupted cleanup:** if the app or PC stops during Safe Cleanup, the next start reports what is known. Unknown amounts are labelled "Unknown", and cleanup never resumes on its own.

**Details by change** (roadmap increments 1.6.2–1.6.6) follow.


### Settings page and your own data folder (roadmap 1.6.6)
- **New Settings page** in the sidebar, with three sections:
  - **Scan preferences:** minimum folder size, drill-down depth, large-file size, number of large files.
  - **Shared warnings:** critical and low free space, log, cache, growth GB and growth %.
  - **Data and retention:** snapshots and reports kept, the data folder with an Open folder button, and the migration status.
- **One set of warning thresholds:** full scans, Today, quiet monitoring and the drive-card colours now use the same values. The drive cards' former fixed 10 GB and 20 GB limits are now settings with the same defaults. The Quiet monitoring page shows them read-only and links to Settings. Its schedule, watched locations and notifications stay on that page.
- **Editing:**
  - Values are checked as you type, with the message beside the field, and Save stays disabled until everything is valid.
  - An unsaved-changes indicator, Discard changes, and Reset defaults (asks first).
  - Saving or resetting never starts a cleanup, never turns monitoring on or off, and never touches history, registry backups or Keep decisions.
- **Your data now lives in `%LOCALAPPDATA%\CDriveSpaceAnalyzer`** instead of beside the app, so extracting a new version no longer replaces your settings. This covers settings, history, Keep decisions, registry backups, audits and reports.
  - **First start:** the earlier data is copied once from the app folder. Every file is checked, a backup copy is made, and the originals are left untouched. Nothing already in the new folder is overwritten.
  - **Conflicting thresholds:** if your full-scan and monitoring settings used different values for the same warning, both are kept and the Settings page asks you to choose once.
  - **App in a different folder:** an earlier copy of the app in another folder can be imported from the Settings page.
  - **Extracting over the old folder:** the package no longer contains `Settings.json` or `Maintenance-Settings.json`. Extracting this version over an earlier folder therefore keeps your earlier files, and the first start imports them.
  - **Out-of-range values:** an earlier value outside today's ranges (for example keeping 2,000 snapshots) is used as the nearest allowed value, never replaced by the default.
  - **Files in use:** a file that cannot be copied because it is in use is listed on the Settings page, and the app still starts. Importing from the same folder later copies it.
  - **Earlier settings that cannot be read:** if the earlier `Settings.json` is in use or damaged, the app still starts but does not guess your retention limits. Automatic removal of old snapshots and reports is paused, the Settings page says the migration is incomplete, and the app reads the file again at every start (or with **Retry**). Saving your settings on that page also ends the pause; Reset, importing another folder or the earlier file disappearing do not. Removal is also paused while the data folder's own `Settings.json` cannot be read, instead of using defaults. A backup is mentioned only when it was verified. (Fixes issue #12, found before release.)
  - **Monitoring state:** if the earlier settings had monitoring on but no task exists for this app folder, the Quiet monitoring page says so, instead of showing it as running.
- **The CLI, workers and scheduled monitoring** use the same data folder. A monitoring task enabled from this version names it explicitly.
- **Development:** new data-folder and migration tests (`Tests/Test-AppData.ps1`, `Tests/Test-MigrationRetention.ps1`) and a Settings UI self-test (`-SettingsSelfTest`), both in CI. Self-tests always use a disposable data folder.
### Background Safe Cleanup (roadmap 1.6.2)
- **Background worker:** Safe Cleanup now runs in a background worker (`SafeCleanup-Worker.ps1`). A read-only review measures the selection before confirmation, so the window stays responsive. In a 20,050-file test the longest UI pause was about 0.4 s.
- **Activity panel:** shows the current location, files deleted, elapsed time and an estimated percentage. Completion, stopped and failure results are reported honestly; a partial result never shows 100%.
- **Stopping:** **Stop after current file** stops cooperatively between files. Closing the window asks first, then waits for the worker to stop. If the app disappears, the worker stops by itself. The cleanup worker is never force-terminated.
- **Revalidation in the worker:** the worker repeats every safety check itself, without relying on the UI. It normalizes and de-duplicates the selection, requires exact approved roots with no link in the path, checks each file again just before deletion, and never follows or unlinks links.
- **Correlated audit records:** each run records start and finish records for every location, including failures and partial outcomes. Runs that never finished are reported once at the next start, with unknown amounts labelled, and are never resumed.
- **Fixed (all six deviations recorded by the 1.6.1 tests):**
  - the audit is now written before deleting
  - free-space change is measured for each location separately
  - folders that cannot be read are reported
  - deletion uses the validated, normalized path
  - duplicate selections are cleaned once
  - skipped links are counted separately from failures
- **Run results:** a run that refused part of its request now reports "Partial", and the estimated total covers only accepted locations.
- **Hardening from the separate review:**
  - Files and emptied folders are deleted through a verified Windows handle. This closes a window between the safety check and the deletion, and stops an empty folder outside the root being removed through a swapped parent junction.
  - A stop request is honoured while a large folder is still being listed.
  - Run totals stay correct even if an audit record cannot be written.
  - The legacy window takes the same one-at-a-time lock, and its results are not reported twice.
  - Closing the window right as cleanup finishes no longer raises an error.
  - Files removed by their own app are counted as vanished, not as link refusals.
- **Legacy UI:** the legacy WinForms clean action uses the same shared run.
- **New tests:** `Tests/Test-SafeCleanupWorker.ps1` and the `-CleanupSelfTest`/`-CleanupRestartSelfTest` UI self-tests. `Tests/Test-SafeCleanup.ps1` now asserts the corrected behaviour.

### Faster Safe Cleanup (roadmap 1.6.5)
- **Faster deletion loop:** the cleanup worker now lists and deletes in compiled C# instead of running PowerShell code for every file. Measured on disposable fixtures on the owner's PC (see `TEST-RESULTS.md`): a 20,000-file cleanup took 10.5 s instead of 17.4 s inside the cleanup code (1.7× faster), and 11.7 s instead of 20.7 s for the whole background worker run (median of 5). Listing the files before deleting went from 2.8 s to 0.2 s. Folders full of locked files, antivirus scanning and slower disks limit how much of this shows on a real Temp folder.
- **Same checks for every file:** each file is still opened without following a link, its real location is verified inside the approved folder from the open handle, and it is deleted through that same handle. That code (`TryDelete`) is unchanged.
- **Stopping:** the stop request is checked before every file, as before, now inside the C# loop. Stop after current file, closing the window and the app disappearing behave as before.
- **Unchanged:** progress in the activity panel, the correlated audit records, the three separate byte numbers (estimate, deleted, free-space change), the interrupted-run report and "never resumes".
- **New development checks:** `Tests/Test-SafeCleanupFastMode.ps1` runs the safety cases against the worker's fast mode, with the tricky item part-way through a batch of files, and `Tests/Benchmark-Cleanup.ps1` measures speed and stop latency on generated disposable files only.

### Faster single-pass scans (roadmap 1.6.4)
- **One walk:** each area of a scan is now walked once (`Modules/ScanInventory.psm1`). Folder totals, known locations, drill-down levels, the exhaustive folder tree and the largest files all come from that single listing, instead of re-reading overlapping folders for each step. On the owner's PC:
  - the 20,355-file reference fixture: 9.25 s → 2.18 s (median of 5)
  - a full read-only scan of C: (about 252,000 folders and 959,000 files): 802 s → 47 s
- **Live progress during long folders:** the activity panel shows folders, files and gigabytes measured so far, updated at least about every half second while folders are being listed (the longest real-drive gap after startup was 0.48 s, down from 95 s). Percentages never go backwards, and 100% still appears only after the report has loaded.
- **Fixed:**
  - an unreadable folder is counted once as an access issue, not once per overlapping measurement
  - a scan limited to chosen folders searches large files only inside those folders, instead of the whole C: drive
  - in exhaustive mode, the percentage no longer briefly drops back (5% to 3%)
- **Unchanged:**
  - findings and their sizes on the verified fixtures, classification and cleanup eligibility
  - report formats, links (still never followed) and cancellation
- **Measurement notes:**
  - Sizes now come from the folder listing itself.
  - Paths longer than 260 characters are measured instead of depending on the system's long-path setting.
  - A file that is being written while it is scanned can show a slightly older size.
- **Memory:** the scan keeps one small record per folder, for the duration of the scan only, and never uses it for cleanup decisions. This costs memory:
  - real drive: peak working set rose from 139 MB to 237 MB (the inventory itself is at least 40 MB for 252,000 folders)
  - reference fixture: from 164 MB to 199 MB, mostly the one-time compile of the built-in C# lister

### Development: scan benchmark harness (roadmap 1.6.3)
- **Not part of the app:** `Tests/Benchmark-Scan.ps1` is a development-only tool and is not packaged. Production scan behaviour is unchanged.
- **What it measures:** it runs the real scan process the way the dashboard does, against a generated disposable folder tree. It records duration, startup time, peak memory, CPU time, progress freshness (the longest time with no new progress) and how quickly a cancelled scan stops.
- **Independent verification:** every finding and byte total is checked against the tree's own manifest. It also checks that links are never followed, unreadable folders are reported, and the tree is unchanged afterwards.
- **Baseline:** this establishes the numbers that the single-pass engine (1.6.4) must match for totals and beat for speed. See `TEST-RESULTS.md`.

### Earlier unreleased fixes

- Fixed `History\Cleanup-Audit.jsonl` so it holds one JSON object per line (previously multi-line records). It now rotates at 5 MB with one previous file.
- Fixed Settings.json being overwritten with defaults whenever it lacked a key (a strict-mode property read fell into the rewrite path). Missing keys are now filled in memory, and an unreadable file is left untouched.
- Scan HTML reports now encode paths and reasons in the "Why is C: full?" and summary sections. A folder such as `A & B` no longer corrupts the report.
- The Findings search box matches literally. Characters such as `[` or `*` no longer cause errors or act as wildcards.
- Each scan writes exactly one history snapshot. Old `Scan-*`, `Companion-*` and `Maintenance-*` report folders (30 per kind) and snapshots (60) are pruned. Both limits are configurable in Settings.json, and `0` keeps everything.
- Release packages use an explicit allow-list (no developer tooling, agent notes or test fixtures) and verify archive contents. CI also checks release-version consistency.
- New fixture tests: Test-ReportsAndRetention.ps1 (21 checks) and Test-ReleaseConsistency.ps1.

## 1.5.1

- Fixed Start new scan running in the background while leaving Today open and hiding the full-scan progress/cancel controls.
- Added a pinned activity panel outside scrolling pages for full scans, watched-folder checks, app storage, program/leftover scans and reviewed cleanup.
- Shows animated activity, estimated stage percentage, current work, elapsed time and read-only cancellation. Incomplete/failed work never shows 100%.
- Added stale-update feedback and persistent complete/cancel/failure states, with a Dismiss control after work ends.
- Fixed disabled sidebar buttons switching to unreadable pale Windows backgrounds.
- Added 22 real WPF progress/scroll/cancel/failure checks and CI coverage; existing UI workflows retained.

## 1.5.0

- Today opens maximized with live free space, baseline/change evidence, up to three next actions and recent checks.
- Selected applications gain bounded storage details: installation, app data, recognizable caches/logs, paths, association evidence, coverage and CSV/HTML/JSON exports.
- Opt-in quiet monitoring checks selected hotspots using a limited-permission Windows task; thresholds, interval, snooze, disable and new/escalated-alert notifications are configurable.
- Read-only workers keep the interface responsive with elapsed activity, cancellation and a shared action lock. No automatic cleanup or uninstall.
- Monitoring task registration/run/removal verified against Windows' native task service; no permanent monitoring enabled during release testing.
- Existing partition analysis, multi-item cleanup, search/sort, uninstall, Keep decisions and reviewed leftovers/registry restoration retained.
- New fixtures, worker integration checks, native task lifecycle verification and rendered WPF self-tests; private GitHub source project with Windows CI and runtime-data exclusions.

## 1.4.0

- Merges mirrored registry-view duplicates while preserving real separate installations, scopes and versions.
- All program columns now use explicit sorting; size is numeric and versions sort naturally (2.10 after 2.9).
- Clearly labeled literal name/publisher search and review-recommendation filter.
- Review recommendations for older coinstalled versions and sampled inactivity; shared runtimes receive dependency advice.
- Optional confirmed read-only WinGet update query; no automatic installs or agreement acceptance.
- Captures uninstall identity/location before launching the vendor, then checks known installation/AppData/ProgramData paths and exact app-specific user/machine registry keys.
- Retained app folders can be explicitly recycled after fingerprint/ownership checks. They are excluded from bulk file selection.
- Exact current-user registry residues can be backed up, verified, removed and restored through the interface. Shared/system/machine keys remain inspection-only.
- Persistent Keep decisions enforced by the worker; reviewed removal, inspect and restore actions on Leftovers page.
- Added regression coverage for duplicate identity, every sort column, recommendations, folder recycling, registry backup/removal/restore, Keep protection and a stubbed read-only update query.

## 1.3.0

- Installed Programs page with search, registered sizes, install drive/path, and reviewed vendor/MSI uninstall.
- Supported Windows Settings fallback for Store apps and unsupported/ambiguous registrations.
- Automatic inventory/leftover refresh after the vendor process exits; evidence-based removal verification.
- Temp Files and Leftovers page: old temporary files, broken fixed-local shortcuts and exact-name AppData residue.
- Explicit former-program-name lookup for older uninstalls.
- Multi-select eligible file recycling with full-path confirmation, revalidation, audit and per-file failures.
- Background workers, cancellation and a shared operation lock across storage and maintenance actions.
- Modular inventory/uninstall/discovery/policy code, separate XAML pages and reproducible regression scripts.
- Exact cleanup-root allow-list replaces unsafe generic Cache-folder eligibility, excluding OneNote working data.
- New JSON/CSV/HTML maintenance exports; personal reports/history excluded from release ZIP.
- Fixed an older large-file owner-expression error that silently dropped file results.
- 39 fixture assertions, nine worker integration assertions, maintenance UI/cancellation checks and original storage UI regression passed.

## 1.2.0

- checkbox-based selection for one or multiple cleanup items
- Select All and Clear Selection controls
- separate Review and Clean All action
- consolidated batch preview with location count, file count, and estimated reclaimable space
- nested-path deduplication prevents double counting and duplicate cleanup
- combined before/after free-space verification with per-location audit history
- passed cleanup-handler fixture test and end-to-end UI self-test

## 1.1.4

- fixed null `.Trim()` failure when a successful scan produced an empty error file
- waits for redirected streams to finish before reading the child-process exit code
- validates all required UI controls with descriptive failures
- UI timer errors are contained, logged, and cannot tear down `ShowDialog`
- added and passed an end-to-end UI self-test covering scan, completion, report load, and close

## 1.1.3

- fixed `Stream was not readable` when GUI scans redirect process output
- GUI progress now uses a separate status channel from console progress
- progress-file write failures are isolated and can never terminate analysis
- validated hidden redirected execution with exit code 0 and complete reports

## 1.1.2

- fixed the long-scan large-file collection failure near the final scan stage
- completed a full default C: validation scan through report generation
- scan-process errors are now captured and shown with their actual details
- added a reliable DriveInfo fallback for capacity and percentage calculations

## 1.1.1

- removed corrupted non-ASCII navigation and footer symbols
- application opens maximized
- all non-cancel controls are locked during scanning
- live stage percentage, status message, elapsed time, process ID, and heartbeat
- clearer failure and cancellation states
- centered drill-down depth selection

## 1.1.0

- new professional Windows 11-style WPF dashboard
- responsive background analysis with safe cancellation
- sidebar navigation and drive health/capacity cards
- searchable findings table and dedicated Safe Cleanup page
- report/history browser and About page
- clearer cleanup eligibility and before/after verification

## 1.0.1

Fixes:

- results table now populates reliably after a scan
- recognized safe caches/logs now classify correctly on ordinary Windows paths
- cleanup-eligible locations are visibly marked and highlighted

## 1.0.0

Initial local-only Windows 11 release.

Highlights:

- one-click Windows launcher and PowerShell source
- C: capacity/free-space summary and recursive folder investigation
- user profile, AppData, OneDrive/Google Drive logs, temporary data, Microsoft Store data, developer cache, and Windows storage checks
- bounded top-N large-file metadata scan
- configurable thresholds in `Settings.json`
- historical JSON snapshots and previous-scan growth detection
- OneDrive log anomaly detection
- read-only HTML/TXT/CSV reports and plain-English diagnosis
- conservative safety classifications and access-denied resilience

No files are deleted by this release.
