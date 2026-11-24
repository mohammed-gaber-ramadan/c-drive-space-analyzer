# Daily storage features - 1.7.0

## Today

The opening screen reads C: free space live. Other recommendations come from the last saved watched-folder check, with time and coverage shown. A fresh installation asks for a baseline. The **What changed** tile summarises the C: free-space trend (below) in one line, from the same saved scans and checks, so the two never disagree. Free-space change can reflect unrelated application activity. The live low-space warning takes priority over saved alerts. Evidence shows exact paths before any action.

Quick checks cover selected hotspots, not the whole drive. Use Full storage analysis for partition investigation and to prepare the existing Safe Cleanup list. Neither quick checks nor app measurements automatically select items for removal.

### Scan C: drive (1.6.1)

**Scan C: drive** on Today runs the same read-only scan as Full storage analysis, with the saved scan settings (minimum folder size and drill-down depth from Settings; never unsaved edits on the Full storage analysis page). Progress and Cancel appear in the pinned activity panel and the user stays on Today. When the scan finishes, Today shows two short ranked lists:

- **Top space consumers** (named *What uses the most space* in 1.6.1): the largest measured areas. A folder includes the folders inside it, so the sizes overlap; a row inside a larger listed row says "Part of ... - not extra space", and the sizes are never added together. Actions: **Open folder** (exactly the shown path) and **View finding** (selects that row on Findings).
  - **Largest inside, found by this scan** (scan-to-action increment 1: implemented 2026-11-23; on `main` once this PR is merged; not in any release or preview yet): for a broad row such as `C:\Users`, the most specific large folder the same scan already measured inside it. The app steps into the largest folder inside, while it still holds at least 25% of the listed row, and stops when none does (equal sizes: alphabetical path order). It names the folder, its size and its share, with the same **View finding** and **Open folder** actions. Only rows of this scan are used (nothing is measured again), so folders below your scan depth or folders that could not be read cannot appear. A folder reached through a junction or symbolic link is never suggested, nor is a row larger than any folder around it (a different measurement). After a Safe Cleanup run reports its outcome, Today hides the earlier scan results and shows the cleanup outcome near the scan button. Choose **Scan C: drive** for current measurements.
  - Each row also says how it relates to Safe Cleanup: eligible, part of an eligible location, not eligible but containing eligible locations (with their "up to" size), or not eligible.
- **Eligible for Safe Cleanup** (named *Safe cleanup options* in 1.6.1): only locations the existing Safe Cleanup policy marks eligible (`Modules\CleanupPolicy.psm1`). The total is labelled "Up to ..." and counts a location inside another eligible location once. **Review cleanup** only pre-selects that one location on the Safe Cleanup page (clearing other ticks); nothing is measured or deleted until the user starts the existing review and confirms, and every action-time check still applies.

Above the two lists, a short summary block says what the last scan covered, when it ran and what it missed. It is built only from that scan's own `Scan-Summary.json`, never from the current settings (scan-to-action increment 3: implemented 2026-11-24; on `main` once its PR is merged; not in any release or preview yet):

```
Scan complete · Some folders couldn't be read
Scope: Standard C: scan · 3 levels deep · folders shown from 100 MB
Measured: 24 Nov 2026, 14:32 · 128 folders couldn't be read
```

- **Headline:** "Scan complete" with "No unreadable folders recorded" or, calmly, "Some folders couldn't be read" (normal for system folders without administrator rights; the useful results stay).
- **Scope:** the scan kind (*Standard C: scan*, *Exhaustive C: folder tree*, or *Limited to chosen folders*, whose paths are not recorded), the depth, and the minimum folder size. The minimum size is a reporting threshold: it decides which folders are listed, not what was measured.
- **Measured:** the time the scan recorded when it completed (local time), and the number of folders that couldn't be read.
- When the record is missing or unreadable, or lacks a value, the block says "time unavailable", "coverage unavailable" or "not recorded" instead of guessing.
- While a new scan runs, and after one is cancelled (grey) or fails (red), any results still shown are headed "Showing an earlier scan" and keep their original time, scope and coverage. The status line says nothing was changed and names the earlier scan by its recorded time.

Results are kept for the current session only; a later version may show the last scan after a restart.

### C: free-space trend (1.7 private preview)

Below the scan card, Today shows how C: free space changed between the first and the last **saved** measurement: the amount and direction ("fell by" / "rose by", GB or MB), the period (its length and both dates and times), the free space at each end, the time of the last measurement (local time, and whether it came from a full scan or a watched-folder check), and a small chart with one dot per measurement. The live **C: AVAILABLE** value is not part of the trend, and no new measurement is taken to draw it.

