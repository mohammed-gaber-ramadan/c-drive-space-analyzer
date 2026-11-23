# Findings -> App storage self-test (-FindingsAppStorageSelfTest -SelfTestTarget <absolute disposable folder>; Scan-to-action increment 2).
# Runs inside the real WPF host with the app's disposable data folder (CDSA_DATA_ROOT). It writes, from the manifest below, disposable
# app-data folders (LOCALAPPDATA / APPDATA / USERPROFILE are pointed at them for this process and the workers it starts, and restored at
# the end), a saved program inventory in the data folder's Reports\Maintenance-* (the same file the Programs page saves), and a scan
# report that the real Load-ScanResults loads into Findings. It then drives the real buttons and checks against the manifest:
#   no selection -> disabled; unmatched and shared rows -> disabled with the explanation; a unique row -> enabled; the click opens
#   Application storage with that app, the "Opened from Findings" line and NO measurement (no worker, no report folder, no rows);
#   the previous app's rows are cleared; Measure selected app runs the real read-only measurement on the fixture; Choose program clears
#   the line; a stale target (inventory changed after selection) stays on Findings with an explanation; an operation lock disables it.
# Round 2 (owner review, 2026-11-23): Review supported cleanup is hidden until the selected app's measurement succeeds (and again after a
#   failure, a cancellation or a change of app); a measurement that fails while running (the worker is stopped) or fails to start (the
#   report folder cannot be created) shows a failure message, keeps the app and its source line, and a retry succeeds; case-variant and
#   exact duplicate IDs and an unreadable newest inventory keep the button disabled with Open Installed Programs, on selection and on click,
#   while Today still reads the older valid inventory.
# Every fixture file keeps its SHA-256, length and last-write time across the handoffs and the measurements.
# Screenshots: <SelfTestTarget>\FindingsAppStorage-<id>\Screenshots\{Findings-AppStorage-Enabled,Findings-AppStorage-Disabled,AppStorage-FromFindings,
#   AppStorage-Measured,AppStorage-MeasureFailed,Findings-AppStorage-Conflict,AppStorage-CleanupAfterMeasure}.png
# Expected values come from the manifest (written by hand), never from Modules\GrowthAttribution.psm1.
if(-not $SelfTestTarget -or -not [IO.Path]::IsPathRooted($SelfTestTarget)){throw 'The Findings -> App storage self-test requires an absolute -SelfTestTarget folder.'}
$script:fas=[pscustomobject]@{Phase='Start';Checks=0;Base=(Join-Path ([IO.Path]::GetFullPath($SelfTestTarget)) ('FindingsAppStorage-'+[guid]::NewGuid().ToString('N').Substring(0,12)));Log=[Collections.Generic.List[string]]::new();Steps=$null;Index=0;WaitFor=$null;WaitLabel='';WaitStart=$null;Done=$false;State0=''}
$script:fas|Add-Member Shots (Join-Path $script:fas.Base 'Screenshots');$script:fas|Add-Member Apps (Join-Path $script:fas.Base 'Apps')
[void][IO.Directory]::CreateDirectory($script:fas.Shots)
$script:fasSavedEnv=@{LOCALAPPDATA=$env:LOCALAPPDATA;APPDATA=$env:APPDATA;USERPROFILE=$env:USERPROFILE}
$fasL=Join-Path $script:fas.Apps 'Local';$fasR=Join-Path $script:fas.Apps 'Roaming';$fasU=Join-Path $script:fas.Apps 'User'

# ---- Manifest ------------------------------------------------------------------------------------------------------------------
# Files (exact bytes):  L\Microsoft\OneDrive\logs\sync-1.log 300,000 + sync-2.log 120,000   (OneDrive known profile: 420,000 bytes)
#                       L\Packages\Vendor.Thing_abc\LocalCache\cache.bin 250,000             (Store Thing package folder: 250,000 bytes)
#                       R\Code\Cache\data.bin 10,000                                          (VS Code known profile AND a program named Code)
#                       L\Temp\tmp.bin 5,000                                                  (no app)
# Saved inventory 1 (Maintenance-20261123-090000-000): od Microsoft OneDrive, st Store Thing (PackageFamilyName Vendor.Thing_abc),
#                       vsc Visual Studio Code, code Code.
# Findings rows (scan report): OneDrive logs, Store cache, Code cache, Temp. Expected per row:
#   OneDrive logs -> enabled, app Microsoft OneDrive (id od); Store cache -> enabled, Store Thing (id st);
#   Code cache    -> disabled, "Shared by several apps (Code, Visual Studio Code), so no single app could be identified for this folder.";
#   Temp          -> disabled, "No single app could be identified for this folder."
$script:fasFiles=[ordered]@{"$fasL\Microsoft\OneDrive\logs\sync-1.log"=300000;"$fasL\Microsoft\OneDrive\logs\sync-2.log"=120000;"$fasL\Packages\Vendor.Thing_abc\LocalCache\cache.bin"=250000;"$fasR\Code\Cache\data.bin"=10000;"$fasL\Temp\tmp.bin"=5000}
$script:fasRows=[ordered]@{OneDrive="$fasL\Microsoft\OneDrive\logs";Store="$fasL\Packages\Vendor.Thing_abc\LocalCache";Code="$fasR\Code\Cache";Temp="$fasL\Temp"}
$script:fasInv1=@(@{Id='od';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},@{Id='st';Name='Store Thing';Publisher='Vendor';InstallLocation='';Kind='Store';PackageFamilyName='Vendor.Thing_abc'},
    @{Id='vsc';Name='Visual Studio Code';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},@{Id='code';Name='Code';Publisher='';InstallLocation='';Kind='Desktop'})

