#requires -Version 5.1
# C: free-space trend (Modules\FreeSpaceTrend.psm1). Disposable History folders are written from the manifests below;
# every expected value (readings kept, change, period, gaps, skipped count, display text) is written out by hand from
# the manifest, never computed with the code under test. Every case also proves the trend is read-only: the History
# folder's file list and every file's SHA-256, length and last-write time are identical before and after.
param([string]$TestDirectory=(Join-Path $env:TEMP ('cdsa-trend-'+[guid]::NewGuid().ToString('N'))))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(-not [IO.Path]::IsPathRooted($TestDirectory)){throw 'Pass an absolute, disposable -TestDirectory.'}
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Modules\FreeSpaceTrend.psm1') -Force
$script:passed=0
function Assert([bool]$Condition,[string]$Message){if(-not $Condition){throw "FAILED: $Message"};$script:passed++;Write-Host "ok - $Message"}
$GB=[int64]1073741824;$UTC=[TimeZoneInfo]::Utc
$Now=[datetime]::SpecifyKind([datetime]'2026-11-19T12:00:00',[DateTimeKind]::Utc)
$TestDirectory=[IO.Path]::GetFullPath($TestDirectory);[void][IO.Directory]::CreateDirectory($TestDirectory)

# ---- Fixture writers: the same shapes the app writes (snapshot: Set-Content -Encoding UTF8; state: UTF-8 no BOM) ----
function New-HistoryFolder([string]$Name){$d=Join-Path $TestDirectory $Name;if([IO.Directory]::Exists($d)){[IO.Directory]::Delete($d,$true)};[void][IO.Directory]::CreateDirectory($d);return $d}
function Write-Snapshot([string]$Dir,[string]$Name,$Body){$json=if($Body -is [string]){$Body}else{$Body|ConvertTo-Json -Depth 6};[IO.File]::WriteAllText((Join-Path $Dir $Name),$json,[Text.UTF8Encoding]::new($true))}
function Snap([string]$At,$Free,$Capacity=(256*$GB),$Extra=@{}){$drive=@{Capacity=$Capacity;Used=0;Free=$Free};foreach($k in $Extra.Keys){$drive[$k]=$Extra[$k]};return [ordered]@{Version='1.6.1';ScannedAt=$At;Drive=$drive;Findings=@();Recoverable=0;Anomalies=@()}}
function Write-Quiet([string]$Dir,$Body){$json=if($Body -is [string]){$Body}else{ConvertTo-Json -InputObject $Body -Depth 8};[IO.File]::WriteAllText((Join-Path $Dir 'Quiet-State.json'),$json,[Text.UTF8Encoding]::new($false))}
function Check([string]$At,$Free,$Capacity=(256*$GB)){[ordered]@{CheckedAtUtc=$At;Drive=[ordered]@{Capacity=$Capacity;Free=$Free;Used=0};Watches=@()}}
function Entry([string]$When,$Free,$Alerts=0){[ordered]@{When=$When;Free=$Free;AlertCount=$Alerts}}
function Get-FolderState([string]$Dir){
    $sha=[Security.Cryptography.SHA256]::Create()
    try{return @([IO.Directory]::GetFiles($Dir,'*',[IO.SearchOption]::AllDirectories)|Sort-Object|ForEach-Object{$i=New-Object IO.FileInfo $_;$h=[BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($_)));"$($i.FullName)|$($i.Length)|$($i.LastWriteTimeUtc.Ticks)|$h"}) -join "`n"}finally{$sha.Dispose()}
}
function Invoke-ReadOnlyTrend([string]$Dir,[string]$Label,[datetime]$At=$Now){
    $before=Get-FolderState $Dir
    $t=Get-FreeSpaceTrendFromHistory -HistoryDirectory $Dir -NowUtc $At -TimeZone $UTC
    $after=Get-FolderState $Dir
    Assert ($before -eq $after -and $before.Length -gt 0) "$Label - History files unchanged (SHA-256, length, last-write time, no file added or removed)"
    return $t
}

