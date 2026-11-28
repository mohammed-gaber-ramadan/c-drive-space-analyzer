# Safe Cleanup controller (loaded by the WPF host).
# Flow: selection -> read-only preview in a worker -> confirmation -> background cleanup in a worker.
# The UI thread never deletes or measures files. Stopping is cooperative (a stop request the worker honours
# between files); the cleanup worker is never force-terminated. Runs whose result was never shown are reported
# on the next start, and deletion never resumes automatically.
Import-Module (Join-Path $PSScriptRoot 'Modules\SafeCleanup.psm1')
Import-Module (Join-Path $PSScriptRoot 'Modules\InUseCheck.psm1')
$script:cleanupHistory=$script:DataPaths.History
$script:cleanupProcess=$null;$script:cleanupPhase='';$script:cleanupFolder='';$script:cleanupOutput='';$script:cleanupMode='';$script:cleanupRunId=''
$script:cleanupStopRequested=$false;$script:cleanupPreview=$null;$script:cleanupRequestedPaths=@()
# Test seams (replaced only by Tests\Cleanup-UI.SelfTest.ps1).
$script:cleanupWorkerTestArguments=''
$script:cleanupConfirm={param($Message,$Title) ([Windows.MessageBox]::Show($Message,$Title,'YesNo','Warning')) -eq 'Yes'}
$script:cleanupCloseConfirm={param($Message) ([Windows.MessageBox]::Show($Message,'Safe Cleanup is running','YesNo','Question')) -eq 'Yes'}
$script:cleanupNotify={param($Message,$Title) [void][Windows.MessageBox]::Show($Message,$Title)}
$script:cleanupOpenFolder={param($Path) Start-Process explorer.exe -ArgumentList ('"'+$Path+'"')}

# Results card (Views\CleanupResults.xaml): a persistent, in-page result for the last run, built only from the run's own
# Result.json or audit records (Get-SafeCleanupResultView). It replaces the old result message box.
$script:cleanupResultsView=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Views\CleanupResults.xaml')))
(C 'CleanupResultsHost').Child=$script:cleanupResultsView
function CR([string]$Name){$element=$script:cleanupResultsView.FindName($Name);if(-not $element){throw "Missing cleanup results control: $Name"};return $element}
(CR 'ResultReviewAgain').Style=$window.FindResource('PrimaryButton')
foreach($name in 'ResultOpenDetails','ResultDismiss'){(CR $name).Style=$window.FindResource('SecondaryButton')}
$script:cleanupLastView=$null;$script:cleanupInUseView=$null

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
        Hide-SafeCleanupResults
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

function Get-SafeCleanupActivityText($View){
    # One short line for the pinned panel; the full result is on the Safe Cleanup page.
    $tail=switch($View.Kind){'Stopped'{' Everything not yet reached was left untouched.'}'Failed'{' Nothing resumes automatically.'}default{''}}
    return "$($View.Title): $($View.Headline)$tail Details are on the Safe Cleanup page."
}

