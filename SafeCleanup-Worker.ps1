#requires -Version 5.1
# Background Safe Cleanup worker. The UI never deletes files itself.
#   -Mode Preview : read-only measurement of the requested locations (for the confirmation dialog).
#   -Mode Clean   : validates every location again and cleans it, writing correlated audit records.
#   -Mode InUseCheck : read-only. Asks Windows Restart Manager which apps are using the files a finished run recorded
#                    as in use (one file per session, re-validated first, capped), writing InUse-Check.json. It never
#                    deletes, closes or signals anything, takes no cleanup lock, and may be stopped by the app at any time.
# Stopping is cooperative: the worker checks for <OutputDirectory>\Stop.request (and whether the app that
# started it is still running) before every file, and stops at that boundary. It is never force-terminated.
# Clean mode runs the shared module in fast mode: the C# loop checks a stop signal for the same two conditions
# before every file, and this script's own check runs between chunks and at the test-hook file counts.
param(
    [Parameter(Mandatory)][ValidateSet('Preview','Clean','InUseCheck')][string]$Mode,
    [Parameter(Mandatory)][string]$RequestFile,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [string]$HistoryDirectory,
    [int]$ParentProcessId=0,
    [long]$ParentStartTicks=0,
    # Test-only hooks (used by fixture tests; never set by the app):
    [int]$TestHoldAfterFiles=-1,   # after N files, wait for a stop request or a missing parent (max 120 s)
    [int]$TestFailAfterFiles=-1,   # after N files, raise an injected failure
    [string]$TestInUseFixture='',  # InUseCheck: write this canned InUse-Check.json instead of querying Windows
    [int]$TestInUseHoldSeconds=0,  # InUseCheck: wait this long first (the app's own time limit is tested with it)
    [switch]$TestInUseFail,        # InUseCheck: raise an injected failure (no InUse-Check.json is written)
    [int]$TestInUseHoldAfterFiles=0 # InUseCheck: after N files, wait (up to 60 s) so a test can stop the check mid-way
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'Modules\SafeCleanup.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'Modules\AppData.psm1') -Force
if(-not $HistoryDirectory){$HistoryDirectory=(Get-CdsaPaths).History}
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$statusPath=Join-Path $OutputDirectory 'Status.json'
$stopPath=Join-Path $OutputDirectory 'Stop.request'
$script:lastStatus=[datetime]::MinValue;$script:lastParentCheck=[datetime]::MinValue;$script:parentGone=$false

function Write-JsonAtomic([string]$Path,$Value){
    $temp=$Path+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    [IO.File]::WriteAllText($temp,(ConvertTo-Json -InputObject $Value -Depth 8),[Text.UTF8Encoding]::new($false))
    # [NullString]::Value passes a real null; PowerShell would turn $null into "" (an illegal backup path).
    if([IO.File]::Exists($Path)){[IO.File]::Replace($temp,$Path,[NullString]::Value)}else{[IO.File]::Move($temp,$Path)}
}
function Publish-Status([hashtable]$Values,[switch]$Force){
    $now=[datetime]::UtcNow
    if(-not $Force -and ($now-$script:lastStatus).TotalMilliseconds -lt 250){return}
    $script:lastStatus=$now;$Values['Mode']=$Mode;$Values['Updated']=$now.ToString('o')
    # The replace can meet a brief open of either file (the app reading Status.json, or a real-time scanner opening the
    # just-written temp file) and fail with a sharing violation. Forced writes (phase changes the app waits for) retry
    # the replace of the same temp file for up to about 2 s; routine progress writes try once. Seen in the close-race
    # self-test: the first replace after Status.json was created failed for about 1 s.
    $attempts=if($Force){80}else{1};$failure=$null
    $temp=$statusPath+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    try{[IO.File]::WriteAllText($temp,(ConvertTo-Json -InputObject ([pscustomobject]$Values) -Depth 8),[Text.UTF8Encoding]::new($false))}catch{$failure=$_.Exception;$attempts=0}
    for($attempt=1;$attempt -le $attempts;$attempt++){
        try{if([IO.File]::Exists($statusPath)){[IO.File]::Replace($temp,$statusPath,[NullString]::Value)}else{[IO.File]::Move($temp,$statusPath)};return}
        catch{$failure=$_.Exception;if($attempt -lt $attempts){Start-Sleep -Milliseconds 25}}
    }
    try{if([IO.File]::Exists($temp)){[IO.File]::Delete($temp)}}catch{}
    # Status is advisory; never stop cleanup for it, but keep the first error for diagnosis.
    $errorPath=Join-Path $OutputDirectory 'Status-Error.txt';if(-not [IO.File]::Exists($errorPath)){try{[IO.File]::WriteAllText($errorPath,"Status '$($Values['Phase'])' not written after $attempts attempt(s): "+$failure.ToString())}catch{}}
}
function Test-ParentGone {
    if($ParentProcessId -le 0){return $false}
    if($script:parentGone){return $true}
    if(([datetime]::UtcNow-$script:lastParentCheck).TotalMilliseconds -lt 500){return $false}
    $script:lastParentCheck=[datetime]::UtcNow
    try{$parent=[Diagnostics.Process]::GetProcessById($ParentProcessId);if($ParentStartTicks -gt 0 -and $parent.StartTime.Ticks -ne $ParentStartTicks){$script:parentGone=$true}}catch{$script:parentGone=$true}
    return $script:parentGone
}
function Get-StopReason {
    if([IO.File]::Exists($stopPath)){$text='';try{$text=([IO.File]::ReadAllText($stopPath)).Trim()}catch{};if($text){return $text};return 'Stop requested'}
    if($script:parentGone -or ($script:signal -and $script:signal.ParentGone)){return 'The app that started this cleanup closed unexpectedly'}
    return ''
}
# The C# stop signal used in Clean mode. It counts files that passed the stop check (FilesStarted) and hands
# control back at the test-hook counts, so the hooks below fire before exactly file N+1, as they did before 1.6.5.
$script:signal=$null;$script:failFired=$false;$script:holdFired=$false
$shouldStop={param($Kind)
    if($Kind -ne 'file'){return ([IO.File]::Exists($stopPath) -or (Test-ParentGone))}
    $done=$script:signal.FilesStarted
    if($TestFailAfterFiles -ge 0 -and $done -eq $TestFailAfterFiles -and -not $script:failFired){$script:failFired=$true;throw 'Injected test failure (TestFailAfterFiles).'}
    if($TestHoldAfterFiles -ge 0 -and $done -eq $TestHoldAfterFiles -and -not $script:holdFired){
        $script:holdFired=$true
        Publish-Status @{Phase='Holding';Message="Test hold after $TestHoldAfterFiles file(s)"} -Force
        $holdUntil=[datetime]::UtcNow.AddSeconds(120)
        while([datetime]::UtcNow -lt $holdUntil -and -not [IO.File]::Exists($stopPath)){$script:lastParentCheck=[datetime]::MinValue;if(Test-ParentGone){break};Start-Sleep -Milliseconds 100}
    }
    return ([IO.File]::Exists($stopPath) -or (Test-ParentGone))
}

if($Mode -eq 'InUseCheck'){
    # Read-only and independent of the cleanup lock: it only reads a finished run's Result.json and queries Windows.
    try{
        Import-Module (Join-Path $PSScriptRoot 'Modules\InUseCheck.psm1') -Force
        # Self-deadline: the process ends after 45 s even if a query hangs or the app that started it is gone.
        [CdsaCheckDeadline]::ExitAfter(45)
        Publish-Status @{Phase='InUseCheck';Message='Asking Windows which apps are using the files left in place...'} -Force
        if($TestInUseHoldSeconds -gt 0){Start-Sleep -Seconds $TestInUseHoldSeconds}
        if($TestInUseFail){throw 'Injected test failure (TestInUseFail).'}
        $request=[IO.File]::ReadAllText($RequestFile)|ConvertFrom-Json
        $outPath=Join-Path $OutputDirectory 'InUse-Check.json'
        if($TestInUseFixture){$check=[IO.File]::ReadAllText($TestInUseFixture)|ConvertFrom-Json}
        else{
            $result=[IO.File]::ReadAllText([string]$request.ResultFile)|ConvertFrom-Json
            $cap=if($request.PSObject.Properties['FileCap']){[int]$request.FileCap}else{50}
            $budget=if($request.PSObject.Properties['TimeBudgetSeconds']){[double]$request.TimeBudgetSeconds}else{5}
            # After every file, the results so far are saved, so a check stopped part-way still shows what it found.
            $partialPath=Join-Path $OutputDirectory 'InUse-Check-Partial.json';$script:inUseHeld=$false
            $onProgress={param($snap) Write-JsonAtomic $partialPath $snap
                if($TestInUseHoldAfterFiles -gt 0 -and -not $script:inUseHeld -and ($snap.Eligible-$snap.NotReached) -ge $TestInUseHoldAfterFiles){$script:inUseHeld=$true;Start-Sleep -Seconds 60}}
            $check=Invoke-InUseCheck -Result $result -FileCap $cap -TimeBudgetSeconds $budget -OnProgress $onProgress
        }
        Write-JsonAtomic $outPath $check
        Publish-Status @{Phase='Done';Message='App check complete.'} -Force
        exit 0
    }catch{
        try{[IO.File]::WriteAllText((Join-Path $OutputDirectory 'Failure.txt'),($_.Exception.ToString()+[Environment]::NewLine+$_.ScriptStackTrace))}catch{}
        exit 1
    }
}

$mutex=New-Object Threading.Mutex($false,(Get-SafeCleanupMutexName $HistoryDirectory))
$owned=$false
try{
    try{$owned=$mutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$owned=$true}
    if(-not $owned){
        Write-JsonAtomic (Join-Path $OutputDirectory 'Result.json') ([pscustomobject]@{Mode=$Mode;Outcome='Refused';Error='Another Safe Cleanup is already running. Wait for it to finish.'})
        exit 2
    }
    $request=[IO.File]::ReadAllText($RequestFile)|ConvertFrom-Json
    if($Mode -eq 'Preview'){
        $paths=if($request.PSObject.Properties['Paths']){@($request.Paths|ForEach-Object{[string]$_})}else{@()}
        $selection=Get-SafeCleanupTargets $paths
        $measured=[Collections.Generic.List[object]]::new();$i=0
        foreach($target in $selection.Targets){
            $i++;Publish-Status @{Phase='Preview';Message="Measuring $i of $($selection.Targets.Count): $($target.Path)";Percent=[int](90*($i-1)/[math]::Max(1,$selection.Targets.Count))} -Force
            $m=Measure-SafeCleanupLocation $target.Path {[IO.File]::Exists($stopPath) -or (Test-ParentGone)}
            if($m.Stopped){break}
            $measured.Add($m)
        }
        $stopped=([IO.File]::Exists($stopPath) -or $script:parentGone)
        Write-JsonAtomic (Join-Path $OutputDirectory 'Preview.json') ([pscustomobject]@{Targets=$measured.ToArray();Rejected=$selection.Rejected;Stopped=$stopped})
        Publish-Status @{Phase='Done';Message='Preview complete.';Percent=100} -Force
        exit 0
    }
    # Clean
    $targets=if($request.PSObject.Properties['Targets']){@($request.Targets)}else{@()}
    [int64]$plannedFiles=0;foreach($t in $targets){if($t.PSObject.Properties['EstimatedFiles'] -and $null -ne $t.EstimatedFiles){$plannedFiles+=[int64]$t.EstimatedFiles}}
    $script:doneBefore=0;$script:currentSeq=0;$script:totals=@{DeletedFiles=0;DeletedBytes=[int64]0;Failed=0}
    $onProgress={param($state)
        if($state.Phase -eq 'Listing'){
            Publish-Status @{Phase='Listing';Message="Location $($state.Seq) of $($state.Count): listing files in $($state.Path) (nothing deleted yet in this location)";Location=$state.Path;Seq=$state.Seq;Count=$state.Count} -Force
            return
        }
        $processed=$script:doneBefore+$state.Processed
        $percent=if($plannedFiles -gt 0){[int][math]::Min(99,100*$processed/$plannedFiles)}else{-1}
        Publish-Status @{Phase='Cleaning';Message="Location $($state.Seq) of $($state.Count): deleted $($state.DeletedFiles) file(s) so far in $($state.Path)";Percent=$percent;Location=$state.Path;Seq=$state.Seq;Count=$state.Count;Processed=$processed;Planned=$plannedFiles;LocationDeletedFiles=$state.DeletedFiles;LocationDeletedBytes=$state.DeletedBytes;LocationFailed=$state.Failed}
        # Advance the overall count once per location, on its final progress call only.
        if($state.Final){$script:doneBefore+=$state.Processed}
    }
    Publish-Status @{Phase='Cleaning';Message='Starting approved cleanup...';Percent=0} -Force
    $runId=if($request.PSObject.Properties['RunId'] -and $request.RunId){[string]$request.RunId}else{[guid]::NewGuid().ToString('N')}
    $runMode=if($request.PSObject.Properties['Mode'] -and $request.Mode){[string]$request.Mode}else{'Batch'}
    $pauseAt=@($TestFailAfterFiles,$TestHoldAfterFiles|Where-Object{$_ -ge 0}|ForEach-Object{[long]$_})
    $script:signal=New-SafeCleanupStopSignal -StopFile $stopPath -ParentProcessId $ParentProcessId -ParentStartTicks $ParentStartTicks -PauseAt $pauseAt
    $result=Invoke-SafeCleanupRun -Targets $targets -HistoryDirectory $HistoryDirectory -RunId $runId -Mode $runMode -ShouldStop $shouldStop -GetStopReason {Get-StopReason} -OnProgress $onProgress -StopSignal $script:signal
    Write-JsonAtomic (Join-Path $OutputDirectory 'Result.json') $result
    Publish-Status @{Phase='Done';Message="Cleanup $($result.Outcome.ToLowerInvariant()).";Percent=$(if($result.Outcome -eq 'Completed'){100}else{-1})} -Force
    if($result.Outcome -eq 'Failed'){exit 1}
    exit 0
}catch{
    $detail=$_.Exception.ToString()+[Environment]::NewLine+$_.ScriptStackTrace
    try{[IO.File]::WriteAllText((Join-Path $OutputDirectory 'Failure.txt'),$detail)}catch{}
    try{Write-JsonAtomic (Join-Path $OutputDirectory 'Result.json') ([pscustomobject]@{Mode=$Mode;Outcome='Failed';Error=$_.Exception.Message})}catch{}
    exit 1
}finally{if($owned){$mutex.ReleaseMutex()};$mutex.Dispose()}
