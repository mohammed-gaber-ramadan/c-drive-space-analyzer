# Cleanup handlers - 1.5.1

Existing Safe Cleanup supports single/multiple/all eligible roots, explicit confirmation and nested-path deduplication. Eligibility now uses exact current-user paths in Modules/CleanupPolicy.psm1:

- Local Temp, CrashDumps, npm-cache, pip Cache
- Local Microsoft OneDrive logs and Google DriveFS Logs
- Roaming npm-cache
- Cache/Code Cache/GPUCache under recognized Roaming apps: Asana, Slack, Canva, Code, Cursor, Televzr Light

These handlers retain roots, skip reparse paths and report locked/inaccessible files. Close related apps first. Arbitrary cache-named directories, OneNote working cache, projects, synced cloud files, Windows/Installer, Docker/WSL/VM data and personal content remain excluded.

The separate Leftovers page sends reviewed old temporary files and broken shortcuts to Recycle Bin after revalidation, records intent/results and verifies source absence. Exclusive recorded app folders can be individually reviewed and recycled after unchanged-tree and current-ownership checks. Shared/system/unverified folders remain inspection-only. Exact current-user app registry keys can be individually reviewed, backed up, verified and removed; the Restore action refuses to overwrite existing data. Machine/shared/system keys stay protected. Keep choices block removal.

Use Safe Cleanup for immediate recovery from approved roots. Recycling preserves recovery from Recycle Bin and does not itself free disk space.
