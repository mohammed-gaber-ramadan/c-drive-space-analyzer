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
#
# 1.6.5: the per-file loop and the per-folder listing also run in C# (CdsaCleanupListing, CdsaCleanupLoop), so the
# PowerShell cost per file is gone. Every file still goes through the unchanged TryDelete above, and the stop signal
# (CdsaStopSignal: Stop.request and the starting app) is checked before every file. A process that already loaded
# an older CdsaSafeDelete cannot load this one; run each app version in its own powershell.exe.
if(-not ('CdsaCleanupLoop' -as [type])){
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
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

// Cooperative stop source checked by the C# loop before every file: the worker's Stop.request file (one existence
// check per file, no polling interval) and the app that started the worker (same rule as the worker's
// Test-ParentGone: gone, or a different process with the same id; checked at most every 500 ms).
// FilesStarted counts files that passed the stop check, across all locations of a run. PauseAt lists file counts at
// which the loop hands control back to PowerShell so a caller's own boundary check runs at exactly that file.
public sealed class CdsaStopSignal {
    public string StopFile;
    public int ParentId;
    public long ParentStartTicks;
    public long[] PauseAt = new long[0];
    public long FilesStarted;
    public long StopObservedTimestamp;   // Stopwatch timestamp when the stop was first seen (diagnostics/benchmark)
    public long LastFileTimestamp;       // Stopwatch timestamp after the last file was handled (diagnostics/benchmark)
    bool stopSeen, parentGone; long lastParentCheck; long lastPause = -1;
    public bool StopSeen { get { return stopSeen; } }
    public bool ParentGone { get { return parentGone; } }
    public bool ShouldStop() {
        if (stopSeen) return true;
        if (!string.IsNullOrEmpty(StopFile) && File.Exists(StopFile)) return MarkStop();
        if (ParentId > 0) {
            long now = Stopwatch.GetTimestamp();
            if (lastParentCheck == 0 || now - lastParentCheck >= Stopwatch.Frequency / 2) {
                lastParentCheck = now;
                try { using (var p = Process.GetProcessById(ParentId)) { if (ParentStartTicks > 0 && p.StartTime.Ticks != ParentStartTicks) parentGone = true; } }
                catch { parentGone = true; }
            }
            if (parentGone) return MarkStop();
        }
        return false;
    }
    bool MarkStop() { stopSeen = true; StopObservedTimestamp = Stopwatch.GetTimestamp(); return true; }
    internal bool TakePause() {
        if (PauseAt == null || lastPause == FilesStarted) return false;
        if (Array.IndexOf(PauseAt, FilesStarted) < 0) return false;
        lastPause = FilesStarted; return true;
    }
}

// Read-only listing of one approved root, one folder per call so PowerShell can check its stop condition before
// every folder (as before). Links are counted and never entered; an unreadable folder is reported with a sample.
public sealed class CdsaCleanupListing {
    public readonly List<string> Files = new List<string>();
    public readonly List<long> Lengths = new List<long>();
    public readonly List<string> Directories = new List<string>();
    public readonly List<string> InaccessibleSamples = new List<string>();
    public long Bytes; public int SkippedLinks, InaccessibleFolders, SampleLimit;
    readonly Stack<string> pending = new Stack<string>();
    public CdsaCleanupListing(string root, int sampleLimit) { SampleLimit = sampleLimit; pending.Push(root); }
    public int Pending { get { return pending.Count; } }
    public void ListNext() {
        string dir = pending.Pop();
        try {
            var info = new DirectoryInfo(dir);
            foreach (var file in info.EnumerateFiles()) {
                if ((file.Attributes & FileAttributes.ReparsePoint) != 0) { SkippedLinks++; continue; }
                long length = file.Length; Files.Add(file.FullName); Lengths.Add(length); Bytes += length;
            }
            foreach (var child in info.EnumerateDirectories()) {
                if ((child.Attributes & FileAttributes.ReparsePoint) != 0) { SkippedLinks++; continue; }
                Directories.Add(child.FullName); pending.Push(child.FullName);
            }
        } catch (Exception e) {
            InaccessibleFolders++;
            if (InaccessibleSamples.Count < SampleLimit) InaccessibleSamples.Add(dir + " : " + e.Message);
        }
    }
}

// Counters for one location. They are updated file by file, so an exception part-way through a chunk still leaves
// every deletion that already happened counted (never under-reported).
public sealed class CdsaCleanupState {
    public string Root, RootFinal;
    public int Next, SampleLimit;
    public long Processed, DeletedFiles, DeletedBytes, Failed, Vanished;
    public readonly List<string> FailureSamples = new List<string>();
    public CdsaCleanupState(string root, string rootFinal, int sampleLimit) { Root = root; RootFinal = rootFinal; SampleLimit = sampleLimit; }
}

public static class CdsaCleanupLoop {
    public const int Done = 0, ChunkEnd = 1, Stopped = 2, Paused = 3;
    // Deletes listed files from state.Next on, at most maxFiles files and (after the first file) about maxMs
    // milliseconds per call. Before every file it checks the stop signal (when given). Each file gets the same
    // checks as before 1.6.5: a lexical check that the normalized path is inside the root, then TryDelete.
    public static int DeleteChunk(CdsaCleanupListing listing, CdsaCleanupState state, int maxFiles, int maxMs, CdsaStopSignal signal) {
        var watch = Stopwatch.StartNew(); int done = 0;
        string rootPrefix = state.Root.TrimEnd('\\') + "\\";
        long length; int win32; string finalPath;
        while (state.Next < listing.Files.Count) {
            if (done >= maxFiles || (done > 0 && watch.ElapsedMilliseconds >= maxMs)) return ChunkEnd;
            if (signal != null) {
                if (signal.TakePause()) return Paused;
                if (signal.ShouldStop()) return Stopped;
                signal.FilesStarted++;
            }
            string listed = listing.Files[state.Next];
            state.Next++; state.Processed++; done++;
            string full = Path.GetFullPath(listed);
            string reason = null;
            if (!full.StartsWith(rootPrefix, StringComparison.OrdinalIgnoreCase)) reason = "Outside the approved location; not deleted.";
            else {
                int code = CdsaSafeDelete.TryDelete(full, state.RootFinal, false, out length, out win32, out finalPath);
                switch (code) {
                    case 0: state.DeletedBytes += length; state.DeletedFiles++; break;
                    case 1: if (IsVanished(full)) state.Vanished++; else reason = "A folder in the path was replaced by a link after listing; not followed."; break;
                    case 2: reason = "The item became a link after listing; not followed."; break;
                    case 3: reason = "Its real location is outside the approved folder (a link in the path); not followed."; break;
                    case 5: reason = "The item changed type after listing; not deleted."; break;
                    default: reason = "Windows refused the deletion: " + new Win32Exception(win32).Message; break;
                }
            }
            if (reason != null) { state.Failed++; if (state.FailureSamples.Count < state.SampleLimit) state.FailureSamples.Add(listed + " : " + reason); }
            if (signal != null) signal.LastFileTimestamp = Stopwatch.GetTimestamp();
        }
        return Done;
    }
    // A listed item that no longer exists either vanished (its own app removed it) or sits behind a folder that was
    // replaced by a link. Only a link actually found in the existing part of the path is called a link.
    public static bool IsVanished(string path) {
        string parent = Path.GetDirectoryName(path);
        while (!string.IsNullOrEmpty(parent) && !Directory.Exists(parent)) parent = Path.GetDirectoryName(parent);
        return !string.IsNullOrEmpty(parent) && NoLinkInChain(parent);
    }
    // Every existing element from the item up to the drive root must be a real file or folder, not a link.
    public static bool NoLinkInChain(string path) {
        string current = path;
        while (!string.IsNullOrEmpty(current) && current.Length > 3) {
            try { if ((File.GetAttributes(current) & FileAttributes.ReparsePoint) != 0) return false; } catch { return false; }
            current = Path.GetDirectoryName(current);
        }
        return true;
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

function New-SafeCleanupStopSignal([string]$StopFile,[int]$ParentProcessId=0,[long]$ParentStartTicks=0,[long[]]$PauseAt=@()){
    # The stop source the C# loop checks before every file (fast mode). See CdsaStopSignal.
    $signal=New-Object CdsaStopSignal
    $signal.StopFile=$StopFile;$signal.ParentId=$ParentProcessId;$signal.ParentStartTicks=$ParentStartTicks;$signal.PauseAt=[long[]]@($PauseAt)
    return $signal
}

function Test-SafeCleanupStopRequested([scriptblock]$ShouldStop,[string]$Kind,$StopSignal){
    # The caller's own check runs first (tests use it as a seam), then the C# stop signal when one is given.
    if(& $ShouldStop $Kind){return $true}
    return ($null -ne $StopSignal -and $StopSignal.ShouldStop())
}

function Get-SafeCleanupListing([string]$Root,[scriptblock]$ShouldStop={$false},$StopSignal=$null,[int]$SampleLimit=20){
    # Read-only listing of a validated root (C#, one folder per call). The stop check runs before every folder.
    $listing=New-Object CdsaCleanupListing($Root,$SampleLimit);$stopped=$false
    while($listing.Pending){
        if(Test-SafeCleanupStopRequested $ShouldStop 'listing' $StopSignal){$stopped=$true;break}
        $listing.ListNext()
    }
    return [pscustomobject]@{Listing=$listing;Stopped=$stopped}
}

function Get-SafeCleanupInventory([string]$Root,[scriptblock]$ShouldStop={$false},[int]$SampleLimit=20,$StopSignal=$null){
    # Read-only listing of a validated root. Links are never followed. Folders that cannot be listed are reported.
    # Files holds the listed paths (Lengths holds their sizes in the same order).
    $result=Get-SafeCleanupListing $Root $ShouldStop $StopSignal $SampleLimit;$l=$result.Listing
    return [pscustomobject]@{Root=$Root;Files=$l.Files;Lengths=$l.Lengths;Directories=$l.Directories;FileCount=$l.Files.Count;Bytes=[int64]$l.Bytes;SkippedLinks=$l.SkippedLinks;InaccessibleFolders=$l.InaccessibleFolders;InaccessibleSamples=$l.InaccessibleSamples.ToArray();Stopped=$result.Stopped}
}

function Measure-SafeCleanupLocation([string]$Path,[scriptblock]$ShouldStop={$false}){
    $target=Resolve-SafeCleanupTarget $Path
    if(-not $target.Approved){return [pscustomobject]@{Path=$target.Path;Requested=$Path;Approved=$false;Reason=$target.Reason;Bytes=[int64]0;Files=0;SkippedLinks=0;InaccessibleFolders=0;Stopped=$false}}
    $inventory=Get-SafeCleanupInventory $target.Path $ShouldStop
    return [pscustomobject]@{Path=$target.Path;Requested=$Path;Approved=$true;Reason='';Bytes=$inventory.Bytes;Files=$inventory.FileCount;SkippedLinks=$inventory.SkippedLinks;InaccessibleFolders=$inventory.InaccessibleFolders;Stopped=$inventory.Stopped}
}

function Invoke-SafeCleanupLocation {
    # Deletes the contents of one approved root and keeps the root itself.
    # Safe boundaries: the stop check runs before every folder while listing and before every file; a stop
    # prevents the next deletion. Every file and folder is deleted through a handle whose real final location is
    # verified to be inside the root (CdsaSafeDelete.TryDelete), so links are never followed, removed or unlinked.
    # Two modes share one C# loop (CdsaCleanupLoop) and the same per-file checks:
    #   - per-file mode (no -StopSignal): $ShouldStop runs before every file, exactly as before 1.6.5.
    #   - fast mode (-StopSignal, used by the worker): C# checks the signal before every file; $ShouldStop and
    #     $OnProgress run between chunks of at most -ChunkFiles files or about -ChunkMilliseconds.
    [CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[scriptblock]$ShouldStop={$false},[scriptblock]$OnProgress={param($state)},[int]$SampleLimit=20,
        $StopSignal=$null,[ValidateRange(1,100000)][int]$ChunkFiles=200,[ValidateRange(1,60000)][int]$ChunkMilliseconds=100)
    $target=Resolve-SafeCleanupTarget $Path
    if(-not $target.Approved){throw $target.Reason}
    $root=$target.Path
    $rootFinal=[CdsaSafeDelete]::FinalPath($root)
    if(-not $rootFinal){throw $script:RefusedMissing}
    & $OnProgress ([pscustomobject]@{Phase='Listing';Final=$false;Path=$root;Processed=0;Planned=0;DeletedFiles=0;DeletedBytes=[int64]0;Failed=0})
    $listed=Get-SafeCleanupListing $root $ShouldStop $StopSignal $SampleLimit;$listing=$listed.Listing
    $state=New-Object CdsaCleanupState($root,$rootFinal,$SampleLimit)
    $stopped=[bool]$listed.Stopped;$fatal='';$planned=$listing.Files.Count
    $fast=($null -ne $StopSignal);$maxFiles=if($fast){$ChunkFiles}else{1}
    $progress={param($phase,$final) & $OnProgress ([pscustomobject]@{Phase=$phase;Final=$final;Path=$root;Processed=[int]$state.Processed;Planned=$planned;DeletedFiles=[int]$state.DeletedFiles;DeletedBytes=[int64]$state.DeletedBytes;Failed=[int]$state.Failed})}
    # An unexpected error (from the stop check or part-way through a chunk) ends the location but keeps the counts
    # of what was already deleted (the C# state is updated file by file), so the audit never under-reports.
    if(-not $stopped){try{while($state.Next -lt $planned){
        if(& $ShouldStop 'file'){$stopped=$true;break}
        $before=$state.Processed
        $code=[CdsaCleanupLoop]::DeleteChunk($listing,$state,$maxFiles,$ChunkMilliseconds,$StopSignal)
        if($code -eq [CdsaCleanupLoop]::Stopped){$stopped=$true;break}
        # Progress every 200 files as before; in fast mode also after a chunk cut short by time.
        if([math]::Floor($state.Processed/200) -gt [math]::Floor($before/200) -or ($fast -and $state.Processed -gt $before -and $code -eq [CdsaCleanupLoop]::ChunkEnd)){& $progress 'Deleting' $false}
    }}catch{$e=$_.Exception;if($e -is [Management.Automation.MethodInvocationException] -and $e.InnerException){$e=$e.InnerException};$fatal=$e.Message}}
    if(-not $stopped -and -not $fatal){
        # Remove folders emptied by this cleanup, deepest first, through the same verified handle.
        # Never the root (must be strictly inside), never a link, never a folder that still has content.
        $length=[int64]0;$win32=0;$finalPath=''
        foreach($dir in @($listing.Directories|Sort-Object Length -Descending)){
            try{[void][CdsaSafeDelete]::TryDelete($dir,$rootFinal,$true,[ref]$length,[ref]$win32,[ref]$finalPath)}catch{}
        }
    }
    & $progress 'Done' $true
    $outcome=if($fatal){'Failed'}elseif($stopped){'Cancelled'}elseif($state.Failed -gt 0 -or $listing.InaccessibleFolders -gt 0){'Partial'}else{'Completed'}
    return [pscustomobject]@{Path=$root;Outcome=$outcome;Error=$fatal;PlannedFiles=$planned;ProcessedFiles=[int]$state.Processed;DeletedFiles=[int]$state.DeletedFiles;DeletedBytes=[int64]$state.DeletedBytes;RemovedBytes=[int64]$state.DeletedBytes;Failed=[int]$state.Failed;FailureSamples=$state.FailureSamples.ToArray();SkippedLinks=$listing.SkippedLinks;InaccessibleFolders=$listing.InaccessibleFolders;InaccessibleSamples=$listing.InaccessibleSamples.ToArray();VanishedFiles=[int]$state.Vanished;StoppedWhileListing=[bool]$listed.Stopped;Mode=$(if($fast){'Fast'}else{'PerFile'})}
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
        [scriptblock]$GetFreeSpace={param($p) Get-DefaultFreeSpace $p},
        # Fast mode (see Invoke-SafeCleanupLocation): the C# loop checks this signal before every file.
        $StopSignal=$null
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
            if(Test-SafeCleanupStopRequested $ShouldStop 'location' $StopSignal){$runOutcome='Cancelled';$stopReason=[string](& $GetStopReason);break}
            $estimate=$estimates[$target.Path.ToLowerInvariant()]
            $estimatedBytes=$null;$estimatedFiles=$null
            if($estimate){if($estimate.PSObject.Properties['EstimatedBytes']){$estimatedBytes=$estimate.EstimatedBytes};if($estimate.PSObject.Properties['EstimatedFiles']){$estimatedFiles=$estimate.EstimatedFiles}}
            $freeBefore=& $GetFreeSpace $target.Path
            Write-SafeCleanupAudit $HistoryDirectory ([pscustomobject]@{Event='LocationStarted';RunId=$RunId;Seq=$seq;Path=$target.Path;EstimatedBytes=$estimatedBytes;EstimatedFiles=$estimatedFiles;FreeBefore=$freeBefore})
            $location=$null;$locationError=''
            $index=$seq;$count=$selection.Targets.Count
            $progress={param($state) & $OnProgress ([pscustomobject]@{Seq=$index;Count=$count;Phase=$state.Phase;Final=$state.Final;Path=$state.Path;Processed=$state.Processed;Planned=$state.Planned;DeletedFiles=$state.DeletedFiles;DeletedBytes=$state.DeletedBytes;Failed=$state.Failed})}.GetNewClosure()
            try{$location=Invoke-SafeCleanupLocation -Path $target.Path -ShouldStop $ShouldStop -OnProgress $progress -StopSignal $StopSignal;if($location.Error){$locationError=$location.Error}}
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

Export-ModuleMember -Function New-SafeCleanupStopSignal,Test-SafeCleanupRunIdUsed,Test-NoLinkInChain,Resolve-SafeCleanupTarget,Get-SafeCleanupTargets,Get-SafeCleanupInventory,Measure-SafeCleanupLocation,Invoke-SafeCleanupLocation,Write-SafeCleanupAudit,Read-SafeCleanupAudit,Invoke-SafeCleanupRun,Get-SafeCleanupMutexName,Test-SafeCleanupRunning,Get-SafeCleanupRunSummaries,Format-SafeCleanupSize,Get-SafeCleanupRunReport,Get-UnreportedSafeCleanupRuns,Complete-SafeCleanupRunReport,Get-SafeCleanupAuditPath
