#requires -Version 5.1
Set-StrictMode -Version Latest

# Retention for application-generated output only. Each pattern is anchored to the exact names
# this app creates, so user files placed in Reports/History are never matched.
$script:ReportFolderKinds=[ordered]@{
    Scan='^Scan-\d{8}-\d{6}$'
    Companion='^Companion-\d{8}-\d{6}-\d{3}$'
    Maintenance='^Maintenance-\d{8}-\d{6}-\d{3}$'
    Cleanup='^Cleanup-\d{8}-\d{6}-\d{3}$'
}
$script:SnapshotPattern='^Snapshot-\d{8}-\d{6}\.json$'

function Get-RetentionCount($Value,[int]$Default){
    # 0 keeps everything; other values are clamped to 5-1000 so a typo cannot wipe history.
    $number=$Default
    if($null -ne $Value -and -not [int]::TryParse([string]$Value,[ref]$number)){$number=$Default}
    if($number -le 0){return 0}
    return [Math]::Max(5,[Math]::Min(1000,$number))
}

function Test-IsReparsePoint([string]$Path){
    return (([IO.File]::GetAttributes($Path) -band [IO.FileAttributes]::ReparsePoint) -ne 0)
}

function Remove-AppOwnedTree([string]$Path){
    # Explicit bottom-up removal. Links (junctions/symlinks) are unlinked, never traversed, so their
    # targets are untouched. .NET's recursive Directory.Delete unlinks too but can throw midway.
    $directories=[Collections.Generic.List[string]]::new();$stack=[Collections.Generic.Stack[string]]::new();$stack.Push($Path)
    while($stack.Count){
        $dir=$stack.Pop();$directories.Add($dir)
        foreach($entry in [IO.Directory]::EnumerateFileSystemEntries($dir)){
            $attributes=[IO.File]::GetAttributes($entry)
            $isDirectory=($attributes -band [IO.FileAttributes]::Directory) -ne 0
            if(($attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0){if($isDirectory){[IO.Directory]::Delete($entry,$false)}else{[IO.File]::Delete($entry)};continue}
            if($isDirectory){$stack.Push($entry)}
            else{if(($attributes -band [IO.FileAttributes]::ReadOnly) -ne 0){[IO.File]::SetAttributes($entry,($attributes -bxor [IO.FileAttributes]::ReadOnly))};[IO.File]::Delete($entry)}
        }
    }
    for($i=$directories.Count-1;$i -ge 0;$i--){[IO.Directory]::Delete($directories[$i],$false)}
}

function Test-RetentionHold([string]$Directory){
    # A retention hold (Migration\Retention-Hold.json in the data folder that holds this History or Reports folder) means
    # the user's retention preference could not be recovered from an earlier version; nothing is pruned until it is
    # (Modules\AppData.psm1). Every pruning caller (start-up, scans, reports) goes through the two functions below.
    # The same applies when that data folder's own Settings.json exists but cannot be read or parsed (in use, damaged):
    # the in-memory defaults are not the user's preference, so nothing is pruned until the file can be read again.
    try{
        $parent=Split-Path ([IO.Path]::GetFullPath($Directory)) -Parent
        if([IO.File]::Exists((Join-Path (Join-Path $parent 'Migration') 'Retention-Hold.json'))){return $true}
        $settings=Join-Path $parent 'Settings.json'
        if([IO.File]::Exists($settings)){try{$o=[IO.File]::ReadAllText($settings)|ConvertFrom-Json;if($o -isnot [pscustomobject]){return $true}}catch{return $true}}
        return $false
    }catch{return $false}
}

function Remove-ExpiredReportFolders {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$ReportsDirectory,[int]$KeepPerKind=30,[string[]]$Exclude=@())
    $removed=0;$failed=0
    if($KeepPerKind -le 0 -or -not [IO.Directory]::Exists($ReportsDirectory) -or (Test-IsReparsePoint $ReportsDirectory)){return [pscustomobject]@{Removed=0;Failed=0;Held=$false}}
    if(Test-RetentionHold $ReportsDirectory){return [pscustomobject]@{Removed=0;Failed=0;Held=$true}}
    $excluded=@($Exclude|Where-Object{$_}|ForEach-Object{[IO.Path]::GetFullPath($_).TrimEnd('\')})
    $folders=@([IO.Directory]::GetDirectories($ReportsDirectory))
    foreach($kind in $script:ReportFolderKinds.Keys){
        $pattern=$script:ReportFolderKinds[$kind]
        # Names embed a sortable timestamp, so ordinal name order is chronological.
        $matching=@($folders|Where-Object{[IO.Path]::GetFileName($_) -match $pattern}|Sort-Object {[IO.Path]::GetFileName($_)} -Descending)
        foreach($folder in @($matching|Select-Object -Skip $KeepPerKind)){
            try{
                if($excluded -contains $folder.TrimEnd('\') -or (Test-IsReparsePoint $folder)){continue}
                if($PSCmdlet.ShouldProcess($folder,'Remove expired application report folder')){Remove-AppOwnedTree $folder;$removed++}
            }catch{$failed++}
        }
    }
    return [pscustomobject]@{Removed=$removed;Failed=$failed;Held=$false}
}

function Remove-ExpiredSnapshots {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$HistoryDirectory,[int]$Keep=60)
    $removed=0;$failed=0
    if($Keep -le 0 -or -not [IO.Directory]::Exists($HistoryDirectory)){return [pscustomobject]@{Removed=0;Failed=0;Held=$false}}
    if(Test-RetentionHold $HistoryDirectory){return [pscustomobject]@{Removed=0;Failed=0;Held=$true}}
    $snapshots=@([IO.Directory]::GetFiles($HistoryDirectory)|Where-Object{[IO.Path]::GetFileName($_) -match $script:SnapshotPattern}|Sort-Object {[IO.Path]::GetFileName($_)} -Descending)
    foreach($file in @($snapshots|Select-Object -Skip $Keep)){
        try{if($PSCmdlet.ShouldProcess($file,'Remove expired scan snapshot')){[IO.File]::Delete($file);$removed++}}catch{$failed++}
    }
    return [pscustomobject]@{Removed=$removed;Failed=$failed;Held=$false}
}

Export-ModuleMember -Function Get-RetentionCount,Test-RetentionHold,Remove-ExpiredReportFolders,Remove-ExpiredSnapshots
