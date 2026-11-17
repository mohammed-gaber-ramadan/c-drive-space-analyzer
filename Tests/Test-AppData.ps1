#requires -Version 5.1
# 1.6.6 per-user data folder, shared settings model and migration (Modules\AppData.psm1).
# Every expected value comes from the fixture specification below, never from running the code under test.
# All data folders are disposable (inside -TestDirectory); CDSA_DATA_ROOT and LOCALAPPDATA are restored in finally.
param([Parameter(Mandatory)][string]$TestDirectory,[switch]$SkipProcessChecks)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$app=Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $app 'Modules\AppData.psm1') -Force
Import-Module (Join-Path $app 'Modules\StorageCompanion.psm1') -Force
$script:checks=0;function Assert([bool]$Condition,[string]$Name){if(-not $Condition){throw "FAILED: $Name"};$script:checks++}
$testRoot=[IO.Path]::GetFullPath($TestDirectory);if($testRoot.TrimEnd('\').Length -le 3){throw 'TestDirectory must not be a drive root.'}
$root=Join-Path $testRoot ([guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($root)
$savedRoot=$env:CDSA_DATA_ROOT;$savedLocal=$env:LOCALAPPDATA
function Write-Text([string]$Path,[string]$Text){[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path));[IO.File]::WriteAllText($Path,$Text,[Text.UTF8Encoding]::new($false))}
function Get-Tree([string]$Path){
    # Independent observer: relative path, size, SHA-256 and last-write time of every file; links listed, never followed.
    $lines=[Collections.Generic.List[string]]::new();$stack=[Collections.Generic.Stack[string]]::new();$stack.Push($Path)
    while($stack.Count){$d=$stack.Pop();foreach($e in [IO.Directory]::GetFileSystemEntries($d)){$a=[IO.File]::GetAttributes($e);$rel=$e.Substring($Path.Length)
        if(($a -band [IO.FileAttributes]::ReparsePoint) -ne 0){$lines.Add("L|$rel");continue};if(($a -band [IO.FileAttributes]::Directory) -ne 0){$stack.Push($e);continue}
        $lines.Add("F|$rel|$(([IO.FileInfo]$e).Length)|$(Get-CdsaFileHash $e)|$([IO.File]::GetLastWriteTimeUtc($e).Ticks)")}}
    return ((@($lines)|Sort-Object) -join "`n")
}
try{
    # ---------------------------------------------------------------- data folder resolution
    $env:CDSA_DATA_ROOT=$null;$env:LOCALAPPDATA=Join-Path $root 'FakeLocal'
    Assert ((Get-CdsaDataRoot) -eq (Join-Path $root 'FakeLocal\CDriveSpaceAnalyzer')) 'Default data folder is %LOCALAPPDATA%\CDriveSpaceAnalyzer'
    $env:CDSA_DATA_ROOT=Join-Path $root 'Override\'
    Assert ((Get-CdsaDataRoot) -eq (Join-Path $root 'Override')) 'CDSA_DATA_ROOT overrides the data folder (tests and isolated self-tests)'
    $p=Get-CdsaPaths (Join-Path $root 'X')
    Assert ($p.History -eq (Join-Path $root 'X\History') -and $p.Reports -eq (Join-Path $root 'X\Reports') -and $p.Settings -eq (Join-Path $root 'X\Settings.json') -and $p.MaintenanceSettings -eq (Join-Path $root 'X\Maintenance-Settings.json')) 'Data folder layout'

    # ---------------------------------------------------------------- settings model
    $defaults=New-CdsaDefaultSettings
    Assert ($defaults.LowFreeSpaceGB -eq 10 -and $defaults.LowFreeWarningGB -eq 20 -and $defaults.LogWarningGB -eq 1 -and $defaults.CacheWarningGB -eq 2 -and $defaults.GrowthWarningGB -eq 1 -and $defaults.GrowthWarningPercent -eq 100) 'Shared warning defaults keep the earlier values (10/20 GB drive cards, 1/2/1 GB, 100%)'
    Assert ($defaults.DefaultMinimumSizeMB -eq 100 -and $defaults.DefaultScanDepth -eq 3 -and $defaults.LargeFileMB -eq 1024 -and $defaults.LargestFiles -eq 50 -and $defaults.SnapshotsRetained -eq 60 -and $defaults.ReportsRetainedPerKind -eq 30) 'Scan and retention defaults keep the earlier values'
    $bad=Test-CdsaSettings @{DefaultMinimumSizeMB='0';DefaultScanDepth='6';LargeFileMB='x';LargestFiles='9';LowFreeSpaceGB='10';LowFreeWarningGB='10';LogWarningGB='1.25';CacheWarningGB='1001';GrowthWarningGB='1';GrowthWarningPercent='100';SnapshotsRetained='4';ReportsRetainedPerKind='0'}
    $badKeys=@($bad.Errors|ForEach-Object Key|Sort-Object) -join ','
    Assert ($badKeys -eq 'CacheWarningGB,DefaultMinimumSizeMB,DefaultScanDepth,LargeFileMB,LargestFiles,LogWarningGB,LowFreeWarningGB,SnapshotsRetained') "Validation rejects exactly the out-of-range, non-numeric, over-precise and warning<=critical values ($badKeys)"
    $good=Test-CdsaSettings @{DefaultMinimumSizeMB='1';DefaultScanDepth='5';LargeFileMB='1048576';LargestFiles='500';LowFreeSpaceGB='12.5';LowFreeWarningGB='12.6';LogWarningGB='1';CacheWarningGB='1000';GrowthWarningGB='1';GrowthWarningPercent='10000';SnapshotsRetained='0';ReportsRetainedPerKind='1000'}
    Assert ($good.Valid -and $good.Values.LowFreeSpaceGB -eq 12.5 -and $good.Values.SnapshotsRetained -eq 0) 'Boundary values, one decimal for GB and 0 (keep all) for retention are accepted'
    $sp=Join-Path $root 'S\Settings.json'
    $threw=$false;try{[void](Save-CdsaSettings @{LowFreeSpaceGB='abc'} $sp)}catch{$threw=$true}
    Assert ($threw -and -not [IO.File]::Exists($sp)) 'Invalid settings are never saved'
    $v=New-CdsaDefaultSettings;$v.LargestFiles=70;[void](Save-CdsaSettings $v $sp '9.9.9');$v.LargestFiles=80;[void](Save-CdsaSettings $v $sp '9.9.9')
    $read=Read-CdsaSettings $sp
    Assert ($read.Values.LargestFiles -eq 80 -and [IO.File]::Exists("$sp.previous") -and (([IO.File]::ReadAllText("$sp.previous")|ConvertFrom-Json).LargestFiles -eq 70)) 'Saves are atomic and keep the previous file'
    Assert (@(Get-ChildItem (Split-Path $sp) -Filter '*.new').Count -eq 0) 'No temporary files are left behind'
    Write-Text $sp '{broken';$r=Read-CdsaSettings $sp
    Assert (-not $r.Readable -and $r.Values.LargestFiles -eq 50 -and [IO.File]::ReadAllText($sp) -eq '{broken') 'An unreadable Settings.json gives defaults and is not rewritten by reading'
    [void](Save-CdsaSettings (New-CdsaDefaultSettings) $sp)
    $kept=@(Get-ChildItem (Split-Path $sp) -Filter 'Settings.unreadable-*.json')
    Assert ($kept.Count -eq 1 -and [IO.File]::ReadAllText($kept[0].FullName) -eq '{broken') 'Saving over an unreadable file first keeps it as Settings.unreadable-<time>.json'
    Write-Text $sp '{"Version":"1.5.1","LargeFolderMB":250,"ScanDepth":2,"LargeFileMB":"oops","LogWarningGB":4}'
    $r=Read-CdsaSettings $sp
    Assert ($r.Values.DefaultMinimumSizeMB -eq 250 -and $r.Values.DefaultScanDepth -eq 2 -and $r.Values.LogWarningGB -eq 4 -and $r.Values.LargeFileMB -eq 1024 -and @($r.Issues).Count -eq 1) 'A 1.5.x Settings.json is read through its aliases; an invalid stored value falls back to its default and is reported'

    # ---------------------------------------------------------------- migration fixture (independent specification)
    $legacy=Join-Path $root 'OldApp';$sentinel=Join-Path $root 'Sentinel';Write-Text (Join-Path $sentinel 'secret.txt') 'outside data - must not be copied'
    Write-Text (Join-Path $legacy 'Settings.json') '{"Version":"1.5.1","LargeFolderMB":250,"ScanDepth":4,"LargeFileMB":1024,"LogWarningGB":3,"CacheWarningGB":2,"LowFreeSpaceGB":12,"SnapshotsRetained":60,"IgnoreDirectories":["C:\\System Volume Information"],"MonitoringEnabled":false}'
    Write-Text (Join-Path $legacy 'Maintenance-Settings.json') '{"Version":"1.5.1","TemporaryMinimumAgeDays":30}'
    $historyFiles=[ordered]@{
        'Quiet-Settings.json'='{"Enabled":true,"IntervalHours":4,"LowFreeGB":15,"LogWarningGB":3,"CacheWarningGB":5,"GrowthWarningGB":1,"WatchIds":["UserTemp"],"SnoozeUntilUtc":"","Notifications":true}'
        'Quiet-State.json'='{"Current":null}';'Kept-Items.json'='[{"Id":"keep-me"}]';'Program-Usage.json'='[]';'Installed-Programs.json'='[{"Id":"p1"}]'
        'Removed-Programs.json'='[]';'Uninstall-Context.json'='{"Id":"p1"}';'Maintenance-Audit.jsonl'="{`"Action`":`"a`"}`n";'Maintenance-Audit.previous.jsonl'="{`"Action`":`"old`"}`n"
        'Cleanup-Audit.jsonl'="{`"Event`":`"RunStarted`",`"RunId`":`"r1`"}`n";'Registry-Backups\a.json'='{"Key":"HKCU\\Software\\A"}';'Registry-Backups\b.json'='{"Key":"HKCU\\Software\\B"}'
        'Snapshot-20260101-120000.json'='{"Findings":[]}';'Recycle-Request-abc.json'='{}';'Last-UI-Error.txt'='old error'
    }
    foreach($k in $historyFiles.Keys){Write-Text (Join-Path $legacy "History\$k") $historyFiles[$k]}
    Write-Text (Join-Path $legacy 'History\Companion-Test-1234\Quiet-Settings.json') '{}'
    [void](New-Item -ItemType Junction -Path (Join-Path $legacy 'History\LinkOut') -Value $sentinel)
    Write-Text (Join-Path $legacy 'Reports\Scan-20260101-120000\C-Drive-Space-Report.html') '<html>scan</html>'
    Write-Text (Join-Path $legacy 'Reports\Companion-20260101-120000-000\Result.json') '{}'
    Write-Text (Join-Path $legacy 'Reports\Progress-UI-abc\shot.png') 'png';Write-Text (Join-Path $legacy 'Reports\notes.txt') 'user notes'
    $expectedCopies=@('Maintenance-Settings.json')+@($historyFiles.Keys|ForEach-Object{"History\$_"})+@('Reports\Scan-20260101-120000\C-Drive-Space-Report.html','Reports\Companion-20260101-120000-000\Result.json')
    $expectedSkipped=@('History\Companion-Test-1234','History\LinkOut','Reports\Progress-UI-abc','Reports\notes.txt')
    $sourceBefore=Get-Tree $legacy
    $data=Join-Path $root 'Data'
    $record=Invoke-CdsaMigration -SourceRoot $legacy -DataRoot $data -Automatic -AppVersion '1.6.6-test'
    $run=@($record.Runs)[0]

    $missing=@($expectedCopies|Where-Object{-not [IO.File]::Exists((Join-Path $data $_)) -or (Get-CdsaFileHash (Join-Path $data $_)) -ne (Get-CdsaFileHash (Join-Path $legacy $_))})
    Assert ($missing.Count -eq 0) "Every inventoried item is copied with an identical SHA-256 (missing or different: $($missing -join ', '))"
    Assert ($run.Copied -eq $expectedCopies.Count) "The record counts $($expectedCopies.Count) copied files (recorded $($run.Copied))"
    Assert (-not [IO.Directory]::Exists((Join-Path $data 'History\Companion-Test-1234')) -and -not [IO.Directory]::Exists((Join-Path $data 'Reports\Progress-UI-abc')) -and -not [IO.File]::Exists((Join-Path $data 'Reports\notes.txt'))) 'Self-test leftovers and files that are not app reports are not copied'
    Assert (-not (Test-Path (Join-Path $data 'History\LinkOut')) -and @(Get-ChildItem $data -Recurse -Filter 'secret.txt').Count -eq 0) 'A link inside History is never followed or copied'
    Assert ((@($run.Skipped|ForEach-Object{($_ -split ' \(')[0]}|Sort-Object) -join ',') -eq (($expectedSkipped|Sort-Object) -join ',')) 'Every skipped item is listed in the record'
    Assert ((Get-Tree $legacy) -eq $sourceBefore) 'The earlier app folder is not changed in any way (content, size, timestamps)'
    $backup=$run.Backup
    $backupMissing=@($expectedCopies+'Settings.json'|Where-Object{$_ -notlike 'Reports\*'}|Where-Object{-not [IO.File]::Exists((Join-Path $backup $_)) -or (Get-CdsaFileHash (Join-Path $backup $_)) -ne (Get-CdsaFileHash (Join-Path $legacy $_))})
    Assert ($backup -and $backup.StartsWith((Join-Path $data 'Migration\Backup-')) -and $backupMissing.Count -eq 0) "A verified backup holds the earlier settings and History ($($backupMissing -join ', '))"

    $s=(Read-CdsaSettings (Join-Path $data 'Settings.json')).Values
    Assert ($s.DefaultMinimumSizeMB -eq 250 -and $s.DefaultScanDepth -eq 4) 'Customized scan preferences are carried over (LargeFolderMB, ScanDepth)'
    Assert ($s.LogWarningGB -eq 3 -and $s.CacheWarningGB -eq 5 -and $s.GrowthWarningGB -eq 1) 'Customized shared warnings are carried over when they do not conflict'
    Assert ($s.LowFreeSpaceGB -eq 12 -and $s.LowFreeWarningGB -eq 20) 'The conflicting low-space value uses the first (full-scan) value provisionally'
    $conflict=@($record.Conflicts)
    Assert ($conflict.Count -eq 1 -and $conflict[0].Key -eq 'LowFreeSpaceGB' -and (@($conflict[0].Options|ForEach-Object Value) -join ',') -eq '12,15' -and -not $conflict[0].Resolved) 'The conflict keeps both earlier values for a one-time choice'
    $q=Read-QuietSettings (Join-Path $data 'History')
    Assert ($q.Enabled -eq $true -and $q.IntervalHours -eq 4 -and (@($q.WatchIds) -join ',') -eq 'UserTemp') 'Monitoring configuration (on/off, schedule, watches) is preserved exactly'
    Assert ($q.LowFreeGB -eq 12 -and $q.LogWarningGB -eq 3 -and $q.CacheWarningGB -eq 5) 'Today and monitoring now read the shared warning values'
    $status=Get-CdsaMigrationStatus $data
    Assert ($status.Migrated -and @($status.Pending).Count -eq 1 -and $status.Summary -like '*1 setting(s) need your choice*') 'Migration status reports the pending choice'

    # Idempotence, crash recovery and never-overwrite.
    $dataBefore=Get-Tree $data
    $again=Invoke-CdsaMigration -SourceRoot $legacy -DataRoot $data -Automatic
    Assert (@($again.Runs).Count -eq 1 -and (Get-Tree $data) -eq $dataBefore) 'The automatic migration runs only once'
    Remove-Item (Join-Path $data 'Migration\Migration.json')
    $recovered=Invoke-CdsaMigration -SourceRoot $legacy -DataRoot $data -Automatic
    Assert (@($recovered.Runs)[0].Copied -eq 0 -and @($recovered.Runs)[0].Identical -eq $expectedCopies.Count) 'A migration interrupted before its record is repeated safely (everything already identical)'
    Assert ((Read-CdsaSettings (Join-Path $data 'Settings.json')).Values.LowFreeSpaceGB -eq 12 -and @($recovered.Conflicts).Count -eq 1) 'The repeated migration keeps the provisional value and the open choice'
    Write-Text (Join-Path $data 'History\Kept-Items.json') '[{"Id":"changed-since"}]'
    $manual=Invoke-CdsaMigration -SourceRoot $legacy -DataRoot $data
    Assert ([IO.File]::ReadAllText((Join-Path $data 'History\Kept-Items.json')) -eq '[{"Id":"changed-since"}]' -and (@(@($manual.Runs)[-1].KeptExisting) -contains 'History\Kept-Items.json')) 'An import never overwrites a file already in the data folder and reports it'
    Assert (@($manual.Conflicts|Where-Object{-not $_.Resolved}).Count -eq 1) 'A repeated import does not duplicate the open choice'
    $threw=$false;try{[void](Invoke-CdsaMigration -SourceRoot (Join-Path $data 'History') -DataRoot $data)}catch{$threw=$true}
    Assert $threw 'A source inside the data folder is refused'

    # The one-time choice.
    Resolve-CdsaSettingConflict -Key 'LowFreeSpaceGB' -Value 15 -DataRoot $data
    Assert ((Read-CdsaSettings (Join-Path $data 'Settings.json')).Values.LowFreeSpaceGB -eq 15 -and @((Get-CdsaMigrationStatus $data).Pending).Count -eq 0) 'The chosen value is applied and the choice is closed'
    $threw=$false;try{Resolve-CdsaSettingConflict -Key 'LowFreeSpaceGB' -Value 12 -DataRoot $data}catch{$threw=$true}
    Assert $threw 'A closed choice cannot be applied twice'
    $threw=$false;$record2=Invoke-CdsaMigration -SourceRoot $legacy -DataRoot (Join-Path $root 'Data2') -Automatic
    try{Resolve-CdsaSettingConflict -Key 'LowFreeSpaceGB' -Value 99 -DataRoot (Join-Path $root 'Data2')}catch{$threw=$true}
    Assert $threw 'Only an offered value can be chosen'

    # A malformed earlier Settings.json is kept in the backup and not imported. Its preferences are unknown, so no settings
    # are saved in their place and pruning is held (issue: unreadable settings led to default retention pruning imports).
    $broken=Join-Path $root 'BrokenApp';Write-Text (Join-Path $broken 'Settings.json') '{broken';Write-Text (Join-Path $broken 'History\Kept-Items.json') '[]'
    $b=Invoke-CdsaMigration -SourceRoot $broken -DataRoot (Join-Path $root 'Data3') -Automatic
    $bRun=@($b.Runs)[0]
    Assert ([IO.File]::ReadAllText((Join-Path $bRun.Backup 'Settings.json')) -eq '{broken' -and @($bRun.Notes|Where-Object{$_ -like '*not valid settings data*verified copy is in the migration backup*'}).Count -eq 1) 'A malformed earlier Settings.json is kept as a verified backup, not imported, and reported truthfully'
    Assert (-not [IO.File]::Exists((Join-Path $root 'Data3\Settings.json')) -and [IO.File]::Exists((Join-Path $root 'Data3\Migration\Retention-Hold.json')) -and -not $bRun.Complete) 'No settings are saved in place of unknown preferences; pruning is held and the run is recorded as incomplete'
    # A fresh install (only the shipped defaults) imports nothing customized.
    $fresh=Join-Path $root 'FreshApp';Copy-Item (Join-Path $app 'Settings.json') $fresh -Force -ErrorAction SilentlyContinue;if(-not [IO.File]::Exists($fresh)){[void][IO.Directory]::CreateDirectory($fresh);Copy-Item (Join-Path $app 'Settings.json') (Join-Path $fresh 'Settings.json')}
    $f=Invoke-CdsaMigration -SourceRoot $fresh -DataRoot (Join-Path $root 'Data4') -Automatic
    $fv=(Read-CdsaSettings (Join-Path $root 'Data4\Settings.json')).Values
    Assert (@($f.Conflicts).Count -eq 0 -and $fv.LowFreeSpaceGB -eq 10 -and $fv.LargestFiles -eq 50 -and $fv.DefaultMinimumSizeMB -eq 100) 'The shipped defaults file migrates to plain defaults'

    # Review H1: values from earlier versions outside today's ranges move to the nearest allowed value (earlier versions
    # clamped retention to 5-1000), so an old "keep 2000 snapshots" never becomes the default 60 and prunes history.
    $wide=Join-Path $root 'WideRanges';Write-Text (Join-Path $wide 'Settings.json') '{"Version":"1.5.0","SnapshotsRetained":2000,"ReportsRetainedPerKind":3,"LargestFiles":5}'
    Write-Text (Join-Path $wide 'History\Quiet-Settings.json') '{"Enabled":false,"LowFreeGB":1000}'
    $w=Invoke-CdsaMigration -SourceRoot $wide -DataRoot (Join-Path $root 'Data5') -Automatic
    $wv=(Read-CdsaSettings (Join-Path $root 'Data5\Settings.json')).Values
    Assert ($wv.SnapshotsRetained -eq 1000 -and $wv.ReportsRetainedPerKind -eq 5 -and $wv.LargestFiles -eq 10 -and $wv.LowFreeSpaceGB -eq 999 -and $wv.LowFreeWarningGB -eq 1000) 'Out-of-range earlier values become the nearest allowed value (2000 -> 1000 snapshots, 3 -> 5 reports, 5 -> 10 files, 1000 -> 999 GB critical, warning kept above it)'
    Assert (@(@($w.Runs)[0].Notes|Where-Object{$_ -like '*nearest allowed*'}).Count -eq 4) 'Each adjusted earlier value is reported in the migration record'
    Write-Text (Join-Path $root 'Hand\Settings.json') '{"SnapshotsRetained":5000}';$hand=Read-CdsaSettings (Join-Path $root 'Hand\Settings.json')
    Assert ($hand.Values.SnapshotsRetained -eq 1000 -and @($hand.Issues|Where-Object{$_ -like '*outside the allowed range*'}).Count -eq 1) 'A hand-edited out-of-range value is used as the nearest allowed value and reported'

    # Review H2: a file that cannot be read during migration is recorded as failed; everything else is copied and the
    # record is written, so the app still starts. A later import retries it.
    $lockedApp=Join-Path $root 'LockedApp';Write-Text (Join-Path $lockedApp 'History\Kept-Items.json') '[{"Id":"k"}]';Write-Text (Join-Path $lockedApp 'History\Program-Usage.json') '[1]'
    $lock=[IO.File]::Open((Join-Path $lockedApp 'History\Program-Usage.json'),'Open','Read','None')
    try{$l=Invoke-CdsaMigration -SourceRoot $lockedApp -DataRoot (Join-Path $root 'Data6') -Automatic}finally{$lock.Dispose()}
    $lRun=@($l.Runs)[0]
    Assert ([IO.File]::Exists((Join-Path $root 'Data6\History\Kept-Items.json')) -and (@($lRun.Failed|ForEach-Object Relative) -contains 'History\Program-Usage.json') -and [IO.File]::Exists((Join-Path $root 'Data6\Migration\Migration.json'))) 'A locked file is recorded as failed while the rest is copied and the migration completes'
    Assert ((Get-CdsaMigrationStatus (Join-Path $root 'Data6')).Summary -like '*could not be copied*Program-Usage.json*') 'The migration status names the file that could not be copied'
    $retry=Invoke-CdsaMigration -SourceRoot $lockedApp -DataRoot (Join-Path $root 'Data6')
    Assert ([IO.File]::ReadAllText((Join-Path $root 'Data6\History\Program-Usage.json')) -eq '[1]' -and @(@($retry.Runs)[-1].Failed).Count -eq 0) 'Importing from the same folder later copies the file that was locked'

    # Review M1: choosing a critical value at or above the low (warning) value raises the warning value instead of failing.
    $m1=Join-Path $root 'M1App';Write-Text (Join-Path $m1 'Settings.json') '{"LowFreeSpaceGB":12}';Write-Text (Join-Path $m1 'History\Quiet-Settings.json') '{"LowFreeGB":25}'
    [void](Invoke-CdsaMigration -SourceRoot $m1 -DataRoot (Join-Path $root 'Data7') -Automatic)
    $note=Resolve-CdsaSettingConflict -Key 'LowFreeSpaceGB' -Value 25 -DataRoot (Join-Path $root 'Data7')
    $m1v=(Read-CdsaSettings (Join-Path $root 'Data7\Settings.json')).Values
    Assert ($m1v.LowFreeSpaceGB -eq 25 -and $m1v.LowFreeWarningGB -eq 50 -and $note -like '*raised from 20 to 50*') 'Choosing 25 GB critical over a 20 GB low value raises the low value to 50 GB and says so'

    # A data folder that is the app folder itself (portable layout via CDSA_DATA_ROOT) imports nothing and does not fail.
    $portable=Join-Path $root 'Portable';Write-Text (Join-Path $portable 'History\Kept-Items.json') '[]';$env:CDSA_DATA_ROOT=$portable
    $pp=Initialize-CdsaData -AppDirectory $portable
    Assert ($pp.DataRoot -eq $portable -and [IO.File]::Exists((Join-Path $portable 'Migration\Migration.json')) -and -not [IO.Directory]::Exists((Join-Path $portable 'Migration\Backup-x')) -and @(([IO.File]::ReadAllText((Join-Path $portable 'Migration\Migration.json'))|ConvertFrom-Json).Runs).Count -eq 0) 'A data folder that is the app folder itself starts without importing anything'

    # ---------------------------------------------------------------- every entry point resolves the same data folder
    if($SkipProcessChecks){Write-Output 'SKIPPED: process checks (-SkipProcessChecks)'}else{
        # A scratch copy of the app with no History or Reports, so the one-time migration has nothing of the developer's to import.
        $appCopy=Join-Path $root 'AppCopy';[void][IO.Directory]::CreateDirectory((Join-Path $appCopy 'Modules'))
        foreach($n in @('C-Drive-Space-Analyzer.ps1','Companion-Worker.ps1','Quiet-Monitor.ps1','SafeCleanup-Worker.ps1','Maintenance-Worker.ps1','Version.json','Settings.json','Maintenance-Settings.json')){Copy-Item (Join-Path $app $n) $appCopy}
        Copy-Item (Join-Path $app 'Modules\*.psm1') (Join-Path $appCopy 'Modules')
        $shared=Join-Path $root 'SharedData';$env:CDSA_DATA_ROOT=$shared
        $target=Join-Path $root 'ScanTarget';Write-Text (Join-Path $target 'a\file.bin') ('x'*2048)
        $ps=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $appCopy 'C-Drive-Space-Analyzer.ps1') -NoUI -TargetPaths $target -SkipLargeFiles -MinimumSizeMB 1 *>$null
        Assert ($LASTEXITCODE -eq 0 -and @(Get-ChildItem (Join-Path $shared 'History') -Filter 'Snapshot-*.json').Count -eq 1 -and @(Get-ChildItem (Join-Path $shared 'Reports') -Directory -Filter 'Scan-*').Count -eq 1) 'The CLI engine writes its snapshot and report into the data folder'
        Assert ([IO.File]::Exists((Join-Path $shared 'Migration\Migration.json'))) 'The CLI runs the one-time migration step on first use'
        $out=Join-Path $root 'CompanionOut'
        & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $appCopy 'Companion-Worker.ps1') -Mode QuickCheck -OutputDirectory $out *>$null
        Assert ($LASTEXITCODE -eq 0 -and [IO.File]::Exists((Join-Path $shared 'History\Quiet-State.json'))) 'The companion worker uses the data folder'
        $monitorRoot=Join-Path $root 'MonitorData'
        & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $appCopy 'Quiet-Monitor.ps1') -NoNotification -DataRoot $monitorRoot *>$null
        Assert ($LASTEXITCODE -eq 0 -and [IO.File]::Exists((Join-Path $monitorRoot 'History\Quiet-State.json'))) 'The scheduled monitor uses the data folder named by its task (-DataRoot)'
        # An older monitoring task passes no -DataRoot: the monitor then uses the same per-user data folder as the app.
        $env:CDSA_DATA_ROOT=Join-Path $root 'OldTaskData'
        & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $appCopy 'Quiet-Monitor.ps1') -NoNotification *>$null
        Assert ($LASTEXITCODE -eq 0 -and [IO.File]::Exists((Join-Path $root 'OldTaskData\History\Quiet-State.json'))) 'A monitoring task registered before 1.6.6 (no -DataRoot) uses the per-user data folder'
        # The Safe Cleanup worker, given a folder that is not an approved cleanup location: it refuses (nothing deleted) and
        # writes its audit records into the data folder.
        $env:CDSA_DATA_ROOT=Join-Path $root 'CleanupData';$refused=Join-Path $root 'NotApproved';Write-Text (Join-Path $refused 'keep.txt') 'keep'
        $request=Join-Path $root 'request.json';Write-Text $request ('{"RunId":"refused","Targets":[{"Path":"'+$refused.Replace('\','\\')+'","EstimatedBytes":4,"EstimatedFiles":1}]}')
        & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $appCopy 'SafeCleanup-Worker.ps1') -Mode Clean -RequestFile $request -OutputDirectory (Join-Path $root 'CleanOut') *>$null
        Assert ([IO.File]::Exists((Join-Path $refused 'keep.txt')) -and [IO.File]::Exists((Join-Path $root 'CleanupData\History\Cleanup-Audit.jsonl')) -and -not [IO.Directory]::Exists((Join-Path $appCopy 'History'))) 'The Safe Cleanup worker audits into the data folder (an unapproved folder is refused, nothing deleted)'
        # The maintenance worker (read-only inventory of installed programs) writes its inventory into the data folder.
        $env:CDSA_DATA_ROOT=Join-Path $root 'MaintenanceData'
        & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $appCopy 'Maintenance-Worker.ps1') -OutputDirectory (Join-Path $root 'MaintOut') *>$null
        Assert ($LASTEXITCODE -eq 0 -and [IO.File]::Exists((Join-Path $root 'MaintenanceData\History\Installed-Programs.json')) -and -not [IO.Directory]::Exists((Join-Path $appCopy 'History'))) 'The maintenance worker writes its inventory into the data folder'
        $companionSource=[IO.File]::ReadAllText((Join-Path $app 'Modules\StorageCompanion.psm1'))
        Assert ($companionSource -match '-Scheduled -DataRoot') 'Scheduled monitoring tasks are registered with their data folder'
    }
    Write-Output "$script:checks data-folder/settings/migration checks passed. Fixture: $root"
}finally{$env:CDSA_DATA_ROOT=$savedRoot;$env:LOCALAPPDATA=$savedLocal}