function Assert-Fas([bool]$Condition,[string]$Message){if(-not $Condition){throw "[$($script:fas.Phase)] FAILED: $Message"};$script:fas.Checks++;$script:fas.Log.Add("ok - [$($script:fas.Phase)] $Message")}
function Save-FasShot([string]$Name){
    $window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ContextIdle);$window.UpdateLayout()
    $bitmap=New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$window.ActualWidth),([int]$window.ActualHeight),96,96,([Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($window);$encoder=New-Object Windows.Media.Imaging.PngBitmapEncoder;$encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[IO.File]::Create((Join-Path $script:fas.Shots ($Name+'.png')));try{$encoder.Save($stream)}finally{$stream.Dispose()}
}
function Get-FasState {
    $sha=[Security.Cryptography.SHA256]::Create()
    try{return @([IO.Directory]::GetFiles($script:fas.Apps,'*',[IO.SearchOption]::AllDirectories)|Sort-Object|ForEach-Object{$i=New-Object IO.FileInfo $_;"$($i.FullName)|$($i.Length)|$($i.LastWriteTimeUtc.Ticks)|"+[BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($_)))}) -join "`n"}finally{$sha.Dispose()}
}
function Write-FasInventory([string]$Folder,$Programs){
    $d=Join-Path $script:DataPaths.Reports $Folder;[void][IO.Directory]::CreateDirectory($d)
    [IO.File]::WriteAllText((Join-Path $d 'Maintenance-Results.json'),(ConvertTo-Json -InputObject ([ordered]@{SchemaVersion=1;Programs=@($Programs);Candidates=@()}) -Depth 6),[Text.UTF8Encoding]::new($false))
}
function Get-FasCompanionFolders {@([IO.Directory]::GetDirectories($script:DataPaths.Reports)|Where-Object{[IO.Path]::GetFileName($_) -like 'Companion-*'}).Count}
function Invoke-FasClick($Control){$Control.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)));$window.UpdateLayout()}
function Select-FasRow([string]$Key){
    if(-not $Key){$findingsGrid.SelectedItem=$null;$window.UpdateLayout();return}
    $row=@($script:allRows|Where-Object{$_.Path -eq $script:fasRows[$Key]});if($row.Count -ne 1){throw "Fixture row $Key is not in Findings exactly once."}
    $findingsGrid.SelectedItem=$row[0];$findingsGrid.ScrollIntoView($row[0]);$window.UpdateLayout()
}
function Get-FasGridRows {@((D 'AppStorageGrid').ItemsSource|Where-Object{$null -ne $_})}
function Assert-FasNoMeasurement([int]$FoldersBefore,[string]$What){
    Assert-Fas ($null -eq $script:companionProcess -and -not (Test-AnyOperationActive)) "$What started no worker process (no measurement, scan, cleanup or uninstall)"
    Assert-Fas ((Get-FasCompanionFolders) -eq $FoldersBefore) "$What created no measurement report folder"
    Assert-Fas (@(Get-FasGridRows).Count -eq 0) "$What shows no measured rows"
}
function Get-FasCleanupShown {(D 'AppStorageCleanup').Visibility -eq 'Visible'}
function Assert-FasAppKept([string]$What){
    Assert-Fas ((D 'AppStorageTitle').Text -eq 'Microsoft OneDrive' -and $script:storageProgram.Id -eq 'od' -and (D 'AppStorageOrigin').Visibility -eq 'Visible' -and (D 'AppStorageOrigin').ToolTip -eq $script:fasRows.OneDrive) "$What keeps the app (OneDrive, id od), its title and the Opened from Findings line"
    Assert-Fas (@(Get-FasGridRows).Count -eq 0 -and -not (Get-FasCleanupShown) -and (D 'AppStorageRefresh').IsEnabled -and -not (Test-AnyOperationActive)) "$What leaves the results empty, hides Review supported cleanup and offers Measure selected app for a retry"
}
function Assert-FasMeasuredOneDrive([string]$What){
    $rows=@(Get-FasGridRows)
    Assert-Fas (((@($rows|ForEach-Object{[int64]$_.Bytes})|Measure-Object -Sum).Sum) -eq 420000 -and (Get-FasCleanupShown) -and (D 'AppStorageSummary').Text -like '*Coverage: complete within known locations*') "${What}: OneDrive measured (420,000 bytes) and Review supported cleanup shown"
}
function Assert-FasRefreshNote([string]$Text,[string]$What){
    Assert-Fas (-not (C 'FindingsAppStorage').IsEnabled -and (C 'FindingsAppStorageNote').Text -eq $Text) "$What`: disabled with '$((C 'FindingsAppStorageNote').Text)'"
    Assert-Fas ((C 'FindingsRefreshInventory').Visibility -eq 'Visible' -and (C 'FindingsRefreshInventory').IsEnabled -and [string](C 'FindingsRefreshInventory').Content -eq 'Open Installed Programs') "$What`: Open Installed Programs is offered"
}
function Wait-Fas([string]$Label,[scriptblock]$Condition){$script:fas.WaitFor=$Condition;$script:fas.WaitLabel=$Label;$script:fas.WaitStart=Get-Date}

