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
                    // The numeric code lets the results view classify the sample (in use, access denied) on any Windows language.
                    default: reason = "Windows refused the deletion (error " + win32 + "): " + new Win32Exception(win32).Message; break;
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
    # Phase timings (diagnostics only): where a location's time went, recorded in the audit.
    $phaseWatch=[Diagnostics.Stopwatch]::StartNew()
    $listed=Get-SafeCleanupListing $root $ShouldStop $StopSignal $SampleLimit;$listing=$listed.Listing
    $listSeconds=$phaseWatch.Elapsed.TotalSeconds;$phaseWatch.Restart()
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
    $deleteSeconds=$phaseWatch.Elapsed.TotalSeconds;$phaseWatch.Restart()
    if(-not $stopped -and -not $fatal){
        # Remove folders emptied by this cleanup, deepest first, through the same verified handle.
        # Never the root (must be strictly inside), never a link, never a folder that still has content.
        $length=[int64]0;$win32=0;$finalPath=''
        foreach($dir in @($listing.Directories|Sort-Object Length -Descending)){
            try{[void][CdsaSafeDelete]::TryDelete($dir,$rootFinal,$true,[ref]$length,[ref]$win32,[ref]$finalPath)}catch{}
        }
    }
    $folderSeconds=$phaseWatch.Elapsed.TotalSeconds
    & $progress 'Done' $true
    $outcome=if($fatal){'Failed'}elseif($stopped){'Cancelled'}elseif($state.Failed -gt 0 -or $listing.InaccessibleFolders -gt 0){'Partial'}else{'Completed'}
    return [pscustomobject]@{Path=$root;Outcome=$outcome;Error=$fatal;PlannedFiles=$planned;ProcessedFiles=[int]$state.Processed;DeletedFiles=[int]$state.DeletedFiles;DeletedBytes=[int64]$state.DeletedBytes;RemovedBytes=[int64]$state.DeletedBytes;Failed=[int]$state.Failed;FailureSamples=$state.FailureSamples.ToArray();SkippedLinks=$listing.SkippedLinks;InaccessibleFolders=$listing.InaccessibleFolders;InaccessibleSamples=$listing.InaccessibleSamples.ToArray();VanishedFiles=[int]$state.Vanished;StoppedWhileListing=[bool]$listed.Stopped;Mode=$(if($fast){'Fast'}else{'PerFile'})
        ListSeconds=[math]::Round($listSeconds,3);DeleteSeconds=[math]::Round($deleteSeconds,3);FolderSeconds=[math]::Round($folderSeconds,3);FolderCount=$listing.Directories.Count}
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
    $runWatch=[Diagnostics.Stopwatch]::StartNew();$runStartedAt=[datetime]::UtcNow.ToString('o')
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
            $locationWatch=[Diagnostics.Stopwatch]::StartNew()
            try{$location=Invoke-SafeCleanupLocation -Path $target.Path -ShouldStop $ShouldStop -OnProgress $progress -StopSignal $StopSignal;if($location.Error){$locationError=$location.Error}}
            catch{$locationError=$_.Exception.Message}
            $cleanSeconds=$locationWatch.Elapsed.TotalSeconds;$locationWatch.Restart()
            # After a stop, do not re-list the whole folder (that could take long); the remaining size is unknown.
            $after=if($location -and $location.Outcome -eq 'Cancelled'){[pscustomobject]@{Bytes=$null;Files=$null}}else{Measure-SafeCleanupLocation $target.Path}
            $measureSeconds=$locationWatch.Elapsed.TotalSeconds
            $freeAfter=& $GetFreeSpace $target.Path
            $field={param($name,$default) if($location -and $location.PSObject.Properties[$name]){$location.$name}else{$default}}
            $record=[pscustomobject]@{Event='LocationFinished';RunId=$RunId;Seq=$seq;Path=$target.Path
                Outcome=$(if($location){$location.Outcome}elseif($locationError -in @($script:RefusedNotApproved,$script:RefusedMissing)){'Refused'}else{'Failed'})
                EstimatedBytes=$estimatedBytes;EstimatedFiles=$estimatedFiles
                DeletedFiles=$(if($location){$location.DeletedFiles}else{0});DeletedBytes=$(if($location){$location.DeletedBytes}else{[int64]0})
                FailedFiles=$(if($location){$location.Failed}else{0});FailureSamples=$(if($location){$location.FailureSamples}else{@()})
                SkippedLinks=$(if($location){$location.SkippedLinks}else{0});InaccessibleFolders=$(if($location){$location.InaccessibleFolders}else{0})
                VanishedFiles=$(if($location){$location.VanishedFiles}else{0});RemainingBytes=$after.Bytes;RemainingFiles=$after.Files
                FreeBefore=$freeBefore;FreeAfter=$freeAfter;FreeSpaceChange=$(if($null -ne $freeBefore -and $null -ne $freeAfter){[int64]$freeAfter-[int64]$freeBefore}else{$null});Error=$locationError
                InaccessibleSamples=@(& $field 'InaccessibleSamples' @());DurationSeconds=[math]::Round($cleanSeconds+$measureSeconds,3)
                ListSeconds=(& $field 'ListSeconds' $null);DeleteSeconds=(& $field 'DeleteSeconds' $null);FolderSeconds=(& $field 'FolderSeconds' $null);MeasureSeconds=[math]::Round($measureSeconds,3)}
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
            StartedAt=$runStartedAt;DurationSeconds=[math]::Round($runWatch.Elapsed.TotalSeconds,3)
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

