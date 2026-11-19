#requires -Version 5.1
<#
 C Drive Space Analyzer - read-only Windows 11 storage investigation.
 No cleanup action is performed by this script.
#>
[CmdletBinding()]
param(
    [switch]$NoUI,
    [string[]]$TargetPaths,
    [ValidateRange(1,8)][int]$Depth = 3,
    [ValidateRange(1,102400)][int]$MinimumSizeMB = 100,
    [ValidateRange(1,102400)][int]$LogAlertGB = 1,
    [string]$OutputDirectory,
    [switch]$SkipLargeFiles,
    [switch]$FullDriveTree,
    [switch]$LibraryMode,
    [string]$ProgressFile
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Modules\ProgramMaintenance.psm1')
Import-Module (Join-Path $PSScriptRoot 'Modules\CleanupPolicy.psm1')
Import-Module (Join-Path $PSScriptRoot 'Modules\HistoryRetention.psm1')
Import-Module (Join-Path $PSScriptRoot 'Modules\SafeCleanup.psm1')
Import-Module (Join-Path $PSScriptRoot 'Modules\ScanInventory.psm1')
Import-Module (Join-Path $PSScriptRoot 'Modules\AppData.psm1')
$script:ApprovedRootSet=$null;$script:Inventory=$null;$script:ScanProgress=$null;$script:ScanPercent=0;$script:FallbackRoots=$null

function Format-Size([Int64]$Bytes) {
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    return ('{0:N0} KB' -f ($Bytes / 1KB))
}

function ConvertTo-HtmlText([object]$Value) {
    return [Net.WebUtility]::HtmlEncode([string]$Value)
}

function Get-FolderStats {
    param([Parameter(Mandatory)][string]$Path)
    $bytes = [Int64]0; $files = 0; $denied = 0
    if (-not [IO.Directory]::Exists($Path)) { return [pscustomobject]@{ Bytes=0; Files=0; Denied=0; Exists=$false } }
    $stack = [Collections.Generic.Stack[string]]::new(); $stack.Push($Path)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        try {
            foreach ($file in [IO.Directory]::EnumerateFiles($dir)) {
                try { $bytes += ([IO.FileInfo]$file).Length; $files++ } catch { $denied++ }
            }
            foreach ($child in [IO.Directory]::EnumerateDirectories($dir)) {
                try {
                    $attr = [IO.File]::GetAttributes($child)
                    if (($attr -band [IO.FileAttributes]::ReparsePoint) -eq 0) { $stack.Push($child) }
                } catch { $denied++ }
            }
        } catch { $denied++ }
    }
    [pscustomobject]@{ Bytes=$bytes; Files=$files; Denied=$denied; Exists=$true }
}

