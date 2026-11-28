#requires -Version 5.1
# Which apps are using the files Safe Cleanup left in place (scan-to-action increment 4, slice 1).
# Read-only. After a cleanup run, the files that run recorded as in use (its own failure samples, classified InUse) are
# re-validated and then checked with Windows Restart Manager, ONE FILE PER SESSION, so every app named for a file was
# reported by Windows for that file alone. A list returned for several files at once would not say which app uses which
# file; the view model only ever words such a result as "may be using some of these files", never as per-file counts.
# Restart Manager is used for queries only: RmShutdown and RmRestart are never called, and no process is closed,
# signalled or stopped. Bounded by a file cap and a time budget; whatever was not checked is labelled.
# Links: every path is validated twice, when the candidates are chosen and again just before its own query (same
# checks: approved root, inside it, no link anywhere in the path, still exists). A file that fails the second check is
# excluded, not queried. Restart Manager itself then opens the path, so a folder swapped for a link in the moment after
# that second check could make Windows report the holders of a file elsewhere. That can only change what the panel
# says; nothing is deleted, changed or closed.
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ProgramMaintenance.psm1')
Import-Module (Join-Path $PSScriptRoot 'SafeCleanup.psm1')
Import-Module (Join-Path $PSScriptRoot 'CleanupPolicy.psm1')

if(-not ('CdsaRmQuery' -as [type])){
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
// Ends the read-only check process after a fixed time even if a query hangs or the app that started it is gone.
public static class CdsaCheckDeadline {
    static System.Threading.Timer timer;
    public static void ExitAfter(int seconds) { timer = new System.Threading.Timer(delegate(object s) { Environment.Exit(3); }, null, seconds * 1000, System.Threading.Timeout.Infinite); }
}
public sealed class CdsaRmHolder { public int ProcessId; public long StartTimeUtcTicks; public string AppName; public string ServiceName; public int AppType; }
public sealed class CdsaRmResult { public int Error; public CdsaRmHolder[] Holders = new CdsaRmHolder[0]; }
// Windows Restart Manager, query functions only. This class deliberately has no binding for RmShutdown or RmRestart.
public static class CdsaRmQuery {
    [StructLayout(LayoutKind.Sequential)]
    struct RM_UNIQUE_PROCESS { public int dwProcessId; public uint StartLow; public uint StartHigh; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct RM_PROCESS_INFO {
        public RM_UNIQUE_PROCESS Process;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string strAppName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string strServiceShortName;
        public int ApplicationType; public uint AppStatus; public uint TSSessionId;
        [MarshalAs(UnmanagedType.Bool)] public bool bRestartable;
    }
    [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)] static extern int RmStartSession(out uint handle, int flags, StringBuilder key);
    [DllImport("rstrtmgr.dll", CharSet = CharSet.Unicode)] static extern int RmRegisterResources(uint handle, uint nFiles, string[] files, uint nApps, RM_UNIQUE_PROCESS[] apps, uint nServices, string[] services);
    [DllImport("rstrtmgr.dll")] static extern int RmGetList(uint handle, out uint needed, ref uint count, [In, Out] RM_PROCESS_INFO[] info, ref uint rebootReasons);
    [DllImport("rstrtmgr.dll")] static extern int RmEndSession(uint handle);
    const int ERROR_MORE_DATA = 234;
    // One session for the given files. The app calls it with exactly one file per call (per-file attribution).
    public static CdsaRmResult Query(string[] files) {
        var result = new CdsaRmResult(); uint handle; var key = new StringBuilder(64);
        int e = RmStartSession(out handle, 0, key);
        if (e != 0) { result.Error = e; return result; }
        try {
            e = RmRegisterResources(handle, (uint)files.Length, files, 0, null, 0, null);
            if (e != 0) { result.Error = e; return result; }
            for (int attempt = 0; attempt < 4; attempt++) {
                uint needed = 0, count = 0, reasons = 0;
                e = RmGetList(handle, out needed, ref count, null, ref reasons);
                if (e == 0) return result;                       // Windows reported no process
                if (e != ERROR_MORE_DATA) { result.Error = e; return result; }
                var info = new RM_PROCESS_INFO[needed]; count = needed;
                e = RmGetList(handle, out needed, ref count, info, ref reasons);
                if (e == ERROR_MORE_DATA) continue;              // the list grew between the two calls
                if (e != 0) { result.Error = e; return result; }
                var list = new List<CdsaRmHolder>();
                for (int i = 0; i < count; i++) {
                    long ft = ((long)info[i].Process.StartHigh << 32) | info[i].Process.StartLow; long ticks = 0;
                    try { ticks = DateTime.FromFileTimeUtc(ft).Ticks; } catch { ticks = 0; }
                    list.Add(new CdsaRmHolder { ProcessId = info[i].Process.dwProcessId, StartTimeUtcTicks = ticks, AppName = info[i].strAppName, ServiceName = info[i].strServiceShortName, AppType = info[i].ApplicationType });
                }
                result.Holders = list.ToArray(); return result;
            }
            result.Error = ERROR_MORE_DATA; return result;
        } finally { RmEndSession(handle); }
    }
}
'@
}

