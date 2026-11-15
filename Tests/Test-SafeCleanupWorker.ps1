#requires -Version 5.1
# Integration tests for the background Safe Cleanup worker (SafeCleanup-Worker.ps1) and the restart report.
# Every cleanup root is redirected into a disposable fixture through LOCALAPPDATA/APPDATA for this process and the
# workers it starts. Expected counts come from the fixture specification, never from the code under test.
param([Parameter(Mandatory)][string]$TestDirectory,[switch]$SkipRestartUi)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$app=Split-Path $PSScriptRoot -Parent
$script:checks=0;function Assert([bool]$Condition,[string]$Name){if(-not $Condition){throw "FAILED: $Name"};$script:checks++}
$testRoot=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($TestDirectory)
if($testRoot.TrimEnd('\').Length -le 3){throw 'Refusing to run: TestDirectory must not be a drive root.'}
$root=Join-Path $testRoot ([guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($root)
$worker=Join-Path $app 'SafeCleanup-Worker.ps1'
Import-Module (Join-Path $app 'Modules\SafeCleanup.psm1') -Force

function New-Files([string]$Folder,[int]$Count,[int]$Size=256){[void][IO.Directory]::CreateDirectory($Folder);$data=New-Object byte[] $Size;for($i=0;$i -lt $Count;$i++){[IO.File]::WriteAllBytes((Join-Path $Folder "f$i.tmp"),$data)}}
function Get-FileCount([string]$Path){if(-not [IO.Directory]::Exists($Path)){return 0};return @([IO.Directory]::EnumerateFiles($Path,'*',[IO.SearchOption]::AllDirectories)).Count}
function Write-Request([string]$Name,$Value){$p=Join-Path $root "$Name.json";[IO.File]::WriteAllText($p,(ConvertTo-Json -InputObject $Value -Depth 6));return $p}
function Start-Worker([string]$Mode,[string]$Request,[string]$Out,[string]$Extra=''){
    $p=Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$worker`" -Mode $Mode -RequestFile `"$Request`" -OutputDirectory `"$Out`" -HistoryDirectory `"$history`" $Extra" -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $root "$([guid]::NewGuid().ToString('N')).out") -RedirectStandardError (Join-Path $root "$([guid]::NewGuid().ToString('N')).err")
    [void]$p.Handle;return $p
}
function Wait-Holding([string]$Out,[int]$Seconds=60){$sw=[Diagnostics.Stopwatch]::StartNew();while($sw.Elapsed.TotalSeconds -lt $Seconds){$s=Join-Path $Out 'Status.json';if([IO.File]::Exists($s)){try{if((([IO.File]::ReadAllText($s))|ConvertFrom-Json).Phase -eq 'Holding'){return $true}}catch{}};Start-Sleep -Milliseconds 100};return $false}
function Read-Result([string]$Out){return ([IO.File]::ReadAllText((Join-Path $Out 'Result.json'))|ConvertFrom-Json)}
function Get-RunEvents([string]$RunId){return @(Read-SafeCleanupAudit $history|Where-Object RunId -eq $RunId)}

$originalLocal=$env:LOCALAPPDATA;$originalRoaming=$env:APPDATA;$dummy=$null
try{
    $env:LOCALAPPDATA=Join-Path $root 'Local';$env:APPDATA=Join-Path $root 'Roaming'
    $history=Join-Path $root 'History'
    $temp=Join-Path $env:LOCALAPPDATA 'Temp';$pip=Join-Path $env:LOCALAPPDATA 'pip\Cache';$docs=Join-Path $root 'Profile\Documents'
    New-Files $temp 300;New-Files $pip 40 1024;New-Files $docs 5 4096
    $sentinel=Join-Path $root 'Sentinel';New-Files $sentinel 3
    $linkedLocal=Join-Path $root 'LinkedLocal';[void](New-Item -ItemType Junction -Path $linkedLocal -Value $env:LOCALAPPDATA)

    # 1. Preview is read-only and validates, normalizes and de-duplicates the selection.
    # Count only the data folders (the worker writes its own request/status/result files elsewhere in the fixture).
    function Get-DataCount{return (Get-FileCount $env:LOCALAPPDATA)+(Get-FileCount $env:APPDATA)+(Get-FileCount (Join-Path $root 'Profile'))+(Get-FileCount $sentinel)}
    $out=Join-Path $root 'Preview';$before=Get-DataCount
    $p=Start-Worker 'Preview' (Write-Request 'preview' @{Paths=@($temp,$temp.ToUpperInvariant(),('"'+$pip+'"'),$docs,(Join-Path $linkedLocal 'Temp'))}) $out;$p.WaitForExit()
    $preview=[IO.File]::ReadAllText((Join-Path $out 'Preview.json'))|ConvertFrom-Json
    Assert ($p.ExitCode -eq 0 -and (Get-DataCount) -eq $before) 'Preview deletes nothing'
    Assert (@($preview.Targets).Count -eq 2 -and @($preview.Targets|Where-Object{$_.Path -eq $temp -and $_.Files -eq 300 -and $_.Bytes -eq 300*256}).Count -eq 1 -and @($preview.Targets|Where-Object{$_.Path -eq $pip -and $_.Files -eq 40}).Count -eq 1) 'Preview measures each approved root once (300 and 40 files)'
    Assert (@($preview.Rejected).Count -eq 3) 'Preview lists the duplicate, the unapproved folder and the junction route as not included'

    # 2. The worker enforces safety on its own: a crafted request with unapproved and linked paths cleans only approved roots.
    $out=Join-Path $root 'Crafted'
    $p=Start-Worker 'Clean' (Write-Request 'crafted' @{RunId='crafted';Targets=@(@{Path=$docs;EstimatedBytes=1},@{Path=(Join-Path $linkedLocal 'Temp');EstimatedBytes=1},@{Path=$pip;EstimatedBytes=40960;EstimatedFiles=40})}) $out;$p.WaitForExit()
    $result=Read-Result $out
    Assert ($p.ExitCode -eq 0 -and $result.Outcome -eq 'Partial' -and @($result.Rejected).Count -eq 2) 'Unapproved and linked targets in the request are refused by the worker'
    Assert ((Get-FileCount $docs) -eq 5 -and (Get-FileCount $temp) -eq 300 -and (Get-FileCount $sentinel) -eq 3) 'SAFETY: documents, the Temp reached only through a junction, and link targets are untouched'
    Assert ((Get-FileCount $pip) -eq 0 -and [IO.Directory]::Exists($pip) -and $result.DeletedFiles -eq 40) 'The approved root in the same request is cleaned (40 files) and kept'

    # 3. Cooperative stop through the stop request: exactly the files before the safe boundary are deleted.
    $out=Join-Path $root 'Stop'
    $p=Start-Worker 'Clean' (Write-Request 'stop' @{RunId='stop';Targets=@(@{Path=$temp;EstimatedBytes=76800;EstimatedFiles=300})}) $out '-TestHoldAfterFiles 120'
    Assert (Wait-Holding $out) 'Worker reached the test hold after 120 files'
    [IO.File]::WriteAllText((Join-Path $out 'Stop.request'),'Stopped by user');$p.WaitForExit()
    $result=Read-Result $out
    Assert ($result.Outcome -eq 'Cancelled' -and $result.StopReason -eq 'Stopped by user' -and $result.DeletedFiles -eq 120 -and (Get-FileCount $temp) -eq 180) 'A stop request ends at the boundary after exactly 120 deletions; 180 files remain'
    Assert ((@(Get-RunEvents 'stop'|ForEach-Object Event) -join ',') -eq 'RunStarted,LocationStarted,LocationFinished,RunFinished') 'A stopped run still has correlated start and finish records'

    # 4. Exclusivity: a second worker for the same history refuses while the first one runs.
    $outA=Join-Path $root 'ExclusiveA';$outB=Join-Path $root 'ExclusiveB'
    $a=Start-Worker 'Clean' (Write-Request 'exA' @{RunId='exA';Targets=@(@{Path=$temp;EstimatedFiles=180})}) $outA '-TestHoldAfterFiles 10'
    Assert (Wait-Holding $outA) 'First worker is running (held)'
    Assert (Test-SafeCleanupRunning $history) 'The run lock is visible while a worker runs'
    $b=Start-Worker 'Clean' (Write-Request 'exB' @{RunId='exB';Targets=@(@{Path=$temp;EstimatedFiles=180})}) $outB;$b.WaitForExit()
    Assert ($b.ExitCode -eq 2 -and (Read-Result $outB).Outcome -eq 'Refused' -and @(Get-RunEvents 'exB').Count -eq 0) 'A second cleanup is refused and writes no run'
    # Review finding C3: callers that run the shared module directly (the legacy WinForms window) take the same lock.
    $refused='';try{[void](Invoke-SafeCleanupRun -Targets @($temp) -HistoryDirectory $history -RunId 'in-process')}catch{$refused=$_.Exception.Message}
    Assert ($refused -like '*already running*' -and @(Get-RunEvents 'in-process').Count -eq 0 -and (Get-FileCount $temp) -eq 180-10) 'A direct (legacy-path) run is refused while a worker runs, and writes nothing'
    [IO.File]::WriteAllText((Join-Path $outA 'Stop.request'),'Stopped by user');$a.WaitForExit()
    Assert ((Read-Result $outA).DeletedFiles -eq 10 -and (Get-FileCount $temp) -eq 170) 'Only the first worker deleted files (10)'

    # 5. The app that started the worker disappears (UI crash): the worker stops at the next safe boundary.
    $dummy=Start-Process powershell.exe -ArgumentList '-NoProfile -Command Start-Sleep -Seconds 300' -WindowStyle Hidden -PassThru
    $ticks=$dummy.StartTime.Ticks
    $out=Join-Path $root 'ParentGone'
    $p=Start-Worker 'Clean' (Write-Request 'parent' @{RunId='parent';Targets=@(@{Path=$temp;EstimatedFiles=170})}) $out "-ParentProcessId $($dummy.Id) -ParentStartTicks $ticks -TestHoldAfterFiles 20"
    Assert (Wait-Holding $out) 'Worker started by the stand-in app is running'
    Stop-Process -Id $dummy.Id -Force;$dummy=$null
    Assert ($p.WaitForExit(30000)) 'Worker stops on its own after the starting app disappears'
    $result=Read-Result $out
    Assert ($result.Outcome -eq 'Cancelled' -and $result.StopReason -like '*closed unexpectedly*' -and $result.DeletedFiles -eq 20 -and (Get-FileCount $temp) -eq 150) 'Parent loss ends the run after exactly 20 deletions with a clear reason'

    # 6. Injected worker failure: the run is recorded as failed with what it deleted.
    $out=Join-Path $root 'Failure'
    $p=Start-Worker 'Clean' (Write-Request 'failure' @{RunId='failure';Targets=@(@{Path=$temp;EstimatedFiles=150})}) $out '-TestFailAfterFiles 25';$p.WaitForExit()
    $result=Read-Result $out
    Assert ($p.ExitCode -eq 1 -and $result.Outcome -eq 'Failed' -and $result.DeletedFiles -eq 25 -and $result.Error -like '*Injected test failure*' -and (Get-FileCount $temp) -eq 125) 'A worker failure is recorded with the 25 deletions before it'

    # 7. Worker crash / power loss (the test kills the worker): no finish record; detected as interrupted; lock released.
    $out=Join-Path $root 'Crash'
    $p=Start-Worker 'Clean' (Write-Request 'crash' @{RunId='crash';Targets=@(@{Path=$temp;EstimatedFiles=125},@{Path=$pip;EstimatedFiles=0})}) $out '-TestHoldAfterFiles 15'
    Assert (Wait-Holding $out) 'Worker is mid-location when it is killed'
    Stop-Process -Id $p.Id -Force;$p.WaitForExit()
    Assert (-not @(Get-RunEvents 'crash'|Where-Object Event -eq 'RunFinished').Count -and (Get-FileCount $temp) -eq 110) 'A killed run has no finish record; exactly 15 files were deleted'
    Assert (-not (Test-SafeCleanupRunning $history)) 'The run lock is released when the worker dies'
    $crash=@(Get-SafeCleanupRunSummaries $history|Where-Object RunId -eq 'crash')[0]
    Assert (-not $crash.Finished -and @($crash.OpenLocations).Count -eq 1 -and $crash.OpenLocations[0].Path -eq $temp) 'The crashed run is detected with its open location'
    $unreportedBefore=@(Get-UnreportedSafeCleanupRuns $history).Count
    Assert ($unreportedBefore -ge 5) "Runs not shown to a user are pending a startup report ($unreportedBefore)"

    # 8. Restart: the real app reports these runs once, labels unknowns and never resumes deletion.
    #    Then (review finding C4) the close-race mode: the worker finishes while the close dialog is open.
    if($SkipRestartUi){Write-Output 'SKIPPED: restart and close-race UI checks (-SkipRestartUi).'}else{
        $raceRoot=Join-Path $root 'CloseRace';[void][IO.Directory]::CreateDirectory($raceRoot)
        $env:CDSA_CLEANUP_CLOSE_RACE='1'
        try{$race=Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -STA -File `"$(Join-Path $app 'C-Drive-Space-Analyzer-UI.ps1')`" -CleanupSelfTest -SelfTestTarget `"$raceRoot`"" -PassThru -WindowStyle Normal -RedirectStandardOutput (Join-Path $root 'race-ui.out') -RedirectStandardError (Join-Path $root 'race-ui.err');[void]$race.Handle}
        finally{Remove-Item Env:CDSA_CLEANUP_CLOSE_RACE -ErrorAction SilentlyContinue}
        $raceDone=$race.WaitForExit(180000);if(-not $raceDone){try{Stop-Process -Id $race.Id -Force}catch{}}
        Assert ($raceDone -and $race.ExitCode -eq 0) "Close-race UI self-test passed (see $raceRoot)"
        $ui=Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -STA -File `"$(Join-Path $app 'C-Drive-Space-Analyzer-UI.ps1')`" -CleanupRestartSelfTest -SelfTestTarget `"$root`"" -PassThru -WindowStyle Normal -RedirectStandardOutput (Join-Path $root 'restart-ui.out') -RedirectStandardError (Join-Path $root 'restart-ui.err')
        [void]$ui.Handle
        $finished=$ui.WaitForExit(180000)
        if(-not $finished){try{Stop-Process -Id $ui.Id -Force}catch{}}  # test-owned window; never leave it open
        Assert $finished 'Restart UI self-test finished'
        Assert ($ui.ExitCode -eq 0) "Restart UI self-test passed (see $(Join-Path $root 'SelfTest-Result.txt'))"
        Assert ((Get-FileCount $temp) -eq 110 -and @(Get-UnreportedSafeCleanupRuns $history).Count -eq 0) 'After restart: no further deletion and every run reported'
        Assert (@(Get-RunEvents 'crash'|Where-Object Event -eq 'RunInterrupted').Count -eq 1) 'The crashed run is recorded as interrupted exactly once'
    }
}finally{
    if($dummy){try{Stop-Process -Id $dummy.Id -Force}catch{}}
    $env:LOCALAPPDATA=$originalLocal;$env:APPDATA=$originalRoaming
}
if($env:LOCALAPPDATA -ne $originalLocal -or $env:APPDATA -ne $originalRoaming){throw 'FAILED: environment variables were not restored'};$script:checks++
Write-Output "$script:checks safe-cleanup worker checks passed. Fixture: $root"