- **Sources:** full-scan snapshots (`History\Snapshot-yyyyMMdd-HHmmss.json`) and the watched-folder check state (`History\Quiet-State.json`: the latest and previous check plus its list of up to 60 earlier readings). Both measure C: only. Only the newest 1,000 snapshot files are read.
- **What counts:** a record is used only when its JSON parses, any drive it names is C:, free space is a whole number of bytes from 0 to the drive size, and its time carries a time zone and is not in the future. The earlier-check list stores no drive size, so it is checked against the size recorded in the same file. Anything else is skipped and counted ("N saved records were skipped..."), never repaired or deleted. Readings in the same second count once; a full scan is kept over a check.
- **States:** no measurement ("No saved C: measurements yet" and how to make one), one measurement (its value and time; a change needs a second one), two or more (the change), and gaps. When two measurements are more than **7 days** apart the card says so, with the longest gap's dates, and the chart's line breaks there. Nothing is assumed between two measurements; the change compares only the first and the last.
- **Not read:** files beyond the read limit, linked files (not followed) and files in use at that moment are listed separately ("N saved files were not read ..."), because nothing is known about them.
- **Read-only:** the trend never writes, moves or deletes anything. A trend that cannot be read shows a short message on its own card only. Parsed snapshots are kept in memory while the app runs (snapshots never change once saved), so opening Today does not re-read them all.
- **Limits:** a full scan's time is when it saved its snapshot, at the end of the scan; free space was read near its start, so on a long scan the time shown can be a few minutes late. Full scans record total free space (Windows `FreeSpace`); checks record the space available to you (`AvailableFreeSpace`). They are the same unless disk quotas are set, in which case the two kinds of reading can differ. Readings saved while the PC clock was ahead count as "in the future" and are skipped until that time passes.
- **Not here:** which application is behind a location. The next section covers which locations grew, and adds a separately labelled "Likely app" inference.

### Top growing locations (1.7 private preview)

Below the trend, Today shows up to **three** watched locations with the largest measured increase between the last two saved watched-folder checks: the location's name and path, how much it grew (GB or MB; exact bytes when the increase is under 1 MB or both sizes round to the same text, for example "+1,363 bytes"), its size at each check (with both exact byte counts when the two sizes round to the same text), and the time of **both** checks (local time).

