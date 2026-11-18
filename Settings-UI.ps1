# Settings page controller (1.6.6). Dot-sourced by C-Drive-Space-Analyzer-UI.ps1 after the other page controllers.
# One authoritative model (Modules\AppData.psm1): fields are generated from its definitions, validated with its rules and
# saved atomically to the per-user data folder. Saving or resetting writes only Settings.json: it never starts a cleanup,
# never changes monitoring, and never touches history, backups or Keep decisions.
$script:settingsControls=@{};$script:settingsFields=[ordered]@{};$script:settingsSaved=$null;$script:settingsLoading=$false;$script:settingsHold=$false
$settingsXml=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Views\Settings.xaml'))
$settingsView=[Windows.Markup.XamlReader]::Parse($settingsXml)
$settingsTab=New-Object Windows.Controls.TabItem;$settingsTab.Content=$settingsView;[void]$mainTabs.Items.Add($settingsTab)
$script:settingsTabIndex=$mainTabs.Items.Count-1
if($script:settingsTabIndex -ne 10){throw "Settings page expected at tab 10, found $script:settingsTabIndex."}
foreach($node in ([xml]$settingsXml).SelectNodes('//*[@Name]')){$script:settingsControls[$node.Name]=$settingsView.FindName($node.Name);if(-not $script:settingsControls[$node.Name]){throw "Missing settings control: $($node.Name)"}}
function S([string]$Name){if(-not $script:settingsControls.ContainsKey($Name)){throw "Unknown settings control: $Name"};return $script:settingsControls[$Name]}

# Test seams (the self-test replaces these so it never opens real dialogs or Explorer).
$script:settingsConfirm={param($title,$message) [Windows.MessageBox]::Show($message,$title,'YesNo','Question') -eq 'Yes'}
$script:settingsOpenFolder={param($path) Start-Process explorer.exe $path}
$script:settingsPickFolder={param($description) Add-Type -AssemblyName System.Windows.Forms;$d=New-Object Windows.Forms.FolderBrowserDialog;$d.Description=$description;$d.ShowNewFolderButton=$false;if($d.ShowDialog() -eq 'OK'){return $d.SelectedPath};return $null}

function Format-SettingValue($Value){if($null -eq $Value){return ''};return [Convert]::ToString($Value,[Globalization.CultureInfo]::InvariantCulture)}

