# Safe Cleanup UI self-test. Runs inside the real WPF host (-CleanupSelfTest / -CleanupRestartSelfTest) with
# -SelfTestTarget pointing at a disposable folder. All cleanup roots are redirected into that folder via
# LOCALAPPDATA/APPDATA for this process and its workers; the user's real caches are never touched.
#
# -CleanupSelfTest phases (each expectation comes from the fixture's own file counts):
#   0 decline confirmation -> nothing deleted
#   1 full run of 20,000+ files with UI responsiveness measured throughout
#   2 user stop at a safe boundary (worker held after 200 files)
#   3 injected worker failure after 100 files
#   4 worker crash (test kills the worker while held) -> interrupted report with unknowns, no resume
#   5 window closed during cleanup -> stop request, wait, close; verified after the window closes
# -CleanupRestartSelfTest: on startup, reports earlier unreported runs once, with unknowns labelled, never resuming.
if(-not $SelfTestTarget -or -not [IO.Path]::IsPathRooted($SelfTestTarget)){throw 'Cleanup self-tests require an absolute -SelfTestTarget folder.'}
$script:cst=[pscustomobject]@{Phase=-1;Checks=0;Notes=[Collections.Generic.List[string]]::new();MaxGapMs=0.0;Samples=0;LastTick=$null;PhaseStarted=[datetime]::UtcNow;Held=$false;Shots=$null;Root='';Temp='';Npm='';TempFiles=0;Confirmations=0;Notifications=[Collections.Generic.List[string]]::new()}
function Assert-Cleanup([bool]$Condition,[string]$Message){if(-not $Condition){throw "FAILED: $Message"};$script:cst.Checks++}
function Save-CleanupShot([string]$Name){
    $window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ContextIdle);$window.UpdateLayout()
    $bitmap=New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$window.ActualWidth),([int]$window.ActualHeight),96,96,([Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($window);$encoder=New-Object Windows.Media.Imaging.PngBitmapEncoder;$encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[IO.File]::Create((Join-Path $script:cst.Shots ($Name+'.png')));try{$encoder.Save($stream)}finally{$stream.Dispose()}
}
function Get-FileCount([string]$Path){if(-not [IO.Directory]::Exists($Path)){return 0};return @([IO.Directory]::EnumerateFiles($Path,'*',[IO.SearchOption]::AllDirectories)).Count}
function New-CleanupFiles([string]$Root,[int]$Count,[int]$Size=512){
    $data=New-Object byte[] $Size
    for($i=0;$i -lt $Count;$i++){$dir=Join-Path $Root ('batch'+($i % 100));if($i -lt 100){[void][IO.Directory]::CreateDirectory($dir)};[IO.File]::WriteAllBytes((Join-Path $dir "item$i.tmp"),$data)}
}
function Get-AuditRun([string]$RunId){return @(Read-SafeCleanupAudit $script:cleanupHistory|Where-Object RunId -eq $RunId)}
function Invoke-Button([string]$Name){(C $Name).RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))}
function Get-WorkerStatus{$p=Join-Path $script:cleanupOutput 'Status.json';if(-not [IO.File]::Exists($p)){return $null};try{return ([IO.File]::ReadAllText($p)|ConvertFrom-Json)}catch{return $null}}
function Stop-CleanupSelfTest([string]$Outcome){
    foreach($name in @('cleanupSelfTestTimer','responsivenessTimer')){$timerVariable=Get-Variable -Name $name -Scope Script -ErrorAction SilentlyContinue;if($timerVariable -and $timerVariable.Value){$timerVariable.Value.Stop()}}
    [IO.File]::WriteAllText((Join-Path $script:cst.Root 'SelfTest-Result.txt'),("$Outcome`r`nChecks: $($script:cst.Checks)`r`nMax UI gap during cleanup (ms): $([math]::Round($script:cst.MaxGapMs))`r`nResponsiveness samples: $($script:cst.Samples)`r`n"+($script:cst.Notes -join "`r`n")))
}

