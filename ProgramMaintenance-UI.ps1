# Loaded by the WPF host. The background worker owns inventory and filesystem traversal.
Import-Module (Join-Path $PSScriptRoot 'Modules\ProgramReview.psm1') -Force
foreach($viewName in @('Programs','Leftovers')){
    $viewPath=Join-Path $PSScriptRoot "Views\$viewName.xaml"
    $view=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText($viewPath))
    $tab=New-Object Windows.Controls.TabItem;$tab.Content=$view
    [void]$mainTabs.Items.Add($tab)
    foreach($node in ([xml][IO.File]::ReadAllText($viewPath)).SelectNodes('//*[@Name]')){
        $control=$view.FindName($node.Name)
        if(-not $control){throw "Missing maintenance control: $($node.Name)"}
        $script:maintenanceControls[$node.Name]=$control
    }
}
function M([string]$Name){if(-not $script:maintenanceControls.ContainsKey($Name)){throw "Unknown maintenance control: $Name"};return $script:maintenanceControls[$Name]}
$script:programs=@();$script:candidates=@();$script:maintenanceProcess=$null;$script:maintenanceMode='';$script:maintenanceFolder='';$script:maintenanceStarted=$null;$script:pendingProgram=$null;$script:uninstallFreeBefore=$null
$script:programSort='Name';$script:programSortDescending=$false
function Update-ProgramsTable {
    (M 'ProgramsGrid').ItemsSource=@(Get-ProgramTableRows -Programs $script:programs -Query (M 'ProgramSearch').Text -SortBy $script:programSort -Descending $script:programSortDescending -RecommendationsOnly:([bool](M 'RecommendationsOnly').IsChecked))
}
function Set-ProgramsColumnSort($Column){
    $key=$Column.SortMemberPath
    if($script:programSort -eq $key){$script:programSortDescending=-not $script:programSortDescending}else{$script:programSort=$key;$script:programSortDescending=$false}
    foreach($col in (M 'ProgramsGrid').Columns){$col.SortDirection=$null}
    $Column.SortDirection=if($script:programSortDescending){[ComponentModel.ListSortDirection]::Descending}else{[ComponentModel.ListSortDirection]::Ascending}
    Update-ProgramsTable
}

