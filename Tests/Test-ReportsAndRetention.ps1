#requires -Version 5.1
# Fixture tests for cleanup-audit JSONL, HTML report encoding, settings preservation and history/report retention.
param([Parameter(Mandatory)][string]$TestDirectory)
$ErrorActionPreference='Stop'
$app=Split-Path $PSScriptRoot -Parent
. (Join-Path $app 'C-Drive-Space-Analyzer.ps1') -LibraryMode
$script:checks=0;function Assert([bool]$Condition,[string]$Name){if(-not $Condition){throw "FAILED: $Name"};$script:checks++}
$root=Join-Path ([IO.Path]::GetFullPath($TestDirectory)) ([guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($root)
$history=Join-Path $root 'History';$reports=Join-Path $root 'Reports';[void][IO.Directory]::CreateDirectory($history);[void][IO.Directory]::CreateDirectory($reports)

# --- Cleanup audit is valid JSONL and rotates ---
# (Safe Cleanup audit writer: Modules\SafeCleanup.psm1, shared by the worker and both UIs.)
Write-SafeCleanupAudit $history ([pscustomobject]@{Event='LocationFinished';RunId='r1';Seq=1;Path="C:\Fixture\Temp`nwith newline";DeletedBytes=[int64]3072})
Write-SafeCleanupAudit $history ([pscustomobject]@{Event='LocationFinished';RunId='r1';Seq=2;Path='C:\Fixture\Other';DeletedBytes=[int64]3072})
$audit=Join-Path $history 'Cleanup-Audit.jsonl';$lines=@([IO.File]::ReadAllLines($audit)|Where-Object{$_})
Assert ($lines.Count -eq 2) 'Each cleanup audit record occupies exactly one line (even with a newline inside a value)'
Assert ((@($lines|ForEach-Object{($_|ConvertFrom-Json).DeletedBytes}) -join ',') -eq '3072,3072') 'Every audit line parses as a JSON object'
Write-SafeCleanupAudit $history ([pscustomobject]@{Event='RunStarted';RunId='spans-rotation';Locations=@('C:\Fixture\Temp')})
[IO.File]::AppendAllText($audit,('x'*(5MB+10)))
Write-SafeCleanupAudit $history ([pscustomobject]@{Event='RunFinished';RunId='spans-rotation';Outcome='Completed'})
Assert ([IO.File]::Exists((Join-Path $history 'Cleanup-Audit.previous.jsonl')) -and @([IO.File]::ReadAllLines($audit)).Count -eq 1) 'Audit log rotates at 5 MB keeping one previous file'
Assert ((@(Read-SafeCleanupAudit $history|Where-Object RunId -eq 'spans-rotation'|ForEach-Object Event) -join ',') -eq 'RunStarted,RunFinished') 'A run that spans a rotation is still read as one complete run'

# --- HTML report encodes hand-built sections ---
$script:Drive=[pscustomobject]@{Size=[int64]100GB;FreeSpace=[int64]40GB};$script:AccessIssues=0;$script:Anomalies=@();$script:LargeFiles=@()
$rows=@([pscustomobject]@{Path='C:\Users\A & B\<x>';Bytes=[int64]2GB;Size='2.00 GB';PercentOfC=[double]2;Safety='Review first';Source='Fixture';Category='Large folder';Recommendation='Inspect';Reason='Lead <script>alert(1)</script>'})
$out=Join-Path $reports 'Scan-20990101-000000'
[void](Write-Reports $rows $out -ReportsRoot $reports)
$html=[IO.File]::ReadAllText((Join-Path $out 'C-Drive-Space-Report.html'))
Assert ($html.Contains('A &amp; B\&lt;x&gt;') -and -not $html.Contains('\<x>')) 'Paths are HTML-encoded in the report lead'
Assert (-not $html.Contains('<script>') -and $html.Contains('&lt;script&gt;')) 'Reasons are HTML-encoded in the report lead'

# --- Settings with missing keys are completed in memory, never overwritten ---
$settingsFile=Join-Path $root 'Settings.json';[IO.File]::WriteAllText($settingsFile,'{"Version":"0.0.1","LargeFileMB":5}')
$original=[IO.File]::ReadAllText($settingsFile);$loaded=Get-AnalyzerSettings -SettingsPath $settingsFile
Assert ($loaded.LargeFileMB -eq 5 -and $loaded.SnapshotsRetained -eq 60 -and $loaded.ReportsRetainedPerKind -eq 30) 'Missing settings keys receive defaults while custom values are kept'
Assert ([IO.File]::ReadAllText($settingsFile) -eq $original) 'Settings file with missing keys is not rewritten'
[IO.File]::WriteAllText($settingsFile,'{broken');$loaded=Get-AnalyzerSettings -SettingsPath $settingsFile 3>$null
Assert ($loaded.LargeFileMB -eq 1024 -and [IO.File]::ReadAllText($settingsFile) -eq '{broken') 'Unreadable settings fall back to defaults without overwriting the file'

# --- Retention counts ---
Assert ((Get-RetentionCount 0 30) -eq 0 -and (Get-RetentionCount 2 30) -eq 5 -and (Get-RetentionCount 'abc' 30) -eq 30 -and (Get-RetentionCount 5000 30) -eq 1000 -and (Get-RetentionCount $null 30) -eq 30) 'Retention counts: 0 keeps all, otherwise clamped to 5-1000'

# --- Report folder retention ---
$retentionRoot=Join-Path $root 'RetentionReports';[void][IO.Directory]::CreateDirectory($retentionRoot)
1..7|ForEach-Object{[void][IO.Directory]::CreateDirectory((Join-Path $retentionRoot ('Scan-2020010{0}-120000' -f $_)));[void][IO.Directory]::CreateDirectory((Join-Path $retentionRoot ('Companion-2020010{0}-120000-000' -f $_)))}
foreach($name in @('My notes','Scan-notes','Maintenance-old','Progress-UI-abc')){[void][IO.Directory]::CreateDirectory((Join-Path $retentionRoot $name))}
$sentinel=Join-Path $root 'Sentinel';[void][IO.Directory]::CreateDirectory($sentinel);[IO.File]::WriteAllText((Join-Path $sentinel 'keep.txt'),'must survive')
[void](New-Item -ItemType Junction -Path (Join-Path $retentionRoot 'Scan-20200101-120000\link') -Value $sentinel)
$excluded=Join-Path $retentionRoot 'Companion-20200101-120000-000'
# The unreadable Settings.json beside these folders (from the check above) means the retention preference is unknown: nothing is pruned.
$heldRun=Remove-ExpiredReportFolders -ReportsDirectory $retentionRoot -KeepPerKind 5
Assert ($heldRun.Held -and $heldRun.Removed -eq 0 -and @([IO.Directory]::GetDirectories($retentionRoot)).Count -eq 18) 'An unreadable Settings.json in the same data folder pauses report retention'
[IO.File]::Delete($settingsFile)
$r=Remove-ExpiredReportFolders -ReportsDirectory $retentionRoot -KeepPerKind 5 -Exclude @($excluded)
$left=@([IO.Directory]::GetDirectories($retentionRoot)|ForEach-Object{[IO.Path]::GetFileName($_)})
Assert ($r.Removed -eq 3 -and $r.Failed -eq 0) 'Oldest folders beyond the per-kind limit are removed'
Assert (-not ($left -contains 'Scan-20200101-120000') -and -not ($left -contains 'Scan-20200102-120000') -and ($left -contains 'Scan-20200107-120000')) 'Newest scan reports are kept, oldest removed'
Assert ($left -contains 'Companion-20200101-120000-000') 'Excluded folder is never removed'
Assert (@('My notes','Scan-notes','Maintenance-old','Progress-UI-abc'|Where-Object{$left -contains $_}).Count -eq 4) 'Folders not named by this app are never removed'
Assert ([IO.File]::Exists((Join-Path $sentinel 'keep.txt'))) 'Removing a report folder does not follow junctions inside it'
$off=Remove-ExpiredReportFolders -ReportsDirectory $retentionRoot -KeepPerKind 0
Assert ($off.Removed -eq 0 -and @([IO.Directory]::GetDirectories($retentionRoot)).Count -eq $left.Count) 'Retention 0 keeps every folder'
$linkedReports=Join-Path $root 'LinkedReports';[void](New-Item -ItemType Junction -Path $linkedReports -Value $retentionRoot)
Assert ((Remove-ExpiredReportFolders -ReportsDirectory $linkedReports -KeepPerKind 5).Removed -eq 0) 'A linked Reports directory is skipped'

# --- Snapshot retention and single write per scan ---
$snapHistory=Join-Path $root 'SnapHistory';[void][IO.Directory]::CreateDirectory($snapHistory)
1..8|ForEach-Object{[IO.File]::WriteAllText((Join-Path $snapHistory ('Snapshot-2020010{0}-120000.json' -f $_)),('{"Marker":'+$_+'}'))}
[IO.File]::WriteAllText((Join-Path $snapHistory 'Snapshot-notes.json'),'user file')
Assert ((Get-PreviousSnapshot -HistoryDirectory $snapHistory).Marker -eq 8) 'Previous snapshot is the newest by timestamped name'
[IO.File]::WriteAllText((Join-Path $snapHistory 'Snapshot-20200109-120000.json'),'{corrupt')
Assert ((Get-PreviousSnapshot -HistoryDirectory $snapHistory).Marker -eq 8) 'A corrupt newest snapshot falls back to the next one'
$written=Save-HistorySnapshot $rows -HistoryDirectory $snapHistory -Keep 5
$snaps=@(Get-ChildItem -LiteralPath $snapHistory -Filter 'Snapshot-*.json'|ForEach-Object Name)
Assert ([IO.File]::Exists($written) -and @($snaps|Where-Object{$_ -match '^Snapshot-\d{8}-\d{6}\.json$'}).Count -eq 5) 'Saving a snapshot keeps only the configured number'
Assert ($snaps -contains 'Snapshot-notes.json') 'Non-timestamped files in History are never removed'
Assert ((Get-PreviousSnapshot -HistoryDirectory $snapHistory).Findings[0].Path -eq 'C:\Users\A & B\<x>') 'The newly written snapshot becomes the comparison baseline'

Write-Output "$script:checks report/audit/retention checks passed. Artifacts: $root"
