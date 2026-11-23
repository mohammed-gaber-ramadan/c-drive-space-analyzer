#requires -Version 5.1
# Top growing watched locations (Modules\TopGrowers.psm1). Disposable History folders are written from the manifests below;
# every expected value (which locations are comparable, increases, order, shown rows, counts, display text) is written out
# by hand from the manifest, never computed with the code under test. Every case also proves the model is read-only: the
# History folder's file list and every file's SHA-256, length and last-write time are identical before and after.
param([string]$TestDirectory=(Join-Path $env:TEMP ('cdsa-growers-'+[guid]::NewGuid().ToString('N'))))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(-not [IO.Path]::IsPathRooted($TestDirectory)){throw 'Pass an absolute, disposable -TestDirectory.'}
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Modules\TopGrowers.psm1') -Force
$script:passed=0
function Assert([bool]$Condition,[string]$Message){if(-not $Condition){throw "FAILED: $Message"};$script:passed++;Write-Host "ok - $Message"}
$HalfMB='{0:N1} MB' -f 0.5   # the 0.5 MB threshold's label in the current culture (spec: owner decision 2026-11-23)
$GB=[int64]1073741824;$MB=[int64]1048576;$UTC=[TimeZoneInfo]::Utc
$Now=[datetime]::SpecifyKind([datetime]'2026-11-20T12:00:00',[DateTimeKind]::Utc)
$TestDirectory=[IO.Path]::GetFullPath($TestDirectory);[void][IO.Directory]::CreateDirectory($TestDirectory)
$PrevAt='2026-11-18T10:00:00.0000000Z';$CurAt='2026-11-19T10:00:00.0000000Z';$PrevText='2026-11-18 10:00';$CurText='2026-11-19 10:00'

# ---- Fixture writers: the same shape Invoke-QuietCheck writes (Quiet-State.json, UTF-8 without BOM) ----
function New-HistoryFolder([string]$Name){$d=Join-Path $TestDirectory $Name;if([IO.Directory]::Exists($d)){[IO.Directory]::Delete($d,$true)};[void][IO.Directory]::CreateDirectory($d);return $d}
function Write-Quiet([string]$Dir,$Body){$json=if($Body -is [string]){$Body}else{ConvertTo-Json -InputObject $Body -Depth 8};[IO.File]::WriteAllText((Join-Path $Dir 'Quiet-State.json'),$json,[Text.UTF8Encoding]::new($false))}
function W([string]$Name,[string]$Path,$Bytes,$Complete=$true,$Exists=$true){[ordered]@{Id=($Name.ToLower() -replace '\W','');Name=$Name;Kind='Folder';Path=$Path;Bytes=$Bytes;Size='x';Files=1;Complete=$Complete;Exists=$Exists;Errors=0}}
function Chk([string]$At,$Watches){[ordered]@{CheckedAtUtc=$At;Drive=[ordered]@{Capacity=(256*$GB);Free=(100*$GB);Used=0};Watches=@($Watches)}}
function Write-Pair([string]$Dir,$Prev,$Cur){Write-Quiet $Dir ([ordered]@{Current=$Cur;Previous=$Prev;Alerts=@();ActiveKeys=@();History=@()})}
function Get-FolderState([string]$Dir){
    if(-not [IO.Directory]::Exists($Dir)){return '<no folder>'}
    $sha=[Security.Cryptography.SHA256]::Create()
    try{return @([IO.Directory]::GetFiles($Dir,'*',[IO.SearchOption]::AllDirectories)|Sort-Object|ForEach-Object{$i=New-Object IO.FileInfo $_;"$($i.FullName)|$($i.Length)|$($i.LastWriteTimeUtc.Ticks)|"+[BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($_)))}) -join "`n"}finally{$sha.Dispose()}
}
function Invoke-ReadOnly([string]$Dir,[string]$Label,[TimeZoneInfo]$Zone=$UTC){
    $before=Get-FolderState $Dir
    $r=Get-TopGrowingLocationsFromHistory -HistoryDirectory $Dir -NowUtc $Now -TimeZone $Zone
    $after=Get-FolderState $Dir
    Assert ($before -eq $after) "$Label - History unchanged (SHA-256, length, last-write time, no file added or removed)"
    return $r
}
$NoComparableTail='growth needs two complete checks of the same location.'