$script:fas.Steps=@(
    {   # 1. Fixture, inventory, scan report through the real loader; Findings with nothing selected
        $script:fas.Phase='Setup'
        foreach($f in $script:fasFiles.Keys){[void][IO.Directory]::CreateDirectory((Split-Path -Parent $f));[IO.File]::WriteAllBytes($f,(New-Object byte[] $script:fasFiles[$f]))}
        [void][IO.Directory]::CreateDirectory("$fasU\.vscode")
        $env:LOCALAPPDATA=$fasL;$env:APPDATA=$fasR;$env:USERPROFILE=$fasU
        $script:fasNotified=[Collections.Generic.List[string]]::new();$script:companionNotify={param([string]$Message,[string]$Title) $script:fasNotified.Add($Title)}   # a failure message box would block the self-test
        Assert-Fas ($env:CDSA_DATA_ROOT -and -not $script:DataPaths.Reports.StartsWith($script:fasSavedEnv.LOCALAPPDATA+'\CDriveSpaceAnalyzer',[StringComparison]::OrdinalIgnoreCase)) 'The data folder is a disposable CDSA_DATA_ROOT, never the real one'
        Write-FasInventory 'Maintenance-20261123-090000-000' $script:fasInv1
        $scan=Join-Path $script:fas.Base 'Scan';[void][IO.Directory]::CreateDirectory($scan)
        $csv=@(foreach($k in $script:fasRows.Keys){[pscustomobject]@{Size='1 MB';Bytes=1;PercentOfC=0;Safety='Review first';Source='Folder';Category='Application data';Path=$script:fasRows[$k];Recommendation='Inspect first.'}})
        $csv|Export-Csv -NoTypeInformation -Encoding UTF8 -LiteralPath (Join-Path $scan 'C-Drive-Space-Report.csv')
        $script:scanFolder=$scan;Load-ScanResults
        $script:fas.State0=Get-FasState
        Invoke-FasClick (C 'NavFindings')
        $script:fas.Phase='NoSelection'
        Assert-Fas ($mainTabs.SelectedIndex -eq 1 -and @($script:allRows).Count -eq 4) 'Findings shows the 4 fixture findings'
        Assert-Fas ((C 'SearchBox').IsEnabled -and (C 'SearchBox').Visibility -eq 'Visible' -and $findingsGrid.Columns.Count -eq 6) 'The search box and the findings table are unchanged'
        Assert-Fas ($null -eq $findingsGrid.SelectedItem -and -not (C 'FindingsAppStorage').IsEnabled -and (C 'FindingsAppStorageNote').Visibility -eq 'Collapsed') 'No selection: View app storage disabled, no explanation'
        Assert-Fas ([string](C 'FindingsAppStorage').Content -eq 'View app storage') 'The button reads View app storage'
    },
    {   # 2. Unmatched and shared rows
        $script:fas.Phase='Unmatched'
        Select-FasRow 'Temp'
        Assert-Fas (-not (C 'FindingsAppStorage').IsEnabled) 'Unmatched row (Temp): disabled'
        Assert-Fas ((C 'FindingsAppStorageNote').Visibility -eq 'Visible' -and (C 'FindingsAppStorageNote').Text -eq 'No single app could be identified for this folder.') "Unmatched row: the explanation is shown ('$((C 'FindingsAppStorageNote').Text)')"
        Assert-Fas ((C 'FindingsRefreshInventory').Visibility -eq 'Collapsed') 'Unmatched row: no Open Installed Programs action (a refresh would not help)'
        Save-FasShot 'Findings-AppStorage-Disabled'
        $script:fas.Phase='Shared'
        Select-FasRow 'Code'
        Assert-Fas (-not (C 'FindingsAppStorage').IsEnabled -and (C 'FindingsAppStorageNote').Text -eq 'Shared by several apps (Code, Visual Studio Code), so no single app could be identified for this folder.') "Shared row (VS Code + Code): disabled, shared explanation ('$((C 'FindingsAppStorageNote').Text)')"
        Select-FasRow ''
        Assert-Fas (-not (C 'FindingsAppStorage').IsEnabled -and (C 'FindingsAppStorageNote').Visibility -eq 'Collapsed') 'Selection cleared again: disabled, explanation hidden'
    },
    {   # 3. Unique row A (Store Thing) -> App storage, nothing measured; then Measure selected app
        $script:fas.Phase='HandoffA'
        Select-FasRow 'Store'
        Assert-Fas ((C 'FindingsAppStorage').IsEnabled -and (C 'FindingsAppStorageNote').Text -eq 'Store Thing, identified from the saved program inventory.') 'Unique row (Store cache): enabled, names Store Thing as identified from the saved inventory'
        $folders=Get-FasCompanionFolders;$before=Get-FasState
        Invoke-FasClick (C 'FindingsAppStorage')
        Assert-Fas ($mainTabs.SelectedIndex -eq 9 -and (C 'PageTitle').Text -eq 'Application storage') 'The click opens Application storage'
        Assert-Fas ((D 'AppStorageTitle').Text -eq 'Store Thing' -and $script:storageProgram.Id -eq 'st' -and $script:storageProgram.PackageFamilyName -eq 'Vendor.Thing_abc') 'Store Thing is selected by its inventory id (st) and record'
        Assert-FasNoMeasurement $folders 'The handoff to Store Thing'
        Assert-Fas (-not (Get-FasCleanupShown)) 'From Findings, before any measurement: Review supported cleanup is hidden'
        Assert-Fas ((Get-FasState) -eq $before) 'Handoff A changed no fixture file'
        Assert-Fas ((D 'AppStorageRefresh').IsEnabled) 'Measure selected app is available'
        Invoke-FasClick (D 'AppStorageRefresh')
        Assert-Fas ($null -ne $script:companionProcess) 'Measure selected app starts the existing measurement worker'
        Wait-Fas 'measurement of Store Thing' {$null -eq $script:companionProcess -and @(Get-FasGridRows).Count -gt 0}
    },
    {
        $rows=@(Get-FasGridRows);$pkg="$fasL\Packages\Vendor.Thing_abc"
        Assert-Fas (@($rows|Where-Object{$_.Path -eq $pkg}).Count -ge 1 -and ((@($rows|ForEach-Object{[int64]$_.Bytes})|Measure-Object -Sum).Sum) -eq 250000) "Store Thing measured: its package folder, 250,000 bytes in all (manifest)"
        Assert-Fas ((D 'AppStorageSummary').Text -like '*Coverage: complete within known locations*') 'The existing coverage wording is shown'
        Assert-Fas (Get-FasCleanupShown) 'After a successful measurement of Store Thing: Review supported cleanup is shown'
    },
    {   # 4. Unique row B (OneDrive): previous results cleared, nothing measured
        $script:fas.Phase='HandoffB'
        Invoke-FasClick (C 'NavFindings')
        Select-FasRow 'OneDrive'
        Assert-Fas ((C 'FindingsAppStorage').IsEnabled -and (C 'FindingsAppStorageNote').Text -eq 'Microsoft OneDrive, identified from the saved program inventory.') 'Unique row (OneDrive logs): enabled'
        Save-FasShot 'Findings-AppStorage-Enabled'
        $folders=Get-FasCompanionFolders;$before=Get-FasState
        Invoke-FasClick (C 'FindingsAppStorage')
        Assert-Fas ($mainTabs.SelectedIndex -eq 9 -and (D 'AppStorageTitle').Text -eq 'Microsoft OneDrive' -and $script:storageProgram.Id -eq 'od') 'The click opens Application storage with Microsoft OneDrive (id od)'
        $origin=D 'AppStorageOrigin';$e=[string][char]0x2026;$dot=[string][char]0xB7
        $expectedShort=if($script:fasRows.OneDrive.Length -le 70){$script:fasRows.OneDrive}else{$e+'\Microsoft\OneDrive\logs'}   # the manifest path is long; whole trailing folders are kept
        Assert-Fas ($origin.Visibility -eq 'Visible' -and $origin.Text.StartsWith("Opened from Findings $dot ") -and $origin.Text.EndsWith('\Microsoft\OneDrive\logs') -and $origin.ToolTip -eq $script:fasRows.OneDrive) "The 'Opened from Findings' line shows the source folder, full path in the tooltip ('$($origin.Text)')"
        if($script:fasRows.OneDrive.Length -gt 70){Assert-Fas ($origin.Text.Substring(("Opened from Findings $dot ").Length).StartsWith($e) -and $origin.Text.Length -le ("Opened from Findings $dot ").Length+70) 'A long source path is shortened with a leading ellipsis'}
        Assert-Fas ((D 'AppStorageSummary').Text -eq 'Measure this app to see the sizes of its known storage locations.') 'The pre-measurement prompt is shown'
        Assert-FasNoMeasurement $folders 'The handoff to OneDrive'
        Assert-Fas (-not (Get-FasCleanupShown)) 'A change of app (Store Thing -> OneDrive): Review supported cleanup is hidden again until OneDrive is measured'
        Assert-Fas ((C 'ActivityPanel').Visibility -eq 'Collapsed') "The earlier measurement's Finished panel is dismissed, so it is not read as OneDrive's result"
        Assert-Fas (@(Get-FasGridRows|Where-Object{$_.Path -like "$fasL\Packages\*"}).Count -eq 0) "Store Thing's measured rows are cleared (never shown under OneDrive)"
        Assert-Fas ((Get-FasState) -eq $before) 'Handoff B changed no fixture file'
        Save-FasShot 'AppStorage-FromFindings'
        Invoke-FasClick (D 'AppStorageRefresh')
        Wait-Fas 'measurement of Microsoft OneDrive' {$null -eq $script:companionProcess -and @(Get-FasGridRows).Count -gt 0}
    },
    {
        $rows=@(Get-FasGridRows)
        Assert-Fas (@($rows|Where-Object{$_.Path -eq "$fasL\Microsoft\OneDrive"}).Count -ge 1 -and @($rows|Where-Object{$_.Path -notlike "$fasL\Microsoft\OneDrive*"}).Count -eq 0 -and ((@($rows|ForEach-Object{[int64]$_.Bytes})|Measure-Object -Sum).Sum) -eq 420000) 'OneDrive measured: its known profile folder only, 420,000 bytes (manifest)'
        Assert-Fas ((D 'AppStorageOrigin').Visibility -eq 'Visible') 'The Opened from Findings line stays while the same app is shown'
        Assert-Fas (Get-FasCleanupShown) 'After OneDrive''s successful measurement: Review supported cleanup is shown'
        Save-FasShot 'AppStorage-Measured'
        # 4b. A measurement that fails while running: the real worker is stopped right after it starts (it exits non-zero).
        $script:fas.Phase='FailWhileRunning'
        Invoke-FasClick (D 'AppStorageRefresh')
        Assert-Fas ($null -ne $script:companionProcess -and -not (Get-FasCleanupShown) -and (D 'AppStorageSummary').Text -eq 'Measuring known locations...') 'A new measurement hides Review supported cleanup while it runs'
        Stop-Process -Id $script:companionProcess.Id -Force
        Wait-Fas 'the stopped measurement to be reported' {$null -eq $script:companionProcess}
    },
    {
        Assert-Fas ((D 'AppStorageSummary').Text -eq 'The measurement did not complete, so no sizes are shown. Nothing was changed. Details were saved locally. Measure selected app to try again.') "Failed while running: 'Measuring known locations...' is replaced ('$((D 'AppStorageSummary').Text)')"
        Assert-FasAppKept 'Failed while running'
        Assert-Fas ($script:fasNotified.Count -eq 1 -and $script:fasNotified[0] -eq 'Check failed') 'The existing failure notice was raised once (recorded by the test instead of a message box)'
        Save-FasShot 'AppStorage-MeasureFailed'
        $script:fas.Phase='RetryAfterRunFailure'
        Invoke-FasClick (D 'AppStorageRefresh')
        Wait-Fas 'the retry after the failure' {$null -eq $script:companionProcess -and @(Get-FasGridRows).Count -gt 0}
    },
    {
        Assert-FasMeasuredOneDrive 'Retry after a failure while running'
        # 4c. Cancellation
        $script:fas.Phase='Cancel'
        Invoke-FasClick (D 'AppStorageRefresh')
        Assert-Fas ($null -ne $script:companionProcess) 'A measurement is running'
        Invoke-FasClick (D 'CancelAppStorage')
        Assert-Fas ((D 'AppStorageSummary').Text -eq 'Measurement cancelled. Nothing was removed. Measure selected app to try again.') 'Cancelled: the cancellation is stated'
        Assert-FasAppKept 'Cancelled'
        $script:fas.Phase='RetryAfterCancel'
        Invoke-FasClick (D 'AppStorageRefresh')
        Wait-Fas 'the retry after the cancellation' {$null -eq $script:companionProcess -and @(Get-FasGridRows).Count -gt 0}
    },
    {
        Assert-FasMeasuredOneDrive 'Retry after a cancellation'
        # 4d. A measurement that fails to start: the report folder cannot be created (a file stands where its parent folder would be).
        $script:fas.Phase='FailToStart'
        $blocker=Join-Path $script:fas.Base 'not-a-folder';[IO.File]::WriteAllText($blocker,'blocks folder creation');$savedReports=$script:DataPaths.Reports;$folders=Get-FasCompanionFolders
        try{$script:DataPaths.Reports=Join-Path $blocker 'Reports';Invoke-FasClick (D 'AppStorageRefresh')}finally{$script:DataPaths.Reports=$savedReports}
        Assert-Fas ((D 'AppStorageSummary').Text -eq 'The measurement could not be started. Nothing was changed. Details were saved locally. Measure selected app to try again.' -and $null -eq $script:companionProcess -and (Get-FasCompanionFolders) -eq $folders) "Failed to start: no worker, a clear message ('$((D 'AppStorageSummary').Text)')"
        Assert-FasAppKept 'Failed to start'
        Assert-Fas ($script:fasNotified.Count -eq 2 -and $script:fasNotified[1] -eq 'Unable to start check') 'The existing start-failure notice was raised'
        $script:fas.Phase='RetryAfterStartFailure'
        Invoke-FasClick (D 'AppStorageRefresh')
        Wait-Fas 'the retry after the start failure' {$null -eq $script:companionProcess -and @(Get-FasGridRows).Count -gt 0}
    },
    {
        Assert-FasMeasuredOneDrive 'Retry after a start failure'
        Save-FasShot 'AppStorage-CleanupAfterMeasure'
        Invoke-FasClick (D 'AppStorageCleanup')
        Assert-Fas ($mainTabs.SelectedIndex -eq 2 -and (C 'PageTitle').Text -eq 'Safe Cleanup' -and -not (Test-AnyOperationActive)) 'Review supported cleanup keeps its destination: the Safe Cleanup page, nothing started'
        # 5. Choose program clears the line
        $script:fas.Phase='ChooseProgram'
        Invoke-FasClick (C 'NavFindings');Select-FasRow 'Temp';Select-FasRow 'OneDrive';Invoke-FasClick (C 'FindingsAppStorage')
        Assert-Fas ($mainTabs.SelectedIndex -eq 9 -and -not (Get-FasCleanupShown)) 'Handing off the same app again: Review supported cleanup hidden until it is measured in this visit'
        Invoke-FasClick (D 'AppStoragePrograms')
        Assert-Fas ($mainTabs.SelectedIndex -eq 5 -and (D 'AppStorageOrigin').Visibility -eq 'Collapsed' -and (D 'AppStorageOrigin').Text -eq '') 'Choose program opens Programs and clears the Opened from Findings line'
    },
    {   # 6. Stale target: the inventory changes between selection and click
        $script:fas.Phase='StaleRemoved'
        Invoke-FasClick (C 'NavFindings');Select-FasRow 'Temp';Select-FasRow 'OneDrive'
        Assert-Fas ((C 'FindingsAppStorage').IsEnabled) 'OneDrive row enabled before the inventory changes'
        $program=$script:storageProgram;$folders=Get-FasCompanionFolders
        Write-FasInventory 'Maintenance-20261123-100000-000' @($script:fasInv1|Where-Object{$_.Id -ne 'od'})   # newer inventory without OneDrive
        Invoke-FasClick (C 'FindingsAppStorage')
        Assert-Fas ($mainTabs.SelectedIndex -eq 1) 'Stale target: stays on Findings'
        Assert-Fas ((C 'FindingsAppStorageNote').Text -eq 'Not opened: the app could not be confirmed again. No single app could be identified for this folder.' -and -not (C 'FindingsAppStorage').IsEnabled) "Stale target: explained, button disabled ('$((C 'FindingsAppStorageNote').Text)')"
        Assert-Fas ([object]::ReferenceEquals($program,$script:storageProgram) -and $null -eq $script:companionProcess -and (Get-FasCompanionFolders) -eq $folders) 'Stale target: the App storage selection is unchanged and nothing was measured'
        $script:fas.Phase='StaleIdentity'
        Write-FasInventory 'Maintenance-20261123-110000-000' (@($script:fasInv1|Where-Object{$_.Id -ne 'od'})+@(@{Id='od-2';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'}))
        Select-FasRow 'Temp';Select-FasRow 'OneDrive'
        Assert-Fas ((C 'FindingsAppStorage').IsEnabled) 'OneDrive row (now id od-2) enabled'
        Write-FasInventory 'Maintenance-20261123-120000-000' (@($script:fasInv1|Where-Object{$_.Id -ne 'od'})+@(@{Id='od-3';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'}))
        Invoke-FasClick (C 'FindingsAppStorage')
        Assert-Fas ($mainTabs.SelectedIndex -eq 1 -and (C 'FindingsAppStorageNote').Text -like 'Not opened: the saved program inventory changed since this row was selected*Microsoft OneDrive*') "Same name, new inventory id: stays on Findings, explained ('$((C 'FindingsAppStorageNote').Text)')"
        Invoke-FasClick (C 'FindingsAppStorage')
        Assert-Fas ($mainTabs.SelectedIndex -eq 9 -and $script:storageProgram.Id -eq 'od-3' -and $null -eq $script:companionProcess) 'Clicking again opens the confirmed app (id od-3), still without measuring'
    },
    {   # 6b. Inventory conflicts: IDs differing only in letter case, then exact duplicates
        $script:fas.Phase='CaseConflict'
        $others=@($script:fasInv1|Where-Object{$_.Id -ne 'od'})
        Write-FasInventory 'Maintenance-20261123-130000-000' ($others+@(@{Id='od';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},@{Id='OD';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'}))
        Invoke-FasClick (C 'NavFindings');Select-FasRow 'Temp';Select-FasRow 'OneDrive'
        Assert-FasRefreshNote 'The saved program inventory lists IDs for this folder''s app that differ only in letter case, so it cannot be opened from here. Refresh the inventory in Installed Programs.' 'IDs od/OD'
        Save-FasShot 'Findings-AppStorage-Conflict'
        $script:fas.Phase='ExactDuplicate'
        Write-FasInventory 'Maintenance-20261123-140000-000' ($others+@(@{Id='od';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},@{Id='od';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'}))
        Select-FasRow 'Temp';Select-FasRow 'OneDrive'
        Assert-FasRefreshNote 'The saved program inventory lists this app''s ID more than once, so it cannot be opened from here. Refresh the inventory in Installed Programs.' 'Exact duplicate id od'
        # 6c. Unreadable newest inventory with an older valid copy: Findings refuses, Today keeps its fallback
        $script:fas.Phase='UnreadableNewest'
        Write-FasInventory 'Maintenance-20261123-150000-000' $script:fasInv1
        $bad=Join-Path $script:DataPaths.Reports 'Maintenance-20261123-160000-000';[void][IO.Directory]::CreateDirectory($bad);[IO.File]::WriteAllText((Join-Path $bad 'Maintenance-Results.json'),'{ not json')
        Select-FasRow 'Temp';Select-FasRow 'OneDrive'
        Assert-FasRefreshNote 'The newest saved program inventory could not be read, so no app can be identified. Refresh the inventory in Installed Programs.' 'Unreadable newest inventory'
        $script:todayGrowthAssocCache=$null;$today=Get-TodayGrowthAssociations
        Assert-Fas ($today.Available -and $today.SourceText -eq 'the program inventory saved 2026-11-23 15:00') "Today is unchanged: it still falls back to the older valid inventory ('$($today.SourceText)')"
        $maint=$script:maintenanceProcess
        Invoke-FasClick (C 'FindingsRefreshInventory')
        Assert-Fas ($mainTabs.SelectedIndex -eq 5 -and (C 'PageTitle').Text -eq 'Installed Programs' -and [object]::ReferenceEquals($maint,$script:maintenanceProcess) -and -not (Test-AnyOperationActive)) 'Open Installed Programs opens the Programs page and starts nothing (refreshing stays the user''s choice)'
        $script:fas.Phase='UnreadableOnClick'
        Write-FasInventory 'Maintenance-20261123-170000-000' $script:fasInv1
        Invoke-FasClick (C 'NavFindings');Select-FasRow 'Temp';Select-FasRow 'OneDrive'
        Assert-Fas ((C 'FindingsAppStorage').IsEnabled -and (C 'FindingsRefreshInventory').Visibility -eq 'Collapsed') 'A valid newest inventory again: enabled, no refresh action'
        $bad=Join-Path $script:DataPaths.Reports 'Maintenance-20261123-180000-000';[void][IO.Directory]::CreateDirectory($bad);[IO.File]::WriteAllText((Join-Path $bad 'Maintenance-Results.json'),'[1,2]')
        Invoke-FasClick (C 'FindingsAppStorage')
        Assert-Fas ($mainTabs.SelectedIndex -eq 1) 'The newest inventory became unreadable before the click: stays on Findings'
        Assert-FasRefreshNote 'Not opened: the app could not be confirmed again. The newest saved program inventory could not be read, so no app can be identified. Refresh the inventory in Installed Programs.' 'Unreadable on click'
        # Review finding (round 2): after refreshing the inventory, coming back to Findings re-evaluates the still-selected row
        # (no reselection), so the old refusal does not stick.
        $script:fas.Phase='BackAfterRefresh'
        Invoke-FasClick (C 'FindingsRefreshInventory')
        Assert-Fas ($mainTabs.SelectedIndex -eq 5) 'Open Installed Programs from the refusal'
        Write-FasInventory 'Maintenance-20261123-190000-000' $script:fasInv1   # the "refreshed" inventory, valid again
        Invoke-FasClick (C 'NavFindings')
        Assert-Fas ((C 'FindingsAppStorage').IsEnabled -and (C 'FindingsAppStorageNote').Text -eq 'Microsoft OneDrive, identified from the saved program inventory.' -and (C 'FindingsRefreshInventory').Visibility -eq 'Collapsed') 'Back on Findings without reselecting: the same row is re-evaluated and enabled'
    },
    {   # 7. Operation lock
        $script:fas.Phase='Lock'
        Invoke-FasClick (C 'NavFindings');Select-FasRow 'Temp';Select-FasRow 'OneDrive'
        Set-ScanningState $true
        Assert-Fas (-not (C 'FindingsAppStorage').IsEnabled) 'While an operation holds the lock: disabled'
        Set-ScanningState $false
        Assert-Fas ((C 'FindingsAppStorage').IsEnabled) 'After the lock is released: enabled again for the unique row'
        Select-FasRow 'Temp';Set-ScanningState $true;Set-ScanningState $false
        Assert-Fas (-not (C 'FindingsAppStorage').IsEnabled) 'After the lock is released an unmatched row stays disabled'
        # 8. Read-only throughout, and Today still opens
        $script:fas.Phase='ReadOnly'
        Assert-Fas ((Get-FasState) -eq $script:fas.State0) 'Every fixture file unchanged across all handoffs and all measurements (SHA-256, length, last-write time; nothing added or removed)'
        Invoke-FasClick (C 'NavToday')
        Assert-Fas ($mainTabs.SelectedIndex -eq 7 -and (D 'TodayScanDrive').IsEnabled) 'Today still opens with its scan action available'
    }
)

$script:fasTimer=New-Object Windows.Threading.DispatcherTimer;$script:fasTimer.Interval=[TimeSpan]::FromMilliseconds(250)
function Complete-Fas([string]$Outcome,[string]$Detail){
    if($script:fas.Done){return};$script:fas.Done=$true;$script:fasTimer.Stop()
    $env:LOCALAPPDATA=$script:fasSavedEnv.LOCALAPPDATA;$env:APPDATA=$script:fasSavedEnv.APPDATA;$env:USERPROFILE=$script:fasSavedEnv.USERPROFILE
    [IO.File]::WriteAllText((Join-Path $script:fas.Base 'SelfTest-Result.txt'),"$Outcome`r`nChecks: $($script:fas.Checks)`r`n$Detail`r`n`r`n"+($script:fas.Log -join "`r`n"))
    Write-Host "$Outcome - $($script:fas.Checks) checks. Evidence: $($script:fas.Base)"
    $window.Tag=$Outcome;$window.Close()
}
$script:fasTimer.Add_Tick({
    try{
        if($script:fas.Done){return}
        if($script:fas.WaitFor){
            if(-not (& $script:fas.WaitFor)){if(((Get-Date)-$script:fas.WaitStart).TotalSeconds -gt 90){throw "[$($script:fas.Phase)] Timed out waiting for $($script:fas.WaitLabel)."};return}
            $script:fas.WaitFor=$null
        }
        if($script:fas.Index -ge $script:fas.Steps.Count){Complete-Fas 'PASS' '';return}
        $step=$script:fas.Steps[$script:fas.Index];$script:fas.Index++;& $step
    }catch{$detail=$_.Exception.Message+"`r`n"+$_.ScriptStackTrace;try{Write-UiError $detail;Save-FasShot ('Failure-'+$script:fas.Phase)}catch{};Complete-Fas 'FAIL' $detail}
})
$window.Add_Loaded({[void]$window.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle,[Action]{$script:fasTimer.Start()})})
