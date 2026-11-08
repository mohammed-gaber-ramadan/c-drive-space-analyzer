# Safety model - 1.5.0

Analysis reads metadata and writes its own reports/history. Shortcut analysis reads .lnk target metadata without launching targets. Default scans upload nothing. Registry review/backup reads exact app-key values and stores them locally. Only the optional confirmed WinGet update query contacts the configured public source; it may use installed package/version identifiers.

Today and application-storage measurements use only local metadata. Saved measurement time, inferred associations, partial coverage and logical-size limitations are explicit. App measurements cannot add cleanup candidates. Quiet monitoring is opt-in and runs a verified limited-permission task bound to this folder. Its sole operations are metadata checks, local state writes and optional new/escalated-alert notifications. It cannot clean or uninstall. Disable removes only its owned task. See DAILY-STORAGE.md for thresholds, budgets, overlap protection and upgrade instructions.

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

Multi-select and Clean All remain available for explicit application cache/temp/log roots. Generic cache-name eligibility was removed. Arbitrary Cache folders, OneNote working cache, synced cloud data and system directories are rejected by cleanup handlers. Root and file ancestors are checked for reparse points; only successful deletions count toward deleted bytes.

No real installed program was uninstalled during development. Tests use disposable files and a harmless fixture uninstaller.