# ==== 1. Normal history with a gap, duplicates and every kind of invalid record =================================
# Manifest (UTC). Valid readings, after merging same-second duplicates:
#   2026-11-01 09:00  40.00 GB  full scan   (written as 11:00+02:00)
#   2026-11-05 09:00  38.00 GB  full scan
#   -- 10-day gap (more than 7 days) --
#   2026-11-15 09:00  30.00 GB  full scan
#   2026-11-17 10:00  29.20 GB  full scan   (a check at the same second, 29.00 GB, is merged: the full scan is kept)
#   2026-11-18 10:00  28.00 GB  check       (Previous and the matching History entry: one reading)
#   2026-11-19 10:00  27.50 GB  check       (Current and the matching History entry: one reading)
# Change 27.50 - 40.00 = -12.50 GB over 18 days 1 hour ("18 days"). 6 readings, 3 duplicates merged, 1 gap.
# Skipped: 7 invalid snapshots + 6 invalid History entries = 13. Snapshot-old.json does not match the app's pattern
# and is not a history record (not read, not counted).
$d=New-HistoryFolder 'normal'
Write-Snapshot $d 'Snapshot-20261101-110000.json' (Snap '2026-11-01T11:00:00.0000000+02:00' (40*$GB))
Write-Snapshot $d 'Snapshot-20261105-090000.json' (Snap '2026-11-05T09:00:00.0000000Z' (38*$GB))
Write-Snapshot $d 'Snapshot-20261115-090000.json' (Snap '2026-11-15T09:00:00.0000000Z' (30*$GB))
Write-Snapshot $d 'Snapshot-20261117-100000.json' (Snap '2026-11-17T10:00:00.4000000Z' ([int64](29.2*$GB)))
Write-Snapshot $d 'Snapshot-20261102-090000.json' (Snap '2026-11-02T09:00:00Z' (39*$GB) (256*$GB) @{Name='D:'})     # wrong drive
Write-Snapshot $d 'Snapshot-20261103-090000.json' (Snap '2026-11-03T09:00:00Z' (-5*$GB))                           # negative
Write-Snapshot $d 'Snapshot-20261104-090000.json' (Snap '2026-11-04T09:00:00Z' (300*$GB))                          # free > total
Write-Snapshot $d 'Snapshot-20261106-090000.json' '{"Version":"1.6.1","ScannedAt":"2026-11-06T09:00:00Z","Drive":{"Capacity":'  # malformed JSON
Write-Snapshot $d 'Snapshot-20261122-090000.json' (Snap '2026-11-22T09:00:00Z' (20*$GB))                           # future
Write-Snapshot $d 'Snapshot-20261107-090000.json' ([ordered]@{Version='1.6.1';ScannedAt='2026-11-07T09:00:00Z';Drive=@{Capacity=256*$GB}})  # no Free
Write-Snapshot $d 'Snapshot-20261108-090000.json' ([ordered]@{Version='1.6.1';Drive=@{Capacity=256*$GB;Free=37*$GB}})                       # no time
Write-Snapshot $d 'Snapshot-old.json' (Snap '2026-11-09T09:00:00Z' (1*$GB))                                        # not an app snapshot name
Write-Quiet $d ([ordered]@{Current=(Check '2026-11-19T10:00:00.0000000Z' ([int64](27.5*$GB)));Previous=(Check '2026-11-18T10:00:00.0000000Z' (28*$GB));Alerts=@();ActiveKeys=@();History=@(
    (Entry '2026-11-17T10:00:00.0000000Z' (29*$GB)),(Entry '2026-11-18T10:00:00.0000000Z' (28*$GB)),(Entry '2026-11-19T10:00:00.0000000Z' ([int64](27.5*$GB))),
    [ordered]@{When='2026-11-16T10:00:00Z';AlertCount=0},                  # missing Free
    (Entry '2026-11-16T11:00:00Z' (-1)),                                    # negative
    (Entry '2026-11-16T12:00:00Z' (300*$GB)),                               # free > recorded drive size
    (Entry '2026-11-21T10:00:00Z' (27*$GB)),                                # future
    (Entry '2026-11-16T13:00:00' (27*$GB)),                                 # no time zone
    (Entry '2026-11-16T14:00:00Z' '123')                                    # free as text
)})
$t=Invoke-ReadOnlyTrend $d 'Normal history'
Assert ($t.State -eq 'Gaps') "State is Gaps (actual $($t.State))"
Assert ($t.ReadingCount -eq 6) "6 valid readings after merging duplicates (actual $($t.ReadingCount))"
Assert ((@($t.Readings|ForEach-Object{$_.TimeUtc.ToString('yyyy-MM-dd HH:mm')}) -join ',') -eq '2026-11-01 09:00,2026-11-05 09:00,2026-11-15 09:00,2026-11-17 10:00,2026-11-18 10:00,2026-11-19 10:00') 'Readings are ordered by time (a +02:00 timestamp is converted to UTC)'
Assert ($t.Readings[3].FreeBytes -eq [int64](29.2*$GB) -and $t.Readings[3].Source -eq 'Full scan') 'At the same second, the full-scan reading is kept over the check'
Assert ($t.DuplicateCount -eq 3) "3 same-time duplicates merged (actual $($t.DuplicateCount))"
Assert ($t.ChangeBytes -eq -([int64](12.5*$GB)) -and $t.Direction -eq 'Fell') "Change is -12.50 GB (actual $($t.ChangeBytes))"
Assert ($t.First.FreeBytes -eq 40*$GB -and $t.Last.FreeBytes -eq [int64](27.5*$GB)) 'First 40.00 GB and last 27.50 GB'
Assert ($t.Period -eq [TimeSpan]::new(18,1,0,0)) "Period 18 days 1 hour (actual $($t.Period))"
Assert ($t.GapCount -eq 1 -and $t.LongestGap.Span -eq [TimeSpan]::FromDays(10) -and $t.LongestGap.FromUtc.Day -eq 5 -and $t.LongestGap.ToUtc.Day -eq 15) 'One 10-day gap, 2026-11-05 to 2026-11-15'
Assert ($t.SkippedCount -eq 13) "13 invalid records skipped (actual $($t.SkippedCount): $(($t.SkippedReasons.GetEnumerator()|ForEach-Object{"$($_.Key)=$($_.Value)"}) -join '; '))"
$r=$t.SkippedReasons
Assert ($r['not drive C:'] -eq 1 -and $r['malformed JSON'] -eq 1 -and $r['time in the future'] -eq 2 -and $r['free space larger than the drive'] -eq 2 -and $r['missing, negative or non-numeric free space'] -eq 4 -and $r['missing or unreadable time'] -eq 2 -and $r['missing fields'] -eq 1) 'Each invalid record is skipped for its own reason'
Assert ($t.Headline -eq ('Free space fell by {0:N2} GB' -f 12.5)) "Headline: '$($t.Headline)'"
Assert ($t.PeriodText -eq 'Over 18 days: 2026-11-01 09:00 to 2026-11-19 10:00, 6 measurements') "Period text: '$($t.PeriodText)'"
Assert ($t.ValuesText -eq ('{0:N2} GB free at the first measurement, {1:N2} GB free at the last.' -f 40,27.5)) "Values text: '$($t.ValuesText)'"
Assert ($t.ShortText -eq ('Free space fell by {0:N2} GB over 18 days, since 2026-11-01 09:00.' -f 12.5)) "WHAT CHANGED one-liner matches the trend: '$($t.ShortText)'"
Assert ($t.LastText -eq 'Last measurement: 2026-11-19 10:00 (local time), watched-folder check.') "Last text: '$($t.LastText)'"
Assert ($t.GapText -eq '1 gap of more than 7 days without measurements (longest 10 days, 2026-11-05 09:00 to 2026-11-15 09:00). The change compares the first and last measurements only; nothing is assumed in between.') "Gap text: '$($t.GapText)'"
Assert ($t.SkippedText -eq "13 saved records were skipped because they don't reliably describe C: free space.") "Skipped text: '$($t.SkippedText)'"
$seg=@(Get-FreeSpaceTrendSegments $t -Width 300 -Height 100 -Pad 0)
Assert ($seg.Count -eq 2 -and @($seg[0]).Count -eq 2 -and @($seg[1]).Count -eq 4) 'Chart: the line breaks at the gap (2 + 4 points), never bridging it'
Assert ($seg[0][0].X -eq 0 -and $seg[1][3].X -eq 300 -and $seg[0][0].Y -eq 0 -and $seg[1][3].Y -eq 100) 'Chart: first reading top-left (most free), last bottom-right (least free)'

