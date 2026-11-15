# CLAUDE.md

Guidance for Claude Code (and humans) working in this repository.

## What this is

**C Drive Space Analyzer** (v1.5.1, see `Version.json`) is a local Windows 11 storage dashboard written in
**Windows PowerShell 5.1 + WPF**. It requires no external runtime, packages or build toolchain. It analyses what fills `C:`,
offers narrowly allow-listed Safe Cleanup, reviews installed programs and uninstall leftovers, shows a daily "Today" view, and can run opt-in
quiet monitoring through a per-user scheduled task. Safety is the product: every destructive path is reviewed, revalidated and audited.

Read before changing behaviour: `ARCHITECTURE.md`, `SAFETY-MODEL.md`, `CONTRIBUTING.md`, `DAILY-STORAGE.md`, `TEST-RESULTS.md`.

## Hard constraints

- **Target Windows PowerShell 5.1** (`powershell.exe`), not PowerShell 7. Do not use `??`, `?.`, ternaries, `-Parallel`, `ConvertFrom-Json -AsHashtable`, or `&&`/`||`.
- **No third-party modules or downloads.** Built-in .NET/WPF/COM only.
- `Set-StrictMode -Version Latest` and `$ErrorActionPreference='Stop'` are used everywhere. Probe optional properties with `PSObject.Properties['X']` (or `Get-Field`), never by bare access.
- **Measurement, monitoring and companion code must never mutate the filesystem or registry** beyond the app's own `Reports/` and `History/`.
- Destructive actions (Safe Cleanup, recycling, registry residue removal, uninstall launch) must keep these protections: explicit user confirmation, **revalidation at action time** (fingerprint/length/timestamp/ownership/reparse-ancestor checks), audit before and after, and Recycle Bin or verified backups where documented. Never add a permanent-delete fallback.
- New cleanup roots go only in `Modules/CleanupPolicy.psm1` as **exact current-user paths**, with adversarial fixtures. A folder named "Cache" does not prove the contents are safe to delete.
- Never follow reparse points (junctions/symlinks/cloud placeholders). Use `Test-NoReparseAncestor` for any path you act on.
- Never execute registry-supplied command strings through a shell. See `Get-UninstallPlan`.
- Never commit or package runtime data: `History/`, `Reports/`, registry backups, inventories, ZIPs.
- Keep `Version.json`, `Settings.json` and `Maintenance-Settings.json` versions in sync on release, together with `RELEASE-NOTES.md` and `TEST-RESULTS.md`.

## Layout

| Path | Role |
|---|---|
| `Run C Drive Space Analyzer.cmd` | STA launcher for the WPF dashboard |
| `C-Drive-Space-Analyzer-UI.ps1` | Main WPF shell (inline XAML), full-scan page, findings, Safe Cleanup, reports, self-test switches. Dot-sources the files below. |
| `Activity-UI.ps1` | Pinned activity/progress panel shared by all operations |
| `ProgramMaintenance-UI.ps1` / `Companion-UI.ps1` | Page controllers for Programs/Leftovers and Today/App storage/Monitoring. They load `Views/*.xaml`. Control lookups use `C` (main), `M` (maintenance) and `D` (companion). |
| `C-Drive-Space-Analyzer.ps1` | Scan engine: `-NoUI` CLI, `-LibraryMode` (dot-sourced by the UI), and a legacy WinForms UI when run with no switches |
| `Maintenance-Worker.ps1` | Background process: program inventory, leftovers, recycle/registry requests, WinGet query |
| `Companion-Worker.ps1` | Background process: quick watched-folder check and per-app storage measurement |
| `Quiet-Monitor.ps1` | Scheduled-task entry point (mutex, read-only check, balloon notification) |
| `Modules/CleanupPolicy.psm1` | Exact Safe Cleanup allow-list |
| `Modules/ProgramMaintenance.psm1` | Registry/Appx inventory, uninstall plans, temp/shortcut candidates, recycling, path helpers |
| `Modules/ProgramReview.psm1` | Recommendations, sorting, residue discovery, registry backup/remove/restore |
| `Modules/StorageCompanion.psm1` | Bounded measurement, Today summary, quiet settings/state, scheduled-task lifecycle |
| `Modules/HistoryRetention.psm1` | Prunes the app's own timestamped `Reports\*` folders and `History\Snapshot-*.json` (link-safe) |
| `Build-Release.ps1` | Allow-list packager. Every root file must be classified as runtime or development, and the archive is verified after build. |
| `Tests/*.ps1` | Script-based fixture/integration tests (not Pester) |

**Process model:** the UI never scans on its own thread. It starts `powershell.exe -File <worker>` with `Start-Process -PassThru`, holds `.Handle` so the exit code survives under PS 5.1, and polls a `Status.json` / `Scan-Progress.json` file with a `DispatcherTimer`. One shared lock covers all operations (`Set-ScanningState`). Cancel means `Stop-Process` on the worker, which is allowed for read-only work only.

## Build, run, test

