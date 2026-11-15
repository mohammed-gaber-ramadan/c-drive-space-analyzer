#requires -Version 5.1
# Single-pass scan inventory (1.6.4). Read-only.
#
# One traversal per in-scope root records, for every folder, its own file bytes/count, its child folders and whether it
# could be listed. Folder totals, known-location sizes, drill-down children, the exhaustive folder tree and the
# large-file list are all derived from this one inventory, so no subtree is read more than once per scan.
#
# The inventory lives in memory for one scan only and is never deletion authority: Safe Cleanup re-reads and
# re-validates the filesystem itself (Modules\SafeCleanup.psm1). Memory is one record per folder, not per file.
#
# Rules kept from the previous engine:
#  - Folder links (junctions, symbolic links, cloud placeholders with the reparse attribute) below a root are never
#    followed. A root itself is measured as given, as before.
#  - Every file directly in a listed folder counts toward its size (hidden/system included); file links count with
#    their own (link) size, and are excluded from the large-file list.
#  - A folder that cannot be listed counts as one access issue and contributes 0 bytes.
# Differences (intentional):
#  - Each inaccessible folder is counted once per scan, not once per overlapping measurement.
#  - Sizes come from the directory listing itself, so per-file attribute reads (and their failures) are gone.
#  - Paths longer than 260 characters are listed through the \\?\ prefix instead of failing.
Set-StrictMode -Version Latest

