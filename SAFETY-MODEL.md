# Safety model - 1.5.1

Analysis reads metadata and writes its own reports/history. Storage scans list each folder once into an in-memory inventory that exists only for that scan; it never decides what may be deleted, and Safe Cleanup re-reads and re-validates everything at action time. Folder links below a scanned area are never followed. Shortcut analysis reads .lnk target metadata without launching targets. Default scans upload nothing. Registry review/backup reads exact app-key values and stores them locally. Only the optional confirmed WinGet update query contacts the configured public source; it may use installed package/version identifiers.

Today and application-storage measurements use only local metadata. Saved measurement time, inferred associations, partial coverage and logical-size limitations are explicit. App measurements cannot add cleanup candidates. Quiet monitoring is opt-in and runs a verified limited-permission task bound to this folder. Its sole operations are metadata checks, local state writes and optional new/escalated-alert notifications. It cannot clean or uninstall. Disable removes only its owned task. See DAILY-STORAGE.md for thresholds, budgets, overlap protection and upgrade instructions.

## Data folder, settings and migration

- **One data folder:** settings, history, Keep decisions, registry backups, audits and reports live in `%LOCALAPPDATA%\CDriveSpaceAnalyzer`. The UI, the CLI, every worker and the scheduled monitor resolve it through `Modules/AppData.psm1`. A monitoring task enabled by 1.6.6 or later names its data folder explicitly.
- **Copy-only migration:** the first start copies the earlier data from the app folder once. Every file is verified by length and SHA-256. A separate backup copy of the earlier settings and History is made, and the original folder is never changed or deleted.
- **Never overwritten, never followed:** existing files in the data folder are never overwritten. Links are never followed or copied, and self-test leftovers are skipped. A crash part-way through repeats the steps safely on the next start, because the record is written last.
- **Conflicts are kept, not discarded:** customized thresholds that disagree, such as a full-scan low-space value of 12 GB and a monitoring value of 15 GB, are both kept. One is used provisionally until the owner chooses on the Settings page.
- **Unknown retention means keep everything:** if the earlier `Settings.json` cannot be read (in use, access denied) or is not valid settings data, and the data folder has no readable settings of its own, migration does not save defaults in its place. It records the run as incomplete and writes a retention hold (`Migration\Retention-Hold.json`). While the hold exists, `Remove-ExpiredSnapshots` and `Remove-ExpiredReportFolders` remove nothing, so every entry point (UI, CLI, workers) is covered. Every start retries reading the earlier file, and the Settings page offers Retry. The hold ends only when real settings are saved: recovered from the earlier file, or confirmed by the owner with Save. A backup is reported only when its copy was verified.
- **Saving settings is inert:** Save and Reset write only `Settings.json`, atomically, after validation. They never start a cleanup, never change monitoring (on or off, schedule, watches) and never touch history, backups or Keep decisions. An unreadable `Settings.json` is kept as a dated copy before it is replaced.
- **Self-tests are isolated:** UI self-tests run in a disposable data folder and never import or change the real one.

## Program removal

Select one program and review its name, publisher, version, location, method and exact command. The registration is re-read before launch. Vendor EXEs run directly; MSI uses an exact product GUID. Script hosts, missing executables, ambiguous commands, NoRemove registrations and Store apps route to Windows Installed Apps. UAC is controlled by Windows/the vendor; the whole app does not require elevation. There is no batch silent uninstall, forced registry cleaning or system-component removal.

After a vendor process exits, registrations and leftovers refresh. Some uninstallers hand off to another process: finish that UI and refresh again. Process exit, reboot requests or missing registrations do not prove every related file is removed.

## Leftovers

Old temporary candidates are limited to .tmp/.temp/.log/.dmp under current-user Local Temp, older than 14 days by default. Age and extension are review evidence, not proof a file is disposable.

Broken-shortcut candidates require a missing target on an available fixed local drive. UNC, offline/removable drives, shell IDs, empty/advertised targets and access errors remain unknown. Current-user/common desktop and Start Menu locations are inspected. Common shortcut removal may fail without privileges; failures are reported without elevation.

Post-uninstall scans use the captured installation path, exact app-name and publisher/app-name locations under AppData/ProgramData, and exact app-specific user/machine registry keys. Recorded exclusive app folders can be individually selected for Recycle Bin after inspection; this includes retained settings or work inside the selected folder. They are never auto-selected by bulk file selection. Metadata fingerprints, current registrations, shared ownership and reparse paths are checked again before removal. An explicit former-name-only match remains inspection-only.