function Get-SafeCleanupRowPath($Row){$p=[string]$Row.Path;try{$p=[IO.Path]::GetFullPath($p).TrimEnd('\')}catch{};return $p}

function Set-SafeCleanupResultsLayout([bool]$Shown){
    # While the results are shown they use the whole page area (laptop screens have little height); "Back to cleanup
    # list" returns to the list, which is refreshed underneath. The card's content scrolls inside it.
    $rows=(C 'CleanupResultsHost').Parent.RowDefinitions
    if($Shown){$rows[1].Height=New-Object Windows.GridLength(1,[Windows.GridUnitType]::Star);$rows[2].Height=[Windows.GridLength]::Auto;$cleanupGrid.Visibility='Collapsed';(C 'CleanupActions').Visibility='Collapsed'}
    else{$rows[1].Height=[Windows.GridLength]::Auto;$rows[2].Height=New-Object Windows.GridLength(1,[Windows.GridUnitType]::Star);$cleanupGrid.Visibility='Visible';(C 'CleanupActions').Visibility='Visible'}
}
function Update-SafeCleanupRetryButton([bool]$OperationActive){
    # Called when the results are shown and by Set-ScanningState whenever any operation starts or ends.
    $hasRetry=[bool]($script:cleanupLastView -and @($script:cleanupLastView.RetryPaths).Count)
    (CR 'ResultReviewAgain').IsEnabled=($hasRetry -and -not $OperationActive)
}
function Hide-SafeCleanupResults {Stop-SafeCleanupInUseCheck;(CR 'ResultsCard').Visibility='Collapsed';Set-SafeCleanupResultsLayout $false}

# Apps using the files left in place (Modules\InUseCheck.psm1): after a run's result is shown, a separate read-only
# worker asks Windows Restart Manager about each file the run recorded as in use. It is not part of the operation
# lock and never delays or changes the result above. Stopping it (Stop-Process) is allowed because it is read-only.
$script:inUseProcess=$null;$script:inUseOutput='';$script:inUseWatch=$null
$script:inUseCheckTimeoutSeconds=30;$script:inUseFileCap=50;$script:inUseTimeBudgetSeconds=5
$script:inUseCheckTestArguments=''  # test seam (Tests\Cleanup-UI.SelfTest.ps1 only)
function Show-SafeCleanupInUseView($InUseView){
    $panel=CR 'ResultInUsePanel'
    if(-not $InUseView){$panel.Visibility='Collapsed';return}
    (CR 'ResultInUseStatus').Text=$InUseView.Status;(CR 'ResultInUseLines').ItemsSource=@($InUseView.Lines)
    (CR 'ResultInUseCoverage').Text=$InUseView.Coverage;(CR 'ResultInUseCoverage').Visibility=$(if($InUseView.Coverage){'Visible'}else{'Collapsed'})
    (CR 'ResultInUseNote').Text=$InUseView.Note;(CR 'ResultInUseNote').Visibility=$(if($InUseView.Note){'Visible'}else{'Collapsed'})
    $script:cleanupInUseView=$InUseView;$panel.Visibility='Visible'
}
function Stop-SafeCleanupInUseCheck([string]$Why=''){
    # Stops a running check (read-only, so Stop-Process is allowed) and replaces "Asking Windows..." with what is known:
    # the final result if it was written in time, otherwise the partial results saved so far, otherwise a stopped note.
    $inUseTimer.Stop()
    $p=$script:inUseProcess;$script:inUseProcess=$null
    if(-not $p){return}
    if(-not $p.HasExited){try{Stop-Process -Id $p.Id -Force -ErrorAction Stop}catch{};try{[void]$p.WaitForExit(5000)}catch{}}
    Complete-SafeCleanupInUseCheck -Stopped -Why $Why
}
function Start-SafeCleanupInUseCheck([string]$ResultFile,[string]$Folder){
    Stop-SafeCleanupInUseCheck
    try{
        $script:inUseOutput=Join-Path $Folder ('InUseCheck-'+(Get-Date -Format 'yyyyMMdd-HHmmss-fff')+'-'+[guid]::NewGuid().ToString('N').Substring(0,8))
        [void][IO.Directory]::CreateDirectory($script:inUseOutput)
        $requestPath=Join-Path $script:inUseOutput 'InUseCheck-Request.json'
        [IO.File]::WriteAllText($requestPath,(ConvertTo-Json -InputObject ([pscustomobject]@{ResultFile=$ResultFile;FileCap=$script:inUseFileCap;TimeBudgetSeconds=$script:inUseTimeBudgetSeconds})),[Text.UTF8Encoding]::new($false))
        $worker=Join-Path $PSScriptRoot 'SafeCleanup-Worker.ps1'
        $arguments="-NoProfile -ExecutionPolicy Bypass -File `"$worker`" -Mode InUseCheck -RequestFile `"$requestPath`" -OutputDirectory `"$script:inUseOutput`" -HistoryDirectory `"$script:cleanupHistory`" $script:inUseCheckTestArguments"
        $script:inUseProcess=Start-Process powershell.exe -ArgumentList $arguments -WindowStyle Hidden -RedirectStandardOutput (Join-Path $script:inUseOutput 'Output.txt') -RedirectStandardError (Join-Path $script:inUseOutput 'Error.txt') -PassThru
        [void]$script:inUseProcess.Handle
        $script:inUseWatch=[Diagnostics.Stopwatch]::StartNew()
        Show-SafeCleanupInUseView (Get-InUseCheckView -Checking)
        $inUseTimer.Start()
    }catch{Write-UiError ('In-use app check could not start: '+$_.Exception.ToString());Show-SafeCleanupInUseView (Get-InUseCheckView -Unavailable 'the check could not start')}
}
function Complete-SafeCleanupInUseCheck([string]$Unavailable='',[switch]$Stopped,[string]$Why=''){
    $inUseTimer.Stop();$script:inUseProcess=$null
    if($Unavailable){Show-SafeCleanupInUseView (Get-InUseCheckView -Unavailable $Unavailable);return}
    $read={param($name) $p=Join-Path $script:inUseOutput $name;if(-not [IO.File]::Exists($p)){return $null};try{return ([IO.File]::ReadAllText($p)|ConvertFrom-Json)}catch{return $null}}
    $path=Join-Path $script:inUseOutput 'InUse-Check.json'
    if([IO.File]::Exists($path)){
        $check=& $read 'InUse-Check.json'
        if($check){Show-SafeCleanupInUseView (Get-InUseCheckView -Check $check)}else{Show-SafeCleanupInUseView (Get-InUseCheckView -Unavailable 'its result could not be read')}
        return
    }
    $partial=& $read 'InUse-Check-Partial.json'
    if($Stopped){
        if($partial){Show-SafeCleanupInUseView (Get-InUseCheckView -Check $partial -Stopped -StoppedWhy $Why)}
        elseif($Why){Show-SafeCleanupInUseView (Get-InUseCheckView -Unavailable $Why)}
        else{Show-SafeCleanupInUseView (Get-InUseCheckView -Stopped)}
        return
    }
    # The worker ended by itself without a final result (a failure or its own deadline).
    if($partial){Show-SafeCleanupInUseView (Get-InUseCheckView -Check $partial -Stopped -StoppedWhy 'it ended unexpectedly')}
    else{Show-SafeCleanupInUseView (Get-InUseCheckView -Unavailable 'the check stopped before it finished')}
}
$inUseTimer=New-Object Windows.Threading.DispatcherTimer;$inUseTimer.Interval=[TimeSpan]::FromMilliseconds(300)
$inUseTimer.Add_Tick({
    try{
        $p=$script:inUseProcess;if(-not $p){$inUseTimer.Stop();return}
        if(-not $p.HasExited){
            if($script:inUseWatch.Elapsed.TotalSeconds -ge $script:inUseCheckTimeoutSeconds){Stop-SafeCleanupInUseCheck "it did not finish within $($script:inUseCheckTimeoutSeconds) seconds"}
            return
        }
        $p.WaitForExit();Complete-SafeCleanupInUseCheck
    }catch{Write-UiError ($_.Exception.ToString());try{Complete-SafeCleanupInUseCheck 'the check failed'}catch{}}
})

function Show-SafeCleanupResults($View){
    # Fills the results card. Every value comes from the view model; nothing is re-measured here.
    # Re-showing the same run (Today's "view cleanup result") keeps its app check, running or finished.
    if(-not [object]::ReferenceEquals($View,$script:cleanupLastView)){Stop-SafeCleanupInUseCheck;Show-SafeCleanupInUseView $null;$script:cleanupInUseView=$null}
    $script:cleanupLastView=$View
    $tones=@{Good=@('#E8F6EE','#1E7A46','DONE');Warning=@('#FFF6E5','#B26B00','ITEMS REMAIN');Neutral=@('#EEF3F9','#33445C','STOPPED');Bad=@('#FDECEC','#B42318','FAILED')}
    $tone=$tones[$View.Tone];if($View.Kind -eq 'Interrupted'){$tone=@($tone[0],$tone[1],'INTERRUPTED')}
    $brush={param($c) (New-Object Windows.Media.BrushConverter).ConvertFromString($c)}
    (CR 'ResultHeader').Background=& $brush $tone[0];(CR 'ResultBadge').Background=& $brush $tone[1];(CR 'ResultBadgeText').Text=$tone[2]
    (CR 'ResultTitle').Text=$View.Title;(CR 'ResultHeadline').Text=$View.Headline;(CR 'ResultWhen').Text=$View.FinishedText
    (CR 'ResultDeletedFiles').Text=$View.DeletedFilesText;(CR 'ResultDeletedBytes').Text="$($View.DeletedBytesText) of data"
    (CR 'ResultFree').Text=$View.FreeText;(CR 'ResultDuration').Text=$View.DurationText;(CR 'ResultRate').Text=$View.RateText
    (CR 'ResultLeftLabel').Text=$View.LeftTileLabel;(CR 'ResultRemaining').Text=$View.LeftTileValue;(CR 'ResultLeftNote').Text=$View.LeftTileNote
    (CR 'ResultEstimate').Text="Estimate from the review, before cleanup: $($View.EstimateText). Shown for comparison only; the numbers above are what actually happened."
    (CR 'ResultLocations').ItemsSource=@($View.Locations)
    $reasons=@($View.Reasons);(CR 'ResultReasonsPanel').Visibility=$(if($reasons.Count){'Visible'}else{'Collapsed'})
    (CR 'ResultReasons').ItemsSource=$reasons
    $examples=@($View.Examples);(CR 'ResultExamples').ItemsSource=$examples
    (CR 'ResultExamplesExpander').Visibility=$(if($examples.Count){'Visible'}else{'Collapsed'});(CR 'ResultExamplesExpander').IsExpanded=$false
    (CR 'ResultExamplesExpander').Header="Show recorded examples ($($examples.Count))"
    (CR 'ResultActions').ItemsSource=@($View.Actions);(CR 'ResultNotes').ItemsSource=@($View.Notes)
    $retry=@($View.RetryPaths)
    Update-SafeCleanupRetryButton (Test-AnyOperationActive)
    (CR 'ResultReviewAgain').Content=$(switch($retry.Count){0{'Review again'}1{'Review again (1 location)'}default{"Review again ($($retry.Count) locations)"}})
    (CR 'ResultRetryNote').Text=$(if($retry.Count){'Uses the same review, confirmation and safety checks as before.'}else{'Nothing is left to clean in these locations.'})
    (CR 'ResultOpenDetails').IsEnabled=[bool]($View.DetailsFolder -and [IO.Directory]::Exists($View.DetailsFolder))
    (CR 'ResultScroll').ScrollToTop()
    Set-SafeCleanupResultsLayout $true
    (CR 'ResultsCard').Visibility='Visible'
}

function Update-SafeCleanupRows($View){
    # Shows each cleaned location's measured remaining size, clears the selection and keeps the summary line and
    # buttons consistent with what is left.
    foreach($location in @($View.Locations)){
        foreach($row in @($script:safeRows)){
            if((Get-SafeCleanupRowPath $row).Equals(([string]$location.FullPath).TrimEnd('\'),[StringComparison]::OrdinalIgnoreCase)){$row.Size=$(if($location.Remaining -like '* in *'){($location.Remaining -replace ' in .*$','')+' left'}else{$location.Remaining})}
        }
    }
    foreach($row in @($script:safeRows)){$row.Selected=$false}
    $cleanupGrid.Items.Refresh();$findingsGrid.Items.Refresh()
    $count=@($script:safeRows).Count
    $unmeasured=@($View.Locations|Where-Object{$_.Remaining -notlike '* in *'}).Count
    $note=if($unmeasured){" Locations marked 'Not measured', 'Not touched' or 'Unknown' were not re-measured."}else{''}
    (C 'CleanupSummary').Text=$(if($count){"$count cleanup-eligible location(s). Sizes of finished locations were re-measured after the last cleanup ($((Get-Date).ToString('HH:mm'))).$note"}else{'No cleanup-eligible items loaded.'})
    if(Get-Command Set-TodayCleanupOutcome -ErrorAction SilentlyContinue){Set-TodayCleanupOutcome $View}
}

(CR 'ResultDismiss').Add_Click({Hide-SafeCleanupResults})
(CR 'ResultOpenDetails').Add_Click({try{if($script:cleanupLastView -and $script:cleanupLastView.DetailsFolder){& $script:cleanupOpenFolder $script:cleanupLastView.DetailsFolder}}catch{& $script:cleanupNotify $_.Exception.Message 'Open details folder'}})
(CR 'ResultReviewAgain').Add_Click({
    # Retry goes through the normal flow: read-only review in the worker, the confirmation, then action-time checks.
    if(-not $script:cleanupLastView -or (Test-AnyOperationActive)){return}
    $items=foreach($path in @($script:cleanupLastView.RetryPaths)){
        $row=@($script:safeRows|Where-Object{(Get-SafeCleanupRowPath $_).Equals($path.TrimEnd('\'),[StringComparison]::OrdinalIgnoreCase)})|Select-Object -First 1
        if($row){$row}else{[pscustomobject]@{Path=$path}}
    }
    Start-SafeCleanupReview @($items) 'Review again: locations with items left'
})

function Complete-SafeCleanupClean {
    $resultPath=Join-Path $script:cleanupOutput 'Result.json';$result=$null
    if([IO.File]::Exists($resultPath)){try{$result=[IO.File]::ReadAllText($resultPath)|ConvertFrom-Json}catch{}}
    if($result -and $result.PSObject.Properties['Outcome'] -and $result.Outcome -eq 'Refused'){Complete-SafeCleanupUi "Safe Cleanup did not start: $($result.Error) Nothing was deleted." 'Failed' -ShowDialog;return}
    # The worker may assign a fresh RunId (it never reuses one already in the audit); its result is authoritative.
    if($result -and $result.PSObject.Properties['RunId'] -and $result.RunId){$script:cleanupRunId=[string]$result.RunId}
    $summary=@(Get-SafeCleanupRunSummaries $script:cleanupHistory|Where-Object RunId -eq $script:cleanupRunId)|Select-Object -First 1
    if($result -and $result.PSObject.Properties['RunId']){
        $started=if($summary){$summary.Started}else{$null}
        $rejected=if($result.PSObject.Properties['Rejected']){@($result.Rejected)}else{@()}
        $view=Get-SafeCleanupResultView -Finished $result -Locations @($result.Locations) -Started $started -Rejected $rejected -DetailsFolder $script:cleanupFolder
        Update-SafeCleanupRows $view;Update-DriveCards
        $state=switch($result.Outcome){'Completed'{'Complete'}'Partial'{'Complete'}'Cancelled'{'Cancelled'}default{'Failed'}}
        # No message box: the persistent results card on the Safe Cleanup page carries the full result.
        Complete-SafeCleanupUi (Get-SafeCleanupActivityText $view) $state
        Show-SafeCleanupResults $view
        # Read-only follow-up: which apps hold the files this run recorded as in use. Never delays the result above.
        if($view.ExampleCounts.Contains('InUse')){Start-SafeCleanupInUseCheck $resultPath $script:cleanupFolder}
        # Recorded as reported only after the result is on screen.
        if($summary){Complete-SafeCleanupRunReport $script:cleanupHistory $summary 'Shown in the app'}
        if(-not $script:cleanupClosing){Show-Page 2 'Safe Cleanup'}
        return
    }
    # The worker ended without a result (crash or forced stop). Report only what the audit proves.
    if(-not $summary){Complete-SafeCleanupUi 'The cleanup worker stopped before it started cleaning. Nothing was deleted.' 'Failed' -ShowDialog;return}
    $text=Get-SafeCleanupRunReport $summary
    Complete-SafeCleanupRunReport $script:cleanupHistory $summary 'Cleanup worker stopped unexpectedly'
    $view=Get-SafeCleanupResultView -Finished $summary.Finished -Locations @($summary.LocationsFinished) -Started $summary.Started -OpenLocations @($summary.OpenLocations) -DetailsFolder $script:cleanupFolder
    Update-SafeCleanupRows $view;Update-DriveCards
    Complete-SafeCleanupUi "The cleanup worker stopped unexpectedly. $text" 'Failed'
    Show-SafeCleanupResults $view
    if(-not $script:cleanupClosing){Show-Page 2 'Safe Cleanup'}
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
        Complete-Activity ($text+' Details are on the Safe Cleanup page.') $(if($allFinished){'Complete'}else{'Failed'})
        (C 'ActivityTitle').Text='Earlier Safe Cleanup result'
        # The most recent earlier run fills the results card (no message box); every run is in the activity text.
        $latest=$runs[-1]
        Show-SafeCleanupResults (Get-SafeCleanupResultView -Finished $latest.Finished -Locations @($latest.LocationsFinished) -Started $latest.Started -OpenLocations @($latest.OpenLocations) -DetailsFolder $script:cleanupHistory)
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

# The read-only app check ends with the window (it never outlives the app).
$window.Add_Closed({try{Stop-SafeCleanupInUseCheck}catch{}})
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