# ==== 2. Empty states ===========================================================================================
$t=Get-FreeSpaceTrendFromHistory -HistoryDirectory (Join-Path $TestDirectory 'does-not-exist') -NowUtc $Now -TimeZone $UTC
Assert ($t.State -eq 'Empty' -and $t.ReadingCount -eq 0 -and $null -eq $t.ChangeBytes -and $t.SkippedCount -eq 0 -and -not [IO.Directory]::Exists((Join-Path $TestDirectory 'does-not-exist'))) 'A missing History folder is Empty and is not created'
Assert ($t.Headline -eq 'No saved C: measurements yet' -and $t.LastText -eq '' -and $t.GapText -eq '' -and $t.SkippedText -eq '' -and $t.ValuesText -eq '') 'Empty: no numbers, no last time, no gap, no skip line'
Assert ($t.ShortText -eq 'No saved C: measurements yet.') 'Empty one-liner'
$d=New-HistoryFolder 'empty-folder';$t=Get-FreeSpaceTrendFromHistory -HistoryDirectory $d -NowUtc $Now -TimeZone $UTC
Assert ($t.State -eq 'Empty' -and @([IO.Directory]::GetFileSystemEntries($d)).Count -eq 0) 'An empty History folder is Empty and stays empty'
$d=New-HistoryFolder 'only-invalid'
Write-Snapshot $d 'Snapshot-20261110-090000.json' (Snap '2026-11-10T09:00:00Z' (10*$GB) (256*$GB) @{DeviceID='E:'})
Write-Quiet $d 'not json at all'
$t=Invoke-ReadOnlyTrend $d 'Only invalid records'
Assert ($t.State -eq 'Empty' -and $t.SkippedCount -eq 2 -and $t.SkippedText -eq "2 saved records were skipped because they don't reliably describe C: free space.") 'Only invalid records: Empty, with the skipped count shown'