# ==== 1. Normal: more than three growers, a tie, shrinkage, no change =============================================
# Manifest (Previous 2026-11-18 10:00 -> Current 2026-11-19 10:00, both complete). Increase = Current - Previous:
#   Downloads  10.00 -> 15.50 GB  +5.50 GB   rank 1
#   npm cache   1.00 ->  5.00 GB  +4.00 GB   rank 2 (ties with Temp; equal increases are ordered by path: ...\NPM-CACHE before ...\TEMP)
#   Temp        2.00 ->  6.00 GB  +4.00 GB   rank 3
#   Docker      3.00 ->  4.00 GB  +1.00 GB   grew, not shown (4th)
#   Thumbs    100 MB -> 400 MB    +300 MB    grew, not shown (5th)
#   Old logs    8.00 ->  6.00 GB  shrank     not a grower
#   Stable      3.00 ->  3.00 GB  unchanged  not a grower
# 7 locations comparable, 5 grew, 3 shown, 2 more not shown, 0 skipped -> Normal.
$d=New-HistoryFolder 'normal'
$prev=Chk $PrevAt @((W 'Downloads' 'C:\Users\tester\Downloads' (10*$GB)),(W 'Temp' 'C:\Users\tester\AppData\Local\Temp' (2*$GB)),(W 'npm cache' 'C:\Users\tester\AppData\Local\npm-cache' (1*$GB)),(W 'Docker' 'C:\Users\tester\AppData\Local\Docker' (3*$GB)),(W 'Thumbs' 'C:\Users\tester\AppData\Local\Thumbs' (100*$MB)),(W 'Old logs' 'C:\Users\tester\Logs' (8*$GB)),(W 'Stable' 'C:\Users\tester\Stable' (3*$GB)))
$cur=Chk $CurAt @((W 'Stable' 'C:\Users\tester\Stable' (3*$GB)),(W 'Old logs' 'C:\Users\tester\Logs' (6*$GB)),(W 'Thumbs' 'C:\Users\tester\AppData\Local\Thumbs' (400*$MB)),(W 'Docker' 'C:\Users\tester\AppData\Local\Docker' (4*$GB)),(W 'Temp' 'C:\Users\tester\AppData\Local\Temp' (6*$GB)),(W 'npm cache' 'C:\Users\tester\AppData\Local\npm-cache' (5*$GB)),(W 'Downloads' 'C:\Users\tester\Downloads' ([int64](15.5*$GB))))
Write-Pair $d $prev $cur
$r=Invoke-ReadOnly $d 'Normal'
Assert ($r.State -eq 'Normal' -and $r.Reason -eq '') "State is Normal (actual $($r.State))"
Assert ($r.ComparedCount -eq 7 -and $r.GrowerCount -eq 5 -and $r.SkippedCount -eq 0) "7 comparable, 5 grew, 0 skipped (actual $($r.ComparedCount), $($r.GrowerCount), $($r.SkippedCount))"
Assert (@($r.Rows).Count -eq 3) 'At most three rows are shown'
Assert ((@($r.Rows|ForEach-Object{$_.Name}) -join ',') -eq 'Downloads,npm cache,Temp') "Largest first, tie ordered by path: Downloads, npm cache, Temp (actual $((@($r.Rows|ForEach-Object{$_.Name})) -join ','))"
Assert ($r.Rows[0].IncreaseBytes -eq [int64](5.5*$GB) -and $r.Rows[1].IncreaseBytes -eq 4*$GB -and $r.Rows[2].IncreaseBytes -eq 4*$GB) 'Increases are +5.50, +4.00 and +4.00 GB'
Assert ($r.Rows[0].Path -eq 'C:\Users\tester\Downloads' -and $r.Rows[1].Path -eq 'C:\Users\tester\AppData\Local\npm-cache') 'Each row shows its path'
Assert ($r.Rows[0].IncreaseText -eq ('Grew by {0:N2} GB' -f 5.5) -and $r.Rows[1].IncreaseText -eq ('Grew by {0:N2} GB' -f 4)) "Increase text with units: '$($r.Rows[0].IncreaseText)'"
Assert ($r.Rows[0].DetailText -eq ('{0:N2} GB at {1}, {2:N2} GB at {3}' -f 10,$PrevText,15.5,$CurText)) "Both measurement times and sizes: '$($r.Rows[0].DetailText)'"
Assert ($r.Rows[0].PreviousTimeText -eq $PrevText -and $r.Rows[0].CurrentTimeText -eq $CurText -and $r.Rows[2].PreviousTimeText -eq $PrevText) 'Every row carries both times'
Assert (@($r.Rows|Where-Object{$_.Name -in 'Docker','Thumbs','Old logs','Stable'}).Count -eq 0) 'Fourth and fifth growers, the shrunk and the unchanged location are not shown'
Assert ($r.Headline -eq '5 locations grew; the largest 3 shown' -and $r.MoreText -eq '2 more growing locations not shown.') "Headline '$($r.Headline)' and more-line '$($r.MoreText)'"
# The newer check (2026-11-19 10:00) is 26 hours before now (2026-11-20 12:00): 24 hours or more, so the period line also says
# how old it is (26 h = 1.08 days, rounded to "1 day") and what to do for a current comparison.
$StaleTail1=' The newer check is from 1 day ago. Run Check watched locations for a current comparison.'
Assert ($r.PeriodText -eq "Compared the check of $PrevText with the check of $CurText (1 day apart), 7 locations measured completely in both.$StaleTail1") "Period text: '$($r.PeriodText)'"
Assert ($r.IsStale -eq $true -and $r.CurrentAgeText -eq '1 day') "Stale pair flagged, age 1 day (actual $($r.IsStale), '$($r.CurrentAgeText)')"
Assert ($r.Rows[0].AmountText -eq ('+{0:N2} GB' -f 5.5) -and $r.Rows[2].AmountText -eq ('+{0:N2} GB' -f 4)) "An increase of 1 MB or more whose sizes differ keeps the rounded amount: '$($r.Rows[0].AmountText)'"
Assert ($r.SkippedText -eq '' -and $r.Note -like '*not proof*' -and $r.Note -notlike '*application*') 'No skipped line; the note says growth is not proof and the growth model names no application (the Likely app label is separate)'
# A different time zone changes only the displayed times.
$plus2=[TimeZoneInfo]::CreateCustomTimeZone('test+2',[TimeSpan]::FromHours(2),'test','test')
$r2=Invoke-ReadOnly $d 'Normal in UTC+2' $plus2
Assert ($r2.Rows[0].PreviousTimeText -eq '2026-11-18 12:00' -and $r2.Rows[0].CurrentTimeText -eq '2026-11-19 12:00') 'Times are shown in the requested zone (UTC+2: 12:00)'
# One grower: singular wording, nothing "not shown". Docs 5 GB -> 6 GB (+1 GB), Pics shrank.
$d1=New-HistoryFolder 'one-grower';Write-Pair $d1 (Chk $PrevAt @((W 'Docs' 'C:\Users\tester\Docs' (5*$GB)),(W 'Pics' 'C:\Users\tester\Pics' (5*$GB)))) (Chk $CurAt @((W 'Docs' 'C:\Users\tester\Docs' (6*$GB)),(W 'Pics' 'C:\Users\tester\Pics' (4*$GB))))
$r=Invoke-ReadOnly $d1 'One grower'
Assert ($r.State -eq 'Normal' -and $r.Headline -eq '1 location grew' -and $r.MoreText -eq '' -and $r.SmallChangesText -eq '' -and $r.SmallChangeCount -eq 0 -and $r.Rows[0].IncreaseText -eq ('Grew by {0:N2} GB' -f 1)) "One grower: singular headline, no small-change line: '$($r.Headline)'"
# One small change (owner decision 2026-11-23: an increase under 0.5 MB = 524,288 bytes is not growth). Docs +500 bytes, Pics shrank:
# nothing is called growth, the headline is neutral, and the +500 bytes is still shown, exactly, on its own line.
$d1=New-HistoryFolder 'one-small';Write-Pair $d1 (Chk $PrevAt @((W 'Docs' 'C:\Users\tester\Docs' (5*$GB)),(W 'Pics' 'C:\Users\tester\Pics' (5*$GB)))) (Chk $CurAt @((W 'Docs' 'C:\Users\tester\Docs' (5*$GB+500)),(W 'Pics' 'C:\Users\tester\Pics' (4*$GB))))
$r=Invoke-ReadOnly $d1 'One small change'
Assert ($r.State -eq 'NoGrowth' -and $r.GrowerCount -eq 0 -and @($r.Rows).Count -eq 0 -and $r.SmallChangeCount -eq 1) "+500 bytes is not growth: NoGrowth, no rows, 1 small change (actual $($r.State), $($r.GrowerCount), $($r.SmallChangeCount))"
Assert ($r.Headline -eq ('No location grew by {0} or more' -f $HalfMB) -and $r.Detail -eq ('None of the 2 comparable locations is larger by {0} or more than at the earlier check.' -f $HalfMB)) "Neutral headline and detail: '$($r.Headline)' / '$($r.Detail)'"
Assert ($r.SmallChangesText -eq ('Small changes under {0}, not counted as growth: Docs (+500 bytes).' -f $HalfMB) -and $r.SmallChanges[0].IncreaseBytes -eq 500 -and $r.SmallChanges[0].Path -eq 'C:\Users\tester\Docs') "The small change is still shown, exactly: '$($r.SmallChangesText)'"