$script:cst.Root=[IO.Path]::GetFullPath($SelfTestTarget)
if($CleanupSelfTest){$script:cst.Root=Join-Path $script:cst.Root ([guid]::NewGuid().ToString('N'))}
$script:cst.Shots=Join-Path $script:cst.Root 'Screenshots';[void][IO.Directory]::CreateDirectory($script:cst.Shots)
# Redirect every approved cleanup root and the cleanup history into the fixture for this process and its workers.
$env:LOCALAPPDATA=Join-Path $script:cst.Root 'Local';$env:APPDATA=Join-Path $script:cst.Root 'Roaming'
$script:cleanupHistory=Join-Path $script:cst.Root 'History'
$script:cst.Temp=Join-Path $env:LOCALAPPDATA 'Temp';$script:cst.Npm=Join-Path $env:APPDATA 'npm-cache'
$script:cleanupNotify={param($Message,$Title) $script:cst.Notifications.Add("$Title :: $Message")}
$script:cleanupCloseConfirm={param($Message) $true}

# Start when the window has loaded and the dispatcher is idle. Unlike ContentRendered, this also fires when the
# Windows session is locked (rendering paused); screenshots use RenderTargetBitmap, which renders off-screen.
function Register-CleanupSelfTestStart([scriptblock]$Body){
    $script:cleanupSelfTestStart=$Body
    $window.Add_Loaded({[void]$window.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle,[Action]{& $script:cleanupSelfTestStart})})
}
if($CleanupRestartSelfTest){
    Register-CleanupSelfTestStart {
        try{
            $before=@(Get-UnreportedSafeCleanupRuns $script:cleanupHistory)
            Assert-Cleanup ($before.Count -ge 1) 'The fixture history contains at least one unreported cleanup run.'
            $unfinished=@($before|Where-Object{-not $_.Finished})
            $script:restartFilesBefore=Get-FileCount $script:cst.Temp
            Show-UnreportedSafeCleanupRuns
            $message=(C 'ActivityMessage').Text
            Assert-Cleanup ((C 'ActivityPanel').Visibility -eq 'Visible') 'Earlier cleanup results are shown at startup.'
            Assert-Cleanup ($message -like '*Nothing resumes automatically*') 'The startup report states that nothing resumes.'
            if($unfinished.Count){Assert-Cleanup ($message -like '*Unknown:*' -and $message -like '*interrupted*') 'An interrupted run labels unknown quantities honestly.'}
            if(@($before|Where-Object Finished).Count){Assert-Cleanup ($message -like '*ended while the app was not showing it*') 'A run that finished while the app was closed is reported with its known totals.'}
            Assert-Cleanup (@(Get-UnreportedSafeCleanupRuns $script:cleanupHistory).Count -eq 0) 'Each earlier run is reported only once.'
            foreach($run in $unfinished){Assert-Cleanup (@(Get-AuditRun $run.RunId|Where-Object Event -eq 'RunInterrupted').Count -eq 1) "Interrupted run $($run.RunId) is recorded as interrupted."}
            Assert-Cleanup ($null -eq $script:cleanupProcess) 'No cleanup worker is started at startup.'
            Save-CleanupShot 'Restart-Report'
            $script:cst.Notes.Add("Restart report: $message")
            $script:restartWait=[Diagnostics.Stopwatch]::StartNew()
            $restartTimer=New-Object Windows.Threading.DispatcherTimer;$restartTimer.Interval=[TimeSpan]::FromMilliseconds(500)
            $restartTimer.Add_Tick({
                if($script:restartWait.Elapsed.TotalSeconds -lt 3){return}
                $this.Stop()
                try{
                    Assert-Cleanup ((Get-FileCount $script:cst.Temp) -eq $script:restartFilesBefore) 'No file is deleted after startup (deletion never resumes).'
                    Stop-CleanupSelfTest 'PASS';Write-Host "$($script:cst.Checks) cleanup restart checks passed. Evidence: $($script:cst.Root)";$window.Tag='PASS';$window.Close()
                }catch{Stop-CleanupSelfTest ('FAIL '+$_.Exception.Message);Write-UiError $_.Exception.ToString();$window.Tag='FAIL';$window.Close()}
            })
            $restartTimer.Start()
        }catch{Stop-CleanupSelfTest ('FAIL '+$_.Exception.Message);Write-UiError ($_.Exception.ToString()+$_.ScriptStackTrace);$window.Tag='FAIL';$window.Close()}
    }
    function Complete-CleanupSelfTest {}
    return
}

