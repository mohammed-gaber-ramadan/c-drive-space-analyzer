#requires -Version 5.1
# Safe Cleanup engine: action-time validation, deletion, correlated audit and interrupted-run reporting.
# Shared by the background worker (SafeCleanup-Worker.ps1), the WPF UI and the legacy WinForms UI, so every
# destructive path applies the same checks. The UI's own validation is never trusted on its own.
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ProgramMaintenance.psm1')
Import-Module (Join-Path $PSScriptRoot 'CleanupPolicy.psm1')

$script:RefusedNotApproved='This location is not an approved safe-cleanup handler.'
$script:RefusedMissing='The selected folder no longer exists.'

# Handle-based deletion (built-in Windows APIs only). The item is opened WITHOUT following a link in its last
# path element, its real final location is read from the open handle and must lie inside the approved root,
# and it is deleted through that same handle. Nothing can be swapped between the check and the deletion:
# a junction placed in the path is detected because the final location then lies outside the root.
if(-not ('CdsaSafeDelete' -as [type])){
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;
public static class CdsaSafeDelete {
    const uint DELETE = 0x00010000, FILE_READ_ATTRIBUTES = 0x80, SHARE_ALL = 0x7, OPEN_EXISTING = 3;
    const uint FLAG_OPEN_REPARSE_POINT = 0x00200000, FLAG_BACKUP_SEMANTICS = 0x02000000, ATTR_REPARSE = 0x400, ATTR_DIRECTORY = 0x10;
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr sa, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern uint GetFinalPathNameByHandleW(SafeFileHandle h, StringBuilder buffer, uint size, uint flags);
    // BY_HANDLE_FILE_INFORMATION: FILETIME members are 4-byte aligned, so Pack = 4 keeps every offset exact.
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    struct INFO { public uint Attributes; public long Created, Accessed, Written; public uint Volume, SizeHigh, SizeLow, Links, IndexHigh, IndexLow; }
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetFileInformationByHandle(SafeFileHandle h, out INFO info);
    [StructLayout(LayoutKind.Sequential)]
    struct DISPOSITION { [MarshalAs(UnmanagedType.U1)] public bool DeleteFile; }
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool SetFileInformationByHandle(SafeFileHandle h, int infoClass, ref DISPOSITION info, uint size);
    static string Final(SafeFileHandle h) {
        var sb = new StringBuilder(1024);
        uint n = GetFinalPathNameByHandleW(h, sb, (uint)sb.Capacity, 0);
        if (n == 0 || n >= sb.Capacity) return null;
        string p = sb.ToString();
        if (p.StartsWith(@"\\?\UNC\")) return null;
        if (p.StartsWith(@"\\?\")) p = p.Substring(4);
        return p.TrimEnd('\\');
    }
    // Real final location of an existing folder (links followed), used once per approved root.
    public static string FinalPath(string path) {
        using (var h = CreateFileW(path, FILE_READ_ATTRIBUTES, SHARE_ALL, IntPtr.Zero, OPEN_EXISTING, FLAG_BACKUP_SEMANTICS, IntPtr.Zero)) {
            if (h.IsInvalid) return null;
            return Final(h);
        }
    }
    // Result codes: 0 deleted, 1 not found, 2 the item itself is a link, 3 real location is outside the root,
    // 4 Windows refused (see win32Error: locked, read-only, folder not empty, access denied), 5 wrong kind.
    public static int TryDelete(string path, string rootFinal, bool directory, out long length, out int win32Error, out string finalPath) {
        length = 0; win32Error = 0; finalPath = null;
        uint flags = FLAG_OPEN_REPARSE_POINT | (directory ? FLAG_BACKUP_SEMANTICS : 0);
        using (var h = CreateFileW(path, DELETE | FILE_READ_ATTRIBUTES, SHARE_ALL, IntPtr.Zero, OPEN_EXISTING, flags, IntPtr.Zero)) {
            if (h.IsInvalid) { win32Error = Marshal.GetLastWin32Error(); return (win32Error == 2 || win32Error == 3) ? 1 : 4; }
            INFO info;
            if (!GetFileInformationByHandle(h, out info)) { win32Error = Marshal.GetLastWin32Error(); return 4; }
            if ((info.Attributes & ATTR_REPARSE) != 0) return 2;
            if (((info.Attributes & ATTR_DIRECTORY) != 0) != directory) return 5;
            finalPath = Final(h);
            if (finalPath == null || rootFinal == null || !finalPath.StartsWith(rootFinal.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase)) return 3;
            length = ((long)info.SizeHigh << 32) | info.SizeLow;
            var d = new DISPOSITION { DeleteFile = true };
            if (!SetFileInformationByHandle(h, 4, ref d, (uint)Marshal.SizeOf(typeof(DISPOSITION)))) { win32Error = Marshal.GetLastWin32Error(); return 4; }
            return 0;
        }
    }
}
'@
}

function Test-IsLink([IO.FileAttributes]$Attributes){return (($Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)}

function Test-NoLinkInChain([string]$Path){
    # Every existing element from the item up to the drive root must be a real file or folder, not a link.
    # Uses one attribute read per level (fast enough to run for every file at deletion time).
    $current=$Path
    while($current -and $current.Length -gt 3){
        try{if(Test-IsLink ([IO.File]::GetAttributes($current))){return $false}}catch{return $false}
        $current=[IO.Path]::GetDirectoryName($current)
    }
    return $true
}

function Resolve-SafeCleanupTarget([string]$Path){
    # Normalizes a requested path and decides at action time whether it may be cleaned.
    $result=[pscustomobject]@{Requested=$Path;Path='';Approved=$false;Reason=''}
    try{$full=Get-LocalPath $Path}catch{$result.Reason=$script:RefusedNotApproved;return $result}
    $result.Path=$full
    if(-not(Test-ApprovedCleanupRoot $full)){$result.Reason=$script:RefusedNotApproved;return $result}
    if(-not [IO.Directory]::Exists($full)){$result.Reason=$script:RefusedMissing;return $result}
    if(-not(Test-NoLinkInChain $full)){$result.Reason=$script:RefusedNotApproved;return $result}
    $result.Approved=$true
    return $result
}

function Get-SafeCleanupTargets([string[]]$Paths){
    # Validates, normalizes and de-duplicates a selection. Duplicates and locations inside another selected
    # location are listed once (the outer location covers them).
    $index=0
    $resolved=@($Paths|Where-Object{$null -ne $_}|ForEach-Object{$r=Resolve-SafeCleanupTarget $_;$r|Add-Member -NotePropertyName Order -NotePropertyValue ($index++);$r})
    $kept=[Collections.Generic.List[object]]::new();$rejected=[Collections.Generic.List[object]]::new()
    # Shortest paths first so an outer location covers nested ones; the result keeps the user's original order.
    foreach($item in @($resolved|Where-Object Approved|Sort-Object {$_.Path.Length},Order)){
        $covered=$false
        foreach($k in $kept){if($item.Path.Equals($k.Path,[StringComparison]::OrdinalIgnoreCase) -or (Test-PathInside $item.Path $k.Path)){$covered=$true;break}}
        if($covered){$rejected.Add([pscustomobject]@{Requested=$item.Requested;Path=$item.Path;Reason='Already covered by another selected location.'})}else{$kept.Add($item)}
    }
    foreach($item in @($resolved|Where-Object{-not $_.Approved})){$rejected.Add([pscustomobject]@{Requested=$item.Requested;Path=$item.Path;Reason=$item.Reason})}
    $targets=@($kept|Sort-Object Order|ForEach-Object{[pscustomobject]@{Requested=$_.Requested;Path=$_.Path;Approved=$true;Reason=''}})
    return [pscustomobject]@{Targets=$targets;Rejected=$rejected.ToArray()}
}

function Get-SafeCleanupInventory([string]$Root,[scriptblock]$ShouldStop={$false},[int]$SampleLimit=20){
    # Read-only listing of a validated root. Links are never followed. Folders that cannot be listed are reported.
    $files=[Collections.Generic.List[object]]::new();$dirs=[Collections.Generic.List[string]]::new()
    $links=0;$inaccessible=0;$samples=[Collections.Generic.List[string]]::new();$stopped=$false
    $stack=[Collections.Generic.Stack[string]]::new();$stack.Push($Root)
    while($stack.Count){
        if(& $ShouldStop 'listing'){$stopped=$true;break}
        $dir=$stack.Pop()
        try{
            $info=New-Object IO.DirectoryInfo $dir
            foreach($file in $info.EnumerateFiles()){if(Test-IsLink $file.Attributes){$links++;continue};$files.Add([pscustomobject]@{Path=$file.FullName;Length=[int64]$file.Length})}
            foreach($child in $info.EnumerateDirectories()){if(Test-IsLink $child.Attributes){$links++;continue};$dirs.Add($child.FullName);$stack.Push($child.FullName)}
        }catch{$inaccessible++;if($samples.Count -lt $SampleLimit){$samples.Add("$dir : $($_.Exception.Message)")}}
    }
    [int64]$bytes=0;foreach($f in $files){$bytes+=$f.Length}
    return [pscustomobject]@{Root=$Root;Files=$files;Directories=$dirs;FileCount=$files.Count;Bytes=$bytes;SkippedLinks=$links;InaccessibleFolders=$inaccessible;InaccessibleSamples=$samples.ToArray();Stopped=$stopped}
}

function Measure-SafeCleanupLocation([string]$Path,[scriptblock]$ShouldStop={$false}){
    $target=Resolve-SafeCleanupTarget $Path
    if(-not $target.Approved){return [pscustomobject]@{Path=$target.Path;Requested=$Path;Approved=$false;Reason=$target.Reason;Bytes=[int64]0;Files=0;SkippedLinks=0;InaccessibleFolders=0;Stopped=$false}}
    $inventory=Get-SafeCleanupInventory $target.Path $ShouldStop
    return [pscustomobject]@{Path=$target.Path;Requested=$Path;Approved=$true;Reason='';Bytes=$inventory.Bytes;Files=$inventory.FileCount;SkippedLinks=$inventory.SkippedLinks;InaccessibleFolders=$inventory.InaccessibleFolders;Stopped=$inventory.Stopped}
}

function Get-MissingItemCause([string]$Path,[string]$Root){
    # A listed item that no longer exists either vanished (the owning app removed it) or sits behind a folder
    # that was replaced by a link. Only a link actually found in the existing part of the path is called a link.
    $parent=[IO.Path]::GetDirectoryName($Path)
    while($parent -and -not [IO.Directory]::Exists($parent)){$parent=[IO.Path]::GetDirectoryName($parent)}
    if($parent -and (Test-NoLinkInChain $parent)){return 'Vanished'}
    return 'Link'
}

function Invoke-SafeCleanupLocation {
    # Deletes the contents of one approved root and keeps the root itself.
    # Safe boundaries: $ShouldStop is checked while listing folders and before every file; returning $true stops
    # before the next deletion. Every file and folder is deleted through a handle whose real final location is
    # verified to be inside the root (CdsaSafeDelete), so links are never followed, removed or unlinked.
    [CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[scriptblock]$ShouldStop={$false},[scriptblock]$OnProgress={param($state)},[int]$SampleLimit=20)
    $target=Resolve-SafeCleanupTarget $Path
    if(-not $target.Approved){throw $target.Reason}
    $root=$target.Path
    $rootFinal=[CdsaSafeDelete]::FinalPath($root)
    if(-not $rootFinal){throw $script:RefusedMissing}
    & $OnProgress ([pscustomobject]@{Phase='Listing';Final=$false;Path=$root;Processed=0;Planned=0;DeletedFiles=0;DeletedBytes=[int64]0;Failed=0})
    $inventory=Get-SafeCleanupInventory $root $ShouldStop
    [int64]$deletedBytes=0;$deletedFiles=0;$failed=0;$vanished=0;$processed=0;$stopped=[bool]$inventory.Stopped
    $failures=[Collections.Generic.List[string]]::new();$fatal=''
    $planned=$inventory.FileCount
    $length=[int64]0;$win32=0;$finalPath=''
    # An unexpected error (for example from the stop check) ends the location but keeps the counts of what
    # was already deleted, so the audit never under-reports a partial deletion.
    if(-not $stopped){try{foreach($file in $inventory.Files){
        if(& $ShouldStop 'file'){$stopped=$true;break}
        $processed++
        $full=[IO.Path]::GetFullPath($file.Path)
        $reason=''
        if(-not(Test-PathInside $full $root)){$reason='Outside the approved location; not deleted.'}
        else{
            $code=[CdsaSafeDelete]::TryDelete($full,$rootFinal,$false,[ref]$length,[ref]$win32,[ref]$finalPath)
            switch($code){
                0{$deletedBytes+=$length;$deletedFiles++}
                1{if((Get-MissingItemCause $full $root) -eq 'Vanished'){$vanished++}else{$reason='A folder in the path was replaced by a link after listing; not followed.'}}
                2{$reason='The item became a link after listing; not followed.'}
                3{$reason='Its real location is outside the approved folder (a link in the path); not followed.'}
                5{$reason='The item changed type after listing; not deleted.'}
                default{$reason="Windows refused the deletion: $((New-Object ComponentModel.Win32Exception $win32).Message)"}
            }
        }
        if($reason){$failed++;if($failures.Count -lt $SampleLimit){$failures.Add("$($file.Path) : $reason")}}
        if(($processed % 200) -eq 0){& $OnProgress ([pscustomobject]@{Phase='Deleting';Final=$false;Path=$root;Processed=$processed;Planned=$planned;DeletedFiles=$deletedFiles;DeletedBytes=$deletedBytes;Failed=$failed})}
    }}catch{$fatal=$_.Exception.Message}}
    if(-not $stopped -and -not $fatal){
        # Remove folders emptied by this cleanup, deepest first, through the same verified handle.
        # Never the root (must be strictly inside), never a link, never a folder that still has content.
        foreach($dir in @($inventory.Directories|Sort-Object Length -Descending)){
            try{[void][CdsaSafeDelete]::TryDelete($dir,$rootFinal,$true,[ref]$length,[ref]$win32,[ref]$finalPath)}catch{}
        }
    }
    & $OnProgress ([pscustomobject]@{Phase='Done';Final=$true;Path=$root;Processed=$processed;Planned=$planned;DeletedFiles=$deletedFiles;DeletedBytes=$deletedBytes;Failed=$failed})
    $outcome=if($fatal){'Failed'}elseif($stopped){'Cancelled'}elseif($failed -gt 0 -or $inventory.InaccessibleFolders -gt 0){'Partial'}else{'Completed'}
    return [pscustomobject]@{Path=$root;Outcome=$outcome;Error=$fatal;PlannedFiles=$planned;ProcessedFiles=$processed;DeletedFiles=$deletedFiles;DeletedBytes=$deletedBytes;RemovedBytes=$deletedBytes;Failed=$failed;FailureSamples=$failures.ToArray();SkippedLinks=$inventory.SkippedLinks;InaccessibleFolders=$inventory.InaccessibleFolders;InaccessibleSamples=$inventory.InaccessibleSamples;VanishedFiles=$vanished;StoppedWhileListing=[bool]$inventory.Stopped}
}

# ---------------- Audit ----------------

function Get-SafeCleanupAuditPath([string]$HistoryDirectory){return (Join-Path $HistoryDirectory 'Cleanup-Audit.jsonl')}

function Write-SafeCleanupAudit([string]$HistoryDirectory,$Record){
    # JSONL: one compressed object per line, rotated at 5 MB keeping one previous file.
    [void][IO.Directory]::CreateDirectory($HistoryDirectory)
    $path=Get-SafeCleanupAuditPath $HistoryDirectory
    if([IO.File]::Exists($path) -and (New-Object IO.FileInfo $path).Length -ge 5MB){
        $old=Join-Path $HistoryDirectory 'Cleanup-Audit.previous.jsonl'
        if([IO.File]::Exists($old)){[IO.File]::Delete($old)}
        [IO.File]::Move($path,$old)
    }
    if(-not $Record.PSObject.Properties['When']){$Record|Add-Member -NotePropertyName When -NotePropertyValue ([datetime]::UtcNow.ToString('o'))}
    [IO.File]::AppendAllText($path,(($Record|ConvertTo-Json -Depth 6 -Compress)+[Environment]::NewLine),[Text.UTF8Encoding]::new($false))
}

function Read-SafeCleanupAudit([string]$HistoryDirectory){
    # Reads the previous and current files so a run that spans a rotation is still complete. Skips unreadable lines
    # and records from older versions (which have no Event field).
    $records=[Collections.Generic.List[object]]::new()
    foreach($name in @('Cleanup-Audit.previous.jsonl','Cleanup-Audit.jsonl')){
        $path=Join-Path $HistoryDirectory $name
        if(-not [IO.File]::Exists($path)){continue}
        foreach($line in [IO.File]::ReadAllLines($path)){
            if([string]::IsNullOrWhiteSpace($line)){continue}
            try{$record=$line|ConvertFrom-Json;if($record.PSObject.Properties['Event'] -and $record.PSObject.Properties['RunId']){$records.Add($record)}}catch{}
        }
    }
    return $records.ToArray()
}

# ---------------- Run orchestration ----------------

function Get-DefaultFreeSpace([string]$Path){return [int64]([IO.DriveInfo][IO.Path]::GetPathRoot($Path)).AvailableFreeSpace}

function Invoke-SafeCleanupRun {
    # Cleans validated locations one at a time with correlated audit records:
    #   RunStarted -> (LocationStarted -> deletion -> LocationFinished)* -> RunFinished
    # LocationStarted is written before any deletion, so an interrupted location is always detectable.
    # Estimated bytes (from the confirmation preview), deleted bytes and the free-space change are kept separate.
    [CmdletBinding()]param(
        [Parameter(Mandatory)][object[]]$Targets,
        [Parameter(Mandatory)][string]$HistoryDirectory,
        [string]$RunId=([guid]::NewGuid().ToString('N')),
        [string]$Mode='Batch',
        [scriptblock]$ShouldStop={$false},
        [scriptblock]$GetStopReason={'Stop requested'},
        [scriptblock]$OnProgress={param($state)},
        [scriptblock]$GetFreeSpace={param($p) Get-DefaultFreeSpace $p}
    )
    $requested=@($Targets|Where-Object{$null -ne $_}|ForEach-Object{if($_ -is [string]){[pscustomobject]@{Path=$_;EstimatedBytes=$null;EstimatedFiles=$null}}else{$_}}|Where-Object{$_.PSObject.Properties['Path'] -and -not [string]::IsNullOrWhiteSpace([string]$_.Path)})
    # One cleanup at a time per history folder, for every caller (worker, WPF UI, legacy UI). The mutex is
    # re-entrant, so the worker, which already holds it on the same thread, passes straight through.
    $mutex=New-Object Threading.Mutex($false,(Get-SafeCleanupMutexName $HistoryDirectory));$ownsMutex=$false
    try{$ownsMutex=$mutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$ownsMutex=$true}
    if(-not $ownsMutex){$mutex.Dispose();throw 'Another Safe Cleanup is already running. Wait for it to finish.'}
    try{
    # A RunId that already exists in the audit would hide this run from reports; use a fresh one instead.
    if(Test-SafeCleanupRunIdUsed $HistoryDirectory $RunId){$RunId=[guid]::NewGuid().ToString('N')}
    $estimates=@{};foreach($t in $requested){$key=[string]$t.Path;try{$key=Get-LocalPath $t.Path}catch{};$estimates[$key.ToLowerInvariant()]=$t}
    $selection=Get-SafeCleanupTargets @($requested|ForEach-Object{[string]$_.Path})
    $locations=[Collections.Generic.List[object]]::new()
    $runOutcome='Completed';$stopReason='';$errorText=''
    $freeRunBefore=if($selection.Targets.Count){& $GetFreeSpace $selection.Targets[0].Path}else{$null}
    Write-SafeCleanupAudit $HistoryDirectory ([pscustomobject]@{Event='RunStarted';RunId=$RunId;Mode=$Mode;ProcessId=$PID;Locations=@($selection.Targets|ForEach-Object Path);Rejected=@($selection.Rejected|ForEach-Object{[pscustomobject]@{Requested=$_.Requested;Reason=$_.Reason}});FreeBefore=$freeRunBefore})
    try{
        $seq=0
        foreach($target in $selection.Targets){
            $seq++
            if(& $ShouldStop 'location'){$runOutcome='Cancelled';$stopReason=[string](& $GetStopReason);break}
            $estimate=$estimates[$target.Path.ToLowerInvariant()]
            $estimatedBytes=$null;$estimatedFiles=$null
            if($estimate){if($estimate.PSObject.Properties['EstimatedBytes']){$estimatedBytes=$estimate.EstimatedBytes};if($estimate.PSObject.Properties['EstimatedFiles']){$estimatedFiles=$estimate.EstimatedFiles}}
            $freeBefore=& $GetFreeSpace $target.Path
            Write-SafeCleanupAudit $HistoryDirectory ([pscustomobject]@{Event='LocationStarted';RunId=$RunId;Seq=$seq;Path=$target.Path;EstimatedBytes=$estimatedBytes;EstimatedFiles=$estimatedFiles;FreeBefore=$freeBefore})
            $location=$null;$locationError=''
            $index=$seq;$count=$selection.Targets.Count
            $progress={param($state) & $OnProgress ([pscustomobject]@{Seq=$index;Count=$count;Phase=$state.Phase;Final=$state.Final;Path=$state.Path;Processed=$state.Processed;Planned=$state.Planned;DeletedFiles=$state.DeletedFiles;DeletedBytes=$state.DeletedBytes;Failed=$state.Failed})}.GetNewClosure()
            try{$location=Invoke-SafeCleanupLocation -Path $target.Path -ShouldStop $ShouldStop -OnProgress $progress;if($location.Error){$locationError=$location.Error}}
            catch{$locationError=$_.Exception.Message}
            # After a stop, do not re-list the whole folder (that could take long); the remaining size is unknown.
            $after=if($location -and $location.Outcome -eq 'Cancelled'){[pscustomobject]@{Bytes=$null;Files=$null}}else{Measure-SafeCleanupLocation $target.Path}
            $freeAfter=& $GetFreeSpace $target.Path
            $record=[pscustomobject]@{Event='LocationFinished';RunId=$RunId;Seq=$seq;Path=$target.Path
                Outcome=$(if($location){$location.Outcome}elseif($locationError -in @($script:RefusedNotApproved,$script:RefusedMissing)){'Refused'}else{'Failed'})
                EstimatedBytes=$estimatedBytes;EstimatedFiles=$estimatedFiles
                DeletedFiles=$(if($location){$location.DeletedFiles}else{0});DeletedBytes=$(if($location){$location.DeletedBytes}else{[int64]0})
                FailedFiles=$(if($location){$location.Failed}else{0});FailureSamples=$(if($location){$location.FailureSamples}else{@()})
                SkippedLinks=$(if($location){$location.SkippedLinks}else{0});InaccessibleFolders=$(if($location){$location.InaccessibleFolders}else{0})
                VanishedFiles=$(if($location){$location.VanishedFiles}else{0});RemainingBytes=$after.Bytes;RemainingFiles=$after.Files
                FreeBefore=$freeBefore;FreeAfter=$freeAfter;FreeSpaceChange=$(if($null -ne $freeBefore -and $null -ne $freeAfter){[int64]$freeAfter-[int64]$freeBefore}else{$null});Error=$locationError}
            # Count the location before writing its record: if the audit write fails, the run totals still
            # include what was deleted (never under-reported).
            $locations.Add($record)
            Write-SafeCleanupAudit $HistoryDirectory $record
            if($record.Outcome -eq 'Failed'){throw "Cleanup of $($target.Path) failed: $locationError"}
            if($record.Outcome -eq 'Cancelled'){$runOutcome='Cancelled';$stopReason=[string](& $GetStopReason);break}
            if($record.Outcome -in @('Partial','Refused') -and $runOutcome -eq 'Completed'){$runOutcome='Partial'}
        }
        # A request that included paths refused at action time did not do everything it was asked to do.
        if($runOutcome -eq 'Completed' -and @($selection.Rejected|Where-Object{$_.Reason -notlike 'Already covered*'}).Count){$runOutcome='Partial'}
    }catch{$runOutcome='Failed';$errorText=$_.Exception.Message}
    finally{
        $freeRunAfter=if($selection.Targets.Count){& $GetFreeSpace $selection.Targets[0].Path}else{$null}
        [int64]$deleted=0;$deletedFiles=0;$failedFiles=0;foreach($l in $locations){$deleted+=[int64]$l.DeletedBytes;$deletedFiles+=[int]$l.DeletedFiles;$failedFiles+=[int]$l.FailedFiles}
        # The run estimate covers only accepted locations (refused requests are never part of the cleanup).
        $estimatedTotal=$null
        foreach($t in $selection.Targets){$e=$estimates[$t.Path.ToLowerInvariant()];if($e -and $e.PSObject.Properties['EstimatedBytes'] -and $null -ne $e.EstimatedBytes){if($null -eq $estimatedTotal){$estimatedTotal=[int64]0};$estimatedTotal+=[int64]$e.EstimatedBytes}}
        $summary=[pscustomobject]@{Event='RunFinished';RunId=$RunId;Mode=$Mode;Outcome=$runOutcome;StopReason=$stopReason;Error=$errorText
            LocationsPlanned=$selection.Targets.Count;LocationsFinished=$locations.Count;EstimatedBytes=$estimatedTotal;DeletedBytes=$deleted;DeletedFiles=$deletedFiles;FailedFiles=$failedFiles
            FreeBefore=$freeRunBefore;FreeAfter=$freeRunAfter;FreeSpaceChange=$(if($null -ne $freeRunBefore -and $null -ne $freeRunAfter){[int64]$freeRunAfter-[int64]$freeRunBefore}else{$null})}
        Write-SafeCleanupAudit $HistoryDirectory $summary
    }
    $summary|Add-Member -NotePropertyName Locations -NotePropertyValue $locations.ToArray()
    $summary|Add-Member -NotePropertyName Rejected -NotePropertyValue $selection.Rejected
    return $summary
    }finally{$mutex.ReleaseMutex();$mutex.Dispose()}
}

function Test-SafeCleanupRunIdUsed([string]$HistoryDirectory,[string]$RunId){
    # Cheap text check (no JSON parsing) across the current and previous audit files.
    $needle='"RunId":"'+$RunId+'"'
    foreach($name in @('Cleanup-Audit.jsonl','Cleanup-Audit.previous.jsonl')){$p=Join-Path $HistoryDirectory $name;if([IO.File]::Exists($p) -and [IO.File]::ReadAllText($p).Contains($needle)){return $true}}
    return $false
}

# ---------------- Exclusivity and interrupted runs ----------------

function Get-SafeCleanupMutexName([string]$HistoryDirectory){
    $sha=[Security.Cryptography.SHA256]::Create()
    try{$hash=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath($HistoryDirectory).ToLowerInvariant()))).Replace('-','').Substring(0,16)}finally{$sha.Dispose()}
    return "Local\CDSA-SafeCleanup-$hash"
}

function Test-SafeCleanupRunning([string]$HistoryDirectory){
    # True while a cleanup worker for this history folder holds the run mutex.
    $mutex=New-Object Threading.Mutex($false,(Get-SafeCleanupMutexName $HistoryDirectory))
    try{
        $acquired=$false
        try{$acquired=$mutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$acquired=$true}
        if($acquired){$mutex.ReleaseMutex();return $false}
        return $true
    }finally{$mutex.Dispose()}
}

function Get-SafeCleanupRunSummaries([string]$HistoryDirectory){
    $records=@(Read-SafeCleanupAudit $HistoryDirectory)
    $runs=[ordered]@{}
    foreach($r in $records){if(-not $runs.Contains($r.RunId)){$runs[$r.RunId]=[Collections.Generic.List[object]]::new()};$runs[$r.RunId].Add($r)}
    foreach($id in $runs.Keys){
        $events=$runs[$id]
        $started=@($events|Where-Object Event -eq 'RunStarted')|Select-Object -First 1
        if(-not $started){continue}
        $finished=@($events|Where-Object Event -eq 'RunFinished')|Select-Object -First 1
        $locationStarts=@($events|Where-Object Event -eq 'LocationStarted')
        $locationEnds=@($events|Where-Object Event -eq 'LocationFinished')
        $open=@($locationStarts|Where-Object{$s=$_;-not @($locationEnds|Where-Object{$_.Seq -eq $s.Seq}).Count})
        [pscustomobject]@{RunId=$id;Started=$started;Finished=$finished;LocationsStarted=$locationStarts;LocationsFinished=$locationEnds;OpenLocations=$open
            Interrupted=(@($events|Where-Object Event -eq 'RunInterrupted').Count -gt 0);Reported=(@($events|Where-Object Event -eq 'RunReported').Count -gt 0)}
    }
}

function Format-SafeCleanupSize([int64]$Bytes){
    $sign=if($Bytes -lt 0){'-'}else{''};$value=[math]::Abs([double]$Bytes)
    if($value -ge 1GB){return ('{0}{1:N2} GB' -f $sign,($value/1GB))};if($value -ge 1MB){return ('{0}{1:N1} MB' -f $sign,($value/1MB))};return ('{0}{1:N0} KB' -f $sign,($value/1KB))
}

function Get-SafeCleanupRunReport($Summary){
    # Plain-language report that separates known results from unknown quantities.
    $lines=[Collections.Generic.List[string]]::new()
    [int64]$deleted=0;$files=0;foreach($l in $Summary.LocationsFinished){$deleted+=[int64]$l.DeletedBytes;$files+=[int]$l.DeletedFiles}
    $when=[string]$Summary.Started.When;$parsed=[datetime]::MinValue
    if([datetime]::TryParse($when,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind,[ref]$parsed)){$when=$parsed.ToLocalTime().ToString('yyyy-MM-dd HH:mm')}
    if($Summary.Finished){
        $reason=if($Summary.Finished.StopReason){" ($($Summary.Finished.StopReason))"}else{''}
        $lines.Add("Safe Cleanup started $when ended while the app was not showing it: $($Summary.Finished.Outcome)$reason.")
        # The finish record carries the run's own totals, which include a location whose record could not be written.
        if($Summary.Finished.PSObject.Properties['DeletedFiles']){$files=[int]$Summary.Finished.DeletedFiles;$deleted=[int64]$Summary.Finished.DeletedBytes}
        $lines.Add("Known: $files file(s) deleted ($(Format-SafeCleanupSize $deleted)) in this run.")
        foreach($open in $Summary.OpenLocations){$lines.Add("Unknown: no detailed result was recorded for $($open.Path).")}
    }else{
        $lines.Add("Safe Cleanup started $when was interrupted before it could record its result (the app or computer may have stopped). Nothing resumes automatically.")
        foreach($open in $Summary.OpenLocations){$lines.Add("Unknown: how much of $($open.Path) was deleted; it was in progress when the run stopped.")}
        if(@($Summary.LocationsFinished).Count){$lines.Add("Known from finished locations: $files file(s) deleted ($(Format-SafeCleanupSize $deleted)) across $(@($Summary.LocationsFinished).Count) location(s).")}else{$lines.Add('No location finished before the interruption.')}
        $notStarted=@($Summary.Started.Locations).Count-@($Summary.LocationsStarted).Count
        if($notStarted -gt 0){$lines.Add("Not started: $notStarted location(s); nothing was removed there.")}
        $lines.Add('Run a new analysis and review before cleaning again.');return ($lines -join ' ')
    }
    $lines.Add('Nothing resumes automatically. Run a new analysis and review before cleaning again.')
    return ($lines -join ' ')
}

function Get-UnreportedSafeCleanupRuns([string]$HistoryDirectory){
    # Runs whose outcome the user has not been shown. Returns nothing while a cleanup is still running.
    if(Test-SafeCleanupRunning $HistoryDirectory){return @()}
    return @(Get-SafeCleanupRunSummaries $HistoryDirectory|Where-Object{-not $_.Reported})
}

function Complete-SafeCleanupRunReport([string]$HistoryDirectory,$Summary,[string]$Reason){
    # Records that the run was reported (and, if it never finished, that it was interrupted). Never resumes deletion.
    if(-not $Summary.Finished -and -not $Summary.Interrupted){
        [int64]$deleted=0;foreach($l in $Summary.LocationsFinished){$deleted+=[int64]$l.DeletedBytes}
        Write-SafeCleanupAudit $HistoryDirectory ([pscustomobject]@{Event='RunInterrupted';RunId=$Summary.RunId;Reason=$Reason;KnownDeletedBytes=$deleted;OpenLocations=@($Summary.OpenLocations|ForEach-Object Path);UnknownNote='Deletion inside open locations is unknown.'})
    }
    Write-SafeCleanupAudit $HistoryDirectory ([pscustomobject]@{Event='RunReported';RunId=$Summary.RunId})
}

Export-ModuleMember -Function Test-SafeCleanupRunIdUsed,Test-NoLinkInChain,Resolve-SafeCleanupTarget,Get-SafeCleanupTargets,Get-SafeCleanupInventory,Measure-SafeCleanupLocation,Invoke-SafeCleanupLocation,Write-SafeCleanupAudit,Read-SafeCleanupAudit,Invoke-SafeCleanupRun,Get-SafeCleanupMutexName,Test-SafeCleanupRunning,Get-SafeCleanupRunSummaries,Format-SafeCleanupSize,Get-SafeCleanupRunReport,Get-UnreportedSafeCleanupRuns,Complete-SafeCleanupRunReport,Get-SafeCleanupAuditPath
