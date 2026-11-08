# Runs inside the real WPF host. A disposable worker makes running/cancel/failure states deterministic.
$script:progressTestRoot=Join-Path $PSScriptRoot ('..\Reports\Progress-UI-'+[guid]::NewGuid().ToString('N'))
$script:progressTestRoot=[IO.Path]::GetFullPath($script:progressTestRoot);[void][IO.Directory]::CreateDirectory($script:progressTestRoot)
$script:progressOriginalEngine=$enginePath;$script:progressTestPhase=0;$script:progressChecks=0
$script:progressTestClock=[Diagnostics.Stopwatch]::StartNew()
function Assert-Progress([bool]$Condition,[string]$Message){if(-not $Condition){throw $Message};$script:progressChecks++}
function Save-ProgressPreview([string]$Name){
    $window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ContextIdle);$window.UpdateLayout()
    $bitmap=New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$window.ActualWidth),([int]$window.ActualHeight),96,96,([Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($window);$encoder=New-Object Windows.Media.Imaging.PngBitmapEncoder;$encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[IO.File]::Create((Join-Path $script:progressTestRoot ($Name+'.png')));try{$encoder.Save($stream)}finally{$stream.Dispose()}
}
$worker=Join-Path $script:progressTestRoot 'ReadOnly-Progress-Fixture.ps1'
[IO.File]::WriteAllText($worker,@'
param([switch]$NoUI,[int]$Depth,[int]$MinimumSizeMB,[string]$OutputDirectory,[string]$ProgressFile,[string[]]$TargetPaths,[switch]$SkipLargeFiles)
[IO.File]::WriteAllText($ProgressFile,([pscustomobject]@{Percent=37;Message='Fixture: inspecting a large folder';Updated=[datetime]::UtcNow.ToString('o')}|ConvertTo-Json))
Start-Sleep -Seconds 20
exit 0
'@)
$script:enginePath=$worker
$progressTestTimer=New-Object Windows.Threading.DispatcherTimer;$progressTestTimer.Interval=[TimeSpan]::FromMilliseconds(200)
$progressTestTimer.Add_Tick({
    try{
        if($script:progressTestClock.Elapsed.TotalSeconds -gt 25){throw 'Timed out waiting for activity feedback.'}
        if($script:progressTestPhase -eq 0){
            if((C 'ActivityProgress').Value -lt 37){return}
            if(([datetime]::UtcNow-$script:activity.Started).TotalSeconds -lt 2){return}
            Refresh-ActivityClock
            Assert-Progress ((C 'ActivityElapsed').Text -ne 'Elapsed 00:00:00') 'Elapsed time must advance while work runs.'
            Assert-Progress ((C 'ActivityPercent').Text -eq 'Estimated 37%') 'Worker progress must reach the pinned percentage label.'
            Assert-Progress ((C 'ActivityMessage').Text -like '*inspecting a large folder*') 'Current work must be visible in the pinned panel.'
            Assert-Progress ((C 'ActivityPulse').Visibility -eq 'Visible') 'Working animation must continue between stage updates.'
            Show-Page 7 'Today';$mainTabs.SelectedItem.Content.ScrollToBottom();$window.UpdateLayout()
            $point=(C 'ActivityPanel').TransformToAncestor($window).Transform([Windows.Point]::new(0,0))
            Assert-Progress ($point.Y -ge 60 -and $point.Y -lt 100) 'Activity feedback must stay directly under the header when a page scrolls.'
            Save-ProgressPreview 'Running-While-Scrolled'
            $script:activity.Updated=[datetime]::UtcNow.AddMinutes(-2);Refresh-ActivityClock
            Assert-Progress ((C 'ActivityHealth').Text -like 'No recent progress update*') 'Stale progress must not claim a responsive engine.'
            (C 'CancelActivity').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))
            Assert-Progress ($null -eq $script:scanProcess -and -not $script:activity.Active) 'Global Cancel must stop the worker.'
            Assert-Progress ((C 'StartScanTop').IsEnabled -and (C 'NavToday').IsEnabled) 'Cancel must restore actions.'
            Assert-Progress ((C 'ActivityPercent').Text -eq 'Cancelled' -and (C 'ActivityProgress').Value -lt 100) 'Cancelled scans must not claim completion.'
            Save-ProgressPreview 'Cancelled'
            (C 'DismissActivity').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))
            Assert-Progress ((C 'ActivityPanel').Visibility -eq 'Collapsed') 'Completed feedback must be dismissible.'
            $failure=Join-Path $script:progressTestRoot 'Failure-Fixture.ps1';[IO.File]::WriteAllText($failure,'exit 3');$script:enginePath=$failure
            (C 'StartScanTop').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))
            $script:progressTestPhase=1
        }elseif($script:progressTestPhase -eq 1 -and -not $script:activity.Active){
            Assert-Progress ($script:activity.State -eq 'Failed') 'Failed workers must leave visible failure feedback.'
            Assert-Progress ((C 'ActivityPercent').Text -eq 'Stopped' -and (C 'ActivityProgress').Value -lt 100) 'Failed scans must never display 100 percent.'
            Assert-Progress ((C 'ActivityPanel').Visibility -eq 'Visible' -and (C 'DismissActivity').Visibility -eq 'Visible') 'Failure feedback must remain visible until dismissed.'
            Assert-Progress ((C 'StartScanTop').IsEnabled) 'Failure must release the operation lock.'
            Save-ProgressPreview 'Failed'
            # Unknown-duration work must animate immediately, without inventing a percentage.
            Start-Activity 'Companion' 'Read-only check' 'Discovering locations...' $true
            Assert-Progress ((C 'ActivityProgress').IsIndeterminate -and (C 'ActivityPercent').Text -eq 'Working...') 'Unknown-duration work must show an animated progress bar.'
            Complete-Activity 'Fixture complete.'
            Assert-Progress ((C 'ActivityProgress').Value -eq 100 -and -not (C 'ActivityProgress').IsIndeterminate) 'Verified completion must stop animation and show 100 percent.'
            Assert-Progress (-not (C 'CancelActivity').IsEnabled) 'Finished work must disable cancellation.'
            Start-Activity 'Cleanup' 'Reviewed action' 'Fixture only; no removal occurs.' $false
            Assert-Progress ((C 'CancelActivity').Visibility -eq 'Collapsed') 'Destructive actions must not expose a forced cancellation button.'
            Complete-Activity 'Fixture complete.'
            $progressTestTimer.Stop();$script:enginePath=$script:progressOriginalEngine
            [IO.File]::WriteAllText((Join-Path $script:progressTestRoot 'Result.txt'),("$script:progressChecks progress/visibility checks passed."))
            Write-Host "$script:progressChecks progress/visibility checks passed. Previews: $script:progressTestRoot"
            $window.Tag='PASS';$window.Close()
        }
    }catch{
        $progressTestTimer.Stop();$timer.Stop();if($script:scanProcess -and -not $script:scanProcess.HasExited){Stop-Process -Id $script:scanProcess.Id -Force};$script:scanProcess=$null
        Write-UiError ($_.Exception.ToString()+$_.ScriptStackTrace);$window.Tag='FAIL';$window.Close()
    }
})
$window.Add_ContentRendered({
    try{
        Assert-Progress ($mainTabs.SelectedIndex -eq 7) 'Fixture must reproduce starting a full scan from Today.'
        (C 'StartScanTop').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))
        Assert-Progress ($mainTabs.SelectedIndex -eq 0) 'Start new scan must reveal Full storage analysis.'
        Assert-Progress ((C 'ActivityPanel').Visibility -eq 'Visible' -and (C 'CancelActivity').IsEnabled) 'Progress and cancellation must be visible immediately.'
        Assert-Progress (-not (C 'StartScanTop').IsEnabled) 'Competing scans must remain disabled.'
        $progressTestTimer.Start()
    }catch{Write-UiError ($_.Exception.ToString()+$_.ScriptStackTrace);$window.Tag='FAIL';$window.Close()}
})
$window.Add_Closed({$progressTestTimer.Stop()})