# ==== 2. No growth found: comparable readings, nothing grew =======================================================
$d=New-HistoryFolder 'no-growth'
Write-Pair $d (Chk $PrevAt @((W 'P' 'C:\Users\tester\P' (5*$GB)),(W 'Q' 'C:\Users\tester\Q' (2*$GB)))) (Chk $CurAt @((W 'P' 'C:\Users\tester\P' (3*$GB)),(W 'Q' 'C:\Users\tester\Q' (2*$GB))))
$r=Invoke-ReadOnly $d 'No growth'
Assert ($r.State -eq 'NoGrowth' -and $r.Headline -eq 'No growth found' -and @($r.Rows).Count -eq 0 -and $r.ComparedCount -eq 2 -and $r.GrowerCount -eq 0 -and $r.SmallChangeCount -eq 0 -and $r.SmallChangesText -eq '') "NoGrowth: 2 comparable, none grew, no small changes (state $($r.State))"
Assert ($r.Detail -eq 'None of the 2 comparable locations is larger than at the earlier check.' -and $r.Reason -eq '') "Detail: '$($r.Detail)'"
Assert ($r.PeriodText -eq "Compared the check of $PrevText with the check of $CurText (1 day apart), 2 locations measured completely in both.$StaleTail1") "No growth: the period line also gives the age of the newer check: '$($r.PeriodText)'"
Assert ($r.Headline -ne 'No comparable checks yet') 'No growth found is not the same message as no comparable checks'

# ==== 3. Partial: some locations not comparable ===================================================================
# Manifest. X grew +2 GB (comparable: Previous 'C:\Users\tester\X', Current 'c:/users/tester/x/' = the same normalized path).
# Not comparable (8 in all):
#   Y  Complete=false in Current (budget hit; its size would be +50 GB)   -> not measured completely
#   Z  Complete=false in Previous                                          -> not measured completely
#   W  Exists=false in Current                                             -> not found
#   V  only in Current                                                     -> only one check
#   U  only in Previous                                                    -> only one check
#   D  listed twice in Current                                             -> listed more than once (counted once)
#   B  Bytes="12" (text) in Current                                        -> unreadable record
#   (no path) an entry without a path in Previous                          -> unreadable record
$d=New-HistoryFolder 'partial'
$prev=Chk $PrevAt @((W 'X' 'C:\Users\tester\X' (1*$GB)),(W 'Y' 'C:\Users\tester\Y' (1*$GB)),(W 'Z' 'C:\Users\tester\Z' (1*$GB) $false),(W 'W' 'C:\Users\tester\W' (1*$GB)),(W 'U' 'C:\Users\tester\U' (1*$GB)),(W 'D' 'C:\Users\tester\D' (1*$GB)),(W 'B' 'C:\Users\tester\B' (1*$GB)),[ordered]@{Name='NoPath';Bytes=5;Complete=$true;Exists=$true})
$cur=Chk $CurAt @((W 'X' 'c:/users/tester/x/' (3*$GB)),(W 'Y' 'C:\Users\tester\Y' (51*$GB) $false),(W 'Z' 'C:\Users\tester\Z' (9*$GB)),(W 'W' 'C:\Users\tester\W' 0 $true $false),(W 'V' 'C:\Users\tester\V' (9*$GB)),(W 'D' 'C:\Users\tester\D' (2*$GB)),(W 'D again' 'C:\Users\tester\D' (3*$GB)),(W 'B' 'C:\Users\tester\B' '12'))
Write-Pair $d $prev $cur
$r=Invoke-ReadOnly $d 'Partial'
Assert ($r.State -eq 'Partial' -and $r.GrowerCount -eq 1 -and $r.ComparedCount -eq 1 -and $r.SkippedCount -eq 8) "Partial: 1 comparable grower, 8 skipped (actual $($r.State), $($r.GrowerCount), $($r.SkippedCount))"
Assert (@($r.Rows).Count -eq 1 -and $r.Rows[0].Name -eq 'X' -and $r.Rows[0].IncreaseBytes -eq 2*$GB -and $r.Rows[0].Path -eq 'c:/users/tester/x/') 'Only X is shown (+2.00 GB): the same path written differently in the two checks still matches'
Assert (@($r.Rows|Where-Object{$_.Name -in 'Y','Z'}).Count -eq 0) 'A location with a partial (budget-limited) reading in either check is never shown, however large its apparent growth'
$sr=$r.SkippedReasons
Assert ($sr['not measured completely in both checks'] -eq 2 -and $sr['not found in one of the checks'] -eq 1 -and $sr['measured in only one of the two checks'] -eq 2 -and $sr['path listed more than once in a check'] -eq 1 -and $sr['unreadable record'] -eq 2) 'Each skipped location has its own reason'
Assert ($r.SkippedText -like '8 locations were not compared (*).') "Skipped line shows the count: '$($r.SkippedText)'"
Assert ($r.Headline -eq '1 location grew') "Headline: '$($r.Headline)'"
Assert ($r.PeriodText -eq "Compared the check of $PrevText with the check of $CurText (1 day apart), 1 location measured completely in both.$StaleTail1") "Partial: the period line also gives the age of the newer check: '$($r.PeriodText)'"
# Partial with nothing growing: still distinguishable from "no comparable checks".
$d=New-HistoryFolder 'partial-no-growth'
Write-Pair $d (Chk $PrevAt @((W 'P' 'C:\Users\tester\P' (5*$GB)),(W 'Y' 'C:\Users\tester\Y' (1*$GB)))) (Chk $CurAt @((W 'P' 'C:\Users\tester\P' (5*$GB)),(W 'Y' 'C:\Users\tester\Y' (30*$GB) $false)))
$r=Invoke-ReadOnly $d 'Partial, none grew'
Assert ($r.State -eq 'Partial' -and $r.Headline -eq 'No growth found' -and $r.Detail -eq 'None of the 1 comparable location is larger than at the earlier check.' -and $r.SkippedText -eq '1 location was not compared (1 not measured completely in both checks).') "Partial with no growth says so and counts the skipped location: '$($r.SkippedText)'"