# ==== 3. Single reading =========================================================================================
$d=New-HistoryFolder 'single'
Write-Snapshot $d 'Snapshot-20261118-073000.json' (Snap '2026-11-18T07:30:00.0000000Z' ([int64](55.25*$GB)))
$t=Invoke-ReadOnlyTrend $d 'Single reading'
Assert ($t.State -eq 'Single' -and $t.ReadingCount -eq 1 -and $null -eq $t.ChangeBytes -and $null -eq $t.Period) 'One reading: Single, no change and no period are claimed'
Assert ($t.ShortText -eq 'One measurement so far. A change needs a second one.') 'Single one-liner claims no change'
Assert ($t.Headline -eq ('One measurement so far: {0:N2} GB free' -f 55.25) -and $t.PeriodText -eq 'Measured 2026-11-18 07:30. A change needs a second measurement.' -and $t.LastText -eq 'Last measurement: 2026-11-18 07:30 (local time), full scan.') "Single text: '$($t.Headline)' / '$($t.PeriodText)'"
# Two copies of the same check (Current and its History entry) are still one reading.
$d=New-HistoryFolder 'single-check'
Write-Quiet $d ([ordered]@{Current=(Check '2026-11-19T06:00:00.0000000Z' (12*$GB));Previous=$null;Alerts=@();ActiveKeys=@();History=@((Entry '2026-11-19T06:00:00.0000000Z' (12*$GB)))})
$t=Invoke-ReadOnlyTrend $d 'First watched-folder check'
Assert ($t.State -eq 'Single' -and $t.DuplicateCount -eq 1 -and $t.SkippedCount -eq 0) 'A first check (Current + History copy) is one reading; a null Previous is not a skipped record'