function New-SettingsFieldRow($Definition){
    # One labelled field: label and help on the left, value and unit, then the field's own error line.
    $grid=New-Object Windows.Controls.Grid;$grid.Margin='0,8,0,0'
    foreach($w in @('*','Auto')){$c=New-Object Windows.Controls.ColumnDefinition;$c.Width=[Windows.GridLength]$(if($w -eq '*'){New-Object Windows.GridLength(1,'Star')}else{[Windows.GridLength]::Auto});[void]$grid.ColumnDefinitions.Add($c)}
    foreach($i in 1..2){[void]$grid.RowDefinitions.Add((New-Object Windows.Controls.RowDefinition))}
    $text=New-Object Windows.Controls.StackPanel;$text.Margin='0,0,16,0'
    $label=New-Object Windows.Controls.TextBlock;$label.Text=$Definition.Label;$label.FontWeight='SemiBold';$label.TextWrapping='Wrap'
    $help=New-Object Windows.Controls.TextBlock;$help.Text=$Definition.Help;$help.Foreground='#627188';$help.TextWrapping='Wrap';$help.FontSize=12
    [void]$text.Children.Add($label);[void]$text.Children.Add($help)
    $valuePanel=New-Object Windows.Controls.StackPanel;$valuePanel.Orientation='Horizontal';$valuePanel.VerticalAlignment='Top'
    $box=New-Object Windows.Controls.TextBox;$box.Width=110;$box.Name='Setting_'+$Definition.Key
    [Windows.Automation.AutomationProperties]::SetName($box,"$($Definition.Label) ($($Definition.Unit))");[Windows.Automation.AutomationProperties]::SetHelpText($box,$Definition.Help)
    $unit=New-Object Windows.Controls.TextBlock;$unit.Text=$Definition.Unit;$unit.Margin='8,0,0,0';$unit.VerticalAlignment='Center';$unit.MinWidth=60
    [void]$valuePanel.Children.Add($box);[void]$valuePanel.Children.Add($unit)
    $errorText=New-Object Windows.Controls.TextBlock;$errorText.Foreground='#B42318';$errorText.TextWrapping='Wrap';$errorText.Visibility='Collapsed';$errorText.Margin='0,4,0,0';$errorText.FontSize=12
    [Windows.Controls.Grid]::SetColumn($text,0);[Windows.Controls.Grid]::SetColumn($valuePanel,1);# The error spans both columns, right-aligned under the value, so a long message never shifts the value box.
    $errorText.HorizontalAlignment='Right';$errorText.TextAlignment='Right';[Windows.Controls.Grid]::SetRow($errorText,1);[Windows.Controls.Grid]::SetColumn($errorText,0);[Windows.Controls.Grid]::SetColumnSpan($errorText,2)
    [void]$grid.Children.Add($text);[void]$grid.Children.Add($valuePanel);[void]$grid.Children.Add($errorText)
    # Screen readers announce a field's error when it appears or changes (live region, .NET 4.7.1+).
    try{[Windows.Automation.AutomationProperties]::SetLiveSetting($errorText,[Windows.Automation.AutomationLiveSetting]::Assertive)}catch{}
    $box.Add_TextChanged({if(-not $script:settingsLoading){(S 'SettingsFeedback').Text='';Update-SettingsState}})
    $script:settingsFields[$Definition.Key]=[pscustomobject]@{Definition=$Definition;Box=$box;Error=$errorText}
    return $grid
}
foreach($definition in (Get-CdsaSettingDefinitions)){
    $panel=switch($definition.Group){'Scan'{'ScanFields'}'Warnings'{'WarningFields'}default{'RetentionFields'}}
    [void](S $panel).Children.Add((New-SettingsFieldRow $definition))
}

function Get-SettingsFormValues {$v=[ordered]@{};foreach($f in $script:settingsFields.Values){$v[$f.Definition.Key]=$f.Box.Text};return $v}
function Test-SettingsDirty {
    foreach($f in $script:settingsFields.Values){
        $r=ConvertTo-CdsaSettingValue $f.Definition $f.Box.Text
        if(-not $r.Ok -or [double]$r.Value -ne [double]$script:settingsSaved.($f.Definition.Key)){return $true}
    }
    return $false
}
function Update-SettingsState {
    # Field errors beside each field, Save only when valid and changed, and the unsaved-changes indicator.
    $check=Test-CdsaSettings (Get-SettingsFormValues)
    foreach($f in $script:settingsFields.Values){
        $err=@($check.Errors|Where-Object Key -eq $f.Definition.Key)|Select-Object -First 1
        if($err){$changed=($f.Error.Text -ne $err.Message);$f.Error.Text=$err.Message;$f.Error.Visibility='Visible';$f.Box.BorderBrush='#B42318';[Windows.Automation.AutomationProperties]::SetHelpText($f.Box,$err.Message)
            if($changed){try{$peer=[Windows.Automation.Peers.UIElementAutomationPeer]::CreatePeerForElement($f.Error);if($peer){$peer.RaiseAutomationEvent([Windows.Automation.Peers.AutomationEvents]::LiveRegionChanged)}}catch{}}
        }else{[Windows.Automation.AutomationProperties]::SetHelpText($f.Box,$f.Definition.Help);$f.Error.Text='';$f.Error.Visibility='Collapsed';$f.Box.ClearValue([Windows.Controls.Control]::BorderBrushProperty)}
    }
    $dirty=Test-SettingsDirty
    (S 'SettingsDirtyText').Visibility=$(if($dirty){'Visible'}else{'Collapsed'})
    if($dirty -and -not $check.Valid){(S 'SettingsDirtyText').Text="Unsaved changes - fix $(@($check.Errors).Count) field(s) to save"}else{(S 'SettingsDirtyText').Text='Unsaved changes'}
    # While retention is paused, saving the shown values (even unchanged) is the owner's explicit decision to resume it.
    if($script:settingsHold -and -not $dirty){(S 'SettingsDirtyText').Visibility='Visible';(S 'SettingsDirtyText').Text='Retention is paused - Save to confirm the limits shown'}
    (S 'SettingsSave').IsEnabled=(($dirty -or $script:settingsHold) -and $check.Valid);(S 'SettingsDiscard').IsEnabled=$dirty
    return $check
}
function Set-SettingsFeedback([string]$Text,[string]$Kind='Success'){(S 'SettingsFeedback').Text=$Text;(S 'SettingsFeedback').Foreground=$(if($Kind -eq 'Success'){'#18864B'}else{'#B42318'})}