function Get-Classification {
    param([string]$Path, [Int64]$Bytes, [Int64]$LogAlertBytes)
    $p = $Path.ToLowerInvariant()
    $safe = @('\temp\','\tmp\','\cache\','\caches\','\code cache\','\gpu cache\','\shadercache\','\npm-cache\','\pip\cache\','\nuget\packages\','\onedrive\logs\','\google\drivefs\logs\','\crashdumps\')
    $review = @('\logs\','\onedrive\','\google\drivefs\','\packages\','\appdata\local\microsoft\','\docker\','\gradle\','\m2\','\vscode\','\.codex\')
    $protected = @('c:\windows','c:\program files','c:\program files (x86)','c:\programdata','system volume information','$recycle.bin','winsxs','driverstore')
    if ([bool]($protected | Where-Object { $p.StartsWith($_) -or $p.Contains($_) })) { return @('Do not touch manually','Windows/application-managed files. Use Windows Storage, Disk Cleanup, or the owning app only.','System or installed application data') }
    if (Test-ScanApprovedRoot $Path) { return @('Safe to clean','Close the related app first; clear through the app or Windows settings where available.','Recognized cache, temporary data, or logs') }
    if ([bool]($safe | Where-Object { $p.Contains($_) -or $p.EndsWith($_.TrimEnd('\')) })) { return @('Review first','May contain application state or unsynchronized work. Use the owning application to review and clean.','Application cache or state - review') }
    if ([bool]($review | Where-Object { $p.Contains($_) -or $p.EndsWith($_.TrimEnd('\')) })) { return @('Review first','Inspect contents and application ownership before removing. Prefer the application cleanup/reset option.','Application data, developer data, or logs') }
    return @('Review first','Inspect before removing; this may contain personal or application data.','Large folder')
}

function Test-ScanApprovedRoot {
    # Same answer as Test-ApprovedCleanupRoot (Modules\CleanupPolicy.psm1), which stays the only authority.
    # During a scan, a path whose normalized form is not one of the approved root strings cannot be approved, so the
    # full check (including its link check) runs only for exact candidates. The set is built once per scan.
    param([string]$Path)
    if($null -eq $script:ApprovedRootSet){return (Test-ApprovedCleanupRoot $Path)}
    try{$full=Get-LocalPath $Path}catch{return $false}
    if(-not $script:ApprovedRootSet.Contains($full)){return $false}
    return (Test-ApprovedCleanupRoot $Path)
}

function Test-KnownSafeCleanupPath {
    param([string]$Path)
    return (Test-ApprovedCleanupRoot $Path)
}

function Get-CleanupPreview {
    param([string]$Path)
    $s=Get-FolderStats $Path
    return [pscustomobject]@{Path=$Path;Bytes=[int64]$s.Bytes;Size=(Format-Size $s.Bytes);Files=$s.Files;AccessIssues=$s.Denied}
}

function Clear-KnownSafeFolder {
    # Cleans one approved location in-process. All validation and deletion live in Modules\SafeCleanup.psm1
    # (shared with the background worker). Returns RemovedBytes/Failed plus the detailed result.
    param([string]$Path)
    return (Invoke-SafeCleanupLocation -Path $Path)
}

function Add-Finding {
    param([string]$Path,[Int64]$Bytes,[string]$Source,[string]$Why,[Int64]$LogAlertBytes)
    if ($Bytes -lt ($MinimumSizeMB * 1MB)) { return }
    $c = Get-Classification $Path $Bytes $LogAlertBytes
    $script:Findings.Add([pscustomobject]@{
        Path=$Path; Bytes=$Bytes; Size=(Format-Size $Bytes); PercentOfC=[Math]::Round(($Bytes / [Math]::Max(1,[int64]$script:Drive.Size)) * 100,2)
        Source=$Source; Category=$c[2]; Safety=$c[0]; Recommendation=$c[1]; Reason=$Why
    }) | Out-Null
}

function Get-AnalyzerSettings {
    # Effective shared settings (Modules\AppData.psm1 is the one authority). Default file: the per-user data folder.
    # Missing or invalid keys use defaults in memory; the file is never written here (an unreadable file is kept as is).
    param([string]$SettingsPath)
    if(-not $SettingsPath){$SettingsPath=(Get-CdsaPaths).Settings}
    $state=Read-CdsaSettings $SettingsPath
    foreach($issue in $state.Issues){Write-Warning $issue}
    $values=$state.Values
    $appVersion=(Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'Version.json')|ConvertFrom-Json).Version
    $values|Add-Member -NotePropertyName Version -NotePropertyValue $appVersion -Force
    return $values
}

function New-ScanInventoryFor {
    # Scan-scoped inventory (Modules\ScanInventory.psm1): one walk per in-scope area, discarded when the scan ends.
    param([int64]$LargeFileMinimumBytes,[int]$LargeFileLimit,[string[]]$LargeFileRootKeys=@())
    return [CdsaScanInventory]::new($LargeFileMinimumBytes,[Math]::Max(1,$LargeFileLimit),[string[]]@($LargeFileRootKeys))
}

function Get-LargeFileRoots {
    # Large files are searched only in the given roots. Drive roots, or folders reached without a link, qualify.
    param([string[]]$Roots)
    $out=[Collections.Generic.List[object]]::new()
    foreach($root in @($Roots)){if($root -and [IO.Directory]::Exists($root) -and ($root -match '^[A-Za-z]:\\?$' -or (Test-NoReparseAncestor $root))){$key=ConvertTo-ScanKey $root;if($key){$out.Add([pscustomobject]@{Path=$root;Key=$key;Order=$out.Count})}}}
    return @($out)
}

function Get-LargeFiles {
    # Largest individual files under the roots (reparse files excluded, links never followed). Uses the same
    # single-pass inventory as Invoke-Analysis; kept as a standalone entry point for callers and tests.
    param([int64]$MinimumBytes,[int]$Limit,[scriptblock]$Progress,[string[]]$Roots=@('C:\'))
    # $rootCover, not $roots: PowerShell names ignore case, and $roots would overwrite the typed $Roots parameter.
    $rootCover=@(Get-ScanRootCover @(Get-LargeFileRoots $Roots));if(-not $rootCover.Count){return @()}
    $inventory=New-ScanInventoryFor $MinimumBytes $Limit @($rootCover|ForEach-Object Key)
    foreach($root in $rootCover){[void]$inventory.AddRoot($root.Path,$root.Key,$true)}
    Invoke-ScanInventoryWalk $inventory $Progress 90 95;$inventory.Finish()
    return @($inventory.LargeFiles()|ForEach-Object{ConvertTo-LargeFileRow $_ ${function:Format-Size}})
}

function Get-PreviousSnapshot {
    param([string]$HistoryDirectory=((Get-CdsaPaths).History))
    if(-not [IO.Directory]::Exists($HistoryDirectory)){return $null}
    # Snapshot names embed a sortable timestamp; skip unreadable files and fall back to older ones.
    foreach($file in @(Get-ChildItem -LiteralPath $HistoryDirectory -Filter 'Snapshot-*.json' -File|Where-Object Name -match '^Snapshot-\d{8}-\d{6}\.json$'|Sort-Object Name -Descending)){
        try{return Get-Content -Raw -LiteralPath $file.FullName|ConvertFrom-Json}catch{}
    }
    return $null
}

function Save-HistorySnapshot {
    param([object[]]$Rows,[string]$HistoryDirectory=((Get-CdsaPaths).History),[int]$Keep=60)
    if($null -eq $Rows){$Rows=@()}
    $historyPath=$HistoryDirectory; New-Item -ItemType Directory -Force -Path $historyPath | Out-Null
    [int64]$recoverable=0; foreach($row in $Rows){if($row.Safety -eq 'Safe to clean'){$recoverable += [int64]$row.Bytes}}
    $snapshot=[pscustomobject]@{ Version=(Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'Version.json')|ConvertFrom-Json).Version; ScannedAt=(Get-Date).ToString('o'); Drive=@{Capacity=$script:Drive.Size;Used=($script:Drive.Size-$script:Drive.FreeSpace);Free=$script:Drive.FreeSpace}; Findings=@($Rows|Select-Object Path,Bytes,Safety,Source,Category); Recoverable=$recoverable; Anomalies=@($script:Anomalies) }
    $file=Join-Path $historyPath ('Snapshot-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'.json'); $snapshot|ConvertTo-Json -Depth 7|Set-Content -LiteralPath $file -Encoding UTF8
    [void](Remove-ExpiredSnapshots -HistoryDirectory $historyPath -Keep $Keep)
    return $file
}

function Get-GrowthAnomalies {
    param([object[]]$Rows,$Previous,[int64]$GrowthBytes,[int]$GrowthPercent)
    if($null -eq $Rows){$Rows=@()}
    $out=[Collections.Generic.List[object]]::new()
    foreach($row in $Rows){
        if($row.Path -match '(?i)(logs?|cache|temp|crashdumps)'){
            if($row.Path -match '(?i)onedrive.*logs' -and $row.Bytes -ge $script:Settings.LogWarningGB*1GB){$out.Add([pscustomobject]@{Severity='CRITICAL';Path=$row.Path;Current=$row.Bytes;Previous=$null;Growth=$null;Reason='Possible runaway OneDrive log growth';Recommendation='Review OneDrive health; use supported repair/reset guidance, then clean recognized inactive diagnostics.'})|Out-Null}
            elseif($row.Path -match '(?i)logs?' -and $row.Bytes -ge $script:Settings.LogWarningGB*1GB){$out.Add([pscustomobject]@{Severity='HIGH';Path=$row.Path;Current=$row.Bytes;Previous=$null;Growth=$null;Reason='Log directory exceeds configured threshold';Recommendation=$row.Recommendation})|Out-Null}
            elseif($row.Path -match '(?i)(cache|temp)' -and $row.Bytes -ge $script:Settings.CacheWarningGB*1GB){$out.Add([pscustomobject]@{Severity='WARNING';Path=$row.Path;Current=$row.Bytes;Previous=$null;Growth=$null;Reason='Cache or temporary data exceeds configured threshold';Recommendation=$row.Recommendation})|Out-Null}
        }
        if($Previous -and $Previous.PSObject.Properties['Findings'] -and $Previous.Findings){$old=$Previous.Findings|Where-Object Path -eq $row.Path|Select-Object -First 1;if($old){$growth=[int64]$row.Bytes-[int64]$old.Bytes;$pct=$(if([int64]$old.Bytes -gt 0){[math]::Round($growth/[int64]$old.Bytes*100,1)}else{0});if($growth -ge $GrowthBytes -or $pct -ge $GrowthPercent){$severity=$(if($growth -ge 5GB){'CRITICAL'}elseif($growth -ge 1GB){'HIGH'}else{'WARNING'});$out.Add([pscustomobject]@{Severity=$severity;Path=$row.Path;Current=$row.Bytes;Previous=[int64]$old.Bytes;Growth=$growth;GrowthPercent=$pct;Reason='Abnormal growth since previous scan';Recommendation='Review recent changes and the owning application before cleanup.'})|Out-Null}}}
    }
    return @($out)
}

function Invoke-StartupDataMaintenance {
    # The dashboard's start-up data steps, in order: data folder and one-time migration (Initialize-CdsaData), then
    # pruning of the app's own old report folders and snapshots under the saved retention settings. Returns the paths,
    # with RetentionError when pruning failed (the UI logs it). Shared so tests run the same orchestration as start-up.
    param([Parameter(Mandatory)][string]$AppDirectory,[string]$AppVersion='',[switch]$NoMigration)
    $paths=Initialize-CdsaData -AppDirectory $AppDirectory -AppVersion $AppVersion -NoMigration:$NoMigration
    $retentionError=$null
    try{$retentionSettings=Get-AnalyzerSettings;[void](Remove-ExpiredReportFolders -ReportsDirectory $paths.Reports -KeepPerKind (Get-RetentionCount $retentionSettings.ReportsRetainedPerKind 30));[void](Remove-ExpiredSnapshots -HistoryDirectory $paths.History -Keep (Get-RetentionCount $retentionSettings.SnapshotsRetained 60))}catch{$retentionError=$_.Exception.Message}
    $paths|Add-Member -NotePropertyName RetentionError -NotePropertyValue $retentionError -Force
    return $paths
}

function Send-ScanProgress {
    # Percentages never go backwards and stay below 100: only the dashboard shows 100%, after verified completion.
    param([int]$Percent,[string]$Message)
    $script:ScanPercent=[Math]::Max($script:ScanPercent,[Math]::Min(98,$Percent))
    if($script:ScanProgress){$script:ScanProgress.Invoke($script:ScanPercent,$Message)}
}

function Get-ScanMeasure {
    # Size of one folder from the scan inventory; walks it on its own only if no walked area contains it
    # (for example when an ancestor is a link, which the walk never follows), as the previous engine would have.
    param([string]$Path)
    $key=ConvertTo-ScanKey $Path;if(-not $key -or -not [IO.Directory]::Exists($Path)){return $null}
    $node=$script:Inventory.Find($key)
    if($node -lt 0){
        # Reopen first: roots can be added only to an unfinished inventory. Large files are never searched here,
        # because this area was reached only through a link.
        $script:Inventory.Reopen();[void]$script:Inventory.AddRoot($Path,$key,$false)
        Invoke-ScanInventoryWalk $script:Inventory ${function:Send-ScanProgress} $script:ScanPercent 88;$script:Inventory.Finish();$node=$script:Inventory.Find($key)
        $script:FallbackRoots.Add([pscustomobject]@{Path=$Path;Key=$key;Order=$script:FallbackRoots.Count})
    }
    return $node
}

function Invoke-Analysis {
    # The scan-scoped inventory is always released, also when the scan fails (the legacy window runs in-process).
    param([scriptblock]$Progress)
    try{return (Invoke-AnalysisCore $Progress)}finally{$script:Inventory=$null;$script:ApprovedRootSet=$null}
}

function Invoke-AnalysisCore {
    param([scriptblock]$Progress)
    $script:ScanProgress=$Progress;$script:ScanPercent=0
    $script:ApprovedRootSet=[Collections.Generic.HashSet[string]]::new([string[]]@(Get-ApprovedCleanupRoots|ForEach-Object{$_.TrimEnd('\')}),[StringComparer]::OrdinalIgnoreCase)
    $script:FallbackRoots=[Collections.Generic.List[object]]::new()
    $script:Settings=Get-AnalyzerSettings
    $script:Findings = [Collections.Generic.List[object]]::new()
    $script:Anomalies = @()
    $script:AccessIssues = 0
    Send-ScanProgress 3 'Reading C: drive capacity...'
    try { $script:Drive = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'" } catch {
        # Restricted environments can deny CIM. DriveInfo is a local read-only fallback.
        try {$driveInfo=[IO.DriveInfo]'C:\';$script:Drive=[pscustomobject]@{Size=[int64]$driveInfo.TotalSize;FreeSpace=[int64]$driveInfo.AvailableFreeSpace}}
        catch {$psDrive=Get-PSDrive -Name C;$script:Drive=[pscustomobject]@{Size=([int64]$psDrive.Used+[int64]$psDrive.Free);FreeSpace=[int64]$psDrive.Free}}
    }
    $logAlertBytes = [Int64]$LogAlertGB * 1GB
    $minimumBytes=[int64]$MinimumSizeMB*1MB
    $rootPaths = @($TargetPaths)
    if (-not $TargetPaths) { $rootPaths = @('C:\Users','C:\Program Files','C:\Program Files (x86)','C:\ProgramData','C:\Windows','C:\$Recycle.Bin') }
    $known = @(
        @{P="$env:USERPROFILE\AppData\Local"; S='Local AppData'; R='User app data and caches'},
        @{P="$env:USERPROFILE\AppData\Roaming"; S='Roaming AppData'; R='User application settings/data'},
        @{P="$env:USERPROFILE\AppData\Local\Microsoft"; S='Microsoft app data'; R='Microsoft apps, OneDrive and system app data'},
        @{P="$env:USERPROFILE\AppData\Local\Microsoft\OneDrive\logs"; S='OneDrive logs'; R='OneDrive diagnostic and sync logs'},
        @{P="$env:LOCALAPPDATA\Google\DriveFS\Logs"; S='Google Drive logs'; R='Google Drive diagnostic logs'},
        @{P="$env:LOCALAPPDATA\Temp"; S='User temporary files'; R='Temporary data'},
        @{P="$env:LOCALAPPDATA\Packages"; S='Microsoft Store packages'; R='Store app data'},
        @{P="$env:LOCALAPPDATA\pip\Cache"; S='pip cache'; R='Python package download cache'},
        @{P="$env:APPDATA\npm-cache"; S='npm cache'; R='Node package download cache'},
        @{P="$env:USERPROFILE\.nuget\packages"; S='NuGet packages'; R='.NET package cache'},
        @{P="$env:USERPROFILE\.vscode"; S='VS Code'; R='Editor extensions and data'},
        @{P="$env:APPDATA\Code"; S='VS Code data'; R='VS Code user data/cache'},
        @{P="$env:USERPROFILE\.codex"; S='Codex data'; R='Codex settings, caches and work data'},
        @{P="$env:USERPROFILE\.cache"; S='Developer cache'; R='Tool and language caches'},
        @{P="$env:USERPROFILE\.gradle"; S='Gradle cache'; R='Java/Android build cache'},
        @{P="$env:USERPROFILE\.m2"; S='Maven cache'; R='Java package cache'},
        @{P="$env:LOCALAPPDATA\CrashDumps"; S='Crash dumps'; R='Application crash-dump files'},
        @{P='C:\Windows\Temp'; S='Windows temporary files'; R='Windows temporary data'},
        @{P='C:\Windows\SoftwareDistribution\Download'; S='Windows Update cache'; R='Windows Update download cache'},
        @{P='C:\Windows\WinSxS'; S='Windows component store (WinSxS)'; R='System-managed component store'},
        @{P='C:\Windows\Installer'; S='Windows Installer cache'; R='System-managed installer cache'},
        @{P='C:\Windows\MEMORY.DMP'; S='Windows memory dump'; R='System crash dump file'},
        @{P='C:\Windows.old'; S='Previous Windows installation'; R='Previous Windows installation'}
    )
    if($TargetPaths){$known=@($known|Where-Object { $targetMatch=$false;foreach($target in $TargetPaths){if($_.P.StartsWith($target,[StringComparison]::OrdinalIgnoreCase)-or $target.StartsWith($_.P,[StringComparison]::OrdinalIgnoreCase)){$targetMatch=$true;break}};$targetMatch })}
    $deepRoots = @($TargetPaths)
    if (-not $TargetPaths) { $deepRoots = @("$env:USERPROFILE\AppData\Local","$env:USERPROFILE\AppData\Roaming","$env:USERPROFILE\AppData\Local\Microsoft") }
    $fullTree=($FullDriveTree -and -not $TargetPaths)

    # Scope: every area this scan reports on. A scoped scan searches large files only inside its target paths.
    $largeRoots=if($SkipLargeFiles){@()}elseif($TargetPaths){@(Get-LargeFileRoots $TargetPaths)}else{@(Get-LargeFileRoots @('C:\'))}
    $measured=[Collections.Generic.List[object]]::new()
    foreach($path in @($rootPaths)+@($known|ForEach-Object{$_.P})+@($deepRoots)){if($path -and [IO.Directory]::Exists($path)){$key=ConvertTo-ScanKey $path;if($key){$measured.Add([pscustomobject]@{Path=$path;Key=$key;Order=$measured.Count})}}}
    $scope=[Collections.Generic.List[object]]::new();foreach($item in @($measured)+@($largeRoots)){$scope.Add([pscustomobject]@{Path=$item.Path;Key=$item.Key;Order=$scope.Count})}
    if($fullTree){$scope.Add([pscustomobject]@{Path='C:\';Key='C:\';Order=$scope.Count})}
    $walkRoots=@(Get-ScanRootCover @($scope))
    $largeKeys=@($largeRoots|ForEach-Object Key)
    $script:Inventory=New-ScanInventoryFor ([int64]$script:Settings.LargeFileMB*1MB) ([int]$script:Settings.LargestFiles) $largeKeys
    foreach($root in $walkRoots){$inLarge=[bool]@($largeKeys|Where-Object{Test-ScanKeyWithin $root.Key $_}).Count;[void]$script:Inventory.AddRoot($root.Path,$root.Key,$inLarge)}
    # Percent by measured bytes against used space only when the scan covers (most of) C:; otherwise by folder count.
    $expected=if(-not $TargetPaths){[int64]$script:Drive.Size-[int64]$script:Drive.FreeSpace}else{0}
    Send-ScanProgress 5 "Measuring $(@($walkRoots).Count) area(s) in one pass..."
    Invoke-ScanInventoryWalk $script:Inventory ${function:Send-ScanProgress} 5 88 $expected
    $script:Inventory.Finish()

    Send-ScanProgress 89 'Deriving folder findings from the measured inventory...'
    if($fullTree){
        $driveNode=$script:Inventory.Find('C:\')
        foreach($node in @($script:Inventory.FoldersAtLeast($driveNode,$minimumBytes))){Add-Finding $script:Inventory.DisplayPath($node) $script:Inventory.TotalBytes($node) 'Exhaustive C: folder tree' 'Measured in one full accessible-drive traversal' $logAlertBytes}
    }
    foreach ($path in $rootPaths) {
        $node=Get-ScanMeasure $path;$bytes=if($null -ne $node){$script:Inventory.TotalBytes($node)}else{[int64]0}
        Add-Finding $path $bytes 'C: top-level area' 'Whole-area measurement' $logAlertBytes
    }
    foreach ($entry in $known) {
        if ([IO.Directory]::Exists($entry.P)) { $node=Get-ScanMeasure $entry.P; if($null -ne $node){Add-Finding $entry.P $script:Inventory.TotalBytes($node) $entry.S $entry.R $logAlertBytes} }
        elseif ([IO.File]::Exists($entry.P)) { try { Add-Finding $entry.P ([IO.FileInfo]$entry.P).Length $entry.S $entry.R $logAlertBytes } catch {} }
    }
    # Drill-down: the 12 largest child folders of each parent, repeated for each level, read from the inventory.
    $level = @($deepRoots | Where-Object { [IO.Directory]::Exists($_) })
    for ($d=1; $d -le $Depth; $d++) {
        if (!$level) { break }
        Send-ScanProgress (89 + [Math]::Floor(5*$d/$Depth)) "Drilling into large folders (level $d of $Depth) ..."
        $next = @()
        foreach ($parent in $level) {
            $parentNode=Get-ScanMeasure $parent;if($null -eq $parentNode){continue}
            # The 12 largest child folders (links excluded); equal sizes keep directory-listing order.
            foreach ($childNode in @($script:Inventory.LargestChildren($parentNode,12))) {
                $childPath=[IO.Path]::Combine($parent,$script:Inventory.Name($childNode));$childBytes=$script:Inventory.TotalBytes($childNode)
                Add-Finding $childPath $childBytes 'Recursive largest folder' "Level $d under selected profile area" $logAlertBytes
                if ($childBytes -ge $minimumBytes) { $next += $childPath }
            }
        }
        $level = $next | Select-Object -Unique
    }
    # Each inaccessible folder inside a measured area is counted once, however many reported areas contain it.
    # Areas reached only through a link were walked as their own roots (Get-ScanMeasure); they are separate trees, so
    # their issues are added unless that same root is already in the measured cover.
    $cover=@(Get-ScanRootCover @($measured))
    foreach($area in $cover){$node=$script:Inventory.Find($area.Key);if($node -ge 0){$script:AccessIssues += $script:Inventory.SubtreeIssues($node)}}
    foreach($area in @(Get-ScanRootCover @($script:FallbackRoots))){if(@($cover|Where-Object{$_.Key -ieq $area.Key}).Count -eq 0){$node=$script:Inventory.Find($area.Key);if($node -ge 0){$script:AccessIssues += $script:Inventory.SubtreeIssues($node)}}}
    if($SkipLargeFiles){$script:LargeFiles=@()}else{Send-ScanProgress 95 'Selecting the largest individual files...';$script:LargeFiles=@($script:Inventory.LargeFiles()|ForEach-Object{ConvertTo-LargeFileRow $_ ${function:Format-Size}})}
    Write-ScanStatistics $walkRoots
    $script:Inventory=$null;$script:ApprovedRootSet=$null
    $unique = @($script:Findings | Sort-Object Path -Unique | Sort-Object Bytes -Descending)
    # Compare against the newest existing snapshot, then write exactly one snapshot (with anomalies) for this scan.
    $previous=Get-PreviousSnapshot
    $script:Anomalies=@(Get-GrowthAnomalies $unique $previous ([int64]$script:Settings.GrowthWarningGB*1GB) ([int]$script:Settings.GrowthWarningPercent))
    [void](Save-HistorySnapshot $unique -Keep (Get-RetentionCount $script:Settings.SnapshotsRetained 60))
    Send-ScanProgress 98 'Writing reports...'
    return @($unique)
}

function Write-ScanStatistics {
    # Test-only: when CDSA_SCAN_STATS_FILE is set (benchmarks and fixture tests), record how much the walk read,
    # so tests can prove each folder was listed once. Never set by the application.
    param([object[]]$WalkRoots)
    $file=$env:CDSA_SCAN_STATS_FILE;if(-not $file){return}
    $stats=[pscustomobject]@{WalkRoots=@($WalkRoots).Count;Folders=$script:Inventory.Count;FoldersListed=$script:Inventory.FoldersListed;FilesSeen=$script:Inventory.FilesSeen;BytesSeen=$script:Inventory.BytesSeen;AccessIssues=$script:AccessIssues;InventoryEstimatedBytes=$script:Inventory.EstimatedBytes}
    try{[IO.File]::WriteAllText($file,($stats|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))}catch{}
}

function Write-Reports {
    param([object[]]$Rows,[string]$Folder,[string]$ReportsRoot=((Get-CdsaPaths).Reports))
    if($null -eq $Rows){$Rows=@()}
    if (-not $Folder) { $Folder = Join-Path $ReportsRoot ('Scan-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) }
    New-Item -ItemType Directory -Force -Path $Folder | Out-Null
    $summary = [ordered]@{ 'Scan time'=(Get-Date); 'C: capacity'=(Format-Size $script:Drive.Size); 'C: used'=(Format-Size ($script:Drive.Size-$script:Drive.FreeSpace)); 'C: free'=(Format-Size $script:Drive.FreeSpace); 'Access issues skipped'=$script:AccessIssues }
    [int64]$recoverable = 0; foreach($row in $Rows){if($row.Safety -eq 'Safe to clean'){$recoverable += [int64]$row.Bytes}}
    $txt = "C DRIVE SPACE ANALYZER`r`nREAD-ONLY REPORT`r`n`r`n" + (($summary.GetEnumerator() | ForEach-Object { '{0}: {1}' -f $_.Key,$_.Value }) -join "`r`n")
    $txt += "`r`n`r`nTOP SPACE CONSUMERS`r`n" + (($Rows | Select-Object -First 20 | ForEach-Object { '{0} | {1} of C: | {2} | {3}' -f $_.Size, ($_.PercentOfC.ToString('N2')+'%'), $_.Path, $_.Safety }) -join "`r`n")
    $why=if($script:Anomalies.Count){$script:Anomalies|Sort-Object @{e={@('CRITICAL','HIGH','WARNING','NOTICE','INFO').IndexOf($_.Severity)}}|Select-Object -First 1}else{$Rows|Select-Object -First 1}
    if($null -eq $why){$why=[pscustomobject]@{Reason='No folder met the reporting threshold in this scope.';Path='N/A';Size='N/A';Severity='INFO'}}
    $whyCurrent = if($why.PSObject.Properties['Current']) { Format-Size $why.Current } else { $why.Size }
    $whySeverity = if($why.PSObject.Properties['Severity']) { $why.Severity } else { 'NOTICE' }
    $txt += "`r`n`r`nWHY IS C: FULL?`r`nPrimary lead: $($why.Reason)`r`nPath: $($why.Path)`r`nCurrent size: $whyCurrent`r`nSeverity: $whySeverity"
    $txt += "`r`n`r`nLIKELY RECOVERABLE SPACE: $(Format-Size $recoverable) (Safe to clean findings only)`r`n`r`nRECOMMENDED NEXT ACTIONS`r`n" + (($Rows | Where-Object Safety -eq 'Safe to clean' | Select-Object -First 12 | ForEach-Object { "- $($_.Path): $($_.Recommendation)" }) -join "`r`n")
    if($script:Anomalies.Count){$txt+="`r`n`r`nANOMALIES`r`n"+(($script:Anomalies|ForEach-Object{"[$($_.Severity)] $($_.Reason) | $($_.Path) | Current: $(Format-Size $_.Current)"})-join"`r`n")}
    $txt | Set-Content -LiteralPath (Join-Path $Folder 'C-Drive-Space-Report.txt') -Encoding UTF8
    # Bytes is appended (1.6.1) so the dashboard can rank and total exactly; earlier columns keep their order.
    $Rows | Select-Object Size,PercentOfC,Safety,Source,Category,Path,Recommendation,Reason,Bytes | Export-Csv -NoTypeInformation -Encoding UTF8 -LiteralPath (Join-Path $Folder 'C-Drive-Space-Report.csv')
    # Scan-Summary.json (SchemaVersion 1): coverage and the options this scan used, read by the Today results card.
    $scanSummary=[pscustomobject]@{SchemaVersion=1;Completed=(Get-Date).ToString('o');Findings=@($Rows).Count;AccessIssues=[int64]$script:AccessIssues;Scoped=[bool]$TargetPaths;Depth=$Depth;MinimumSizeMB=$MinimumSizeMB;FullDriveTree=[bool]$FullDriveTree;CapacityBytes=[int64]$script:Drive.Size;FreeBytes=[int64]$script:Drive.FreeSpace}
    [IO.File]::WriteAllText((Join-Path $Folder 'Scan-Summary.json'),($scanSummary|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
    $style = '<style>body{font-family:Segoe UI;margin:32px;color:#172033}h1{color:#0b5cab}table{border-collapse:collapse;width:100%}th{background:#0b5cab;color:white}td,th{padding:8px;border:1px solid #dbe2ea;text-align:left}tr:nth-child(even){background:#f5f8fb}.safe{color:#16713b;font-weight:600}.review{color:#9a5b00;font-weight:600}.dont{color:#a12020;font-weight:600}</style>'
    $lead=if($script:Anomalies.Count){$script:Anomalies|Select-Object -First 1}else{$Rows|Select-Object -First 1}
    if($null -eq $lead){$lead=[pscustomobject]@{Reason='No folder met the reporting threshold in this scope.';Path='N/A';Severity='INFO'}}
    $leadSeverity=if($lead.PSObject.Properties['Severity']){$lead.Severity}else{'NOTICE'}
    # Values interpolated into hand-built HTML must be encoded; ConvertTo-Html only encodes table cells.
    $whyHtml="<h2>Why is C: full?</h2><p><b>Primary lead:</b> $(ConvertTo-HtmlText $lead.Reason)<br><b>Path:</b> $(ConvertTo-HtmlText $lead.Path)<br><b>Severity:</b> $(ConvertTo-HtmlText $leadSeverity)</p>"
    $anomalyHtml=if($script:Anomalies.Count){'<h2>Storage anomalies</h2>'+($script:Anomalies|Select-Object Severity,Reason,Path,@{n='Current size';e={Format-Size $_.Current}},@{n='Growth';e={if($_.Growth){Format-Size $_.Growth}else{'N/A'}}},Recommendation|ConvertTo-Html -Fragment)}else{'<h2>Storage anomalies</h2><p>No configured anomaly threshold was exceeded in the measured locations.</p>'}
    $filesHtml='<h2>Largest individual files</h2>'+($script:LargeFiles|Select-Object -First 50 Name,Size,Extension,LastModified,LikelyOwner,Classification,Path,Recommendation|ConvertTo-Html -Fragment)
    $head = '<h1>C Drive Space Analyzer</h1><p><b>Read-only report.</b> No files were deleted.</p>' + (($summary.GetEnumerator() | ForEach-Object { "<p><b>$(ConvertTo-HtmlText $_.Key):</b> $(ConvertTo-HtmlText $_.Value)</p>" }) -join '') + "<h2>Likely Recoverable Space: $(Format-Size $recoverable)</h2>"+$whyHtml+$anomalyHtml+$filesHtml+'<h2>Folder findings</h2>'
    $table = $Rows | Select-Object -First 1000 | Select-Object Size,PercentOfC,Safety,Source,Category,Path,Recommendation,Reason | ConvertTo-Html -Fragment
    ConvertTo-Html -Title 'C Drive Space Report' -Head $style -Body ($head + $table) | Set-Content -LiteralPath (Join-Path $Folder 'C-Drive-Space-Report.html') -Encoding UTF8
    # Retention never touches the folder just written; it only matches this app's timestamped report folders.
    $keepReports=if((Get-Variable -Name Settings -Scope Script -ErrorAction SilentlyContinue) -and $script:Settings){Get-RetentionCount $script:Settings.ReportsRetainedPerKind 30}else{30}
    try{[void](Remove-ExpiredReportFolders -ReportsDirectory $ReportsRoot -KeepPerKind $keepReports -Exclude @($Folder))}catch{Write-Warning "Report retention skipped: $($_.Exception.Message)"}
    return $Folder
}

function Start-UI {
    Add-Type -AssemblyName System.Windows.Forms; Add-Type -AssemblyName System.Drawing
    $form = New-Object Windows.Forms.Form; $form.Text='C Drive Space Analyzer'; $form.Size=New-Object Drawing.Size(1040,700); $form.StartPosition='CenterScreen'; $form.Font=New-Object Drawing.Font('Segoe UI',9)
    $title=New-Object Windows.Forms.Label; $title.Text='C Drive Space Analyzer'; $title.Font=New-Object Drawing.Font('Segoe UI',18,[Drawing.FontStyle]::Bold); $title.AutoSize=$true; $title.Location=New-Object Drawing.Point(20,16); $form.Controls.Add($title)
    $note=New-Object Windows.Forms.Label; $note.Text='Read-only scan: analyzes C: and reports space consumers. Nothing is deleted.'; $note.AutoSize=$true; $note.Location=New-Object Drawing.Point(22,55); $form.Controls.Add($note)
    $advanced=New-Object Windows.Forms.CheckBox; $advanced.Text='Advanced: scan these folders (semicolon-separated)'; $advanced.AutoSize=$true; $advanced.Location=New-Object Drawing.Point(22,88); $form.Controls.Add($advanced)
    $fullTree=New-Object Windows.Forms.CheckBox; $fullTree.Text='Exhaustive full C: folder tree (slower)'; $fullTree.AutoSize=$true; $fullTree.Location=New-Object Drawing.Point(440,88); $form.Controls.Add($fullTree)
    $paths=New-Object Windows.Forms.TextBox; $paths.Location=New-Object Drawing.Point(22,112); $paths.Size=New-Object Drawing.Size(760,24); $paths.Enabled=$false; $form.Controls.Add($paths)
    $depthLabel=New-Object Windows.Forms.Label; $depthLabel.Text='Drill-down depth:'; $depthLabel.AutoSize=$true; $depthLabel.Location=New-Object Drawing.Point(805,92); $form.Controls.Add($depthLabel)
    $depthBox=New-Object Windows.Forms.NumericUpDown; $depthBox.Minimum=1;$depthBox.Maximum=6;$depthBox.Value=$Depth;$depthBox.Location=New-Object Drawing.Point(805,112);$form.Controls.Add($depthBox)
    $bar=New-Object Windows.Forms.ProgressBar; $bar.Location=New-Object Drawing.Point(22,150);$bar.Size=New-Object Drawing.Size(980,22);$form.Controls.Add($bar)
    $status=New-Object Windows.Forms.Label; $status.Text='Ready.';$status.AutoSize=$true;$status.Location=New-Object Drawing.Point(22,180);$form.Controls.Add($status)
    $grid=New-Object Windows.Forms.DataGridView; $grid.Location=New-Object Drawing.Point(22,208);$grid.Size=New-Object Drawing.Size(980,390);$grid.AutoSizeColumnsMode='Fill';$grid.ReadOnly=$true;$grid.AllowUserToAddRows=$false;$grid.SelectionMode='FullRowSelect';$grid.MultiSelect=$true;$form.Controls.Add($grid)
    $run=New-Object Windows.Forms.Button;$run.Text='Start analysis';$run.Location=New-Object Drawing.Point(22,615);$run.Size=New-Object Drawing.Size(135,34);$form.Controls.Add($run)
    $open=New-Object Windows.Forms.Button;$open.Text='Open report folder';$open.Location=New-Object Drawing.Point(170,615);$open.Size=New-Object Drawing.Size(145,34);$open.Enabled=$false;$form.Controls.Add($open)
    $clean=New-Object Windows.Forms.Button;$clean.Text='Clean selected safe item';$clean.Location=New-Object Drawing.Point(330,615);$clean.Size=New-Object Drawing.Size(175,34);$clean.Enabled=$false;$form.Controls.Add($clean)
    $cleanupNote=New-Object Windows.Forms.Label;$cleanupNote.Text='Cleanup is optional. Only allow-listed caches, temporary folders, crash dumps, and diagnostic-log folders can be selected.';$cleanupNote.AutoSize=$true;$cleanupNote.Location=New-Object Drawing.Point(520,624);$form.Controls.Add($cleanupNote)
    $advanced.Add_CheckedChanged({ $paths.Enabled=$advanced.Checked })
    $script:ReportFolder=$null
    $run.Add_Click({
        $run.Enabled=$false; $bar.Value=0; $status.Text='Starting...'; $form.Refresh()
        $oldTargets=$script:TargetPaths; $oldDepth=$script:Depth; $script:Depth=[int]$depthBox.Value
        if ($advanced.Checked -and $paths.Text.Trim()) { $script:TargetPaths=$paths.Text -split ';' | ForEach-Object {$_.Trim()} } else {$script:TargetPaths=$null}
        $oldFullTree=$script:FullDriveTree; $script:FullDriveTree=$fullTree.Checked
        try {
            $rows=Invoke-Analysis { param($pct,$message) $bar.Value=[Math]::Min(100,[int]$pct);$status.Text=$message;$form.Refresh() }
            $script:ReportFolder=Write-Reports $rows $null
            # Populate explicitly: PowerShell object arrays do not reliably bind in Windows Forms DataGridView.
            $grid.DataSource=$null;$grid.Columns.Clear();$grid.Rows.Clear()
            foreach($name in @('Size','% of C:','Safety','Cleanup eligible','Source','Category','Path','Recommendation')){[void]$grid.Columns.Add($name,$name)}
            foreach($row in @($rows|Select-Object -First 250)){
                $eligible=($row.Safety -eq 'Safe to clean' -and (Test-KnownSafeCleanupPath $row.Path))
                $idx=$grid.Rows.Add($row.Size,($row.PercentOfC.ToString('N2')+'%'),$row.Safety,($(if($eligible){'Yes'}else{'No'})),$row.Source,$row.Category,$row.Path,$row.Recommendation)
                $grid.Rows[$idx].Tag=$row
                if($eligible){$grid.Rows[$idx].DefaultCellStyle.BackColor=[Drawing.Color]::Honeydew}
            }
            $bar.Value=100;$status.Text="Complete. Reports saved to $script:ReportFolder";$open.Enabled=$true;$clean.Enabled=$true
        } catch { [Windows.Forms.MessageBox]::Show($_.Exception.Message,'Analysis error');$status.Text='Analysis stopped: '+$_.Exception.Message }
        finally {$script:TargetPaths=$oldTargets;$script:Depth=$oldDepth;$script:FullDriveTree=$oldFullTree;$run.Enabled=$true}
    })
    $open.Add_Click({ Start-Process explorer.exe $script:ReportFolder })
    $clean.Add_Click({
        if($grid.SelectedRows.Count -ne 1){[Windows.Forms.MessageBox]::Show('Select exactly one finding to clean.','Safe Cleanup');return}
        $item=$grid.SelectedRows[0].Tag
        if($item.Safety -ne 'Safe to clean' -or -not (Test-KnownSafeCleanupPath $item.Path)){
            [Windows.Forms.MessageBox]::Show('This item is not eligible for Safe Cleanup. System, user-data, unknown, and review-first items cannot be deleted here.','Safe Cleanup');return
        }
        $before=Get-CleanupPreview $item.Path
        $special=if($item.Path -match '(?i)onedrive|google\\drive'){'`r`n`r`nClose the sync client first. Active files may be skipped.'}else{''}
        $message="Clean this recognized safe location?`r`n`r`nCategory: $($item.Category)`r`nPath: $($before.Path)`r`nFiles: $($before.Files)`r`nCurrent size: $($before.Size)`r`n`r`nAction: delete files and empty subfolders inside this location; keep the selected root folder.$special`r`n`r`nThis cannot be undone."
        if([Windows.Forms.MessageBox]::Show($message,'Confirm Safe Cleanup',[Windows.Forms.MessageBoxButtons]::YesNo,[Windows.Forms.MessageBoxIcon]::Warning) -ne [Windows.Forms.DialogResult]::Yes){return}
        try{
            $status.Text='Cleaning selected safe location...';$form.Refresh()
            # Same validated run as the WPF worker: audit records before and after, per-location free space.
            $historyDirectory=(Get-CdsaPaths).History
            # Takes the same one-at-a-time lock as the background worker (refuses if another cleanup is running).
            $run=Invoke-SafeCleanupRun -Targets @([pscustomobject]@{Path=$item.Path;EstimatedBytes=$before.Bytes;EstimatedFiles=$before.Files}) -HistoryDirectory $historyDirectory -Mode 'Legacy single location'
            # This window shows the result now, so the next WPF start must not report it again.
            $runSummary=@(Get-SafeCleanupRunSummaries $historyDirectory|Where-Object RunId -eq $run.RunId)|Select-Object -First 1
            if($runSummary){Complete-SafeCleanupRunReport $historyDirectory $runSummary 'Shown in the legacy window'}
            $location=@($run.Locations)|Select-Object -First 1
            if(-not $location){throw "Cleanup did not run: $(@($run.Rejected|ForEach-Object Reason) -join ' ')"}
            $after=Get-CleanupPreview $item.Path;$driveBefore=[int64]$location.FreeBefore;$driveAfter=[int64]$location.FreeAfter
            $audit=[pscustomobject]@{ActualReclaimed=[int64]$location.FreeSpaceChange}
            $result=[pscustomobject]@{Failed=[int]$location.FailedFiles}
            $item.Bytes=$after.Bytes;$item.Size=$after.Size;$item.PercentOfC=[Math]::Round($after.Bytes/[Math]::Max(1,[int64]$script:Drive.Size)*100,2)
            $selected=$grid.SelectedRows[0];$selected.Cells['Size'].Value=$after.Size;$selected.Cells['% of C:'].Value=($item.PercentOfC.ToString('N2')+'%');$grid.Refresh()
            $status.Text="Cleanup $($location.Outcome.ToLowerInvariant()). Deleted $(Format-Size ([int64]$location.DeletedBytes)); measured free-space change $(Format-Size $audit.ActualReclaimed)"
            [Windows.Forms.MessageBox]::Show("Cleanup $($location.Outcome.ToLowerInvariant()).`r`n`r`nDeleted: $(Format-Size ([int64]$location.DeletedBytes)) in $($location.DeletedFiles) files`r`nC: free before: $(Format-Size $driveBefore)`r`nC: free after: $(Format-Size $driveAfter)`r`nMeasured free-space change: $(Format-Size $audit.ActualReclaimed)`r`nFolder before: $($before.Size) / $($before.Files) files`r`nFolder after: $($after.Size) / $($after.Files) files`r`nFiles that could not be removed: $($result.Failed)",'Safe Cleanup complete')
        }catch{[Windows.Forms.MessageBox]::Show($_.Exception.Message,'Safe Cleanup error')}
    })
    [void]$form.ShowDialog()
}

if ($LibraryMode) {
    return
} elseif ($NoUI) {
    # The CLI uses the same per-user data folder and settings as the dashboard (one-time migration included).
    [void](Initialize-CdsaData -AppDirectory $PSScriptRoot -AppVersion ((Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'Version.json')|ConvertFrom-Json).Version))
    $cliSettings=Get-AnalyzerSettings
    if(-not $PSBoundParameters.ContainsKey('MinimumSizeMB')){$MinimumSizeMB=[int]$cliSettings.DefaultMinimumSizeMB}
    if(-not $PSBoundParameters.ContainsKey('Depth')){$Depth=[int]$cliSettings.DefaultScanDepth}
    $rows=Invoke-Analysis { param($pct,$message)
        if($ProgressFile){
            # GUI scans use a tiny overwrite-only status file. Progress reporting must never stop the analysis.
            try{$json=[pscustomobject]@{Percent=[int]$pct;Message=$message;Updated=(Get-Date).ToString('o');ProcessId=$PID}|ConvertTo-Json -Compress;[IO.File]::WriteAllText($ProgressFile,$json,[Text.UTF8Encoding]::new($false))}catch{}
        } else {
            Write-Progress -Activity 'C Drive Space Analyzer' -Status $message -PercentComplete $pct
        }
    }
    $folder=Write-Reports $rows $OutputDirectory
    Write-Host "Completed. Reports: $folder" -ForegroundColor Green
} else {
    # The legacy window uses the same per-user data folder (one-time migration first, so earlier audits are not shadowed).
    [void](Initialize-CdsaData -AppDirectory $PSScriptRoot -AppVersion ((Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'Version.json')|ConvertFrom-Json).Version))
    Start-UI
}
