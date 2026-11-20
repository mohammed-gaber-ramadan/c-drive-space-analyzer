# Roadmap

The plan for turning C Drive Space Analyzer into a professional public Windows application, built by one owner with AI-assisted (Claude Code) development. It is meant to be read, used and updated. Durable working rules live in `CLAUDE.md`. Safety rules live in `SAFETY-MODEL.md`.

**Product promise.** The app answers one question better than other cleaners: *"What grew, which application likely caused it, and what can I safely do next?"* Every release should make that answer faster, clearer or safer.

**Planning assumptions** (to revisit, not commitments):
- Releases take roughly 2–3 weeks each. Each release is a few small increments, and each increment is one branch and one PR.
- Stay on Windows PowerShell 5.1 + WPF. A layer gets replaced only if a measurement shows it can't meet a target (see 2.0).
- The runtime uses only built-in Windows/.NET components. Development-only tools (Pester, PSScriptAnalyzer) are allowed if pinned to exact versions and never shipped.

## Where we are (verified 2026-11-21; GitHub and signing facts below verified 2026-11-15)

Verified facts, checked directly:
- **1.7.0 private preview 1 ("See what changed") is a private test build** (2026-11-21), cut from `main` at `24dfb58` on the branch `claude/preview-1-7-67f531` and packaged as `C-Drive-Space-Analyzer-v1.7.0-preview1-private.zip`. It contains the three Today increments merged so far (PR #20 free-space trend, PR #21 top growing watched locations, PR #22 likely app with Open folder). The treemap (increment 2) is not built, and there is no public or wider release: no tag, no GitHub release. The version files say `1.7.0` with a `Channel` marker (`private preview 1`) shown in the window title and About page; the final 1.7.0 release removes the marker. It stays in the owner's private test group until the owner accepts it.
- **1.6.1 "Scan → understand → act" is released** (2026-11-19): annotated tag `v1.6.1` on `c70c1c5`, GitHub release with `C-Drive-Space-Analyzer-v1.6.1.zip` (SHA-256 `295509D806EA4BB551E34637E684EC4B92FDC500375ECDB0E3F612ED8A6724FD`), approved by the owner. It ships PR #17 (one-click **Scan C: drive** on Today with two ranked lists and Open folder / View finding / Review cleanup) and PR #18 (calmer coverage wording and the release candidate the owner tested), each merged with owner acceptance; post-merge CI passed. The packaged `RELEASE-NOTES.md` still calls it a release candidate; this is corrected on `main` and will ship in the next release. (Release 1.6.1 is unrelated to the earlier roadmap *increment* numbers 1.6.1–1.6.6, which all shipped in 1.6.0.)
- **1.6.0 is released** (2026-11-17): annotated tag `v1.6.0` on `72e3289`, GitHub release with `C-Drive-Space-Analyzer-v1.6.0.zip` (SHA-256 `418E9AFFE7816A5DB4CA6C04A91855AE640919DC0CC9AF87E041A772BA0F28DA`), approved by the owner. It contains every 1.6 increment (1.6.1–1.6.6, PRs #3–#6, #9–#11), the release-build fix (PR #13), the release candidate (PR #14, owner-tested as rc1 and rc2) and the final release notes (PR #15), each merged with owner acceptance; post-merge CI passed. Issues #8 and #12 ship in it.
- CI runs on `windows-latest`: parse check, the fixture test scripts, release consistency, the progress, cleanup and settings UI self-tests, both benchmarks (small runs), the build-from-worktree test and the package build.
- GitHub:
  - The repository is **private**, owned by the personal account `mohammed-gaber-ramadan` on **GitHub Free**.
  - The plan page lists protected branches, required status checks and required reviewers as *not included*.
  - The rulesets API answers "Upgrade to GitHub Pro or make this repository public".
  - `main` has no protection rules today.
  - The CLI account `m-gaber-devvalley` has write access, not admin. The owner account has admin.
- On private repositories, Actions usage comes out of a monthly included allowance. Windows runners cost more per minute than Linux. Standard runners are free on public repositories. (Source: GitHub Actions billing docs.)
- Signing (Source: Microsoft's "Code signing options" page, updated 2026-11-10):
  - **Microsoft Store (MSIX):** the Store re-signs the package for free.
  - **Azure Artifact Signing:** about $9.99/month. It is available to *individuals in the USA and Canada only*.
  - **OV certificates:** $150–300/year, worldwide, with the key on a hardware token or HSM.
  - **SmartScreen:** no option outside the Store gives instant trust. Reputation builds over consistent releases.
- MSIX (Source: Microsoft's MSIX "Understanding how packaged desktop apps run on Windows"):
  - Package files are read-only.
  - For *virtualized* packaged apps, new files created under AppData are redirected to a private per-app location.
  - For *virtualized* packaged apps, **all HKCU registry writes are copied to a private per-app location.**
  - This conflicts with registry-residue removal and restore, which must change the real registry.

- Scan engine baseline (1.6.3 benchmark, this development PC):
  - reference fixture (20,355 files): median 10.3 s, peak working set about 164 MB, and a cancelled scan stops in about 20–30 ms
  - one read-only real-drive scan: about 16 min, with up to 146 s without a progress update, which is longer than the dashboard's 90 s warning
  - drill-down re-reads nested folders once per level
  - See `TEST-RESULTS.md`.

Assumptions not yet verified:
- How much faster a single-pass engine will be. "Several times faster" comes from reading the code; 1.6.4 measures it against the 1.6.3 baseline.
- Whether a full-trust MSIX configuration can avoid HKCU/AppData virtualization for this app. Checked in the packaging investigation.
- The owner's eligibility for each signing option, which depends on country and identity verification.

## How each change is delivered (the loop)

Every increment follows the same seven steps. Claude does the routine work. The owner decides at steps 1, 2 and 7, and at any safety gate.

1. **Feature brief:** the user problem, visible benefit, screens or files touched, and *exclusions* (what we will not do).
2. **Acceptance criteria:** measurable checks written before code. Example: "cleanup of a 20,000-file fixture keeps the window responsive (UI timer ticks continue); totals match the pre-change audit."
3. **Bounded implementation:** one branch, one PR, one active task. A change may span several Claude sessions; record progress in the PR description so a fresh session can continue.
4. **Separate review pass:** a fresh-context AI review (for example `/code-review` in a new session, given the brief and the diff). The reviewer must also read the **surrounding code, the callers of changed functions, the existing tests and the relevant safety rules** (`SAFETY-MODEL.md`, `CLAUDE.md`). It catches mistakes, but **it is not independent human assurance.**
5. **Appropriate tests:**
   - logic changes need unit or fixture tests
   - UI changes need real UI evidence (self-test plus screenshots)
   - docs-only changes need only the consistency check

   **Fixtures must have independently known expected results.** Expected sizes, counts and outcomes come from the fixture's own specification, never from running the code under test. Matching current behaviour alone is not enough. Where the code disagrees with the independent expectation, record it as a *known deviation*: the expected value, the actual value and a follow-up. Never silently accept it.
6. **Packaged-app verification:** build the ZIP, extract it to a fresh folder, and run the affected workflow from there.
7. **Owner acceptance:** read the PR's *Change summary / Risks / Evidence / Manual steps / What is unverified* and its *What I learned / Verification / Remaining uncertainty* section, then decide.

**Lessons folded in after issue #12 (1.6.6).** In issue #12, three parts each passed their own tests: migration, the backup note and start-up retention. Together they deleted imported history. So, briefly (the operational rules are in `CLAUDE.md`):
- briefs name the user outcome and the safety invariants first
- tests cover whole workflows and the risky failure combinations (locked files, retry, restart)
- bug fixes show fail-before / pass-after
- the reviewer is asked to hunt for harmful interactions and reproduce them
- final evidence names one commit and one package
- within an approved task Claude works without routine check-ins and asks only for material decisions and merge approval

### Solo maintainer review and approval

GitHub doesn't let you approve your own PR, and a second account you control would be a fake reviewer, so we don't do that. Instead:
- **Record the decision in the PR.** The PR description has an *Owner acceptance* section. You write a dated comment: `Owner acceptance: accepted — evidence reviewed: <list>; known limits: <list>`. Then you merge. This is the audit trail.
- **Destructive or security-sensitive changes** (deletion, recycling, registry, uninstall, scheduled tasks, signing, update, privacy) need extra steps:
  - add the label `safety-review`
  - all adversarial fixtures pass
  - do a fresh-context AI review
  - **you read the diff of the risky functions yourself**
  - write an explicit approval line before merge, and again before any release that ships it
- **Releases:** create an annotated git tag whose message lists the accepted PRs and the checks that ran.
- **If something can't be responsibly validated** by our tests plus your review, we **hold the capability** (keep it inspection-only or behind a disabled setting), or seek targeted external review (a paid reviewer or experienced beta testers) before it ships. Today these are:
  - duplicate-file removal
  - registry removal in an MSIX build
  - auto-update integrity

### Enforcement on GitHub Free (fallback)

Branch protection and required checks are not available on this private repo. The practical fallback is discipline plus visibility:
- Never push directly to `main`; always merge through a PR.
- Merge only when the PR shows CI green, and never with failing or pending checks.
- Use the PR template (`.github/PULL_REQUEST_TEMPLATE.md`) with the summary, evidence and acceptance sections, so nothing is forgotten.
- Keep the local *pre-merge check* in `CLAUDE.md` (parse, tests, build).

To get enforcement later, either make the repository public, which also makes standard Actions runners free, or upgrade the owner account to GitHub Pro. Both are owner decisions, listed below.

### Bug tracking (GitHub Issues)

**Why.** Bugs found in one PR and fixed in another, or never fixed, get lost in PR comments. One issue per defect gives a single place for the evidence, the fix and the release that shipped it. No project boards, status systems or automation services: Issues, closing keywords and labels are enough for one owner.

**The lifecycle in short:** discover (search first, one issue per defect) → investigate (evidence, honest about suspected causes) → fix (linked PR plus regression test) → resolve (merge after acceptance, GitHub closes the issue, verify post-merge, reopen if it fails) → release (*fixed on `main`, unreleased* until a release ships it, then a `Released in vX.Y.Z` comment). The operational rules are in `CLAUDE.md`, *Bug lifecycle*.

**This roadmap links to issues instead of repeating them.** When a release section depends on a bug, write `#N` there and keep the details in the issue.

### Decisions vs routine choices

Claude **asks you** about anything that affects safety, cost, scope or publishing:
- new deletion abilities
- paid services
- making the repo public
- distribution channels
- what data leaves the PC

Claude **decides and explains** routine choices: function structure, test layout, naming, small refactors that help the current task.

## Product safety rules for every release

These extend `SAFETY-MODEL.md`. They apply to all work below.
- **Analysis stays read-only** outside the app's own Reports/History state.
- **Measurement caches** last for one scan only and are **never deletion authority.** Deletion always re-reads the filesystem at action time.
- **Totals never double-count** a folder and its children. Reports and the treemap distinguish *logical size*, *partial coverage* and *physical allocation*.
- **Three separate numbers:** *estimated recoverable bytes*, *bytes actually recycled or deleted*, and *actual free-space change*. They are shown and audited separately and never merged.
- **Large or duplicate files default to Review first.** Nothing is ever auto-selected for deletion.
- **New cleanup handlers** need exact paths, plus adversarial fixtures proving that documents, credentials, sessions/cookies and working data are protected.
- **Existing workflows keep working:** progress, cancellation, Safe Cleanup, uninstall, leftovers, monitoring.
- **Accessibility in every UI change:** keyboard reachable, visible focus, readable at 150%/200% scaling, controls with accessible names.

---

## 1.6: Faster and responsive

**User problem.** Cleaning a big Temp folder freezes the window, scans are slow, and changing thresholds means editing JSON.
**Visible benefit.** Cleanup runs in the background with live progress, scans finish measurably faster, and the essential settings are in the app.

**Increments, one PR each, in order:**
1. **Safe Cleanup characterization tests.** These capture today's behaviour before changing it: allow-list eligibility, nested-path deduplication, reparse skipping, root folder kept, locked files counted, JSONL audit, and the three separate byte numbers.
   - Expected results come from a fixture manifest.
   - Differences from current behaviour are recorded as known deviations.
   - A safety-critical difference fails the test.
   - *No production behaviour change.*
   - *Done: PR #3.*
2. **Background Safe Cleanup.** *(Done: PR #4, merged 2026-11-15 as `4cb7efc` after owner acceptance.)* Run the existing handlers in a worker process, following the `Maintenance-Worker -RecycleRequest` pattern:
   - The confirmation dialog stays.
   - The worker re-checks every path at action time (allow-list, reparse ancestors).
   - The audit is written before and after.
   - The UI shows progress in the pinned panel.
   - **Cancellation** stops only *between files* and *between locations*. The audit records what was done, and the UI reports a partial result. **Never `Stop-Process` a cleanup worker.**
   - **Window close while cleaning:** ask the user to confirm. If they do, send a stop request, and the worker stops at the next safe boundary before the window closes.
   - **UI crash or exit:** the worker notices the UI process is gone and stops at the next safe boundary.
   - **Worker crash or power loss:** already-deleted files stay deleted. The audit is appended per location (start and finish, plus per-file failures), so the records written up to the crash are kept. It is never all-or-nothing.
   - **Restart:** an audit "started" record with no matching "finished" record shows an *interrupted cleanup* notice with what is known. **Deletion never resumes automatically.** The user rescans and reviews again.
   - **Fixes the known deviations recorded by 1.6.1** (`Tests/Test-SafeCleanup.ps1`); each test then flips from "current behaviour" to the independent expectation:
     - the audit is written only after deletion → write a record *before* deleting
     - per-location `ActualReclaimed` is cumulative since the batch started → measure each location separately
     - folders that can't be listed are skipped silently → report them as failures
     - deletion uses the raw path string rather than the validated, normalized one → act on the normalized path
     - the same folder selected twice is kept twice → de-duplicate it
3. **Scan benchmark harness (dev-only).** *(Done: PR #5, merged 2026-11-15 as `1e00e44` after owner acceptance.)*
   - **Input:** a generated disposable fixture tree. Optionally, a read-only run on the owner's real profile, recording numbers only.
   - **Measures:** duration, peak memory, UI-responsiveness proxy, cancel latency, and totals/coverage per root.
   - Establishes the baseline.
   - **Responsiveness proxy:** the dashboard never scans on its own thread, so the user-visible measure is *progress freshness*: the longest time the dashboard shows no new progress (startup and tail included).
   - **Baseline findings for 1.6.4:** a real-drive scan can go 146 s without a progress update (target: well under the dashboard's 90 s warning); access issues are counted once per overlapping measurement (1 unreadable folder is reported as 3), and the large-file pass walks all of `C:\` even for a scoped scan.
4. **Single-pass scan engine.** One traversal fills a scan-scoped path→size cache, and findings are derived from it. *(Done: PR #6, merged as `c4a3238` after owner acceptance. Results in `TEST-RESULTS.md`.)*
   - It must produce **the same totals and coverage** as the baseline on the fixture tree, with no parent/child double counting.
   - Cancellation latency must not get worse.
   - **Target:** 3× faster on the reference fixture, a target to measure, not a promise.
5. **Faster Safe Cleanup (1.6.5).** *(Done: PR #9, merged 2026-11-16 as `9c4a70a` after owner acceptance; a benchmark race found by post-merge CI was fixed in PR #10, `f50836c`. Results in `TEST-RESULTS.md`.)* After 1.6.4, cleanup (about 1,340 files/s on a 20,000-file fixture, about 500 files/s on a real Temp folder) became the slow step. Option B of the owner-approved brief:
   - The per-file loop and the per-folder listing move into C# in `Modules/SafeCleanup.psm1`. Every file still goes through the **unchanged** `CdsaSafeDelete.TryDelete` (open without following the last link, real final location inside the root, delete through the same handle).
   - The worker's stop signal (`Stop.request` and the starting app) is checked **before every file** inside the C# loop. No polling interval.
   - The same progress fields (fast mode may report more often; the worker still writes status at most every 250 ms), the correlated audit records, the three separate byte numbers and interrupted-run reporting (never resumed) are unchanged.
   - **Targets (measured, not promised):** 20,000-file fixture at most 9.5 s in-process; stop seen within 100 ms of `Stop.request`; parent loss within 1 s.
   - **Not in scope (held):** opening children relative to a parent handle, POSIX delete semantics, parallel deletion, and any antivirus setting.
   - `safety-review` label, adversarial fast-mode fixtures, mutation checks, fresh-context review, owner reads the risky diff.
6. **Essential settings page and per-user data folder (1.6.6).** *(Done: PR #11, merged 2026-11-17 as `e8517b7` after owner acceptance; includes the fix for issue #12. Results in `TEST-RESULTS.md`.)*
   - **Owner decisions (2026-11-16):**
     - One shared set of warning thresholds for full scans, Today, quiet monitoring and the drive cards. Scan-display filters, monitoring schedules, watched locations and notification preferences stay separate.
     - Persistent user data lives in `%LOCALAPPDATA%\CDriveSpaceAnalyzer`, separate from the app files.
   - **One settings model** (`Modules/AppData.psm1`): validated, atomic, never silently overwrites an unreadable file. The Settings page has three sections (scan preferences, shared warnings, data and retention), a sticky Save/Discard/Reset bar, field-level errors, keyboard access, and has been checked at 150% and 200% scaling.
   - **Copy-only, verified migration** with a backup. The source is never changed. Conflicting customized thresholds are kept for a one-time choice. Every entry point and the scheduled monitor resolve the same data folder.
   - `safety-review`: it moves registry backups, audits and Keep decisions, and changes the scheduled-task arguments.
7. **Release-build fix (issue #8; separate PR before the 1.6 release).** `Build-Release.ps1` fails inside a git worktree because `.git` is a file there. *(Done: PR #13, merged 2026-11-17 as `880b245` after owner acceptance; `Tests/Test-BuildRelease.ps1` builds from both.)*
8. **1.6 release candidate.** *(Done: the owner tested private candidates rc1 and rc2; rc2 added the Safe Cleanup results page. Accepted 2026-11-17 and merged as PR #14 (`68fc09a`); final notes in PR #15 (`72e3289`). Released as `v1.6.0` on 2026-11-17 with the owner's approval.)* Complete the carried-forward UI checks below (repository and extracted ZIP), then prepare a release candidate ZIP for the owner's own testing. No tags or publishing without the owner's approval. The real Temp folder is never cleaned automatically for benchmarking.
   - **Recorded for later (from rc1 testing; not in 1.6):** cleanup speed. The owner's run deleted 515,214 files in 249 s (about 2,070 files/s); a 100,000-file disposable fixture ran at 2,325 files/s with listing under 2% of the time. Nearly all time is the per-file safe delete (open without following links, verify the real location, delete through the handle). Options to measure next, each a separate `safety-review` increment with the cleanup benchmark: deleting several folders in parallel, and Windows' POSIX delete semantics. Since rc2 the audit records each location's listing, deletion, folder-removal and re-measure times, so a real run shows where its time went.
**Exclusions.** Themes, onboarding tours, new cleanup roots, treemap, drive selection.
**Dependencies and risks.** Increments 2 and 5 touch a destructive path, so they carry the `safety-review` label and need owner approval. Increment 4 risks silently changing totals, which the benchmark comparison guards against.
**Acceptance criteria.**
- The window stays responsive during cleanup of a ≥20,000-file disposable fixture.
- Cancelling mid-cleanup leaves a consistent audit and a correct partial summary.
- The scan engine matches baseline totals and coverage exactly on the fixture.
- Its speed-up, memory and cancel latency are reported against the baseline.
- Faster Safe Cleanup keeps every existing cleanup check passing unchanged and reports its speed-up and stop latency against the 1.6.4 baseline.
- The settings page is keyboard-operable and survives an invalid or unreadable `Settings.json`.

**Exit conditions.**
- All increments merged with recorded owner acceptance.
- CI green.
- The extracted ZIP runs `-SelfTest`, `-ProgressSelfTest` and the cleanup fixture.
- The carried-forward UI checks below have been run, or stay explicitly open for the public beta gate.

**Carried-forward UI checks.** *(Run 2026-11-16 on the 1.6.6 branch, each with an isolated data folder: all passed from the repository and from a freshly extracted ZIP. Re-run them on the release candidate and on a clean VM before the public beta.)* These local WPF self-tests wait for the window's first paint, so they could not run while the Windows session was locked during 1.6.2. CI runs only `-ProgressSelfTest`. Run each from the repository *and* from an extracted release ZIP on an unlocked session, and record the result in `TEST-RESULTS.md`:
- `-ProgressSelfTest`
- `-SelfTest -SelfTestTarget <fixture of at least 1 MB>`
- `-MaintenanceSelfTest`
- `-MaintenanceCancelSelfTest`
- `-CompanionSelfTest -SelfTestTarget <fixture of at least 1 MB>`

Also still open: the Safe Cleanup file-symlink scenario has only run on CI (it needs symlink rights), and real OneDrive/antivirus behaviour during cleanup is unverified.
- RELEASE-NOTES and TEST-RESULTS updated with the checks that actually ran.

**You will learn.**
- **Characterization tests:** pin current behaviour before refactoring, so "same behaviour" is proven, not assumed.
- **Measure before optimizing:** a baseline turns "faster" into a number you can check.

**Evidence to inspect before accepting.** Fixture test output; before/after benchmark table; screenshots of cleanup progress, cancelled cleanup and the settings page; audit lines from a cancelled run; ZIP verification output.

## Packaging feasibility investigation (time-boxed, after 1.6, before 1.7)

**Why now.** Store/MSIX choices can force changes to where data lives and how registry operations behave. Finding out late would mean redoing finished work.
**Form.** About 3–5 days of experiments on a disposable Windows VM, producing a short findings note and a go/no-go recommendation. **No product code changes are merged.**

**Questions to answer:**
- **Writable per-user data location** (for example `%LOCALAPPDATA%\<Product>`) when installed. Today all state lives beside the scripts, which is read-only in MSIX.
- **Migration plan** that preserves settings, history, **Keep decisions**, **registry backups** and audit logs from a ZIP install.
- **Registry and filesystem behaviour inside MSIX:**
  - Does deleting or restoring a real HKCU key work, or is it virtualized?
  - Can Recycle Bin moves and AppData edits act on real files?
  - Try full-trust options (for example disabling virtualization, or packaging with external location), and compare them with a signed ZIP or installer.
- **Launches and installs:**
  - Can workers (`powershell.exe -File`) start from the package?
  - Do vendor uninstallers and `ms-settings:` still launch?
- **Scheduled task:**
  - Today its name and ownership are bound to the script path, and MSIX paths change with each version.
  - Design stable ownership plus cleanup on upgrade and uninstall.
- **Update integrity:**
  - How a signed release is verified (signature check, hashes).
  - What the update path is for Store, MSIX sideload and ZIP.
- **Signing eligibility and costs** for the owner's country, checked against current Microsoft docs. Remember that no signing option guarantees zero SmartScreen warnings, and Store acceptance is never guaranteed.

**Exit.** A written recommendation for the distribution channel(s), and the list of 1.9 tasks it implies. If registry removal can't act on the real registry in the chosen channel, that capability is **held** (inspection-only) in that channel.
**You will learn.** **Spikes:** throwaway experiments that answer a risky question cheaply before you commit to a direction.

## 1.6.1: Scan → understand → act (released)

**User problem.** People open the app and don't know where to start.
**Delivered (PR #17, plus the coverage wording polish).** One click on Today scans C: read-only. Today then shows *What uses the most space* and *Safe cleanup options*, each result with one next step (Open folder, View finding, Review cleanup), and a calm coverage line that keeps the skipped-folder count in the details.
**Status.** Released as `v1.6.1` on 2026-11-19 with the owner's approval (merged as PR #18, `c70c1c5`).

## Next feature milestone (1.7): See what changed

**User problem.** Users see big numbers but not *where* the space is, *what changed* or *who caused it*.
**Visible benefit.** A free-space trend and top growers on Today, a visual map of the drive, and recommendations that name the likely application.

**Increments:**
1. **Today free-space trend (first).** A free-space trend and the top growers from saved checks and snapshots, each with time and coverage labels. It starts on Today, next to the scan results. *Status:* the free-space trend (PR #20, `8c3cd4a`) and top growing watched locations (up to three, from the last two complete watched-folder checks, PR #21, `ee8d495`) are merged on `main` and included in the 1.7.0 private preview 1. Not publicly released.
2. **Treemap with breadcrumbs.** Built from the scan tree. Click to drill down, breadcrumbs to go back, sized by logical bytes, partial areas marked, no double counting. Arrow keys and Enter work, and each tile has an accessible name and a text alternative (a list view). *Status:* not started; not in the private preview.
3. **Clearer application-level recommendations.** Link growth to the likely owning application (existing app-storage associations). Show the evidence ("inferred", "shared") and one safe next action: open the app's own cleanup, Safe Cleanup if eligible, or review. *Status:* the first part (a labelled "Likely app" on Today's growth rows, with the evidence and an Open folder action; shared, ambiguous and unmapped locations stay unnamed) is merged (PR #22, `24dfb58`) and included in the 1.7.0 private preview 1; not publicly released. App-level next actions beyond Open folder follow later.

**Exclusions.** New deletion abilities, duplicate finder, drive picker.
**Risks.** Overclaiming ownership: the wording must keep "likely/inferred", and nothing is auto-selected.
**Acceptance criteria.**
- Treemap totals equal the scan totals (tested).
- Drill-down works by mouse and keyboard.
- The growth view handles no history, one check and partial checks.
- Every recommendation shows its evidence and measurement time.

**Exit.** Owner acceptance, UI evidence at 100% and 150% scaling, and a packaged-app run.
**You will learn.**
- **Testing data transformations separately from UI:** tree-to-treemap and growth calculations as pure functions with unit tests.
- **Writing honest UI copy:** evidence-based wording.

**Evidence.** Unit test output for the treemap and growth logic; screenshots (empty, normal and partial states); a keyboard walk-through note.

## 1.8: Broader investigation

**User problem.** Only `C:` and preset areas are covered, large files are hard to explore, and reports are plain.
**Visible benefit.** Pick any fixed drive or folder, explore large files, and share clearer reports.

**Increments:**
1. **Drive selection** (fixed drives) and **custom-folder scanning** in the WPF UI. This ports the WinForms "Advanced" option, then the WinForms UI is retired.
2. **Large-file explorer:** filter by size, type and age; open the containing folder; *Review first* by default; optional recycle only through the existing reviewed recycle path, with revalidation.
3. **Improved reports:** a clear summary, charts and the three separate byte numbers.
   - **Privacy controls:** reports can redact the user name and profile paths, and an option excludes program inventory.
   - Every report states what is included.

**Exclusions.** Duplicate removal, cloud-sync actions.
**Risks.**
- Removable or network drives behave differently, so they stay excluded or read-only with clear labels.
- Shared reports could leak personal paths; redaction is on by default for "share" exports.

**Acceptance criteria.**
- Scans of a second fixture drive or folder match direct measurement.
- The explorer never auto-selects.
- A redacted report contains no user name or profile path (tested).

**Exit.** Owner acceptance, packaged-app run, WinForms code removed with no lost features.
**You will learn.**
- **Privacy by default:** design exports assuming they will be shared.
- **Retiring code safely:** a feature-parity checklist before deletion.

**Evidence.** Redaction test output; screenshots; a report sample opened in a browser.

## Duplicate finder (separate track, higher risk)

**Phase A (can ship after 1.8): discovery and review only.** Matches on size, then hash, with bounded effort and progress. The results list each duplicate's location and age, and the user can open the containing folder. **No delete or recycle action.**
**Phase B (held):** recycling duplicates. It ships only after recovery behaviour, hard links, OneDrive placeholders, locked files and "keep at least one copy" rules have dedicated adversarial fixtures, and after targeted external review if our own tests can't settle the edge cases.
**You will learn.** **Staged capability release:** ship the read-only half first and gather evidence before adding risk.

## Public beta

**User problem.** People outside the owner's PC can't safely install, trust, update or report problems with the app.
**Visible benefit.** A signed install, a working upgrade path, a diagnostics export and clear privacy controls, tested by a small external group.

**Deliverables** (shaped by the packaging investigation):
- **Install:**
  - per-user data location and migration from ZIP installs
  - validated install, upgrade and uninstall
  - uninstall removes the app-owned scheduled task and offers to keep history
- **Trust:**
  - signing through the chosen route
  - published hashes and signature verification for direct downloads
  - an update check that never installs silently
- **Support:**
  - **local diagnostics bundle** with redaction, which the user reviews before sharing
  - privacy settings: no telemetry by default, and anything sent must be opt-in and documented
  - short help pages, LICENSE, privacy note and SECURITY contact
- **Beta testers:** 5–10 testers with a simple feedback form or issue template.

**Exclusions.** New product features during beta, except fixes.
**Risks.** SmartScreen warnings while reputation builds; channel-specific behaviour differences; the tester group being too small. Signing alone won't remove warnings, and Store acceptance isn't guaranteed.
**Acceptance criteria.**
- A clean Windows 11 VM installs, upgrades from the previous build, and uninstalls with no leftover task or data surprises.
- A migration test preserves settings, history, Keep decisions and registry backups.
- Diagnostics redaction is tested.
- Every safety workflow runs from the installed build.
- The carried-forward UI checks from 1.6 (`-ProgressSelfTest`, `-SelfTest`, `-MaintenanceSelfTest`, `-MaintenanceCancelSelfTest`, `-CompanionSelfTest`) pass from the installed build; none may remain open.

**Exit.** Beta issues triaged, no open safety bugs, and the owner accepts the beta evidence.
**You will learn.**
- **Clean-environment testing:** your dev machine hides problems.
- **Release verification:** hashes, signatures and upgrade tests.

**Evidence.** VM test log with screenshots; signature verification output; migration test output; beta feedback summary.

## 2.0: Stable public release and platform decision

**Ship 2.0** when beta evidence shows stability: no open safety bugs, all fixture and characterization tests passing, and upgrade paths verified.

**Platform decision.** It is based on measurements, not preference. Keep PowerShell + WPF unless a specific layer misses a target. Examples:
- the scan engine is too slow on large drives even after 1.6
- packaging can't support required behaviour
- UI accessibility can't be met

Replace only that layer (for example a compiled scan component). The existing tests are the acceptance gate.

**You will learn.** **Evidence-based architecture decisions:** write down the measurement, the options and why one was chosen.

## Later (not scheduled)

These need a brief and owner decision first:
- more Safe Cleanup handlers (each with adversarial fixtures)
- native toast notifications
- snapshot diffs in Reports
- cloud-sync awareness, through supported client mechanisms only
- links to Windows Storage Sense / component cleanup, never run by the app
- localization, including RTL
- an IT/admin mode
- themes and a fuller onboarding

## Open decisions for the owner

1. **Repository visibility and enforcement.**
   - Stay private on Free with the disciplined fallback.
   - Or make the repo public: free enforcement and Actions, but the code becomes public.
   - Or pay for GitHub Pro.
2. **Distribution channel(s) and signing route.** Decide after the packaging investigation and checking eligibility for your country: Store MSIX, Artifact Signing (USA/Canada individuals), or an OV certificate.
3. **Which account opens PRs.** The CLI account `m-gaber-devvalley` has write access only. Either use it for PRs and the owner account for settings, or sign the CLI in as the owner. *It must not be used to simulate a second reviewer.*
4. **Beta tester group:** who and how many, and how feedback is collected.
5. **Product name and branding** before public beta (not tied to "C:").
