# Shared activity feedback lives outside scrolling pages and outside the action lock.
$script:activity=[pscustomobject]@{Active=$false;Kind='';State='Idle';Started=[datetime]::UtcNow;Updated=[datetime]::UtcNow;Percent=-1;Message=''}
function Refresh-ActivityClock {
    if(-not $script:activity.Active){return}
    $elapsed=[datetime]::UtcNow-$script:activity.Started
    $quiet=[datetime]::UtcNow-$script:activity.Updated
    (C 'ActivityElapsed').Text='Elapsed '+$elapsed.ToString('hh\:mm\:ss')
    (C 'ActivityHealth').Text=if($quiet.TotalSeconds -ge 90){'No recent progress update. A folder may be slow; cancel is available for read-only scans.'}else{'Working - progress updates appear here. Percentages estimate completed stages.'}
}
function Start-Activity([string]$Kind,[string]$Title,[string]$Message,[bool]$Cancellable=$true){
    $now=[datetime]::UtcNow
    $script:activity=[pscustomobject]@{Active=$true;Kind=$Kind;State='Running';Started=$now;Updated=$now;Percent=-1;Message=$Message}
    (C 'ActivityPanel').Visibility='Visible';(C 'ActivityPanel').Background='#EDF4FF';(C 'ActivityTitle').Text=$Title
    (C 'ActivityMessage').Text=$Message;(C 'ActivityProgress').Value=0;(C 'ActivityProgress').IsIndeterminate=$true
    (C 'ActivityPulse').Visibility='Visible';(C 'ActivityPercent').Text='Working...'
    (C 'CancelActivity').Visibility=$(if($Cancellable){'Visible'}else{'Collapsed'});(C 'CancelActivity').IsEnabled=$Cancellable
    # Safe Cleanup stops cooperatively between files; read-only work is cancelled immediately.
    (C 'CancelActivity').Content=$(if($Kind -eq 'Cleanup'){'Stop after current file'}else{'Cancel scan'})
    (C 'DismissActivity').Visibility='Collapsed'
    Refresh-ActivityClock;$activityTimer.Start()
}
function Update-Activity([string]$Message,[int]$Percent=-1,$Updated=$null){
    if(-not $script:activity.Active){return}
    if($Message){$script:activity.Message=$Message;(C 'ActivityMessage').Text=$Message}
    if($Updated){try{$script:activity.Updated=([datetime]$Updated).ToUniversalTime()}catch{}}else{$script:activity.Updated=[datetime]::UtcNow}
    if($Percent -ge 0){
        $script:activity.Percent=[math]::Max($script:activity.Percent,[math]::Min(99,$Percent))
        (C 'ActivityProgress').IsIndeterminate=$false;(C 'ActivityProgress').Value=$script:activity.Percent
        (C 'ActivityPercent').Text="Estimated $($script:activity.Percent)%"
    }
    Refresh-ActivityClock
}
function Complete-Activity([string]$Message,[ValidateSet('Complete','Cancelled','Failed')][string]$State='Complete'){
    $script:activity.Active=$false;$script:activity.State=$State;$activityTimer.Stop()
    (C 'ActivityPanel').Visibility='Visible';(C 'ActivityMessage').Text=$Message
    (C 'ActivityProgress').IsIndeterminate=$false;(C 'ActivityPulse').Visibility='Collapsed'
    (C 'ActivityPercent').Text=$(if($State -eq 'Complete'){(C 'ActivityProgress').Value=100;'100%'}elseif($State -eq 'Cancelled'){'Cancelled'}else{'Stopped'})
    (C 'ActivityTitle').Text=$(if($State -eq 'Complete'){'Finished'}elseif($State -eq 'Cancelled'){'Cancelled safely'}else{'Operation needs attention'})
    (C 'ActivityPanel').Background=$(if($State -eq 'Failed'){'#FFF0EF'}elseif($State -eq 'Complete'){'#EDF8F1'}else{'#F0F3F8'})
    (C 'ActivityHealth').Text=$(if($State -eq 'Failed'){'The operation did not complete. Review the message and local diagnostics.'}else{'You can use the application again.'})
    (C 'CancelActivity').IsEnabled=$false;(C 'CancelActivity').Visibility='Collapsed';(C 'DismissActivity').Visibility='Visible'
}
$activityTimer=New-Object Windows.Threading.DispatcherTimer;$activityTimer.Interval=[TimeSpan]::FromSeconds(1)
$activityTimer.Add_Tick({Refresh-ActivityClock})
(C 'DismissActivity').Add_Click({if(-not $script:activity.Active){(C 'ActivityPanel').Visibility='Collapsed'}})
(C 'CancelActivity').Add_Click({
    if(-not $script:activity.Active){return}
    if($script:activity.Kind -eq 'Cleanup'){Request-SafeCleanupStop 'Stopped by user';return}
    $button=switch($script:activity.Kind){'Scan'{C 'CancelScan'}'Companion'{D 'CancelCompanion'}'Maintenance'{M 'CancelLeftovers'}default{$null}}
    if($button -and $button.IsEnabled){$button.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))}
})
$window.Add_Closed({$activityTimer.Stop()})
