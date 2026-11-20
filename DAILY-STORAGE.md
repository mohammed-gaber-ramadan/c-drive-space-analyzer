# Daily storage features - 1.6.1

## Today

The opening screen reads C: free space live. Other recommendations come from the last saved watched-folder check, with time and coverage shown. A fresh installation asks for a baseline. The **What changed** tile summarises the C: free-space trend (below) in one line, from the same saved scans and checks, so the two never disagree. Free-space change can reflect unrelated application activity. The live low-space warning takes priority over saved alerts. Evidence shows exact paths before any action.

Quick checks cover selected hotspots, not the whole drive. Use Full storage analysis for partition investigation and to prepare the existing Safe Cleanup list. Neither quick checks nor app measurements automatically select items for removal.

### Scan C: drive (1.6.1)

**Scan C: drive** on Today runs the same read-only scan as Full storage analysis, with the saved scan settings (minimum folder size and drill-down depth from Settings; never unsaved edits on the Full storage analysis page). Progress and Cancel appear in the pinned activity panel and the user stays on Today. When the scan finishes, Today shows two short ranked lists:

- **What uses the most space**: the largest measured areas. A folder includes the folders inside it, so the sizes overlap; a row inside a larger listed row says "Part of ... - not extra space", and the sizes are never added together. Actions: **Open folder** (exactly the shown path) and **View finding** (selects that row on Findings).
- **Safe cleanup options**: only locations the existing Safe Cleanup policy marks eligible (`Modules\CleanupPolicy.psm1`). The total is labelled "Up to ..." and counts a location inside another eligible location once. **Review cleanup** only pre-selects that one location on the Safe Cleanup page (clearing other ticks); nothing is measured or deleted until the user starts the existing review and confirms, and every action-time check still applies.

The card also states coverage, from the scan's `Scan-Summary.json`. A completed scan with full coverage says "Scan complete. No unreadable folders were recorded in the scanned areas." A completed scan where some folders could not be read (normal for system folders without administrator rights) says, calmly, "Scan complete. Some folders couldn't be read. Results reflect the locations scanned.", with the skipped-folder count in the details line underneath. The card also says when the sizes were measured and with which options. A cancelled scan (grey) or a failed scan (red) has its own status wording, says nothing was changed, and labels any results shown as coming from the earlier scan, including their coverage line. Results are kept for the current session only; a later version may show the last scan after a restart.

### C: free-space trend (in development for 1.7, not yet released)

Below the scan card, Today shows how C: free space changed between the first and the last **saved** measurement: the amount and direction ("fell by" / "rose by", GB or MB), the period (its length and both dates and times), the free space at each end, the time of the last measurement (local time, and whether it came from a full scan or a watched-folder check), and a small chart with one dot per measurement. The live **C: AVAILABLE** value is not part of the trend, and no new measurement is taken to draw it.

- **Sources:** full-scan snapshots (`History\Snapshot-yyyyMMdd-HHmmss.json`) and the watched-folder check state (`History\Quiet-State.json`: the latest and previous check plus its list of up to 60 earlier readings). Both measure C: only. Only the newest 1,000 snapshot files are read.
- **What counts:** a record is used only when its JSON parses, any drive it names is C:, free space is a whole number of bytes from 0 to the drive size, and its time carries a time zone and is not in the future. The earlier-check list stores no drive size, so it is checked against the size recorded in the same file. Anything else is skipped and counted ("N saved records were skipped..."), never repaired or deleted. Readings in the same second count once; a full scan is kept over a check.
- **States:** no measurement ("No saved C: measurements yet" and how to make one), one measurement (its value and time; a change needs a second one), two or more (the change), and gaps. When two measurements are more than **7 days** apart the card says so, with the longest gap's dates, and the chart's line breaks there. Nothing is assumed between two measurements; the change compares only the first and the last.
- **Not read:** files beyond the read limit, linked files (not followed) and files in use at that moment are listed separately ("N saved files were not read ..."), because nothing is known about them.
- **Read-only:** the trend never writes, moves or deletes anything. A trend that cannot be read shows a short message on its own card only. Parsed snapshots are kept in memory while the app runs (snapshots never change once saved), so opening Today does not re-read them all.
- **Limits:** a full scan's time is when it saved its snapshot, at the end of the scan; free space was read near its start, so on a long scan the time shown can be a few minutes late. Full scans record total free space (Windows `FreeSpace`); checks record the space available to you (`AvailableFreeSpace`). They are the same unless disk quotas are set, in which case the two kinds of reading can differ. Readings saved while the PC clock was ahead count as "in the future" and are skipped until that time passes.
- **Not here:** which application is behind a location. The next section covers which locations grew, and adds a separately labelled "Likely app" inference.

### Top growing locations (in development for 1.7, not yet released)

Below the trend, Today shows up to **three** watched locations with the largest measured increase between the last two saved watched-folder checks: the location's name and path, how much it grew (GB or MB), its size at each check, and the time of **both** checks (local time).