Run all commands from the repo root in Windows PowerShell 5.1. **Always pass absolute, disposable test directories** (never personal folders).

```powershell
# Run the app
.\"Run C Drive Space Analyzer.cmd"
# Headless scan
.\C-Drive-Space-Analyzer.ps1 -NoUI -Depth 3 -MinimumSizeMB 200

# Parse check (what CI does first)
Get-ChildItem -Recurse -File -Include *.ps1,*.psm1 | % { $t=$null;$e=$null; [void][Management.Automation.Language.Parser]::ParseFile($_.FullName,[ref]$t,[ref]$e); if($e){throw ($e|Out-String)} }

# CI regression suite (non-destructive)
$T="$env:TEMP\cdsa-tests"
.\Tests\Test-Maintenance.ps1      -TestDirectory "$T\m"
.\Tests\Test-ProgramReview.ps1    -TestDirectory "$T\r"
.\Tests\Test-Worker.ps1           -TestDirectory "$T\w"
.\Tests\Test-StorageCompanion.ps1 -TestDirectory "$T\c"
.\Tests\Test-CompanionWorker.ps1  -TestDirectory "$T\cw"
.\Tests\Test-ReportsAndRetention.ps1 -TestDirectory "$T\rr"
.\Tests\Test-SafeCleanup.ps1      -TestDirectory "$T\sc"
.\Tests\Test-ReleaseConsistency.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\C-Drive-Space-Analyzer-UI.ps1 -ProgressSelfTest

# Release package -> dist\C-Drive-Space-Analyzer-v<version>.zip
.\Build-Release.ps1 -StagingDirectory "$env:TEMP\cdsa-stage" -PackageDirectory "$env:TEMP\cdsa-dist"
```

Local-only, pre-release checks (these touch Recycle Bin, test registry keys or Task Scheduler; see `TEST-RESULTS.md`): `Test-Maintenance -VerifyRecycle -VerifyUninstallFixture`, `Test-ProgramReview -VerifyRemoval`, `Test-QuietSchedule`, and the UI switches `-SelfTest -SelfTestTarget <fixture>`, `-MaintenanceSelfTest`, `-MaintenanceCancelSelfTest`, `-CompanionSelfTest`.

Note: `-ProgressSelfTest` writes preview images under the repo's `Reports\` folder. That folder is gitignored.

CI (`.github/workflows/ci.yml`, `windows-latest`) runs the parse check, the six fixture test scripts, the release-consistency check, `-ProgressSelfTest` and the build.

When adding a root-level file, classify it in `Build-Release.ps1` (`$runtimeFiles` or `$developmentFiles`), or the build fails. When bumping the version, `Test-ReleaseConsistency.ps1` requires `Version.json`, both settings files, the `RELEASE-NOTES.md` top heading, versioned `# ` doc headings and README `Version x.y.z` mentions to agree.

## Conventions

- The code style is dense: one-line functions and `;`-chained statements are common. When editing, match the surrounding style. Prefer extracting readable functions over making existing lines longer.
- Worker ↔ UI contracts are JSON files (`Status.json`, `Maintenance-Results.json` with `SchemaVersion`, `Result.json`, `Recycle-Results.json`). If you change a shape, update both sides and the worker tests.
- Write state atomically: write a temp file, then call `[IO.File]::Replace` with a `.previous` backup (`Save-Json` / `Write-CompanionJson`).
- Audit logs are JSONL. Write **one compressed JSON object per line** (`ConvertTo-Json -Compress`).
- Settings: read optional keys via `PSObject.Properties[...]`. `Get-AnalyzerSettings` fills missing keys in memory and must never rewrite an existing user `Settings.json`.
- HTML: `ConvertTo-Html` encodes table cells only. Encode anything interpolated into hand-built HTML (`ConvertTo-HtmlText` / `[Net.WebUtility]::HtmlEncode`).
- Retention deletes only names matching the app's own timestamp patterns. Keep new output folder names in that form (`<Kind>-yyyyMMdd-HHmmss[-fff]`) and register new kinds in `HistoryRetention.psm1`.
- Bounded traversal: every walker has entry, time or folder budgets and reports partial coverage. Keep it that way.
- Wording in UI and docs is deliberately evidence-based ("sampled", "partial", "not proof"). Do not overclaim.

## Status at last review (2026-11-14)

After the P0 fixes, all of these passed locally on Windows 11 / PS 5.1: the parse check, the six fixture test scripts (36 + 31 + 12 + 38 + 10 + 21 checks), the release-consistency check (12), the UI self-tests (`-ProgressSelfTest` with 22 checks, `-MaintenanceSelfTest`, `-MaintenanceCancelSelfTest`, `-SelfTest` with a 2 MB fixture, and `-CompanionSelfTest`) and `Build-Release.ps1` (35 allow-listed entries). Lower counts than `TEST-RESULTS.md` are expected because the optional `-Verify*` flags were not used.

---

## Recommended roadmap

