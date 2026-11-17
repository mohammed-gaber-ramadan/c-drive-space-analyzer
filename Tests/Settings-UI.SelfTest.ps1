# Settings page self-test (1.6.6). Dot-sourced by C-Drive-Space-Analyzer-UI.ps1 -SettingsSelfTest.
# Runs only in an isolated data folder (the UI gives every self-test a disposable CDSA_DATA_ROOT unless one is set) and
# never opens real dialogs or Explorer. Expected values come from the documented defaults and the inputs typed here.
# Evidence (screenshots, Result.txt) is written to <data folder>\SettingsSelfTest.
$script:sst=[pscustomobject]@{Checks=0;Root=(Join-Path $script:DataPaths.DataRoot 'SettingsSelfTest');ConfirmAnswer=$true;Opened=$null;Picked=$null;Notes=''}
$script:settingsTabContent=$mainTabs.Items[$script:settingsTabIndex].Content
[void][IO.Directory]::CreateDirectory($script:sst.Root)
if($script:DataPaths.DataRoot -ieq (Join-Path $env:LOCALAPPDATA 'CDriveSpaceAnalyzer')){throw 'Refusing to run the Settings self-test against the real data folder.'}
function Assert-Settings([bool]$Condition,[string]$Message){if(-not $Condition){throw "FAILED: $Message"};$script:sst.Checks++}
function Save-SettingsShot([string]$Name){
    $window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ContextIdle);$window.UpdateLayout()
    $bitmap=New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$window.ActualWidth),([int]$window.ActualHeight),96,96,([Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($window);$encoder=New-Object Windows.Media.Imaging.PngBitmapEncoder;$encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[IO.File]::Create((Join-Path $script:sst.Root ($Name+'.png')));try{$encoder.Save($stream)}finally{$stream.Dispose()}
}
function Invoke-SettingsButton([string]$Name){(S $Name).RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))}
function Set-Field([string]$Key,[string]$Text){$script:settingsFields[$Key].Box.Text=$Text}
function Get-DataFingerprint {
    # Everything Save/Reset must never touch: monitoring settings, Keep decisions, registry backups, audits, snapshots.
    $lines=foreach($f in @(Get-ChildItem -LiteralPath $script:DataPaths.History -Recurse -File|Sort-Object FullName)){"$($f.FullName.Substring($script:DataPaths.History.Length))|$(Get-CdsaFileHash $f.FullName)"}
    return ($lines -join "`n")
}
function Test-InWindow($Element){
    $window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ContextIdle);$window.UpdateLayout()
    $p=$Element.TranslatePoint((New-Object Windows.Point(0,0)),$window)
    return ($Element.IsVisible -and $p.X -ge 0 -and $p.Y -ge 0 -and ($p.X+$Element.ActualWidth) -le ($window.ActualWidth+1) -and ($p.Y+$Element.ActualHeight) -le ($window.ActualHeight+1))
}
$script:settingsConfirm={param($title,$message) return $script:sst.ConfirmAnswer}
$script:settingsOpenFolder={param($path) $script:sst.Opened=$path}
$script:settingsPickFolder={param($description) return $script:sst.Picked}

