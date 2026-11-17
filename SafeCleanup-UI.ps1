# Safe Cleanup controller (loaded by the WPF host).
# Flow: selection -> read-only preview in a worker -> confirmation -> background cleanup in a worker.
# The UI thread never deletes or measures files. Stopping is cooperative (a stop request the worker honours
# between files); the cleanup worker is never force-terminated. Runs whose result was never shown are reported
# on the next start, and deletion never resumes automatically.
Import-Module (Join-Path $PSScriptRoot 'Modules\SafeCleanup.psm1')
$script:cleanupHistory=$script:DataPaths.History
$script:cleanupProcess=$null;$script:cleanupPhase='';$script:cleanupFolder='';$script:cleanupOutput='';$script:cleanupMode='';$script:cleanupRunId=''
$script:cleanupStopRequested=$false;$script:cleanupPreview=$null;$script:cleanupRequestedPaths=@()
# Test seams (replaced only by Tests\Cleanup-UI.SelfTest.ps1).
$script:cleanupWorkerTestArguments=''
$script:cleanupConfirm={param($Message,$Title) ([Windows.MessageBox]::Show($Message,$Title,'YesNo','Warning')) -eq 'Yes'}
$script:cleanupCloseConfirm={param($Message) ([Windows.MessageBox]::Show($Message,'Safe Cleanup is running','YesNo','Question')) -eq 'Yes'}
$script:cleanupNotify={param($Message,$Title) [void][Windows.MessageBox]::Show($Message,$Title)}

function Test-SafeCleanupWorkerActive {return [bool]($script:cleanupProcess -and -not $script:cleanupProcess.HasExited)}
# True from the moment a review starts until its result is shown, including while the confirmation dialog is
# open and no worker is running; part of the shared operation lock (Test-AnyOperationActive).
$script:cleanupBusy=$false