The code review found a solid safety core. Revalidation, reparse protection, shell-free uninstall launch and verified registry backups are all done well. The weak spots are **performance of the scan engine, UI-thread blocking, maintainability of the dense UI scripts, release hygiene and test tooling**. File references point at the issue sites.

### P0: Correctness and release hygiene ✅ done (see RELEASE-NOTES "Unreleased")

1. ✅ Cleanup audit is valid JSONL (`-Compress`) and rotates at 5 MB.
2. ✅ The release ZIP uses an explicit allow-list, fails on unclassified root files, and verifies the archive.
3. ✅ Hand-built HTML in `Write-Reports` is encoded (`ConvertTo-HtmlText`).
4. ✅ The Findings search is literal (`Test-FindingMatch`, `IndexOf` with `OrdinalIgnoreCase`).
5. ✅ Doc headings are synced to 1.5.1, and `Tests\Test-ReleaseConsistency.ps1` runs in CI.
6. ✅ One snapshot per scan. `Modules\HistoryRetention.psm1` prunes snapshots (60) and report folders (30 per kind), configurable in `Settings.json`.
7. ✅ Found while fixing: `Get-AnalyzerSettings` overwrote a user's `Settings.json` with defaults whenever it lacked a key (a StrictMode missing-property read fell through the `try`). It now fills keys in memory and never rewrites an existing file.

Not covered by automated tests: the literal Findings search lives in the UI script and was only checked manually.

### P1: Performance and responsiveness

7. **Single-pass scan engine.** `Invoke-Analysis` re-walks the same trees many times. `C:\Users` is measured whole, then AppData again through the known-locations list, then again at every drill-down level by `Get-ChildFolderSizes` → `Get-FolderStats`. Walk once into a path→size cache (like `Get-FullDriveFolderInventory`) and derive findings from it. This is likely a several-fold speed-up on large profiles.
8. **Full-drive tree memory.** `Get-FullDriveFolderInventory` keeps a `$parents` table that is never read and enumerates every directory twice. Remove both.
9. **Safe Cleanup runs on the UI thread** (`Invoke-BatchCleanup` → `Clear-KnownSafeFolder`), with only a `Dispatcher.Invoke` pump. Large Temp folders freeze the window. Move it into a worker, using the same pattern as `Maintenance-Worker -RecycleRequest`.
10. **Quadratic arrays.** `Clear-KnownSafeFolder` builds `$files+=,$f` (O(n²) on 100k-file Temp folders), and `Get-ChildFolderSizes` and the drill-down use `+=` too. Use `List[T]`.
11. **Progress goes backwards** with `-FullDriveTree` (55% → 3% → …). Give each stage its own range.

### P2: Maintainability

12. **Split the UI monolith.** Move the inline XAML in `C-Drive-Space-Analyzer-UI.ps1` to `Views\Shell.xaml`, as the newer pages already are. Break the 35 lines over 400 characters into named functions. Keep the self-test hooks but isolate them from production code paths.
13. **Retire or isolate the legacy WinForms UI** in `C-Drive-Space-Analyzer.ps1` (`Start-UI`). It duplicates single-item cleanup with weaker UX, and running the engine with no switches launches it. It is also the only GUI with the README's "Advanced" custom-folder option, so port that option to WPF first.
14. **Consolidate helpers.** There are three size formatters (`Format-Size`, `Format-MaintenanceSize`, `Format-CompanionSize`) with different output. Health thresholds are hard-coded in the UI (`10GB/20GB`) even though `Settings.json` has `LowFreeSpaceGB`. Hard-coded `C:` appears throughout. Add a small `Common.psm1`.
15. **Don't shadow `$args`.** `Start-Analysis` assigns to the automatic `$args` variable.
16. **The `Get-Classification` "safe" list is misleading.** Matches still return "Review first". Rename it or fold it into the review list.

### P3: Quality tooling

17. **Adopt Pester 5** (bundled-module-friendly, runs on 5.1) for module unit tests. Keep the existing scripts as integration tests, and report results as JUnit in CI.
18. **Add PSScriptAnalyzer** to CI with a project ruleset (start with errors only, then tighten).
19. **Add unit tests for the scan engine** (`Get-Classification`, `Get-GrowthAnomalies`, `Write-Reports` escaping). Today it is covered only indirectly by the UI self-test.
20. **Code signing** for the release scripts, to reduce SmartScreen friction (README already calls this out).

### P4: Product features (after the above)

21. **Native toast notifications** with an AppUserModelID instead of `NotifyIcon` balloons, which Windows 11 attributes to PowerShell and frequently suppresses.
22. **Drive selection.** Support drives other than `C:` (the engine and companion are hard-wired to `C:\`).
23. **More Safe Cleanup handlers** with exact roots and fixtures: Teams, Discord, Chrome/Edge `Cache`, NuGet `http-cache`, Gradle `caches\build-cache-*`, yarn/pnpm stores.
24. **Treemap or sunburst view** of the full-drive inventory, plus snapshot-to-snapshot diffs in Reports & History.
25. **Recycle Bin awareness.** Show its size after recycling, with a link to empty it through Windows. The app should never empty it itself.