function Update-SettingsMigrationView {
    $status=Get-CdsaMigrationStatus
    (S 'SettingsDataFolder').Text=$script:DataPaths.DataRoot;(S 'SettingsMigrationStatus').Text=$status.Summary
    $list=S 'SettingsConflictList';$list.Children.Clear()
    foreach($conflict in @($status.Pending)){
        $row=New-Object Windows.Controls.StackPanel;$row.Margin='0,0,0,10'
        $describe=@($conflict.Options|ForEach-Object{"$($_.Origin): $(Format-SettingValue $_.Value) $($conflict.Unit)"}) -join '; '
        $t=New-Object Windows.Controls.TextBlock;$t.TextWrapping='Wrap';$t.Foreground='#6B4400';$t.Text="$($conflict.Label) - $describe. In use now: $(Format-SettingValue $conflict.Provisional) $($conflict.Unit)."
        $buttons=New-Object Windows.Controls.WrapPanel;$buttons.Margin='0,6,0,0'
        foreach($option in @($conflict.Options)){
            $b=New-Object Windows.Controls.Button;$b.Content="Keep $(Format-SettingValue $option.Value) $($conflict.Unit) ($($option.Origin))";$b.Margin='0,0,8,0'
            $b.Style=$window.FindResource('SecondaryButton');$b.Tag=[pscustomobject]@{Key=$conflict.Key;Value=$option.Value}
            $b.Add_Click({param($sender,$e) Resolve-SettingsChoice $sender.Tag.Key $sender.Tag.Value})
            [void]$buttons.Children.Add($b)
        }
        [void]$row.Children.Add($t);[void]$row.Children.Add($buttons);[void]$list.Children.Add($row)
    }
    (S 'SettingsConflictBanner').Visibility=$(if(@($status.Pending).Count){'Visible'}else{'Collapsed'})
}
function Load-SettingsPage {
    # Shows the effective values (including migrated custom values) from the one settings file.
    $state=Read-CdsaSettings $script:DataPaths.Settings;$script:settingsSaved=$state.Values
    $script:settingsLoading=$true
    try{foreach($f in $script:settingsFields.Values){$f.Box.Text=Format-SettingValue $state.Values.($f.Definition.Key)}}finally{$script:settingsLoading=$false}
    $issues=@($state.Issues);if($script:DataPaths.PSObject.Properties['MigrationError'] -and $script:DataPaths.MigrationError){$issues=@($script:DataPaths.MigrationError)+$issues}
    $hold=(Get-CdsaMigrationStatus).Hold;$script:settingsHold=[bool]$hold
    if($hold){$advice=if($hold.State -eq 'Unreadable'){'Close the program using the file and choose Retry'}elseif($hold.State -eq 'Malformed'){'Repair or replace that file and choose Retry'}else{'Choose Retry'}
        $issues=@("Automatic removal of old snapshots and report folders is paused. $($hold.Reason) Until your earlier retention settings are read, nothing imported is removed. $advice, or save the values shown to use them.")+$issues}
    (S 'SettingsRetry').Visibility=$(if($hold){'Visible'}else{'Collapsed'})
    (S 'SettingsIssueText').Text=($issues -join "`n");(S 'SettingsIssueBanner').Visibility=$(if($issues.Count){'Visible'}else{'Collapsed'})
    Update-SettingsMigrationView
    [void](Update-SettingsState)
}
function Publish-SharedSettings {
    # Everything that reads the shared values picks up the saved ones: drive cards, Today, the monitoring page and the
    # next scan's defaults (only while no operation is running, so a running scan is never changed).
    $script:SharedSettings=Get-AnalyzerSettings
    Update-DriveCards
    try{Load-MonitorSettings;Update-Today}catch{}
    if(Get-Command Update-TodayScanDefaults -ErrorAction SilentlyContinue){Update-TodayScanDefaults}
    if(-not (Test-AnyOperationActive)){
        (C 'MinSizeText').Text=[string]$script:SharedSettings.DefaultMinimumSizeMB
        $depthIndex=[int]$script:SharedSettings.DefaultScanDepth-1;if($depthIndex -ge 0 -and $depthIndex -lt (C 'DepthCombo').Items.Count){(C 'DepthCombo').SelectedIndex=$depthIndex}
    }
}
function Save-SettingsPage {
    $check=Update-SettingsState
    if(-not $check.Valid){Set-SettingsFeedback 'Fix the highlighted fields before saving.' 'Error';return $false}
    # The owner's Save states the retention policy, so it also ends a migration retention hold (pruning resumes).
    try{[void](Save-CdsaSettings (Get-SettingsFormValues) $script:DataPaths.Settings $script:AppVersion -ReleaseRetentionHold)}catch{Set-SettingsFeedback "Not saved: $($_.Exception.Message)" 'Error';return $false}
    Publish-SharedSettings;Load-SettingsPage
    Set-SettingsFeedback "Saved $(Get-Date -Format 't'). Scans, Today, monitoring and the drive cards now use these values."
    return $true
}
function Reset-SettingsPage {
    $message="Reset all settings on this page to their defaults?`n`nYour history, registry backups, Keep decisions, audits and Quiet monitoring (schedule, watched locations, on or off) are not changed."
    if($script:settingsHold){$message+="`n`nRemoval of old snapshots and report folders stays paused until you choose Save changes or Retry."}
    if(-not (& $script:settingsConfirm 'Reset defaults' $message)){Set-SettingsFeedback 'Reset cancelled. Nothing was changed.' 'Success';return $false}
    try{[void](Save-CdsaSettings (New-CdsaDefaultSettings) $script:DataPaths.Settings $script:AppVersion)}catch{Set-SettingsFeedback "Not reset: $($_.Exception.Message)" 'Error';return $false}
    Publish-SharedSettings;Load-SettingsPage
    Set-SettingsFeedback 'Defaults restored. History, backups, Keep decisions and monitoring were not changed.'
    return $true
}
function Resolve-SettingsChoice([string]$Key,$Value){
    if(Test-SettingsDirty){Set-SettingsFeedback 'Save or discard your unsaved changes first.' 'Error';return}
    try{$note=Resolve-CdsaSettingConflict -Key $Key -Value $Value -AppVersion $script:AppVersion}catch{Set-SettingsFeedback $_.Exception.Message 'Error';return}
    $definition=@(Get-CdsaSettingDefinitions|Where-Object Key -eq $Key)|Select-Object -First 1
    Publish-SharedSettings;Load-SettingsPage;Set-SettingsFeedback ("Kept $(Format-SettingValue $Value) $($definition.Unit) for $($definition.Label.ToLowerInvariant())."+$(if($note){' '+$note}else{''}))
}
function Import-SettingsFromFolder {
    if(Test-AnyOperationActive){Set-SettingsFeedback 'Wait for the running operation to finish before importing.' 'Error';return}
    if(Test-SettingsDirty){Set-SettingsFeedback 'Save or discard your unsaved changes first.' 'Error';return}
    $source=& $script:settingsPickFolder 'Choose the folder of an earlier copy of C Drive Space Analyzer (the folder that contains its History folder).'
    if(-not $source){return}
    if(-not ([IO.Directory]::Exists((Join-Path $source 'History')) -or [IO.File]::Exists((Join-Path $source 'Settings.json')))){Set-SettingsFeedback 'That folder has no History folder or Settings.json from this app. Nothing was imported.' 'Error';return}
    if(-not (& $script:settingsConfirm 'Import earlier data' "Copy settings, history, Keep decisions, registry backups and audits from:`n$source`n`nNothing in that folder is changed. Files already in your data folder are kept as they are; differing settings are offered as a choice.")){return}
    try{[void](Invoke-CdsaMigration -SourceRoot $source -AppVersion $script:AppVersion)}catch{Set-SettingsFeedback "Import failed: $($_.Exception.Message)" 'Error';return}
    Publish-SharedSettings;Load-SettingsPage;Set-SettingsFeedback 'Import finished. See Migration for what was copied.'
}
function Retry-SettingsMigration {
    # Reads the earlier Settings.json again (after the program that held it was closed). Same steps as the start-up retry.
    if(Test-AnyOperationActive){Set-SettingsFeedback 'Wait for the running operation to finish before retrying.' 'Error';return}
    if(Test-SettingsDirty){Set-SettingsFeedback 'Save or discard your unsaved changes first.' 'Error';return}
    $hold=(Get-CdsaMigrationStatus).Hold;if(-not $hold){return}
    if(-not $hold.Source -or -not [IO.File]::Exists((Join-Path $hold.Source 'Settings.json'))){Set-SettingsFeedback 'The earlier Settings.json is no longer there, so the earlier limits cannot be recovered. Nothing was removed. Save the values shown (or your own) to decide them yourself.' 'Error';return}
    try{[void](Invoke-CdsaMigration -SourceRoot ([string]$hold.Source) -AppVersion $script:AppVersion -SettingsRetry)}catch{Set-SettingsFeedback "Retry failed: $($_.Exception.Message)" 'Error';return}
    Publish-SharedSettings;Load-SettingsPage
    if((Get-CdsaMigrationStatus).Hold){Set-SettingsFeedback 'The earlier settings still could not be read. Nothing was removed; try again after closing the program that uses the file (or repairing it).' 'Error'}else{Set-SettingsFeedback 'Earlier settings recovered. Retention now follows them.'}
}
function Show-SettingsPage {if(-not (Test-SettingsDirty)){Load-SettingsPage};Show-Page $script:settingsTabIndex 'Settings'}
function Show-PendingSettingsChoice {
    # One clear prompt at start while migrated settings still need the owner's choice; the choice itself is on the page.
    if((Get-CdsaMigrationStatus).Hold){[void][Windows.MessageBox]::Show('Your earlier settings file could not be read, so automatic removal of old snapshots and reports is paused and nothing imported is lost. Close the program that uses the file and choose Retry on the Settings page, or save the values shown there.','Earlier settings not read yet','OK','Warning');Show-SettingsPage;return}
    if($script:DataPaths.MigrationError){[void][Windows.MessageBox]::Show($script:DataPaths.MigrationError,'Earlier data not copied yet','OK','Warning');Show-SettingsPage;return}
    if(@((Get-CdsaMigrationStatus).Pending).Count){
        [void][Windows.MessageBox]::Show('Your earlier full-scan and monitoring settings used different values for the same warning. Both were kept. Choose which to use on the Settings page.','Settings need your choice','OK','Information')
        Show-SettingsPage
    }
}