# ==== 4. Rose, unchanged, normal (no gap), short periods ===========================================================
$d=New-HistoryFolder 'rose'
Write-Snapshot $d 'Snapshot-20261119-080000.json' (Snap '2026-11-19T08:00:00Z' (20*$GB))
Write-Quiet $d ([ordered]@{Current=(Check '2026-11-19T11:30:00Z' ([int64](20*$GB+512*1048576)));Previous=$null;Alerts=@();ActiveKeys=@();History=@()})
$t=Invoke-ReadOnlyTrend $d 'Rose'
Assert ($t.State -eq 'Normal' -and $t.ChangeBytes -eq 512*1048576 -and $t.Headline -eq ('Free space rose by {0:N1} MB' -f 512) -and $t.PeriodText -eq 'Over 4 hours: 2026-11-19 08:00 to 2026-11-19 11:30, 2 measurements') "Rose by 512.0 MB over 3.5 hours ('$($t.Headline)' / '$($t.PeriodText)')"
$x=@([pscustomobject]@{TimeUtc=$Now.AddMinutes(-40);FreeBytes=5*$GB;CapacityBytes=$null;Source='Watched-folder check';Origin='a'},[pscustomobject]@{TimeUtc=$Now.AddMinutes(-10);FreeBytes=5*$GB;CapacityBytes=$null;Source='Watched-folder check';Origin='b'})
$t=Get-FreeSpaceTrend -Readings $x -TimeZone $UTC
Assert ($t.State -eq 'Normal' -and $t.ChangeBytes -eq 0 -and $t.Direction -eq 'Unchanged' -and $t.Headline -eq 'Free space did not change' -and $t.PeriodText -like 'Over 30 minutes:*') 'Equal readings: did not change, over 30 minutes'
Assert ($t.ShortText -like 'Free space did not change over 30 minutes, since *.') "Unchanged one-liner: '$($t.ShortText)'"

# ==== 5. Gap threshold boundary and ordering ======================================================================
function New-TestReading([datetime]$At,[int64]$Free,[string]$Source='Full scan'){[pscustomobject]@{TimeUtc=$At;FreeBytes=$Free;CapacityBytes=$null;Source=$Source;Origin=''}}
$base=$Now.AddDays(-20)
$t=Get-FreeSpaceTrend -Readings @((New-TestReading $base.AddDays(7) (9*$GB)),(New-TestReading $base (10*$GB))) -TimeZone $UTC
Assert ($t.State -eq 'Normal' -and $t.GapCount -eq 0 -and $t.ChangeBytes -eq -1*$GB) 'Exactly 7 days apart is not a gap; readings given newest-first are ordered by time'
$t=Get-FreeSpaceTrend -Readings @((New-TestReading $base (10*$GB)),(New-TestReading $base.AddDays(7).AddSeconds(1) (9*$GB))) -TimeZone $UTC
Assert ($t.State -eq 'Gaps' -and $t.GapCount -eq 1 -and $t.GapText -like '1 gap of more than 7 days*(longest 7 days,*') 'Seven days and one second apart is a gap'
$t=Get-FreeSpaceTrend -Readings @((New-TestReading $base.AddMilliseconds(300) (7*$GB) 'Watched-folder check'),(New-TestReading $base.AddMilliseconds(900) (8*$GB) 'Full scan'),(New-TestReading $base.AddDays(1) (6*$GB))) -TimeZone $UTC
Assert ($t.ReadingCount -eq 2 -and $t.First.FreeBytes -eq 8*$GB -and $t.DuplicateCount -eq 1) 'Same second, check listed first: the full scan is still the one kept'
$t=Get-FreeSpaceTrend -Readings @((New-TestReading $base (10*$GB)),(New-TestReading $base.AddDays(9) (9*$GB)),(New-TestReading $base.AddDays(10) (8*$GB)),(New-TestReading $base.AddDays(19) (7*$GB))) -TimeZone $UTC
Assert ($t.GapCount -eq 2 -and $t.LongestGap.FromUtc -eq $base -and $t.GapText -like '2 gaps of more than 7 days*(longest 9 days, *') 'Two equal 9-day gaps: counted twice, the earliest is named as longest'
Assert (@(Get-FreeSpaceTrendSegments $t).Count -eq 3) 'Two gaps give three chart segments'