function Start-SafeCleanupWorker([string]$Phase,$Request){
    $script:cleanupOutput=Join-Path $script:cleanupFolder $Phase
    [void][IO.Directory]::CreateDirectory($script:cleanupOutput)
    $requestPath=Join-Path $script:cleanupFolder ("$Phase-Request.json")
    [IO.File]::WriteAllText($requestPath,(ConvertTo-Json -InputObject $Request -Depth 6),[Text.UTF8Encoding]::new($false))
    $worker=Join-Path $PSScriptRoot 'SafeCleanup-Worker.ps1'
    $parentTicks=(Get-Process -Id $PID).StartTime.Ticks
    $arguments="-NoProfile -ExecutionPolicy Bypass -File `"$worker`" -Mode $Phase -RequestFile `"$requestPath`" -OutputDirectory `"$script:cleanupOutput`" -HistoryDirectory `"$script:cleanupHistory`" -ParentProcessId $PID -ParentStartTicks $parentTicks $script:cleanupWorkerTestArguments"
    $script:cleanupProcess=Start-Process powershell.exe -ArgumentList $arguments -WindowStyle Hidden -RedirectStandardOutput (Join-Path $script:cleanupOutput 'Output.txt') -RedirectStandardError (Join-Path $script:cleanupOutput 'Error.txt') -PassThru
    [void]$script:cleanupProcess.Handle # keep exit-code access under Windows PowerShell 5.1
    $script:cleanupPhase=$Phase;$script:cleanupStopRequested=$false
    $cleanupTimer.Start()
}

function Start-SafeCleanupReview([object[]]$Items,[string]$Mode){
    try{
        [void]$cleanupGrid.CommitEdit([Windows.Controls.DataGridEditingUnit]::Cell,$true);[void]$cleanupGrid.CommitEdit([Windows.Controls.DataGridEditingUnit]::Row,$true)
        if(Test-AnyOperationActive){return}
        $chosen=@($Items|Where-Object{$_});if($chosen.Count -eq 0){& $script:cleanupNotify 'Tick one or more cleanup-eligible items first.' 'Safe Cleanup';return}
        $script:cleanupMode=$Mode;$script:cleanupRequestedPaths=@($chosen|ForEach-Object{[string]$_.Path});$script:cleanupPreview=$null;$script:cleanupRunId=''
        $script:cleanupFolder=Join-Path $script:DataPaths.Reports ('Cleanup-'+(Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
        $script:cleanupBusy=$true
        Set-ScanningState $true;(C 'CancelScan').IsEnabled=$false
        Start-Activity 'Cleanup' 'Preparing Safe Cleanup review' 'Measuring the selected locations (read-only)...' $true
        $footer.Text='Preparing Safe Cleanup review...'
        Start-SafeCleanupWorker 'Preview' ([pscustomobject]@{Paths=$script:cleanupRequestedPaths})
    }catch{Complete-SafeCleanupUi ("Safe Cleanup could not start: $($_.Exception.Message)") 'Failed'}
}

function Request-SafeCleanupStop([string]$Reason='Stopped by user'){
    if(-not(Test-SafeCleanupWorkerActive) -or -not $script:cleanupOutput){return}
    try{[IO.File]::WriteAllText((Join-Path $script:cleanupOutput 'Stop.request'),$Reason)}catch{Write-UiError $_.Exception.ToString()}
    $script:cleanupStopRequested=$true
    (C 'CancelActivity').IsEnabled=$false
    Update-Activity $(if($script:cleanupPhase -eq 'Clean'){'Stopping after the current file. Files already deleted stay deleted; nothing else will be touched.'}else{'Stopping the review. Nothing has been deleted.'})
    $footer.Text='Stopping Safe Cleanup safely...'
}

function Complete-SafeCleanupUi([string]$Message,[string]$State='Complete',[switch]$ShowDialog,[string]$DialogTitle='Safe Cleanup'){
    $cleanupTimer.Stop();$script:cleanupProcess=$null;$script:cleanupPhase='';$script:cleanupBusy=$false
    Set-ScanningState $false
    Complete-Activity $Message $State
    $footer.Text=$Message
    if($ShowDialog){& $script:cleanupNotify $Message $DialogTitle}
}

function Get-SafeCleanupPreviewMessage($Preview){
    $plans=@($Preview.Targets|Where-Object{[int64]$_.Bytes -gt 0 -or [int]$_.Files -gt 0})
    [int64]$bytes=0;$files=0;$inaccessible=0;foreach($p in $plans){$bytes+=[int64]$p.Bytes;$files+=[int]$p.Files;$inaccessible+=[int]$p.InaccessibleFolders}
    $shown=@($plans|Select-Object -First 12|ForEach-Object{"$(Format-Size ([int64]$_.Bytes))  $($_.Path)"});$more=if($plans.Count -gt 12){"`n...and $($plans.Count-12) more location(s)."}else{''}
    $notes=[Collections.Generic.List[string]]::new()
    foreach($r in @($Preview.Rejected)){$notes.Add("Not included: $($r.Requested) - $($r.Reason)")}
    if($inaccessible -gt 0){$notes.Add("$inaccessible folder(s) could not be read; their contents are not counted and will be left alone.")}
    $text="$script:cleanupMode`n`nLocations: $($plans.Count)`nFiles: $files`nEstimated reclaimable: $(Format-Size $bytes)`n`n"+($shown -join "`n")+$more
    if($notes.Count){$text+="`n`n"+(@($notes|Select-Object -First 8) -join "`n")}
    $text+="`n`nEach location uses an approved handler and is checked again just before deletion. Root folders are kept; locked files and links are skipped. You can stop safely after the current file at any time. Deleted files do not go to the Recycle Bin. Continue?"
    return [pscustomobject]@{Plans=$plans;Message=$text}
}

function Complete-SafeCleanupPreview {
    $previewPath=Join-Path $script:cleanupOutput 'Preview.json';$resultPath=Join-Path $script:cleanupOutput 'Result.json'
    if(-not [IO.File]::Exists($previewPath)){
        $reason='the review worker stopped unexpectedly'
        if([IO.File]::Exists($resultPath)){try{$r=[IO.File]::ReadAllText($resultPath)|ConvertFrom-Json;if($r.PSObject.Properties['Error']){$reason=$r.Error}}catch{}}
        Complete-SafeCleanupUi "Safe Cleanup review did not finish: $reason Nothing was deleted." 'Failed' -ShowDialog;return
    }
    $preview=[IO.File]::ReadAllText($previewPath)|ConvertFrom-Json
    if($preview.Stopped -or $script:cleanupStopRequested){Complete-SafeCleanupUi 'Safe Cleanup review was stopped. Nothing was deleted.' 'Cancelled';return}
    $review=Get-SafeCleanupPreviewMessage $preview
    if(@($review.Plans).Count -eq 0){
        $why=if(@($preview.Targets).Count){'The selected locations are already empty.'}else{'No approved Safe Cleanup location was selected.'}
        Complete-SafeCleanupUi "$why Nothing was deleted." 'Complete' -ShowDialog;return
    }
    $cleanupTimer.Stop();$script:cleanupProcess=$null
    Update-Activity 'Waiting for your confirmation...'
    if(-not (& $script:cleanupConfirm $review.Message 'Confirm Safe Cleanup')){Complete-SafeCleanupUi 'Safe Cleanup was not confirmed. Nothing was deleted.' 'Cancelled';return}
    $script:cleanupRunId=[guid]::NewGuid().ToString('N')
    $targets=@($review.Plans|ForEach-Object{[pscustomobject]@{Path=[string]$_.Path;EstimatedBytes=[int64]$_.Bytes;EstimatedFiles=[int]$_.Files}})
    Start-Activity 'Cleanup' 'Cleaning reviewed locations' 'Starting approved cleanup in the background...' $true
    $footer.Text='Safe Cleanup running in the background...'
    Start-SafeCleanupWorker 'Clean' ([pscustomobject]@{RunId=$script:cleanupRunId;Mode=$script:cleanupMode;Targets=$targets})
}

