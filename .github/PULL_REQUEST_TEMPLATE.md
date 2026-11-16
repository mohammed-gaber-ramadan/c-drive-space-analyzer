<!--
Rules: CLAUDE.md ("How we work", "Bug lifecycle"). Delete guidance comments as you fill sections in.
Safety-gated changes (deletion, recycling, registry, uninstall, scheduled tasks, signing, updates, privacy) need the `safety-review` label.
-->

## Linked issues
<!--
`Fixes #N` only when this PR FULLY resolves #N and targets `main`; GitHub then closes #N on merge.
Partial or related work: `Refs #N` / `Part of #N` (does not close).
Write "None" if there is no issue.
-->

## Change summary
<!-- What changes and why. Scope: what this PR deliberately does NOT do. -->

## User outcomes and safety invariants
<!-- Written before implementation. What the user must end up with, and what must stay true throughout (for example "no imported history is removed while retention preferences are unknown"). Tests and review are checked against these. -->

## Bug regression evidence
<!-- Bug fixes only ("Not applicable" otherwise). The regression test's result on the buggy commit (failing for the reported reason) and on the fix (passing), with commits. If that wasn't practical, say why. -->

## Risks and safety impact
<!-- What could go wrong, who is affected, how we recover. Say whether any destructive path is touched. -->

## Test evidence
<!-- Only checks that ACTUALLY ran, with their results. Expected values must come from the fixture/spec, not from the code under test. List any KNOWN DEVIATION lines. -->

Final commit: `<sha>` · Package: `<zip name>`, SHA-256 `<hash>`, contents checked against the build allow-list. (Docs-only PRs that add no files: "Package: not applicable".)

| Check | Where | Result |
|---|---|---|
|  |  |  |

## UI evidence
<!-- Self-test output and screenshots for UI changes. "Not applicable" otherwise. -->

## Manual verification steps
<!-- Steps the owner can follow, including from the extracted release ZIP where relevant. -->
1.

## What is unverified
<!-- Checks not run and why (for example: needs an unlocked session, a clean VM, symlink rights). -->

## What I learned / Verification / Remaining uncertainty
<!-- Plain-language notes for the owner. Link every issue this PR leaves unresolved. -->

## Release status
<!-- Merging puts this on `main` only. It is NOT released until a published release includes it. -->
- [ ] Not yet released (merged changes stay "fixed on `main`, unreleased" until a release ships them)

## Review
<!-- Fresh-context AI review: what it was given (criteria, invariants, callers, tests, safety rules), each finding and its resolution or reason declined, and which checks were rerun. It is not independent human assurance. -->

## Owner acceptance
<!-- Left for the owner. Do not fill in on the owner's behalf. -->
**Pending owner decision.** The owner adds a dated comment:
`Owner acceptance: accepted YYYY-MM-DD; evidence reviewed: <list>; known limits: <list>`