# ==== 6. Validation details =====================================================================================
Assert ((ConvertTo-TrendBytes 5) -eq 5 -and (ConvertTo-TrendBytes ([int64]5e12)) -eq 5000000000000 -and (ConvertTo-TrendBytes ([double]1024)) -eq 1024) 'Whole JSON numbers are byte counts'
Assert ($null -eq (ConvertTo-TrendBytes '5') -and $null -eq (ConvertTo-TrendBytes 1.5) -and $null -eq (ConvertTo-TrendBytes $true) -and $null -eq (ConvertTo-TrendBytes -1) -and $null -eq (ConvertTo-TrendBytes ([double]1e30))) 'Text, fractions, booleans, negatives and out-of-range numbers are not'
Assert ($null -eq (ConvertTo-TrendTimeUtc '2026-11-19T10:00:00') -and $null -eq (ConvertTo-TrendTimeUtc '19/11/2026 10:00') -and $null -eq (ConvertTo-TrendTimeUtc '2026-13-45T10:00:00Z') -and (ConvertTo-TrendTimeUtc '2026-11-19T10:00:00-05:00') -eq [datetime]::SpecifyKind([datetime]'2026-11-19T15:00:00',[DateTimeKind]::Utc)) 'Times need an explicit offset or Z and must be real dates'
$d=New-HistoryFolder 'no-capacity'
Write-Quiet $d ([ordered]@{Current=(Check '2026-11-19T10:00:00Z' (5*$GB) (-1));Previous=$null;Alerts=@();ActiveKeys=@();History=@((Entry '2026-11-18T10:00:00Z' (6*$GB)),(Entry '2026-11-19T10:00:00Z' (5*$GB)))})
$t=Invoke-ReadOnlyTrend $d 'Check without a valid drive size'
Assert ($t.State -eq 'Empty' -and $t.SkippedCount -eq 3 -and $t.SkippedReasons['no drive size recorded to check against'] -eq 2) 'History entries cannot be checked without a valid drive size in the same file: skipped, not trusted'
Assert ((Format-TrendDuration ([TimeSpan]::FromHours(36))) -eq '2 days' -and (Format-TrendDuration ([TimeSpan]::FromHours(24))) -eq '1 day' -and (Format-TrendDuration ([TimeSpan]::FromMinutes(90))) -eq '2 hours' -and (Format-TrendDuration ([TimeSpan]::FromMinutes(1))) -eq '1 minute' -and (Format-TrendDuration ([TimeSpan]::FromSeconds(20))) -eq 'less than a minute') 'Durations: whole days, hours or minutes'
$t=Get-FreeSpaceTrend -Readings @((New-TestReading $base (10*$GB)),(New-TestReading $base.AddDays(1) (10*$GB-300))) -TimeZone $UTC
Assert ($t.ChangeBytes -eq -300 -and $t.Headline -eq 'Free space fell by less than 1 KB' -and (Format-TrendSize 0) -eq ('{0:N0} KB' -f 0)) "A change under 1 KB is never shown as '0 KB' ('$($t.Headline)')"