- **Source:** `History\Quiet-State.json`, which keeps the per-location sizes of exactly two finished checks (the latest and the one before). Older checks keep only their free space, so this pair is the only comparable pair the app holds. A check that is stopped or fails never writes the file, so a saved check is always a finished one.
- **Complete and comparable:** both checks have a valid time (with a time zone, not in the future) and the earlier one is strictly earlier. A location counts only when it has the same normalized path in both checks (drive-letter path; upper/lower case, `/` versus `\` and a trailing `\` are ignored; listed once per check), exists in both, and was **measured completely in both** (no time or entry budget reached, no unreadable folder, no link skipped) with a whole-number byte size. A partial reading is never compared, however large it looks.
- **Growth:** current size minus earlier size, greater than 0. Locations that shrank or did not change are not shown. Largest first; equal increases are ordered by path. Only the first 500 watched locations per check are read.
- **States:** **No comparable checks yet** (no check saved, only one, or no location complete in both; the card says what to do: run Check watched locations again later), **No growth found** (comparable locations exist and none grew), a normal list of one to three growing locations (with "N more growing locations not shown" when there are more), and **partial** (some locations could not be compared; the card gives the count and the reasons). "No growth found" and "No comparable checks yet" are different messages on purpose.
- **Read-only:** the card never writes, repairs or deletes anything and adds no new measurement; a larger size is not proof that something is wrong. Each row has **Open folder**, which opens exactly the folder shown (only if it exists and is not a link; links are never followed).

#### Likely app (inference, in development for 1.7, not yet released)

Under the measured numbers of each row, a separate grey box says either **Likely app: X** with one line of evidence, or **Likely app: not named** with the reason. It is an inference, never part of the measured growth: the folder, increase, sizes, times and ranking are exactly what the growth rules above produce.

- **Source (nothing new is collected):** the app-to-location links that App storage already uses, applied to the program list loaded in this session or, if none, the newest saved program inventory (`Reports\Maintenance-*`). If neither exists, the card says so and names no app.
- **Match:** the growing folder equals an app's data location or lies inside it, compared by whole path segments (`...\Foo` does not match `...\Foobar`; upper/lower case, `/` and a trailing `\` are ignored). A folder that merely contains an app's location is not matched.
- **Strong enough to name an app:** only App storage's *known application profiles* (for example OneDrive, Google Drive, VS Code, Cursor, Codex) and a Store app's registered *package folder*. A folder that just has the app's name (or publisher and name) is never enough, and a registered *installation folder* is treated as possibly shared.
- **Named only when exactly one program claims the folder.** Otherwise it is not named: **shared** (inside an installation folder), **ambiguous** (more than one program is linked, or a strong link plus another program's folder-name link), **name only**, **unmapped** (no link), or **link** (the folder or a parent is a junction or symlink: not checked, not followed).
- **Not proof:** an app's data folder growing is not proof that the app caused it. Wording stays "likely", "inferred", "not proof".

## Application storage details

Refresh Installed Programs, select an app and choose Storage details. Measurements cover its registered installation, exact app-name or publisher/app-name profile directories, recognizable OneDrive/Google Drive/Code/Cursor/Codex profiles, and registered Store package-family profiles. Broad installation roots and synchronized user-document roots are not guessed as app data. Inferred/shared associations are labeled.

Parent/child roots are counted once. Each file belongs to one category: recognizable Logs, recognizable Caches, or the location's Installation/Application data category. Rows show their measured root path. Logical file lengths can differ from physical allocation due to compression, sparse files, hard links or cloud storage. Do not sum different applications' totals as exclusive usage: they may share locations. Sizes do not establish recoverable space.

Requests have a 100,000-entry / approximately 60-second budget. Access errors, reparse skips and limits produce partial coverage. A stalled filesystem call can take longer. No recognizable location means unknown storage, not zero. Reports contain Application-Storage.csv, Application-Storage.html and Result.json. Measurement never expands cleanup eligibility.

## Quiet monitoring

Monitoring defaults off. `History\Quiet-Settings.json` in the data folder (`%LOCALAPPDATA%\CDriveSpaceAnalyzer`) holds the schedule, watched locations, notifications and snooze. Warning thresholds are shared with full scans and the drive cards and are edited on the Settings page (shown read-only on the Quiet monitoring page). Intervals are 1-24 hours. Defaults: free space below 10 GB, logs at least 1 GB, caches at least 2 GB, growth at least 1 GB since the previous check. Six selectable current-user watches cover OneDrive/Google Drive logs, Temp, pip, npm and Code caches. There is no arbitrary background project scan.

Enable creates one Windows task named CDSA-Quiet- plus an installation-path hash, starting about five minutes later. It uses the current user's interactive, limited-permission identity and only runs while signed in. Task ownership is verified against the exact script path. Registration is verified before Enabled is saved. Native Task Scheduler service lookup/deletion avoids incomplete CIM task queries observed on some installations. Disable stops and removes only the owned task. Organizational policies may block registration; errors are shown with monitoring left off.

Checks read metadata, never contents, and write only their own state. They skip reparse roots/ancestors/entries, including cloud placeholders. Budgets are 60 seconds overall, 10 seconds and 50,000 entries per watched folder. A mutex prevents overlapping scheduled instances. The process exits when finished; there is no resident service. Manual checks work while monitoring is off or snoozed and never show notification balloons.

Only complete measurements generate folder size/growth alerts. Notifications are limited to newly active conditions or severity escalation. Same-severity repeats are suppressed; resolved conditions can alert again if they recur. Size severity escalates at 10 GB and growth at 5 GB. Windows notification policy or Do Not Disturb may hide balloons; saved alerts remain on Today. Delivery is not guaranteed across notification configurations.

Snooze skips scheduled checks for 24 hours. Save and enable clears snooze. Disable before moving, upgrading or removing the app folder; the old task otherwise still references that location. Enable from the new copy afterward. A task enabled by this version names its data folder, so it reads the same settings and history as the app. Failed checks write History/Last-Monitor-Error.txt. Quiet-State.json retains two snapshots, active alerts and the last 60 summaries, plus one previous file. Reports/history contain local paths and should remain private.

There is no automatic cleanup, silent uninstall, full-drive background index, universal leftover attribution or historical usage reconstruction. Existing confirmation and revalidation rules still protect destructive actions.