# ---------------- Results view (read-only presentation of a finished or interrupted run) ----------------

function Split-SafeCleanupSample([string]$Sample){
    # "<path> : <reason>". Paths cannot contain ':' after the drive letter, so the first " : " is the separator.
    $i=$Sample.IndexOf(' : ');if($i -lt 0){return [pscustomobject]@{Path=$Sample;Reason=''}}
    return [pscustomobject]@{Path=$Sample.Substring(0,$i);Reason=$Sample.Substring($i+3)}
}

function Get-SafeCleanupFailureCategory([string]$Sample){
    # Classifies one recorded failure sample. The Windows error code (recorded since 1.6.0) is used when present; the
    # app's own safety reasons are matched by their exact wording; older English samples fall back to Windows' own
    # message. Anything else is Unknown, never a guess.
    $reason=(Split-SafeCleanupSample $Sample).Reason
    if($reason -match '\(error (\d+)\)'){
        # 32 sharing violation, 33 lock violation, 1224 file mapped in memory (all: another app has it open); 5 access denied.
        switch([int]$matches[1]){32{return 'InUse'}33{return 'InUse'}1224{return 'InUse'}5{return 'AccessDenied'}default{return 'Unknown'}}
    }
    if($reason -match 'replaced by a link after listing|became a link after listing|outside the approved|changed type after listing'){return 'SafetySkip'}
    if($reason -like '*being used by another process*' -or $reason -like '*locked a portion*' -or $reason -like '*user-mapped section open*'){return 'InUse'}
    if($reason -like '*Access is denied*'){return 'AccessDenied'}
    return 'Unknown'
}

function Get-SafeCleanupDisplayPath([string]$Path){
    # Display only: shortens the current user's folders to their familiar names (%LOCALAPPDATA%, %APPDATA%, %USERPROFILE%).
    foreach($pair in @(@('LOCALAPPDATA',$env:LOCALAPPDATA),@('APPDATA',$env:APPDATA),@('USERPROFILE',$env:USERPROFILE))){
        $root=[string]$pair[1];if(-not $root){continue};$root=$root.TrimEnd('\')
        if($Path.Equals($root,[StringComparison]::OrdinalIgnoreCase) -or $Path.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase)){return '%'+$pair[0]+'%'+$Path.Substring($root.Length)}
    }
    return $Path
}