if(-not ('CdsaScanInventory' -as [type])){Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;

public sealed class CdsaLargeFile {
    public string Path; public string Name; public long Length; public long LastWriteFileTime;
}

public sealed class CdsaScanInventory {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct FindData {
        public uint Attributes; public System.Runtime.InteropServices.ComTypes.FILETIME Created;
        public System.Runtime.InteropServices.ComTypes.FILETIME Accessed; public System.Runtime.InteropServices.ComTypes.FILETIME Written;
        public uint SizeHigh; public uint SizeLow; public uint Reserved0; public uint Reserved1;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string Name;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)] public string AlternateName;
    }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr FindFirstFileExW(string name, int infoLevel, out FindData data, int searchOp, IntPtr filter, int flags);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool FindNextFileW(IntPtr handle, out FindData data);
    [DllImport("kernel32.dll")]
    static extern bool FindClose(IntPtr handle);
    const uint Directory = 0x10, ReparsePoint = 0x400;
    static readonly IntPtr Invalid = new IntPtr(-1);

    // One record per folder, stored in parallel lists. A child is always created after its parent.
    readonly List<int> parent = new List<int>(); readonly List<string> name = new List<string>();
    readonly List<long> directBytes = new List<long>(); readonly List<int> directFiles = new List<int>();
    readonly List<long> totalBytes = new List<long>(); readonly List<long> totalFiles = new List<long>();
    readonly List<int> issues = new List<int>(); readonly List<int> subtreeIssues = new List<int>();
    readonly List<int> firstChild = new List<int>(); readonly List<int> lastChild = new List<int>(); readonly List<int> nextSibling = new List<int>();
    readonly List<string> rootKeys = new List<string>(); readonly List<int> rootNodes = new List<int>();

    struct Work { public int Node; public string IoPath; public string DisplayPath; public string Key; public bool InLarge; }
    readonly Stack<Work> stack = new Stack<Work>();
    readonly HashSet<string> largeRoots;
    readonly long largeMinimum; readonly int largeLimit;
    readonly List<CdsaLargeFile> large = new List<CdsaLargeFile>();
    bool finished;

    public long FoldersListed, FilesSeen, BytesSeen, AccessIssues;
    public string CurrentRoot = "";

    public CdsaScanInventory(long largeFileMinimumBytes, int largeFileLimit, string[] largeFileRootKeys) {
        largeMinimum = largeFileMinimumBytes; largeLimit = Math.Max(1, largeFileLimit);
        largeRoots = new HashSet<string>(largeFileRootKeys ?? new string[0], StringComparer.OrdinalIgnoreCase);
    }

    public int Count { get { return parent.Count; } }
    public bool IsDone { get { return stack.Count == 0; } }
    // Lower bound of the inventory's managed memory (records plus folder names), for reporting. List growth and
    // copies made while lists grow can add roughly as much again at peak.
    public long EstimatedBytes { get { long b = (long)parent.Count * 64; for (int i = 0; i < name.Count; i++) { b += 24 + 2L * name[i].Length; } return b; } }

    int NewNode(int parentNode, string folderName) {
        int i = parent.Count;
        parent.Add(parentNode); name.Add(folderName); directBytes.Add(0); directFiles.Add(0); totalBytes.Add(0); totalFiles.Add(0);
        issues.Add(0); subtreeIssues.Add(0); firstChild.Add(-1); lastChild.Add(-1); nextSibling.Add(-1);
        if (parentNode >= 0) { if (lastChild[parentNode] < 0) { firstChild[parentNode] = i; } else { nextSibling[lastChild[parentNode]] = i; } lastChild[parentNode] = i; }
        return i;
    }

    static string IoPathFor(string key) {
        if (key.StartsWith(@"\\?\")) { return key; }
        if (key.StartsWith(@"\\")) { return @"\\?\UNC\" + key.Substring(2); }
        return @"\\?\" + key;
    }
    static string Join(string left, string right) {
        return (left.EndsWith(@"\") || left.EndsWith("/")) ? left + right : left + @"\" + right;
    }

    // Adds a root to walk. displayPath is the caller's spelling (kept in reported paths); key is its normalized full path.
    public int AddRoot(string displayPath, string key, bool inLarge) {
        if (finished) { throw new InvalidOperationException("The inventory is already finished."); }
        int node = NewNode(-1, displayPath);
        rootKeys.Add(key); rootNodes.Add(node);
        Work w = new Work(); w.Node = node; w.IoPath = IoPathFor(key); w.DisplayPath = displayPath; w.Key = key; w.InLarge = inLarge || largeRoots.Contains(key);
        stack.Push(w);
        return node;
    }

    // Lists folders until the time budget is used. Returns true when every root has been walked.
    public bool Step(int budgetMilliseconds) {
        Stopwatch watch = Stopwatch.StartNew();
        while (stack.Count > 0) {
            Work w = stack.Pop();
            ListFolder(w);
            if (watch.ElapsedMilliseconds >= budgetMilliseconds) { break; }
        }
        return stack.Count == 0;
    }

    void ListFolder(Work w) {
        CurrentRoot = w.DisplayPath;
        FindData data;
        IntPtr handle = FindFirstFileExW(Join(w.IoPath, "*"), 1, out data, 0, IntPtr.Zero, 2);
        if (handle == Invalid) {
            int error = Marshal.GetLastWin32Error();
            // 2 = no entries (a drive root has no "." entry); anything else means the folder could not be listed.
            if (error != 2 && error != 18) { issues[w.Node]++; AccessIssues++; }
            return;
        }
        FoldersListed++;
        List<Work> children = null;
        try {
            do {
                string n = data.Name;
                if (n == "." || n == "..") { continue; }
                if ((data.Attributes & Directory) != 0) {
                    if ((data.Attributes & ReparsePoint) != 0) { continue; }
                    int child = NewNode(w.Node, n);
                    Work c = new Work(); c.Node = child; c.IoPath = Join(w.IoPath, n); c.DisplayPath = Join(w.DisplayPath, n); c.Key = Join(w.Key, n);
                    c.InLarge = w.InLarge || (largeRoots.Count > 0 && largeRoots.Contains(c.Key));
                    if (children == null) { children = new List<Work>(); }
                    children.Add(c);
                } else {
                    long length = ((long)data.SizeHigh << 32) | data.SizeLow;
                    directBytes[w.Node] += length; directFiles[w.Node]++; FilesSeen++; BytesSeen += length;
                    if (w.InLarge && length >= largeMinimum && (data.Attributes & ReparsePoint) == 0) {
                        CdsaLargeFile f = new CdsaLargeFile(); f.Path = Join(w.DisplayPath, n); f.Name = n; f.Length = length;
                        f.LastWriteFileTime = ((long)(uint)data.Written.dwHighDateTime << 32) | (uint)data.Written.dwLowDateTime;
                        large.Add(f);
                        if (large.Count > largeLimit * 3) { TrimLarge(); }
                    }
                }
            } while (FindNextFileW(handle, out data));
            // 18 = no more files. Any other error ended the listing early, so the folder is only partly measured.
            int last = Marshal.GetLastWin32Error();
            if (last != 18) { issues[w.Node]++; AccessIssues++; }
        } finally { FindClose(handle); }
        // Push in reverse so folders are listed in directory order (only affects progress, not results).
        if (children != null) { for (int i = children.Count - 1; i >= 0; i--) { stack.Push(children[i]); } }
    }

    void TrimLarge() {
        List<CdsaLargeFile> sorted = SortLarge();
        large.Clear(); for (int i = 0; i < Math.Min(largeLimit, sorted.Count); i++) { large.Add(sorted[i]); }
    }
    List<CdsaLargeFile> SortLarge() {
        // Stable: equal sizes keep discovery order.
        List<KeyValuePair<int, CdsaLargeFile>> keyed = new List<KeyValuePair<int, CdsaLargeFile>>();
        for (int i = 0; i < large.Count; i++) { keyed.Add(new KeyValuePair<int, CdsaLargeFile>(i, large[i])); }
        keyed.Sort(delegate (KeyValuePair<int, CdsaLargeFile> a, KeyValuePair<int, CdsaLargeFile> b) { int c = b.Value.Length.CompareTo(a.Value.Length); return c != 0 ? c : a.Key.CompareTo(b.Key); });
        List<CdsaLargeFile> result = new List<CdsaLargeFile>(); foreach (KeyValuePair<int, CdsaLargeFile> k in keyed) { result.Add(k.Value); }
        return result;
    }

    // Computes recursive totals once every root has been walked. Children always have higher indices than parents.
    public void Finish() {
        if (stack.Count > 0) { throw new InvalidOperationException("The walk is not complete."); }
        if (finished) { return; }
        for (int i = 0; i < parent.Count; i++) { totalBytes[i] = directBytes[i]; totalFiles[i] = directFiles[i]; subtreeIssues[i] = issues[i]; }
        for (int i = parent.Count - 1; i >= 0; i--) {
            int p = parent[i];
            if (p >= 0) { totalBytes[p] += totalBytes[i]; totalFiles[p] += totalFiles[i]; subtreeIssues[p] += subtreeIssues[i]; }
        }
        finished = true;
    }

    // Allows adding another root after Finish() (a measured folder outside every walked area); Finish() recomputes.
    public void Reopen() { finished = false; }

    // Finds the folder for a normalized full path, or -1 when it is not in the inventory (not walked, missing, or
    // reached only through a link).
    public int Find(string key) {
        int best = -1; int bestLength = -1;
        for (int r = 0; r < rootKeys.Count; r++) {
            string rk = rootKeys[r];
            bool within = string.Equals(key, rk, StringComparison.OrdinalIgnoreCase) ||
                (key.Length > rk.Length && key.StartsWith(rk, StringComparison.OrdinalIgnoreCase) && (rk.EndsWith(@"\") || key[rk.Length] == '\\'));
            if (within && rk.Length > bestLength) { best = r; bestLength = rk.Length; }
        }
        if (best < 0) { return -1; }
        int node = rootNodes[best];
        string rest = key.Substring(bestLength).Trim('\\');
        if (rest.Length == 0) { return node; }
        foreach (string part in rest.Split('\\')) {
            int match = -1;
            for (int c = firstChild[node]; c >= 0; c = nextSibling[c]) { if (string.Equals(name[c], part, StringComparison.OrdinalIgnoreCase)) { match = c; break; } }
            if (match < 0) { return -1; }
            node = match;
        }
        return node;
    }

    void RequireFinished() { if (!finished) { throw new InvalidOperationException("Call Finish() first."); } }
    public long TotalBytes(int node) { RequireFinished(); return totalBytes[node]; }
    public long TotalFiles(int node) { RequireFinished(); return totalFiles[node]; }
    public int SubtreeIssues(int node) { RequireFinished(); return subtreeIssues[node]; }
    public string Name(int node) { return name[node]; }
    public int Parent(int node) { return parent[node]; }
    // Child folders (links excluded) in directory-listing order.
    public int[] Children(int node) {
        List<int> list = new List<int>(); for (int c = firstChild[node]; c >= 0; c = nextSibling[c]) { list.Add(c); } return list.ToArray();
    }
    // The largest child folders, biggest first; equal sizes keep directory-listing order.
    public int[] LargestChildren(int node, int count) {
        RequireFinished();
        int[] kids = Children(node);
        List<KeyValuePair<int, int>> keyed = new List<KeyValuePair<int, int>>(); for (int i = 0; i < kids.Length; i++) { keyed.Add(new KeyValuePair<int, int>(i, kids[i])); }
        keyed.Sort(delegate (KeyValuePair<int, int> a, KeyValuePair<int, int> b) { int c = totalBytes[b.Value].CompareTo(totalBytes[a.Value]); return c != 0 ? c : a.Key.CompareTo(b.Key); });
        int n = Math.Min(count, keyed.Count); int[] result = new int[n]; for (int i = 0; i < n; i++) { result[i] = keyed[i].Value; } return result;
    }
    // Reported path of a folder: its root's spelling followed by the on-disk folder names.
    public string DisplayPath(int node) {
        List<string> parts = new List<string>(); int n = node;
        while (parent[n] >= 0) { parts.Add(name[n]); n = parent[n]; }
        string path = name[n]; for (int i = parts.Count - 1; i >= 0; i--) { path = Join(path, parts[i]); }
        return path;
    }
    // Folders under a root whose total is at least the minimum, largest first (exhaustive folder tree).
    public int[] FoldersAtLeast(int rootNode, long minimum) {
        RequireFinished();
        List<int> found = new List<int>(); Stack<int> s = new Stack<int>(); s.Push(rootNode);
        while (s.Count > 0) { int n = s.Pop(); if (totalBytes[n] >= minimum) { found.Add(n); } for (int c = firstChild[n]; c >= 0; c = nextSibling[c]) { s.Push(c); } }
        List<KeyValuePair<int, int>> keyed = new List<KeyValuePair<int, int>>(); for (int i = 0; i < found.Count; i++) { keyed.Add(new KeyValuePair<int, int>(i, found[i])); }
        keyed.Sort(delegate (KeyValuePair<int, int> a, KeyValuePair<int, int> b) { int c = totalBytes[b.Value].CompareTo(totalBytes[a.Value]); return c != 0 ? c : a.Key.CompareTo(b.Key); });
        int[] result = new int[keyed.Count]; for (int i = 0; i < keyed.Count; i++) { result[i] = keyed[i].Value; } return result;
    }
    public CdsaLargeFile[] LargeFiles() { List<CdsaLargeFile> s = SortLarge(); if (s.Count > largeLimit) { s.RemoveRange(largeLimit, s.Count - largeLimit); } return s.ToArray(); }
}
'@}

function ConvertTo-ScanKey {
    # Normalized full path used for containment and lookups (no trailing separator except on a drive root).
    param([string]$Path)
    if([string]::IsNullOrWhiteSpace($Path)){return $null}
    try{$full=[IO.Path]::GetFullPath($Path.Trim().Trim('"'))}catch{return $null}
    if($full.Length -gt 3 -and $full.EndsWith('\')){$full=$full.TrimEnd('\')}
    return $full
}

function Test-ScanKeyWithin {
    param([string]$Key,[string]$RootKey)
    if($Key -ieq $RootKey){return $true}
    $prefix=if($RootKey.EndsWith('\')){$RootKey}else{$RootKey+'\'}
    return $Key.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)
}

function Get-ScanRootCover {
    # Smallest set of folders whose subtrees cover every requested path (each area is walked once).
    # Input: objects with Path (caller spelling) and Key. Output keeps the first spelling seen for each kept key.
    param([object[]]$Items)
    $kept=[Collections.Generic.List[object]]::new()
    foreach($item in @($Items|Where-Object{$_.Key}|Sort-Object @{e={$_.Key.Length}},@{e={$_.Order}})){
        if(@($kept|Where-Object{Test-ScanKeyWithin $item.Key $_.Key}).Count -eq 0){$kept.Add($item)}
    }
    return @($kept|Sort-Object Order)
}

function Invoke-ScanInventoryWalk {
    # Walks every pending root, reporting real progress after each time slice (counters only change when the walker
    # did work). Percent moves from StartPercent toward EndPercent: by measured bytes when ExpectedBytes is known,
    # otherwise by an asymptotic folder-count curve, and never reaches EndPercent before the walk finishes.
    param([Parameter(Mandatory)]$Inventory,[scriptblock]$Progress,[int]$StartPercent=5,[int]$EndPercent=88,[int64]$ExpectedBytes=0,[int]$SliceMilliseconds=400)
    while(-not $Inventory.Step($SliceMilliseconds)){
        if($Progress){
            $fraction=if($ExpectedBytes -gt 0){[Math]::Min(0.97,[double]$Inventory.BytesSeen/$ExpectedBytes)}else{[Math]::Min(0.97,[double]$Inventory.FoldersListed/($Inventory.FoldersListed+20000))}
            $percent=[int][Math]::Floor($StartPercent+($EndPercent-$StartPercent)*$fraction)
            $Progress.Invoke($percent,('Measuring {0}: {1:N0} folders, {2:N0} files, {3:N1} GB so far...' -f $Inventory.CurrentRoot,$Inventory.FoldersListed,$Inventory.FilesSeen,($Inventory.BytesSeen/1GB)))
        }
    }
}

function ConvertTo-LargeFileRow {
    # Same row shape and owner hints as the previous large-file pass.
    param([Parameter(Mandatory)]$File,[scriptblock]$FormatSize)
    $extension=[IO.Path]::GetExtension($File.Name)
    $owner=if($extension -in '.iso','.zip','.rar','.7z'){'Archive / installer media'}elseif($extension -in '.vhd','.vhdx'){'Virtual machine'}elseif($extension -in '.dmp'){'Crash dump'}elseif($extension -in '.log','.tmp'){'Application or temporary data'}elseif($extension -in '.msi','.exe'){'Installer / executable'}else{'Review file owner'}
    return [pscustomobject]@{Name=$File.Name;Path=$File.Path;Bytes=[int64]$File.Length;Size=(& $FormatSize ([int64]$File.Length));Extension=$extension;LastModified=[DateTime]::FromFileTime($File.LastWriteFileTime);LikelyOwner=$owner;Classification='Review first';Recommendation='Review the file and its owning application before deletion.'}
}

Export-ModuleMember -Function ConvertTo-ScanKey,Test-ScanKeyWithin,Get-ScanRootCover,Invoke-ScanInventoryWalk,ConvertTo-LargeFileRow