# Partial with only a small change: the neutral headline, the small-change line and the skipped line all appear.
# P 5 GB -> 5 GB + 1,363 bytes (small), Y not measured completely in the current check (would be +29 GB).
$d=New-HistoryFolder 'partial-small'
Write-Pair $d (Chk $PrevAt @((W 'P' 'C:\Users\tester\P' (5*$GB)),(W 'Y' 'C:\Users\tester\Y' (1*$GB)))) (Chk $CurAt @((W 'P' 'C:\Users\tester\P' (5*$GB+1363)),(W 'Y' 'C:\Users\tester\Y' (30*$GB) $false)))
$r=Invoke-ReadOnly $d 'Partial, only a small change'
Assert ($r.State -eq 'Partial' -and $r.GrowerCount -eq 0 -and @($r.Rows).Count -eq 0 -and $r.Headline -eq ('No location grew by {0} or more' -f $HalfMB) -and $r.SkippedText -eq '1 location was not compared (1 not measured completely in both checks).') "Partial + small only: neutral headline, skipped line kept: '$($r.Headline)'"
Assert ($r.SmallChangesText -eq ('Small changes under {0}, not counted as growth: P (+{1:N0} bytes).' -f $HalfMB,1363)) "Partial small-change line: '$($r.SmallChangesText)'"