function Get-SafeCleanupResultView {
    # Builds everything the results card shows from data the run already recorded: the worker's Result.json
    # (RunFinished + Locations + Rejected) or, for a run the app did not see finish, the audit summary. Pure function:
    # no I/O. Reason counts come only from the recorded samples (at most 20 per location), so they are presented as
    # examples, never as totals for the whole run.
    param($Finished,[object[]]$Locations=@(),$Started=$null,[object[]]$OpenLocations=@(),[object[]]$Rejected=@(),[string]$DetailsFolder='')
    $prop={param($o,$n) if($null -ne $o -and $o.PSObject.Properties[$n]){$o.$n}else{$null}}
    $n0={param($v) ('{0:N0}' -f [int64]$v)}
    $files={param($v,$noun='file') if([int64]$v -eq 1){"1 $noun"}else{"$(& $n0 $v) ${noun}s"}}
    $locs=@($Locations|Where-Object{$_})
    $open=@($OpenLocations|Where-Object{$_})
    [int64]$deletedBytes=0;[int64]$deletedFiles=0;[int64]$failed=0;[int64]$links=0;[int64]$unreadable=0;[int64]$vanished=0
    foreach($l in $locs){$deletedBytes+=[int64](& $prop $l 'DeletedBytes');$deletedFiles+=[int64](& $prop $l 'DeletedFiles');$failed+=[int64](& $prop $l 'FailedFiles');$links+=[int64](& $prop $l 'SkippedLinks');$unreadable+=[int64](& $prop $l 'InaccessibleFolders');$vanished+=[int64](& $prop $l 'VanishedFiles')}
    # The finish record's own totals win: they include a location whose audit record could not be written.
    if($Finished -and $null -ne (& $prop $Finished 'DeletedFiles')){$deletedFiles=[int64]$Finished.DeletedFiles;$deletedBytes=[int64]$Finished.DeletedBytes;if($null -ne (& $prop $Finished 'FailedFiles')){$failed=[int64]$Finished.FailedFiles}}
    $runOutcome=if($Finished){[string](& $prop $Finished 'Outcome')}else{'Interrupted'}
    $kind=switch($runOutcome){'Completed'{'Completed'}'Partial'{'Remaining'}'Cancelled'{'Stopped'}'Interrupted'{'Interrupted'}default{'Failed'}}
    # A run can finish "Completed" with skipped links only; links are intentional, not remaining work.
    $title=switch($kind){'Completed'{'Cleanup completed'}'Remaining'{'Cleanup completed - some items remain'}'Stopped'{'Cleanup stopped'}'Interrupted'{'Cleanup interrupted - result partly unknown'}default{'Cleanup failed'}}
    $tone=switch($kind){'Completed'{'Good'}'Remaining'{'Warning'}'Stopped'{'Neutral'}default{'Bad'}}
    # Locations that were requested but not cleaned: refused at action time (a row with Outcome Refused) or rejected
    # before the run (Result.json "Rejected"; duplicates of another selection are not a problem and are left out).
    $refused=@($locs|Where-Object{(& $prop $_ 'Outcome') -eq 'Refused'})
    $rejectedReal=@($Rejected|Where-Object{$_ -and [string](& $prop $_ 'Reason') -notlike 'Already covered*'})
    # Locations the run planned but never reached (stop, failure or interruption before them).
    $finishedPaths=@($locs|ForEach-Object{([string]$_.Path).ToLowerInvariant()})+@($open|ForEach-Object{([string]$_.Path).ToLowerInvariant()})
    $notStarted=@(@(& $prop $Started 'Locations')|Where-Object{$_ -and ([string]$_).ToLowerInvariant() -notin $finishedPaths}|ForEach-Object{[string]$_})
    # Timing
    $duration=$null;$d=& $prop $Finished 'DurationSeconds';if($null -ne $d){$duration=[double]$d}
    $parse={param($s) $p=[datetime]::MinValue;if($s -and [datetime]::TryParse([string]$s,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind,[ref]$p)){return $p};return $null}
    $startedAt=& $parse (& $prop $Finished 'StartedAt');if(-not $startedAt){$startedAt=& $parse (& $prop $Started 'When')}
    $finishedAt=& $parse (& $prop $Finished 'When')
    if($null -eq $duration -and $startedAt -and $finishedAt){$duration=($finishedAt-$startedAt).TotalSeconds}
    if($null -ne $duration -and $duration -lt 0){$duration=$null}  # a clock change; unknown rather than negative
    $durationText=if($null -eq $duration){'Unknown'}else{$t=[TimeSpan]::FromSeconds([math]::Round($duration));if($t.TotalHours -ge 1){'{0}h {1}m {2}s' -f [int][math]::Floor($t.TotalHours),$t.Minutes,$t.Seconds}elseif($t.TotalMinutes -ge 1){'{0}m {1}s' -f $t.Minutes,$t.Seconds}else{'{0}s' -f [int]$t.TotalSeconds}}
    $perSecond=if($duration -and $duration -gt 0){[math]::Round($deletedFiles/$duration)}else{0}
    $rate=if($perSecond -ge 2){"about $(& $n0 $perSecond) files per second"}else{''}
    $free=& $prop $Finished 'FreeSpaceChange';$estimate=& $prop $Finished 'EstimatedBytes'
    $freeText=if($null -eq $free){'Unknown'}elseif([int64]$free -ge 0){'+'+(Format-SafeCleanupSize ([int64]$free))}else{Format-SafeCleanupSize ([int64]$free)}
    # Per-location rows
    $rows=@(foreach($l in $locs){
        $remaining=& $prop $l 'RemainingBytes';$remainingFiles=& $prop $l 'RemainingFiles'
        $lo=[string](& $prop $l 'Outcome')
        [pscustomobject]@{Path=(Get-SafeCleanupDisplayPath ([string]$l.Path));FullPath=[string]$l.Path
            Result=switch($lo){'Completed'{'Cleaned'}'Partial'{'Items remain'}'Cancelled'{'Stopped'}'Refused'{'Not cleaned (refused)'}default{'Failed'}}
            Deleted="$(& $files (& $prop $l 'DeletedFiles')) ($(Format-SafeCleanupSize ([int64](& $prop $l 'DeletedBytes'))))"
            Remaining=$(if($null -eq $remaining){'Not measured (stopped)'}else{"$(Format-SafeCleanupSize ([int64]$remaining)) in $(& $files $remainingFiles)"})
            Failed=(& $n0 (& $prop $l 'FailedFiles'));Links=(& $n0 (& $prop $l 'SkippedLinks'))
            Time=$(if($null -ne (& $prop $l 'DurationSeconds')){'{0:N1} s' -f [double]$l.DurationSeconds}else{''})}
    })
    foreach($o in $open){$rows+=[pscustomobject]@{Path=(Get-SafeCleanupDisplayPath ([string]$o.Path));FullPath=[string]$o.Path;Result='Unknown (in progress when interrupted)';Deleted='Unknown';Remaining='Unknown';Failed='Unknown';Links='Unknown';Time=''}}
    foreach($p in $notStarted){$rows+=[pscustomobject]@{Path=(Get-SafeCleanupDisplayPath $p);FullPath=$p;Result='Not reached';Deleted='0 files';Remaining='Not touched';Failed='0';Links='0';Time=''}}
    # Failure examples, classified; plus unreadable folders (their own category, counted exactly).
    $labels=@{InUse='In use by another app';AccessDenied='Access denied';SafetySkip='Skipped for safety (changed during cleanup)';Unknown='Unknown cause'}
    $examples=[Collections.Generic.List[object]]::new()
    foreach($l in $locs){
        # Only text samples count: an empty list can come back from JSON as an empty object ({}).
        foreach($s in @(& $prop $l 'FailureSamples')){if($s -isnot [string] -or -not $s){continue};$parts=Split-SafeCleanupSample ([string]$s);$cat=Get-SafeCleanupFailureCategory ([string]$s)
            $detail=$parts.Reason -replace '^Windows refused the deletion \(error (\d+)\): ','Error $1: ' -replace '^Windows refused the deletion: ',''
            $examples.Add([pscustomobject]@{Category=$cat;Label=$labels[$cat];Path=(Get-SafeCleanupDisplayPath $parts.Path);FullPath=$parts.Path;Detail=$detail})}
        foreach($s in @(& $prop $l 'InaccessibleSamples')){if($s -isnot [string] -or -not $s){continue};$parts=Split-SafeCleanupSample ([string]$s);$examples.Add([pscustomobject]@{Category='Unreadable';Label='Folder could not be read';Path=(Get-SafeCleanupDisplayPath $parts.Path);FullPath=$parts.Path;Detail=$parts.Reason})}
    }
    $fileExamples=@($examples|Where-Object Category -ne 'Unreadable')
    $counts=[ordered]@{};foreach($c in 'InUse','AccessDenied','SafetySkip','Unknown'){$k=@($fileExamples|Where-Object Category -eq $c).Count;if($k){$counts[$c]=$k}}
    $reasonLines=[Collections.Generic.List[string]]::new()
    if($failed -gt 0){
        $reasonLines.Add("$(& $files $failed) could not be removed and were left in place.")
        if($fileExamples.Count){
            $parts=@($counts.Keys|ForEach-Object{"$($counts[$_]) $($labels[$_].ToLowerInvariant())"})
            $reasonLines.Add("Recorded examples ($($fileExamples.Count) of $(& $n0 $failed)): "+($parts -join ', ')+'. Up to 20 examples are kept per location, so they show which causes occurred, not how many files each cause affected.')
        }else{$reasonLines.Add('No examples were recorded for this run.')}
    }
    if($unreadable -gt 0){$reasonLines.Add("$(& $files $unreadable 'folder') could not be read, so their contents were left alone.")}
    foreach($r in $refused){$reasonLines.Add("Not cleaned: $(Get-SafeCleanupDisplayPath ([string]$r.Path)) - $([string](& $prop $r 'Error'))".TrimEnd(' ','-'))}
    foreach($r in $rejectedReal){$p=[string](& $prop $r 'Requested');if(-not $p){$p=[string](& $prop $r 'Path')};$reasonLines.Add("Not cleaned: $(Get-SafeCleanupDisplayPath $p) - $([string](& $prop $r 'Reason'))")}
    if($notStarted.Count){$reasonLines.Add("$(& $files $notStarted.Count 'location') not reached before the run ended; nothing was touched there.")}
    if($links -gt 0){$reasonLines.Add("$(& $files $links 'link') skipped on purpose. A link points to another folder; following it could delete files outside the approved location, so links are never followed or removed.")}
    if($vanished -gt 0){$reasonLines.Add("$(& $files $vanished) already gone when their turn came (removed by their own app).")}
    # Next actions
    $actions=[Collections.Generic.List[string]]::new()
    switch($kind){
        'Stopped'{$why=[string](& $prop $Finished 'StopReason');$actions.Add("Stopped$(if($why){" ($why)"}) after the current file. Files already deleted stay deleted; nothing else was touched and nothing resumes automatically. Choose Review again to continue with what is left.")}
        'Failed'{$actions.Add("Cleanup stopped because of an error: $([string](& $prop $Finished 'Error')) Files already deleted stay deleted. Open the details folder, then choose Review again when ready.")}
        'Interrupted'{$actions.Add('The app or PC stopped before the result was recorded. Amounts marked Unknown cannot be known. Nothing resumes automatically; run a new analysis and review before cleaning again.')}
    }
    if($counts.Contains('InUse')){$actions.Add('Close the apps that use these files (for example browsers, chat or sync apps), then choose Review again. Files in use are normal in Temp, and apps often recreate them.')}
    if($counts.Contains('AccessDenied')){$actions.Add('Files protected by Windows or their app are left alone. The app never changes permissions or runs as administrator to remove them.')}
    if($counts.Contains('SafetySkip')){$actions.Add('Some items changed while cleanup ran and were skipped for safety. Run a new analysis before cleaning these locations again.')}
    if($counts.Contains('Unknown') -or ($failed -gt 0 -and -not $fileExamples.Count)){$actions.Add('For other causes, open the details folder; the audit lists the recorded examples.')}
    if($refused.Count -or $rejectedReal.Count){$actions.Add('Locations that were not cleaned were refused by the safety checks (for example the folder no longer exists or is not an approved location). Run a new analysis to see the current list.')}
    if($unreadable -gt 0){$actions.Add('Folders that cannot be read are skipped; the app does not change their permissions.')}
    if($kind -eq 'Completed' -and -not $actions.Count){$actions.Add('Nothing else to do. Caches and temporary files grow back over time; run a new analysis later to check again.')}
    $notes=[Collections.Generic.List[string]]::new()
    if($null -ne $estimate){$notes.Add("The review estimated $(Format-SafeCleanupSize ([int64]$estimate)) before cleanup. Actual results differ when files are in use, change or are added while cleanup runs.")}
    if($null -ne $free -and $deletedBytes -gt 0){$notes.Add('Free space is measured on the drive before and after, so other programs writing at the same time change it, and small files use whole disk blocks. It is shown separately from the size deleted.')}
    # Review again: every location with something (possibly) left, plus locations never reached. Refused ones are left
    # out; the worker would refuse them again.
    $retry=[Collections.Generic.List[string]]::new()
    foreach($l in $locs){$r=& $prop $l 'RemainingBytes';$rf=& $prop $l 'RemainingFiles';if((& $prop $l 'Outcome') -ne 'Refused' -and ($null -eq $r -or [int64]$r -gt 0 -or ($null -ne $rf -and [int64]$rf -gt 0))){$retry.Add([string]$l.Path)}}
    foreach($o in $open){$retry.Add([string]$o.Path)}
    foreach($p in $notStarted){$retry.Add($p)}
    # Headline and the "left" tile describe what actually happened.
    $deletedPart="$(& $files $deletedFiles) deleted ($(Format-SafeCleanupSize $deletedBytes))$(if($null -ne $duration){" in $durationText"})"
    $leftParts=@()
    if($failed -gt 0){$leftParts+="$(& $files $failed) could not be removed"}
    if($unreadable -gt 0){$leftParts+="$(& $files $unreadable 'folder') could not be read"}
    if(($refused.Count+$rejectedReal.Count) -gt 0){$leftParts+="$(& $files ($refused.Count+$rejectedReal.Count) 'location') not cleaned"}
    $headline=switch($kind){
        'Completed'{"$deletedPart."}
        'Remaining'{"$deletedPart$(if($leftParts.Count){'; '+($leftParts -join '; ')})."}
        'Stopped'{"Stopped safely after $(& $files $deletedFiles) ($(Format-SafeCleanupSize $deletedBytes))."}
        'Interrupted'{if($open.Count){if($deletedFiles -gt 0){"At least $(& $files $deletedFiles) ($(Format-SafeCleanupSize $deletedBytes)) deleted; how much was deleted in the interrupted location is unknown."}else{'How much was deleted in the interrupted location is unknown.'}}else{"At least $(& $files $deletedFiles) ($(Format-SafeCleanupSize $deletedBytes)) deleted before the interruption."}}
        default{"$(& $files $deletedFiles) ($(Format-SafeCleanupSize $deletedBytes)) deleted before the error."}
    }
    $tile=switch($kind){
        'Stopped'{@('LEFT FOR LATER','Not all reached','files not yet reached were not touched')}
        'Failed'{@('LEFT FOR LATER','Not all reached','files not yet reached were not touched')}
        'Interrupted'{@('LEFT FOR LATER','Unknown','the interrupted location was not re-measured')}
        default{@('COULD NOT BE REMOVED',(& $n0 $failed),$(if($failed -eq 1){'file left in place'}else{'files left in place'}))}
    }
    return [pscustomobject]@{Kind=$kind;Title=$title;Tone=$tone;Headline=$headline
        FinishedText=$(if($finishedAt){'Finished '+$finishedAt.ToLocalTime().ToString('yyyy-MM-dd HH:mm')}elseif($startedAt){'Started '+$startedAt.ToLocalTime().ToString('yyyy-MM-dd HH:mm')}else{''})
        DeletedFilesText=$(if($kind -eq 'Interrupted' -and $open.Count){if($deletedFiles -gt 0){'At least '+(& $files $deletedFiles)}else{'Unknown'}}else{& $files $deletedFiles})
        DeletedBytesText=$(if($kind -eq 'Interrupted' -and $open.Count -and $deletedFiles -eq 0){'unknown amount'}else{Format-SafeCleanupSize $deletedBytes});DurationText=$durationText;RateText=$rate;FreeText=$freeText
        EstimateText=$(if($null -ne $estimate){Format-SafeCleanupSize ([int64]$estimate)}else{'Not available'})
        RemainingFilesText=(& $n0 $failed);LeftTileLabel=$tile[0];LeftTileValue=$tile[1];LeftTileNote=$tile[2]
        Locations=$rows;Reasons=$reasonLines.ToArray();Actions=$actions.ToArray();Notes=$notes.ToArray()
        Examples=$examples.ToArray();ExampleCounts=$counts;RetryPaths=$retry.ToArray();DetailsFolder=$DetailsFolder
        DeletedFiles=$deletedFiles;DeletedBytes=$deletedBytes;FailedFiles=$failed;SkippedLinks=$links;UnreadableFolders=$unreadable;DurationSeconds=$duration}
}

Export-ModuleMember -Function Get-SafeCleanupFailureCategory,Get-SafeCleanupResultView,Split-SafeCleanupSample,New-SafeCleanupStopSignal,Test-SafeCleanupRunIdUsed,Test-NoLinkInChain,Resolve-SafeCleanupTarget,Get-SafeCleanupTargets,Get-SafeCleanupInventory,Measure-SafeCleanupLocation,Invoke-SafeCleanupLocation,Write-SafeCleanupAudit,Read-SafeCleanupAudit,Invoke-SafeCleanupRun,Get-SafeCleanupMutexName,Test-SafeCleanupRunning,Get-SafeCleanupRunSummaries,Format-SafeCleanupSize,Get-SafeCleanupRunReport,Get-UnreportedSafeCleanupRuns,Complete-SafeCleanupRunReport,Get-SafeCleanupAuditPath