# Quick close-race mode (CDSA_CLEANUP_CLOSE_RACE=1, used by Test-SafeCleanupWorker): the worker finishes while the
# "close the app?" dialog is open, as can happen with a real dialog. Closing must still succeed without errors.
$script:closeRace=($env:CDSA_CLEANUP_CLOSE_RACE -eq '1')
function Invoke-PendingUiWork {
    # Same effect as a modal dialog's message loop: lets timers (including the cleanup timer) run.
    $frame=New-Object Windows.Threading.DispatcherFrame
    [void][Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::Background,[Windows.Threading.DispatcherOperationCallback]{param($f) $f.Continue=$false;$null},$frame)
    [Windows.Threading.Dispatcher]::PushFrame($frame)
}

# --- -CleanupSelfTest fixture: 20,000 files in an approved Temp root plus a small npm cache. ---
New-CleanupFiles $script:cst.Temp $(if($script:closeRace){300}else{20000})
New-CleanupFiles $script:cst.Npm 50 2048
$script:cst.TempFiles=Get-FileCount $script:cst.Temp
$row={param($Path,$Category) [pscustomobject]@{Selected=$false;Size='fixture';PercentOfC=0;Safety='Safe to clean';Source='Self-test fixture';Category=$Category;Path=$Path;Recommendation='Fixture';CleanupEligible='Yes'}}
$script:safeRows=@((& $row $script:cst.Temp 'Temporary data'),(& $row $script:cst.Npm 'Package cache'));$script:allRows=$script:safeRows
$cleanupGrid.ItemsSource=$script:safeRows;$findingsGrid.ItemsSource=$script:allRows
foreach($name in @('CleanSelected','CleanAll','SelectAllCleanup','ClearCleanupSelection')){(C $name).IsEnabled=$true}
$script:cleanupConfirm={param($Message,$Title) $script:cst.Confirmations++;$script:lastConfirmation=$Message;return $script:confirmAnswer}
$script:confirmAnswer=$false

$responsivenessTimer=New-Object Windows.Threading.DispatcherTimer;$responsivenessTimer.Interval=[TimeSpan]::FromMilliseconds(50)
$responsivenessTimer.Add_Tick({
    $now=[datetime]::UtcNow
    if($script:cleanupPhase -eq 'Clean' -and (Test-SafeCleanupWorkerActive)){
        if($script:cst.LastTick){$gap=($now-$script:cst.LastTick).TotalMilliseconds;if($gap -gt $script:cst.MaxGapMs){$script:cst.MaxGapMs=$gap};$script:cst.Samples++}
        $script:cst.LastTick=$now
    }else{$script:cst.LastTick=$null}
})

function Start-CleanupPhase([int]$Phase,[string]$WorkerArguments,[bool]$Confirm){
    $script:cst.Phase=$Phase;$script:cst.PhaseStarted=[datetime]::UtcNow;$script:cst.Held=$false
    $script:cleanupWorkerTestArguments=$WorkerArguments;$script:confirmAnswer=$Confirm
    Invoke-Button 'CleanAll'
    Assert-Cleanup ((Test-AnyOperationActive) -and -not (C 'StartScanTop').IsEnabled -and -not (C 'CleanAll').IsEnabled) "Phase ${Phase}: the shared operation lock is held while Safe Cleanup runs."
}
function Test-PhaseIdle {return (-not $script:activity.Active -and $null -eq $script:cleanupProcess)}