(C 'NavSettings').Add_Click({Show-SettingsPage})
(S 'SettingsSave').Add_Click({[void](Save-SettingsPage)})
(S 'SettingsDiscard').Add_Click({Load-SettingsPage;Set-SettingsFeedback 'Changes discarded.'})
(S 'SettingsReset').Add_Click({[void](Reset-SettingsPage)})
(S 'SettingsOpenDataFolder').Add_Click({& $script:settingsOpenFolder $script:DataPaths.DataRoot})
(S 'SettingsOpenMonitoring').Add_Click({Load-MonitorSettings;Show-Page 8 'Quiet monitoring'})
(S 'SettingsImport').Add_Click({Import-SettingsFromFolder})
(S 'SettingsRetry').Add_Click({Retry-SettingsMigration})
(D 'MonitorOpenSettings').Add_Click({Show-SettingsPage})
function Confirm-CloseWithUnsavedSettings {
    # Called first by the window's Closing handler (before any running work is stopped), so answering No keeps everything running.
    if($script:IsSelfTest -or -not (Test-SettingsDirty)){return $true}
    return ([Windows.MessageBox]::Show('You have unsaved settings changes. Close without saving them?','C Drive Space Analyzer','YesNo','Question') -eq 'Yes')
}
Load-SettingsPage
Publish-SharedSettings