# ==== 4. No comparable checks yet =================================================================================
$r=Get-TopGrowingLocationsFromHistory -HistoryDirectory (Join-Path $TestDirectory 'does-not-exist') -NowUtc $Now -TimeZone $UTC
Assert ($r.State -eq 'NoComparable' -and $r.Reason -eq 'NoChecks' -and $r.Headline -eq 'No comparable checks yet' -and @($r.Rows).Count -eq 0 -and -not [IO.Directory]::Exists((Join-Path $TestDirectory 'does-not-exist'))) 'A missing History folder: no comparable checks, and the folder is not created'
Assert ($r.Detail -eq "No watched-folder check is saved yet. Run Check watched locations now and again later: $NoComparableTail") "Tells what to do: '$($r.Detail)'"
$d=New-HistoryFolder 'empty-folder';$r=Invoke-ReadOnly $d 'Empty folder'
Assert ($r.State -eq 'NoComparable' -and $r.Reason -eq 'NoChecks' -and @([IO.Directory]::GetFileSystemEntries($d)).Count -eq 0) 'An empty History folder: no comparable checks and it stays empty'
# One check only (the first check ever, or a later check that was stopped or failed leaves the file as it was).
$d=New-HistoryFolder 'single-check';Write-Pair $d $null (Chk $CurAt @((W 'X' 'C:\Users\tester\X' (1*$GB))))
$r=Invoke-ReadOnly $d 'Single check'
Assert ($r.State -eq 'NoComparable' -and $r.Reason -eq 'OnlyOne' -and $r.Detail -eq "Only one watched-folder check is saved (from $CurText). Run Check watched locations again later: $NoComparableTail") "One check: no comparable checks yet, with its time: '$($r.Detail)'"
# Two checks but nothing measured completely in both.
$d=New-HistoryFolder 'no-overlap';Write-Pair $d (Chk $PrevAt @((W 'A' 'C:\Users\tester\A' (1*$GB) $false),(W 'B' 'C:\Users\tester\B' (1*$GB)))) (Chk $CurAt @((W 'A' 'C:\Users\tester\A' (9*$GB)),(W 'C' 'C:\Users\tester\C' (1*$GB))))
$r=Invoke-ReadOnly $d 'No overlap'
Assert ($r.State -eq 'NoComparable' -and $r.Reason -eq 'NoOverlap' -and $r.ComparedCount -eq 0 -and $r.SkippedCount -eq 3 -and $r.SkippedText -like '3 locations were not compared (*).') "Two checks but no location complete in both: no comparable checks, 3 skipped (actual $($r.State), $($r.SkippedCount))"
Assert ($r.Detail -eq "No location was measured completely in both of the last two checks (from $PrevText and $CurText). Run Check watched locations again; $NoComparableTail") "Detail: '$($r.Detail)'"
# Checks that are not in time order, or equal in time.
$d=New-HistoryFolder 'out-of-order';Write-Pair $d (Chk $CurAt @((W 'X' 'C:\Users\tester\X' (1*$GB)))) (Chk $PrevAt @((W 'X' 'C:\Users\tester\X' (5*$GB))))
$r=Invoke-ReadOnly $d 'Out of time order'
Assert ($r.State -eq 'NoComparable' -and $r.Reason -eq 'OutOfOrder' -and @($r.Rows).Count -eq 0) 'Previous later than Current: not compared'
$d=New-HistoryFolder 'same-time';Write-Pair $d (Chk $CurAt @((W 'X' 'C:\Users\tester\X' (1*$GB)))) (Chk $CurAt @((W 'X' 'C:\Users\tester\X' (5*$GB))))
$r=Invoke-ReadOnly $d 'Same time'
Assert ($r.State -eq 'NoComparable' -and $r.Reason -eq 'OutOfOrder') 'Two checks with the same time: not compared'
# Invalid checks and files.
$bad=[ordered]@{
  'malformed-json'='{"Current":{"CheckedAtUtc":"2026-11-19T10:00:00Z","Watches":[';
  'not-an-object'='[1,2,3]';
  'text-only'='"hello"';
  'future-current'=([ordered]@{Current=(Chk '2026-11-25T10:00:00.0000000Z' @((W 'X' 'C:\Users\tester\X' (5*$GB))));Previous=(Chk $PrevAt @((W 'X' 'C:\Users\tester\X' (1*$GB))))}|ConvertTo-Json -Depth 8);
  'no-zone-previous'=([ordered]@{Current=(Chk $CurAt @((W 'X' 'C:\Users\tester\X' (5*$GB))));Previous=(Chk '2026-11-18T10:00:00' @((W 'X' 'C:\Users\tester\X' (1*$GB))))}|ConvertTo-Json -Depth 8);
  'no-watches'=([ordered]@{Current=[ordered]@{CheckedAtUtc=$CurAt;Drive=@{}};Previous=(Chk $PrevAt @())}|ConvertTo-Json -Depth 8);
  'no-time'=([ordered]@{Current=[ordered]@{Watches=@()};Previous=$null}|ConvertTo-Json -Depth 8)
}
foreach($k in $bad.Keys){$d=New-HistoryFolder $k;Write-Quiet $d $bad[$k];$r=Invoke-ReadOnly $d "Invalid file ($k)";Assert ($r.State -eq 'NoComparable' -and @($r.Rows).Count -eq 0 -and $r.Reason -in 'Unreadable','NoChecks') "Invalid file '$k': no comparable checks, nothing shown (reason $($r.Reason))"}
$d=New-HistoryFolder 'malformed-json2';Write-Quiet $d $bad['malformed-json'];$r=Invoke-ReadOnly $d 'Malformed';Assert ($r.Reason -eq 'Unreadable' -and $r.FileState -eq 'Malformed' -and $r.Detail -like 'The saved watched-folder checks could not be read reliably*Nothing was changed*') "Malformed JSON is reported as unreadable, nothing repaired: '$($r.Detail)'"
# A file that is in use (open without sharing): reported, never an exception, and left alone.
$d=New-HistoryFolder 'locked';Write-Pair $d (Chk $PrevAt @((W 'X' 'C:\Users\tester\X' (1*$GB)))) (Chk $CurAt @((W 'X' 'C:\Users\tester\X' (2*$GB))))
$fs=[IO.File]::Open((Join-Path $d 'Quiet-State.json'),[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
try{$r=Get-TopGrowingLocationsFromHistory -HistoryDirectory $d -NowUtc $Now -TimeZone $UTC}finally{$fs.Dispose()}
Assert ($r.State -eq 'NoComparable' -and $r.FileState -eq 'Unreadable') 'A saved file that is in use is reported as unreadable, not thrown'
$r=Invoke-ReadOnly $d 'After the lock is released';Assert ($r.State -eq 'Normal' -and $r.Rows[0].IncreaseBytes -eq 1*$GB) 'Once the file is free again the growth is shown'
# A link is not followed.
$real=New-HistoryFolder 'link-target';Write-Pair $real (Chk $PrevAt @((W 'X' 'C:\Users\tester\X' (1*$GB)))) (Chk $CurAt @((W 'X' 'C:\Users\tester\X' (2*$GB))))
$d=New-HistoryFolder 'linked';$made=$false
try{[void](New-Item -ItemType SymbolicLink -Path (Join-Path $d 'Quiet-State.json') -Target (Join-Path $real 'Quiet-State.json') -ErrorAction Stop);$made=$true}catch{Write-Host "skip - could not create a symbolic link here ($($_.Exception.Message)); link-not-followed case not run"}
if($made){$r=Invoke-ReadOnly $d 'Linked file';Assert ($r.State -eq 'NoComparable' -and $r.FileState -eq 'Linked' -and @($r.Rows).Count -eq 0) 'A Quiet-State.json that is a link is not followed'}

# ==== 5. Malformed values inside watches ===========================================================================
# Negative, fractional, boolean and text sizes, Complete/Exists that are not booleans: each is an unreadable record
# (not a number, never "0"). Only the clean location is compared.
$d=New-HistoryFolder 'bad-values'
$mk={param($n,$b,$c=$true,$e=$true)W $n "C:\Users\tester\$n" $b $c $e}
Write-Pair $d (Chk $PrevAt @((& $mk 'Ok' (1*$GB)),(& $mk 'Neg' (1*$GB)),(& $mk 'Frac' (1*$GB)),(& $mk 'Bool' (1*$GB)),(& $mk 'Txt' (1*$GB)),(& $mk 'CompleteText' (1*$GB)),(& $mk 'NoExists' (1*$GB)))) (Chk $CurAt @((& $mk 'Ok' (2*$GB)),(& $mk 'Neg' -5),(& $mk 'Frac' 1.5),(& $mk 'Bool' $true),(& $mk 'Txt' 'big'),(& $mk 'CompleteText' (5*$GB) 'true'),[ordered]@{Name='NoExists';Path='C:\Users\tester\NoExists';Bytes=(5*$GB);Complete=$true}))
$r=Invoke-ReadOnly $d 'Bad values'
Assert ($r.State -eq 'Partial' -and $r.ComparedCount -eq 1 -and $r.SkippedCount -eq 6 -and $r.SkippedReasons['unreadable record'] -eq 6 -and @($r.Rows).Count -eq 1 -and $r.Rows[0].Name -eq 'Ok') "Six malformed records skipped as unreadable, only 'Ok' compared (actual $($r.State), $($r.SkippedCount))"
# Other invalid paths: relative, traversal, UNC-like and non-string never match.
$d=New-HistoryFolder 'bad-paths'
Write-Pair $d (Chk $PrevAt @((W 'Rel' 'Users\tester\Rel' (1*$GB)),(W 'Dots' 'C:\Users\..\Windows' (1*$GB)),(W 'Ok' 'C:\Users\tester\Ok' (1*$GB)))) (Chk $CurAt @((W 'Rel' 'Users\tester\Rel' (9*$GB)),(W 'Dots' 'C:\Users\..\Windows' (9*$GB)),(W 'Ok' 'C:\Users\tester\Ok' (2*$GB))))
$r=Invoke-ReadOnly $d 'Bad paths'
Assert ($r.ComparedCount -eq 1 -and $r.SkippedCount -eq 4 -and @($r.Rows).Count -eq 1 -and $r.Rows[0].Name -eq 'Ok') 'Relative paths and paths with .. are not locations: skipped, never compared'

# ==== 6. Read limit =================================================================================================
# 502 watches in each check: only the first 500 are read; the last 2 of each are counted (4), never silently dropped.
# L0001 grows +1 GB; all other readable ones are unchanged.
$d=New-HistoryFolder 'limit'
$pw=@(1..502|ForEach-Object{W ('L{0:0000}' -f $_) ('C:\Users\tester\L{0:0000}' -f $_) (1*$GB)});$cw=@(1..502|ForEach-Object{W ('L{0:0000}' -f $_) ('C:\Users\tester\L{0:0000}' -f $_) $(if($_ -eq 1){2*$GB}else{1*$GB})})
Write-Pair $d (Chk $PrevAt $pw) (Chk $CurAt $cw)
$r=Invoke-ReadOnly $d 'Read limit'
Assert ($r.State -eq 'Partial' -and $r.ComparedCount -eq 500 -and $r.GrowerCount -eq 1 -and $r.SkippedCount -eq 4 -and $r.SkippedReasons['beyond the read limit'] -eq 4) "502 watches per check: 500 compared, 4 counted as beyond the read limit (actual $($r.ComparedCount), $($r.SkippedCount))"

# ==== 7b. Old and tiny comparisons (owner test 2026-11-23) ==========================================================
# Expected strings are written by hand from the spec. Number grouping follows the current culture (as Format-TrendSize
# does), so this section runs under en-US and restores the culture afterwards.
$savedCulture=[Threading.Thread]::CurrentThread.CurrentCulture
try{
    [Threading.Thread]::CurrentThread.CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo('en-US')
    # (a) The owner's case. OneDrive logs 54,453,957 -> 54,455,320 bytes (+1,363), checks 2026-11-20 16:39:00Z and 16:39:42Z
    # (42 s apart: 0.7 min, rounded to "1 minute"). Both sizes are 51.93 MB -> "51.9 MB" (the same text).
    # Now 2026-11-23 10:00Z: the newer check is 2 d 17 h 20 min 18 s old = 2.72 days -> "3 days".
    $OldPrev='2026-11-20T16:39:00.0000000Z';$OldCur='2026-11-20T16:39:42.0000000Z';$od1='C:\Users\tester\AppData\Local\Microsoft\OneDrive\logs'
    $od=New-HistoryFolder 'old-tiny';Write-Pair $od (Chk $OldPrev @((W 'OneDrive logs' $od1 54453957))) (Chk $OldCur @((W 'OneDrive logs' $od1 54455320)))
    $before=Get-FolderState $od
    $r=Get-TopGrowingLocationsFromHistory -HistoryDirectory $od -NowUtc ([datetime]::SpecifyKind([datetime]'2026-11-23T10:00:00',[DateTimeKind]::Utc)) -TimeZone $UTC
    Assert ($before -eq (Get-FolderState $od)) 'Old/tiny - History unchanged (SHA-256, length, last-write time)'
    # Owner decision 2026-11-23: +1,363 bytes is under 0.5 MB (524,288 bytes), so it is not growth: no row, no "grew", neutral headline,
    # and the change is still shown exactly on the small-change line.
    Assert ($r.State -eq 'NoGrowth' -and @($r.Rows).Count -eq 0 -and $r.GrowerCount -eq 0 -and $r.SmallChangeCount -eq 1) "Old/tiny - not growth: NoGrowth, no rows (actual $($r.State), $(@($r.Rows).Count) rows)"
    $x=$r.SmallChanges[0];Assert ($x.Name -eq 'OneDrive logs' -and $x.Path -eq $od1 -and $x.IncreaseBytes -eq 1363 -and $x.PreviousBytes -eq 54453957 -and $x.CurrentBytes -eq 54455320) 'Old/tiny - same bytes as the manifest (+1,363)'
    Assert ($r.Headline -eq 'No location grew by 0.5 MB or more' -and $r.Detail -eq 'None of the 1 comparable location is larger by 0.5 MB or more than at the earlier check.') "Old/tiny - neutral headline and detail: '$($r.Headline)' / '$($r.Detail)'"
    Assert ($r.IsStale -eq $true -and $r.CurrentAgeText -eq '3 days') "Old pair: the newer check is 3 days old (actual '$($r.CurrentAgeText)')"
    Assert ($r.PeriodText -eq 'Compared the check of 2026-11-20 16:39 with the check of 2026-11-20 16:39 (1 minute apart), 1 location measured completely in both. The newer check is from 3 days ago. Run Check watched locations for a current comparison.') "Old pair period text: '$($r.PeriodText)'"
    Assert ($x.AmountText -eq '+1,363 bytes') "Tiny change amount is exact: '$($x.AmountText)'"
    Assert ($r.SmallChangesText -eq 'Small changes under 0.5 MB, not counted as growth: OneDrive logs (+1,363 bytes).' -and $r.SmallChangesText -notmatch 'grew|Grew') "Small-change line, exact bytes, never 'grew': '$($r.SmallChangesText)'"
    # (b) The same pair under 24 hours later (now 2026-11-21 12:00Z: 19 h 20 min after the newer check): period line unchanged.
    $r=Get-TopGrowingLocationsFromHistory -HistoryDirectory $od -NowUtc ([datetime]::SpecifyKind([datetime]'2026-11-21T12:00:00',[DateTimeKind]::Utc)) -TimeZone $UTC
    Assert ($r.IsStale -eq $false -and $r.PeriodText -eq 'Compared the check of 2026-11-20 16:39 with the check of 2026-11-20 16:39 (1 minute apart), 1 location measured completely in both.') "Under 24 hours: no age sentence: '$($r.PeriodText)'"
    # Boundary: exactly 24 hours is old; 1 second less is not.
    $r=Get-TopGrowingLocationsFromHistory -HistoryDirectory $od -NowUtc ([datetime]::SpecifyKind([datetime]'2026-11-21T16:39:42',[DateTimeKind]::Utc)) -TimeZone $UTC
    Assert ($r.IsStale -and $r.PeriodText -like '* The newer check is from 1 day ago. Run Check watched locations for a current comparison.') 'Exactly 24 hours: the age sentence is shown (1 day)'
    $r=Get-TopGrowingLocationsFromHistory -HistoryDirectory $od -NowUtc ([datetime]::SpecifyKind([datetime]'2026-11-21T16:39:41',[DateTimeKind]::Utc)) -TimeZone $UTC
    Assert (-not $r.IsStale -and $r.PeriodText -notlike '*ago*') '1 second under 24 hours: no age sentence'
    # (c)-(f) Amount wording and the 0.5 MB line. Previous 2026-11-18 10:00 -> Current 2026-11-19 10:00; now 2026-11-19 12:00 (2 h: not old).
    # Growth = an increase of 524,288 bytes (0.5 MB) or more; 1..524,287 bytes is a small change (owner decision 2026-11-23).
    #   MB change      10,485,760 ->    13,107,200   +2,621,440    grower 1  "10.0 MB" vs "12.5 MB" (differ) -> "+2.5 MB", detail unchanged
    #   Two MB      5,368,709,120 -> 5,370,806,272   +2,097,152    grower 2  both "5.00 GB" -> exact amount although >= 1 MB, exact sizes
    #   Half MB         1,048,576 ->     1,572,864     +524,288    grower 3  exactly 0.5 MB: growth; under 1 MB -> exact amount; "1.0 MB" vs "1.5 MB"
    #   Under half      1,048,576 ->     1,572,863     +524,287    small 1   one byte under 0.5 MB: not growth
    #   Mixed           1,048,000 ->     1,048,600         +600    small 2   ties with Tiny2; path ...\MIXED before ...\TINY2
    #   Tiny2           2,000,000 ->     2,000,600         +600    small 3
    #   One byte    5,368,709,120 -> 5,368,709,121           +1    small 4   not listed: "and 1 more"
    # 7 comparable, 3 grew, 4 small changes -> Normal, "3 locations grew".
    $names='MB change','Two MB','Half MB','Under half','Mixed','Tiny2','One byte'
    $pb=@{'MB change'=10485760;'Two MB'=5368709120;'Half MB'=1048576;'Under half'=1048576;'Mixed'=1048000;'Tiny2'=2000000;'One byte'=5368709120}
    $cb=@{'MB change'=13107200;'Two MB'=5370806272;'Half MB'=1572864;'Under half'=1572863;'Mixed'=1048600;'Tiny2'=2000600;'One byte'=5368709121}
    $ad=New-HistoryFolder 'amounts'
    Write-Pair $ad (Chk $PrevAt @($names|ForEach-Object{W $_ ('C:\Users\tester\'+($_ -replace ' ','')) ([int64]$pb[$_])})) (Chk $CurAt @($names|ForEach-Object{W $_ ('C:\Users\tester\'+($_ -replace ' ','')) ([int64]$cb[$_])}))
    $before=Get-FolderState $ad
    $r=Get-TopGrowingLocationsFromHistory -HistoryDirectory $ad -NowUtc ([datetime]::SpecifyKind([datetime]'2026-11-19T12:00:00',[DateTimeKind]::Utc)) -TimeZone $UTC
    Assert ($before -eq (Get-FolderState $ad)) 'Amounts - History unchanged (SHA-256, length, last-write time)'
    Assert ($r.State -eq 'Normal' -and $r.GrowerCount -eq 3 -and $r.SmallChangeCount -eq 4 -and $r.Headline -eq '3 locations grew' -and $r.MoreText -eq '') "Mixed: 3 grew (0.5 MB or more), 4 small changes not counted (actual $($r.GrowerCount), $($r.SmallChangeCount), '$($r.Headline)')"
    Assert ((@($r.Rows|ForEach-Object{$_.Name}) -join ',') -eq 'MB change,Two MB,Half MB' -and (@($r.Rows|ForEach-Object{$_.IncreaseBytes}) -join ',') -eq '2621440,2097152,524288') "Rows: only growers, order and increases from the manifest (actual $(@($r.Rows|ForEach-Object{"$($_.Name)=$($_.IncreaseBytes)"}) -join ', '))"
    Assert ($r.IsStale -eq $false -and $r.CurrentAgeText -eq '2 hours' -and $r.PeriodText -eq "Compared the check of $PrevText with the check of $CurText (1 day apart), 7 locations measured completely in both.") "2 hours old: no age sentence: '$($r.PeriodText)'"
    $x=$r.Rows[0];Assert ($x.AmountText -eq '+2.5 MB' -and $x.IncreaseText -eq 'Grew by 2.5 MB' -and $x.DetailText -eq "10.0 MB at $PrevText, 12.5 MB at $CurText") "MB change unchanged wording: '$($x.AmountText)', '$($x.DetailText)'"
    $x=$r.Rows[1];Assert ($x.AmountText -eq '+2,097,152 bytes' -and $x.IncreaseText -eq 'Grew by 2,097,152 bytes' -and $x.DetailText -eq "5.00 GB (5,368,709,120 bytes) at $PrevText, 5.00 GB (5,370,806,272 bytes) at $CurText") "2 MB inside the same rounded GB: exact: '$($x.AmountText)', '$($x.DetailText)'"
    $x=$r.Rows[2];Assert ($x.AmountText -eq '+524,288 bytes' -and $x.IncreaseText -eq 'Grew by 524,288 bytes' -and $x.DetailText -eq "1.0 MB at $PrevText, 1.5 MB at $CurText") "Exactly 524,288 bytes is growth, shown exactly (under 1 MB); the sizes differ so the detail is rounded: '$($x.AmountText)', '$($x.DetailText)'"
    Assert ((@($r.SmallChanges|ForEach-Object{"$($_.Name)=$($_.IncreaseBytes)"}) -join ',') -eq 'Under half=524287,Mixed=600,Tiny2=600') "Small changes: largest first, tie by path, at most 3 (actual $(@($r.SmallChanges|ForEach-Object{"$($_.Name)=$($_.IncreaseBytes)"}) -join ','))"
    Assert ($r.SmallChangesText -eq 'Small changes under 0.5 MB, not counted as growth: Under half (+524,287 bytes); Mixed (+600 bytes); Tiny2 (+600 bytes) and 1 more.') "Small-change line: '$($r.SmallChangesText)'"
    # (e) One byte alone: a small change only.
    $bd=New-HistoryFolder 'one-byte';Write-Pair $bd (Chk $PrevAt @((W 'One byte' 'C:\Users\tester\OneByte' 5368709120))) (Chk $CurAt @((W 'One byte' 'C:\Users\tester\OneByte' 5368709121)))
    $r=Get-TopGrowingLocationsFromHistory -HistoryDirectory $bd -NowUtc ([datetime]::SpecifyKind([datetime]'2026-11-19T12:00:00',[DateTimeKind]::Utc)) -TimeZone $UTC
    Assert ($r.State -eq 'NoGrowth' -and @($r.Rows).Count -eq 0 -and $r.Headline -eq 'No location grew by 0.5 MB or more' -and $r.SmallChangesText -eq 'Small changes under 0.5 MB, not counted as growth: One byte (+1 byte).') "One byte: singular, not growth: '$($r.SmallChangesText)'"
    # (f) The boundary on its own: 524,287 bytes is not growth; 524,288 bytes is.
    $hd=New-HistoryFolder 'boundary-below';Write-Pair $hd (Chk $PrevAt @((W 'Edge' 'C:\Users\tester\Edge' 0))) (Chk $CurAt @((W 'Edge' 'C:\Users\tester\Edge' 524287)))
    $r=Get-TopGrowingLocationsFromHistory -HistoryDirectory $hd -NowUtc ([datetime]::SpecifyKind([datetime]'2026-11-19T12:00:00',[DateTimeKind]::Utc)) -TimeZone $UTC
    Assert ($r.State -eq 'NoGrowth' -and $r.GrowerCount -eq 0 -and @($r.Rows).Count -eq 0 -and $r.Headline -eq 'No location grew by 0.5 MB or more' -and $r.SmallChangesText -eq 'Small changes under 0.5 MB, not counted as growth: Edge (+524,287 bytes).') "524,287 bytes: not growth: '$($r.Headline)' / '$($r.SmallChangesText)'"
    $hd=New-HistoryFolder 'boundary-at';Write-Pair $hd (Chk $PrevAt @((W 'Edge' 'C:\Users\tester\Edge' 0))) (Chk $CurAt @((W 'Edge' 'C:\Users\tester\Edge' 524288)))
    $r=Get-TopGrowingLocationsFromHistory -HistoryDirectory $hd -NowUtc ([datetime]::SpecifyKind([datetime]'2026-11-19T12:00:00',[DateTimeKind]::Utc)) -TimeZone $UTC
    Assert ($r.State -eq 'Normal' -and $r.GrowerCount -eq 1 -and $r.Headline -eq '1 location grew' -and $r.SmallChangesText -eq '' -and $r.Rows[0].AmountText -eq '+524,288 bytes' -and $r.Rows[0].IncreaseText -eq 'Grew by 524,288 bytes' -and $r.Rows[0].DetailText -eq "0 KB at $PrevText, 512 KB at $CurText") "524,288 bytes: growth, exact amount: '$($r.Rows[0].AmountText)' / '$($r.Rows[0].DetailText)'"
}finally{[Threading.Thread]::CurrentThread.CurrentCulture=$savedCulture}

# ==== 7. Pure function: no files =====================================================================================
$r=Get-TopGrowingLocations -Current $null -Previous $null -FileState 'Missing' -NowUtc $Now -TimeZone $UTC
Assert ($r.State -eq 'NoComparable' -and $r.SkippedCount -eq 0) 'The pure function needs no files'
Assert ((Get-Command Get-TopGrowingLocations).Parameters.Keys -notcontains 'HistoryDirectory') 'The model function takes already-read checks and has no path to write to'

Write-Host "`nAll $script:passed checks passed. Evidence folder: $TestDirectory"
