# Validation - 1.5.1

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