$cleanupSelfTestTimer=New-Object Windows.Threading.DispatcherTimer;$cleanupSelfTestTimer.Interval=[TimeSpan]::FromMilliseconds(150)
$cleanupSelfTestTimer.Add_Tick({
    try{
        if(([datetime]::UtcNow-$script:cst.PhaseStarted).TotalSeconds -gt 240){throw "Phase $($script:cst.Phase) timed out."}
        switch($script:cst.Phase){
            0{
                if(-not(Test-PhaseIdle)){return}
                Assert-Cleanup ($script:cst.Confirmations -eq 1 -and $script:lastConfirmation -like '*Files: 20050*') 'The confirmation lists the previewed file count (20,000 + 50).'
                Assert-Cleanup ($script:activity.State -eq 'Cancelled' -and (C 'ActivityMessage').Text -like '*not confirmed*Nothing was deleted*') 'Declining the confirmation reports that nothing was deleted.'
                Assert-Cleanup ((Get-FileCount $script:cst.Temp) -eq $script:cst.TempFiles -and (Get-FileCount $script:cst.Npm) -eq 50) 'Declining deletes nothing.'
                Assert-Cleanup (@(Read-SafeCleanupAudit $script:cleanupHistory).Count -eq 0) 'Declining writes no cleanup run to the audit.'
                Start-CleanupPhase 1 '' $true
            }
            1{
                if(-not $script:cst.Held -and $script:cleanupPhase -eq 'Clean' -and (C 'ActivityMessage').Text -like 'Location *'){$status=Get-WorkerStatus;if($status -and $status.PSObject.Properties['LocationDeletedFiles'] -and [int]$status.LocationDeletedFiles -gt 0){
                    $script:cst.Held=$true;Refresh-ActivityClock
                    Assert-Cleanup ((C 'ActivityMessage').Text -like 'Location 1 of 2*deleted*') 'Current work is shown in the pinned panel.'
                    Assert-Cleanup ((C 'CancelActivity').Content -eq 'Stop after current file' -and (C 'CancelActivity').IsEnabled) 'A cooperative stop button is offered during cleanup.'
                    Save-CleanupShot 'Cleanup-Running'
                }}
                if(-not(Test-PhaseIdle)){return}
                Assert-Cleanup $script:cst.Held 'Live progress (current location and deleted count) was observed in the pinned panel during cleanup.'
                $run=$script:cleanupRunId;$events=@(Get-AuditRun $run)
                Assert-Cleanup ($script:activity.State -eq 'Complete' -and (C 'ActivityPercent').Text -eq '100%' -and (C 'ActivityMessage').Text -like 'Safe Cleanup finished: 20050 file(s) deleted*') 'Completion shows 100% and the deleted file count.'
                Assert-Cleanup ((Get-FileCount $script:cst.Temp) -eq 0 -and (Get-FileCount $script:cst.Npm) -eq 0 -and [IO.Directory]::Exists($script:cst.Temp) -and [IO.Directory]::Exists($script:cst.Npm)) 'All fixture files are deleted and both roots are kept.'
                Assert-Cleanup ((($events|ForEach-Object Event) -join ',') -eq 'RunStarted,LocationStarted,LocationFinished,LocationStarted,LocationFinished,RunFinished,RunReported') 'Audit records are correlated and ordered: start before each location, finish after it.'
                $finished=@($events|Where-Object Event -eq 'RunFinished')[0]
                Assert-Cleanup ($finished.DeletedFiles -eq 20050 -and $finished.DeletedBytes -eq (20000*512+50*2048) -and $finished.EstimatedBytes -eq (20000*512+50*2048) -and $null -ne $finished.FreeSpaceChange) 'Run totals: deleted and estimated bytes match the fixture; free-space change is recorded separately.'
                Assert-Cleanup ($script:cst.Samples -gt 20 -and $script:cst.MaxGapMs -lt 1000) "The window stays responsive during cleanup (max UI gap $([math]::Round($script:cst.MaxGapMs)) ms over $($script:cst.Samples) samples)."
                Assert-Cleanup ((C 'CleanAll').IsEnabled -and (C 'StartScanTop').IsEnabled) 'Completion releases the operation lock.'
                Assert-Cleanup (@($script:safeRows|Where-Object Selected).Count -eq 0 -and $script:safeRows[0].Size -ne 'fixture') 'Rows are refreshed from the measured remaining size.'
                $script:cst.Notes.Add("Phase 1: 20050 files deleted; max UI gap $([math]::Round($script:cst.MaxGapMs)) ms over $($script:cst.Samples) samples; elapsed $((C 'ActivityElapsed').Text).")
                Save-CleanupShot 'Cleanup-Complete'
                New-CleanupFiles $script:cst.Temp 20000;$script:cst.TempFiles=Get-FileCount $script:cst.Temp
                Start-CleanupPhase 2 '-TestHoldAfterFiles 200' $true
            }
            2{
                if(-not $script:cst.Held){$status=Get-WorkerStatus;if($status -and $status.Phase -eq 'Holding'){
                    $script:cst.Held=$true;Invoke-Button 'CancelActivity'
                    Assert-Cleanup ((C 'ActivityMessage').Text -like 'Stopping after the current file*' -and -not (C 'CancelActivity').IsEnabled) 'Stop request is acknowledged and cannot be repeated.'
                    Save-CleanupShot 'Cleanup-Stopping'
                }};if(-not(Test-PhaseIdle)){return}
                $finished=@(Get-AuditRun $script:cleanupRunId|Where-Object Event -eq 'RunFinished')[0]
                Assert-Cleanup ($finished.Outcome -eq 'Cancelled' -and $finished.StopReason -eq 'Stopped by user' -and $finished.DeletedFiles -eq 200) 'A user stop ends at the safe boundary after exactly 200 deletions.'
                Assert-Cleanup ((Get-FileCount $script:cst.Temp) -eq ($script:cst.TempFiles-200)) 'Files not yet reached are untouched after a stop.'
                Assert-Cleanup ($script:activity.State -eq 'Cancelled' -and (C 'ActivityMessage').Text -like '*stopped safely after the current file*200 file(s) deleted*' -and (C 'ActivityPercent').Text -eq 'Cancelled') 'The panel reports a partial result and never 100%.'
                Save-CleanupShot 'Cleanup-Cancelled'
                $script:cst.TempFiles=Get-FileCount $script:cst.Temp
                Start-CleanupPhase 3 '-TestFailAfterFiles 100' $true
            }
            3{
                if(-not(Test-PhaseIdle)){return}
                $finished=@(Get-AuditRun $script:cleanupRunId|Where-Object Event -eq 'RunFinished')[0]
                Assert-Cleanup ($finished.Outcome -eq 'Failed' -and $finished.DeletedFiles -eq 100 -and $finished.Error -like '*Injected test failure*') 'A worker failure is recorded with what was deleted before it.'
                Assert-Cleanup ($script:activity.State -eq 'Failed' -and (C 'ActivityMessage').Text -like '*stopped because of an error*100 file(s) deleted*' -and (C 'ActivityPercent').Text -eq 'Stopped') 'The panel shows the failure without claiming completion.'
                Assert-Cleanup ((Get-FileCount $script:cst.Temp) -eq ($script:cst.TempFiles-100)) 'After a failure, untouched files remain.'
                Save-CleanupShot 'Cleanup-Failed'
                $script:cst.TempFiles=Get-FileCount $script:cst.Temp
                Start-CleanupPhase 4 '-TestHoldAfterFiles 50' $true
            }
            4{
                if(-not $script:cst.Held){$status=Get-WorkerStatus;if($status -and $status.Phase -eq 'Holding'){
                    $script:cst.Held=$true;$script:crashedWorker=$script:cleanupProcess.Id
                    # Simulates a crash or power loss of the worker. Only the test does this; the app never force-stops cleanup.
                    Stop-Process -Id $script:crashedWorker -Force
                }};if(-not(Test-PhaseIdle)){return}
                $events=@(Get-AuditRun $script:cleanupRunId)
                Assert-Cleanup (-not @($events|Where-Object Event -eq 'RunFinished').Count -and @($events|Where-Object Event -eq 'RunInterrupted').Count -eq 1) 'A crashed run is recorded as interrupted, not as finished.'
                $message=(C 'ActivityMessage').Text
                Assert-Cleanup ($script:activity.State -eq 'Failed' -and $message -like '*stopped unexpectedly*Unknown: how much of*' -and $message -like '*Nothing resumes automatically*') 'The interrupted report labels the unknown amount and does not resume.'
                $script:cst.Notes.Add("Phase 4 report: $message")
                Save-CleanupShot 'Cleanup-Interrupted'
                $script:cst.Phase=41;$script:cst.PhaseStarted=[datetime]::UtcNow;$script:crashCount=Get-FileCount $script:cst.Temp
            }
            41{
                if(([datetime]::UtcNow-$script:cst.PhaseStarted).TotalSeconds -lt 3){return}
                Assert-Cleanup ((Get-FileCount $script:cst.Temp) -eq $script:crashCount -and $null -eq $script:cleanupProcess) 'Nothing more is deleted after an interruption (no automatic resume).'
                Assert-Cleanup ($script:crashCount -eq ($script:cst.TempFiles-50)) 'Exactly the 50 files deleted before the crash are gone.'
                $script:cst.TempFiles=$script:crashCount
                Start-CleanupPhase 5 '-TestHoldAfterFiles 30' $true
            }
            5{
                if(-not $script:cst.Held){$status=Get-WorkerStatus;if($status -and $status.Phase -eq 'Holding'){
                    $script:cst.Held=$true;$script:closeRunId=$script:cleanupRunId;$script:closeWorker=$script:cleanupProcess
                    $responsivenessTimer.Stop();$this.Stop()
                    Stop-CleanupSelfTest 'PENDING window-close verification'
                    $window.Close()  # Closing handler: confirm (auto), stop request, wait for the worker, then close.
                }}
            }
        }
    }catch{
        Stop-CleanupSelfTest ('FAIL '+$_.Exception.Message)
        Write-UiError ($_.Exception.ToString()+$_.ScriptStackTrace)
        if($script:cleanupProcess -and -not $script:cleanupProcess.HasExited){try{[IO.File]::WriteAllText((Join-Path $script:cleanupOutput 'Stop.request'),'Self-test failure');[void]$script:cleanupProcess.WaitForExit(30000)}catch{}}
        $window.Tag='FAIL';$window.Close()
    }
})
function Complete-CleanupSelfTest {
    # Runs after the window has closed (phase 5).
    if($window.Tag -eq 'FAIL'){return}
    if($script:closeRace){
        try{
            $events=@(Get-AuditRun $script:closeRunId)
            $finished=@($events|Where-Object Event -eq 'RunFinished')[0]
            Assert-Cleanup ($script:closeRaceConfirmed -and $script:closeWorker.HasExited) 'The close dialog was answered after the worker had already finished'
            Assert-Cleanup ($finished.Outcome -eq 'Cancelled' -and $finished.StopReason -eq 'Window closing' -and $finished.DeletedFiles -eq 30) 'The stop requested from the close dialog ended the run after 30 deletions'
            Assert-Cleanup (@($events|Where-Object Event -eq 'RunReported').Count -eq 1) 'The result processed while the dialog was open is reported once'
            Stop-CleanupSelfTest 'PASS';Write-Host "$($script:cst.Checks) cleanup close-race checks passed. Evidence: $($script:cst.Root)";$window.Tag='PASS'
        }catch{Stop-CleanupSelfTest ('FAIL '+$_.Exception.Message);Write-Host $_.Exception.Message;$window.Tag='FAIL'}
        return
    }
    try{
        Assert-Cleanup ($script:cst.Phase -eq 5 -and $script:closeWorker.HasExited) 'Closing the window waited for the cleanup worker to stop.'
        $events=@(Get-AuditRun $script:closeRunId)
        $finished=@($events|Where-Object Event -eq 'RunFinished')[0]
        Assert-Cleanup ($finished.Outcome -eq 'Cancelled' -and $finished.StopReason -eq 'Window closing' -and $finished.DeletedFiles -eq 30) 'Window close stops at the safe boundary after exactly 30 deletions.'
        Assert-Cleanup (-not @($events|Where-Object Event -eq 'RunReported').Count) 'The close-time result is left for the next start to report.'
        Assert-Cleanup ((Get-FileCount $script:cst.Temp) -eq ($script:cst.TempFiles-30)) 'Files not reached before closing remain.'
        Assert-Cleanup ($env:LOCALAPPDATA -like "$($script:cst.Root)*") 'The test only ever pointed cleanup at its own fixture.'
        Stop-CleanupSelfTest 'PASS'
        Write-Host "$($script:cst.Checks) cleanup UI checks passed. Max UI gap $([math]::Round($script:cst.MaxGapMs)) ms. Evidence: $($script:cst.Root)"
        $window.Tag='PASS'
    }catch{Stop-CleanupSelfTest ('FAIL '+$_.Exception.Message);Write-Host $_.Exception.Message;$window.Tag='FAIL'}
}
Register-CleanupSelfTestStart {
    try{
        Show-Page 2 'Safe Cleanup'
        $responsivenessTimer.Start()
        if($script:closeRace){
            $script:closeRaceConfirmed=$false
            $script:cleanupCloseConfirm={param($Message)
                # While "the dialog is open": the stop is requested and the worker finishes and is processed.
                [IO.File]::WriteAllText((Join-Path $script:cleanupOutput 'Stop.request'),'Window closing')
                $wait=[Diagnostics.Stopwatch]::StartNew()
                while($null -ne $script:cleanupProcess -and $wait.Elapsed.TotalSeconds -lt 60){Invoke-PendingUiWork;Start-Sleep -Milliseconds 50}
                $script:closeRaceConfirmed=($null -eq $script:cleanupProcess)
                return $true
            }
            Start-CleanupPhase 5 '-TestHoldAfterFiles 30' $true
        }else{Start-CleanupPhase 0 '' $false}
        $cleanupSelfTestTimer.Start()
    }catch{Stop-CleanupSelfTest ('FAIL '+$_.Exception.Message);Write-UiError ($_.Exception.ToString()+$_.ScriptStackTrace);$window.Tag='FAIL';$window.Close()}
}