# ==== 6b. Files that are not read are reported apart from invalid records (review finding) ======================
# Read limit: 3 valid snapshots, limit 2 -> the newest 2 are used, 1 is "not read", nothing is "skipped as unreliable".
$d=New-HistoryFolder 'read-limit'
Write-Snapshot $d 'Snapshot-20261110-090000.json' (Snap '2026-11-10T09:00:00Z' (30*$GB))
Write-Snapshot $d 'Snapshot-20261111-090000.json' (Snap '2026-11-11T09:00:00Z' (29*$GB))
Write-Snapshot $d 'Snapshot-20261112-090000.json' (Snap '2026-11-12T09:00:00Z' (28*$GB))
$before=Get-FolderState $d;$h=Read-FreeSpaceHistory -HistoryDirectory $d -NowUtc $Now -MaxSnapshotFiles 2;$after=Get-FolderState $d
$t=Get-FreeSpaceTrend -Readings @($h.Readings) -Skips @($h.Skips) -NotRead @($h.NotRead) -TimeZone $UTC
Assert ($before -eq $after -and $t.ReadingCount -eq 2 -and $t.First.FreeBytes -eq 29*$GB -and $t.SkippedCount -eq 0 -and $t.NotReadCount -eq 1 -and $t.NotReadReasons['older snapshot beyond the read limit'] -eq 1) 'Read limit: the newest snapshots are used and the older one is reported as not read'
Assert ($t.SkippedText -eq '1 saved file was not read (older snapshot beyond the read limit).') "Not-read wording does not call the file unreliable: '$($t.SkippedText)'"
# A state file held open exclusively (as during a replace) is "not read"; the snapshots are still used.
$d=New-HistoryFolder 'locked'
Write-Snapshot $d 'Snapshot-20261110-090000.json' (Snap '2026-11-10T09:00:00Z' (30*$GB))
Write-Quiet $d ([ordered]@{Current=(Check '2026-11-18T10:00:00Z' (25*$GB));Previous=$null;Alerts=@();ActiveKeys=@();History=@()})
$lock=[IO.File]::Open((Join-Path $d 'Quiet-State.json'),'Open','Read','None')
try{$t=Get-FreeSpaceTrendFromHistory -HistoryDirectory $d -NowUtc $Now -TimeZone $UTC}finally{$lock.Dispose()}
Assert ($t.State -eq 'Single' -and $t.SkippedCount -eq 0 -and $t.NotReadCount -eq 1 -and $t.NotReadReasons['file could not be read'] -eq 1) 'A locked Quiet-State.json is reported as not read; the snapshot is still shown'
$t=Invoke-ReadOnlyTrend $d 'After the lock is released'
Assert ($t.State -eq 'Gaps' -and $t.NotReadCount -eq 0 -and $t.ChangeBytes -eq -5*$GB) 'Once the file is free again it is read normally (11-10 to 11-18: 8 days, a gap)'
# A snapshot that is a link is not followed (needs symbolic-link rights; reported as unverified if Windows refuses).
$d=New-HistoryFolder 'linked';$target=Join-Path $TestDirectory 'link-target.json'
Write-Snapshot $TestDirectory 'link-target.json' (Snap '2026-11-10T09:00:00Z' (30*$GB))
$linked=$false;try{[void](New-Item -ItemType SymbolicLink -Path (Join-Path $d 'Snapshot-20261110-090000.json') -Value $target -ErrorAction Stop);$linked=$true}catch{Write-Host "UNVERIFIED: could not create a symbolic link here ($($_.Exception.Message.Trim())); the linked-snapshot case did not run."}
if($linked){$t=Get-FreeSpaceTrendFromHistory -HistoryDirectory $d -NowUtc $Now -TimeZone $UTC;Assert ($t.State -eq 'Empty' -and $t.NotReadReasons['linked file not followed'] -eq 1) 'A linked snapshot is not followed'}

# ==== 6c. Parsed snapshots are kept in memory between calls; a changed file is read again =======================
# 19 large snapshots (3,000 findings each, 2026-11-01..19) like a scan with a low minimum size. Timings are informational; the second call
# must not re-parse the files, so it is far faster than the first.
$d=New-HistoryFolder 'cache'
$findings=@(1..3000|ForEach-Object{[ordered]@{Path="C:\Users\Fixture\AppData\Local\Folder$_\Sub";Bytes=[int64]$_*1048576;Safety='Review first';Source='Recursive largest folder';Category='Large folder'}})
for($i=1;$i -le 19;$i++){$s=Snap ('2026-11-{0:00}T09:00:00Z' -f $i) ([int64](100-$i)*$GB);$s['Findings']=$findings;Write-Snapshot $d ('Snapshot-202611{0:00}-090000.json' -f $i) $s}
$w=[Diagnostics.Stopwatch]::StartNew();$t1=Get-FreeSpaceTrendFromHistory -HistoryDirectory $d -NowUtc $Now -TimeZone $UTC;$first=$w.ElapsedMilliseconds
$w.Restart();$t2=Get-FreeSpaceTrendFromHistory -HistoryDirectory $d -NowUtc $Now -TimeZone $UTC;$second=$w.ElapsedMilliseconds
Write-Host "INFO: 19 snapshots of $([math]::Round((Get-ChildItem $d|Measure-Object Length -Sum).Sum/1MB,1)) MB: first read $first ms, second $second ms"
Assert ($t1.ReadingCount -eq 19 -and $t2.ReadingCount -eq 19 -and $t2.ChangeBytes -eq -18*$GB -and $second*3 -lt $first) "The second read uses the kept results ($second ms vs $first ms) and gives the same trend"
Write-Snapshot $d 'Snapshot-20261119-090000.json' (Snap '2026-11-19T11:00:00Z' (50*$GB))   # replaces the 11-19 file: new length and time
$t3=Get-FreeSpaceTrendFromHistory -HistoryDirectory $d -NowUtc $Now -TimeZone $UTC
Assert ($t3.Last.FreeBytes -eq 50*$GB -and $t3.ChangeBytes -eq -49*$GB) 'A replaced snapshot is read again, not served from memory'
$t4=Get-FreeSpaceTrendFromHistory -HistoryDirectory $d -NowUtc ([datetime]::SpecifyKind([datetime]'2026-11-10T00:00:00',[DateTimeKind]::Utc)) -TimeZone $UTC
Assert ($t4.ReadingCount -eq 9 -and $t4.SkippedReasons['time in the future'] -eq 10) 'Kept readings are still checked against the current clock'