function Get-SafeCleanupOutcomeText($Result){
    $deleted="$($Result.DeletedFiles) file(s) deleted ($(Format-Size ([int64]$Result.DeletedBytes)))"
    $estimate=if($null -ne $Result.EstimatedBytes){"Estimated before cleanup: $(Format-Size ([int64]$Result.EstimatedBytes))."}else{'Estimate unavailable.'}
    $free=if($null -ne $Result.FreeSpaceChange){"Measured free-space change on the drive: $(Format-Size ([int64]$Result.FreeSpaceChange)) (other activity on this PC can affect it)."}else{'Free-space change unknown.'}
    [int]$inaccessible=0;[int]$links=0;foreach($l in @($Result.Locations)){$inaccessible+=[int]$l.InaccessibleFolders;$links+=[int]$l.SkippedLinks}
    $issues="$($Result.FailedFiles) file(s) could not be removed; $inaccessible folder(s) could not be read; $links link(s) skipped."
    switch($Result.Outcome){
        'Completed'{return "Safe Cleanup finished: $deleted. $estimate $free Root folders were kept."}
        'Partial'{return "Safe Cleanup finished with some items left: $deleted. $issues $estimate $free"}
        'Cancelled'{$why=if($Result.StopReason){" ($($Result.StopReason))"}else{''};return "Safe Cleanup stopped safely after the current file$why. $deleted so far; everything not yet reached was left untouched. $free"}
        default{return "Safe Cleanup stopped because of an error: $($Result.Error). $deleted before the error. Nothing resumes automatically. $free"}
    }
}

