# C Drive Space Analyzer

[![Download the latest Windows app](https://img.shields.io/badge/Download-Windows%20ZIP-0969DA?style=for-the-badge)](https://github.com/mohammed-gaber-ramadan/c-drive-space-analyzer/releases/latest)

On the release page, choose the `C-Drive-Space-Analyzer` ZIP under **Assets**.

## Screenshots

These screenshots show the 1.7 preview with sample data.

**Today — scan and track storage**

![Today dashboard showing a storage trend](https://raw.githubusercontent.com/mohammed-gaber-ramadan/c-drive-space-analyzer/main/docs/screenshots/today.png)

**Scan results — explore storage and cleanup options**

![Scan results showing top space consumers and safe cleanup options](https://raw.githubusercontent.com/mohammed-gaber-ramadan/c-drive-space-analyzer/main/docs/screenshots/scan-results.png)

**Safe Cleanup — review selected locations**

![Safe Cleanup screen with a location selected for review](https://raw.githubusercontent.com/mohammed-gaber-ramadan/c-drive-space-analyzer/main/docs/screenshots/safe-cleanup.png)

A Windows 11 storage dashboard that investigates what is using space on `C:`. Version 1.7.0 (currently a private preview, see [RELEASE-NOTES.md](RELEASE-NOTES.md); v1.6.1 is the latest stable release) adds a free-space trend, the top growing watched locations and a labelled "Likely app" to Today. Private preview 2 also makes the Today scan results easier to act on, adds **View app storage** on Findings, states each scan's scope, time and coverage, and explains which apps use files Safe Cleanup left in place (read-only; the app never closes them). Release 1.6.1 added **Scan C: drive** on Today: one click scans `C:` read-only and shows what uses the most space and the safe cleanup options, each with a next step (open the folder, view the finding or review the cleanup). Release 1.6.0 made full scans and Safe Cleanup much faster, runs cleanup in the background with live progress and a safe Stop, adds a Settings page, and keeps your data in `%LOCALAPPDATA%\CDriveSpaceAnalyzer` so upgrading no longer replaces it. See [RELEASE-NOTES.md](RELEASE-NOTES.md) for upgrade and recovery steps. Existing storage scans, history, reports, program removal, leftovers review, Today and quiet monitoring remain available.

## Run it

Double-click **Run C Drive Space Analyzer.cmd** to open the modern dashboard. Windows may show a SmartScreen notice because this is a local script, not a signed commercial executable; choose **More info → Run anyway** only if you trust the copy you received.

The dashboard opens maximized on **Today**. Its navigation includes Full storage analysis, searchable Findings (with **View app storage** for a folder that belongs to exactly one app in the saved program inventory), Safe Cleanup, Installed Programs, Temp Files and Leftovers, Quiet monitoring, Reports & History, and About. Read-only checks run in a separate background process, display elapsed activity, disable competing actions, and can be cancelled.

During an operation, a pinned activity panel below the header stays visible independently of page scrolling. It shows current work, elapsed time, estimated stage progress and a Cancel button for read-only scans. Unknown-duration work animates until a stage estimate is available. Long gaps in worker updates are identified; only verified successful completion shows 100%. **Start new scan** always opens Full storage analysis and scrolls to its controls. Cleanup/uninstall cannot be forcibly cancelled from this panel. Completed, cancelled and failed feedback remains visible until dismissed or replaced by the next operation.

## New in 1.5: a useful daily view

**Today** shows live C: free space, free-space change between watched-folder checks, up to three evidence-based next actions, and recent checks. Click **Check watched locations** to establish a local baseline. Until then, it clearly says no baseline exists. Recommendations show their measurement time and coverage; **Why these recommendations?** shows paths and evidence. Use **Full storage analysis** for partition-wide investigation. A quick check covers selected hotspots, not the whole drive. **Scan C: drive** runs the read-only full scan in one click with your saved scan settings and then shows, on Today, *Top space consumers* and *Eligible for Safe Cleanup*, each with a next action (Open folder, View finding, Review cleanup). Since scan-to-action increment 1 (1.7 private preview 2), a broad folder also shows the largest folder the same scan found inside it, and every row says whether it is eligible for Safe Cleanup. Review cleanup only pre-selects the location; Safe Cleanup still asks for review and confirmation.

In **Installed Programs**, select an application and click **Storage details**. The app measures its registered installation and recognizable profile locations, showing installation, app data, caches and logs, with paths and association evidence. CSV/HTML/JSON reports appear in Reports & History. Sizes describe logical files, may include shared data, and are not estimates of safely recoverable space. Unknown locations and synchronized user documents are excluded; capped or inaccessible results are marked partial.

**Quiet monitoring** starts off. Choose watched locations, thresholds and an interval of 1-24 hours, then review **Save and enable monitoring**. It creates one limited-permission Windows task tied to this app folder. Checks run only while signed in, use metadata, and exit when finished. They never clean, uninstall or upload anything. Notifications appear only for new or escalated low-space/log/cache/growth alerts; Windows notification settings may suppress them. Alerts remain available on Today. Snooze pauses scheduled checks for 24 hours; Disable removes the app-owned task. Disable monitoring **before moving, upgrading or removing the folder**, then enable from the new copy. No administrator account or always-running service is required in a normal Windows configuration; organizational task policies may block enabling it.

The six default watch locations are OneDrive and Google Drive diagnostic logs, user Temp, pip cache, npm cache, and VS Code cache. Configure these under Quiet monitoring. Quick checks are bounded to about 60 seconds and skip reparse/cloud-placeholder entries. Missing locations are not evidence of zero application storage. Incomplete checks do not generate folder-growth or cache-size alerts. History retains the last 60 checks. See [DAILY-STORAGE.md](DAILY-STORAGE.md) for coverage and lifecycle details.

## New: program removal and leftovers

Open **Installed Programs** and click **Refresh programs and leftovers**. Review a selected program's registered uninstall command, confirm it, then finish its vendor wizard or Windows Installed Apps. The application refreshes registrations and checks for leftovers after the vendor process exits.

On **Temp Files and Leftovers**, review old temporary files and broken local shortcuts. Select one or multiple eligible files and confirm to send them to Recycle Bin. Recorded app folders and exact app-specific user registry residues can be selected individually after inspection. Folder removal uses Recycle Bin; registry removal first creates a verified backup. **Keep selected item** persists your choice, and **Restore registry backup** restores an absent backed-up key. For a program removed before history was recorded, enter its former name and scan.

See `UNINSTALL-AND-LEFTOVERS.md` for the workflow and practical limits. The program checks known recorded locations and exact app registry names; it cannot prove that every related item anywhere on disk has been found. System/shared keys remain protected. Recommendations show their evidence; usage is sampled during scans and starts as unknown. An optional confirmed WinGet query can check available updates without changing applications. Recycling is reversible and does not reclaim space until Recycle Bin is emptied separately.

The full storage tool begins a read-only scan when you click **Start analysis**. It shows progress and writes only its own reports and history. Cleanup and uninstall remain separate, reviewed actions.

For a complete accessible-folder ranking across the partition, tick **Exhaustive full C: folder tree (slower)** before starting. This traverses C: once and calculates each accessible folder’s total, including large folders outside the user profile. It still skips Windows junctions/symbolic links and inaccessible locations; Windows-protected locations remain classified as **Do not touch manually**.

Reports are saved under `Reports\Scan-YYYYMMDD-HHMMSS` in your data folder, `%LOCALAPPDATA%\CDriveSpaceAnalyzer` (shown on the Settings page):

- `C-Drive-Space-Report.html` — easiest report to read
- `C-Drive-Space-Report.txt` — concise text summary
- `C-Drive-Space-Report.csv` — spreadsheet-friendly findings

The app keeps the newest 30 `Scan-*`, `Companion-*` and `Maintenance-*` report folders of each kind, and the newest 60 `History\Snapshot-*.json` scan snapshots (both adjustable on the Settings page). Older ones are deleted permanently after each scan and when the dashboard starts. Only folders and files whose names match the app's own timestamped patterns are removed. Anything else you put in `Reports` or `History` is left alone, and links inside report folders are unlinked without being followed. To change the limits, use the Settings page: `0` keeps everything, other values are 5-1000. A value outside that range in an older or hand-edited `Settings.json` is used as the nearest allowed value.

## Optional Safe Cleanup

After a scan, tick one or more rows and click **Review and clean selected**, or click **Review and clean all**. Select All and Clear Selection controls are also available. Batch cleanup operates only on explicitly allow-listed cache, temporary, crash-dump, and diagnostic-log folders that the report marked **Safe to clean**. A read-only background review measures the selection, then the app asks for confirmation. The confirmation shows the combined location count, file count, estimated size, the paths, and anything not included (for example, duplicates or folders that are no longer approved).

Cleanup runs in the background, so the window stays responsive. The pinned activity panel shows the current location, files deleted so far, elapsed time and an estimated percentage. **Stop after current file** ends the cleanup safely between files; files already deleted stay deleted, and nothing else is touched. If you close the window during cleanup, the app asks first, then stops after the current file before closing. If the app or the PC stops unexpectedly, the next start reports what is known. Any amount it cannot know is labelled "Unknown", and deletion never resumes on its own.

Cleanup removes the contents of each selected location only. It keeps the folder itself, never runs automatically, and cannot act on system folders, user data, unknown folders, project folders, or **Review first** findings. Every location and every file is checked again just before deletion, and links are never followed. When the cleanup ends, the Safe Cleanup page shows its result: the outcome, the files and data deleted, the duration, the measured C: free-space change (other activity on the PC can affect it) and, separately, the review's estimate. A table shows each location's result and what is left. Recorded examples explain why items remain (in use, access denied, skipped for safety, unknown), and **Review again** runs the normal review and confirmation for locations with items left. **Back to cleanup list** returns to the list. Each run is recorded in `History\Cleanup-Audit.jsonl` (one JSON object per line, rotated at 5 MB with one previous file), with a record before and after each location. Close OneDrive/Google Drive before cleaning their diagnostic logs. Files held open by an app are skipped and reported, and folders that cannot be read are reported as well.

## What it scans

It measures C: capacity and its main areas, then automatically inspects the current user profile, including `AppData\Local`, `AppData\Roaming`, Microsoft and OneDrive folders, Google Drive logs (when installed), Temp, Store packages, pip/npm/NuGet, VS Code, Codex, Gradle, Maven, and crash dumps. It recursively drills into the largest folders to the selected depth.

Each scan saves a compact local snapshot under `History` in the data folder. On a later scan the report identifies location growth against the prior snapshot, including configured log/cache thresholds. Change the large-file size, warning thresholds, retention and scan defaults on the **Settings** page. One set of warning thresholds is shared by full scans, Today, quiet monitoring and the drive cards.

**Your data folder.** Settings, history, Keep decisions, registry backups, audits and reports live in `%LOCALAPPDATA%\CDriveSpaceAnalyzer`, separate from the app files, so extracting a new version never replaces them. The first start of this version copies the earlier data from the app folder once, verifies every copy, makes a backup copy and leaves the original files untouched. The package no longer contains `Settings.json`, so extracting this version over an earlier folder keeps your earlier settings file for that first start to import. If the earlier copy is in a different folder, use **Settings > Import from an earlier app folder**. A file that is in use during the copy is listed on the Settings page; close the program using it and import from the same folder again.

Access-denied locations are skipped and counted; the scan continues. System-managed locations such as Windows, Program Files, WinSxS, DriverStore, and System Volume Information are clearly marked **Do not touch manually**.

## Safety labels

- **Safe to clean** — caches, temporary data, and log hotspots; close the owning application and prefer its own cleanup command/settings.
- **Review first** — data that may be useful or app-managed; inspect it and use the owner app’s cleanup/reset option.
- **Do not touch manually** — Windows or installed-program locations; use Windows Storage, Disk Cleanup, or the owning app.

An oversized OneDrive or Google Drive log folder at or above the default 1 GB alert threshold is explicitly highlighted. Analysis never deletes files.

## Advanced mode / unattended mode

In the window, enable **Advanced** to scan a semicolon-separated list of folders and choose a depth.

For unattended use, open PowerShell in this folder and run:

```powershell
.\C-Drive-Space-Analyzer.ps1 -NoUI -Depth 4 -MinimumSizeMB 200 -LogAlertGB 1
```

For the exhaustive full-drive tree in unattended mode:

```powershell
.\C-Drive-Space-Analyzer.ps1 -NoUI -FullDriveTree -Depth 3
```

To target only selected folders:

```powershell
.\C-Drive-Space-Analyzer.ps1 -NoUI -TargetPaths 'C:\Users\YourName\AppData\Local','C:\Users\YourName\Downloads' -Depth 3
```

## Development and verification

Source requires Windows PowerShell 5.1 and built-in WPF; no additional runtime or package installation. See [ARCHITECTURE.md](ARCHITECTURE.md), [CONTRIBUTING.md](CONTRIBUTING.md), [SAFETY-MODEL.md](SAFETY-MODEL.md), and [TEST-RESULTS.md](TEST-RESULTS.md). Git excludes all runtime Reports, History, local inventories, registry backups and test outputs. The repository does not contain the user's scan data. A Windows GitHub Actions workflow runs parser, policy and worker checks on pushes and pull requests.

## License

C Drive Space Analyzer is licensed under the [MIT License](LICENSE).
