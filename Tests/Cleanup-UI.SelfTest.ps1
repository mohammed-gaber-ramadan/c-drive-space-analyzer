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
function Invoke-CleanupResultButton([string]$Name){(CR $Name).RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))}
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
            Assert-Cleanup ((CR 'ResultsCard').Visibility -eq 'Visible' -and $script:cst.Notifications.Count -eq 0) 'The earlier result fills the results card instead of a message box.'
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
# Items that must remain after phase 1, each with a known cause: a file held open by this test (in use, Windows error
# 32), a read-only file (access denied, error 5) and a junction to a folder outside the approved root (skipped link).
$script:lockedFile=$null;$script:readOnlyFile=$null;$script:junction=$null;$script:outsideFile=$null;$script:lockStream=$null
if(-not $script:closeRace){
    $outside=Join-Path $script:cst.Root 'Outside';[void][IO.Directory]::CreateDirectory($outside)
    $script:outsideFile=Join-Path $outside 'must-survive.txt';[IO.File]::WriteAllText($script:outsideFile,'outside the approved root')
    $script:lockedFile=Join-Path $script:cst.Temp 'in-use.tmp';[IO.File]::WriteAllBytes($script:lockedFile,(New-Object byte[] 512))
    $script:lockStream=[IO.File]::Open($script:lockedFile,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::None)
    $script:readOnlyFile=Join-Path $script:cst.Temp 'protected.tmp';[IO.File]::WriteAllBytes($script:readOnlyFile,(New-Object byte[] 512));[IO.File]::SetAttributes($script:readOnlyFile,[IO.FileAttributes]::ReadOnly)
    $script:junction=Join-Path $script:cst.Temp 'link-to-outside'
    [void](& cmd.exe /c mklink /J "$script:junction" "$outside")
    if(-not [IO.Directory]::Exists($script:junction)){throw 'The self-test could not create its junction fixture.'}
}
function Format-Count([int64]$Value){return ('{0:N0}' -f $Value)}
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
                Assert-Cleanup ($script:cst.Confirmations -eq 1 -and $script:lastConfirmation -like '*Files: 20052*') 'The confirmation lists the previewed file count (20,000 + in-use + read-only + 50; the link is not counted).'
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
                Assert-Cleanup ($script:activity.State -eq 'Complete' -and (C 'ActivityMessage').Text -like "Cleanup completed - some items remain: $(Format-Count 20050) files deleted*Details are on the Safe Cleanup page.") 'The pinned panel gives a one-line outcome and points to the results.'
                Assert-Cleanup ((Get-FileCount $script:cst.Npm) -eq 0 -and [IO.File]::Exists($script:lockedFile) -and [IO.File]::Exists($script:readOnlyFile) -and [IO.Directory]::Exists($script:cst.Temp) -and [IO.Directory]::Exists($script:cst.Npm)) 'Every deletable fixture file is gone; the in-use and read-only files and both roots remain.'
                Assert-Cleanup ([IO.File]::Exists($script:outsideFile) -and (([IO.File]::GetAttributes($script:junction) -band [IO.FileAttributes]::ReparsePoint) -ne 0)) 'The junction was not followed or removed, and the file outside the root survives.'
                Assert-Cleanup ((($events|ForEach-Object Event) -join ',') -eq 'RunStarted,LocationStarted,LocationFinished,LocationStarted,LocationFinished,RunFinished,RunReported') 'Audit records are correlated and ordered: start before each location, finish after it.'
                $finished=@($events|Where-Object Event -eq 'RunFinished')[0];$tempRecord=@($events|Where-Object{$_.Event -eq 'LocationFinished' -and $_.Seq -eq 1})[0]
                Assert-Cleanup ($finished.Outcome -eq 'Partial' -and $finished.DeletedFiles -eq 20050 -and $finished.FailedFiles -eq 2 -and $finished.DeletedBytes -eq (20000*512+50*2048) -and $finished.EstimatedBytes -eq (20002*512+50*2048) -and $null -ne $finished.FreeSpaceChange) 'Run totals match the fixture: 20,050 deleted, 2 left, estimate covers the 2 left files; free-space change recorded separately.'
                Assert-Cleanup ($tempRecord.SkippedLinks -eq 1 -and @($tempRecord.FailureSamples).Count -eq 2 -and $null -ne $tempRecord.DeleteSeconds -and $null -ne $tempRecord.ListSeconds -and $null -ne $finished.DurationSeconds) 'The audit records the skipped link, both failure samples and phase timings.'
                Assert-Cleanup ($script:cst.Samples -gt 20 -and $script:cst.MaxGapMs -lt 1000) "The window stays responsive during cleanup (max UI gap $([math]::Round($script:cst.MaxGapMs)) ms over $($script:cst.Samples) samples)."
                Assert-Cleanup ((C 'CleanAll').IsEnabled -and (C 'StartScanTop').IsEnabled) 'Completion releases the operation lock.'
                # Results card (replaces the old message box): outcome, separate numbers, per-location rows, classified examples.
                Assert-Cleanup ($script:cst.Notifications.Count -eq 0) 'No message box is shown for a cleanup result.'
                Assert-Cleanup ($mainTabs.SelectedIndex -eq 2 -and (CR 'ResultsCard').Visibility -eq 'Visible' -and (CR 'ResultTitle').Text -eq 'Cleanup completed - some items remain' -and (CR 'ResultBadgeText').Text -eq 'ITEMS REMAIN') 'The results card shows "completed - some items remain" on the Safe Cleanup page.'
                Assert-Cleanup ((CR 'ResultDeletedFiles').Text -eq "$(Format-Count 20050) files" -and (CR 'ResultRemaining').Text -eq '2' -and (CR 'ResultFree').Text -ne '-' -and (CR 'ResultDuration').Text -match '^\d+(m \d+)?s$') 'Deleted files, files left, measured free-space change and duration are shown.'
                Assert-Cleanup ((CR 'ResultEstimate').Text -like "*$(Format-SafeCleanupSize (20002*512+50*2048))*for comparison only*") 'The review estimate is shown separately from the actual result.'
                $locationRows=@((CR 'ResultLocations').ItemsSource)
                Assert-Cleanup ($locationRows.Count -eq 2 -and $locationRows[0].Result -eq 'Items remain' -and $locationRows[0].Failed -eq '2' -and $locationRows[0].Links -eq '1' -and $locationRows[1].Result -eq 'Cleaned' -and $locationRows[1].Remaining -like '0 KB in 0 files') 'Per-location rows show deleted files, remaining size, failures and skipped links.'
                $examples=@((CR 'ResultExamples').ItemsSource);$labels=@($examples|ForEach-Object Category|Sort-Object)
                Assert-Cleanup ($examples.Count -eq 2 -and ($labels -join ',') -eq 'AccessDenied,InUse' -and (CR 'ResultExamplesExpander').Header -eq 'Show recorded examples (2)') 'The locked file is classified as in use and the read-only file as access denied.'
                $reasons=@((CR 'ResultReasons').ItemsSource) -join ' | '
                Assert-Cleanup ($reasons -like '*2 files could not be removed*' -and $reasons -like '*Recorded examples (2 of 2)*not how many files each cause affected*' -and $reasons -like '*1 link skipped on purpose*never followed*') 'Reasons are presented as examples, and skipped links are explained.'
                $actions=@((CR 'ResultActions').ItemsSource) -join ' | '
                Assert-Cleanup ($actions -like '*Close the apps that use these files*' -and $actions -like '*never changes permissions*') 'Next actions match the recorded causes and never suggest bypassing protection.'
                Assert-Cleanup ((CR 'ResultReviewAgain').IsEnabled -and (CR 'ResultReviewAgain').Content -eq 'Review again (1 location)' -and (CR 'ResultOpenDetails').IsEnabled) 'Review again is offered for the one location with items left.'
                Assert-Cleanup (@($script:safeRows|Where-Object Selected).Count -eq 0 -and $script:safeRows[0].Size -eq "$(Format-SafeCleanupSize 1024) left" -and $script:safeRows[1].Size -eq "$(Format-SafeCleanupSize 0) left" -and (C 'CleanupSummary').Text -like '*re-measured after the last cleanup*') 'The cleanup list shows what is left and its summary line matches.'
                $script:cst.Notes.Add("Phase 1: 20050 files deleted, 2 left (in use, access denied), 1 link skipped; max UI gap $([math]::Round($script:cst.MaxGapMs)) ms over $($script:cst.Samples) samples; elapsed $((C 'ActivityElapsed').Text).")
                Save-CleanupShot 'Cleanup-Results-ItemsRemain'
                (CR 'ResultExamplesExpander').IsExpanded=$true;(CR 'ResultScroll').ScrollToEnd();Save-CleanupShot 'Cleanup-Results-Examples'
                # The read-only app check starts after the result is shown and does not hold the operation lock.
                Assert-Cleanup ((CR 'ResultInUsePanel').Visibility -eq 'Visible' -and $null -ne $script:inUseProcess -and -not (Test-AnyOperationActive) -and (CR 'ResultReviewAgain').IsEnabled) 'The in-use app check runs in the background while the result and Review again stay usable.'
                if($script:inUseProcess -and -not $script:inUseProcess.HasExited){Assert-Cleanup ((CR 'ResultInUseStatus').Text -like 'Asking Windows which apps*') 'While the check runs, the panel says so.';(CR 'ResultExamplesExpander').IsExpanded=$false;$window.UpdateLayout();(CR 'ResultInUsePanel').BringIntoView();Save-CleanupShot 'Cleanup-InUse-Checking'}
                $script:cst.Phase=12;$script:cst.PhaseStarted=[datetime]::UtcNow;$script:inUseStep=0
            }
            12{
                # In-use app check states. Step 0 is the real Restart Manager check of this run: the file is held open by
                # this self-test process, so Windows must name this process (PID match). Later steps replay canned results
                # through the same worker and view (unknown, partial), then a timeout and a failed lookup. The canned results
                # describe THIS run (its recorded in-use file, sample and failure counts), so the panel always agrees with the
                # card above it (tester finding on PR #39); wider cases such as "50 of 312" are covered by Test-InUseCheck.
                # Step 6 acts while its check is still running, once the worker has saved its partial results (step 4 starts two lookups, so the step after it is 6).
                if($script:inUseProcess -and -not ($script:inUseStep -eq 6 -and [IO.File]::Exists((Join-Path $script:inUseOutput 'InUse-Check-Partial.json')))){return}
                $panelText={((CR 'ResultInUseStatus').Text+' | '+(@((CR 'ResultInUseLines').ItemsSource) -join ' | ')+' | '+(CR 'ResultInUseCoverage').Text+' | '+(CR 'ResultInUseNote').Text)}
                $shot={param($name) (CR 'ResultExamplesExpander').IsExpanded=$false;$window.UpdateLayout();(CR 'ResultInUsePanel').BringIntoView();Save-CleanupShot $name}
                $resultFile=Join-Path $script:cleanupOutput 'Result.json'
                $next={param($arguments,[int]$timeout=30) $script:inUseStep++;$script:inUseCheckTestArguments=$arguments;$script:inUseCheckTimeoutSeconds=$timeout;Start-SafeCleanupInUseCheck $resultFile $script:cleanupFolder}
                $holder={param($name,$id) [pscustomobject]@{AppName=$name;ServiceName='';ProcessId=$id;StartTime=$null;AppType=1}}
                $runInUse=[int]$script:cleanupLastView.ExampleCounts['InUse'];$runSamples=@($script:cleanupLastView.Examples|Where-Object Category -ne 'Unreadable').Count;$runFailed=[int64]$script:cleanupLastView.FailedFiles
                $canned={param($name,$files,[hashtable]$extra) $c=[ordered]@{SchemaVersion=1;Kind='PerFile';Outcome='Completed';CheckedAt=[datetime]::UtcNow.ToString('o');FileCap=50;TimeBudgetSeconds=5;RecordedFailedFiles=$runFailed;RecordedSamples=$runSamples;RecordedInUse=$runInUse;Eligible=$runInUse;Checked=@($files).Count;NotCheckedCap=0;NotCheckedTime=0;StoppedByTime=$false;NotRevalidated=@();Batches=@();Files=@($files)}
                    foreach($k in $extra.Keys){$c[$k]=$extra[$k]};$path=Join-Path $script:cst.Root $name;[IO.File]::WriteAllText($path,(ConvertTo-Json -Depth 6 ([pscustomobject]$c)));return $path}
                $t=& $panelText
                # The panel's "Checked X of Y" must agree with the card: Y = the run's recorded in-use examples, X <= Y.
                $agree={$m=[regex]::Match((CR 'ResultInUseCoverage').Text,'^Checked (\d+) of (\d+) recorded in-use file');$m.Success -and [int]$m.Groups[2].Value -eq $runInUse -and [int]$m.Groups[1].Value -le $runInUse -and ((@((CR 'ResultReasons').ItemsSource) -join ' ') -like "*: $runInUse in use by another app*")}
                switch($script:inUseStep){
                    0{
                        $v=$script:cleanupInUseView
                        Assert-Cleanup ($v.State -eq 'Done' -and @($v.Attributed).Count -eq 1 -and (@($v.Attributed[0].ProcessIds) -join ',') -eq "$PID" -and $v.Attributed[0].Files -eq 1) "The real check attributes the in-use file to the process holding it (PID $PID). Panel: $t"
                        Assert-Cleanup ($t -like "*Windows reported that $($v.Attributed[0].Name) is using 1 file checked here*Close $($v.Attributed[0].Name) normally, then choose Review again.*" -and $t -like '*Checked 1 of 1 recorded in-use file at*' -and $t -like '*not proof*') 'The panel names the app, gives one step and labels coverage and evidence.'
                        Assert-Cleanup ((CR 'ResultRemaining').Text -eq '2' -and (CR 'ResultDeletedFiles').Text -eq "$(Format-Count 20050) files" -and ((@((CR 'ResultReasons').ItemsSource) -join ' ') -like '*Recorded examples (2 of 2)*')) 'The existing totals and reasons are unchanged by the app check.'
                        Assert-Cleanup ([IO.File]::Exists($script:lockedFile)) 'The app check did not touch the held file.'
                        Assert-Cleanup ($runInUse -eq 1 -and $runSamples -eq 2 -and $runFailed -eq 2 -and (& $agree)) "The panel's checked and total counts agree with the card's in-use totals (1 recorded in-use file)." 
                        $script:cst.Notes.Add("In-use check: $t");& $shot 'Cleanup-InUse-Attributed'
                        # Review finding: Today's "view cleanup result" re-shows the same run; its app check must survive.
                        Show-SafeCleanupResults $script:cleanupLastView
                        Assert-Cleanup ((CR 'ResultInUsePanel').Visibility -eq 'Visible' -and (& $panelText) -eq $t -and [object]::ReferenceEquals($script:cleanupInUseView,$v)) 'Re-showing the same run keeps its app check result.'
                        # Unknown: Windows reports no app for this run's one in-use file.
                        $f=@([pscustomobject]@{Path=$script:lockedFile;Bytes=512;Status='NoneReported';Error=0;Holders=@()})
                        & $next "-TestInUseFixture `"$(& $canned 'inuse-unknown.json' $f @{})`""
                    }
                    1{
                        Assert-Cleanup ($t -like 'Windows did not identify an app for the files checked.*did not report any app for 1 file checked here*Checked 1 of 1 recorded in-use file at*' -and (& $agree)) "Unknown owner: said plainly, nothing guessed, counts agree with the card. Panel: $t"
                        & $shot 'Cleanup-InUse-Unknown'
                        # Partial: the time budget ran out before this run's one in-use file was checked.
                        & $next "-TestInUseFixture `"$(& $canned 'inuse-partial.json' @() @{Outcome='Partial';NotCheckedTime=$runInUse;StoppedByTime=$true})`""
                    }
                    2{
                        Assert-Cleanup ($t -like 'No file could be checked.*Checked 0 of 1 recorded in-use file at*Check stopped after 5 seconds; 1 file not checked.*' -and (& $agree)) "Partial coverage (time budget) is labelled and agrees with the card. Panel: $t"
                        & $shot 'Cleanup-InUse-Partial'
                        & $next '-TestInUseHoldSeconds 60' 3
                    }
                    3{
                        Assert-Cleanup ($t -like 'App check unavailable: it did not finish within 3 seconds. The totals above are unchanged*' -and (CR 'ResultReviewAgain').IsEnabled -and (CR 'ResultRemaining').Text -eq '2') "A timed-out lookup is shown as unavailable; the page stays usable. Panel: $t"
                        & $shot 'Cleanup-InUse-Timeout'
                        & $next '-TestInUseFail'
                    }
                    4{
                        Assert-Cleanup ($t -like 'App check unavailable: the check stopped before it finished.*' -and (CR 'ResultReviewAgain').IsEnabled) "A failed lookup is shown as unavailable; the page stays usable. Panel: $t"
                        & $shot 'Cleanup-InUse-Failed'
                        # Owner case 1 (PR #39): a check still asking Windows is stopped when the report is dismissed; reopening
                        # the same report from Today must show that it was stopped, not "Asking Windows..." for ever.
                        & $next '-TestInUseHoldSeconds 60' 60
                        $stoppedWorker=$script:inUseProcess
                        Assert-Cleanup ((CR 'ResultInUseStatus').Text -like 'Asking Windows which apps*' -and $stoppedWorker -and -not $stoppedWorker.HasExited) 'Case 1: the lookup is running ("Asking Windows...").'
                        Invoke-CleanupResultButton 'ResultDismiss'
                        Assert-Cleanup ($null -eq $script:inUseProcess -and $stoppedWorker.WaitForExit(10000)) 'Case 1: dismissing the report stops the read-only lookup.'
                        (D 'TodayViewCleanupResult').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))
                        $reopened=& $panelText
                        Assert-Cleanup ((CR 'ResultsCard').Visibility -eq 'Visible' -and (CR 'ResultInUsePanel').Visibility -eq 'Visible') 'Case 1: the same report reopens from Today with its app panel.'
                        Assert-Cleanup ($reopened -notlike '*Asking Windows*' -and $reopened -like 'The app check was stopped before it finished; Windows did not report which apps use these files.*') "Case 1: the reopened report says the lookup was stopped, not that it is still asking. Panel: $reopened"
                        Assert-Cleanup ((CR 'ResultRemaining').Text -eq '2' -and (CR 'ResultReviewAgain').IsEnabled) 'Case 1: totals unchanged and Review again available after reopening.'
                        & $shot 'Cleanup-InUse-StoppedReopened'
                        # Next: a check stopped after its first file keeps what it found (step 6).
                        & $next '-TestInUseHoldAfterFiles 1' 60
                    }
                    6{
                        $partialWorker=$script:inUseProcess
                        Assert-Cleanup ($partialWorker -and -not $partialWorker.HasExited -and (CR 'ResultInUseStatus').Text -like 'Asking Windows which apps*') 'Case 1: a second lookup is running and has saved its first result.'
                        Invoke-CleanupResultButton 'ResultDismiss'
                        Assert-Cleanup ($null -eq $script:inUseProcess -and $partialWorker.WaitForExit(10000)) 'Case 1: dismissing stops the second lookup.'
                        (D 'TodayViewCleanupResult').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))
                        $reopened=& $panelText
                        Assert-Cleanup ($reopened -notlike '*Asking Windows*' -and $reopened -like "Windows identified 1 app*Windows reported that * is using 1 file checked here*Checked 1 of 1 recorded in-use file at*The app check was stopped before it finished; these results cover only the files it had already checked.*" -and (& $agree)) "Case 1: results found before the stop are kept, with honest coverage. Panel: $reopened"
                        Assert-Cleanup ((@($script:cleanupInUseView.Attributed)[0].ProcessIds -join ',') -eq "$PID") 'Case 1: the kept result still names the process holding the file (PID match).'
                        & $shot 'Cleanup-InUse-StoppedPartial'
                        # A check still running when the user chooses Review again is stopped (read-only); the normal
                        # review and confirmation follow (phase 11 asserts the confirmation).
                        & $next '-TestInUseHoldSeconds 60' 60
                        $running=$script:inUseProcess
                        # Phase 11: the user closes the app holding the file and the file is no longer read-only; Review
                        # again must run the normal review and confirmation before anything is deleted.
                        $script:lockStream.Dispose();[IO.File]::SetAttributes($script:readOnlyFile,[IO.FileAttributes]::Normal)
                        $script:cst.Phase=11;$script:cst.PhaseStarted=[datetime]::UtcNow;$script:confirmAnswer=$true;$script:cleanupWorkerTestArguments='';$script:inUseCheckTestArguments='';$script:inUseCheckTimeoutSeconds=30
                        Invoke-CleanupResultButton 'ResultReviewAgain'
                        Assert-Cleanup ((Test-AnyOperationActive) -and (CR 'ResultsCard').Visibility -eq 'Collapsed') 'Review again starts a new review and hides the old result.'
                        Assert-Cleanup ($null -eq $script:inUseProcess -and $running.WaitForExit(10000)) 'Review again stops a running read-only app check.'
                    }
                }
            }
            11{
                if(-not(Test-PhaseIdle)){return}
                Assert-Cleanup ($script:cst.Confirmations -eq 3 -and $script:lastConfirmation -match 'Files: 2\r?\n') 'Review again asked for confirmation of exactly the 2 files left.'
                $finished=@(Get-AuditRun $script:cleanupRunId|Where-Object Event -eq 'RunFinished')[0]
                Assert-Cleanup ($finished.Outcome -eq 'Completed' -and $finished.DeletedFiles -eq 2 -and -not [IO.File]::Exists($script:lockedFile) -and -not [IO.File]::Exists($script:readOnlyFile)) 'After the causes were removed, the 2 remaining files were deleted.'
                Assert-Cleanup ([IO.File]::Exists($script:outsideFile)) 'The file behind the junction still survives.'
                Assert-Cleanup ($script:activity.State -eq 'Complete' -and (C 'ActivityPercent').Text -eq '100%' -and (CR 'ResultTitle').Text -eq 'Cleanup completed' -and (CR 'ResultBadgeText').Text -eq 'DONE' -and (CR 'ResultRemaining').Text -eq '0') 'A clean finish shows Completed and 100%.'
                Assert-Cleanup (((@((CR 'ResultReasons').ItemsSource) -join ' ') -like '*1 link skipped on purpose*') -and -not (CR 'ResultReviewAgain').IsEnabled) 'The intentional link skip is still explained; nothing is left to review again.'
                Assert-Cleanup ((CR 'ResultInUsePanel').Visibility -eq 'Collapsed' -and $null -eq $script:inUseProcess) 'A run with no in-use files shows no app check.'
                Save-CleanupShot 'Cleanup-Results-Completed'
                Invoke-CleanupResultButton 'ResultDismiss'
                Assert-Cleanup ((CR 'ResultsCard').Visibility -eq 'Collapsed' -and $cleanupGrid.Visibility -eq 'Visible' -and (C 'CleanupActions').Visibility -eq 'Visible') '"Back to cleanup list" hides the results and shows the refreshed list and its buttons.'
                Save-CleanupShot 'Cleanup-List-AfterResults'
                [IO.Directory]::Delete($script:junction)  # removes the junction only (non-recursive); the outside file stays
                Assert-Cleanup ([IO.File]::Exists($script:outsideFile)) 'Removing the test junction left the outside file.'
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
                Assert-Cleanup ($script:activity.State -eq 'Cancelled' -and (C 'ActivityMessage').Text -like '*Cleanup stopped: Stopped safely after 200 files*left untouched*' -and (C 'ActivityPercent').Text -eq 'Cancelled') 'The panel reports a partial result and never 100%.'
                $actions=@((CR 'ResultActions').ItemsSource) -join ' '
                Assert-Cleanup ((CR 'ResultTitle').Text -eq 'Cleanup stopped' -and (CR 'ResultBadgeText').Text -eq 'STOPPED' -and $actions -like '*nothing resumes automatically*Review again*' -and @((CR 'ResultLocations').ItemsSource)[0].Remaining -eq 'Not measured (stopped)' -and (CR 'ResultReviewAgain').IsEnabled) 'The results card shows Stopped, explains that nothing resumes, and offers Review again.'
                Assert-Cleanup ($script:cst.Notifications.Count -eq 0) 'No message box after a stop.'
                Save-CleanupShot 'Cleanup-Cancelled'
                $script:cst.TempFiles=Get-FileCount $script:cst.Temp
                Start-CleanupPhase 3 '-TestFailAfterFiles 100' $true
            }
            3{
                if(-not(Test-PhaseIdle)){return}
                $finished=@(Get-AuditRun $script:cleanupRunId|Where-Object Event -eq 'RunFinished')[0]
                Assert-Cleanup ($finished.Outcome -eq 'Failed' -and $finished.DeletedFiles -eq 100 -and $finished.Error -like '*Injected test failure*') 'A worker failure is recorded with what was deleted before it.'
                Assert-Cleanup ($script:activity.State -eq 'Failed' -and (C 'ActivityMessage').Text -like '*Cleanup failed: 100 files*before the error*Nothing resumes automatically*' -and (C 'ActivityPercent').Text -eq 'Stopped') 'The panel shows the failure without claiming completion.'
                Assert-Cleanup ((CR 'ResultTitle').Text -eq 'Cleanup failed' -and (CR 'ResultBadgeText').Text -eq 'FAILED' -and ((@((CR 'ResultActions').ItemsSource) -join ' ') -like '*Injected test failure*already deleted stay deleted*')) 'The results card shows Failed with the error and what it means.'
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
                $rows=@((CR 'ResultLocations').ItemsSource)
                Assert-Cleanup ((CR 'ResultTitle').Text -like 'Cleanup interrupted*partly unknown' -and (CR 'ResultBadgeText').Text -eq 'INTERRUPTED' -and @($rows|Where-Object{$_.Result -like 'Unknown*' -and $_.Deleted -eq 'Unknown'}).Count -ge 1) 'The results card marks the interrupted location as Unknown.'
                Assert-Cleanup ($script:cst.Notifications.Count -eq 0) 'No message box after an interruption.'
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
