#requires -Version 5.1
# Regression test for issue "migration with an unreadable legacy Settings.json persists default retention and start-up
# prunes imported history" (1.6.6). Drives the real start-up orchestration (Invoke-StartupDataMaintenance, used by the
# dashboard) and a real CLI scan process (which prunes after each scan), against disposable fixtures only.
# Expected outcomes are stated here from the scenario, never derived from the code under test:
#   - earlier settings say "keep everything" (SnapshotsRetained=0, ReportsRetainedPerKind=0);
#   - 61 snapshots and 31 report folders cross the default limits (60 and 30), so any default-based pruning shows up.
param([Parameter(Mandatory)][string]$TestDirectory)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$app=Split-Path $PSScriptRoot -Parent
$testRoot=[IO.Path]::GetFullPath($TestDirectory);if($testRoot.TrimEnd('\').Length -le 3){throw 'TestDirectory must not be a drive root.'}
$root=Join-Path $testRoot ([guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($root)
$script:checks=0;function Assert([bool]$Condition,[string]$Name){if(-not $Condition){throw "FAILED: $Name"};$script:checks++}
$savedRoot=$env:CDSA_DATA_ROOT
$ps=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$snapshotNames=@(0..60|ForEach-Object{'Snapshot-'+([datetime]'2026-01-01').AddMinutes($_).ToString('yyyyMMdd-HHmmss')+'.json'})
$reportNames=@(0..30|ForEach-Object{'Scan-'+([datetime]'2026-02-01').AddMinutes($_).ToString('yyyyMMdd-HHmmss')})
function New-LegacyApp([string]$Path,[string]$SettingsText){
    # A copy of the app as an earlier install would have it: program files beside History, Reports and Settings.json.
    [void][IO.Directory]::CreateDirectory((Join-Path $Path 'Modules'))
    foreach($n in @('C-Drive-Space-Analyzer.ps1','Version.json')){Copy-Item (Join-Path $app $n) $Path}
    Copy-Item (Join-Path $app 'Modules\*.psm1') (Join-Path $Path 'Modules')
    [IO.File]::WriteAllText((Join-Path $Path 'Settings.json'),$SettingsText)
    $h=Join-Path $Path 'History';[void][IO.Directory]::CreateDirectory($h)
    foreach($n in $snapshotNames){[IO.File]::WriteAllText((Join-Path $h $n),'{"Findings":[]}')}
    [IO.File]::WriteAllText((Join-Path $h 'Kept-Items.json'),'[{"Id":"keep"}]')
    foreach($n in $reportNames){$d=Join-Path $Path "Reports\$n";[void][IO.Directory]::CreateDirectory($d);[IO.File]::WriteAllText((Join-Path $d 'C-Drive-Space-Report.txt'),'r')}
}
function Get-Tree([string]$Path){
    $sha=[Security.Cryptography.SHA256]::Create()
    try{return ((@(Get-ChildItem -LiteralPath $Path -Recurse -File|Sort-Object FullName|ForEach-Object{"$($_.FullName.Substring($Path.Length))|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)|$([BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($_.FullName))))"})) -join "`n")}finally{$sha.Dispose()}
}
function Get-Survivors([string]$Data){
    [pscustomobject]@{
        Snapshots=@($snapshotNames|Where-Object{[IO.File]::Exists((Join-Path $Data "History\$_"))}).Count
        Reports=@($reportNames|Where-Object{[IO.Directory]::Exists((Join-Path $Data "Reports\$_"))}).Count
    }
}
function Invoke-Startup([string]$AppPath){
    # The dashboard's start-up orchestration, run in a fresh process exactly as the app would load it.
    $script:startupOutput=& $ps -NoProfile -ExecutionPolicy Bypass -Command "`$ErrorActionPreference='Stop'; . '$AppPath\C-Drive-Space-Analyzer.ps1' -LibraryMode; `$p=Invoke-StartupDataMaintenance -AppDirectory '$AppPath'; if(`$p.RetentionError){Write-Output ('RETENTION-ERROR '+`$p.RetentionError)}; if(`$p.PSObject.Properties['MigrationError'] -and `$p.MigrationError){Write-Output ('MIGRATION-ERROR '+`$p.MigrationError)}; Write-Output 'STARTUP-OK'" 2>&1|Out-String
    return ($script:startupOutput -match 'STARTUP-OK')
}
function Invoke-CliScan([string]$AppPath,[string]$Target){
    & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $AppPath 'C-Drive-Space-Analyzer.ps1') -NoUI -TargetPaths $Target -SkipLargeFiles -MinimumSizeMB 1 *>$null
    return $LASTEXITCODE
}
$target=Join-Path $root 'ScanTarget';[void][IO.Directory]::CreateDirectory($target);[IO.File]::WriteAllText((Join-Path $target 'f.bin'),('x'*4096))
try{
    # ------------------------------------------------ 1. Locked "keep everything" settings during the first start
    $legacy=Join-Path $root 'EarlierApp';New-LegacyApp $legacy '{"Version":"1.5.1","SnapshotsRetained":0,"ReportsRetainedPerKind":0}'
    $data=Join-Path $root 'Data';$env:CDSA_DATA_ROOT=$data
    $legacyBefore=Get-Tree $legacy
    $lock=[IO.File]::Open((Join-Path $legacy 'Settings.json'),'Open','Read','None')
    try{
        Assert (Invoke-Startup $legacy) "Start-up completes while the earlier Settings.json is locked ($($script:startupOutput.Trim()))"
        $s=Get-Survivors $data
        Assert ($s.Snapshots -eq 61 -and $s.Reports -eq 31) "Start-up keeps every imported snapshot and report folder while the earlier retention preference is unknown (snapshots $($s.Snapshots)/61, reports $($s.Reports)/31)"
        Assert ([IO.File]::ReadAllText((Join-Path $data 'History\Kept-Items.json')) -eq '[{"Id":"keep"}]') 'Other earlier data is imported'
        $settingsPath=Join-Path $data 'Settings.json'
        $persistedDefaults=$false;if([IO.File]::Exists($settingsPath)){$v=[IO.File]::ReadAllText($settingsPath)|ConvertFrom-Json;$persistedDefaults=($v.PSObject.Properties['SnapshotsRetained'] -and $v.SnapshotsRetained -eq 60)}
        Assert (-not $persistedDefaults) 'Default retention is not saved as if the earlier preference had been recovered'
        $recordText=[IO.File]::ReadAllText((Join-Path $data 'Migration\Migration.json'))
        $backupHasSettings=@(Get-ChildItem (Join-Path $data 'Migration') -Recurse -Filter 'Settings.json' -ErrorAction SilentlyContinue).Count -gt 0
        Assert ($backupHasSettings -or $recordText -notmatch 'kept in the backup') 'The record never claims the settings file is in the backup when no backup copy of it exists'
        $status=(& $ps -NoProfile -Command "Import-Module '$legacy\Modules\AppData.psm1'; (Get-CdsaMigrationStatus).Summary")|Out-String
        Assert ($status -match 'Settings\.json' -and $status -match '(?i)paused|incomplete|could not') "The migration status explains that the earlier settings could not be read ($($status.Trim()))"
        Assert ((Invoke-CliScan $legacy $target) -eq 0) 'A CLI scan still runs while the earlier settings are unreadable'
        $s=Get-Survivors $data
        Assert ($s.Snapshots -eq 61 -and $s.Reports -eq 31) "The CLI scan's own pruning also keeps every imported snapshot and report (snapshots $($s.Snapshots)/61, reports $($s.Reports)/31)"
    }finally{$lock.Dispose()}
    Assert ((Get-Tree $legacy) -eq $legacyBefore) 'The earlier app folder is unchanged'

    # ------------------------------------------------ 2. Unlocked: restart recovers the real preference
    Assert (Invoke-Startup $legacy) "Restart completes after the file is unlocked ($($script:startupOutput.Trim()))"
    $v=[IO.File]::ReadAllText((Join-Path $data 'Settings.json'))|ConvertFrom-Json
    Assert ($v.SnapshotsRetained -eq 0 -and $v.ReportsRetainedPerKind -eq 0) "After the retry the recovered preference is 'keep everything' (snapshots $($v.SnapshotsRetained), reports $($v.ReportsRetainedPerKind))"
    $s=Get-Survivors $data
    Assert ($s.Snapshots -eq 61 -and $s.Reports -eq 31) 'No imported snapshot or report disappeared during recovery'
    $status=(& $ps -NoProfile -Command "Import-Module '$legacy\Modules\AppData.psm1'; (Get-CdsaMigrationStatus).Summary")|Out-String
    Assert ($status -notmatch '(?i)paused') "The status no longer reports a paused or incomplete migration ($($status.Trim()))"

    # ------------------------------------------------ 3. Later runs are safe and repeatable
    Assert ((Invoke-CliScan $legacy $target) -eq 0) 'A later CLI scan runs'
    $snapCount=@(Get-ChildItem (Join-Path $data 'History') -Filter 'Snapshot-*.json').Count;$reportCount=@(Get-ChildItem (Join-Path $data 'Reports') -Directory -Filter 'Scan-*').Count
    Assert ($snapCount -eq 63 -and $reportCount -eq 33) "With 'keep everything' every snapshot and report stays (61+2 scans: $snapCount snapshots, 31+2: $reportCount reports)"
    $stateBefore=(Get-Tree (Join-Path $data 'History'))+(Get-Tree (Join-Path $data 'Reports'))
    Assert ((Invoke-Startup $legacy) -and (Invoke-Startup $legacy)) 'Two more starts complete'
    Assert (((Get-Tree (Join-Path $data 'History'))+(Get-Tree (Join-Path $data 'Reports'))) -eq $stateBefore) 'Repeated starts change nothing in History or Reports'
    Assert ((Get-Tree $legacy) -eq $legacyBefore) 'The earlier app folder is still unchanged'

    # ------------------------------------------------ 4. Malformed earlier settings: data kept until the owner decides
    $broken=Join-Path $root 'BrokenApp';New-LegacyApp $broken '{"SnapshotsRetained":0, broken'
    $data2=Join-Path $root 'Data2';$env:CDSA_DATA_ROOT=$data2
    Assert (Invoke-Startup $broken) 'Start-up completes with a malformed earlier Settings.json'
    $s=Get-Survivors $data2
    Assert ($s.Snapshots -eq 61 -and $s.Reports -eq 31) "A malformed earlier settings file never leads to pruning of imported data (snapshots $($s.Snapshots)/61, reports $($s.Reports)/31)"
    $backupSettings=@(Get-ChildItem (Join-Path $data2 'Migration') -Recurse -Filter 'Settings.json' -ErrorAction SilentlyContinue)
    Assert ($backupSettings.Count -eq 1 -and [IO.File]::ReadAllText($backupSettings[0].FullName) -eq '{"SnapshotsRetained":0, broken') 'The malformed file is kept as a verified backup copy (it could be read, only not parsed)'
    Assert ((Invoke-Startup $broken)) 'A second start completes'
    Assert ((Get-Survivors $data2).Snapshots -eq 61) 'Data is still kept on the next start'
    $mrec=[IO.File]::ReadAllText((Join-Path $data2 'Migration\Migration.json'))|ConvertFrom-Json
    Assert (@($mrec.Runs).Count -eq 1 -and @(Get-ChildItem (Join-Path $data2 'Migration') -Directory -Filter 'Backup-*').Count -eq 1) "Repeated starts with a malformed file add no migration runs or backup folders (runs $(@($mrec.Runs).Count)/1)"
    # The owner confirms values on the Settings page (an explicit save): that decision governs from then on.
    & $ps -NoProfile -Command "Import-Module '$broken\Modules\AppData.psm1'; `$v=New-CdsaDefaultSettings; [void](Save-CdsaSettings `$v -ReleaseRetentionHold)" *>$null
    Assert (Invoke-Startup $broken) 'Start-up completes after the owner saved settings'
    $s=Get-Survivors $data2
    Assert ($s.Snapshots -eq 60 -and $s.Reports -eq 30) "After the owner explicitly saves the default limits, start-up applies them (snapshots $($s.Snapshots)/60, reports $($s.Reports)/30)"

    # ------------------------------------------------ 5. Existing data folder: its own readable settings govern, nothing is overwritten
    $locked2=Join-Path $root 'LockedAgain';New-LegacyApp $locked2 '{"SnapshotsRetained":0,"ReportsRetainedPerKind":0}'
    $data3=Join-Path $root 'Data3';$env:CDSA_DATA_ROOT=$data3;[void][IO.Directory]::CreateDirectory((Join-Path $data3 'History'))
    [IO.File]::WriteAllText((Join-Path $data3 'Settings.json'),'{"SchemaVersion":2,"SnapshotsRetained":0,"ReportsRetainedPerKind":0,"LargestFiles":77}')
    [IO.File]::WriteAllText((Join-Path $data3 'History\Kept-Items.json'),'[{"Id":"already-here"}]')
    $existingBefore=(Get-FileHash (Join-Path $data3 'Settings.json')).Hash
    $lock=[IO.File]::Open((Join-Path $locked2 'Settings.json'),'Open','Read','None')
    try{Assert (Invoke-Startup $locked2) 'Start-up completes into a data folder that already has settings'}finally{$lock.Dispose()}
    Assert ((Get-FileHash (Join-Path $data3 'Settings.json')).Hash -eq $existingBefore) 'The existing Settings.json in the data folder is not overwritten'
    Assert ([IO.File]::ReadAllText((Join-Path $data3 'History\Kept-Items.json')) -eq '[{"Id":"already-here"}]') 'An existing file in the data folder is not overwritten'
    $s=Get-Survivors $data3
    Assert ($s.Snapshots -eq 61 -and $s.Reports -eq 31) 'The existing keep-everything settings govern: every imported snapshot and report stays'

    # ------------------------------------------------ 6. Only the owner's Save or a real read of the earlier file ends the pause
    $held=Join-Path $root 'HeldApp';New-LegacyApp $held '{"SnapshotsRetained":0,"ReportsRetainedPerKind":0}'
    $data4=Join-Path $root 'Data4';$env:CDSA_DATA_ROOT=$data4;$hold4=Join-Path $data4 'Migration\Retention-Hold.json'
    $lock=[IO.File]::Open((Join-Path $held 'Settings.json'),'Open','Read','None')
    try{
        Assert ((Invoke-Startup $held) -and (Invoke-Startup $held) -and (Invoke-Startup $held)) 'Three starts complete while the earlier Settings.json stays locked'
        $rec=[IO.File]::ReadAllText((Join-Path $data4 'Migration\Migration.json'))|ConvertFrom-Json
        Assert (@($rec.Runs).Count -le 2) "Repeated locked starts do not grow the migration record (runs $(@($rec.Runs).Count), expected at most 2)"
        Assert (@(Get-ChildItem (Join-Path $data4 'Migration') -Directory -Filter 'Backup-*').Count -le 1) 'Repeated locked starts add no backup folders'
        $status=(& $ps -NoProfile -Command "Import-Module '$held\Modules\AppData.psm1'; (Get-CdsaMigrationStatus).Summary")|Out-String
        Assert ($status -notmatch '(?i)verified backup copy of that Settings|backup copy was made, but') "The status makes no backup claim for a file that was never copied ($($status.Trim()))"
        # Reset defaults and a conflict choice save settings without ending the pause (they call Save-CdsaSettings without -ReleaseRetentionHold).
        & $ps -NoProfile -Command "Import-Module '$held\Modules\AppData.psm1'; [void](Save-CdsaSettings (New-CdsaDefaultSettings))" *>$null
        Assert ([IO.File]::Exists($hold4)) 'Reset defaults (or a conflict choice) does not end the pause'
        Assert (Invoke-Startup $held) 'Start-up completes after Reset'
        $s=Get-Survivors $data4;Assert ($s.Snapshots -eq 61 -and $s.Reports -eq 31) "After Reset during the pause, nothing is pruned (snapshots $($s.Snapshots)/61, reports $($s.Reports)/31)"
        # Import from a different earlier folder while paused: its settings are not applied and the pause stays on the first folder.
        $other=Join-Path $root 'OtherApp';[void][IO.Directory]::CreateDirectory((Join-Path $other 'History'));[IO.File]::WriteAllText((Join-Path $other 'Settings.json'),'{"LargestFiles":40}')
        & $ps -NoProfile -Command "Import-Module '$held\Modules\AppData.psm1'; [void](Invoke-CdsaMigration -SourceRoot '$other')" *>$null
        $h=[IO.File]::ReadAllText($hold4)|ConvertFrom-Json
        Assert ($h.Source -ieq $held) "Importing another folder keeps the pause on the first folder (hold source $($h.Source))"
        Assert (Invoke-Startup $held) 'Start-up completes after importing another folder'
        $s=Get-Survivors $data4;Assert ($s.Snapshots -eq 61 -and $s.Reports -eq 31) "Importing another folder during the pause prunes nothing (snapshots $($s.Snapshots)/61, reports $($s.Reports)/31)"
    }finally{$lock.Dispose()}
    # The earlier Settings.json disappears (the old folder was cleaned up): Retry must not invent a preference.
    [IO.File]::Delete((Join-Path $held 'Settings.json'))
    & $ps -NoProfile -Command "Import-Module '$held\Modules\AppData.psm1'; [void](Invoke-CdsaMigration -SourceRoot '$held' -SettingsRetry)" *>$null
    Assert ([IO.File]::Exists($hold4)) 'A retry with the earlier Settings.json gone keeps the pause'
    Assert (Invoke-Startup $held) 'Start-up completes with the earlier Settings.json gone'
    $s=Get-Survivors $data4;Assert ($s.Snapshots -eq 61 -and $s.Reports -eq 31) "With the earlier Settings.json gone nothing is pruned (snapshots $($s.Snapshots)/61, reports $($s.Reports)/31)"
    # A damaged hold file still pauses pruning and is still explained (no StrictMode failure).
    [IO.File]::WriteAllText($hold4,'{"State":"Unreadable"}')
    $status=(& $ps -NoProfile -Command "Import-Module '$held\Modules\AppData.psm1'; `$st=Get-CdsaMigrationStatus; if(`$st.Hold){'HOLD '+`$st.Summary}else{'NOHOLD'}" 2>&1)|Out-String
    Assert ($status -match '^HOLD .*paused') "A hold file without its details is still reported ($($status.Trim()))"
    [IO.File]::WriteAllText($hold4,'not json')
    Assert (Invoke-Startup $held) "Start-up completes with a damaged hold file ($($script:startupOutput.Trim()))"
    $s=Get-Survivors $data4;Assert ($s.Snapshots -eq 61 -and $s.Reports -eq 31) 'A damaged hold file still pauses pruning'

    # ------------------------------------------------ 7. The data folder's own Settings.json cannot be read: no pruning with defaults
    $data5=Join-Path $root 'Data5';$env:CDSA_DATA_ROOT=$data5
    foreach($n in $snapshotNames){$f=Join-Path $data5 "History\$n";[void][IO.Directory]::CreateDirectory((Split-Path $f));[IO.File]::WriteAllText($f,'{"Findings":[]}')}
    foreach($n in $reportNames){[void][IO.Directory]::CreateDirectory((Join-Path $data5 "Reports\$n"))}
    [IO.File]::WriteAllText((Join-Path $data5 'Settings.json'),'{"SchemaVersion":2,"SnapshotsRetained":0,"ReportsRetainedPerKind":0}')
    [void][IO.Directory]::CreateDirectory((Join-Path $data5 'Migration'));[IO.File]::WriteAllText((Join-Path $data5 'Migration\Migration.json'),'{"SchemaVersion":1,"Runs":[],"Conflicts":[]}')
    $lock=[IO.File]::Open((Join-Path $data5 'Settings.json'),'Open','Read','None')
    try{Assert (Invoke-Startup $held) 'Start-up completes while the data folder Settings.json is locked'}finally{$lock.Dispose()}
    $s=Get-Survivors $data5;Assert ($s.Snapshots -eq 61 -and $s.Reports -eq 31) "A locked data-folder Settings.json does not lead to pruning with defaults (snapshots $($s.Snapshots)/61, reports $($s.Reports)/31)"
    [IO.File]::WriteAllText((Join-Path $data5 'Settings.json'),'{"SnapshotsRetained":0, broken')
    Assert (Invoke-Startup $held) 'Start-up completes with a damaged data-folder Settings.json'
    $s=Get-Survivors $data5;Assert ($s.Snapshots -eq 61 -and $s.Reports -eq 31) "A damaged data-folder Settings.json does not lead to pruning with defaults (snapshots $($s.Snapshots)/61, reports $($s.Reports)/31)"

    Write-Output "$script:checks migration/retention checks passed. Fixture: $root"
}finally{$env:CDSA_DATA_ROOT=$savedRoot}