function Set-MaintenanceStatus([string]$Message,[int]$Percent=-1){
    (M 'ProgramsStatus').Text=$Message;(M 'LeftoversStatus').Text=$Message;$footer.Text=$Message
    if($Percent -ge 0){(M 'ProgramsProgress').Value=$Percent;(M 'LeftoversProgress').Value=$Percent}
    if($script:activity.Active -and $script:activity.Kind -eq 'Maintenance'){Update-Activity $Message $Percent}
}
function Update-MaintenanceActions {
    $busy=($script:maintenanceProcess -and -not $script:maintenanceProcess.HasExited) -or ($script:scanProcess -and -not $script:scanProcess.HasExited)
    if($busy){return}
    (M 'UninstallProgram').IsEnabled=($null -ne (M 'ProgramsGrid').SelectedItem)
    (M 'OpenProgramFolder').IsEnabled=($null -ne (M 'ProgramsGrid').SelectedItem)
    (M 'ViewAppStorage').IsEnabled=($null -ne (M 'ProgramsGrid').SelectedItem)
    foreach($name in @('SelectRecycleFiles','ClearRecycleFiles','ReviewRecycleFiles')){(M $name).IsEnabled=(@($script:candidates|Where-Object CanSelect).Count -gt 0)}
    (M 'OpenLeftoverFolder').IsEnabled=($null -ne (M 'LeftoversGrid').SelectedItem)
}
function Set-MaintenanceBusy([bool]$Active,[bool]$Cancellable=$true){
    Set-ScanningState $Active
    # Base scan has its own Cancel; maintenance provides its Cancel on both new pages.
    (C 'CancelScan').IsEnabled=$false
    (M 'CancelPrograms').IsEnabled=($Active -and $Cancellable)
    (M 'CancelLeftovers').IsEnabled=($Active -and $Cancellable)
    if($Active){Start-Activity 'Maintenance' $(if($script:maintenanceMode -eq 'Uninstall'){'Vendor uninstall in progress'}elseif($script:maintenanceMode -eq 'Recycle'){'Processing reviewed cleanup'}elseif($script:maintenanceMode -eq 'Updates'){'Checking available updates'}else{'Scanning programs and leftovers'}) 'Starting background work...' $Cancellable}
    if(-not $Active){Update-MaintenanceActions}
}
function Show-MaintenanceReview([string]$Title,[string]$Details,[switch]$ReadOnly){
    $dialog=New-Object Windows.Window
    $dialog.Title=$Title;$dialog.Owner=$window;$dialog.Width=850;$dialog.Height=560;$dialog.WindowStartupLocation='CenterOwner';$dialog.Background='#F3F6FA'
    $grid=New-Object Windows.Controls.Grid;$grid.Margin='20'
    $r=New-Object Windows.Controls.RowDefinition;$r.Height='*';[void]$grid.RowDefinitions.Add($r)
    $r=New-Object Windows.Controls.RowDefinition;$r.Height='Auto';[void]$grid.RowDefinitions.Add($r)
    $text=New-Object Windows.Controls.TextBox;$text.Text=$Details;$text.IsReadOnly=$true;$text.TextWrapping='Wrap';$text.VerticalScrollBarVisibility='Auto'
    [void]$grid.Children.Add($text)
    $buttons=New-Object Windows.Controls.StackPanel;$buttons.Orientation='Horizontal';$buttons.HorizontalAlignment='Right';$buttons.Margin='0,14,0,0';[Windows.Controls.Grid]::SetRow($buttons,1)
    $cancel=New-Object Windows.Controls.Button;$cancel.Content='Cancel';$cancel.Padding='18,10';$cancel.Margin='0,0,10,0';$cancel.IsCancel=$true
    $accept=New-Object Windows.Controls.Button;$accept.Content='Confirm action';$accept.Padding='18,10';$accept.Style=$window.FindResource('PrimaryButton')
    if($ReadOnly){$cancel.Visibility='Collapsed';$accept.Content='Close'}
    $accept.Add_Click({$dialog.DialogResult=$true}.GetNewClosure());$cancel.Add_Click({$dialog.DialogResult=$false}.GetNewClosure())
    [void]$buttons.Children.Add($cancel);[void]$buttons.Children.Add($accept);[void]$grid.Children.Add($buttons);$dialog.Content=$grid
    if($MaintenanceSelfTest){$dialog.Add_ContentRendered({$dialog.DialogResult=$false}.GetNewClosure())}
    return ($dialog.ShowDialog() -eq $true)
}
function Start-MaintenanceJob([string]$Request='',[string]$Operation='Inventory'){
    if(($script:maintenanceProcess -and -not $script:maintenanceProcess.HasExited) -or ($script:scanProcess -and -not $script:scanProcess.HasExited) -or ($script:companionProcess -and -not $script:companionProcess.HasExited)){return}
    try{
        $script:maintenanceMode=if($Request){'Recycle'}else{$Operation}
        $script:maintenanceFolder=Join-Path $PSScriptRoot ('Reports\Maintenance-'+(Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
        [void][IO.Directory]::CreateDirectory($script:maintenanceFolder)
        $worker=Join-Path $PSScriptRoot 'Maintenance-Worker.ps1'
        $arguments="-NoProfile -ExecutionPolicy Bypass -STA -File `"$worker`" -OutputDirectory `"$script:maintenanceFolder`""
        if($Operation -eq 'Updates'){$arguments+=' -UpdateCheck'}
        if($Request){$arguments+=" -RecycleRequest `"$Request`""}else{
            $queryPath=Join-Path $script:maintenanceFolder 'Query.json'
            [pscustomobject]@{FormerProgramName=(M 'FormerProgramName').Text}|ConvertTo-Json|Set-Content -LiteralPath $queryPath -Encoding UTF8
            $arguments+=" -QueryFile `"$queryPath`""
        }
        $script:maintenanceProcess=Start-Process powershell.exe -ArgumentList $arguments -WindowStyle Hidden -RedirectStandardOutput (Join-Path $script:maintenanceFolder 'Output.txt') -RedirectStandardError (Join-Path $script:maintenanceFolder 'Error.txt') -PassThru
        [void]$script:maintenanceProcess.Handle # Retain exit-code access after a short-lived worker exits (Windows PowerShell 5.1).
        $script:maintenanceStarted=Get-Date;Set-MaintenanceBusy $true ($script:maintenanceMode -eq 'Inventory');Set-MaintenanceStatus 'Starting maintenance worker...' 0
        $maintenanceTimer.Start()
    }catch{Write-UiError $_.Exception.ToString();Set-MaintenanceBusy $false;Complete-Activity $_.Exception.Message 'Failed';[Windows.MessageBox]::Show($_.Exception.Message,'Unable to start maintenance')}
}
function Load-MaintenanceResults([string]$Folder){
    $data=Get-Content -Raw -LiteralPath (Join-Path $Folder 'Maintenance-Results.json')|ConvertFrom-Json
    $script:programs=@($data.Programs);$script:candidates=@($data.Candidates)
    Update-ProgramsTable;(M 'LeftoversGrid').ItemsSource=$script:candidates
    $script:reportFolder=$Folder;Refresh-Reports
    Set-MaintenanceStatus ("$($script:programs.Count) programs; $($script:candidates.Count) review candidates. "+($data.InventoryWarnings -join ' ')+ ' '+$data.Limits) 100
    Update-DriveCards
    if($script:pendingProgram){
        $stillRegistered=-not(Test-RecordedRegistrationAbsent $script:pendingProgram $script:programs)
        $verificationWarnings=@($data.InventoryWarnings|Where-Object{$_ -notlike 'Microsoft Store*' -or $script:pendingProgram.Kind -eq 'Store'})
        $verified=(-not $stillRegistered -and $verificationWarnings.Count -eq 0)
        $freeAfter=([IO.DriveInfo]'C:\').AvailableFreeSpace
        Write-MaintenanceAudit (Join-Path $PSScriptRoot 'History') ([pscustomobject]@{When=[datetime]::UtcNow.ToString('o');Action='Uninstall verification';ProgramId=$script:pendingProgram.Id;RegistrationAbsent=$verified;FreeBefore=$script:uninstallFreeBefore;FreeAfter=$freeAfter})
        $status=if($verified){'Program registration is absent. Review the leftover results for retained data.'}else{'Removal remains unverified. Complete the vendor/Windows wizard and refresh; see inventory warnings if present.'}
        Set-MaintenanceStatus $status 100
        $script:pendingProgram=$null;$script:uninstallFreeBefore=$null
    }
    Update-MaintenanceActions
}
$maintenanceTimer=New-Object Windows.Threading.DispatcherTimer;$maintenanceTimer.Interval=[TimeSpan]::FromMilliseconds(800)
$maintenanceTimer.Add_Tick({
    try{
        if(-not $script:maintenanceProcess){return};$process=$script:maintenanceProcess;$process.Refresh()
        if(-not $process.HasExited){
            $elapsed=(Get-Date)-$script:maintenanceStarted
            if($script:maintenanceMode -ne 'Uninstall'){
                $statusPath=Join-Path $script:maintenanceFolder 'Status.json'
                if(Test-Path -LiteralPath $statusPath){try{$status=Get-Content -Raw -LiteralPath $statusPath|ConvertFrom-Json;Set-MaintenanceStatus ("$($status.Message) | Elapsed $($elapsed.ToString('hh\:mm\:ss'))") ([int]$status.Percent);Update-Activity $status.Message ([int]$status.Percent) $status.Updated}catch{}}
            }else{Set-MaintenanceStatus "Vendor uninstall is running ($($elapsed.ToString('hh\:mm\:ss'))). Finish or cancel in its own window."}
            return
        }
        $maintenanceTimer.Stop();$process.WaitForExit();$code=$process.ExitCode
        if($null -eq $code){throw 'The background process ended without an exit code; refresh and try again.'}
        if($script:maintenanceMode -eq 'Uninstall'){
            Write-MaintenanceAudit (Join-Path $PSScriptRoot 'History') ([pscustomobject]@{When=[datetime]::UtcNow.ToString('o');Action='Vendor process exited';ProgramId=$script:pendingProgram.Id;ExitCode=$code;Note='Registry/package refresh, not process exit, verifies disappearance.'})
            $script:maintenanceProcess=$null;Set-MaintenanceBusy $false
            if($code -eq 0 -or $code -eq 3010){Set-MaintenanceStatus 'Uninstaller exited. Refreshing registrations and looking for leftovers...';Start-MaintenanceJob}
            else{Set-MaintenanceStatus "Uninstaller returned $code. Removal is unverified; refresh after completing the vendor workflow.";Complete-Activity (M 'ProgramsStatus').Text 'Failed'}
            return
        }
        if($code -ne 0){$errorPath=Join-Path $script:maintenanceFolder 'Failure.txt';$details=if(Test-Path -LiteralPath $errorPath){[string](Get-Content -Raw -LiteralPath $errorPath)}else{"Maintenance worker exited with code $code."};throw $details}
        if($script:maintenanceMode -eq 'Updates'){
            $text=[string](Get-Content -Raw -LiteralPath (Join-Path $script:maintenanceFolder 'Available-Updates.txt'))
            [void](Show-MaintenanceReview 'Read-only Windows Package Manager update report' $text -ReadOnly)
            Set-MaintenanceStatus 'Update check complete. No application was installed, upgraded, or uninstalled.' 100
            $script:reportFolder=$script:maintenanceFolder;Refresh-Reports
        }elseif($script:maintenanceMode -eq 'Recycle'){
            $results=@(Get-Content -Raw -LiteralPath (Join-Path $script:maintenanceFolder 'Recycle-Results.json')|ConvertFrom-Json)
            $success=@($results|Where-Object Success).Count
            Set-MaintenanceStatus "Completed $success selected action(s); $($results.Count-$success) skipped/failed. Registry removals have backups. Recycled files/folders still occupy disk space." 100
            $gone=@{};foreach($r in $results){if($r.Success){$gone[$r.Path]=$true}}
            $script:candidates=@($script:candidates|Where-Object{-not $gone.ContainsKey($_.Path)});(M 'LeftoversGrid').ItemsSource=$script:candidates
            if($success -ne $results.Count){[Windows.MessageBox]::Show(($results|Where-Object{-not $_.Success}|ForEach-Object{"$($_.Path): $($_.Message)"}|Out-String),'Skipped files')}
        }else{Load-MaintenanceResults $script:maintenanceFolder}
        $script:maintenanceProcess=$null;Set-MaintenanceBusy $false;Complete-Activity (M 'ProgramsStatus').Text
        if($MaintenanceSelfTest){
            Show-Page 5 'Installed Programs';(M 'ProgramSearch').Text='NoSuchProgram-UI-Test'
            if(@((M 'ProgramsGrid').ItemsSource).Count -ne 0){throw 'Program search did not filter unmatched names.'}
            (M 'ProgramSearch').Text=''
            if($script:programs.Count -and @((M 'ProgramsGrid').ItemsSource).Count -ne $script:programs.Count){throw 'Clearing program search did not restore rows.'}
            foreach($column in (M 'ProgramsGrid').Columns){Set-ProgramsColumnSort $column;Set-ProgramsColumnSort $column;if(@((M 'ProgramsGrid').ItemsSource).Count -ne $script:programs.Count){throw 'Sorting lost program rows.'}}
            Show-Page 6 'Temp Files and Leftovers'
            (M 'SelectRecycleFiles').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))
            if(@($script:candidates|Where-Object{$_.Selected -and $_.RequiresExplicitSelection}).Count){throw 'Bulk selection must not silently include retained folders or registry keys.'}
            (M 'ClearRecycleFiles').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))
            if(Show-MaintenanceReview 'Self-test: cancelled preview' 'This test cancels without uninstalling or removing anything.'){throw 'Review cancellation unexpectedly confirmed an action.'}
            $window.Tag='PASS';$window.Close()
        }
    }catch{
        $maintenanceTimer.Stop();Set-MaintenanceBusy $false;Write-UiError ($_.Exception.ToString()+$_.ScriptStackTrace);Set-MaintenanceStatus ('Maintenance failed: '+$_.Exception.Message)
        Complete-Activity $_.Exception.Message 'Failed'
        if($MaintenanceSelfTest){$window.Tag='FAIL';$window.Close()}else{[Windows.MessageBox]::Show($_.Exception.Message,'Maintenance error')}
    }
})
foreach($name in @('RefreshPrograms','ScanLeftovers')){(M $name).Add_Click({Start-MaintenanceJob})}
(C 'NavPrograms').Add_Click({Show-Page 5 'Installed Programs'})
(C 'NavLeftovers').Add_Click({Show-Page 6 'Temp Files and Leftovers'})
(M 'ProgramsGrid').Add_SelectionChanged({Update-MaintenanceActions})
(M 'LeftoversGrid').Add_SelectionChanged({Update-MaintenanceActions})
(M 'ProgramSearch').Add_TextChanged({Update-ProgramsTable})
(M 'RecommendationsOnly').Add_Click({Update-ProgramsTable})
(M 'ProgramsGrid').Add_Sorting({param($sender,$e)
    try{$e.Handled=$true;Set-ProgramsColumnSort $e.Column
    }catch{Write-UiError $_.Exception.ToString();[Windows.MessageBox]::Show($_.Exception.Message,'Unable to sort programs')}
})
(M 'UninstallProgram').Add_Click({
    try{
        $p=(M 'ProgramsGrid').SelectedItem;if(-not $p){return};$plan=Get-UninstallPlan $p
        $details="Program: $($p.Name)`nPublisher: $($p.Publisher)`nVersion: $($p.Version)`nInstallation: $($p.InstallLocation)`nRegistered size: $($p.ReportedSize)`n`nMethod: $($plan.Method)`nAction: $($plan.Command)`n`n$($plan.Reason)`n`nThe vendor controls program/data removal. After it exits, registrations and leftovers are rescanned. A missing registration does not prove that all files are gone. Close the program and save your work first."
        if(-not(Show-MaintenanceReview 'Review program uninstall' $details)){return}
        $script:uninstallFreeBefore=([IO.DriveInfo]'C:\').AvailableFreeSpace
        $process=Start-RegisteredUninstall $p (Join-Path $PSScriptRoot 'History') -Confirm:$false
        if($process){[void]$process.Handle;$script:pendingProgram=$p;$script:maintenanceMode='Uninstall';$script:maintenanceProcess=$process;$script:maintenanceStarted=Get-Date;Set-MaintenanceBusy $true $false;Set-MaintenanceStatus 'Complete the uninstall in the vendor window. Refresh follows automatically.';$maintenanceTimer.Start()}
        else{$script:pendingProgram=$p;Set-MaintenanceStatus 'Windows Installed Apps opened. When finished, use Refresh programs and leftovers to verify.'}
    }catch{Write-UiError $_.Exception.ToString();[Windows.MessageBox]::Show($_.Exception.Message,'Uninstall could not start')}
})
(M 'OpenProgramFolder').Add_Click({$item=(M 'ProgramsGrid').SelectedItem;if($item -and $item.InstallLocation -and [IO.Directory]::Exists($item.InstallLocation)){Start-Process explorer.exe -ArgumentList ('"'+$item.InstallLocation+'"')}})
(M 'OpenLeftoverFolder').Add_Click({
    try{$item=(M 'LeftoversGrid').SelectedItem;if(-not $item){return}
        if($item.Kind -eq 'Registry residue'){
            if($item.Path -notmatch '^(CurrentUser|LocalMachine)\\(Registry32|Registry64)\\(.+)$'){return};$hive=$matches[1];$view=$matches[2];$sub=$matches[3]
            $base=[Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::$hive,[Microsoft.Win32.RegistryView]::$view)
            try{$key=$base.OpenSubKey($sub);if($key){try{$text=(Get-RegistryTreeSnapshot $key|ConvertTo-Json -Depth 70);[void](Show-MaintenanceReview 'Registry inspection - read only' ($item.Path+"`n`n"+$text) -ReadOnly)}finally{$key.Dispose()}}}finally{$base.Dispose()}
        }else{$path=if([IO.Directory]::Exists($item.Path)){$item.Path}else{[IO.Path]::GetDirectoryName($item.Path)};if([IO.Directory]::Exists($path)){Start-Process explorer.exe -ArgumentList ('"'+$path+'"')}}
    }catch{[Windows.MessageBox]::Show($_.Exception.Message,'Unable to inspect item')}
})
(M 'SelectRecycleFiles').Add_Click({foreach($item in $script:candidates){$item.Selected=([bool]$item.CanSelect -and -not [bool]$item.RequiresExplicitSelection)};(M 'LeftoversGrid').Items.Refresh()})
(M 'ClearRecycleFiles').Add_Click({foreach($item in $script:candidates){$item.Selected=$false};(M 'LeftoversGrid').Items.Refresh()})
(M 'ReviewRecycleFiles').Add_Click({
    try{
        [void](M 'LeftoversGrid').CommitEdit([Windows.Controls.DataGridEditingUnit]::Cell,$true);[void](M 'LeftoversGrid').CommitEdit([Windows.Controls.DataGridEditingUnit]::Row,$true)
        $selected=@($script:candidates|Where-Object{$_.Selected -and $_.CanSelect})
        if(-not $selected.Count){[Windows.MessageBox]::Show('Select items first. Kept, shared, system and unverifiable items cannot be removed.','Review items');return}
        # Deduplicate nested file/folder selections so child data is not processed twice.
        $selected=@($selected|Sort-Object {$_.Path.Length});$unique=[Collections.Generic.List[object]]::new()
        foreach($item in $selected){$nested=$false;foreach($p in $unique){if($p.Kind -eq 'Reviewed app folder' -and (Test-PathInside $item.Path $p.Path)){$nested=$true;break}};if(-not $nested){$unique.Add($item)}};$selected=$unique.ToArray()
        $details="Review $($selected.Count) selected actions.`n`nFiles/folders go to Recycle Bin, including all retained user data inside selected app folders. Exact current-user registry keys are backed up before removal; they cannot go to trash. Inspect data before confirming. Changed/shared items are skipped. Nothing runs automatically.`n`n"+($selected|ForEach-Object{"$($_.Action) | $($_.Size) | $($_.Path)`n$($_.Evidence)`n"}|Out-String)
        if(-not(Show-MaintenanceReview 'Review files for recycling' $details)){return}
        $requestPath=Join-Path $PSScriptRoot ('History\Recycle-Request-'+[guid]::NewGuid().ToString('N')+'.json')
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($requestPath));ConvertTo-Json -InputObject $selected -Depth 8|Set-Content -LiteralPath $requestPath -Encoding UTF8
        Start-MaintenanceJob $requestPath
    }catch{Write-UiError $_.Exception.ToString();[Windows.MessageBox]::Show($_.Exception.Message,'Unable to recycle files')}
})
(M 'KeepLeftover').Add_Click({
    try{
        $item=(M 'LeftoversGrid').SelectedItem;if(-not $item){return}
        $path=Join-Path $PSScriptRoot 'History\Kept-Items.json';$kept=@()
        if(Test-Path -LiteralPath $path){try{$kept=@(Get-Content -Raw -LiteralPath $path|ConvertFrom-Json)}catch{}}
        $kept=@(@($kept|Where-Object Path -ne $item.Path)+@([pscustomobject]@{Path=$item.Path;When=[datetime]::UtcNow.ToString('o')}))
        ConvertTo-Json -InputObject $kept|Set-Content -LiteralPath $path -Encoding UTF8
        $item.Kept=$true;$item.Selected=$false;$item.CanSelect=$false;(M 'LeftoversGrid').Items.Refresh();Update-MaintenanceActions
        Set-MaintenanceStatus 'Item kept. It will remain excluded from removal until you reset keep decisions.'
    }catch{[Windows.MessageBox]::Show($_.Exception.Message,'Unable to keep item')}
})
(M 'ResetKeep').Add_Click({
    if(-not(Show-MaintenanceReview 'Reset keep decisions' 'This clears your saved Keep choices. It does not remove files or registry keys. Scan again to refresh eligibility.')){return}
    try{[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'History\Kept-Items.json'),'[]');Set-MaintenanceStatus 'Keep decisions reset. Scan again to refresh the list.'}catch{[Windows.MessageBox]::Show($_.Exception.Message,'Reset failed')}
})
(M 'RestoreRegistry').Add_Click({
    try{
        $picker=New-Object Microsoft.Win32.OpenFileDialog;$picker.Filter='Registry residue backup (*.json)|*.json';$picker.InitialDirectory=Join-Path $PSScriptRoot 'History\Registry-Backups'
        if($picker.ShowDialog($window) -ne $true){return}
        $path=$picker.FileName
        if(-not(Show-MaintenanceReview 'Restore registry backup' "Restore the backed-up exact current-user key from:`n$path`n`nAn existing key is never overwritten. Only backups produced by this feature are supported.")){return}
        Restore-ResidueRegistryBackup -BackupPath $path -Confirm:$false
        Set-MaintenanceStatus 'Registry backup restored. Refresh to update the list.'
    }catch{[Windows.MessageBox]::Show($_.Exception.Message,'Registry restore failed')}
})
(M 'CheckUpdates').Add_Click({
    if(-not(Show-MaintenanceReview 'Check available application updates' 'This runs a read-only Windows Package Manager list query. It may contact the public winget source using installed package/version identifiers. It will not install, update or uninstall applications or accept source agreements. Continue?')){return}
    Start-MaintenanceJob -Operation 'Updates'
})
foreach($name in @('CancelPrograms','CancelLeftovers')){(M $name).Add_Click({
    if($script:maintenanceMode -eq 'Inventory' -and $script:maintenanceProcess){$maintenanceTimer.Stop();if(-not $script:maintenanceProcess.HasExited){Stop-Process -Id $script:maintenanceProcess.Id -Force};$script:maintenanceProcess=$null;Set-MaintenanceBusy $false;Set-MaintenanceStatus 'Inventory cancelled. No program was uninstalled and no files were removed.';Complete-Activity (M 'ProgramsStatus').Text 'Cancelled'}
})}
$window.Add_Closing({param($sender,$e)
    if($script:maintenanceProcess -and -not $script:maintenanceProcess.HasExited){
        if($script:maintenanceMode -ne 'Inventory'){$e.Cancel=$true;[Windows.MessageBox]::Show('Finish the uninstall or recycling operation before closing.','Operation active');return}
        $maintenanceTimer.Stop();Stop-Process -Id $script:maintenanceProcess.Id -Force
    }
})
if($MaintenanceSelfTest){$window.Add_ContentRendered({Start-MaintenanceJob})}
if($MaintenanceCancelSelfTest){$window.Add_ContentRendered({
    try{
        Start-MaintenanceJob
        if((C 'StartScan').IsEnabled -or (M 'RefreshPrograms').IsEnabled -or -not (M 'CancelLeftovers').IsEnabled){throw 'Operation lock/cancel state is incorrect.'}
        (M 'CancelLeftovers').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))
        if($script:maintenanceProcess -or -not (C 'StartScan').IsEnabled){throw 'Cancellation did not release the operation lock.'}
        $window.Tag='PASS';$window.Close()
    }catch{Write-UiError $_.Exception.ToString();$window.Tag='FAIL';$window.Close()}
})}