# ==== 7. Files written by the app's real writers are accepted ======================================================
# Save-HistorySnapshot (scan engine) with a known drive measurement, and two real watched-folder checks with no watched
# locations (Invoke-QuietCheck reads only C: free space then). The check's values are read back from its own file.
$savedRoot=$env:CDSA_DATA_ROOT
try{
    $env:CDSA_DATA_ROOT=Join-Path $TestDirectory 'writers-data'
    . (Join-Path $root 'C-Drive-Space-Analyzer.ps1') -LibraryMode
    Import-Module (Join-Path $root 'Modules\StorageCompanion.psm1') -Force
    Import-Module (Join-Path $root 'Modules\FreeSpaceTrend.psm1') -Force
    $d=New-HistoryFolder 'real-writers'
    $script:Drive=[pscustomobject]@{Size=[uint64](256*$GB);FreeSpace=[uint64](33*$GB)};$script:Anomalies=@()
    [void](Save-HistorySnapshot @() -HistoryDirectory $d -Keep 0);Start-Sleep -Milliseconds 1100   # a later second: not a same-time duplicate
    $qs=New-QuietSettings;$qs.WatchIds=@();Write-CompanionJson (Join-Path $d 'Quiet-Settings.json') $qs
    [void](Invoke-QuietCheck $d);Start-Sleep -Milliseconds 1100;[void](Invoke-QuietCheck $d)
    $state=[IO.File]::ReadAllText((Join-Path $d 'Quiet-State.json'))|ConvertFrom-Json
    $t=Invoke-ReadOnlyTrend $d 'Real writers' ([datetime]::UtcNow)   # real write times are later than the fixed test clock
    $snap=@($t.Readings|Where-Object Source -eq 'Full scan');$checks=@($t.Readings|Where-Object Source -eq 'Watched-folder check')
    Assert ($t.SkippedCount -eq 0 -and $snap.Count -eq 1 -and $snap[0].FreeBytes -eq 33*$GB -and $snap[0].CapacityBytes -eq 256*$GB) 'A snapshot written by Save-HistorySnapshot is one valid reading with the measured values (33 GB free of 256 GB)'
    Assert ($checks.Count -eq 2 -and $t.DuplicateCount -eq 2 -and $checks[1].FreeBytes -eq [int64]$state.Current.Drive.Free -and $checks[0].FreeBytes -eq [int64]$state.Previous.Drive.Free) 'Two real checks (Current, Previous, two History copies) are two readings with the values in Quiet-State.json'
    Assert ($t.Last.TimeUtc -eq (ConvertTo-TrendTimeUtc ([string]$state.Current.CheckedAtUtc)) -and $t.LastText -like 'Last measurement: *watched-folder check.') 'The last measurement is the latest check'
}finally{$env:CDSA_DATA_ROOT=$savedRoot}

Write-Host "Free-space trend tests passed: $script:passed checks."