function Update-SafeCleanupRows($Result){
    foreach($location in @($Result.Locations)){
        foreach($row in @($script:safeRows)){
            $rowPath=[string]$row.Path;try{$rowPath=[IO.Path]::GetFullPath($rowPath).TrimEnd('\')}catch{}
            if($rowPath.Equals(([string]$location.Path).TrimEnd('\'),[StringComparison]::OrdinalIgnoreCase)){$row.Size=$(if($null -eq $location.RemainingBytes){'Not re-measured (stopped)'}else{Format-Size ([int64]$location.RemainingBytes)});$row.Selected=$false}
        }
    }
    foreach($row in @($script:safeRows)){$row.Selected=$false}
    $cleanupGrid.Items.Refresh();$findingsGrid.Items.Refresh()
}

function Complete-SafeCleanupClean {
    $resultPath=Join-Path $script:cleanupOutput 'Result.json';$result=$null
    if([IO.File]::Exists($resultPath)){try{$result=[IO.File]::ReadAllText($resultPath)|ConvertFrom-Json}catch{}}
    if($result -and $result.PSObject.Properties['Outcome'] -and $result.Outcome -eq 'Refused'){Complete-SafeCleanupUi "Safe Cleanup did not start: $($result.Error) Nothing was deleted." 'Failed' -ShowDialog;return}
    # The worker may assign a fresh RunId (it never reuses one already in the audit); its result is authoritative.
    if($result -and $result.PSObject.Properties['RunId'] -and $result.RunId){$script:cleanupRunId=[string]$result.RunId}
    $summary=@(Get-SafeCleanupRunSummaries $script:cleanupHistory|Where-Object RunId -eq $script:cleanupRunId)|Select-Object -First 1
    if($result -and $result.PSObject.Properties['RunId']){
        Update-SafeCleanupRows $result;Update-DriveCards
        if($summary){Complete-SafeCleanupRunReport $script:cleanupHistory $summary 'Shown in the app'}
        $state=switch($result.Outcome){'Completed'{'Complete'}'Partial'{'Complete'}'Cancelled'{'Cancelled'}default{'Failed'}}
        Complete-SafeCleanupUi (Get-SafeCleanupOutcomeText $result) $state -ShowDialog:(-not $script:cleanupClosing) -DialogTitle 'Safe Cleanup result'
        return
    }
    # The worker ended without a result (crash or forced stop). Report only what the audit proves.
    if(-not $summary){Complete-SafeCleanupUi 'The cleanup worker stopped before it started cleaning. Nothing was deleted.' 'Failed' -ShowDialog;return}
    $text=Get-SafeCleanupRunReport $summary
    Complete-SafeCleanupRunReport $script:cleanupHistory $summary 'Cleanup worker stopped unexpectedly'
    Update-DriveCards
    Complete-SafeCleanupUi "The cleanup worker stopped unexpectedly. $text" 'Failed' -ShowDialog -DialogTitle 'Safe Cleanup interrupted'
}

function Show-UnreportedSafeCleanupRuns {
    # Called once at startup. Reports runs whose outcome the user never saw; never resumes deletion.
    try{
        if(Test-SafeCleanupRunning $script:cleanupHistory){
            Complete-Activity 'A Safe Cleanup from an earlier session is still stopping. Its result will be shown the next time the app starts.' 'Failed';return
        }
        $runs=@(Get-UnreportedSafeCleanupRuns $script:cleanupHistory)
        if($runs.Count -eq 0){return}
        $text=(@($runs|ForEach-Object{Get-SafeCleanupRunReport $_}) -join "`n`n")
        foreach($run in $runs){Complete-SafeCleanupRunReport $script:cleanupHistory $run 'Found at startup'}
        $allFinished=-not @($runs|Where-Object{-not $_.Finished -or $_.Finished.Outcome -ne 'Completed'}).Count
        Complete-Activity $text $(if($allFinished){'Complete'}else{'Failed'})
        (C 'ActivityTitle').Text='Earlier Safe Cleanup result'
        if(-not($CleanupRestartSelfTest)){& $script:cleanupNotify $text 'Earlier Safe Cleanup result'}
    }catch{Write-UiError ('Interrupted-cleanup report failed: '+$_.Exception.ToString())}
}

$script:cleanupClosing=$false
$cleanupTimer=New-Object Windows.Threading.DispatcherTimer;$cleanupTimer.Interval=[TimeSpan]::FromMilliseconds(400)
$cleanupTimer.Add_Tick({
    try{
        if(-not $script:cleanupProcess){return}
        $process=$script:cleanupProcess;$process.Refresh()
        $statusPath=Join-Path $script:cleanupOutput 'Status.json'
        if(-not $script:cleanupStopRequested -and [IO.File]::Exists($statusPath)){
            try{$status=[IO.File]::ReadAllText($statusPath)|ConvertFrom-Json;$percent=-1;if($status.PSObject.Properties['Percent'] -and $null -ne $status.Percent){$percent=[int]$status.Percent};Update-Activity ([string]$status.Message) $percent $status.Updated}catch{}
        }
        if(-not $process.HasExited){return}
        $cleanupTimer.Stop();$process.WaitForExit()
        if($script:cleanupPhase -eq 'Preview'){Complete-SafeCleanupPreview}else{Complete-SafeCleanupClean}
    }catch{Write-UiError ($_.Exception.ToString());Complete-SafeCleanupUi "Safe Cleanup interface error: $($_.Exception.Message)" 'Failed'}
})

(C 'CleanSelected').Add_Click({[void]$cleanupGrid.CommitEdit();Start-SafeCleanupReview @($script:safeRows|Where-Object Selected) 'Review selected cleanup'})
(C 'CleanAll').Add_Click({Start-SafeCleanupReview @($script:safeRows) 'Review all safe cleanup items'})

$window.Add_Closing({param($sender,$e)
    if($e.Cancel){return}
    if(-not(Test-SafeCleanupWorkerActive)){return}
    if($script:cleanupPhase -eq 'Preview'){
        # Read-only review: stop it and close.
        Request-SafeCleanupStop 'Window closing'
        [void]$script:cleanupProcess.WaitForExit(15000);$cleanupTimer.Stop();return
    }
    $process=$script:cleanupProcess
    if(-not (& $script:cleanupCloseConfirm 'Safe Cleanup is still running. Stop it after the current file and close the app? Files already deleted stay deleted; nothing else will be touched, and the result will be shown the next time you start the app.')){$e.Cancel=$true;return}
    # The dialog keeps the message loop running, so the worker may have finished (and been processed) meanwhile.
    if($process.HasExited -or -not(Test-SafeCleanupWorkerActive)){$cleanupTimer.Stop();return}
    $script:cleanupClosing=$true
    Request-SafeCleanupStop 'Window closing'
    if(-not $process.WaitForExit(60000)){
        $e.Cancel=$true;$script:cleanupClosing=$false
        & $script:cleanupNotify 'Safe Cleanup is still finishing the current file. Try closing again in a moment.' 'Safe Cleanup';return
    }
    $cleanupTimer.Stop()
})
