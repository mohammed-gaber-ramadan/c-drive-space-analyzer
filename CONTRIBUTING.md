# Development

Use Windows 11 and Windows PowerShell 5.1. Keep collection in Modules, background entry points in worker scripts, and presentation in Views/UI controllers. Do not add filesystem or registry mutation to measurement or monitoring.

Preserve shared locking, retained process handles, diagnostics, cancellation and removal revalidation. A Cache name does not establish safety, install age does not prove inactivity, and a missing registration does not prove complete removal. New cleanup roots require narrow ownership rules and adversarial fixtures.

Run TEST-RESULTS.md checks from the project directory, using absolute disposable paths. Native recycling, fixture uninstall, registry restore, WPF and scheduled-task tests are explicit local checks. Never point fixtures at personal folders or actual apps. The schedule test creates one unique task, runs a drive-only check with notifications disabled, then removes it in finally.

GitHub Actions runs parser and non-destructive policy/worker tests on Windows. Local native UI, task lifecycle, Recycle Bin and registry restore checks are also required before release. CI does not establish compatibility with all vendor uninstallers or notification settings.

```powershell
.\Build-Release.ps1 -StagingDirectory 'C:\Path\To\DisposableStage' -PackageDirectory 'C:\Path\To\ReleaseOutput'
```

The build packages only the explicit allow-list in Build-Release.ps1. It fails if any repository root file is unclassified, so add a new script to the runtime or development list. After compressing, it verifies that the archive contains nothing else. Extract the ZIP to a fresh folder and rerun UI checks there. Check that no Reports/History contents, registry backups, secrets or fixtures are packaged. Update Version.json, Settings.json and Maintenance-Settings.json together, along with release notes, evidence and any versioned document headings. `Tests\Test-ReleaseConsistency.ps1` (also run in CI) enforces this. Never commit runtime state or generated ZIPs. Disable monitoring in an older copy before upgrading to another folder.
