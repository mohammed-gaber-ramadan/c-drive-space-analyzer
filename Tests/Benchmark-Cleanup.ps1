#requires -Version 5.1
# Safe Cleanup benchmark harness (1.6.5). DEVELOPMENT ONLY: lives under Tests\ and is never packaged.
#
# It deletes ONLY generated files inside a disposable fixture: each trial builds a fresh tree under
# <TestDirectory>\<guid>\Local\Temp and points LOCALAPPDATA/APPDATA at that fixture (child processes only), so the
# approved Temp root IS the fixture. It never touches real caches, and it never changes antivirus settings.
#
# Every trial runs in its own powershell.exe, so two app versions (-AppDirectory) never share loaded C# types.
#   Location  : Invoke-SafeCleanupLocation in-process, configured like the worker (1.6.5+: fast mode with a stop
#               signal for Stop.request and the parent; older apps: the worker's per-file stop scriptblock).
#               A read-only listing of the same fixture is timed first ("listing").
#   Worker    : the production SafeCleanup-Worker.ps1 -Mode Clean, from process start to exit.
#   Stop      : a Stop.request is written once a chosen share of the listed files is gone (so it always lands
#               part-way, whatever the machine speed); the latency is the time from just before the file is created
#               to the loop seeing it (and no file handled after that). 1.6.5+ reads the C# signal's
#               timestamps; older apps time the first stop scriptblock that returns true.
#   Parent    : the worker's starting process is killed part-way through; time from kill to worker exit.
# Verified per trial (expected values come from the fixture spec, never from the code under test): deleted files and
# bytes equal the spec, the root folder is kept, the junction inside the fixture is skipped (not followed) and the
# folder it points to is unchanged.
param(
    [Parameter(Mandatory)][string]$TestDirectory,
    [ValidateRange(100,200000)][int]$FileCount=20000,
    [ValidateRange(1,20)][int]$Iterations=3,
    [ValidateRange(0,20)][int]$StopTrials=5,
    [ValidateRange(0,5)][int]$ParentTrials=2,
    # Optional copy of the application to benchmark instead of this checkout (another branch, an extracted ZIP).
    [string]$AppDirectory,
    # Optional Benchmark-Cleanup-Results.json from an earlier run; prints a before/after comparison.
    [string]$BaselineFile,
    [switch]$SkipWorker,
    [switch]$KeepFixture
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(-not $AppDirectory){$AppDirectory=Split-Path $PSScriptRoot -Parent}
$app=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($AppDirectory)
$testRoot=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($TestDirectory)
if($testRoot.TrimEnd('\').Length -le 3){throw 'Refusing to run: TestDirectory must not be a drive root.'}
foreach($real in @($env:USERPROFILE,$env:LOCALAPPDATA,$env:APPDATA,(Join-Path $env:LOCALAPPDATA 'Temp'))){if($real -and $testRoot.TrimEnd('\') -ieq $real.TrimEnd('\')){throw "Refusing to run: TestDirectory must be a dedicated folder, not $real itself."}}
if(-not [IO.File]::Exists((Join-Path $app 'Modules\SafeCleanup.psm1'))){throw "No Safe Cleanup module found in $app"}
$bench=Join-Path $testRoot ([guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($bench)

$script:failures=[Collections.Generic.List[string]]::new();$script:inconclusive=[Collections.Generic.List[string]]::new();$script:checks=0
function Assert([bool]$Condition,[string]$Name){if($Condition){$script:checks++}else{$script:failures.Add("FAIL: $Name")}}
function Get-Median([object[]]$Values){$v=@($Values|Where-Object{$null -ne $_}|ForEach-Object{[double]$_}|Sort-Object);if(-not $v.Count){return $null};$m=[int][Math]::Floor($v.Count/2);if($v.Count % 2){return $v[$m]};return ($v[$m-1]+$v[$m])/2}
function Get-Stats([object[]]$Values){$v=@($Values|Where-Object{$null -ne $_}|ForEach-Object{[double]$_});if(-not $v.Count){return $null};return [pscustomobject]@{Median=[math]::Round((Get-Median $v),3);Min=[math]::Round(($v|Measure-Object -Minimum).Minimum,3);Max=[math]::Round(($v|Measure-Object -Maximum).Maximum,3);Runs=$v.Count}}

# --- Fixture spec: FileCount files in folders of 100 (two levels deep), sizes 256..4351 bytes by index. ---
function Get-FileSize([int]$Index){return 256+(($Index*37) % 4096)}
[int64]$expectedBytes=0;for($i=0;$i -lt $FileCount;$i++){$expectedBytes+=Get-FileSize $i}
$outsideFiles=25
function New-Fixture{
    $root=Join-Path $bench ([guid]::NewGuid().ToString('N'))
    $temp=Join-Path $root 'Local\Temp';$outside=Join-Path $root 'Outside'
    [void][IO.Directory]::CreateDirectory((Join-Path $root 'Roaming'));[void][IO.Directory]::CreateDirectory($outside)
    $buffer=New-Object byte[] 4352
    for($i=0;$i -lt $FileCount;$i++){
        $folder=Join-Path $temp ('g{0:D2}\d{1:D4}' -f ([int][math]::Floor($i/10000)),([int][math]::Floor($i/100)))
        if(($i % 100) -eq 0){[void][IO.Directory]::CreateDirectory($folder)}
        $stream=[IO.File]::Create((Join-Path $folder "f$i.tmp"));try{$stream.Write($buffer,0,(Get-FileSize $i))}finally{$stream.Dispose()}
    }
    for($i=0;$i -lt $outsideFiles;$i++){[IO.File]::WriteAllBytes((Join-Path $outside "keep$i.dat"),[byte[]](1..64))}
    [void](New-Item -ItemType Junction -Path (Join-Path $temp 'zz-link') -Value $outside)
    return [pscustomobject]@{Root=$root;Temp=$temp;Outside=$outside}
}
function Test-FixtureAfter($Fixture,[string]$Label,[int64]$DeletedFiles,[int64]$DeletedBytes,[bool]$Complete){
    $outsideNow=@([IO.Directory]::GetFiles($Fixture.Outside)).Count
    Assert ($outsideNow -eq $outsideFiles) "$Label : the junction target is unchanged ($outsideNow of $outsideFiles files)"
    Assert ([IO.Directory]::Exists($Fixture.Temp) -and [IO.Directory]::Exists((Join-Path $Fixture.Temp 'zz-link'))) "$Label : the root folder and the junction are kept"
    $left=0;foreach($d in [IO.Directory]::GetDirectories($Fixture.Temp)){if(-not(([IO.File]::GetAttributes($d)) -band [IO.FileAttributes]::ReparsePoint)){$left+=@([IO.Directory]::GetFiles($d,'*',[IO.SearchOption]::AllDirectories)).Count}}
    Assert ($left -eq $FileCount-$DeletedFiles) "$Label : files left ($left) equal the spec minus the reported deletions ($($FileCount-$DeletedFiles))"
    if($Complete){Assert ($DeletedFiles -eq $FileCount -and $DeletedBytes -eq $expectedBytes) "$Label : deleted $DeletedFiles files / $DeletedBytes bytes; spec $FileCount / $expectedBytes"}
}
function Remove-Fixture($Fixture){
    if($KeepFixture){return}
    # Remove the junction first (as a link, never its target), then the disposable tree.
    $link=Join-Path $Fixture.Temp 'zz-link';if([IO.Directory]::Exists($link)){[IO.Directory]::Delete($link)}
    if((Join-Path $Fixture.Root '') -like "$bench*"){[IO.Directory]::Delete($Fixture.Root,$true)}
}

# --- Child process: runs one in-process trial against $app with the fixture as LOCALAPPDATA. ---
$childScript=Join-Path $bench 'Trial.ps1'
[IO.File]::WriteAllText($childScript,@'
param([string]$App,[string]$Temp,[string]$Kind,[string]$StopFile,[int]$StopAtPermille,[string]$Out)
Set-StrictMode -Version Latest;$ErrorActionPreference='Stop'
Import-Module (Join-Path $App 'Modules\SafeCleanup.psm1') -Force
$fast=[bool](Get-Command New-SafeCleanupStopSignal -ErrorAction SilentlyContinue)
$signal=$null;$script:stopTs=[long]0;$script:lastCheck=[datetime]::MinValue
# Older apps: the worker's per-file stop check (Stop.request every file, the parent at most every 500 ms).
$shouldStop={param($k) $stop=[IO.File]::Exists($StopFile)
    if(-not $stop -and ([datetime]::UtcNow-$script:lastCheck).TotalMilliseconds -ge 500){$script:lastCheck=[datetime]::UtcNow;[void][Diagnostics.Process]::GetProcessById($PID)}
    if($stop -and $script:stopTs -eq 0){$script:stopTs=[Diagnostics.Stopwatch]::GetTimestamp()};$stop}
if($fast){$signal=New-SafeCleanupStopSignal -StopFile $StopFile -ParentProcessId $PID -ParentStartTicks ((Get-Process -Id $PID).StartTime.Ticks);$shouldStop={param($k) $false}}
$listing=$null
if($Kind -eq 'Location'){$sw=[Diagnostics.Stopwatch]::StartNew();$inv=Get-SafeCleanupInventory $Temp;$listing=$sw.Elapsed.TotalSeconds}
$writer=$null
if($StopAtPermille -gt 0){
    # A second thread waits until the listed file at the chosen point (per mille of the listing order) is gone, so the
    # stop always lands part-way through deletion whatever the machine speed, then writes Stop.request. The time is
    # taken just BEFORE the file is created, so the measured latency is an upper bound.
    $at=[int][math]::Floor($inv.Files.Count*$StopAtPermille/1000);$watch=$inv.Files[$at];if($watch -isnot [string]){$watch=$watch.Path}
    # The writer signals once it is watching, and deletion starts only then: on a slow machine (CI) starting the
    # writer's runspace could otherwise take longer than the whole cleanup, so the stop would land after the end.
    $ready=[Threading.ManualResetEventSlim]::new($false)
    $writer=[powershell]::Create();[void]$writer.AddScript({param($f,$w,$r) $r.Set();$limit=[Diagnostics.Stopwatch]::StartNew();while([IO.File]::Exists($w) -and $limit.Elapsed.TotalSeconds -lt 300){[Threading.Thread]::Sleep(1)};$t=[Diagnostics.Stopwatch]::GetTimestamp();[IO.File]::WriteAllText($f,'Benchmark stop');$t}).AddArgument($StopFile).AddArgument($watch).AddArgument($ready)
    $handle=$writer.BeginInvoke()
    if(-not $ready.Wait(60000)){throw 'The stop writer did not start within 60 s.'}
}
$sw=[Diagnostics.Stopwatch]::StartNew()
$r=if($fast){Invoke-SafeCleanupLocation -Path $Temp -ShouldStop $shouldStop -StopSignal $signal}else{Invoke-SafeCleanupLocation -Path $Temp -ShouldStop $shouldStop}
$seconds=$sw.Elapsed.TotalSeconds
$written=$null;if($writer){$written=[long]@($writer.EndInvoke($handle))[0];$writer.Dispose()}
$observed=if($fast){$signal.StopObservedTimestamp}else{$script:stopTs}
$latencyMs=$null;$lastAfterStop=$null
if($written -and $observed){$latencyMs=($observed-$written)*1000.0/[Diagnostics.Stopwatch]::Frequency}
if($fast -and $observed){$lastAfterStop=($signal.LastFileTimestamp -gt $observed)}
# A stop written only after the last file was handled arrived too late to test anything (the run had nothing left to do).
$stopAfterEnd=$false;if($fast -and $written -and -not $observed -and $signal.LastFileTimestamp -gt 0){$stopAfterEnd=($written -ge $signal.LastFileTimestamp)}
[IO.File]::WriteAllText($Out,(ConvertTo-Json -Depth 4 -InputObject ([pscustomobject]@{Fast=$fast;Seconds=$seconds;ListingSeconds=$listing;Outcome=$r.Outcome;DeletedFiles=$r.DeletedFiles;DeletedBytes=[int64]$r.DeletedBytes;Failed=$r.Failed;SkippedLinks=$r.SkippedLinks;StopLatencyMs=$latencyMs;FileHandledAfterStop=$lastAfterStop;StopAfterEnd=$stopAfterEnd})))
'@,[Text.UTF8Encoding]::new($false))

function Invoke-Child([string]$Arguments){
    $p=Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass $Arguments" -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $bench "$([guid]::NewGuid().ToString('N')).out") -RedirectStandardError (Join-Path $bench "$([guid]::NewGuid().ToString('N')).err")
    [void]$p.Handle;return $p
}
function Use-FixtureEnvironment($Fixture,[scriptblock]$Body){
    $local=$env:LOCALAPPDATA;$roaming=$env:APPDATA
    try{$env:LOCALAPPDATA=Join-Path $Fixture.Root 'Local';$env:APPDATA=Join-Path $Fixture.Root 'Roaming';& $Body}
    finally{$env:LOCALAPPDATA=$local;$env:APPDATA=$roaming}
}
function Invoke-LocationTrial([string]$Label,[int]$StopAtPermille=0){
    $f=New-Fixture;$out=Join-Path $f.Root 'trial.json';$stop=Join-Path $f.Root 'Stop.request'
    Use-FixtureEnvironment $f {$p=Invoke-Child "-File `"$childScript`" -App `"$app`" -Temp `"$($f.Temp)`" -Kind Location -StopFile `"$stop`" -StopAtPermille $StopAtPermille -Out `"$out`"";$p.WaitForExit()
        if($p.ExitCode -ne 0 -or -not [IO.File]::Exists($out)){throw "$Label trial failed (exit $($p.ExitCode)); see $bench"}}
    $r=[IO.File]::ReadAllText($out)|ConvertFrom-Json
    Assert ($r.SkippedLinks -eq 1 -and $r.Failed -eq 0) "$Label : one junction skipped, no failures"
    Test-FixtureAfter $f $Label $r.DeletedFiles $r.DeletedBytes ($StopAtPermille -eq 0)
    Remove-Fixture $f;return $r
}
function Invoke-WorkerTrial([string]$Label,[switch]$KillParent){
    $f=New-Fixture;$out=Join-Path $f.Root 'Out';$history=Join-Path $f.Root 'History'
    $request=Join-Path $f.Root 'request.json'
    [IO.File]::WriteAllText($request,(ConvertTo-Json -Depth 4 -InputObject @{RunId=[guid]::NewGuid().ToString('N');Targets=@(@{Path=$f.Temp;EstimatedBytes=$expectedBytes;EstimatedFiles=$FileCount})}))
    $dummy=$null;$extra=''
    if($KillParent){$dummy=Start-Process powershell.exe -ArgumentList '-NoProfile -Command Start-Sleep -Seconds 600' -WindowStyle Hidden -PassThru;$extra="-ParentProcessId $($dummy.Id) -ParentStartTicks $($dummy.StartTime.Ticks)"}
    try{
        $sw=[Diagnostics.Stopwatch]::StartNew();$killMs=$null
        Use-FixtureEnvironment $f {$script:wp=Invoke-Child "-File `"$(Join-Path $app 'SafeCleanup-Worker.ps1')`" -Mode Clean -RequestFile `"$request`" -OutputDirectory `"$out`" -HistoryDirectory `"$history`" $extra"}
        $p=$script:wp
        if($KillParent){
            # Wait until deletion has started, then remove the starting process.
            $status=Join-Path $out 'Status.json';$deadline=[datetime]::UtcNow.AddSeconds(60)
            while([datetime]::UtcNow -lt $deadline -and -not $p.HasExited){if([IO.File]::Exists($status)){try{$s=[IO.File]::ReadAllText($status)|ConvertFrom-Json;if($s.PSObject.Properties['Processed'] -and $s.Processed -gt 0){break}}catch{}};Start-Sleep -Milliseconds 20}
            $exitedEarly=$p.HasExited
            Stop-Process -Id $dummy.Id -Force;$dummy=$null;$killMs=$sw.Elapsed.TotalMilliseconds
        }
        $p.WaitForExit();$total=$sw.Elapsed.TotalSeconds
        $result=[IO.File]::ReadAllText((Join-Path $out 'Result.json'))|ConvertFrom-Json
        $events=@([IO.File]::ReadAllLines((Join-Path $history 'Cleanup-Audit.jsonl'))|ForEach-Object{($_|ConvertFrom-Json).Event}) -join ','
        Assert ($events -eq 'RunStarted,LocationStarted,LocationFinished,RunFinished') "$Label : correlated audit records ($events)"
        if($KillParent -and ($exitedEarly -or $result.Outcome -eq 'Completed')){
            # The worker finished before the kill landed (a very fast machine): nothing to measure, not a failure.
            $script:inconclusive.Add("INCONCLUSIVE: $Label : the worker finished before the starting process was killed");Test-FixtureAfter $f $Label $result.DeletedFiles $result.DeletedBytes $true
            $r=$null
        }elseif($KillParent){
            Assert ($result.Outcome -eq 'Cancelled' -and $result.StopReason -like '*closed unexpectedly*') "$Label : parent loss stops the run with a clear reason ($($result.Outcome))"
            Test-FixtureAfter $f $Label $result.DeletedFiles $result.DeletedBytes $false
            $r=[pscustomobject]@{Seconds=$total;KillToExitMs=($total*1000-$killMs);DeletedFiles=$result.DeletedFiles}
        }else{
            Assert ($p.ExitCode -eq 0 -and $result.Outcome -eq 'Completed') "$Label : worker completed ($($result.Outcome))"
            Test-FixtureAfter $f $Label $result.DeletedFiles $result.DeletedBytes $true
            $r=[pscustomobject]@{Seconds=$total;DeletedFiles=$result.DeletedFiles}
        }
    }finally{if($dummy){try{Stop-Process -Id $dummy.Id -Force}catch{}}}
    Remove-Fixture $f;return $r
}

Write-Output "Safe Cleanup benchmark: $FileCount files ($expectedBytes bytes) per fixture; app: $app"
$location=[Collections.Generic.List[object]]::new();$worker=[Collections.Generic.List[object]]::new();$stops=[Collections.Generic.List[object]]::new();$parents=[Collections.Generic.List[object]]::new()
for($i=1;$i -le $Iterations;$i++){
    $r=Invoke-LocationTrial "Location run $i";$location.Add($r)
    Write-Output ("Location run {0}: {1:N2} s total ({2:N0} files/s), listing {3:N2} s, fast mode {4}" -f $i,$r.Seconds,($FileCount/$r.Seconds),$r.ListingSeconds,$r.Fast)
    if(-not $SkipWorker){$w=Invoke-WorkerTrial "Worker run $i";$worker.Add($w);Write-Output ("Worker run {0}: {1:N2} s from process start to exit" -f $i,$w.Seconds)}
}
$medianSeconds=Get-Median @($location|ForEach-Object Seconds)
for($i=1;$i -le $StopTrials;$i++){
    # Spread the stop requests across the deletion (after 15% to 75% of the listed files are gone).
    $permille=[int](150+600*($i-1)/[math]::Max(1,$StopTrials-1))
    $r=Invoke-LocationTrial "Stop trial $i" $permille
    if($r.Outcome -eq 'Completed' -and $r.PSObject.Properties['StopAfterEnd'] -and $r.StopAfterEnd){
        # Only when the request was written after the last file: nothing was left to stop, so nothing was tested.
        $script:inconclusive.Add("INCONCLUSIVE: Stop trial $i : the request was written after the last file was handled");continue
    }
    $stops.Add($r)
    Assert ($r.Outcome -eq 'Cancelled' -and $null -ne $r.StopLatencyMs) "Stop trial $i : the location stopped on the request ($($r.Outcome))"
    if($r.Fast){Assert ($r.FileHandledAfterStop -eq $false) "Stop trial $i : no file handled after the stop was seen"}
    Write-Output ("Stop trial {0}: request after {1:N1}% of the files, seen after {2:N2} ms, {3} files deleted before it" -f $i,($permille/10),$r.StopLatencyMs,$r.DeletedFiles)
}
if($StopTrials -gt 0){Assert ($stops.Count -gt 0) 'At least one stop trial actually tested a stop (not all inconclusive)'}
if(-not $SkipWorker){for($i=1;$i -le $ParentTrials;$i++){$r=Invoke-WorkerTrial "Parent trial $i" -KillParent;if(-not $r){continue};$parents.Add($r);Write-Output ("Parent trial {0}: worker exited {1:N0} ms after the starting process was killed ({2} files deleted)" -f $i,$r.KillToExitMs,$r.DeletedFiles)}}

$summary=[pscustomobject]@{
    App=$app;Commit=$(try{(& git -C $app rev-parse --short HEAD 2>$null)}catch{$null});When=[datetime]::Now.ToString('s');Computer='this PC'
    FileCount=$FileCount;FixtureBytes=$expectedBytes;FastMode=[bool]($location|Select-Object -First 1).Fast
    LocationSeconds=Get-Stats @($location|ForEach-Object Seconds);ListingSeconds=Get-Stats @($location|ForEach-Object ListingSeconds)
    FilesPerSecond=$(if($medianSeconds){[math]::Round($FileCount/$medianSeconds,0)}else{$null})
    WorkerSeconds=Get-Stats @($worker|ForEach-Object Seconds);StopLatencyMs=Get-Stats @($stops|ForEach-Object StopLatencyMs)
    ParentKillToExitMs=Get-Stats @($parents|ForEach-Object KillToExitMs);Checks=$script:checks;Failures=$script:failures.ToArray();Inconclusive=$script:inconclusive.ToArray()
}
$resultsPath=Join-Path $bench 'Benchmark-Cleanup-Results.json'
[IO.File]::WriteAllText($resultsPath,(ConvertTo-Json -Depth 5 -InputObject $summary),[Text.UTF8Encoding]::new($false))
function Format-Stat($s,[string]$Unit){if(-not $s){return 'n/a'};return ('{0} {3} (min {1}, max {2}, {4} runs)' -f $s.Median,$s.Min,$s.Max,$Unit,$s.Runs)}
Write-Output ''
Write-Output "Location cleanup (median): $(Format-Stat $summary.LocationSeconds 's'); $($summary.FilesPerSecond) files/s"
Write-Output "Listing only (median):     $(Format-Stat $summary.ListingSeconds 's')"
Write-Output "Worker start to exit:      $(Format-Stat $summary.WorkerSeconds 's')"
Write-Output "Stop latency:              $(Format-Stat $summary.StopLatencyMs 'ms')"
Write-Output "Parent loss to exit:       $(Format-Stat $summary.ParentKillToExitMs 'ms')"
if($BaselineFile){
    $base=[IO.File]::ReadAllText($BaselineFile)|ConvertFrom-Json
    if($base.FileCount -ne $FileCount){Write-Output "Baseline is NOT comparable: it used $($base.FileCount) files."}else{
        Write-Output '';Write-Output '| Measure (median) | Baseline | This run | Change |';Write-Output '|---|---|---|---|'
        foreach($m in @(@('Location cleanup (s)','LocationSeconds'),@('Listing only (s)','ListingSeconds'),@('Worker start to exit (s)','WorkerSeconds'),@('Stop latency (ms)','StopLatencyMs'),@('Parent loss to exit (ms)','ParentKillToExitMs'))){
            $b=$base.($m[1]);$n=$summary.($m[1])
            if($b -and $n){Write-Output ('| {0} | {1} | {2} | {3:N2}x faster |' -f $m[0],$b.Median,$n.Median,($b.Median/[math]::Max(0.001,$n.Median)))}else{Write-Output "| $($m[0]) | n/a | n/a | |"}
        }
    }
}
foreach($n in $script:inconclusive){Write-Output $n}
Write-Output "$script:checks checks passed; $($script:failures.Count) failed; $($script:inconclusive.Count) inconclusive. Results: $resultsPath"
if($script:failures.Count){$script:failures|ForEach-Object{Write-Output $_};exit 1}
if(-not $KeepFixture){Get-ChildItem -LiteralPath $bench -Filter *.out|Remove-Item;Get-ChildItem -LiteralPath $bench -Filter *.err|Remove-Item}
exit 0
