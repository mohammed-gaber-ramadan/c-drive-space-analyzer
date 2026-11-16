#requires -Version 5.1
# Scan benchmark harness (1.6.3). DEVELOPMENT ONLY: lives under Tests\ and is never packaged.
#
# It measures the production scan exactly as the WPF dashboard starts it: a separate
#   powershell.exe -File C-Drive-Space-Analyzer.ps1 -NoUI ... -ProgressFile <file>
# process, cancelled the same way the dashboard cancels (Stop-Process -Force). The engine runs from a scratch copy of
# the app inside the benchmark folder, so the snapshot and reports it writes never touch this checkout's History/Reports.
#
# Fixture mode (default): a deterministic disposable tree is generated from a seeded spec. Every expected total,
# finding and coverage value is computed from that spec (the manifest), never by running the code under test.
# The engine process gets a fake, empty profile (USERPROFILE/LOCALAPPDATA/APPDATA), so its known-location checks
# cannot read the real profile.
#
# Measured per run: duration, time to first progress update ("startup"), peak working set and private memory, CPU time, progress freshness
# (the longest interval with no new progress update: what the dashboard would show as "no movement"),
# and cancellation latency (Stop-Process to process exit) at several points of the scan.
# Verified per run: findings (paths and exact bytes) equal the manifest, no link is followed, inaccessible folders
# are reported, the fixture is unchanged afterwards, and the fake profile stays empty.
#
# Output labels:
#   FAIL              - a verified value differs from the manifest, or the scan followed a link / changed the fixture.
#   KNOWN DEVIATION   - current behaviour differs from the independent expectation (non-safety); recorded for 1.6.4.
#   OBSERVATION       - measured fact the spec does not judge.
#   SKIPPED           - a scenario could not be set up here (never counted as passed).
#
# -RealDrive: one read-only scan of this PC with the dashboard's default settings (depth 3, 100 MB, large files on).
# Numbers only: the scratch copy's reports and snapshot (which contain real paths) are deleted afterwards.
# There is no manifest for a real drive, so its totals are NOT independently verified.
param(
    [Parameter(Mandatory)][string]$TestDirectory,
    [ValidateSet('Quick','Reference')][string]$FixtureProfile='Reference',
    [ValidateRange(1,20)][int]$Iterations=3,
    [ValidateRange(0,9)][int]$CancelTrials=3,
    # Optional copy of the application to benchmark instead of this checkout (another branch, a mutation copy).
    [string]$AppDirectory,
    # Optional Benchmark-Results.json from an earlier run; prints a before/after comparison.
    [string]$BaselineFile,
    [switch]$RealDrive,
    [switch]$KeepFixture,
    # Skips the scoped large-file check (an engine without scoped large-file search would walk all of C:\ there).
    [switch]$SkipLargeFileCheck
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(-not $AppDirectory){$AppDirectory=Split-Path $PSScriptRoot -Parent}
$app=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($AppDirectory)
$testRoot=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($TestDirectory)
if($testRoot.TrimEnd('\').Length -le 3){throw 'Refusing to run: TestDirectory must not be a drive root.'}
foreach($real in @($env:USERPROFILE,$env:LOCALAPPDATA,$env:APPDATA,(Join-Path $env:LOCALAPPDATA 'Temp'))){if($real -and $testRoot.TrimEnd('\') -ieq $real.TrimEnd('\')){throw "Refusing to run: TestDirectory must be a dedicated folder, not $real itself."}}
# The engine also measures known system locations that contain the target (e.g. C:\Windows\Temp), which would break the manifest.
if($testRoot -match '^[A-Za-z]:\\(Windows|Program Files|ProgramData)(\\|$)'){throw 'Refusing to run: TestDirectory must not be under Windows, Program Files or ProgramData.'}
if(-not [IO.File]::Exists((Join-Path $app 'C-Drive-Space-Analyzer.ps1'))){throw "No scan engine found in $app"}

$script:failures=[Collections.Generic.List[string]]::new();$script:deviations=[Collections.Generic.List[string]]::new()
$script:observations=[Collections.Generic.List[string]]::new();$script:skipped=[Collections.Generic.List[string]]::new();$script:checks=0
function Assert([bool]$Condition,[string]$Name){if($Condition){$script:checks++}else{$script:failures.Add("FAIL: "+(Hide-LocalPath $Name))}}
function Add-Unique([Collections.Generic.List[string]]$List,[string]$Text){if(-not $List.Contains($Text)){$List.Add($Text)}}
function Get-Median([object[]]$Values){$Values=@($Values|Where-Object{$null -ne $_}|ForEach-Object{[double]$_});if($Values.Count -eq 0){return $null};$s=@($Values|Sort-Object);$m=[int][Math]::Floor($s.Count/2);if($s.Count % 2){return [double]$s[$m]};return ([double]$s[$m-1]+[double]$s[$m])/2}
function Test-PathWithin([string]$Path,[string]$Root){return ($Path.TrimEnd('\')+'\').StartsWith($Root.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)}

if(-not ('CdsaBenchNative' -as [type])){Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class CdsaBenchNative {
    [StructLayout(LayoutKind.Sequential)]
    public struct PMC { public uint cb; public uint PageFaultCount; public UIntPtr PeakWorkingSetSize; public UIntPtr WorkingSetSize;
        public UIntPtr QuotaPeakPagedPoolUsage; public UIntPtr QuotaPagedPoolUsage; public UIntPtr QuotaPeakNonPagedPoolUsage;
        public UIntPtr QuotaNonPagedPoolUsage; public UIntPtr PagefileUsage; public UIntPtr PeakPagefileUsage; }
    [DllImport("kernel32.dll", EntryPoint = "K32GetProcessMemoryInfo", SetLastError = true)]
    static extern bool GetProcessMemoryInfo(IntPtr process, ref PMC counters, uint size);
    // Peak working set and peak private (commit) bytes. Works after exit while the process handle stays open.
    public static long[] Peak(IntPtr process) {
        PMC c = new PMC(); c.cb = (uint)Marshal.SizeOf(typeof(PMC));
        if (!GetProcessMemoryInfo(process, ref c, c.cb)) { return null; }
        return new long[] { (long)c.PeakWorkingSetSize.ToUInt64(), (long)c.PeakPagefileUsage.ToUInt64() };
    }
    // Long-path fixture helpers (paths over 260 characters, through the \\?\ prefix).
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CreateDirectoryW(string path, IntPtr security);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool RemoveDirectoryW(string path);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool DeleteFileW(string path);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(string path, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
    static string Long(string path) { return @"\\?\" + path; }
    public static void MakeDirectory(string path) { if (!CreateDirectoryW(Long(path), IntPtr.Zero)) { throw new System.ComponentModel.Win32Exception(); } }
    public static void MakeFile(string path, long length) {
        using (Microsoft.Win32.SafeHandles.SafeFileHandle h = CreateFileW(Long(path), 0x40000000, 0, IntPtr.Zero, 1, 0x80, IntPtr.Zero)) {
            if (h.IsInvalid) { throw new System.ComponentModel.Win32Exception(); }
            using (System.IO.FileStream fs = new System.IO.FileStream(h, System.IO.FileAccess.Write)) { fs.SetLength(length); }
        }
    }
    public static bool RemoveDirectory(string path) { return RemoveDirectoryW(Long(path)); }
    public static bool DeleteFile(string path) { return DeleteFileW(Long(path)); }
}
'@}

# ---------------------------------------------------------------- layout ----
$bench=Join-Path $testRoot ('Benchmark-'+(Get-Date -Format 'yyyyMMdd-HHmmss'))
$fixtureRoot=Join-Path $bench 'Fixture';$outside=Join-Path $bench 'Sentinel';$fakeProfile=Join-Path $bench 'FakeProfile'
$appCopy=Join-Path $bench 'App';$scratchData=Join-Path $bench 'Data';$runsDir=Join-Path $bench 'Runs'
foreach($d in @($bench,$appCopy,(Join-Path $appCopy 'Modules'),$runsDir)){[void][IO.Directory]::CreateDirectory($d)}
# Only what the engine loads: the script, its modules, Version.json and Settings.json.
foreach($name in @('C-Drive-Space-Analyzer.ps1','Version.json','Settings.json')){Copy-Item -LiteralPath (Join-Path $app $name) -Destination $appCopy}
Copy-Item -Path (Join-Path $app 'Modules\*.psm1') -Destination (Join-Path $appCopy 'Modules')
$engine=Join-Path $appCopy 'C-Drive-Space-Analyzer.ps1'
$appVersion=(Get-Content -Raw -LiteralPath (Join-Path $app 'Version.json')|ConvertFrom-Json).Version
$gitCommit=$null;try{$commit=& git -C $app rev-parse --short HEAD 2>$null;if($LASTEXITCODE -eq 0){$gitCommit=[string]$commit}}catch{}

# ----------------------------------------------------------- fixture spec ---
# Spec (the single source of expected values). Sizes are chosen so that:
#  - the fixture root has 15 children, so the engine's "12 largest children" rule excludes exactly three areas;
#  - areas and subfolders exceed the 1 MB threshold and some leaves do, so all three drill-down levels produce findings;
#  - Special is the largest child, so its links, hidden, empty, unicode and unreadable folders are drilled into.
$specs=@{
    Quick    =@{Seed=16301;Areas=14;Subs=3;Leaves=2;SmallFiles=3000}
    Reference=@{Seed=16302;Areas=14;Subs=6;Leaves=3;SmallFiles=20000}
}
$spec=$specs[$FixtureProfile];$depth=3;$minimumMB=1
$script:folders=@{};$script:links=[Collections.Generic.List[object]]::new();$script:bigFiles=[Collections.Generic.List[object]]::new();$script:buffer=New-Object byte[] 65536
for($i=0;$i -lt $script:buffer.Length;$i++){$script:buffer[$i]=[byte]($i % 251)}
function Get-FixturePath([string]$Rel){if($Rel){return (Join-Path $fixtureRoot $Rel)};return $fixtureRoot}
function Add-FixtureFolder([string]$Rel){
    if($script:folders.ContainsKey($Rel)){return}
    if($Rel){$parent=if($Rel.Contains('\')){$Rel.Substring(0,$Rel.LastIndexOf('\'))}else{''};Add-FixtureFolder $parent;$script:folders[$parent].Children.Add($Rel)}
    $script:folders[$Rel]=[pscustomobject]@{Rel=$Rel;Bytes=[int64]0;Files=0;Children=[Collections.Generic.List[string]]::new();Unreadable=$false}
    [void][IO.Directory]::CreateDirectory((Get-FixturePath $Rel))
}
function Add-FixtureFile([string]$Rel,[string]$Name,[int64]$Size){
    Add-FixtureFolder $Rel;$path=Join-Path (Get-FixturePath $Rel) $Name
    $fs=[IO.File]::Open($path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try{if($Size -le $script:buffer.Length){$fs.Write($script:buffer,0,[int]$Size)}else{$fs.SetLength($Size)}}finally{$fs.Dispose()}
    $f=$script:folders[$Rel];$f.Bytes+=$Size;$f.Files++
    if($Size -ge 1MB){$script:bigFiles.Add([pscustomobject]@{Rel=$Rel;Path=$path;Size=$Size})}
    return $path
}
function Get-ExpectedTotal([string]$Rel){
    $f=$script:folders[$Rel];if($f.Unreadable){return [int64]0}
    [int64]$sum=$f.Bytes;foreach($c in $f.Children){$sum+=Get-ExpectedTotal $c};return $sum
}
# Expected findings: the engine's documented drill-down rule applied to the manifest, for one or more target roots.
#  - Each target root itself (whole-area measurement) if >= threshold.
#  - Level 1..Depth: for each parent, its 12 largest non-link children; each child >= threshold is a finding and
#    becomes a parent for the next level. Links are never children. Unreadable folders measure 0 bytes.
# -Display maps a root to the path it is reached by (a target given through a link is reported under the link's
# path, with the linked folder's contents); children are reported under their parent's reported path.
function Get-ExpectedFindings([string[]]$RootRels,[hashtable]$Display=@{}){
    $result=@{}
    $level=@($RootRels|ForEach-Object{[pscustomobject]@{Rel=$_;Path=$(if($Display.ContainsKey($_)){$Display[$_]}else{Get-FixturePath $_})}})
    foreach($root in $level){$t=Get-ExpectedTotal $root.Rel;if($t -ge $minimumBytes){$result[$root.Path]=$t}}
    for($d=1;$d -le $depth;$d++){
        $next=[Collections.Generic.List[object]]::new()
        foreach($parent in $level){
            $kids=@($script:folders[$parent.Rel].Children|ForEach-Object{[pscustomobject]@{Rel=$_;Path=(Join-Path $parent.Path ($_.Split('\')[-1]));Bytes=(Get-ExpectedTotal $_)}}|Sort-Object Bytes -Descending)
            # The spec must not depend on how ties at the 12th place are broken.
            if($kids.Count -gt 12 -and $kids[11].Bytes -eq $kids[12].Bytes){throw "Fixture spec error: tie at the 12-child cutoff under '$($parent.Rel)'."}
            foreach($kid in @($kids|Select-Object -First 12)){if($kid.Bytes -ge $minimumBytes){$result[$kid.Path]=$kid.Bytes;if(@($next|Where-Object{$_.Path -eq $kid.Path}).Count -eq 0){$next.Add($kid)}}}
        }
        $level=@($next)
    }
    return $result
}
function Get-ExpectedFileCount([string]$Rel){$f=$script:folders[$Rel];if($f.Unreadable){return 0};$n=$f.Files;foreach($c in $f.Children){$n+=Get-ExpectedFileCount $c};return $n}

$script:currentProcess=$null;$script:denyApplied=$false
try{
if(-not $RealDrive){
    $genWatch=[Diagnostics.Stopwatch]::StartNew()
    $rng=[Random]::new($spec.Seed);$containers=[Collections.Generic.List[string]]::new()
    Add-FixtureFolder ''
    for($a=1;$a -le $spec.Areas;$a++){
        $area='Area-{0:D2}' -f $a;$containers.Add($area);[void](Add-FixtureFile $area 'a-payload.bin' ([int64]$a*150001))
        for($s=1;$s -le $spec.Subs;$s++){
            $sub="$area\Sub-$s";$containers.Add($sub);[void](Add-FixtureFile $sub 's-payload.bin' ([int64](($a+$s)%4)*200003+$s))
            for($k=1;$k -le $spec.Leaves;$k++){$leaf="$sub\Leaf-$k";$containers.Add($leaf);[void](Add-FixtureFile $leaf 'l-payload.bin' ([int64](($a*3+$s*5+$k*7)%6)*196613+$k))}
        }
    }
    for($i=0;$i -lt $spec.SmallFiles;$i++){$rel=$containers[$rng.Next($containers.Count)];[void](Add-FixtureFile $rel ('f{0:D6}.dat' -f $i) ([int64]$rng.Next(256,8193)))}
    # Special cases. Unicode built from code points so this file stays ASCII (PS 5.1 reads BOM-less scripts as ANSI).
    $hidden=Add-FixtureFile 'Special\Hidden' 'h.bin' 25165825
    [IO.File]::SetAttributes($hidden,[IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System)
    [void](Add-FixtureFile 'Special\Zero' 'z.bin' 0);Add-FixtureFolder 'Special\Empty'
    $unicode='Special\Unicode-'+[string][char]0x00DC+'n'+[char]0x00EF+'c'+[char]0x00F8+'d'+[char]0x00E9+'-'+[char]0x6587+[char]0x4EF6
    [void](Add-FixtureFile $unicode 'u.bin' 1100001)  # large enough to be a finding: a non-ASCII path in the snapshot
    # Threshold boundary: exactly 1 MB is a finding (>=), one byte less is not.
    [void](Add-FixtureFile 'Special\AtThreshold' 'e.bin' 1048576);[void](Add-FixtureFile 'Special\BelowThreshold' 'b.bin' 1048575)
    [void](Add-FixtureFile 'Special\Denied' 'd.bin' 2097152)
    # Links: one into the fixture (must not be counted twice) and one to a sentinel outside it (must not be counted).
    [void][IO.Directory]::CreateDirectory($outside);$fs=[IO.File]::Open((Join-Path $outside 's.bin'),'CreateNew','Write','None');try{$fs.SetLength(5242880)}finally{$fs.Dispose()}
    foreach($link in @(@{Rel='Special\LinkIn';Target=(Get-FixturePath 'Area-01')},@{Rel='Special\LinkOut';Target=$outside})){
        [void](New-Item -ItemType Junction -Path (Get-FixturePath $link.Rel) -Value $link.Target);$script:links.Add([pscustomobject]$link)
    }
    # Unreadable folder: deny listing to the current user, then probe independently that listing really fails here.
    $deniedPath=Get-FixturePath 'Special\Denied';$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User
    $denyRule=New-Object Security.AccessControl.FileSystemAccessRule($sid,[Security.AccessControl.FileSystemRights]::ListDirectory,[Security.AccessControl.AccessControlType]::Deny)
    try{$acl=[IO.Directory]::GetAccessControl($deniedPath);$acl.AddAccessRule($denyRule);[IO.Directory]::SetAccessControl($deniedPath,$acl);$script:denyApplied=$true}catch{$script:skipped.Add("SKIPPED: unreadable-folder scenario (could not set a deny rule: $($_.Exception.Message))")}
    if($script:denyApplied){
        $listable=$true;try{[void][IO.Directory]::GetFiles($deniedPath)}catch [UnauthorizedAccessException]{$listable=$false}
        if($listable){$script:skipped.Add('SKIPPED: unreadable-folder scenario (this account can still list the denied folder, e.g. backup privilege); its bytes are expected to be counted')}else{$script:folders['Special\Denied'].Unreadable=$true}
    }
    $generationSeconds=[Math]::Round($genWatch.Elapsed.TotalSeconds,1)

    $minimumBytes=[int64]$minimumMB*1MB
    $rootTotal=Get-ExpectedTotal '';$expected=Get-ExpectedFindings @('')
    $expectedAccessIssueFolders=if($script:folders['Special\Denied'].Unreadable){1}else{0}
    $manifest=[ordered]@{
        Profile=$FixtureProfile;Spec=$spec;Depth=$depth;MinimumSizeMB=$minimumMB
        RootTotalBytes=$rootTotal;RootReadableFiles=(Get-ExpectedFileCount '');Folders=$script:folders.Count
        UnreadableFolders=$expectedAccessIssueFolders;Links=@($script:links|ForEach-Object{$_.Rel})
        ExpectedFindings=@($expected.GetEnumerator()|Sort-Object Name|ForEach-Object{[pscustomobject]@{Path=$_.Name.Substring($fixtureRoot.Length);Bytes=$_.Value}})
    }
    $manifestJson=$manifest|ConvertTo-Json -Depth 6
    [IO.File]::WriteAllText((Join-Path $bench 'Manifest.json'),$manifestJson,[Text.UTF8Encoding]::new($false))
    # Fingerprint of the fixture definition (relative, machine-independent) for before/after comparisons.
    $sha=[Security.Cryptography.SHA256]::Create();try{$fixtureFingerprint=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($manifestJson))).Replace('-','').Substring(0,16)}finally{$sha.Dispose()}
    $expectedFolders=$script:folders.Count;$expectedListedFolders=@($script:folders.Values|Where-Object{-not $_.Unreadable}).Count;$expectedFiles=$manifest.RootReadableFiles

    # Extra verification scenarios (separate runs; not part of the timed fixture or its fingerprint).
    # 1. Overlapping targets: the fixture root and its own Special folder. Same findings rule for both roots; the
    #    unreadable folder lies inside both and must still count once.
    $overlapExpected=Get-ExpectedFindings @('','Special')
    # 1b. A target reached through a link inside another target (Special\LinkIn -> Area-01): it is measured as given,
    #     like any root, so it reports Area-01's contents under the link's path, while the outer walk still never
    #     follows the link. Only the outer target holds the unreadable folder.
    $linkTarget=Get-FixturePath 'Special\LinkIn'
    $linkExpected=Get-ExpectedFindings @('','Area-01') @{'Area-01'=$linkTarget}
    # 2. Scoped large files (threshold 1 MB, top 50): every readable fixture file of at least 1 MB, largest first,
    #    and nothing outside the target (the outside link's 5 MB sentinel, or anything else on the drive).
    $largeLimit=50;$largeMinimum=[int64]1MB
    $largeCandidates=@($script:bigFiles|Where-Object{$_.Size -ge $largeMinimum -and -not $script:folders[$_.Rel].Unreadable}|Sort-Object Size -Descending)
    if($largeCandidates.Count -gt $largeLimit -and $largeCandidates[$largeLimit-1].Size -eq $largeCandidates[$largeLimit].Size){throw 'Fixture spec error: tie at the large-file cutoff.'}
    $largeExpected=@($largeCandidates|Select-Object -First $largeLimit|ForEach-Object Path)
    # 3. Long paths: a folder chain deeper than 260 characters with 1.5 MB at the bottom and 2 MB at the top.
    $longRoot=Join-Path $bench 'LongPath';[void][IO.Directory]::CreateDirectory($longRoot)
    $fs=[IO.File]::Open((Join-Path $longRoot 'top.bin'),'CreateNew','Write','None');try{$fs.SetLength(2000000)}finally{$fs.Dispose()}
    $script:longDirs=[Collections.Generic.List[string]]::new();$current=$longRoot;$segment=0
    while($current.Length -le 300 -or $segment -lt 4){$segment++;$current=Join-Path $current ('L{0}-{1}' -f $segment,('x'*44));[CdsaBenchNative]::MakeDirectory($current);$script:longDirs.Add($current)}
    $script:longFile=Join-Path $current 'deep.bin';[CdsaBenchNative]::MakeFile($script:longFile,1500000)
    $longExpected=@{};$longExpected[$longRoot]=[int64]3500000;for($i=0;$i -lt [Math]::Min($depth,$script:longDirs.Count);$i++){$longExpected[$script:longDirs[$i]]=[int64]1500000}
}

# Independent observer of the fixture: every entry with attributes, size and last-write time; links listed, never followed.
function Get-TreeState([string]$Path){
    $lines=[Collections.Generic.List[string]]::new();$stack=[Collections.Generic.Stack[string]]::new();$stack.Push($Path)
    while($stack.Count){$dir=$stack.Pop()
        try{$entries=[IO.Directory]::GetFileSystemEntries($dir)}catch{$lines.Add("U|$($dir.Substring($Path.Length))");continue}
        foreach($entry in $entries){$info=[IO.FileInfo]::new($entry);$rel=$entry.Substring($Path.Length);$attr=[int]$info.Attributes
            if(($info.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0){$lines.Add("L|$rel|$attr");continue}
            if(($info.Attributes -band [IO.FileAttributes]::Directory) -ne 0){$lines.Add("D|$rel|$attr|$([IO.Directory]::GetLastWriteTimeUtc($entry).Ticks)");$stack.Push($entry);continue}
            $lines.Add("F|$rel|$attr|$($info.Length)|$($info.LastWriteTimeUtc.Ticks)")}}
    return ((@($lines)|Sort-Object) -join "`n")
}

# ------------------------------------------------------------- engine run ---
function ConvertTo-PsLiteral([string]$Text){return "'"+$Text.Replace("'","''")+"'"}
function Start-Engine([string]$RunDir,[ValidateSet('Timed','LargeFiles','Overlap','LinkTarget','LongPath')][string]$Variant='Timed'){
    [void][IO.Directory]::CreateDirectory($RunDir)
    $progress=Join-Path $RunDir 'Scan-Progress.json';$output=Join-Path $RunDir 'Reports'
    # Same arguments the dashboard passes (C-Drive-Space-Analyzer-UI.ps1, Start-Analysis).
    $common="-NoUI -Depth $depth -MinimumSizeMB $minimumMB -OutputDirectory `"$output`" -ProgressFile `"$progress`""
    if($RealDrive){$arguments="-NoProfile -ExecutionPolicy Bypass -File `"$engine`" -NoUI -Depth 3 -MinimumSizeMB 100 -OutputDirectory `"$output`" -ProgressFile `"$progress`""}
    elseif($Variant -eq 'Timed'){$arguments="-NoProfile -ExecutionPolicy Bypass -File `"$engine`" $common -TargetPaths `"$fixtureRoot`" -SkipLargeFiles"}
    elseif($Variant -eq 'LargeFiles'){$arguments="-NoProfile -ExecutionPolicy Bypass -File `"$engine`" $common -TargetPaths `"$fixtureRoot`""}
    elseif($Variant -eq 'LongPath'){$arguments="-NoProfile -ExecutionPolicy Bypass -File `"$engine`" $common -TargetPaths `"$longRoot`" -SkipLargeFiles"}
    else{
        # Two targets cannot be passed through -File, so this run uses -Command with the same engine parameters.
        $command="& $(ConvertTo-PsLiteral $engine) -NoUI -Depth $depth -MinimumSizeMB $minimumMB -OutputDirectory $(ConvertTo-PsLiteral $output) -ProgressFile $(ConvertTo-PsLiteral $progress) -TargetPaths @($(ConvertTo-PsLiteral $fixtureRoot),$(ConvertTo-PsLiteral $(if($Variant -eq 'LinkTarget'){$linkTarget}else{Get-FixturePath 'Special'}))) -SkipLargeFiles; exit `$LASTEXITCODE"
        $arguments="-NoProfile -ExecutionPolicy Bypass -Command `"$($command.Replace('"','\"'))`""
    }
    $psi=[Diagnostics.ProcessStartInfo]::new((Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'),$arguments)
    $psi.UseShellExecute=$false;$psi.CreateNoWindow=$true;$psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
    if(-not $RealDrive){foreach($name in @('USERPROFILE','LOCALAPPDATA','APPDATA')){$psi.EnvironmentVariables[$name]=$fakeProfile}}
    # Engines that support it record how much they listed (counts only, no paths); older engines ignore this.
    $psi.EnvironmentVariables['CDSA_SCAN_STATS_FILE']=(Join-Path $RunDir 'Scan-Stats.json')
    # 1.6.6+ engines keep their snapshot and settings in a per-user data folder: give them a scratch one inside the
    # benchmark folder (older engines ignore this and write to the scratch app copy's History, which is read too).
    $psi.EnvironmentVariables['CDSA_DATA_ROOT']=$scratchData
    $proc=[Diagnostics.Process]::Start($psi);$script:currentProcess=$proc
    $handle=$proc.Handle  # keep the handle so exit time, CPU and peak memory stay readable after exit
    return [pscustomobject]@{Process=$proc;Handle=$handle;Progress=$progress;Output=$output;Stats=(Join-Path $RunDir 'Scan-Stats.json');Watch=[Diagnostics.Stopwatch]::StartNew();Started=$proc.StartTime;StdOut=$proc.StandardOutput.ReadToEndAsync();StdErr=$proc.StandardError.ReadToEndAsync();Updates=[Collections.Generic.List[object]]::new();LastRaw=$null}
}
# Results are meant to be shared (PR, TEST-RESULTS), so local fixture paths (which contain the user name) are replaced.
function Hide-LocalPath([string]$Text){if($Text -and (Get-Variable -Name bench -Scope Script -ErrorAction SilentlyContinue)){return $Text.Replace($fixtureRoot,'<fixture>').Replace($bench,'<benchmark>')};return $Text}
function Read-EngineProgress($Run){
    # Share read/write/delete so polling never blocks the engine's overwrite (a blocked write is dropped by the engine).
    try{$fs=[IO.FileStream]::new($Run.Progress,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete));try{$raw=[IO.StreamReader]::new($fs).ReadToEnd()}finally{$fs.Dispose()}}catch{return}
    if(-not $raw -or $raw -eq $Run.LastRaw){return}
    try{$p=$raw|ConvertFrom-Json}catch{return}  # the engine overwrites in place; a torn read is retried next poll
    $Run.LastRaw=$raw;$Run.Updates.Add([pscustomobject]@{Percent=[int]$p.Percent;Message=(Hide-LocalPath ([string]$p.Message));Updated=$(if($p.Updated -is [datetime]){[DateTimeOffset]$p.Updated}else{[DateTimeOffset]::Parse([string]$p.Updated)});SeenMs=$Run.Watch.ElapsedMilliseconds})
}
function Complete-Engine($Run){
    $proc=$Run.Process;$proc.WaitForExit()
    $elapsedMs=$Run.Watch.ElapsedMilliseconds;Read-EngineProgress $Run
    $peak=[CdsaBenchNative]::Peak($Run.Handle)
    $exitTime=[DateTimeOffset]$proc.ExitTime;$startTime=[DateTimeOffset]$Run.Started
    $updates=@($Run.Updates);$gaps=[Collections.Generic.List[double]]::new()
    for($i=1;$i -lt $updates.Count;$i++){$gaps.Add(($updates[$i].Updated-$updates[$i-1].Updated).TotalMilliseconds)}
    $startup=if($updates.Count){($updates[0].Updated-$startTime).TotalMilliseconds}else{$null}
    $tail=if($updates.Count){($exitTime-$updates[$updates.Count-1].Updated).TotalMilliseconds}else{$null}
    # Freshness includes the startup and the tail: the dashboard shows no new progress during either.
    $quiet=@($gaps)+@($startup,$tail|Where-Object{$null -ne $_})
    # The engine's own responsiveness, without process startup: the longest gap after its first progress update.
    $engineQuiet=@($gaps)+@($tail|Where-Object{$null -ne $_})
    $stats=$null;if([IO.File]::Exists($Run.Stats)){try{$stats=Get-Content -Raw -LiteralPath $Run.Stats|ConvertFrom-Json}catch{}}
    return [pscustomobject]@{
        ExitCode=$proc.ExitCode;DurationMs=[Math]::Round(($exitTime-$startTime).TotalMilliseconds);HarnessMs=$elapsedMs
        StartupMs=$(if($null -ne $startup){[Math]::Round($startup)}else{$null});TailMs=$(if($null -ne $tail){[Math]::Round($tail)}else{$null})
        ProgressUpdates=$updates.Count;LongestNoProgressMs=$(if($quiet.Count){[Math]::Round(($quiet|Measure-Object -Maximum).Maximum)}else{$null})
        LongestEngineGapMs=$(if($engineQuiet.Count){[Math]::Round(($engineQuiet|Measure-Object -Maximum).Maximum)}else{$null})
        Percents=@($updates|ForEach-Object Percent);Stats=$stats
        PeakWorkingSetMB=$(if($peak){[Math]::Round($peak[0]/1MB,1)}else{$null});PeakPrivateMB=$(if($peak){[Math]::Round($peak[1]/1MB,1)}else{$null})
        CpuMs=[Math]::Round($proc.TotalProcessorTime.TotalMilliseconds)
        Phases=@($updates|ForEach-Object{[pscustomobject]@{AtMs=[Math]::Round(($_.Updated-$startTime).TotalMilliseconds);Percent=$_.Percent;Message=$_.Message}})
        StdErr=$Run.StdErr.Result;Output=$Run.Output
    }
}
function Clear-ScratchHistory{foreach($h in @((Join-Path $appCopy 'History'),(Join-Path $scratchData 'History'),(Join-Path $scratchData 'Reports'))){if([IO.Directory]::Exists($h)){[IO.Directory]::Delete($h,$true)}}}
function Get-ScratchSnapshots{$all=@();foreach($h in @((Join-Path $appCopy 'History'),(Join-Path $scratchData 'History'))){if([IO.Directory]::Exists($h)){$all+=@([IO.Directory]::GetFiles($h,'Snapshot-*.json'))}};return $all}
function Get-ReportedAccessIssues([string]$ReportFolder){
    $txt=Join-Path $ReportFolder 'C-Drive-Space-Report.txt';if(-not [IO.File]::Exists($txt)){return $null}
    $m=[regex]::Match([IO.File]::ReadAllText($txt),'Access issues skipped:\s*(\d+)');if($m.Success){return [int]$m.Groups[1].Value};return $null
}

# ------------------------------------------------------- verification -------
function Get-SnapshotFindings{
    $snapshots=@(Get-ScratchSnapshots);if($snapshots.Count -ne 1){return $null}
    $actual=@{};foreach($f in @((Get-Content -Raw -LiteralPath $snapshots[0]|ConvertFrom-Json).Findings)){$actual[[string]$f.Path]=[int64]$f.Bytes};return $actual
}
function Compare-Findings([hashtable]$Expected,[hashtable]$Actual,[string]$Root){
    $rel={param($p) if($p -eq $Root){'(root)'}else{$p.Substring([Math]::Min($p.Length,$Root.Length))}}
    $missing=@($Expected.Keys|Where-Object{-not $Actual.ContainsKey($_)}|ForEach-Object{& $rel $_});$extra=@($Actual.Keys|Where-Object{-not $Expected.ContainsKey($_)}|ForEach-Object{& $rel $_})
    $wrong=@($Expected.Keys|Where-Object{$Actual.ContainsKey($_) -and $Actual[$_] -ne $Expected[$_]}|ForEach-Object{"$(& $rel $_) expected $($Expected[$_]) vs actual $($Actual[$_])"})
    return [pscustomobject]@{Missing=$missing;Extra=$extra;Wrong=$wrong;Equal=($missing.Count+$extra.Count+$wrong.Count -eq 0)}
}
function Test-Progress($Result,[string]$Label){
    $p=@($Result.Percents);$monotonic=$true;for($i=1;$i -lt $p.Count;$i++){if($p[$i] -lt $p[$i-1]){$monotonic=$false}}
    Assert $monotonic "$label progress percentages never go backwards ($($p -join ','))"
    Assert (@($p|Where-Object{$_ -ge 100}).Count -eq 0) "$label the engine never reports 100% itself (the dashboard does, after verified completion)"
}
# A separate verification run: findings equal the spec, access issues counted as specified.
# -CoverageGapReported: a mismatch is a KNOWN DEVIATION (not a failure) when the engine reported it as an access issue.
# Strict mode: an engine that reports walk statistics (the single-pass engine, 1.6.4+) claims these fixes, so for it
# every such deviation is a failure. Older engines are only described.
function Test-ExtraRun($Result,[string]$Label,[hashtable]$Expected,[string]$Root,[int]$ExpectedIssues,[switch]$CoverageGapReported){
    Assert ($Result.ExitCode -eq 0) "$Label exits with code 0 (stderr: $($Result.StdErr.Trim()))"
    $actual=Get-SnapshotFindings;Assert ($null -ne $actual) "$Label writes exactly one snapshot";if($null -eq $actual){return}
    $cmp=Compare-Findings $Expected $actual $Root;$issues=Get-ReportedAccessIssues $Result.Output;$strict=($null -ne $Result.Stats)
    if($cmp.Equal){$script:checks++}
    elseif(-not $strict -and $CoverageGapReported -and $null -ne $issues -and $issues -gt $ExpectedIssues){Add-Unique $script:deviations "KNOWN DEVIATION: $Label - totals differ from the spec but the gap is reported as $issues access issue(s): $(@($cmp.Wrong)+@($cmp.Missing|ForEach-Object{"missing $_"}) -join '; ')"}
    else{Assert $false "$Label findings equal the spec (missing: $($cmp.Missing -join ', '); extra: $($cmp.Extra -join ', '); wrong: $($cmp.Wrong -join '; '))"}
    if($null -ne $issues -and $issues -eq $ExpectedIssues){$script:checks++}
    elseif(-not $strict -and $null -ne $issues -and $issues -gt $ExpectedIssues){Add-Unique $script:deviations "KNOWN DEVIATION: $Label - expected $ExpectedIssues access issue(s) vs actual $issues reported"}
    else{Assert $false "$Label reports $ExpectedIssues access issue(s) (reported: $issues)"}
    Test-Progress $Result $Label
}
function Get-ReportLargeFiles([string]$ReportFolder){
    # Paths from the HTML report's "Largest individual files" table (7th column), in report order.
    $html=[IO.File]::ReadAllText((Join-Path $ReportFolder 'C-Drive-Space-Report.html'))
    $m=[regex]::Match($html,'<h2>Largest individual files</h2>(.*?)<h2>','Singleline');if(-not $m.Success){return $null}
    return @([regex]::Matches($m.Groups[1].Value,'<tr>(.*?)</tr>','Singleline')|ForEach-Object{$cells=@([regex]::Matches($_.Groups[1].Value,'<td>(.*?)</td>','Singleline'));if($cells.Count -ge 7){[Net.WebUtility]::HtmlDecode($cells[6].Groups[1].Value)}})
}
function Test-RunAgainstManifest($Result,[int]$RunNumber){
    $label="run $RunNumber"
    Assert ($Result.ExitCode -eq 0) "$label exits with code 0 (stderr: $($Result.StdErr.Trim()))"
    foreach($name in @('C-Drive-Space-Report.txt','C-Drive-Space-Report.csv','C-Drive-Space-Report.html')){Assert ([IO.File]::Exists((Join-Path $Result.Output $name))) "$label writes $name"}
    $snapshots=@(Get-ScratchSnapshots);Assert ($snapshots.Count -eq 1) "$label writes exactly one snapshot in the scratch app copy"
    if($snapshots.Count -ne 1){return}
    $findings=@((Get-Content -Raw -LiteralPath $snapshots[0]|ConvertFrom-Json).Findings)
    $actual=@{};foreach($f in $findings){$actual[[string]$f.Path]=[int64]$f.Bytes}
    $linked=@($actual.Keys|Where-Object{$p=$_;@($script:links|Where-Object{Test-PathWithin $p (Get-FixturePath $_.Rel)}).Count -or (Test-PathWithin $p $outside)})
    Assert ($linked.Count -eq 0) "$label never reports a path through a link or outside the fixture ($($linked -join '; '))"
    $outsideFixture=@($actual.Keys|Where-Object{-not (Test-PathWithin $_ $fixtureRoot)})
    Assert ($outsideFixture.Count -eq 0) "$label reports only fixture paths ($($outsideFixture -join '; '))"
    $missing=@($expected.Keys|Where-Object{-not $actual.ContainsKey($_)});$extra=@($actual.Keys|Where-Object{-not $expected.ContainsKey($_)})
    $wrong=@($expected.Keys|Where-Object{$actual.ContainsKey($_) -and $actual[$_] -ne $expected[$_]}|ForEach-Object{"$(if($_ -eq $fixtureRoot){'(fixture root)'}else{$_.Substring($fixtureRoot.Length)}) expected $($expected[$_]) vs actual $($actual[$_])"})
    Assert ($missing.Count -eq 0) "$label finds every expected folder (missing: $(@($missing|ForEach-Object{$_.Substring($fixtureRoot.Length)}) -join ', '))"
    Assert ($extra.Count -eq 0) "$label reports no unexpected folder (extra: $($extra -join ', '))"
    Assert ($wrong.Count -eq 0) "$label totals equal the manifest exactly ($($wrong -join '; '))"
    Assert ($actual.ContainsKey($fixtureRoot) -and $actual[$fixtureRoot] -eq $rootTotal) "$label root total equals the manifest ($rootTotal bytes)"
    $issues=Get-ReportedAccessIssues $Result.Output
    if($expectedAccessIssueFolders -gt 0){
        Assert ($null -ne $issues -and $issues -ge 1) "$label reports the unreadable folder as an access issue (reported: $issues)"
        if($Result.Stats){Assert ($issues -eq $expectedAccessIssueFolders) "$label counts the unreadable folder exactly once (reported: $issues)"}
        elseif($null -ne $issues -and $issues -ne $expectedAccessIssueFolders){Add-Unique $script:deviations "KNOWN DEVIATION: access issues - expected $expectedAccessIssueFolders unreadable folder vs actual $issues reported (each overlapping measurement that crosses it counts it again)"}
    }else{Assert ($issues -eq 0) "$label reports no access issue when every folder is readable (reported: $issues)"}
    Assert ((Get-TreeState $fakeProfile) -eq $script:profileBaseline) "$label writes nothing into the (fake) profile beyond what powershell.exe startup creates"
    Test-Progress $Result $label
    # Each folder listed once: the engine's own counters (when it reports them) against the manifest.
    if($Result.Stats){
        Assert ([int64]$Result.Stats.FoldersListed -eq $expectedListedFolders -and [int64]$Result.Stats.Folders -eq $expectedFolders) "$label lists each readable fixture folder exactly once (listed $($Result.Stats.FoldersListed) of $expectedListedFolders; recorded $($Result.Stats.Folders) of $expectedFolders)"
        Assert ([int64]$Result.Stats.FilesSeen -eq $expectedFiles) "$label reads each readable fixture file exactly once (seen $($Result.Stats.FilesSeen) of $expectedFiles)"
    }else{Add-Unique $script:observations 'OBSERVATION: this engine does not report walk statistics, so listing counts cannot be shown'}
}

# ------------------------------------------------------------------ main ----
[void][IO.Directory]::CreateDirectory($fakeProfile)
if(-not $RealDrive){
    # powershell.exe itself creates empty AppData folders in the profile at startup. Record what a bare host creates,
    # so the per-run check isolates writes made by the engine.
    $psi=[Diagnostics.ProcessStartInfo]::new((Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'),'-NoProfile -ExecutionPolicy Bypass -Command "exit 0"')
    $psi.UseShellExecute=$false;$psi.CreateNoWindow=$true;foreach($name in @('USERPROFILE','LOCALAPPDATA','APPDATA')){$psi.EnvironmentVariables[$name]=$fakeProfile}
    $bare=[Diagnostics.Process]::Start($psi);$bare.WaitForExit();$script:profileBaseline=Get-TreeState $fakeProfile
}
$runs=[Collections.Generic.List[object]]::new();$cancels=[Collections.Generic.List[object]]::new()
    if(-not $RealDrive){$stateBefore=Get-TreeState $fixtureRoot;$sentinelBefore=Get-TreeState $outside}
    for($r=1;$r -le $Iterations;$r++){
        Clear-ScratchHistory
        $run=Start-Engine (Join-Path $runsDir "Run-$r")
        while(-not $run.Process.HasExited){Read-EngineProgress $run;Start-Sleep -Milliseconds 25}
        $result=Complete-Engine $run
        if($RealDrive){
            # Numbers only. No manifest exists for a real drive, so nothing here is independently verified.
            $snap=@(Get-ScratchSnapshots);$findingCount=$null;$areas=@()
            if($snap.Count){$data=Get-Content -Raw -LiteralPath $snap[0]|ConvertFrom-Json;$findingCount=@($data.Findings).Count
                $areas=@($data.Findings|Where-Object Source -eq 'C: top-level area'|ForEach-Object{[pscustomobject]@{Root=$_.Path;GB=[Math]::Round([int64]$_.Bytes/1GB,1)}})}
            $result|Add-Member -NotePropertyName Findings -NotePropertyValue $findingCount
            $result|Add-Member -NotePropertyName AccessIssues -NotePropertyValue (Get-ReportedAccessIssues $result.Output)
            $result|Add-Member -NotePropertyName TopLevelAreas -NotePropertyValue $areas
            Assert ($result.ExitCode -eq 0) "real-drive run $r exits with code 0 (stderr: $($result.StdErr.Trim()))"
            if([IO.Directory]::Exists($result.Output)){[IO.Directory]::Delete($result.Output,$true)}
        }else{Test-RunAgainstManifest $result $r}
        $result.PSObject.Properties.Remove('Output');$result.PSObject.Properties.Remove('StdErr')
        $result|Add-Member -NotePropertyName Run -NotePropertyValue $r;$runs.Add($result)
        Write-Host ("  run {0}: {1:N1} s, peak working set {2} MB, longest without progress {3:N1} s" -f $r,($result.DurationMs/1000),$result.PeakWorkingSetMB,($result.LongestNoProgressMs/1000))
    }
    $medianDuration=Get-Median @($runs|ForEach-Object{$_.DurationMs})

    # Separate verification runs (not timed): overlapping targets, a long-path tree, and scoped large files.
    $extras=[Collections.Generic.List[object]]::new()
    if(-not $RealDrive){
        Clear-ScratchHistory;$run=Start-Engine (Join-Path $runsDir 'Overlap') 'Overlap';while(-not $run.Process.HasExited){Read-EngineProgress $run;Start-Sleep -Milliseconds 25}
        $x=Complete-Engine $run;Test-ExtraRun $x 'overlapping targets' $overlapExpected $fixtureRoot $expectedAccessIssueFolders;$extras.Add([pscustomobject]@{Scenario='Overlapping targets';DurationMs=$x.DurationMs;Stats=$x.Stats})
        Clear-ScratchHistory;$run=Start-Engine (Join-Path $runsDir 'LinkTarget') 'LinkTarget';while(-not $run.Process.HasExited){Read-EngineProgress $run;Start-Sleep -Milliseconds 25}
        $x=Complete-Engine $run;Test-ExtraRun $x 'target reached through a link' $linkExpected $fixtureRoot $expectedAccessIssueFolders;$extras.Add([pscustomobject]@{Scenario='Target through a link';DurationMs=$x.DurationMs;Stats=$x.Stats})
        Clear-ScratchHistory;$run=Start-Engine (Join-Path $runsDir 'LongPath') 'LongPath';while(-not $run.Process.HasExited){Read-EngineProgress $run;Start-Sleep -Milliseconds 25}
        $x=Complete-Engine $run;Test-ExtraRun $x 'long paths (over 260 characters)' $longExpected $longRoot 0 -CoverageGapReported;$extras.Add([pscustomobject]@{Scenario='Long paths';DurationMs=$x.DurationMs;Stats=$x.Stats})
        if($SkipLargeFileCheck){$script:skipped.Add('SKIPPED: scoped large-file check (-SkipLargeFileCheck)')}else{
            # Threshold 1 MB through the scratch copy's own Settings.json (restored afterwards).
            # Older engines read the app copy's Settings.json; 1.6.6+ engines read the scratch data folder's (created by the
            # timed runs). Both are set for this run and restored afterwards.
            $settingsPath=Join-Path $appCopy 'Settings.json';$settingsText=[IO.File]::ReadAllText($settingsPath)
            $dataSettingsPath=Join-Path $scratchData 'Settings.json';$dataSettingsText=if([IO.File]::Exists($dataSettingsPath)){[IO.File]::ReadAllText($dataSettingsPath)}else{$null}
            try{
                $settings=$settingsText|ConvertFrom-Json;$settings.LargeFileMB=1;$settings.LargestFiles=$largeLimit;[IO.File]::WriteAllText($settingsPath,($settings|ConvertTo-Json -Depth 4),[Text.UTF8Encoding]::new($false))
                if($null -ne $dataSettingsText){$ds=$dataSettingsText|ConvertFrom-Json;$ds.LargeFileMB=1;$ds.LargestFiles=$largeLimit;[IO.File]::WriteAllText($dataSettingsPath,($ds|ConvertTo-Json -Depth 4),[Text.UTF8Encoding]::new($false))}
                Clear-ScratchHistory;$run=Start-Engine (Join-Path $runsDir 'LargeFiles') 'LargeFiles';while(-not $run.Process.HasExited){Read-EngineProgress $run;Start-Sleep -Milliseconds 25}
                $x=Complete-Engine $run
            }finally{[IO.File]::WriteAllText($settingsPath,$settingsText,[Text.UTF8Encoding]::new($false));if($null -ne $dataSettingsText){[IO.File]::WriteAllText($dataSettingsPath,$dataSettingsText,[Text.UTF8Encoding]::new($false))}}
            Assert ($x.ExitCode -eq 0) "scoped large-file run exits with code 0 (stderr: $($x.StdErr.Trim()))"
            $listed=Get-ReportLargeFiles $x.Output
            $outsideCount=@($listed|Where-Object{-not (Test-PathWithin $_ $fixtureRoot)}).Count
            Assert ($outsideCount -eq 0) "a scoped scan lists large files only inside its target ($outsideCount listed outside it)"
            Assert ((@($listed) -join '|') -eq ($largeExpected -join '|')) "the large-file list equals the spec: every readable fixture file of at least 1 MB, largest first, nothing through a link (expected $($largeExpected.Count), listed $(@($listed).Count))"
            Assert (Compare-Findings $expected (Get-SnapshotFindings) $fixtureRoot).Equal 'folder findings are unchanged when the large-file search is on'
            $extras.Add([pscustomobject]@{Scenario='Scoped large files';DurationMs=$x.DurationMs;Stats=$x.Stats})
        }
    }

    # Cancellation, done exactly as the dashboard does it: Stop-Process -Force on the scan process.
    for($c=1;$c -le $CancelTrials;$c++){
        $fraction=[Math]::Round($c/($CancelTrials+1),2);$targetMs=[int64]($medianDuration*$fraction)
        Clear-ScratchHistory
        $run=Start-Engine (Join-Path $runsDir "Cancel-$c")
        while(-not $run.Process.HasExited -and $run.Watch.ElapsedMilliseconds -lt $targetMs){Read-EngineProgress $run;Start-Sleep -Milliseconds 10}
        if($run.Process.HasExited){[void](Complete-Engine $run);$cancels.Add([pscustomobject]@{Trial=$c;AtFraction=$fraction;Outcome='Finished before the cancel point'});continue}
        Read-EngineProgress $run;$phase=if($run.Updates.Count){$run.Updates[$run.Updates.Count-1].Message}else{'(starting)'}
        $cancelWatch=[Diagnostics.Stopwatch]::StartNew();Stop-Process -Id $run.Process.Id -Force;$exited=$run.Process.WaitForExit(30000);$latency=$cancelWatch.Elapsed.TotalMilliseconds
        [void]$run.StdOut.Wait(5000)
        $snapshots=@(Get-ScratchSnapshots).Count
        Assert $exited "cancel trial $c stops the scan process"
        if($snapshots){Add-Unique $script:observations "OBSERVATION: a scan cancelled at $([int]($fraction*100))% left a history snapshot"}
        $cancels.Add([pscustomobject]@{Trial=$c;AtFraction=$fraction;AtMs=$targetMs;Phase=$phase;LatencyMs=[Math]::Round($latency,1);Exited=$exited;SnapshotWritten=($snapshots -gt 0);ReportsWritten=[IO.Directory]::Exists($run.Output)})
        Write-Host ("  cancel {0} at {1:P0} ({2}): stopped in {3:N1} ms" -f $c,$fraction,$phase,$latency)
    }
    if(-not $RealDrive){
        Assert ((Get-TreeState $fixtureRoot) -eq $stateBefore) 'the fixture is unchanged after every run and cancellation (scans are read-only)'
        Assert ((Get-TreeState $outside) -eq $sentinelBefore) 'the folder behind the outside link is unchanged'
    }
}finally{
    # An interrupted harness must not leave a scan running (in RealDrive mode it would write real-path reports later).
    if($script:currentProcess -and -not $script:currentProcess.HasExited){try{Stop-Process -Id $script:currentProcess.Id -Force}catch{}}
    # Lift the deny rule first so the fixture can be inspected or removed.
    if($script:denyApplied){try{$acl=[IO.Directory]::GetAccessControl($deniedPath);[void]$acl.RemoveAccessRule($denyRule);[IO.Directory]::SetAccessControl($deniedPath,$acl)}catch{Write-Warning "Could not remove the deny rule from $deniedPath : $($_.Exception.Message)"}}
    # Real-drive reports and snapshots contain real paths: remove every one (timed runs, cancel trials, partial output).
    if($RealDrive){Clear-ScratchHistory;foreach($dir in @(Get-ChildItem -LiteralPath $runsDir -Directory -ErrorAction SilentlyContinue)){$reports=Join-Path $dir.FullName 'Reports';if([IO.Directory]::Exists($reports)){[IO.Directory]::Delete($reports,$true)}}}
}

# --------------------------------------------------------------- results ----
function Get-Spread([object[]]$Values){$v=@($Values|Where-Object{$null -ne $_}|ForEach-Object{[double]$_});if(-not $v.Count){return $null};return [ordered]@{Min=($v|Measure-Object -Minimum).Minimum;Max=($v|Measure-Object -Maximum).Maximum}}
$summary=[ordered]@{
    Harness='1.6.4';Mode=$(if($RealDrive){'RealDrive'}else{'Fixture'});AppVersion=$appVersion;AppCommit=$gitCommit;Machine=[ordered]@{Processors=[Environment]::ProcessorCount;OS=[Environment]::OSVersion.VersionString;PowerShell=$PSVersionTable.PSVersion.ToString()}
    RanAt=(Get-Date).ToString('o');Iterations=$Iterations;CancelTrials=$CancelTrials
    Fixture=$(if($RealDrive){$null}else{[ordered]@{Profile=$FixtureProfile;Fingerprint=$fixtureFingerprint;Files=$manifest.RootReadableFiles;Folders=$manifest.Folders;RootTotalBytes=$rootTotal;ExpectedFindings=$expected.Count;UnreadableFolders=$expectedAccessIssueFolders;GenerationSeconds=$generationSeconds}})
    Median=[ordered]@{
        DurationMs=$medianDuration;StartupMs=(Get-Median @($runs|ForEach-Object{$_.StartupMs}));LongestNoProgressMs=(Get-Median @($runs|ForEach-Object{$_.LongestNoProgressMs}))
        PeakWorkingSetMB=(Get-Median @($runs|ForEach-Object{$_.PeakWorkingSetMB}));PeakPrivateMB=(Get-Median @($runs|ForEach-Object{$_.PeakPrivateMB}));CpuMs=(Get-Median @($runs|ForEach-Object{$_.CpuMs}))
        CancelLatencyMs=(Get-Median @($cancels|Where-Object{$_.PSObject.Properties['LatencyMs']}|ForEach-Object{$_.LatencyMs}))
        LongestEngineGapMs=(Get-Median @($runs|ForEach-Object{$_.LongestEngineGapMs}))
        InventoryEstimatedMB=(Get-Median @($runs|Where-Object{$_.Stats}|ForEach-Object{[Math]::Round([double]$_.Stats.InventoryEstimatedBytes/1MB,2)}))
    }
    Spread=[ordered]@{
        DurationMs=(Get-Spread @($runs|ForEach-Object{$_.DurationMs}));PeakWorkingSetMB=(Get-Spread @($runs|ForEach-Object{$_.PeakWorkingSetMB}))
        LongestNoProgressMs=(Get-Spread @($runs|ForEach-Object{$_.LongestNoProgressMs}));LongestEngineGapMs=(Get-Spread @($runs|ForEach-Object{$_.LongestEngineGapMs}))
        CancelLatencyMs=(Get-Spread @($cancels|Where-Object{$_.PSObject.Properties['LatencyMs']}|ForEach-Object{$_.LatencyMs}))
    }
    Runs=@($runs);Cancels=@($cancels);Extras=$(if(Get-Variable -Name extras -ErrorAction SilentlyContinue){@($extras)}else{@()})
    Checks=$script:checks;Failures=@($script:failures);KnownDeviations=@($script:deviations);Observations=@($script:observations);Skipped=@($script:skipped)
}
$resultsJson=Join-Path $bench 'Benchmark-Results.json';[IO.File]::WriteAllText($resultsJson,($summary|ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))

function Format-Seconds($Ms){if($null -eq $Ms){return 'n/a'};return ('{0:N2}' -f ([double]$Ms/1000))}
$md=[Text.StringBuilder]::new()
[void]$md.AppendLine("# Scan benchmark ($($summary.Mode))").AppendLine()
[void]$md.AppendLine("App $appVersion$(if($gitCommit){" ($gitCommit)"}), $([Environment]::ProcessorCount) logical processors, PowerShell $($PSVersionTable.PSVersion). $Iterations run(s), $CancelTrials cancel trial(s).").AppendLine()
if(-not $RealDrive){[void]$md.AppendLine("Fixture **$FixtureProfile** (fingerprint ``$fixtureFingerprint``): $($summary.Fixture.Folders) folders, $($manifest.RootReadableFiles) readable files, $([Math]::Round($rootTotal/1MB,1)) MB, $($expected.Count) expected findings, $expectedAccessIssueFolders unreadable folder(s). Depth $depth, threshold $minimumMB MB.").AppendLine()}
[void]$md.AppendLine('| Run | Duration (s) | Startup (s) | Longest without progress (s) | Peak working set (MB) | Peak private (MB) | CPU (s) | Progress updates |').AppendLine('|---|---|---|---|---|---|---|---|')
foreach($x in $runs){[void]$md.AppendLine(('| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} |' -f $x.Run,(Format-Seconds $x.DurationMs),(Format-Seconds $x.StartupMs),(Format-Seconds $x.LongestNoProgressMs),$x.PeakWorkingSetMB,$x.PeakPrivateMB,(Format-Seconds $x.CpuMs),$x.ProgressUpdates))}
$med=$summary.Median
[void]$md.AppendLine(('| **Median** | **{0}** | {1} | {2} | {3} | {4} | {5} | |' -f (Format-Seconds $med.DurationMs),(Format-Seconds $med.StartupMs),(Format-Seconds $med.LongestNoProgressMs),$med.PeakWorkingSetMB,$med.PeakPrivateMB,(Format-Seconds $med.CpuMs)))
$sp=$summary.Spread
if($sp.DurationMs){[void]$md.AppendLine(('| Spread (min-max) | {0}-{1} | | {2}-{3} | {4}-{5} | | | |' -f (Format-Seconds $sp.DurationMs.Min),(Format-Seconds $sp.DurationMs.Max),(Format-Seconds $sp.LongestNoProgressMs.Min),(Format-Seconds $sp.LongestNoProgressMs.Max),$sp.PeakWorkingSetMB.Min,$sp.PeakWorkingSetMB.Max))}
[void]$md.AppendLine()
[void]$md.AppendLine("Longest gap after the engine's first progress update (median): $(Format-Seconds $med.LongestEngineGapMs) s.$(if($null -ne $med.InventoryEstimatedMB){" Estimated inventory memory: $($med.InventoryEstimatedMB) MB."})").AppendLine()
if($cancels.Count){[void]$md.AppendLine('| Cancel trial | At | Phase | Stop-to-exit (ms) | Snapshot left |').AppendLine('|---|---|---|---|---|')
    foreach($x in $cancels){if($x.PSObject.Properties['LatencyMs']){[void]$md.AppendLine(('| {0} | {1:P0} | {2} | {3:N1} | {4} |' -f $x.Trial,$x.AtFraction,$x.Phase,$x.LatencyMs,$x.SnapshotWritten))}else{[void]$md.AppendLine(('| {0} | {1:P0} | {2} | | |' -f $x.Trial,$x.AtFraction,$x.Outcome))}}
    [void]$md.AppendLine()}
if($RealDrive){foreach($x in $runs){[void]$md.AppendLine("Run $($x.Run): $($x.Findings) findings, $($x.AccessIssues) access issues reported. Real-drive totals are not independently verified.")};[void]$md.AppendLine()}
[void]$md.AppendLine("Verification: $($script:checks) checks passed, $($script:failures.Count) failed.")
foreach($line in @($script:failures)+@($script:deviations)+@($script:observations)+@($script:skipped)){[void]$md.AppendLine("- $line")}

# Before/after comparison with an earlier result file.
if($BaselineFile){
    $base=Get-Content -Raw -LiteralPath $BaselineFile|ConvertFrom-Json
    [void]$md.AppendLine().AppendLine('## Compared with baseline').AppendLine()
    $comparable=($base.Mode -eq $summary.Mode) -and ($RealDrive -or ($base.Fixture -and $base.Fixture.Fingerprint -eq $fixtureFingerprint))
    if(-not $comparable){[void]$md.AppendLine('The baseline used a different mode or fixture; the ratios below are not comparable.').AppendLine()}
    [void]$md.AppendLine("Baseline: app $($base.AppVersion) ($($base.AppCommit)), $($base.RanAt).").AppendLine().AppendLine('| Median | Baseline | Current | Current / baseline |').AppendLine('|---|---|---|---|')
    foreach($metric in @('DurationMs','StartupMs','LongestNoProgressMs','LongestEngineGapMs','PeakWorkingSetMB','PeakPrivateMB','CpuMs','CancelLatencyMs')){
        $b=if($base.Median.PSObject.Properties[$metric]){$base.Median.$metric}else{$null};$n=$summary.Median.$metric;$ratio=if($b -and $null -ne $n){'{0:N2}x' -f ($n/$b)}else{'n/a'}
        $bText=if($null -ne $b){'{0:N1}' -f [double]$b}else{'n/a'};$nText=if($null -ne $n){'{0:N1}' -f [double]$n}else{'n/a'}
        [void]$md.AppendLine("| $metric | $bText | $nText | $ratio |")
    }
    [void]$md.AppendLine().AppendLine("Totals verified against the manifest: baseline $(@($base.Failures).Count) failure(s), current $($script:failures.Count) failure(s).")
}
$resultsMd=Join-Path $bench 'Benchmark-Results.md';[IO.File]::WriteAllText($resultsMd,$md.ToString(),[Text.UTF8Encoding]::new($false))

if(-not $RealDrive -and -not $KeepFixture -and $script:failures.Count -eq 0){
    # Remove links first (the link itself only), then the fixture tree. The sentinel is removed last.
    foreach($link in $script:links){$p=Get-FixturePath $link.Rel;if([IO.Directory]::Exists($p)){[IO.Directory]::Delete($p,$false)}}
    [IO.Directory]::Delete($fixtureRoot,$true);[IO.Directory]::Delete($outside,$true)
    # The long-path tree is removed with \\?\ paths, deepest first.
    [void][CdsaBenchNative]::DeleteFile($script:longFile);for($i=$script:longDirs.Count-1;$i -ge 0;$i--){[void][CdsaBenchNative]::RemoveDirectory($script:longDirs[$i])}
    if([IO.Directory]::Exists($longRoot)){[IO.Directory]::Delete($longRoot,$true)}
}
Write-Output $md.ToString()
Write-Output "Results: $resultsJson"
if($script:failures.Count){throw "Benchmark verification failed: $($script:failures.Count) check(s). See $resultsMd"}