$script:InUseCheckSchema=1
$script:NotRevalidatedText=@{
    NotApproved='its location is no longer an approved Safe Cleanup location'
    NotLocal='it is not a local file path'
    Outside='it is outside the cleaned location'
    Link='a link is in its path, and links are never followed'
    Gone='it no longer exists'
    Unreadable='its details could not be read'
}

function Invoke-RestartManagerQuery([string[]]$Paths){
    # Read-only Restart Manager query (see CdsaRmQuery). Returns @{Error; Holders}.
    $r=[CdsaRmQuery]::Query([string[]]@($Paths))
    return [pscustomobject]@{Error=[int]$r.Error;Holders=@($r.Holders|ForEach-Object{[pscustomobject]@{AppName=[string]$_.AppName;ServiceName=[string]$_.ServiceName;ProcessId=[int]$_.ProcessId;StartTime=$(if($_.StartTimeUtcTicks -gt 0){([datetime]::new([int64]$_.StartTimeUtcTicks,[DateTimeKind]::Utc)).ToString('o')}else{$null});AppType=[int]$_.AppType}})}
}

function ConvertTo-InUseCheckPath([string]$Path){
    # Same rules as Get-LocalPath (absolute local drive path, no drive root, no alternate data stream) but WITHOUT
    # expanding environment variables: the path is the literal name the cleanup recorded (it deletes by that name).
    if([string]::IsNullOrWhiteSpace($Path) -or $Path -notmatch '^[A-Za-z]:\\' -or $Path.StartsWith('\\')){throw 'Only absolute local drive paths are supported.'}
    $full=[IO.Path]::GetFullPath($Path).TrimEnd('\')
    if($full.Length -le 3 -or $full.Substring(2).Contains(':')){throw 'Drive roots and alternate data streams are not supported.'}
    return $full
}

function Get-InUseCheckPathProblem([string]$Full,[string]$Root,[scriptblock]$LinkCheck,[scriptblock]$TestHook=$null){
    # The per-file checks, run when candidates are chosen and again just before each query. '' means the file may be
    # queried; otherwise Outside, NotApproved, Link or Gone.
    if(-not $Root -or -not (Test-ApprovedCleanupRoot $Root)){return 'NotApproved'}
    if(-not (Test-PathInside $Full $Root)){return 'Outside'}
    if(-not (& $LinkCheck $Full)){return 'Link'}
    if(-not [IO.File]::Exists($Full)){return 'Gone'}
    # The file can disappear at any moment after the existence check (its own app removes it). Anything that fails
    # because it is gone counts as Gone; any other failure to read it is Unreadable. Either way it is not queried and
    # the other files continue. -TestHook (tests only) runs between the checks to make that moment deterministic.
    try{
        if($TestHook){& $TestHook 'Exists' $Full}
        if(-not (Test-NoLinkInChain $Full)){if(-not [IO.File]::Exists($Full)){return 'Gone'};return 'Link'}
        if($TestHook){& $TestHook 'LinkChain' $Full}
        if(([IO.File]::GetAttributes($Full) -band [IO.FileAttributes]::ReparsePoint) -ne 0){return 'Link'}
    }catch{if(-not [IO.File]::Exists($Full)){return 'Gone'};return 'Unreadable'}
    return ''
}

function Get-InUseCheckCandidates {
    # The files this run recorded as in use, each re-validated before any check: the run's location must still be an
    # approved Safe Cleanup root reached without a link, the file must lie strictly inside it, no element of its path
    # may be a link, and it must still exist. Only the run's own recorded samples are used (Result.json); nothing else.
    # RecordedInUse counts distinct files (a path recorded twice is one file).
    param($Result,[scriptblock]$LinkCheck={param($p) Test-NoReparseAncestor $p})
    $prop={param($o,$n) if($null -ne $o -and $o.PSObject.Properties[$n]){$o.$n}else{$null}}
    $candidates=[Collections.Generic.List[object]]::new();$skipped=[Collections.Generic.List[object]]::new();$seen=@{}
    $recordedSamples=0;$recordedInUse=0;[int64]$failedFiles=0
    $locations=@(& $prop $Result 'Locations')|Where-Object{$_}
    foreach($location in $locations){
        $failedFiles+=[int64](& $prop $location 'FailedFiles')
        $samples=@(@(& $prop $location 'FailureSamples')|Where-Object{$_ -is [string] -and $_})
        $recordedSamples+=$samples.Count
        $inUse=@($samples|Where-Object{(Get-SafeCleanupFailureCategory $_) -eq 'InUse'})
        if(-not $inUse.Count){continue}
        $root=$null
        if([string](& $prop $location 'Outcome') -ne 'Refused'){$target=Resolve-SafeCleanupTarget ([string](& $prop $location 'Path'));if($target.Approved){$root=$target.Path}}
        foreach($sample in $inUse){
            $path=(Split-SafeCleanupSample $sample).Path;$reason=''
            $full=$null;try{$full=ConvertTo-InUseCheckPath $path}catch{$reason='NotLocal'}
            if(-not $reason){try{$reason=Get-InUseCheckPathProblem $full $root $LinkCheck}catch{$reason='Unreadable'}}
            $key=$(if($full){$full.ToLowerInvariant()}else{$path.ToLowerInvariant()})
            if($seen.ContainsKey($key)){continue};$seen[$key]=$true;$recordedInUse++
            if($reason){$skipped.Add([pscustomobject]@{Path=$path;Reason=$reason});continue}
            [int64]$bytes=0;try{$bytes=(New-Object IO.FileInfo $full).Length}catch{}
            $candidates.Add([pscustomobject]@{Path=$full;Root=$root;Bytes=$bytes})
        }
    }
    return [pscustomobject]@{Candidates=$candidates.ToArray();NotRevalidated=$skipped.ToArray();RecordedSamples=$recordedSamples;RecordedInUse=$recordedInUse;RecordedFailedFiles=$failedFiles}
}

function Invoke-InUseCheck {
    # Re-validates the run's in-use files and asks Restart Manager about each one in its own session, up to -FileCap
    # files and about -TimeBudgetSeconds (checked between files). Each file is checked again just before its own query;
    # one that fails is excluded (added to NotRevalidated) and not queried. -Query, -BeforeRecheck and -RecheckHook are
    # test seams. -OnProgress receives a snapshot (Complete=$false, NotReached=files not yet reached) after every file,
    # so the worker can save partial results that survive a stop.
    param($Result,[ValidateRange(0,1000)][int]$FileCap=50,[ValidateRange(0,300)][double]$TimeBudgetSeconds=5,
        [scriptblock]$Query={param($Path) Invoke-RestartManagerQuery @($Path)},[scriptblock]$LinkCheck=$null,[scriptblock]$BeforeRecheck=$null,[scriptblock]$RecheckHook=$null,[scriptblock]$OnProgress=$null)
    $linkRule=if($LinkCheck){$LinkCheck}else{{param($p) Test-NoReparseAncestor $p}}
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $selection=if($LinkCheck){Get-InUseCheckCandidates $Result $LinkCheck}else{Get-InUseCheckCandidates $Result}
    $files=[Collections.Generic.List[object]]::new();$notCheckedCap=0;$notCheckedTime=0;$stoppedByTime=$false
    $excluded=[Collections.Generic.List[object]]::new();foreach($s in @($selection.NotRevalidated)){$excluded.Add($s)}
    $eligible=@($selection.Candidates).Count;$processed=0
    $build={param([bool]$Complete,[int]$NotReached)
        $partial=($notCheckedCap -gt 0 -or $stoppedByTime)
        [pscustomobject]@{SchemaVersion=$script:InUseCheckSchema;Kind='PerFile';Outcome=$(if($selection.RecordedInUse -eq 0){'NoCandidates'}elseif($partial -or -not $Complete){'Partial'}else{'Completed'})
            Complete=$Complete;NotReached=$NotReached
            CheckedAt=[datetime]::UtcNow.ToString('o');ElapsedSeconds=[math]::Round($watch.Elapsed.TotalSeconds,3);FileCap=$FileCap;TimeBudgetSeconds=$TimeBudgetSeconds
            RecordedFailedFiles=$selection.RecordedFailedFiles;RecordedSamples=$selection.RecordedSamples;RecordedInUse=$selection.RecordedInUse
            Eligible=$eligible;Checked=$files.Count;NotCheckedCap=$notCheckedCap;NotCheckedTime=$notCheckedTime;StoppedByTime=$stoppedByTime
            NotRevalidated=$excluded.ToArray();Files=$files.ToArray();Batches=@()}
    }
    foreach($candidate in $selection.Candidates){
        $processed++
        if($files.Count -ge $FileCap){$notCheckedCap++;continue}
        if($stoppedByTime -or $watch.Elapsed.TotalSeconds -ge $TimeBudgetSeconds){$stoppedByTime=$true;$notCheckedTime++;continue}
        if($BeforeRecheck){& $BeforeRecheck $candidate.Path}
        $problem='';try{$problem=Get-InUseCheckPathProblem $candidate.Path $candidate.Root $linkRule $RecheckHook}catch{$problem='Unreadable'}
        if($problem){$excluded.Add([pscustomobject]@{Path=$candidate.Path;Reason=$problem;AtQuery=$true});if($OnProgress){& $OnProgress (& $build $false ($eligible-$processed))};continue}
        $rmError=0;$holders=@()
        try{$answer=& $Query $candidate.Path;$rmError=[int]$answer.Error;$holders=@($answer.Holders|Where-Object{$_})}catch{$rmError=-1}
        $status=if($rmError -ne 0){'Error'}elseif($holders.Count){'Attributed'}else{'NoneReported'}
        $files.Add([pscustomobject]@{Path=$candidate.Path;Bytes=$candidate.Bytes;Status=$status;Error=$rmError;Holders=$holders})
        if($OnProgress){& $OnProgress (& $build $false ($eligible-$processed))}
    }
    return (& $build $true 0)
}

function Get-InUseCheckView {
    # Pure presentation (no I/O) of an InUse-Check.json, or of the checking / unavailable states. Counts and sizes per
    # app come only from per-file results (each file had its own Restart Manager session). A batch result (several
    # files in one session, in Batches) is only ever worded as "may be using some of these files", without counts.
    # -Stopped: the app stopped the check before it finished (the report was dismissed, another run was shown, or it
    # timed out with -StoppedWhy). With a partial snapshot, what was already checked is shown with honest coverage.
    param($Check=$null,[switch]$Checking,[string]$Unavailable='',[switch]$Stopped,[string]$StoppedWhy='')
    $prop={param($o,$n) if($null -ne $o -and $o.PSObject.Properties[$n]){$o.$n}else{$null}}
    $n0={param($v) ('{0:N0}' -f [int64]$v)}
    $files={param($v,$noun='file') if([int64]$v -eq 1){"1 $noun"}else{"$(& $n0 $v) ${noun}s"}}
    $view=[pscustomobject]@{State='';Status='';Lines=@();Coverage='';Note='';Attributed=@()}
    $evidence='This is what Windows Restart Manager reported at the time of the check, not proof: apps open and release files all the time. The app never closes, signals or stops other programs.'
    if($Checking){$view.State='Checking';$view.Status='Asking Windows which apps are using the files left in place... The results above are complete; this only adds detail.';return $view}
    if($Stopped -and $null -eq $Check -and -not $Unavailable){$view.State='Stopped';$view.Status="The app check was stopped before it finished$(if($StoppedWhy){" ($StoppedWhy)"}); Windows did not report which apps use these files. The totals above are unchanged; you can still choose Review again.";return $view}
    $schema=& $prop $Check 'SchemaVersion'
    if($Unavailable -or $null -eq $Check -or $null -eq $schema -or [int]$schema -gt $script:InUseCheckSchema){
        $why=if($Unavailable){$Unavailable}elseif($null -ne $schema -and [int]$schema -gt $script:InUseCheckSchema){'the check was written by a newer version of the app'}else{'the check did not produce a result'}
        $view.State='Unavailable';$view.Status="App check unavailable: $why. The totals above are unchanged; you can still choose Review again.";return $view
    }
    $view.State='Done'
    $incomplete=($Stopped -or ($null -ne (& $prop $Check 'Complete') -and -not [bool](& $prop $Check 'Complete')))
    if($incomplete){$view.State='Stopped'}
    $when='';$parsed=[datetime]::MinValue;if([datetime]::TryParse([string](& $prop $Check 'CheckedAt'),[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind,[ref]$parsed)){$when=$parsed.ToLocalTime().ToString('HH:mm')}
    $recorded=[int64](& $prop $Check 'RecordedInUse');$checked=[int64](& $prop $Check 'Checked')
    if($recorded -eq 0){$view.Status='No file in this run was recorded as in use by another app, so there was nothing to check.';return $view}
    $results=@(@(& $prop $Check 'Files')|Where-Object{$_})
    $lines=[Collections.Generic.List[string]]::new()
    # Group per-file results by app (name + kind). A file used by several apps counts once for each of them.
    $groups=[ordered]@{};$multi=0
    foreach($f in $results){
        if([string](& $prop $f 'Status') -ne 'Attributed'){continue}
        $appsForFile=@{}
        foreach($h in @(& $prop $f 'Holders')){
            if(-not $h){continue}
            $type=[int](& $prop $h 'AppType');$name=([string](& $prop $h 'AppName')).Trim();$service=([string](& $prop $h 'ServiceName')).Trim()
            # Only named programs of a known desktop kind (main window, other window, console) get a "close it" step.
            # Unknown kind (0) can be a service or system process Restart Manager could not inspect; Critical (1000) is
            # any process Restart Manager will not shut down, not only Windows itself.
            $kind=switch($type){1{'App'}2{'App'}5{'App'}3{'Service'}1000{'Critical'}4{'Explorer'}default{'Unclassified'}}
            if(-not $name){if($service){$name=$service}else{$name="a program Windows did not name (process $([int](& $prop $h 'ProcessId')))";if($kind -eq 'App'){$kind='Unclassified'}}}
            $key=($kind+'|'+$name).ToLowerInvariant()
            if($appsForFile.ContainsKey($key)){continue};$appsForFile[$key]=$true
            if(-not $groups.Contains($key)){$groups[$key]=[pscustomobject]@{Name=$name;Kind=$kind;Files=0;Bytes=[int64]0;ProcessIds=[Collections.Generic.List[int]]::new()}}
            $g=$groups[$key];$g.Files++;$g.Bytes+=[int64](& $prop $f 'Bytes');$pidValue=[int](& $prop $h 'ProcessId');if(-not $g.ProcessIds.Contains($pidValue)){$g.ProcessIds.Add($pidValue)}
        }
        # Overlap only when different apps (after merging processes of the same app) hold the same file.
        if($appsForFile.Count -gt 1){$multi++}
    }
    $ordered=@($groups.Values|Sort-Object @{Expression={$_.Files};Descending=$true},Name)
    foreach($g in $ordered){
        $what="$(& $files $g.Files) checked here ($(Format-SafeCleanupSize $g.Bytes))"
        $who=if($g.ProcessIds.Count -gt 1){"$($g.Name) ($($g.ProcessIds.Count) processes)"}else{$g.Name}
        $line=switch($g.Kind){
            'Service'{"Windows reported that $who, a Windows service, is using $what. In use by Windows; these usually clear after a restart."}
            'Critical'{"Windows reported that $who, a program Windows treats as critical, is using $what. The app does not suggest closing it; these usually clear after a restart."}
            'Explorer'{"Windows reported that $who is using $what. Close the File Explorer windows that show these folders, then choose Review again."}
            'Unclassified'{"Windows reported that $who is using $what. Windows did not say what kind of program this is, so the app suggests no step; these often clear after a restart."}
            default{"Windows reported that $who is using $what. Close $($g.Name) normally, then choose Review again."}
        }
        $lines.Add($line)
    }
    $view.Attributed=@($ordered|ForEach-Object{[pscustomobject]@{Name=$_.Name;Kind=$_.Kind;Files=$_.Files;Bytes=$_.Bytes;ProcessIds=$_.ProcessIds.ToArray()}})
    if($multi -gt 0){$lines.Add("$(& $files $multi) $(if($multi -eq 1){'is'}else{'are'}) used by more than one app at once, so the counts above overlap.")}
    # Batch results never become per-file counts or sizes.
    foreach($b in @(@(& $prop $Check 'Batches')|Where-Object{$_})){
        $names=@(@(& $prop $b 'Holders')|Where-Object{$_}|ForEach-Object{$n=([string](& $prop $_ 'AppName')).Trim();if(-not $n){$n=([string](& $prop $_ 'ServiceName')).Trim()};if($n){$n}}|Select-Object -Unique)
        $count=@(@(& $prop $b 'Paths')|Where-Object{$_}).Count
        if($names.Count){$lines.Add("For a group of $(& $files $count) checked together, Windows reported that one of these apps may be using some of them: $($names -join ', '). It did not say which app uses which file.")}
    }
    $none=@($results|Where-Object{[string](& $prop $_ 'Status') -eq 'NoneReported'}).Count
    if($none -gt 0){$lines.Add("Windows did not report any app for $(& $files $none) checked here. $(if($none -eq 1){'It'}else{'They'}) may have been released since the cleanup, or $(if($none -eq 1){'is'}else{'are'}) held in a way Windows cannot identify. Choose Review again to try once more.")}
    $errors=@($results|Where-Object{[string](& $prop $_ 'Status') -eq 'Error'})
    foreach($code in @($errors|ForEach-Object{[int](& $prop $_ 'Error')}|Sort-Object -Unique)){
        $k=@($errors|Where-Object{[int](& $prop $_ 'Error') -eq $code}).Count
        $detail=switch($code){5{'access denied'}-1{'the check failed'}default{"Windows error $code"}}
        $lines.Add("Windows could not identify the app for $(& $files $k) ($detail). The app does not guess.")
    }
    foreach($reason in 'Gone','Link','Outside','NotApproved','NotLocal','Unreadable'){
        $k=@(@(& $prop $Check 'NotRevalidated')|Where-Object{$_ -and [string](& $prop $_ 'Reason') -eq $reason}).Count
        if($k -gt 0){$lines.Add("$(& $files $k) not checked: $($script:NotRevalidatedText[$reason]).")}
    }
    $view.Lines=$lines.ToArray()
    $view.Status=if($ordered.Count){"Windows identified $(& $files $ordered.Count 'app') using files that were left in place."}elseif($checked -gt 0){'Windows did not identify an app for the files checked.'}else{'No file could be checked.'}
    # Coverage: what was checked out of what this run recorded, and why anything was left unchecked.
    $cov=[Collections.Generic.List[string]]::new()
    $cov.Add("Checked $(& $n0 $checked) of $(& $n0 $recorded) recorded in-use $(if($recorded -eq 1){'file'}else{'files'})$(if($when){" at $when"}).")
    $cap=[int64](& $prop $Check 'NotCheckedCap');$timeLeft=[int64](& $prop $Check 'NotCheckedTime')
    if($cap -gt 0){$cov.Add("$(& $files $cap) not checked: the check stops after $(& $n0 (& $prop $Check 'FileCap')) files.")}
    if([bool](& $prop $Check 'StoppedByTime')){$cov.Add("Check stopped after $([double](& $prop $Check 'TimeBudgetSeconds')) seconds; $(& $files $timeLeft) not checked.")}
    if($incomplete){$left=[int64](& $prop $Check 'NotReached');$cov.Add("The app check was stopped before it finished$(if($StoppedWhy){" ($StoppedWhy)"}); $(if($left -gt 0){"$(& $files $left) not checked."}else{'these results cover only the files it had already checked.'})")}
    $samples=[int64](& $prop $Check 'RecordedSamples');$failed=[int64](& $prop $Check 'RecordedFailedFiles')
    if($failed -gt $samples){$cov.Add("Only the recorded examples were checked (up to 20 are kept per location); the other $(& $n0 ($failed-$samples)) files left in place were not checked.")}
    $view.Coverage=$cov -join ' '
    $view.Note=$evidence
    return $view
}

Export-ModuleMember -Function Invoke-RestartManagerQuery,Get-InUseCheckCandidates,Invoke-InUseCheck,Get-InUseCheckView
