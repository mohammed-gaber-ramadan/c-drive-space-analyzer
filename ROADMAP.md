# Roadmap

The plan for turning C Drive Space Analyzer into a professional public Windows application, built by one owner with AI-assisted (Claude Code) development. It is meant to be read, used and updated. Durable working rules live in `CLAUDE.md`. Safety rules live in `SAFETY-MODEL.md`.

**Product promise.** The app answers one question better than other cleaners: *"What grew, which application likely caused it, and what can I safely do next?"* Every release should make that answer faster, clearer or safer.

**Planning assumptions** (to revisit, not commitments):
- Releases take roughly 2–3 weeks each. Each release is a few small increments, and each increment is one branch and one PR. All estimates in this roadmap are provisional.
- Stay on Windows PowerShell 5.1 + WPF. A layer gets replaced only if a measurement shows it can't meet a target (see 2.0).
- The runtime uses only built-in Windows/.NET components. Development-only tools (Pester, PSScriptAnalyzer) are allowed if pinned to exact versions and never shipped.

## Now / Next / Later (owner direction, 2026-11-21)

*Visual summary: [`docs/roadmap-overview.html`](docs/roadmap-overview.html), a snapshot updated 2026-11-28 (1.7.0 private preview 2: Scan-to-action increments 1–3 and increment 4, slice 1); download it and open it in a browser, because GitHub shows HTML files as source. This document is authoritative.*

**Status words used in this roadmap.** *Stable release:* tagged and published as a normal GitHub release. *Private preview:* a tagged GitHub prerelease for a few trusted testers only, not a stable release. *Merged, unreleased:* on `main` but in no release or preview. *Planned:* not built yet.