# Data that Save and Reset must leave alone (independently specified here).
Write-CompanionJson (Join-Path $script:DataPaths.History 'Quiet-Settings.json') ([pscustomobject]@{Enabled=$false;IntervalHours=8;WatchIds=@('UserTemp');SnoozeUntilUtc='';Notifications=$true})
[IO.File]::WriteAllText((Join-Path $script:DataPaths.History 'Kept-Items.json'),'[{"Id":"fixture-keep"}]')
[void][IO.Directory]::CreateDirectory((Join-Path $script:DataPaths.History 'Registry-Backups'));[IO.File]::WriteAllText((Join-Path $script:DataPaths.History 'Registry-Backups\fixture.json'),'{"Key":"HKCU\\Software\\Fixture"}')
[IO.File]::WriteAllText((Join-Path $script:DataPaths.History 'Cleanup-Audit.jsonl'),"{`"Event`":`"RunStarted`",`"RunId`":`"fixture`"}`n")

$window.Add_Loaded({[void]$window.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle,[Action]{
    try{
        $defs=@(Get-CdsaSettingDefinitions)
        $window.WindowState='Normal';$window.Width=1380;$window.Height=900
        Show-SettingsPage
        Assert-Settings ($mainTabs.SelectedIndex -eq 10 -and $pageTitle.Text -eq 'Settings') 'The Settings sidebar entry opens the Settings page'
        Assert-Settings ($script:settingsFields.Count -eq $defs.Count -and @($defs|Where-Object Group -eq 'Scan').Count -eq 4 -and @($defs|Where-Object Group -eq 'Warnings').Count -eq 6 -and @($defs|Where-Object Group -eq 'Retention').Count -eq 2) 'Three sections: 4 scan preferences, 6 shared warnings, 2 retention values'
        $expectedDefaults=@{DefaultMinimumSizeMB='100';DefaultScanDepth='3';LargeFileMB='1024';LargestFiles='50';LowFreeSpaceGB='10';LowFreeWarningGB='20';LogWarningGB='1';CacheWarningGB='2';GrowthWarningGB='1';GrowthWarningPercent='100';SnapshotsRetained='60';ReportsRetainedPerKind='30'}
        Assert-Settings (@($expectedDefaults.Keys|Where-Object{$script:settingsFields[$_].Box.Text -ne $expectedDefaults[$_]}).Count -eq 0) 'A fresh data folder shows the documented defaults (the earlier 10/20 GB drive-card colours included)'
        Assert-Settings ((S 'SettingsDataFolder').Text -eq $script:DataPaths.DataRoot -and (S 'SettingsMigrationStatus').Text) 'The active data folder and the migration status are shown'
        Assert-Settings (-not (S 'SettingsSave').IsEnabled -and -not (S 'SettingsDiscard').IsEnabled -and (S 'SettingsDirtyText').Visibility -ne 'Visible') 'Nothing to save before a change'
        Assert-Settings (Test-InWindow (S 'SettingsSave')) 'The action bar is visible without scrolling'
        Save-SettingsShot 'Settings-Normal'

        # Invalid input: errors beside the fields, Save disabled.
        Set-Field 'LargestFiles' 'abc';Set-Field 'LowFreeWarningGB' '5'
        Assert-Settings ($script:settingsFields['LargestFiles'].Error.Visibility -eq 'Visible' -and $script:settingsFields['LargestFiles'].Error.Text -like '*whole number*') 'A non-number shows an error beside its field'
        Assert-Settings ($script:settingsFields['LowFreeWarningGB'].Error.Text -like '*higher than the critical*') 'Low free space at or below critical shows an error beside its field'
        Assert-Settings (-not (S 'SettingsSave').IsEnabled -and (S 'SettingsDirtyText').Visibility -eq 'Visible' -and (S 'SettingsDirtyText').Text -like '*fix 2 field*') 'Invalid values disable Save and the indicator says what to fix'
        Set-Field 'SnapshotsRetained' '3'
        Assert-Settings ($script:settingsFields['SnapshotsRetained'].Error.Text -like '*0 (keep all) or 5 to 1000*') 'Out-of-range retention explains the allowed range'
        Save-SettingsShot 'Settings-Invalid'

        # Valid unsaved changes.
        Set-Field 'LargestFiles' '75';Set-Field 'LowFreeWarningGB' '25';Set-Field 'SnapshotsRetained' '60'
        Assert-Settings (@($script:settingsFields.Values|Where-Object{$_.Error.Visibility -eq 'Visible'}).Count -eq 0) 'Errors clear when the values are fixed'
        Assert-Settings ((S 'SettingsSave').IsEnabled -and (S 'SettingsDiscard').IsEnabled -and (S 'SettingsDirtyText').Text -eq 'Unsaved changes') 'Valid changes enable Save and Discard and show the unsaved-changes indicator'
        Save-SettingsShot 'Settings-Unsaved'

        # Save: writes only Settings.json; everyone uses the new values; no cleanup, monitoring unchanged.
        $before=Get-DataFingerprint;$taskName=Get-QuietTaskName $PSScriptRoot;$taskBefore=[bool](Get-QuietNativeTask $taskName)
        Invoke-SettingsButton 'SettingsSave'
        $saved=[IO.File]::ReadAllText($script:DataPaths.Settings)|ConvertFrom-Json
        Assert-Settings ($saved.LargestFiles -eq 75 -and $saved.LowFreeWarningGB -eq 25 -and $saved.SchemaVersion -eq 2) 'Save writes the values to the data folder Settings.json'
        Assert-Settings ((S 'SettingsFeedback').Text -like 'Saved*' -and -not (S 'SettingsSave').IsEnabled -and (S 'SettingsDirtyText').Visibility -ne 'Visible') 'Save shows success feedback and clears the indicator'
        Assert-Settings ($script:SharedSettings.LowFreeWarningGB -eq 25 -and $script:SharedSettings.LargestFiles -eq 75) 'The dashboard uses the saved values at once'
        $free=(Get-PSDrive C).Free;$expectedHealth=if($free -lt 10GB){'Critical'}elseif($free -lt 25GB){'Low'}else{'Good'}
        Assert-Settings ((C 'HealthText').Text -like "$expectedHealth*") "Drive cards use the shared thresholds ($expectedHealth with 10 / 25 GB)"
        Assert-Settings ((Get-DataFingerprint) -eq $before) 'Save leaves monitoring settings, Keep decisions, registry backups and audits untouched'
        Assert-Settings (-not (Read-QuietSettings $script:DataPaths.History).Enabled -and [bool](Get-QuietNativeTask $taskName) -eq $taskBefore) 'Save does not enable monitoring or change its scheduled task'
        Assert-Settings ($null -eq $script:cleanupProcess -and -not $script:cleanupBusy) 'Save does not start a cleanup'
        Assert-Settings ((Read-QuietSettings $script:DataPaths.History).LowFreeGB -eq 10 -and (Read-QuietSettings $script:DataPaths.History).IntervalHours -eq 8) 'Today and monitoring read the shared threshold and keep their own schedule'

        # Monitoring page: thresholds are read-only there, with a link back here.
        Invoke-SettingsButton 'SettingsOpenMonitoring'
        Assert-Settings ($mainTabs.SelectedIndex -eq 8 -and (D 'MonitorLowGB').IsReadOnly -and (D 'MonitorLowGB').Text -eq '10' -and (D 'MonitorInterval').Text -eq '8') 'Quiet monitoring shows the shared warnings read-only and keeps its own schedule'
        (D 'MonitorOpenSettings').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))
        Assert-Settings ($mainTabs.SelectedIndex -eq 10) 'Quiet monitoring links back to Settings'

        # Discard.
        Set-Field 'DefaultMinimumSizeMB' '250';Invoke-SettingsButton 'SettingsDiscard'
        Assert-Settings ($script:settingsFields['DefaultMinimumSizeMB'].Box.Text -eq '100' -and (S 'SettingsDirtyText').Visibility -ne 'Visible') 'Discard restores the saved values'

        # Reset: declined changes nothing; confirmed restores defaults and keeps everything else.
        $script:sst.ConfirmAnswer=$false;Invoke-SettingsButton 'SettingsReset'
        Assert-Settings ((([IO.File]::ReadAllText($script:DataPaths.Settings)|ConvertFrom-Json).LargestFiles) -eq 75) 'A declined reset changes nothing'
        $script:sst.ConfirmAnswer=$true;$before=Get-DataFingerprint;Invoke-SettingsButton 'SettingsReset'
        $reset=[IO.File]::ReadAllText($script:DataPaths.Settings)|ConvertFrom-Json
        Assert-Settings ($reset.LargestFiles -eq 50 -and $reset.LowFreeWarningGB -eq 20 -and $script:settingsFields['LargestFiles'].Box.Text -eq '50') 'A confirmed reset restores the defaults'
        Assert-Settings ((Get-DataFingerprint) -eq $before -and -not (Read-QuietSettings $script:DataPaths.History).Enabled) 'Reset keeps history, backups, Keep decisions, audits and monitoring'

        # Open folder.
        Invoke-SettingsButton 'SettingsOpenDataFolder'
        Assert-Settings ($script:sst.Opened -eq $script:DataPaths.DataRoot) 'Open folder opens the active data folder'

        # Keyboard: every field and the enabled actions are reachable with Tab, and focus is visible.
        $first=$script:settingsFields['DefaultMinimumSizeMB'].Box;[void]$first.Focus();$window.UpdateLayout()
        $visited=[Collections.Generic.HashSet[object]]::new();$visited.Add([Windows.Input.Keyboard]::FocusedElement)|Out-Null
        for($i=0;$i -lt 60;$i++){$f=[Windows.Input.Keyboard]::FocusedElement;if($f -is [Windows.UIElement]){[void]$f.MoveFocus((New-Object Windows.Input.TraversalRequest([Windows.Input.FocusNavigationDirection]::Next)))};[void]$visited.Add([Windows.Input.Keyboard]::FocusedElement)}
        $missing=@($script:settingsFields.Values|Where-Object{-not $visited.Contains($_.Box)}|ForEach-Object{$_.Definition.Key})
        Assert-Settings ($missing.Count -eq 0) "Every field is reachable with Tab (missing: $($missing -join ', '))"
        Assert-Settings ($visited.Contains((S 'SettingsReset')) -and $visited.Contains((S 'SettingsOpenDataFolder')) -and $visited.Contains((S 'SettingsOpenMonitoring'))) 'The enabled action buttons are reachable with Tab'
        [void]$script:settingsFields['LowFreeSpaceGB'].Box.Focus();$window.UpdateLayout()
        Assert-Settings ($script:settingsFields['LowFreeSpaceGB'].Box.IsKeyboardFocused -and $script:settingsFields['LowFreeSpaceGB'].Box.BorderThickness.Left -eq 2) 'A focused field shows a visible focus border'
        Save-SettingsShot 'Settings-KeyboardFocus'

        # Migration choice: an earlier folder whose full-scan and monitoring settings disagree.
        # Beside (not inside) the isolated data folder: the import refuses a source inside the data folder.
        $legacy=$script:DataPaths.DataRoot+'-EarlierCopy';[void][IO.Directory]::CreateDirectory((Join-Path $legacy 'History'))
        [IO.File]::WriteAllText((Join-Path $legacy 'Settings.json'),'{"Version":"1.5.1","LowFreeSpaceGB":12,"LargeFileMB":2048}')
        [IO.File]::WriteAllText((Join-Path $legacy 'History\Quiet-Settings.json'),'{"Enabled":false,"IntervalHours":6,"LowFreeGB":15}')
        $script:sst.Picked=$legacy;Invoke-SettingsButton 'SettingsImport'
        Assert-Settings ((S 'SettingsConflictBanner').Visibility -eq 'Visible' -and (S 'SettingsConflictList').Children.Count -eq 1) 'Conflicting earlier values are offered as one clear choice'
        Assert-Settings ($script:settingsFields['LowFreeSpaceGB'].Box.Text -eq '12' -and $script:settingsFields['LargeFileMB'].Box.Text -eq '2048') 'The provisional value and the non-conflicting earlier value are shown as the effective values'
        Save-SettingsShot 'Settings-Choice'
        $choice=@(($script:settingsControls['SettingsConflictList'].Children[0]).Children[1].Children|Where-Object{$_.Tag.Value -eq 15})|Select-Object -First 1
        $choice.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))
        Assert-Settings ((S 'SettingsConflictBanner').Visibility -ne 'Visible' -and (([IO.File]::ReadAllText($script:DataPaths.Settings)|ConvertFrom-Json).LowFreeSpaceGB) -eq 15 -and $script:SharedSettings.LowFreeSpaceGB -eq 15) 'The choice is applied once and the banner closes'
        Assert-Settings ([IO.File]::ReadAllText((Join-Path $legacy 'Settings.json')) -like '*"LowFreeSpaceGB":12*') 'The earlier folder is not changed by the import'

        # Paused retention: an earlier copy whose Settings.json is locked, imported into a data folder with no settings of its
        # own (the earlier preference is unknown). The page explains it, offers Retry, and lets the owner confirm the values.
        [IO.File]::Delete($script:DataPaths.Settings)
        $lockedCopy=$script:DataPaths.DataRoot+'-LockedCopy';[void][IO.Directory]::CreateDirectory((Join-Path $lockedCopy 'History'))
        [IO.File]::WriteAllText((Join-Path $lockedCopy 'Settings.json'),'{"Version":"1.5.1","SnapshotsRetained":0,"ReportsRetainedPerKind":0}')
        $settingsLock=[IO.File]::Open((Join-Path $lockedCopy 'Settings.json'),'Open','Read','None')
        try{
            $script:sst.Picked=$lockedCopy;Invoke-SettingsButton 'SettingsImport'
            Assert-Settings ((S 'SettingsIssueBanner').Visibility -eq 'Visible' -and (S 'SettingsIssueText').Text -like '*removal of old snapshots and report folders is paused*' -and (S 'SettingsRetry').Visibility -eq 'Visible') 'A locked earlier Settings.json shows that pruning is paused and offers Retry'
            Assert-Settings ((S 'SettingsSave').IsEnabled -and (S 'SettingsDirtyText').Text -like '*Save to confirm*') 'While paused, the values shown can be confirmed with Save'
            Save-SettingsShot 'Settings-Paused'
            Invoke-SettingsButton 'SettingsRetry'
            Assert-Settings ((S 'SettingsRetry').Visibility -eq 'Visible' -and (S 'SettingsFeedback').Text -like '*still could not be read*') 'Retry while the file is still locked keeps the pause and says so'
        }finally{$settingsLock.Dispose()}
        Invoke-SettingsButton 'SettingsRetry'
        $recovered=[IO.File]::ReadAllText($script:DataPaths.Settings)|ConvertFrom-Json
        Assert-Settings ($recovered.SnapshotsRetained -eq 0 -and $recovered.ReportsRetainedPerKind -eq 0 -and (S 'SettingsRetry').Visibility -ne 'Visible' -and (S 'SettingsIssueBanner').Visibility -ne 'Visible') 'After unlocking, Retry recovers the earlier keep-everything preference and the pause ends'

        # Resizing and 150% / 200% display scaling: the action bar stays on screen and the page reflows.
        $content=$window.Content
        foreach($scale in @(1.5,2.0)){
            $content.LayoutTransform=New-Object Windows.Media.ScaleTransform($scale,$scale);$window.Width=[math]::Min(2400,1380*$scale/1.25);$window.Height=[math]::Min(1600,900*$scale/1.25);$window.UpdateLayout()
            # What the page itself controls, on any screen: the bar stays docked at the bottom of the page and the content
            # reflows without horizontal scrolling. A window cannot be larger than the screen, so the whole-window check
            # needs a screen that can show a realistic scaled window (at least 540 logical pixels high, i.e. 1080p at 200%).
            $pct=[int]($scale*100);$pageView=$script:settingsTabContent
            $bar=(S 'SettingsSave').TranslatePoint((New-Object Windows.Point(0,0)),$pageView)
            Assert-Settings ($bar.Y -ge 0 -and ($bar.Y+(S 'SettingsSave').ActualHeight) -le ($pageView.ActualHeight+1)) "At $pct% scaling the action bar stays docked at the bottom of the Settings page"
            Assert-Settings ((S 'SettingsScroll').ExtentWidth -le ((S 'SettingsScroll').ViewportWidth+1)) "At $pct% scaling the page reflows without horizontal scrolling"
            if(($window.ActualHeight/$scale) -ge 540){Assert-Settings (Test-InWindow (S 'SettingsSave')) "At $pct% scaling the action bar is visible in the window"}
            else{$script:sst.Notes+="NOTE: whole-window check at $pct% skipped: this screen allows only $([int]($window.ActualHeight/$scale)) logical pixels of height (needs 540).`r`n"}
            Save-SettingsShot ("Settings-Scale-{0}" -f [int]($scale*100))
        }
        $content.LayoutTransform=[Windows.Media.Transform]::Identity;$window.Width=1080;$window.Height=700;$window.UpdateLayout()
        Assert-Settings (Test-InWindow (S 'SettingsSave')) 'At the minimum window size the action bar stays visible'
        Save-SettingsShot 'Settings-MinimumSize'

        [IO.File]::WriteAllText((Join-Path $script:sst.Root 'Result.txt'),"PASS`r`nChecks: $($script:sst.Checks)`r`nData folder: $($script:DataPaths.DataRoot)`r`n$($script:sst.Notes)")
        Write-Host "$($script:sst.Checks) settings page checks passed. Evidence: $($script:sst.Root)";if($script:sst.Notes){Write-Host $script:sst.Notes}
        $window.Tag='PASS';$window.Close()
    }catch{
        [IO.File]::WriteAllText((Join-Path $script:sst.Root 'Result.txt'),"FAIL $($_.Exception.Message)`r`n$($_.ScriptStackTrace)")
        Write-Host "Settings self-test failed: $($_.Exception.Message)";try{Save-SettingsShot 'Settings-Failure'}catch{}
        $window.Tag='FAIL';$window.Close()
    }
})})
