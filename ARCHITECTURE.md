# C Drive Space Analyzer 1.6.1 - architecture

Windows PowerShell 5.1 and WPF; no downloaded runtime or third-party packages.

| Component | Responsibility |
|---|---|
| Run C Drive Space Analyzer.cmd | One-click STA launcher |
| C-Drive-Space-Analyzer-UI.ps1 | Existing dashboard, storage worker, results, shared operation lock (`Test-AnyOperationActive`) |
| SafeCleanup-UI.ps1 | Safe Cleanup flow: preview, confirmation, background clean, cooperative stop, window-close handling, startup report of unreported runs |
| SafeCleanup-Worker.ps1 | Background Safe Cleanup process (Preview/Clean), status JSON, stop request, parent-process check, run mutex |
| Modules/SafeCleanup.psm1 | Action-time validation, normalization/de-duplication, handle-based deletion (`CdsaSafeDelete`: opened without following a final link, real location verified inside the root, deleted through the same handle), C# listing and per-file loop (`CdsaCleanupListing`, `CdsaCleanupLoop`) with a stop signal checked before every file (`CdsaStopSignal`), run mutex, correlated audit, interrupted-run summaries |
| Activity-UI.ps1 | Pinned operation state/progress, elapsed/stale heartbeat, cancellation routing and completion feedback outside scrollable pages |
| C-Drive-Space-Analyzer.ps1 | Storage analysis, large folders/files, history, HTML/TXT/CSV exports |
| Modules/ScanInventory.psm1 | Single-pass, scan-scoped folder inventory (`CdsaScanInventory`): one directory listing per folder, totals, child ranking, large-file candidates; never deletion authority |
| Modules/AppData.psm1 | Per-user data folder (`%LOCALAPPDATA%\CDriveSpaceAnalyzer`, `CDSA_DATA_ROOT` for tests), the one settings model (definitions, validation, atomic save), one-time copy-only migration and the conflict choice |
| Settings-UI.ps1 / Views/Settings.xaml | Settings page: scan preferences, shared warnings, data and retention, sticky Save/Discard/Reset bar |
| Modules/CleanupPolicy.psm1 | Exact current-user cleanup roots and reparse-ancestor checks |
| Modules/HistoryRetention.psm1 | Retention for app-generated report folders and scan snapshots |
| Modules/ProgramMaintenance.psm1 | Canonical inventory with registration aliases, uninstall intent capture/launch, temp/shortcut discovery and recycling |
| Modules/ProgramReview.psm1 | Natural/numeric sort, literal search, sampled usage/recommendations, app-specific residue discovery, reviewed folder recycling and registry backup/removal/restore |
| Maintenance-Worker.ps1 | Separate inventory/recycling process, status JSON, snapshots and reports |
| ProgramMaintenance-UI.ps1 | Programs/Leftovers interaction, review dialogs and operation lifecycle |
| Modules/StorageCompanion.psm1 | Bounded app measurements, Today evidence, snapshots, monitoring settings and owned task lifecycle |
| Companion-Worker.ps1 | Read-only application/quick-check jobs, status and exports |
| Companion-UI.ps1 | Today, app storage and monitoring interaction, shared locking and cancellation |
| TodayScan-UI.ps1 | Today's one-click scan (`Start-Analysis 'Today'`, saved scan settings) and results card; actions only navigate (Open folder, View finding, pre-select for Review cleanup) |
| Modules/ScanResults.psm1 | Pure Today results model: ranked largest areas (overlap labelled, never summed) and cleanup options (policy verdict from the rows, nested locations counted once). Reads the scan's `Bytes` CSV column and `Scan-Summary.json` (SchemaVersion 1) |
| Modules/FreeSpaceTrend.psm1 | Read-only C: free-space trend for Today (1.7): reads saved `History\Snapshot-*.json` and `History\Quiet-State.json`, skips and counts invalid records, merges same-second duplicates, reports gaps of more than 7 days. Pure trend and chart-geometry functions; never writes. Drawn by `Update-TodayTrend` in Companion-UI.ps1 |
| Quiet-Monitor.ps1 | Optional short-lived scheduled process, overlap mutex and new-alert notifications |
| Views/*.xaml | New page layouts |
| Tests/*.ps1 | Disposable-fixture regression and worker integration tests |
| Version.json | Release version used by About and storage snapshots |

Storage analysis, Programs/Leftovers discovery, companion checks and Safe Cleanup run in separate background processes with a shared operation lock. Read-only scans can be cancelled. Safe Cleanup is stopped cooperatively: the UI writes `Stop.request`, and the worker stops before its next file. The cleanup worker also stops if the app that started it disappears. It is never force-terminated. Runs are correlated in `History\Cleanup-Audit.jsonl` (`RunStarted`, `LocationStarted`, `LocationFinished`, `RunFinished`, and `RunInterrupted`/`RunReported` from the UI). Runs without a finish record are reported once at the next start and never resumed. Vendor uninstallers finish/cancel in their own UI; the application never kills them midway. Short-lived processes retain handles so exit codes remain accessible under PowerShell 5.1. Optional scheduled monitoring is separately bounded, read-only and never invokes mutation workers. See DAILY-STORAGE.md for its limits and lifecycle.

Safe Cleanup (1.6.5) lists and deletes in C#. The listing is read one folder per call, so the stop check still runs before every folder. In the worker, the C# loop checks `Stop.request` and the starting app before every file and returns to PowerShell after at most 200 files or about 100 ms for progress and the worker's own check; other callers (the legacy window, tests) use a per-file mode in which their PowerShell stop check runs before every file. Both modes call the same `CdsaSafeDelete.TryDelete` per file, and the counters are updated file by file, so a failure part-way through a chunk never loses a deletion from the audit.

Persistent data (1.6.6) lives in the per-user data folder: `Settings.json`, `Maintenance-Settings.json`, `History\` and `Reports\`, plus `Migration\` (record and backups). Every entry point resolves it through `Modules/AppData.psm1`; scheduled tasks pass `-DataRoot`. The app folder holds only program files, and its shipped `Settings.json`/`Maintenance-Settings.json` are defaults that are imported once. Shared warning thresholds have one source (`Settings.json`). `Read-QuietSettings` overlays them, so Today, monitoring, full scans and the drive cards agree, while `Quiet-Settings.json` keeps the schedule, watches, notifications and snooze.

Storage scans (1.6.4) walk each in-scope area once. The engine works out the smallest set of folders that covers every area it reports on: the top-level areas or `-TargetPaths`, the known locations, the drill-down roots, and the large-file roots (all of `C:` for a full scan, only the targets for a scoped scan). It lists each folder once through `Modules/ScanInventory.psm1`. Folder totals, known-location sizes, drill-down children, the exhaustive folder tree and the largest files are all derived from that one inventory. The inventory holds one record per folder (not per file), lives only in the scan process and is discarded when the scan ends; Safe Cleanup never uses it and re-reads the filesystem itself. Folder links below a root are never followed. Each folder that cannot be listed counts once as an access issue, however many reported areas contain it. Progress comes from the walk itself (folders, files and bytes so far), percentages never go backwards, and only the dashboard shows 100% after the scan process has finished and its report has loaded.

Desktop inventory reads HKLM/HKCU uninstall registrations in 32/64-bit views; Store inventory reads current-user package registrations when available. No Win32_Product, registry editing, service removal, startup-task removal or silent uninstall is used. Incomplete inventory scopes are reported and are not used to infer new uninstall events.

Maintenance traversal is bounded to 100,000 files and 20,000 folders per temporary/shortcut area plus 2,000 findings by default. Inaccessible and reparse directories are skipped. Possible leftover AppData folders require an exact normalized name of an observed disappeared registration or an explicit former-name query. Recorded exclusive app folders can be recycled after individual selection and full tree metadata revalidation. Exact app-specific HKCU keys can be backed up, removed and restored. Machine/shared keys remain inspection-only. Residue discovery is bounded to 100 removed apps/500 findings; each folder tree and registry subtree has its own limits.

Uninstall intent is audited before launch. MSI plans use an exact product GUID with /x and /norestart. Unsupported commands and Store apps route to Windows Installed Apps. Vendor EXEs launch directly with separate arguments; no command interpreter evaluates registry strings. Process exit is followed by inventory refresh, rather than treated as proof of complete removal.

Recycling individually reviewed files preserves recovery through Recycle Bin and does not immediately reclaim disk space. Existing Safe Cleanup continues immediate recovery through explicit handlers. Maintenance and cleanup audit logs are JSONL (one compressed object per line) and rotate at 5 MB with one previous file. Catalog replacement keeps one previous copy. Each scan writes one history snapshot. Modules/HistoryRetention.psm1 prunes the app's own timestamped report folders and snapshots (defaults: 30 per report kind, 60 snapshots). It unlinks links without following them. Build-Release.ps1 packages an explicit allow-list of runtime files and user docs, refuses unclassified root files, and verifies the archive contents. Release packages exclude all personal History/Reports contents, developer tooling and test fixtures, except the self-test file the shipped -ProgressSelfTest switch needs.

Program sorting is handled explicitly per column, using bytes for size and natural version keys. Matching registry copies across views are merged only when identity, version, publisher, scope, path and command match; all aliases are retained. Distinct scopes/installations/versions stay separate.

Usage observations record process paths seen during scans in Program-Usage.json. Absence of an observation is not proof of inactivity. Side-by-side runtimes get dependency/keep advice. Optional WinGet list querying runs only after confirmation, times out after 90 seconds, and never accepts source agreements or changes programs. Keep decisions are enforced in the UI and worker.