**Shipped baseline.**
- **Stable: v1.6.1** (2026-11-19). One-click **Scan C: drive** on Today, ranked storage findings, eligible cleanup options, and actions to open a folder, view a finding or review cleanup.
- **Private preview: `v1.7.0-preview.1`** (2026-11-21). It adds the **C: free-space trend**, **Top growing locations** and **Likely app** labels with **Open folder** on Today. The app label is an inference from existing location evidence, not proof of ownership. The treemap and app-level actions beyond Open folder are still planned.
- **Private preview: `v1.7.0-preview.2`** (prepared 2026-11-28, from `main` at `3c555ea`). Everything in preview 1, plus Scan-to-action increment 1 (Today results easier to act on, PR #30), increment 2's Findings → App storage step (PR #35), increment 3, Today's scan summary block (PR #38), and increment 4, slice 1, naming the apps Windows reports using the files Safe Cleanup left in place (PR #39, `safety-review`; read-only, it never closes apps). It also has the Today reset after Safe Cleanup with a manual scan (PR #37, issue #36) and the Top growing locations fixes (PR #32: age of the newer check, exact bytes for tiny changes, Open folder kept off for missing folders; PR #33: changes under 0.5 MB worded neutrally). PR #34 (CI `actions/checkout` v5) changes only CI. The latest stable release is still v1.6.1.
- **Merged, unreleased:** nothing beyond private preview 2 as of 2026-11-28.

The detailed sections below hold each item's customer problem, visible benefit and verification. This list and those sections must agree.

| When | Item | Status | Detail |
|---|---|---|---|
| **Now** | 1.7.0 private preview 2: package Scan-to-action increments 1–3 and increment 4, slice 1, for a few trusted testers | Release PR for the GitHub prerelease `v1.7.0-preview.2` (2026-11-28); merging, tagging and publishing each need the owner's approval. v1.6.1 stays the latest stable release | *Where we are* |
| ~~Now~~ | Scan-to-action journey, increment 4, slice 1: the Safe Cleanup results name the apps Windows reports using the files left in place, with one practical step | **Merged to `main` (PR #39, `safety-review`); included in 1.7.0 private preview 2 (`v1.7.0-preview.2`)** | *Scan-to-action journey*, increment 4 |
| ~~Now~~ | Scan-to-action journey, increment 3: Today's scan summary says what the last scan covered, when it ran and what it missed | **Merged to `main` (PR #38); included in 1.7.0 private preview 2 (`v1.7.0-preview.2`)** | *Scan-to-action journey*, increment 3 |
| ~~Now~~ | Scan-to-action journey, increment 2: Findings → App storage (one click from a selected finding to its app's storage details) | **Merged to `main` (PR #35); included in 1.7.0 private preview 2 (`v1.7.0-preview.2`)** | *Scan-to-action journey*, increment 2 |
| ~~Now~~ | Scan-to-action journey, increment 1: tell top space consumers and cleanup opportunities apart | **Merged to `main` (PR #30); included in 1.7.0 private preview 2 (`v1.7.0-preview.2`)** | *Scan-to-action journey*, increment 1 |
| ~~Now~~ | Private preview feedback: 2–3 trusted testers, feedback recorded by hand | **Closed — waived by owner decision on 2026-11-23.** No external tester feedback was recorded; we proceed without it | *Private preview feedback* |
| **Next** | Scan-to-action journey: the rest of increment 2 (Today's Likely app → App storage, as its own increment; other destination reviews) and the rest of increment 4 (the pre-cleanup prompt with Check again / Clean what's available now, program-specific steps for sync apps and browsers, and the Google Drive runaway-log warning) | Planned; goes first among the *Next* items (owner decision, 2026-11-23) | *Scan-to-action journey* |
| **Next** | Finish "See what changed": clearer comparisons, compatible-measurement checks with stale/missing/partial labels, app-level next actions | Planned: increments 4–5 and the treemap are not built. The private preview already has the free-space trend, top growers and Likely app labels with Open folder | *1.7: See what changed*, increments 4–5 |
| **Later** | Read-only treemap with breadcrumbs | Planned; priority may move up with tester feedback *(2026-11-23: with the preview feedback waived, the owner decides from the owner's own use and evidence)* | *1.7: See what changed*, increment 2 |
| **Later** | Read-only large-file explorer: Open containing folder first, then size, type and age filters | Planned | *Broader investigation*, increments 1–2 |
| **Later** | Selected-folder rescan | Candidate | *Broader investigation*, increment 3 |
| **Later** | Custom-folder and secondary-drive scanning | Demand-led | *Broader investigation*, increment 4 |
| **Later** | Improved reports with privacy controls | Planned | *Broader investigation*, increment 5 |
| **Later** | Uninstall and leftover review refinements | Planned | *Uninstall and leftover review* |
| **Later** | Duplicate discovery, read-only (Phase A) | Demand-led | *Duplicate finder* |
| **Later** | Packaging and distribution investigation | When launch, upgrade or wider distribution becomes a barrier | *Packaging feasibility investigation* |
| **Later** | Further cleanup speed | When measured user impact warrants it | *Further cleanup speed* |
| **Later** | Public beta, then 2.0 | Planned | *Public beta*, *2.0* |

Which *Next* item goes first, and when the treemap moves up, are open: see *Open decisions for the owner*. *(2026-11-23: which* Next *item goes first is resolved: Scan-to-action goes first, by owner decision. The treemap timing stays an owner decision, made from the owner's own use and evidence.)* Ideas without a brief are under *Not scheduled*.

## Where we are (verified 2026-11-28; GitHub and signing facts below verified 2026-11-15)

Verified facts, checked directly:
- **1.7.0 private preview 2 ("Scan to action") is a private test build** (2026-11-28), cut from `main` at `3c555ea` (PR #39) on the branch `claude/release-1-7-0-preview2-37ad9a`, packaged as `C-Drive-Space-Analyzer-v1.7.0-preview2-private.zip` (built with `-Label preview2-private`) for the GitHub prerelease `v1.7.0-preview.2`. The version files say `1.7.0` with the `Channel` marker `private preview 2`. Since preview 1 it adds Scan-to-action increments 1–3 (PRs #30, #35, #38), increment 4, slice 1 (PR #39, `safety-review`: a read-only, bounded Restart Manager explanation of in-use files on the Safe Cleanup results; the app never closes apps), the Today reset after Safe Cleanup with a manual scan (PR #37), and the Top growing locations fixes (PRs #32, #33). PR #34 updated CI only. It is for private testing only; v1.6.1 is still the latest stable release. The package's SHA-256 and checks are in the release PR. Checked on one Windows 11 machine at 100% scaling with fixtures; no clean-VM run.
- **1.7.0 private preview 1 ("See what changed") is a private test build** (2026-11-21), cut from `main` at `24dfb58` on the branch `claude/preview-1-7-67f531` and packaged as `C-Drive-Space-Analyzer-v1.7.0-preview1-private.zip`. It contains the three Today increments merged so far (PR #20 free-space trend, PR #21 top growing watched locations, PR #22 likely app with Open folder). The treemap (increment 2) is not built, and there is no public or wider release: it is for private testing only. The preview was checked on one Windows 11 machine at 100% scaling with fixtures; no clean-VM run. The version files say `1.7.0` with a `Channel` marker (`private preview 1`) shown in the window title and About page; the final 1.7.0 release removes the marker.
  - *Status (2026-11-21):* published as the GitHub **prerelease** `v1.7.0-preview.1` (not a stable release). Its annotated tag points to `d60b9a4`, the merge of PR #24, which is also `main`'s current commit. Asset `C-Drive-Space-Analyzer-v1.7.0-preview1-private.zip`, SHA-256 `D025EA931E39EEB1AE9603124EE7896E736442F455763632D73EE4CE46169499`. The latest stable release is still v1.6.1.
- **Open issue:** #23 (Safe Cleanup fast-mode stop-timing test is flaky; `bug`, `safety-review`). Details stay in the issue.
- **1.6.1 "Scan → understand → act" is released** (2026-11-19): annotated tag `v1.6.1` on `c70c1c5`, GitHub release with `C-Drive-Space-Analyzer-v1.6.1.zip` (SHA-256 `295509D806EA4BB551E34637E684EC4B92FDC500375ECDB0E3F612ED8A6724FD`), approved by the owner. It ships PR #17 (one-click **Scan C: drive** on Today with two ranked lists and Open folder / View finding / Review cleanup) and PR #18 (calmer coverage wording and the release candidate the owner tested), each merged with owner acceptance; post-merge CI passed. The packaged `RELEASE-NOTES.md` still calls it a release candidate; this is corrected on `main` and will ship in the next release. (Release 1.6.1 is unrelated to the earlier roadmap *increment* numbers 1.6.1–1.6.6, which all shipped in 1.6.0.)
- **1.6.0 is released** (2026-11-17): annotated tag `v1.6.0` on `72e3289`, GitHub release with `C-Drive-Space-Analyzer-v1.6.0.zip` (SHA-256 `418E9AFFE7816A5DB4CA6C04A91855AE640919DC0CC9AF87E041A772BA0F28DA`), approved by the owner. It contains every 1.6 increment (1.6.1–1.6.6, PRs #3–#6, #9–#11), the release-build fix (PR #13), the release candidate (PR #14, owner-tested as rc1 and rc2) and the final release notes (PR #15), each merged with owner acceptance; post-merge CI passed. Issues #8 and #12 ship in it.
- CI runs on `windows-latest`: parse check, the fixture test scripts, release consistency, the progress, cleanup and settings UI self-tests, both benchmarks (small runs), the build-from-worktree test and the package build.
- GitHub:
  - The repository is **public**, owned by the personal account `mohammed-gaber-ramadan` on **GitHub Free** (GitHub API `private: false`, checked 2026-12-07). Anyone can read the code, issues, pull requests, Actions logs and the git history, including earlier commits.
  - Public repositories on GitHub Free can use branch protection rules and rulesets, including required status checks. They were unavailable while the repository was private (verified 2026-11-15).
  - `main` has no rulesets today (rulesets API, 2026-12-07). Classic branch protection can only be read with admin access, so the owner confirms it in *Settings → Branches*. See *Enforcement on `main`* below for the recommended settings.
  - The CLI account `m-gaber-devvalley` has write access, not admin. The owner account has admin, so only the owner can change these settings.
- Standard GitHub-hosted runners, including `windows-latest`, are free on public repositories, so CI no longer uses the private-repository monthly allowance. (Source: GitHub Actions billing docs.)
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
- **Release docs are final inside the release PR** (owner, 2026-11-19): the released wording in `RELEASE-NOTES.md` and `ROADMAP.md` is set before the candidate ZIP is built, so the tested ZIP and the tag carry the final text and no docs PR is needed after the tag.
- **If something can't be responsibly validated** by our tests plus your review, we **hold the capability** (keep it inspection-only or behind a disabled setting), or seek targeted external review (a paid reviewer or experienced beta testers) before it ships. Today these are:
  - duplicate-file removal
  - registry removal in an MSIX build
  - auto-update integrity

### Enforcement on `main`

Now that the repository is public, GitHub Free can enforce the rules we used to follow by discipline alone. **Recommended (owner to set up; Claude does not change repository settings):** a branch ruleset (or classic branch protection rule) on `main` with:
- **Require a pull request before merging**, with **0 required approvals**. GitHub does not let an author approve their own PR, and a second account would be a fake reviewer (see *Solo maintainer review and approval*). The dated *Owner acceptance* comment stays the approval record.
- **Require status checks to pass**, with the CI job **`regression`** (workflow *Windows verification*) as the required check, and **require branches to be up to date before merging**, so the check ran against the code that will land.
- **Block force pushes** and **restrict deletions** of `main`.
- **No bypass**: leave the bypass list empty (ruleset) or turn on *Do not allow bypassing the above settings* (classic rule), so the rules also apply to the owner account.
- Optional: *Require linear history*, which matches the squash merges we already use.

Pick the check from the list GitHub offers after a CI run, and confirm on the next PR that the merge button stays disabled until `regression` passes. If a rule blocks urgent work, the owner can edit it in *Settings → Rules*, which leaves an audit trail.

**Until the owner confirms this is set up, the fallback still applies**, and it stays good practice afterwards:
- Never push directly to `main`; always merge through a PR.
- Merge only when the PR shows CI green, and never with failing or pending checks.
- Use the PR template (`.github/PULL_REQUEST_TEMPLATE.md`) with the summary, evidence and acceptance sections, so nothing is forgotten.
- Keep the local *pre-merge check* in `CLAUDE.md` (parse, tests, build).

**Because the repository is public:** issues, PRs, CI logs and commit history are visible to anyone. Keep redacting user names, profile paths and other personal data as the bug lifecycle requires, and never commit runtime data, reports or registry backups. Pull requests from forks run CI with a read-only token (`permissions: contents: read` in the workflow); keep it that way.

### Bug tracking (GitHub Issues)

**Why.** Bugs found in one PR and fixed in another, or never fixed, get lost in PR comments. One issue per defect gives a single place for the evidence, the fix and the release that shipped it. No project boards, status systems or automation services: Issues, closing keywords and labels are enough for one owner.

**The lifecycle in short:** discover (search first, one issue per defect) → investigate (evidence, honest about suspected causes) → fix (linked PR plus regression test) → resolve (merge after acceptance, GitHub closes the issue, verify post-merge, reopen if it fails) → release (*fixed on `main`, unreleased* until a release ships it, then a `Released in vX.Y.Z` comment). The operational rules are in `CLAUDE.md`, *Bug lifecycle*.

**This roadmap links to issues instead of repeating them.** When a release section depends on a bug, write `#N` there and keep the details in the issue.

### Decisions vs routine choices

Claude **asks you** about anything that affects safety, cost, scope or publishing:
- new deletion abilities
- paid services
- changing repository visibility or settings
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
   - **Recorded for later (from rc1 testing; not in 1.6):** cleanup speed. *(Status 2026-11-21: still not scheduled; see* Further cleanup speed*.)* The owner's run deleted 515,214 files in 249 s (about 2,070 files/s); a 100,000-file disposable fixture ran at 2,325 files/s with listing under 2% of the time. Nearly all time is the per-file safe delete (open without following links, verify the real location, delete through the handle). Options to measure next, each a separate `safety-review` increment with the cleanup benchmark: deleting several folders in parallel, and Windows' POSIX delete semantics. Since rc2 the audit records each location's listing, deletion, folder-removal and re-measure times, so a real run shows where its time went.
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

## Packaging feasibility investigation (time-boxed, when distribution becomes a barrier)

**Status (2026-11-21).** Not started. This section was first placed "after 1.6, before 1.7". That timing is out of date: v1.6.0, v1.6.1 and the 1.7 private preview shipped as ZIPs without it. By owner direction (2026-11-21), the investigation is timeboxed and starts when launch, upgrade or wider distribution becomes a real barrier (for example, tester feedback shows the ZIP launch or upgrade gets in the way). Clean-Windows and relevant distribution checks stay required before a wider beta. Since 1.6.6, user state already lives in `%LOCALAPPDATA%\CDriveSpaceAnalyzer`, so the first two questions below are partly answered for ZIP installs. The packaged-install behaviour is still unverified.
- *Customer problem:* testers or users cannot install, launch or upgrade the app without friction or warnings.
- *Visible benefit:* a recommended channel with a known install, upgrade and uninstall path.
- *Verify:* a findings note with a go/no-go recommendation, backed by runs on a disposable clean Windows VM.

**Why now** *(original reasoning, still valid when the investigation starts)*. Store/MSIX choices can force changes to where data lives and how registry operations behave. Finding out late would mean redoing finished work.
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

**Exit.** A written recommendation for the distribution channel(s), and the list of public-beta tasks it implies (originally "1.9 tasks"; release numbers after 1.7 are not fixed). If registry removal can't act on the real registry in the chosen channel, that capability is **held** (inspection-only) in that channel.
**You will learn.** **Spikes:** throwaway experiments that answer a risky question cheaply before you commit to a direction.

## 1.6.1: Scan → understand → act (released)

**User problem.** People open the app and don't know where to start.
**Delivered (PR #17, plus the coverage wording polish).** One click on Today scans C: read-only. Today then shows *What uses the most space* and *Safe cleanup options*, each result with one next step (Open folder, View finding, Review cleanup), and a calm coverage line that keeps the skipped-folder count in the details.
**Status.** Released as `v1.6.1` on 2026-11-19 with the owner's approval (merged as PR #18, `c70c1c5`).
**Follow-up.** The next step for this journey is planned in *Scan-to-action journey* below.

## Private preview feedback (now)

**Status (2026-11-23): Closed — waived by owner decision on 2026-11-23.** We proceed without external tester feedback: none was recorded, and the plan no longer waits for it. Priorities that this phase was meant to settle are decided by the owner from the owner's own use and evidence (see *Open decisions for the owner*). The `v1.7.0-preview.1` prerelease stays published as it is. The original text below is kept as history.

**Customer problem.** We do not yet know how people other than the owner use the app: whether they find something useful quickly, where they get stuck, and whether they come back.
**Visible benefit.** The next increments fix friction that real testers hit, not friction we guessed.
**Form.** Give the existing private preview (`v1.7.0-preview.1`) to 2–3 trusted testers. Record feedback by hand, with no telemetry and nothing sent automatically. For each tester, note:
- how quickly they get a useful finding
- where they need help
- whether they choose an appropriate action
- whether they return to the app
**Verify.** A short feedback log per tester, dated, with repeated friction marked. Friction that repeats across testers guides the next increment and settles the open priority decisions below.
**Exclusions.** No new features for the preview itself, and no wider distribution.

## Scan-to-action journey (next; builds on v1.6.1)

*Status (2026-11-28): this journey goes first among the* Next *items, by owner decision (open decision 6). Increment 1 (PR #30), increment 2's Findings → App storage step (PR #35), increment 3, the scan summary block (PR #38), and increment 4, slice 1, the results side of in-use files (PR #39), are merged to `main` and included in 1.7.0 private preview 2 (`v1.7.0-preview.2`). The rest of increments 2 and 4 is planned.*

**Customer problem.** After a scan, people still have to work out which results are just big and which they can act on. They also lose their place when they move from a finding to the page that can act on it, and they cannot easily tell what was measured, when, and how completely.
**Visible benefit.** A shorter, clearer path from "what uses space" to "what can I safely do", inside the existing reviewed flows.

**Increments (each one PR; order provisional):**
1. **Tell top space consumers and cleanup opportunities apart.**
   - *Problem:* the two Today lists can read alike.
   - *Benefit:* it is obvious which results are only large and which have an eligible cleanup.
   - *Verify:* UI self-test screenshots of both lists; ask testers which list they would act on.
   - *Status (2026-11-28): **merged to `main` (PR #30)**; included in 1.7.0 private preview 2 (`v1.7.0-preview.2`).* What was built, using only the findings the scan already produced (no new scan, traversal or measurement):
     - The two Today lists are renamed and visibly distinct: **Top space consumers** ("Where the space is. Large does not mean safe to delete: inspect first.", blue accent) and **Eligible for Safe Cleanup** ("What the Safe Cleanup policy recognizes. Review, then confirm", green accent, an *Eligible for Safe Cleanup* badge on every row).
     - **Largest inside, found by this scan:** a broad row such as `C:\Users` shows the most specific large folder the same scan measured inside it, with its size and share of the row, and the existing **View finding** and **Open folder** actions on that folder's own finding. The rule steps into the largest folder inside while it still holds at least 25% of the listed row (equal sizes: alphabetical path order). A folder reached through a junction or symbolic link is never suggested, nor is a row larger than any enclosing row.
     - After a Safe Cleanup run, both lists said they were out of date until the next scan. Follow-up on 2026-11-24 (#36): Today hides the pre-cleanup results, shows the cleanup outcome, and waits for the user to start a scan.
     - Every top row says how it relates to Safe Cleanup: eligible (and where it is listed), part of an eligible location, not eligible but containing eligible locations (with their "up to" size), or not eligible.
     - No new deletion path and no new cleanup roots; Review cleanup is unchanged. The model is `Get-ScanResultLargestInside` and `Get-ScanResultEligibility` in `Modules/ScanResults.psm1`, covered by `Tests/Test-ScanResultsView.ps1` and `-TodayScanSelfTest` (with screenshots).
     - The "ask testers" check was not done: the preview feedback phase was waived (2026-11-23). The owner judges the lists from the owner's own use.
2. **Carry the chosen finding or app into the right review.** From Today or Findings, open Application Storage or the relevant existing review (Safe Cleanup, Programs/Leftovers) with that item already selected.
   - *Problem:* users must find the same item again on another page.
   - *Benefit:* one click lands on the item, in a flow that already has its own confirmation and safety checks.
   - *Verify:* a self-test that follows each action and checks the selected item on the destination page. No new deletion path.
   - *Status (2026-11-28): the **Findings → App storage** step is **merged to `main` (PR #35)**; included in 1.7.0 private preview 2 (`v1.7.0-preview.2`).* What was built:
     - Findings has a **View app storage** button beside the search box. It is enabled only when the selected finding's folder belongs to exactly one app in the newest saved program inventory, by the same rules as Today's *Likely app* (exact or contained path on whole folder names, a known application profile or a Store package folder, exactly one program, no link). Otherwise it stays disabled with a short reason, for example "No single app could be identified for this folder." or "Shared by several apps (...)".
     - The button carries the program's inventory id and record, never a name guessed from a folder. The click reads the inventory again and re-runs the match; if the app is no longer the same, it stays on Findings and says why.
     - Application storage opens with the app selected, an "Opened from Findings · <folder>" line and "Measure this app to see the sizes of its known storage locations." The previous app's results are cleared. Nothing is measured until the user clicks **Measure selected app**, which runs the existing cancellable, read-only measurement. **Choose program** clears the line.
     - No new deletion path; Safe Cleanup, the cleanup policy, uninstall and the Likely app rules are unchanged. The match helper is `Get-FindingAppTarget` in `Modules/GrowthAttribution.psm1`, covered by `Tests/Test-FindingsAppStorage.ps1` and `-FindingsAppStorageSelfTest` (with screenshots).
     - *Owner review fixes (same PR, 2026-11-23):*
       - From Findings, **Review supported cleanup** appears only after the selected app's measurement succeeds.
       - A failed start or run shows a clear message and allows a retry.
       - An unreadable newest inventory keeps the handoff disabled with **Open Installed Programs** (Findings only; Today keeps its fallback). So do exact-duplicate and letter-case-variant IDs.
       - Today's *Likely app* now explains letter-case-variant IDs as an inventory conflict instead of "only a folder name matches".
     - *Not in this step:* opening App storage from Today's *Likely app* label stays its own later increment; carrying a finding into Safe Cleanup or Programs/Leftovers is not built.
3. **Make scan scope, measurement time and partial coverage easy to understand.**
   - *Problem:* users may read a partial or old measurement as complete and current.
   - *Benefit:* every result says what was covered, when it was measured, and what was skipped.
   - *Verify:* screenshots of complete, partial and old-measurement states, using fixtures with known coverage.
   - *Status (2026-11-28): **merged to `main` (PR #38)**; included in 1.7.0 private preview 2 (`v1.7.0-preview.2`).* What was built, for Today's existing summary block above the two result lists (both lists and their actions are unchanged):
     - Three lines from the scan's own `Scan-Summary.json` only, never from current settings: a headline ("Scan complete · Some folders couldn't be read"), a scope line ("Scope: Standard C: scan · 3 levels deep · folders shown from 100 MB") and a measured line ("Measured: 24 Nov 2026, 14:32 · 128 folders couldn't be read").
     - The scope names the scan kind: *Standard C: scan*, *Exhaustive C: folder tree*, or *Limited to chosen folders* (the target paths are not recorded, so they are not named). The minimum size is worded as a reporting threshold ("folders shown from"), not a scan limit.
     - The measured time is the recorded completion time, not when the results were loaded. A missing, unreadable or malformed record, or a missing field, says "time unavailable", "coverage unavailable" or "not recorded"; nothing is guessed.
     - While a new scan runs, and after it is cancelled or fails, the retained results are headed "Showing an earlier scan · …" and keep their original recorded time, scope and coverage; the status line names the earlier scan by its recorded time.
     - After Safe Cleanup, Today still hides the old lists and summary, shows the Last Safe Cleanup card and waits for the user to scan (PR #37 unchanged).
     - No scan-behaviour change and no new `Scan-Summary.json` fields. The model is `Get-ScanSummaryView` / `ConvertFrom-ScanSummaryText` in `Modules/ScanResults.psm1`, covered by `Tests/Test-ScanResultsView.ps1` and `-TodayScanSelfTest` (with screenshots). An "old measurement" notice by age is not part of this step: the block states the recorded time, and the user judges its age.
4. **Explain in-use files and who holds them** *(planned, added 2026-11-21)*. Safe Cleanup already skips files another program has open and classifies them InUse. This increment names the program before and after cleaning.
   - *What it does:*
     1. When the user reviews a Safe Cleanup selection, the app asks Windows Restart Manager which programs have files open in the selected locations. The query is read-only and bounded by a file cap and a time limit. If the check is partial, the prompt says so.
     2. If any files are in use, the prompt names each program by its friendly name (for example "Google Drive", not `GoogleDriveFS.exe`), with the location, file count and size. It then gives a program-specific step: for sync apps, quit from the taskbar-corner icon (syncing resumes when started again); for browsers, close all windows.
     3. The prompt offers **Check again**, **Clean what's available now** and **Cancel**. It shows when the check was made and never promises complete removal.
     4. Results attribute skipped files to the named program instead of the generic hint.
   - *Wording rules:* files held by Windows or a service read "In use by Windows; these usually clear after a restart", and the app never tells the user to close a system component. If the owner is unknown or not identifiable, it reads "in use by another program that Windows didn't identify", and the app never guesses. Log locations get one line: save the logs first if working with the vendor's support.
   - *Also part of this increment:* Google Drive logs get the same runaway-log warning that OneDrive logs already get.
   - *Problem:* cleanup silently skips files another program has open, and the user only learns afterwards, with no program named.
   - *Benefit:* the user knows before and after cleaning which program holds files and exactly what to do. The user stays in control.
   - *Verify:*
     - A fixture where a test-owned helper process holds known files open. The prompt and results must name that helper, and skipped count and bytes must match the fixture manifest.
     - After the helper exits, Check again followed by cleanup removes the rest.
     - A fixture where Google Drive's log folder reaches the threshold raises the runaway-log warning.
     - UI screenshots of three states: no locks, a known owner, an unidentified owner.
     - A packaged-app run with real OneDrive running.
   - *Status (2026-11-28): slice 1, the results side, is **merged to `main` (PR #39, `safety-review`)** and included in 1.7.0 private preview 2 (`v1.7.0-preview.2`); the parts listed as not in slice 1 are planned.* What slice 1 builds, on the Safe Cleanup results card only:
     - After a run's result is shown, a separate read-only background check (`SafeCleanup-Worker.ps1 -Mode InUseCheck`, `Modules/InUseCheck.psm1`) asks Windows Restart Manager about the files the run recorded as in use. It validates each file when the files are chosen and again just before its own query (inside an approved Safe Cleanup root, no link anywhere in its path, still exists; a file that fails is left out) and checks **one file per Restart Manager session**, so every app named for a file was reported for that file alone. Bounds: 50 files, 5 seconds, and the app stops the check after 30 seconds.
     - A new "Apps using the files left in place" panel names each app by its friendly name with a count and size of the checked files and one step ("Close <App> normally, then choose Review again."). Windows services and components get "In use by Windows; these usually clear after a restart" and are never to be closed. Unknown owners, errors, partial coverage (file cap, time limit, only the recorded examples) and an unavailable check are said plainly. The existing totals, reasons, actions and Review again are unchanged.
     - *Not in slice 1:* the pre-cleanup prompt (Check again / Clean what's available now), program-specific steps for sync apps and browsers, the Google Drive log warning, and the packaged-app run with real OneDrive. Only the run's recorded examples (up to 20 per location) can be checked, because the run does not record every in-use path.
   - *Safety:* the app never closes, kills or restarts another program. A "close it for me" option, including Restart Manager shutdown, would be a new capability under the full safety gate and is held. Deletion logic is unchanged: same allow-list, same action-time revalidation, same audit. Because the increment changes the Safe Cleanup flow, its PR carries the `safety-review` label and gets a fresh-context review.

**Exclusions.** New deletion abilities and new cleanup roots. *(2026-11-21: closing other programs is also excluded; see increment 4.)*
**Risks.** Carrying a selection across pages must never select anything for deletion. The destination's own revalidation still runs.

## 1.7: See what changed (private previews 1 and 2; finishing in small increments)

*Heading renamed 2026-11-21 (was "Next feature milestone (1.7): See what changed"). Increments 1–3 below keep their original wording, with dated status notes added. Increments 4 and 5 were added by owner direction on 2026-11-21.*

**User problem.** Users see big numbers but not *where* the space is, *what changed* or *who caused it*.
**Visible benefit.** A free-space trend and top growers on Today, a visual map of the drive, and recommendations that name the likely application.

**Increments:**
1. **Today free-space trend (first).** A free-space trend and the top growers from saved checks and snapshots, each with time and coverage labels. It starts on Today, next to the scan results. *Status:* the free-space trend (PR #20, `8c3cd4a`) and top growing watched locations (up to three, from the last two complete watched-folder checks, PR #21, `ee8d495`) are merged on `main` and included in the 1.7.0 private preview 1. *(2026-11-28: the Top growing locations card now says when the newer check is 24 hours or more old, shows tiny changes in exact bytes and keeps Open folder off for missing folders (PR #32), and lists increases under 0.5 MB neutrally instead of as growth (PR #33); both are included in 1.7.0 private preview 2 (`v1.7.0-preview.2`).)*
2. **Treemap with breadcrumbs.** Built from the scan tree. Click to drill down, breadcrumbs to go back, sized by logical bytes, partial areas marked, no double counting. Arrow keys and Enter work, and each tile has an accessible name and a text alternative (a list view). *Status:* not started; not in the private preview. *(2026-11-21: kept as a planned read-only navigation improvement and listed under* Later*. Its priority can move up if testers struggle to find where space is.)* *(2026-11-23: with the preview feedback waived, the owner decides from the owner's own use and evidence.)*
   - *Problem:* lists alone make it hard to see where space sits in the folder tree.
   - *Benefit:* drill down visually and step back with breadcrumbs.
   - *Verify:* treemap totals equal scan totals in a fixture test; a keyboard walk-through; screenshots of normal and partial areas.
3. **Clearer application-level recommendations.** Link growth to the likely owning application (existing app-storage associations). Show the evidence ("inferred", "shared") and one safe next action: open the app's own cleanup, Safe Cleanup if eligible, or review. *Status:* the first part (a labelled "Likely app" on Today's growth rows, with the evidence and an Open folder action; shared, ambiguous and unmapped locations stay unnamed) is merged (PR #22, `24dfb58`) and included in the 1.7.0 private preview 1. App-level next actions beyond Open folder follow later. *(2026-11-21: published in the `v1.7.0-preview.1` prerelease; the app-level next actions are increment 5 below.)*
4. **Clearer comparisons of compatible measurements** *(planned, added 2026-11-21)*. Compare only measurements that cover the same locations in a comparable way. Label stale, missing and partial data instead of showing it as a change.
   - *Problem:* a difference between an old or incomplete check and a new one can look like real growth.
   - *Benefit:* users can trust that a change shown on Today is a change, and they can see when the data is too old or too thin to say.
   - *Verify:* fixture histories with independently known results (incompatible pairs, stale checks, missing checks, partial checks), plus screenshots of each labelled state.
5. **Useful app-level next actions** *(planned, added 2026-11-21)*. From a growth row with a supported Likely app label, offer one next step through existing flows: the app's own storage view in Application Storage, Safe Cleanup if eligible, or the existing program review. The label stays an inference, and nothing is selected for deletion.
   - *Problem:* users see a likely app but can only open its folder.
   - *Benefit:* one step from "this app likely grew" to a safe, existing review of it.
   - *Verify:* a self-test for each action with a supported label, plus a check that shared, ambiguous and unmapped rows get no app action.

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

## Broader investigation (formerly "1.8")

*Reordered 2026-11-21 by owner direction. The earlier plan put drive selection and custom folders first and the large-file explorer second, with an optional recycle step. Large files now come first and stay read-only. Custom folders and other drives follow demand. Release numbers after 1.7 are not fixed.*

**User problem.** Large files are hard to investigate, only `C:` and preset areas are covered, and reports are plain.
**Visible benefit.** Explore the largest files the scan already found, rescan just the part that changed, and, if users ask for it, scan other folders or drives.

**Increments (each one PR; order provisional):**
1. **Read-only large-file explorer.** Show the existing largest-file scan results in their own read-only view. The first action is **Open containing folder**.
   - *Problem:* large files are buried in the scan results.
   - *Benefit:* see the biggest files and go straight to their folder.
   - *Verify:* a fixture with files of known sizes appears in the expected order; Open containing folder opens the right folder; nothing can be selected for deletion.
2. **Size, type and age filters, in small steps** (one filter per increment where practical).
   - *Problem:* a long list of big files is hard to narrow down.
   - *Benefit:* find, for example, old installers or large videos quickly.
   - *Verify:* each filter's results match the fixture's manifest.
   - Recycling from the explorer is not planned. Adding it would be a new deletion ability under the safety gate.
3. **Selected-folder rescan** *(candidate)*. Rescan one folder and update that part of the results.
   - *Problem:* checking one folder after a change means a full scan.
   - *Benefit:* a quick, scoped refresh.
   - *Verify:* after a fixture change, totals for the rescanned folder and its parents match direct measurement, and other folders are unchanged.
4. **Custom-folder and secondary-drive scanning** *(demand-led)*: fixed drives and custom folders in the WPF UI. This ports the WinForms "Advanced" option, then the WinForms UI is retired. It starts only if testers or users ask for it.
   - *Problem:* data on other drives or outside preset areas is invisible.
   - *Benefit:* the same read-only analysis for the folder or drive the user picks.
   - *Verify:* scans of a second fixture drive or folder match direct measurement.
5. **Improved reports:** a clear summary, charts and the three separate byte numbers.
   - **Privacy controls:** reports can redact the user name and profile paths, and an option excludes program inventory.
   - Every report states what is included.
   - *Problem:* plain reports are hard to share and may expose personal paths.
   - *Benefit:* a clear report that is safe to share.
   - *Verify:* a redacted report contains no user name or profile path (tested); a sample opens correctly in a browser.

**Exclusions.** Deletion from the explorer, duplicate removal, cloud-sync actions.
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

## Uninstall and leftover review (later)

**Customer problem.** The registered size of a program can differ a lot from what it really stores, and after an uninstall it is hard to follow what happened to that app and which leftovers remain.
**Visible benefit.** Honest size numbers and a clear, per-app path from uninstall to leftover decisions, using the flows that already exist.

**Increments (each one PR; order provisional):**
1. **Measured storage vs registered size.** Show both, labelled, and never merge them.
   - *Problem:* the "size" users see may be the installer's registered estimate.
   - *Benefit:* users can tell what an app was measured to use from what it declares.
   - *Verify:* fixture programs with known registered and measured sizes show both values with the right labels.
2. **Follow the selected app's uninstall result and leftover decisions.** Keep the selected app in view from the uninstall launch, through its result, to its leftovers, using the existing **Keep**, **Recycle** and **registry backup/restore** flows.
   - *Problem:* after the vendor uninstaller closes, users lose track of the app and its leftovers.
   - *Benefit:* one place shows what happened and what is left to decide.
   - *Verify:* the existing uninstall fixture and test-owned registry keys only; a self-test with screenshots of each step.

**Safety.** Deeper automation (for example removing leftovers without a per-item review) or any new deletion capability goes through the full safety gate (`safety-review` label, adversarial fixtures, fresh-context review, owner reads the risky diff, explicit approval before merge and release). If it cannot be validated responsibly, it is held.

## Duplicate finder (separate track, higher risk)

**Status (2026-11-21).** Demand-led. Phase A starts only if tester or user feedback supports it. It begins with read-only discovery and verification of file contents. Removing duplicates (Phase B) stays a separate safety decision.
- *Customer problem:* copies of the same large files waste space, and users cannot tell true copies from files that only share a name or size.
- *Visible benefit:* a list of content-verified duplicates with their locations, and no action that removes them.
- *Verify:* a fixture with known true duplicates, same-size different-content files and same-name files; only true duplicates are reported as duplicates.

**Phase A (originally "can ship after 1.8"): discovery and review only.** Matches on size, then hash, with bounded effort and progress. The results list each duplicate's location and age, and the user can open the containing folder. **No delete or recycle action.**
**Phase B (held):** recycling duplicates. It ships only after recovery behaviour, hard links, OneDrive placeholders, locked files and "keep at least one copy" rules have dedicated adversarial fixtures, and after targeted external review if our own tests can't settle the edge cases.
**You will learn.** **Staged capability release:** ship the read-only half first and gather evidence before adding risk.

## Further cleanup speed (when measured user impact warrants it)

**Status (2026-11-21).** Not scheduled. The options recorded during 1.6 rc1 testing (see 1.6 increment 8) are parallel deletion across folders and Windows' POSIX delete semantics. Each one would be a separate `safety-review` increment measured with the cleanup benchmark.
- *Customer problem:* very large cleanups (hundreds of thousands of files) take minutes.
- *Visible benefit:* shorter waits, with the same per-file safety checks.
- *Verify:* before/after cleanup benchmark tables, plus every existing Safe Cleanup check passing unchanged.
- *Trigger:* scheduled when testers or the audit's timing records show the wait is a real problem for users, not only on benchmarks.

## Public beta

**User problem.** People outside the owner's PC can't safely install, trust, update or report problems with the app.
**Visible benefit.** A signed install, a working upgrade path, a diagnostics export and clear privacy controls, tested by a small external group.
**Verify.** The acceptance criteria below, run on a clean Windows 11 VM. *(2026-11-21: the 2–3-tester private preview comes first and is separate from this beta. Clean-Windows and relevant distribution checks stay required before any wider beta.)*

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

*Customer problem:* users need a version they can rely on. *Visible benefit:* a stable public release with verified upgrades. *Verify:* the conditions below.

**Ship 2.0** when beta evidence shows stability: no open safety bugs, all fixture and characterization tests passing, and upgrade paths verified.

**Platform decision.** It is based on measurements, not preference. Keep PowerShell + WPF unless a specific layer misses a target. Examples:
- the scan engine is too slow on large drives even after 1.6
- packaging can't support required behaviour
- UI accessibility can't be met

Replace only that layer (for example a compiled scan component). The existing tests are the acceptance gate.

**You will learn.** **Evidence-based architecture decisions:** write down the measurement, the options and why one was chosen.

## Competitor context (checked 2026-11-21 against official pages)

What other tools ship, briefly, and how it shapes this roadmap. These summaries come only from the linked pages. They say nothing about how popular a tool is.
- **WizTree**, on NTFS drives, reads the Master File Table directly, and offers a treemap, a file view that lists files and folders by size, and CSV export ([about](https://diskanalyzer.com/about)). Version 4.34 (17 November 2026) added *Rescan selected folder*. Its duplicate detection matches name and size (optionally date) and does not compare contents ([what's new](https://diskanalyzer.com/whats-new)). *For us:* raw scan speed and a treemap are already common. We compete on explaining change and next steps, keep the treemap as a planned navigation aid, keep selected-folder rescan as a candidate, and require content verification before calling files duplicates.
- **TreeSize** can take snapshots through the Windows Volume Shadow Copy service (administrator rights, local drives) and compare a current scan with an earlier scan or snapshot ([snapshots](https://manuals.jam-software.com/treesize/EN/snapshots.html)). *For us:* "See what changed" compares the app's own saved read-only measurements without administrator rights, so it must state when two measurements are not comparable, stale or partial.
- **WinDirStat** is GPL-licensed and offers treemaps, file-type statistics, largest-file lists, hash-based duplicate detection (its optional sampled-hashing mode labels matches as probable), and cleanup commands ([GitHub](https://github.com/windirstat/windirstat)). *For us:* every visual view needs a text alternative, and any partial or sampled match must be labelled as such, which matches our evidence-based wording.
- **Revo Uninstaller Pro** scans for leftovers after an uninstall in Safe, Moderate or Advanced modes. It shows registry leftovers in a tree where, by default, only items the program created (shown in bold) are deleted, sends files to the Recycle Bin by default, and backs up deleted registry entries for restore ([manual](https://www.revouninstaller.com/online-manual/uninstaller/)). *For us:* our Keep, Recycle and registry backup/restore flows cover similar ground. The gap is following one app from uninstall to its leftover decisions. Automatic leftover removal would need the full safety gate.
- **Windows** offers *Cleanup recommendations* (temporary files, large or unused files, files synced to the cloud, unused apps) and Storage Sense, which removes items such as temporary files automatically ([Microsoft Support](https://support.microsoft.com/en-us/windows/experience/storage-filemanagement/free-up-drive-space-in-windows)). *For us:* we do not copy built-in cleanup. We explain what grew and which app is likely involved, and only link to Windows' own tools (see *Not scheduled*).
- **CCleaner Health Check** combines browser tracking-data cleanup, junk-file cleanup and startup-program changes in one analysis; the startup-program changes need the paid Professional edition ([support article](https://support.ccleaner.com/articles/en_US/Master_Article/what-is-health-check)). *For us:* we keep explicit per-item review and narrow allow-lists rather than broad one-pass cleanup.

## Not scheduled (ideas needing a brief)

*Renamed 2026-11-21 from "Later (not scheduled)" to avoid confusion with the* Later *column of the overview.* These need a brief and owner decision first:
- more Safe Cleanup handlers (each with adversarial fixtures)
- native toast notifications
- snapshot diffs in Reports
- cloud-sync awareness, through supported client mechanisms only. *(2026-11-21: excluded are force-closing sync or other clients, elevated (administrator) cleanup, and machine-wide `%ProgramData%` log roots such as `%ProgramData%\Google\DriveFS\Logs`. They conflict with `SAFETY-MODEL.md` and CLAUDE.md's exact current-user-path rule. The safe part is already covered by Safe Cleanup plus increment 4 of the scan-to-action journey.)*
- links to Windows Storage Sense / component cleanup, never run by the app
- localization, including RTL
- an IT/admin mode
- themes and a fuller onboarding

## Open decisions for the owner

1. **Repository visibility and enforcement.** *(Visibility resolved: the repository is public, observed 2026-12-07. Still open: the owner sets up the `main` rules recommended in* Enforcement on `main` *and confirms them here.)*
2. **Distribution channel(s) and signing route.** Decide after the packaging investigation and checking eligibility for your country: Store MSIX, Artifact Signing (USA/Canada individuals), or an OV certificate.
3. **Which account opens PRs.** The CLI account `m-gaber-devvalley` has write access only. Either use it for PRs and the owner account for settings, or sign the CLI in as the owner. *It must not be used to simulate a second reviewer.*
4. **Beta tester group:** who and how many, and how feedback is collected. *(2026-11-21: decided for the private preview only: 2–3 trusted testers, feedback recorded by hand. The public-beta group is still open.)*
5. **Product name and branding** before public beta (not tied to "C:").
6. **Which *Next* item goes first** (added 2026-11-21): the scan-to-action journey or finishing "See what changed". Resolved by the private preview feedback: whichever area testers repeatedly struggle with goes first. *(**Resolved 2026-11-23 by owner decision: Scan-to-action goes first.** The preview feedback was waived, so the decision came from the owner's own use and evidence rather than tester feedback. Increment 1 is the current work.)*
7. **Treemap priority** (added 2026-11-21): stays *Later* unless testers repeatedly struggle to find where space is. *(2026-11-23: with the preview feedback waived, the owner decides from the owner's own use and evidence.)*
8. **Demand-led items** (added 2026-11-21): selected-folder rescan, custom-folder and secondary-drive scanning, and read-only duplicate discovery start only when tester or user feedback asks for them. The owner decides each one from the recorded feedback. *(2026-11-23: with the preview feedback waived, the owner decides from the owner's own use and evidence, and from user feedback if any arrives later.)*
9. **When to start the packaging investigation and further cleanup speed work** (added 2026-11-21): packaging when launch, upgrade or wider distribution becomes a barrier, and cleanup speed when measured user impact warrants it. The evidence is tester feedback and real-run timing, and the owner decides. *(2026-11-23: with the preview feedback waived, the evidence is the owner's own use and real-run timing.)*