Only supported exact HKCU app keys can be removed. The subtree is backed up and its fingerprint verified before deletion; its values/subkeys can be restored through the UI. Existing keys are never overwritten by restore. Backups are not full system-state or ACL backups and can contain sensitive app settings; keep them private. Machine/system/shared keys are inspection-only. Registry entries cannot go to Recycle Bin.

Keep choices persist and are enforced by the worker. No old/unused/outdated recommendation triggers an uninstall. Usage is sampled only during scans, unknown initially, and never inferred from install date. A newer coinstalled version is local evidence for review, not proof of vendor support status.

## Recycling

A scrollable confirmation lists every selected eligible file and reason. At action time each file's root, length, last-write timestamp, target/age and ancestors are checked again. Changed files and links are rejected. Recycle Bin is the only removal route for these findings; no permanent-delete fallback exists. Intent and result are audited. Recycle Bin occupies space until emptied separately.

## Existing Safe Cleanup

Multi-select and Clean All remain available for explicit application cache/temp/log roots. Generic cache-name eligibility was removed. Arbitrary Cache folders, OneNote working cache, synced cloud data and system directories are rejected by cleanup handlers.

Safe Cleanup runs in a background worker (`SafeCleanup-Worker.ps1`). The user interface never measures or deletes files itself. A read-only preview measures the selection for the confirmation, and cleanup runs only after the user confirms. The worker does not trust the user interface. It repeats every check through `Modules/SafeCleanup.psm1`:

- **Validation:** every requested path is normalized and must exactly match an approved root reached without any link. Duplicate or nested selections are cleaned once.
- **Action-time checks:** every file, and every folder emptied by the cleanup, is deleted through a single Windows handle. The item is opened without following a link in its last path element. Its real final location is read from that handle and must lie inside the approved root (the root itself is never deleted). The item is then deleted through the same handle, so nothing can be swapped between the check and the deletion. A folder swapped for a junction after listing is refused, not followed, and so is an item that became a link. Links are never followed, removed or unlinked. Items that disappeared because their own app removed them are counted as vanished, not as failures.
- **Outcomes:** files that cannot be deleted (locked, read-only) are reported as failures. Folders that cannot be read are reported separately, because their file count is unknown. Skipped links are counted separately, not as failures. Root folders are kept.
- **Three separate numbers:** the estimate from the confirmation preview, the bytes actually deleted, and the measured free-space change are recorded separately. The free-space change is measured for each location on its own, and other activity on the PC can affect it.
- **Audit records:** `History\Cleanup-Audit.jsonl` (in the per-user data folder) holds one JSON object per line, all sharing a RunId. Each run writes `RunStarted`, then `LocationStarted` before any deletion in a location and `LocationFinished` after it, then `RunFinished`. Failures and partial results are recorded with what was already deleted. The log rotates at 5 MB.
- **Stopping:** stopping is cooperative. The user's Stop button, closing the window or the app disappearing makes the worker stop before its next file, or before the next folder while a location is still being listed. Since 1.6.5 the per-file loop runs in C# and checks for the stop request before every file, with no polling interval; whether the starting app still runs is checked at most every 500 ms, as before. A location stopped during listing deletes nothing, and its remaining size is recorded as unknown. The cleanup worker is never force-terminated. Closing the window asks for confirmation and waits for the worker to stop.
- **Interrupted runs:** if a run never records `RunFinished` (crash or power loss), the next app start reports it. Locations that were in progress are labelled "Unknown". Deletion never resumes automatically. Each run's outcome is reported once.
- **One cleanup at a time:** only one cleanup can run at a time. A named mutex per history folder is taken by the shared run itself, so the worker, the WPF UI and the legacy WinForms window all respect it. All operations also share the app's operation lock, including while the confirmation dialog is open.
- **Audit honesty:** if an audit record cannot be written (for example, the file is locked), the run's totals still include everything deleted. A location without a recorded result is labelled "Unknown" in the report.
- **Known limits:** the audit keeps one previous rotated file (`Cleanup-Audit.previous.jsonl`). An unreported interrupted run older than two rotations (about 10 MB of audit history) is no longer reported. `Clear-KnownSafeFolder` remains as an in-process helper for the self-tests. It uses the same validated, handle-based deletion but writes no audit, and the app's cleanup paths do not use it.

No real installed program was uninstalled during development. Tests use disposable files and a harmless fixture uninstaller.