- **Source:** `History\Quiet-State.json`, which keeps the per-location sizes of exactly two finished checks (the latest and the one before). Older checks keep only their free space, so this pair is the only comparable pair the app holds. A check that is stopped or fails never writes the file, so a saved check is always a finished one.
- **Complete and comparable:** both checks have a valid time (with a time zone, not in the future) and the earlier one is strictly earlier. A location counts only when it has the same normalized path in both checks (drive-letter path; upper/lower case, `/` versus `\` and a trailing `\` are ignored; listed once per check), exists in both, and was **measured completely in both** (no time or entry budget reached, no unreadable folder, no link skipped) with a whole-number byte size. A partial reading is never compared, however large it looks.
- **Growth:** current size minus earlier size, **0.5 MB (524,288 bytes) or more** (owner decision 2026-11-23; binary units, like the sizes on the card). Locations that shrank or did not change are not shown. Largest first; equal increases are ordered by path. Only the first 500 watched locations per check are read.
- **Small changes:** an increase from 1 byte to just under 0.5 MB is not called growth. It is not counted in "N locations grew", gets no row and no red, and is listed instead on a neutral line in exact bytes, largest first (up to three, then "and N more"), for example "Small changes under 0.5 MB, not counted as growth: OneDrive diagnostic logs (+1,363 bytes)."
- **States:** **No comparable checks yet** (no check saved, only one, or no location complete in both; the card says what to do: run Check watched locations again later), **No growth found** (comparable locations exist and none grew), **No location grew by 0.5 MB or more** (only small changes; they stay visible on their own line), a normal list of one to three growing locations (with "N more growing locations not shown" when there are more), and **partial** (some locations could not be compared; the card gives the count and the reasons). "No growth found" and "No comparable checks yet" are different messages on purpose.
- **Age of the comparison:** the card compares the last two saved checks, however old they are. When the newer check is 24 hours or more before now, the period line also says how old it is and what to do, for example "The newer check is from 3 days ago. Run Check watched locations for a current comparison."
- **Read-only:** the card never writes, repairs or deletes anything and adds no new measurement; a larger size is not proof that something is wrong. Each row has **Open folder**, which opens exactly the folder shown (only if it exists and is not a link; links are never followed).

#### Likely app (inference, 1.7 private preview)

Under the measured numbers of each row, a separate grey box says either **Likely app: X** with one line of evidence, or **Likely app: not named** with the reason. It is an inference, never part of the measured growth: the folder, increase, sizes, times and ranking are exactly what the growth rules above produce.

- **Source (nothing new is collected):** the app-to-location links that App storage already uses, applied to the program list loaded in this session or, if none, the newest saved program inventory (`Reports\Maintenance-*`). If neither exists, the card says so and names no app.
- **Match:** the growing folder equals an app's data location or lies inside it, compared by whole path segments (`...\Foo` does not match `...\Foobar`; upper/lower case, `/` and a trailing `\` are ignored). A folder that merely contains an app's location is not matched.
- **Strong enough to name an app:** only App storage's *known application profiles* (for example OneDrive, Google Drive, VS Code, Cursor, Codex; the program's whole name must be the expected one, so "Visual Studio Code Insiders" does not count) and a Store app's registered *package folder*. A folder that just has the app's name (or publisher and name) is never enough, and a registered *installation folder* is treated as possibly shared.
- **Named only when exactly one program claims the folder.** Otherwise it is not named: **shared** (inside an installation folder), **ambiguous** (more than one program is linked, or a strong link plus another program's folder-name link), **name only**, **unmapped** (no link), **incomplete** (a program in the list could not be mapped, so "only one program" cannot be shown), or **link** (the folder or a parent is a junction or symlink: not checked, not followed).
- **Not proof:** an app's data folder growing is not proof that the app caused it. Wording stays "likely", "inferred", "not proof".

## Application storage details

Refresh Installed Programs, select an app and choose Storage details. Or, on **Findings**, select a folder and choose **View app storage**: it is available only when the newest saved program inventory ties that folder to exactly one app, by the same rules as Today's *Likely app* (otherwise a short reason is shown beside the button, such as "No single app could be identified for this folder."). The app is checked again when you click; if it changed, you stay on Findings with an explanation. Application storage then opens with that app selected and an "Opened from Findings" line, and any earlier app's results are cleared. Nothing is measured until you choose **Measure selected app**. **Choose program** clears the line. The association is inferred from the inventory, not proof of ownership.

From Findings, **Review supported cleanup** appears only after the selected app's measurement has succeeded. It is hidden again after a failure, a cancellation or a change of app, and it still only opens the existing Safe Cleanup review. If a measurement cannot start or does not complete, the page says so, keeps the app selected, shows no sizes and lets you try again. View app storage also stays disabled, with **Open Installed Programs** beside the reason, when:
- the newest saved inventory cannot be read (Findings does not fall back to an older one; Today still does);
- the inventory lists the app's ID more than once;
- the inventory lists IDs that differ only in letter case.

Refresh the inventory there. Today's *Likely app* label names no app for IDs that differ only in letter case, and says why. Measurements cover its registered installation, exact app-name or publisher/app-name profile directories, recognizable OneDrive/Google Drive/Code/Cursor/Codex profiles, and registered Store package-family profiles. Broad installation roots and synchronized user-document roots are not guessed as app data. Inferred/shared associations are labeled.

Parent/child roots are counted once. Each file belongs to one category: recognizable Logs, recognizable Caches, or the location's Installation/Application data category. Rows show their measured root path. Logical file lengths can differ from physical allocation due to compression, sparse files, hard links or cloud storage. Do not sum different applications' totals as exclusive usage: they may share locations. Sizes do not establish recoverable space.

Requests have a 100,000-entry / approximately 60-second budget. Access errors, reparse skips and limits produce partial coverage. A stalled filesystem call can take longer. No recognizable location means unknown storage, not zero. Reports contain Application-Storage.csv, Application-Storage.html and Result.json. Measurement never expands cleanup eligibility.

## Quiet monitoring

Monitoring defaults off. `History\Quiet-Settings.json` in the data folder (`%LOCALAPPDATA%\CDriveSpaceAnalyzer`) holds the schedule, watched locations, notifications and snooze. Warning thresholds are shared with full scans and the drive cards and are edited on the Settings page (shown read-only on the Quiet monitoring page). Intervals are 1-24 hours. Defaults: free space below 10 GB, logs at least 1 GB, caches at least 2 GB, growth at least 1 GB since the previous check. Six selectable current-user watches cover OneDrive/Google Drive logs, Temp, pip, npm and Code caches. There is no arbitrary background project scan.

Enable creates one Windows task named CDSA-Quiet- plus an installation-path hash, starting about five minutes later. It uses the current user's interactive, limited-permission identity and only runs while signed in. Task ownership is verified against the exact script path. Registration is verified before Enabled is saved. Native Task Scheduler service lookup/deletion avoids incomplete CIM task queries observed on some installations. Disable stops and removes only the owned task. Organizational policies may block registration; errors are shown with monitoring left off.

Checks read metadata, never contents, and write only their own state. They skip reparse roots/ancestors/entries, including cloud placeholders. Budgets are 60 seconds overall, 10 seconds and 50,000 entries per watched folder. A mutex prevents overlapping scheduled instances. The process exits when finished; there is no resident service. Manual checks work while monitoring is off or snoozed and never show notification balloons.

Only complete measurements generate folder size/growth alerts. Notifications are limited to newly active conditions or severity escalation. Same-severity repeats are suppressed; resolved conditions can alert again if they recur. Size severity escalates at 10 GB and growth at 5 GB. Windows notification policy or Do Not Disturb may hide balloons; saved alerts remain on Today. Delivery is not guaranteed across notification configurations.

Snooze skips scheduled checks for 24 hours. Save and enable clears snooze. Disable before moving, upgrading or removing the app folder; the old task otherwise still references that location. Enable from the new copy afterward. A task enabled by this version names its data folder, so it reads the same settings and history as the app. Failed checks write History/Last-Monitor-Error.txt. Quiet-State.json retains two snapshots, active alerts and the last 60 summaries, plus one previous file. Reports/history contain local paths and should remain private.

There is no automatic cleanup, silent uninstall, full-drive background index, universal leftover attribution or historical usage reconstruction. Existing confirmation and revalidation rules still protect destructive actions.
