# CLAUDE.md

Guidance for Claude Code (and humans) working in this repository.

## What this is

**C Drive Space Analyzer** (v1.6.0, see `Version.json`) is a local Windows 11 storage dashboard written in
**Windows PowerShell 5.1 + WPF**. It requires no external runtime, packages or build toolchain. It analyses what fills `C:`,
offers narrowly allow-listed Safe Cleanup, reviews installed programs and uninstall leftovers, shows a daily "Today" view, and can run opt-in
quiet monitoring through a per-user scheduled task. Safety is the product: every destructive path is reviewed, revalidated and audited.

Read before changing behaviour: `ARCHITECTURE.md`, `SAFETY-MODEL.md`, `CONTRIBUTING.md`, `DAILY-STORAGE.md`, `TEST-RESULTS.md`. Plans and release sequence: `ROADMAP.md`.

## Hard constraints

- **Target Windows PowerShell 5.1** (`powershell.exe`), not PowerShell 7. Do not use `??`, `?.`, ternaries, `-Parallel`, `ConvertFrom-Json -AsHashtable`, or `&&`/`||`.
- **Runtime: no third-party modules or downloads.** Shipped code uses built-in .NET/WPF/COM only. Development-only tools (Pester, PSScriptAnalyzer) are allowed if pinned to exact versions and kept out of the release package.
- `Set-StrictMode -Version Latest` and `$ErrorActionPreference='Stop'` are used everywhere. Probe optional properties with `PSObject.Properties['X']` (or `Get-Field`), never by bare access.
- **Measurement, monitoring and companion code must never mutate the filesystem or registry** beyond the app's own `Reports/` and `History/` in the data folder.
- **Persistent data lives in the per-user data folder** (`%LOCALAPPDATA%\CDriveSpaceAnalyzer`). Resolve every data path through `Get-CdsaPaths` (`Modules/AppData.psm1`), never `Join-Path $PSScriptRoot 'History'`. Tests set `CDSA_DATA_ROOT` to a disposable folder, and UI self-tests get one automatically. Never point a test at the real data folder.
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
| `TodayScan-UI.ps1` / `Modules/ScanResults.psm1` | Today's one-click read-only scan and results card (Top space consumers with "Largest inside" hints, and Eligible for Safe Cleanup; navigation-only actions) and its pure model |
| `Modules/FreeSpaceTrend.psm1` | Today's C: free-space trend: read-only over saved snapshots and watched-folder checks (validation, duplicates, gaps), drawn by `Update-TodayTrend` in `Companion-UI.ps1` |
| `Modules/TopGrowers.psm1` | Today's top growing watched locations: read-only over the latest two saved watched-folder checks in `Quiet-State.json` (complete + comparable rule, ranking, states), drawn by `Update-TodayGrowth` in `Companion-UI.ps1` |
| `Modules/GrowthAttribution.psm1` | Today's "Likely app" label on growth rows: a pure, labelled inference (`Get-GrowthAttribution`) from App storage's existing app-to-location associations (`Get-ProgramAssociations` over the saved program inventory, `Read-LatestProgramInventory`). Exact/contained path match on whole segments, Known or Package basis only, exactly one program, never a link; otherwise Unknown with a reason. Never changes the growth rows. The same rules back Findings -> App storage (`Get-FindingAppTarget`, `Test-FindingAppTargetCurrent`): a selected finding's path, the newest saved inventory, the program's inventory id carried and re-checked on click |
| `ProgramMaintenance-UI.ps1` / `Companion-UI.ps1` | Page controllers for Programs/Leftovers and Today/App storage/Monitoring. They load `Views/*.xaml`. Control lookups use `C` (main), `M` (maintenance) and `D` (companion). |
| `C-Drive-Space-Analyzer.ps1` | Scan engine: `-NoUI` CLI, `-LibraryMode` (dot-sourced by the UI), and a legacy WinForms UI when run with no switches |
| `Maintenance-Worker.ps1` | Background process: program inventory, leftovers, recycle/registry requests, WinGet query |
| `Companion-Worker.ps1` | Background process: quick watched-folder check and per-app storage measurement |
| `Quiet-Monitor.ps1` | Scheduled-task entry point (mutex, read-only check, balloon notification) |
| `Modules/CleanupPolicy.psm1` | Exact Safe Cleanup allow-list |
| `Modules/ProgramMaintenance.psm1` | Registry/Appx inventory, uninstall plans, temp/shortcut candidates, recycling, path helpers |
| `Modules/ProgramReview.psm1` | Recommendations, sorting, residue discovery, registry backup/remove/restore |
| `Modules/StorageCompanion.psm1` | Bounded measurement, Today summary, quiet settings/state, scheduled-task lifecycle |
| `SafeCleanup-UI.ps1` / `SafeCleanup-Worker.ps1` | Safe Cleanup controller (preview → confirm → background clean, cooperative stop, close/restart handling) and its worker process |
| `Modules/InUseCheck.psm1` | Safe Cleanup results: which apps Windows Restart Manager reports using the files left in place. Read-only (query functions only, never `RmShutdown`/`RmRestart`), one file per session after re-validation, capped; run by the worker's `-Mode InUseCheck` after the result is shown |
| `Modules/AppData.psm1` | Per-user data folder and the one settings model: `Get-CdsaPaths` (every History/Reports/Settings path), validation, atomic save, copy-only migration from the app folder |
| `Settings-UI.ps1` / `Views/Settings.xaml` | Settings page controller (tab 10) |
| `Modules/ScanInventory.psm1` | Single-pass scan inventory (compiled C# folder lister): every scan finding is derived from one listing per folder. Scan-scoped, read-only, never deletion authority |
| `Modules/SafeCleanup.psm1` | The only Safe Cleanup deletion path: validation, per-file revalidation, correlated audit, interrupted-run reports (used by the worker and both UIs) |
| `Modules/HistoryRetention.psm1` | Prunes the app's own timestamped `Reports\*` folders and `History\Snapshot-*.json` (link-safe) |
| `Build-Release.ps1` | Allow-list packager. Every root file must be classified as runtime or development, and the archive is verified after build. |
| `Tests/*.ps1` | Script-based fixture/integration tests (not Pester) |

**Process model:** the UI never scans on its own thread. It starts `powershell.exe -File <worker>` with `Start-Process -PassThru`, holds `.Handle` so the exit code survives under PS 5.1, and polls a `Status.json` / `Scan-Progress.json` file with a `DispatcherTimer`. One shared lock covers all operations (`Set-ScanningState`, `Test-AnyOperationActive`). Cancel means `Stop-Process` on the worker, which is allowed for read-only work only. Safe Cleanup is cooperative: write `Stop.request` and the worker stops before its next file. Never force-stop it, and never resume an interrupted run.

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
.\Tests\Test-SafeCleanupWorker.ps1 -TestDirectory "$T\scw"   # also launches the app with -CleanupRestartSelfTest
.\Tests\Test-SafeCleanupFastMode.ps1 -TestDirectory "$T\scf"  # the worker's fast mode (C# loop, stop signal before every file)
.\Tests\Test-CleanupResultsView.ps1   # Safe Cleanup results card model and failure classification (no files touched)
.\Tests\Test-InUseCheck.ps1     -TestDirectory "$T\iu"   # apps using files left in place: view model states, re-validation, real Restart Manager with two helper processes (PID match), worker mode
.\Tests\Test-ScanResultsView.ps1  -TestDirectory "$T\srv"  # Today results model (ranking, overlap, estimate) + junction root not eligible
.\Tests\Test-FreeSpaceTrend.ps1  -TestDirectory "$T\fst"  # Today free-space trend: disposable history with invalid records, duplicates, gaps; hashes unchanged
.\Tests\Test-TopGrowers.ps1      -TestDirectory "$T\tg"   # Today top growing locations: disposable Quiet-State.json (growth/shrink/ties/>3 growers, partial, one check, malformed, read limit); hashes unchanged
.\Tests\Test-GrowthAttribution.ps1 -TestDirectory "$T\ga"   # Today Likely app: supported match, shared, ambiguous, name-only, unmapped, ...\Foo vs ...\Foobar, case/slash, real junctions, program mapping, saved-inventory reader, growth rows unchanged, hashes unchanged
.\Tests\Test-FindingsAppStorage.ps1 -TestDirectory "$T\fa"   # Findings -> App storage match: unique, shared, name-only, Foo vs Foobar, case/slash, junction, no inventory, duplicate id, stale target
.\Tests\Test-AppData.ps1         -TestDirectory "$T\ad"   # data folder, settings model, migration, every entry point
.\Tests\Test-MigrationRetention.ps1 -TestDirectory "$T\mr"  # locked/malformed earlier settings + real start-up retention, retry, restart (issue #12)
$env:CDSA_DATA_ROOT="$T\settings-ui"; powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\C-Drive-Space-Analyzer-UI.ps1 -SettingsSelfTest  # screenshots in <data folder>\SettingsSelfTest
$env:CDSA_DATA_ROOT="$T\today-ui"; powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\C-Drive-Space-Analyzer-UI.ps1 -TodayScanSelfTest -SelfTestTarget "$T\today"  # Today -> scan -> results -> every action; cancel/fail/no-cleanup/partial; screenshots in the fixture
$env:CDSA_DATA_ROOT="$T\trend-ui"; powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\C-Drive-Space-Analyzer-UI.ps1 -TodayTrendSelfTest -SelfTestTarget "$T\trend"  # free-space trend: empty/single/normal/gap/invalid-only states; screenshots in the fixture
$env:CDSA_DATA_ROOT="$T\growth-ui"; powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\C-Drive-Space-Analyzer-UI.ps1 -TodayGrowthSelfTest -SelfTestTarget "$T\growth"  # top growing locations: no history/one check/no growth/normal/partial/fault states; screenshots in the fixture
$env:CDSA_DATA_ROOT="$T\findapp-ui"; powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\C-Drive-Space-Analyzer-UI.ps1 -FindingsAppStorageSelfTest -SelfTestTarget "$T\findapp"  # Findings -> App storage: disabled/explained/enabled, click measures nothing, results cleared, stale target, Choose program; screenshots in the fixture
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\C-Drive-Space-Analyzer-UI.ps1 -CleanupSelfTest -SelfTestTarget "$T\ui"  # 20k-file UI run, stop/fail/crash/close; screenshots in the fixture
.\Tests\Test-ReleaseConsistency.ps1
.\Tests\Test-BuildRelease.ps1    -TestDirectory "$T\br"   # builds from a normal checkout and a git worktree in a throwaway repo (issue #8)
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File .\C-Drive-Space-Analyzer-UI.ps1 -ProgressSelfTest

# Scan benchmark (dev-only, read-only; verifies totals against a generated manifest). Quick runs in CI.
.\Tests\Benchmark-Scan.ps1 -TestDirectory "$T\bench"                       # Reference fixture, 3 runs, 3 cancels
.\Tests\Benchmark-Scan.ps1 -TestDirectory "$T\bench" -BaselineFile <earlier Benchmark-Results.json>  # before/after table

# Cleanup benchmark (dev-only; deletes only the files it generates in a disposable fixture, never real caches).
# -AppDirectory benchmarks another copy (an older checkout or an extracted ZIP). A small run is in CI.
.\Tests\Benchmark-Cleanup.ps1 -TestDirectory "$T\cbench"                    # 20,000 files, 3 runs, 5 stop and 2 parent-loss trials
.\Tests\Benchmark-Cleanup.ps1 -TestDirectory "$T\cbench" -BaselineFile <earlier Benchmark-Cleanup-Results.json>

# Release package -> dist\C-Drive-Space-Analyzer-v<version>.zip
.\Build-Release.ps1 -StagingDirectory "$env:TEMP\cdsa-stage" -PackageDirectory "$env:TEMP\cdsa-dist"
```

Local-only, pre-release checks (these touch Recycle Bin, test registry keys or Task Scheduler; see `TEST-RESULTS.md`): `Test-Maintenance -VerifyRecycle -VerifyUninstallFixture`, `Test-ProgramReview -VerifyRemoval`, `Test-QuietSchedule`, and the UI switches `-SelfTest -SelfTestTarget <fixture>`, `-MaintenanceSelfTest`, `-MaintenanceCancelSelfTest`, `-CompanionSelfTest`.

Note: `-ProgressSelfTest` writes preview images under the repo's `Reports\` folder. That folder is gitignored.

CI (`.github/workflows/ci.yml`, `windows-latest`) runs the parse check, the fixture test scripts, the release-consistency check, `-CleanupSelfTest`, `-ProgressSelfTest`, the Quick scan benchmark and the build.

When adding a root-level file, classify it in `Build-Release.ps1` (`$runtimeFiles` or `$developmentFiles`), or the build fails. When bumping the version, `Test-ReleaseConsistency.ps1` requires `Version.json`, both settings files, the `RELEASE-NOTES.md` top heading, versioned `# ` doc headings and README `Version x.y.z` mentions to agree.

**Release docs are final inside the release PR.** Before the candidate ZIP is built, the release PR sets the released wording in `RELEASE-NOTES.md` (shipped in the ZIP) and `ROADMAP.md`: package name, acceptance and "released as vX.Y.Z", with no "release candidate / not yet tagged" text left. The tested ZIP and the tag then carry the correct text, and no docs PR is needed after the release (owner, 2026-11-19).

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

## How we work (solo owner + AI)

The owner is the only human developer. Claude implements and the owner decides. Plans, releases and learning goals are in `ROADMAP.md`. Don't copy them here.

- **One bounded change per branch and PR.** Keep one implementation task active at a time. A change may span several sessions; keep progress in the PR description so a fresh session can resume.
- **The loop:** feature brief → acceptance criteria → bounded implementation → separate review pass → appropriate tests → packaged-app verification → owner acceptance.
- **Outcomes and invariants first.** Before writing code, state in the brief (or, for a bug, the issue) what the user must end up with and which safety invariants must hold throughout. Example: "imported history survives until the user's retention preference is known". Tests and review check against these, not against the code's own shape.
- **Autonomy within scope.** Once the owner approves a task, carry it through implementation, review, tests and docs (plus commits and pushes to its branch when the approval includes them) without asking for routine corrections. Within that task, ask only about material scope changes, blockers or real tradeoffs. Everything the rules below reserve for the owner still needs the owner: safety questions, PR creation (unless approved), merge, release, publishing and dependency installs.
- **Every PR description has** (`.github/PULL_REQUEST_TEMPLATE.md` lays these out):
  - Linked issues (see *Bug lifecycle* below)
  - Change summary
  - Risks
  - Test evidence: which checks *actually ran*, with results
  - Manual verification steps
  - What is unverified
  - *What I learned / Verification / Remaining uncertainty*: a brief, plain-language section for the owner
  - Owner acceptance: the owner writes a dated acceptance comment there; this is the approval record
  - Release status: merged to `main` is not the same as released
- **Separate review pass:** a fresh-context AI review (for example `/code-review`).
  - **Give it** the acceptance criteria and invariants, the diff, the callers of changed functions, the existing tests and the relevant safety rules, and have it read the surrounding code.
  - **Ask it** to challenge assumptions (including ours), to look for harmful interactions between components that each pass their own tests, and, where practical, to reproduce a consequential failure in a disposable fixture rather than argue it.
  - **Then** fix valid findings, rerun the checks they affect, and record each finding with its resolution (or why it was declined) in the PR.
  - Describe it honestly: an AI review with fresh context finds mistakes but shares blind spots with the implementer. It is **not** independent human assurance. Say so in the PR.
- **Safety gate.** Changes touching deletion, recycling, registry, uninstall, scheduled tasks, signing, updates or privacy need:
  - the `safety-review` label
  - adversarial fixtures
  - the fresh-context review
  - the owner reading the risky functions' diff
  - an explicit owner approval line before merge, and again before release
  If our tests plus owner review can't responsibly validate a capability, propose **holding** it (inspection-only) or targeted external review.
- **Never** use a second account to simulate a reviewer. GitHub doesn't let authors approve their own PRs; the PR acceptance comment plus an annotated release tag is the record.
- **GitHub Free, public repo** (public as of 2026-12-07): branch protection and required checks are now available but not yet confirmed as set up. The recommended `main` rules are in `ROADMAP.md` (*Enforcement on `main`*); only the owner changes repository settings. Until the owner confirms them: no direct pushes to `main`, and merge only with CI green. Issues, PRs, CI logs and history are public, so redact personal data everywhere on GitHub.
- **Ask the owner** about anything affecting safety, cost, scope or publishing. Decide routine implementation details yourself and explain them briefly.
- **Commits, pushes, PRs, merges, repo-setting changes, dependency installs and publishing** each need the owner's request for that action.

### Teaching while delivering
The owner is learning AI-assisted engineering. When a concept becomes relevant, explain in plain words:
- what the change does
- why this approach fits
- how we verify it
- how we recover if it fails

Refactor only where it helps the current task. Don't add frameworks, process or docs just to look professional.

### Tests and evidence rules
- Run tests that fit the change:
  - **logic:** fixture or Pester tests
  - **UI:** real UI evidence, meaning a self-test plus screenshots
  - **docs-only:** `Test-ReleaseConsistency.ps1` and, if files were added, the package build
- Keep the existing script tests and add **Pester 5** gradually for new unit tests. Development-only tools (Pester, PSScriptAnalyzer) must be **pinned to exact versions** and never packaged. The **runtime stays built-in only.**
- **Test workflows, not just units.** Scale to the risk: cover the complete user workflow and the failure combinations that matter for it. For data and safety paths that means things like migration followed by the real start-up maintenance, a locked or malformed file, retry, restart and repeated runs. Run them through the same entry points the app uses.
- **Bug fixes show fail-before / pass-after.** The regression test must fail on the buggy commit for the reported reason and pass on the fix. Record both runs (commit, output) in the PR. If that's impractical, explain why and what stands in for it.
- **Expected results must be independently known.** Derive them from the fixture's own manifest or spec, never from running the code under test.
  - If the code disagrees, print `KNOWN DEVIATION: expected … vs actual …` and list it in the PR.
  - A safety-critical disagreement (deleting outside the fixture, following a link) fails the test.
- Destructive fixtures use disposable directories and test-owned registry keys only. Never touch user files or real installed apps. Tests that override environment variables must restore them in `finally`, because CI runs several test scripts in one process.
- Before a public beta, verify on a clean Windows VM: install, upgrade, uninstall, and the main safety workflows.
- Always report which checks ran, what passed, and what remains unverified, including skips and their reasons. Never claim a check that didn't run.
- **Evidence belongs to one commit.** After review findings are resolved, run the final verification (CI plus the pre-merge check below) on the final commit, without needless repeats. Name that commit and the package (ZIP name, SHA-256, file list checked) in the PR. If anything changes afterwards, rerun what it affects and update the named commit.

### Bug lifecycle (GitHub Issues)
GitHub Issues hold the detailed bug history. The why is in `ROADMAP.md` (*Bug tracking*). File bugs with `.github/ISSUE_TEMPLATE/bug_report.yml`.
- **When to open an issue:** confirmed app bugs, regressions, safety defects, persistent tooling problems, and known deviations not fixed in the PR that found them. A mistake caught and fixed inside the same unmerged PR stays in that PR's review notes.
- **Before opening:** search open *and* closed issues. One issue per underlying defect; close a duplicate with GitHub's "Close as duplicate" (or "not planned") plus the `duplicate` label and a link to the original, never as completed.
- **Labels:** `bug` for every bug, plus `safety-review` for safety defects (deletion, recycling, registry, uninstall, scheduled tasks, privacy).
- **Contents:** reproduction steps, expected vs actual, impact (data loss? safety?), Windows version, app version and commit. Label suspected causes as *suspected* until confirmed. No credentials, tokens or unneeded personal data; redact user names and profile paths in logs.
- **Fixing:** name the issue in the branch or PR, add a regression test with independently known expected results, and list any issue the PR leaves unresolved under *Remaining uncertainty*.
- **Closing keywords:** write `Fixes #N` only when the PR fully resolves #N and targets `main`. Otherwise use a non-closing reference (`Refs #N`, `Part of #N`). GitHub closes #N only when a PR containing `Fixes #N` merges into the default branch; a fix that exists only on a branch keeps the issue open.
- **Merge** only after the required tests, review and the owner's explicit acceptance.
- **After merge:** confirm post-merge CI and re-run the affected workflow. If the fix fails or the bug returns, reopen the issue with the new evidence. Never close unreproduced, duplicate or abandoned reports as fixed.
- **Release status:** a closed issue means *fixed on `main`, unreleased* until a release ships it. When it ships, comment on the issue: `Released in vX.Y.Z: <release link>`. Do this as part of the release, not before.
- **Standing authorization (owner, 2026-11-16):** during development tasks the owner has already approved, Claude may create, update (comment, label, edit) and reopen issues for confirmed bugs without asking each time. Conditions: search for duplicates first, redact sensitive information, follow this lifecycle, and name every issue touched in the task report. Closing an issue by hand (other than as a duplicate), merges and releases still need the owner's explicit approval; the automatic close on merge is covered by the merge approval.

### Pre-merge check (local)
1. Parse check.
2. CI fixture scripts.
3. `Test-ReleaseConsistency.ps1`.
4. Relevant UI self-tests.
5. `Build-Release.ps1` into a disposable folder, then run the changed workflow from the extracted ZIP.
