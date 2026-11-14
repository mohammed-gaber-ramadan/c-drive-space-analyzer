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

function Get-ChildFolderSizes {
    param([string]$Path)
    $items = @()
    try {
        foreach ($child in [IO.Directory]::EnumerateDirectories($Path)) {
            try {
                if (([IO.File]::GetAttributes($child) -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                $s = Get-FolderStats $child
                $items += [pscustomobject]@{ Path=$child; Bytes=[Int64]$s.Bytes; Files=$s.Files; AccessIssues=$s.Denied }
            } catch { }
        }
    } catch { }
    return @($items | Sort-Object Bytes -Descending)
}

function Get-Classification {
    param([string]$Path, [Int64]$Bytes, [Int64]$LogAlertBytes)
    $p = $Path.ToLowerInvariant()
    $safe = @('\temp\','\tmp\','\cache\','\caches\','\code cache\','\gpu cache\','\shadercache\','\npm-cache\','\pip\cache\','\nuget\packages\','\onedrive\logs\','\google\drivefs\logs\','\crashdumps\')
    $review = @('\logs\','\onedrive\','\google\drivefs\','\packages\','\appdata\local\microsoft\','\docker\','\gradle\','\m2\','\vscode\','\.codex\')
    $protected = @('c:\windows','c:\program files','c:\program files (x86)','c:\programdata','system volume information','$recycle.bin','winsxs','driverstore')
    if ([bool]($protected | Where-Object { $p.StartsWith($_) -or $p.Contains($_) })) { return @('Do not touch manually','Windows/application-managed files. Use Windows Storage, Disk Cleanup, or the owning app only.','System or installed application data') }
    if (Test-ApprovedCleanupRoot $Path) { return @('Safe to clean','Close the related app first; clear through the app or Windows settings where available.','Recognized cache, temporary data, or logs') }
    if ([bool]($safe | Where-Object { $p.Contains($_) -or $p.EndsWith($_.TrimEnd('\')) })) { return @('Review first','May contain application state or unsynchronized work. Use the owning application to review and clean.','Application cache or state - review') }
    if ([bool]($review | Where-Object { $p.Contains($_) -or $p.EndsWith($_.TrimEnd('\')) })) { return @('Review first','Inspect contents and application ownership before removing. Prefer the application cleanup/reset option.','Application data, developer data, or logs') }
    return @('Review first','Inspect before removing; this may contain personal or application data.','Large folder')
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
    param([string]$Path)
    if(-not (Test-KnownSafeCleanupPath $Path)){throw 'This location is not an approved safe-cleanup handler.'}
    if(-not [IO.Directory]::Exists($Path)){throw 'The selected folder no longer exists.'}
    # Remove contents, never the selected root. Reparse points are left untouched.
    $files=@();$dirs=@();$stack=[Collections.Generic.Stack[string]]::new();$stack.Push($Path)
    while($stack.Count -gt 0){$dir=$stack.Pop();try{foreach($f in [IO.Directory]::EnumerateFiles($dir)){$files+=,$f};foreach($d in [IO.Directory]::EnumerateDirectories($dir)){try{if((([IO.File]::GetAttributes($d)) -band [IO.FileAttributes]::ReparsePoint)-eq 0){$dirs+=,$d;$stack.Push($d)}}catch{}}}catch{}}
    [int64]$removed=0;$failed=0
    foreach($file in $files){try{if(-not(Test-NoReparseAncestor $file)){$failed++;continue};$length=([IO.FileInfo]$file).Length;[IO.File]::Delete($file);$removed+=$length}catch{$failed++}}
    foreach($dir in ($dirs|Sort-Object Length -Descending)){try{[IO.Directory]::Delete($dir,$false)}catch{}}
    return [pscustomobject]@{RemovedBytes=$removed;Failed=$failed}
}

function Write-CleanupAudit {
    param($Before,$After,$DriveFreeBefore,$DriveFreeAfter,$Result,[string]$HistoryDirectory=(Join-Path $PSScriptRoot 'History'))
    $folder=$HistoryDirectory;New-Item -ItemType Directory -Force -Path $folder|Out-Null
    $record=[pscustomobject]@{When=(Get-Date).ToString('o');Path=$Before.Path;FilesBefore=$Before.Files;SizeBefore=$Before.Bytes;FilesAfter=$After.Files;SizeAfter=$After.Bytes;DriveFreeBefore=$DriveFreeBefore;DriveFreeAfter=$DriveFreeAfter;ActualReclaimed=($DriveFreeAfter-$DriveFreeBefore);DeletedBytes=$Result.RemovedBytes;Failures=$Result.Failed}
    # JSONL: exactly one compressed object per line. Rotate at 5 MB, keeping one previous file.
    $path=Join-Path $folder 'Cleanup-Audit.jsonl'
    if((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).Length -ge 5MB){
        $old=Join-Path $folder 'Cleanup-Audit.previous.jsonl'
        if(Test-Path -LiteralPath $old){[IO.File]::Delete($old)}
        [IO.File]::Move($path,$old)
    }
    [IO.File]::AppendAllText($path,(($record|ConvertTo-Json -Compress)+[Environment]::NewLine),[Text.UTF8Encoding]::new($false))
    return $record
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
    param([string]$SettingsPath=(Join-Path $PSScriptRoot 'Settings.json'))
    $settingsPath = $SettingsPath
    $appVersion=(Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'Version.json')|ConvertFrom-Json).Version
    $defaults = [ordered]@{ Version=$appVersion; LargeFolderMB=100; LargeFileMB=1024; LogWarningGB=1; CacheWarningGB=2; GrowthWarningGB=1; GrowthWarningPercent=100; LowFreeSpaceGB=10; LargestFiles=50; ScanDepth=3; IgnoreDirectories=@('C:\System Volume Information'); MonitoringEnabled=$false; AppLogMaxMB=5; AppLogRetained=5; SnapshotsRetained=60; ReportsRetainedPerKind=30 }
    if (Test-Path -LiteralPath $settingsPath) {
        # Missing keys are filled in memory only. Probe with PSObject.Properties: under StrictMode a bare
        # missing-property read throws, which previously fell through and overwrote the user's file.
        try { $loaded=Get-Content -Raw -LiteralPath $settingsPath | ConvertFrom-Json; foreach($p in $defaults.Keys){if($null -eq $loaded.PSObject.Properties[$p] -or $null -eq $loaded.$p){$loaded | Add-Member -NotePropertyName $p -NotePropertyValue $defaults[$p] -Force}}; return $loaded }
        catch { Write-Warning "Settings.json is unreadable; using defaults without overwriting it. $($_.Exception.Message)"; return [pscustomobject]$defaults }
    }
    $defaults | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $settingsPath -Encoding UTF8
    return [pscustomobject]$defaults
}

function Get-LargeFiles {
    param([int64]$MinimumBytes,[int]$Limit,[scriptblock]$Progress,[string[]]$Roots=@('C:\'))
    # Bounded sorted list prevents keeping every file in memory. Reparse-point directories are never followed.
    $top=[Collections.Generic.List[object]]::new(); $stack=[Collections.Generic.Stack[string]]::new();foreach($root in $Roots){if([IO.Directory]::Exists($root) -and ($root -match '^[A-Za-z]:\\$' -or (Test-NoReparseAncestor $root))){$stack.Push($root)}}; $count=0
    while($stack.Count -gt 0) {
        $dir=$stack.Pop(); $count++
        if(($count % 400) -eq 0){$Progress.Invoke(90,"Finding large individual files ($count folders checked)...")}
        try {
            foreach($file in [IO.Directory]::EnumerateFiles($dir)) { try { $fi=[IO.FileInfo]$file; if($fi.Length -ge $MinimumBytes -and ($fi.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0){ $top.Add([pscustomobject]@{Name=$fi.Name;Path=$fi.FullName;Bytes=[int64]$fi.Length;Size=(Format-Size $fi.Length);Extension=$fi.Extension;LastModified=$fi.LastWriteTime;LikelyOwner=$(if($fi.Extension -in '.iso','.zip','.rar','.7z'){ 'Archive / installer media' }elseif($fi.Extension -in '.vhd','.vhdx'){ 'Virtual machine' }elseif($fi.Extension -in '.dmp'){ 'Crash dump' }elseif($fi.Extension -in '.log','.tmp'){ 'Application or temporary data' }elseif($fi.Extension -in '.msi','.exe'){ 'Installer / executable' }else{'Review file owner'});Classification='Review first';Recommendation='Review the file and its owning application before deletion.'})|Out-Null; if($top.Count -gt ($Limit*3)){$keep=@($top|Sort-Object Bytes -Descending|Select-Object -First $Limit);$top.Clear();foreach($entry in $keep){$top.Add($entry)|Out-Null}} } }catch{} }
            foreach($child in [IO.Directory]::EnumerateDirectories($dir)){try{if((([IO.File]::GetAttributes($child)) -band [IO.FileAttributes]::ReparsePoint)-eq 0){$stack.Push($child)}}catch{}}
        }catch{}
    }
    return @($top|Sort-Object Bytes -Descending|Select-Object -First $Limit)
}

function Get-FullDriveFolderInventory {
    param([int64]$MinimumBytes,[scriptblock]$Progress)
    # Post-order traversal calculates each folder exactly once. Junctions and symbolic links are not followed.
    $totals=@{}; $direct=@{}; $parents=@{}; $stack=[Collections.Generic.Stack[object]]::new(); $stack.Push([pscustomobject]@{Path='C:\';Visited=$false}); $visited=0
    while($stack.Count -gt 0){
        $node=$stack.Pop(); $path=$node.Path
        if(-not $node.Visited){
            $visited++; if(($visited % 300) -eq 0){$Progress.Invoke(55,"Exhaustive C: folder tree: $visited folders discovered...")}
            $stack.Push([pscustomobject]@{Path=$path;Visited=$true}); [int64]$own=0
            try { foreach($file in [IO.Directory]::EnumerateFiles($path)){try{$own += ([IO.FileInfo]$file).Length}catch{}} }catch{}
            $direct[$path]=$own
            try { foreach($child in [IO.Directory]::EnumerateDirectories($path)){try{if((([IO.File]::GetAttributes($child)) -band [IO.FileAttributes]::ReparsePoint)-eq 0){$parents[$child]=$path;$stack.Push([pscustomobject]@{Path=$child;Visited=$false})}}catch{}} }catch{}
        } else {
            [int64]$total=$direct[$path]
            try { foreach($child in [IO.Directory]::EnumerateDirectories($path)){if($totals.ContainsKey($child)){$total += [int64]$totals[$child]}} }catch{}
            $totals[$path]=$total
        }
    }
    return @($totals.GetEnumerator()|Where-Object {$_.Value -ge $MinimumBytes}|ForEach-Object {[pscustomobject]@{Path=$_.Key;Bytes=[int64]$_.Value}}|Sort-Object Bytes -Descending)
}

function Get-PreviousSnapshot {
    param([string]$HistoryDirectory=(Join-Path $PSScriptRoot 'History'))
    if(-not [IO.Directory]::Exists($HistoryDirectory)){return $null}
    # Snapshot names embed a sortable timestamp; skip unreadable files and fall back to older ones.
    foreach($file in @(Get-ChildItem -LiteralPath $HistoryDirectory -Filter 'Snapshot-*.json' -File|Where-Object Name -match '^Snapshot-\d{8}-\d{6}\.json$'|Sort-Object Name -Descending)){
        try{return Get-Content -Raw -LiteralPath $file.FullName|ConvertFrom-Json}catch{}
    }
    return $null
}

function Save-HistorySnapshot {
    param([object[]]$Rows,[string]$HistoryDirectory=(Join-Path $PSScriptRoot 'History'),[int]$Keep=60)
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

function Invoke-Analysis {
    param([scriptblock]$Progress)
    $script:Settings=Get-AnalyzerSettings
    $script:Findings = [Collections.Generic.List[object]]::new()
    $script:Anomalies = @()
    $script:AccessIssues = 0
    try { $script:Drive = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'" } catch {
        # Restricted environments can deny CIM. DriveInfo is a local read-only fallback.
        try {$driveInfo=[IO.DriveInfo]'C:\';$script:Drive=[pscustomobject]@{Size=[int64]$driveInfo.TotalSize;FreeSpace=[int64]$driveInfo.AvailableFreeSpace}}
        catch {$psDrive=Get-PSDrive -Name C;$script:Drive=[pscustomobject]@{Size=([int64]$psDrive.Used+[int64]$psDrive.Free);FreeSpace=[int64]$psDrive.Free}}
    }
    $logAlertBytes = [Int64]$LogAlertGB * 1GB
    if($FullDriveTree -and -not $TargetPaths){
        $Progress.Invoke(5,'Starting exhaustive C: folder-tree analysis...')
        $inventory=Get-FullDriveFolderInventory ([int64]$MinimumSizeMB*1MB) $Progress
        foreach($item in $inventory){Add-Finding $item.Path $item.Bytes 'Exhaustive C: folder tree' 'Measured in one full accessible-drive traversal' $logAlertBytes}
    }
    $Progress.Invoke(3,'Reading C: drive capacity...')
    $rootPaths = @($TargetPaths)
    if (-not $TargetPaths) { $rootPaths = @('C:\Users','C:\Program Files','C:\Program Files (x86)','C:\ProgramData','C:\Windows','C:\$Recycle.Bin') }
    $i=0
    foreach ($path in $rootPaths) {
        $i++; $Progress.Invoke([Math]::Min(30, 5 + 25*$i/$rootPaths.Count),"Scanning $path ...")
        $s = Get-FolderStats $path; $script:AccessIssues += $s.Denied
        Add-Finding $path $s.Bytes 'C: top-level area' 'Whole-area measurement' $logAlertBytes
    }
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
    $n=0
    foreach ($entry in $known) {
        $n++; $Progress.Invoke([Math]::Min(78, 30 + 48*$n/$known.Count),"Inspecting $($entry.S) ...")
        if ([IO.Directory]::Exists($entry.P)) { $s=Get-FolderStats $entry.P; $script:AccessIssues += $s.Denied; Add-Finding $entry.P $s.Bytes $entry.S $entry.R $logAlertBytes }
        elseif ([IO.File]::Exists($entry.P)) { try { Add-Finding $entry.P ([IO.FileInfo]$entry.P).Length $entry.S $entry.R $logAlertBytes } catch {} }
    }
    $deepRoots = @($TargetPaths)
    if (-not $TargetPaths) { $deepRoots = @("$env:USERPROFILE\AppData\Local","$env:USERPROFILE\AppData\Roaming","$env:USERPROFILE\AppData\Local\Microsoft") }
    $level = @($deepRoots | Where-Object { [IO.Directory]::Exists($_) })
    for ($d=1; $d -le $Depth; $d++) {
        if (!$level) { break }
        $Progress.Invoke((78 + [Math]::Floor(16*$d/$Depth)),"Drilling into large folders (level $d of $Depth) ...")
        $next = @()
        foreach ($parent in $level) {
            $children = Get-ChildFolderSizes $parent | Select-Object -First 12
            foreach ($child in $children) {
                $script:AccessIssues += $child.AccessIssues
                Add-Finding $child.Path $child.Bytes 'Recursive largest folder' "Level $d under selected profile area" $logAlertBytes
                if ($child.Bytes -ge ($MinimumSizeMB * 1MB)) { $next += $child.Path }
            }
        }
        $level = $next | Select-Object -Unique
    }
    if($SkipLargeFiles){$script:LargeFiles=@()}else{$Progress.Invoke(87,'Analyzing large individual files...');$script:LargeFiles=Get-LargeFiles ([int64]$script:Settings.LargeFileMB*1MB) ([int]$script:Settings.LargestFiles) $Progress}
    $unique = @($script:Findings | Sort-Object Path -Unique | Sort-Object Bytes -Descending)
    # Compare against the newest existing snapshot, then write exactly one snapshot (with anomalies) for this scan.
    $previous=Get-PreviousSnapshot
    $script:Anomalies=@(Get-GrowthAnomalies $unique $previous ([int64]$script:Settings.GrowthWarningGB*1GB) ([int]$script:Settings.GrowthWarningPercent))
    [void](Save-HistorySnapshot $unique -Keep (Get-RetentionCount $script:Settings.SnapshotsRetained 60))
    $Progress.Invoke(98,'Writing reports...')
    return @($unique)
}

function Write-Reports {
    param([object[]]$Rows,[string]$Folder,[string]$ReportsRoot=(Join-Path $PSScriptRoot 'Reports'))
    if($null -eq $Rows){$Rows=@()}
    if (-not $Folder) { $Folder = Join-Path $PSScriptRoot ('Reports\Scan-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) }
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
    $Rows | Select-Object Size,PercentOfC,Safety,Source,Category,Path,Recommendation,Reason | Export-Csv -NoTypeInformation -Encoding UTF8 -LiteralPath (Join-Path $Folder 'C-Drive-Space-Report.csv')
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
            $driveBefore=(Get-PSDrive -Name C).Free;$status.Text='Cleaning selected safe location...';$form.Refresh()
            $result=Clear-KnownSafeFolder $item.Path
            $after=Get-CleanupPreview $item.Path;$driveAfter=(Get-PSDrive -Name C).Free;$audit=Write-CleanupAudit $before $after $driveBefore $driveAfter $result
            $item.Bytes=$after.Bytes;$item.Size=$after.Size;$item.PercentOfC=[Math]::Round($after.Bytes/[Math]::Max(1,[int64]$script:Drive.Size)*100,2)
            $selected=$grid.SelectedRows[0];$selected.Cells['Size'].Value=$after.Size;$selected.Cells['% of C:'].Value=($item.PercentOfC.ToString('N2')+'%');$grid.Refresh()
            $status.Text="Cleanup verified. Drive space reclaimed: $(Format-Size $audit.ActualReclaimed)"
            [Windows.Forms.MessageBox]::Show("Cleanup complete.`r`n`r`nC: free before: $(Format-Size $driveBefore)`r`nC: free after: $(Format-Size $driveAfter)`r`nActual reclaimed: $(Format-Size $audit.ActualReclaimed)`r`nFolder before: $($before.Size) / $($before.Files) files`r`nFolder after: $($after.Size) / $($after.Files) files`r`nFiles that could not be removed: $($result.Failed)",'Safe Cleanup complete')
        }catch{[Windows.Forms.MessageBox]::Show($_.Exception.Message,'Safe Cleanup error')}
    })
    [void]$form.ShowDialog()
}

if ($LibraryMode) {
    return
} elseif ($NoUI) {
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
} else { Start-UI }
