Import-Module (Join-Path $PSScriptRoot 'Modules\StorageCompanion.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'Modules\FreeSpaceTrend.psm1') -Force
# The trend reads the History folder where full scans save snapshots and watched-folder checks save their state.
# (Replaced only by Tests\TodayTrend-UI.SelfTest.ps1, which points it at disposable fixture folders.)
$script:todayTrendHistory=$script:DataPaths.History;$script:todayTrend=$null
Import-Module (Join-Path $PSScriptRoot 'Modules\TopGrowers.psm1') -Force
# Top growing locations read the same History folder (Quiet-State.json). Tests\TodayGrowth-UI.SelfTest.ps1 points it at disposable folders.
$script:todayGrowthHistory=$script:DataPaths.History;$script:todayGrowth=$null
Import-Module (Join-Path $PSScriptRoot 'Modules\GrowthAttribution.psm1') -Force
# "Likely app" labels (1.7, increment 3): an inference from the saved program inventory, shown beside the measured growth.
# $script:todayGrowthPrograms is the test seam (Tests\TodayGrowth-UI.SelfTest.ps1): when set it replaces the inventory. $script:todayGrowthAttr keeps what each row showed.
$script:todayGrowthPrograms=$null;$script:todayGrowthAttr=@();$script:todayGrowthAssocCache=$null
$script:companionControls=@{};$script:companionProcess=$null;$script:companionMode='';$script:companionFolder='';$script:storageProgram=$null;$script:companionMeasured=$null;$script:companionPhase=0
# App storage opened from Findings: Review supported cleanup appears only after a measurement of the selected app succeeded (owner, 2026-11-23).
$script:storageFromFindings=$false;$script:storageMeasuredOk=$null
# How a failed check is reported besides the page text (replaced only by Tests\FindingsAppStorage-UI.SelfTest.ps1, which records it).
$script:companionNotify={param([string]$Message,[string]$Title) [void][Windows.MessageBox]::Show($Message,$Title)}
$script:companionHistory=$script:DataPaths.History
if($CompanionSelfTest){$script:companionHistory=Join-Path $script:DataPaths.History ('Companion-Test-'+[guid]::NewGuid().ToString('N'));$testSettings=New-QuietSettings;$testSettings.WatchIds=@();Write-CompanionJson (Join-Path $script:companionHistory 'Quiet-Settings.json') $testSettings}
foreach($viewName in @('Today','Monitoring','ApplicationStorage')){
    $xml=[IO.File]::ReadAllText((Join-Path $PSScriptRoot "Views\$viewName.xaml"));$view=[Windows.Markup.XamlReader]::Parse($xml)
    $tab=New-Object Windows.Controls.TabItem;$tab.Content=$view;[void]$mainTabs.Items.Add($tab)
    foreach($node in ([xml]$xml).SelectNodes('//*[@Name]')){$script:companionControls[$node.Name]=$view.FindName($node.Name);if(-not $script:companionControls[$node.Name]){throw "Missing companion control: $($node.Name)"}}
}
function D([string]$Name){if(-not $script:companionControls.ContainsKey($Name)){throw "Unknown companion control: $Name"};return $script:companionControls[$Name]}
function Save-CompanionTestPreview([string]$Name){
    if(-not $CompanionSelfTest){return}
    $window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ContextIdle)
    $window.UpdateLayout()
    $bitmap=New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$window.ActualWidth),([int]$window.ActualHeight),96,96,([Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($window)
    $encoder=New-Object Windows.Media.Imaging.PngBitmapEncoder;$encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $path=Join-Path $script:companionHistory ($Name+'.png');$stream=[IO.File]::Create($path)
    try{$encoder.Save($stream)}finally{$stream.Dispose()}
}
function Set-TodayTrendLine([string]$Name,[string]$Text){(D $Name).Text=$Text;(D $Name).Visibility=$(if($Text){'Visible'}else{'Collapsed'})}
function Update-TodayTrend {
    # C: free-space trend (1.7): read-only over saved snapshots and checks (Modules\FreeSpaceTrend.psm1). Never writes.
    # A failure here only affects this card: it never stops a scan, a check or the rest of Today from showing.
    try{Show-TodayTrend}
    catch{
        $script:todayTrend=$null;try{Write-UiError ('Free-space trend: '+$_.Exception.ToString())}catch{}
        (D 'TodayChange').Text='Not available: the free-space trend could not be shown.'
        (D 'TodayTrendChart').Children.Clear();(D 'TodayTrendHeadline').Text='The free-space trend could not be shown';(D 'TodayTrendHeadline').Foreground='#172033';(D 'TodayTrendPeriod').Text='Nothing was changed. Details were saved locally.'
        foreach($n in 'TodayTrendValues','TodayTrendLast','TodayTrendGaps','TodayTrendSkipped'){Set-TodayTrendLine $n ''};(D 'TodayTrendChartPanel').Visibility='Collapsed'
    }
}
function Show-TodayTrend {
    $chart=D 'TodayTrendChart';$chart.Children.Clear()
    $trend=Get-FreeSpaceTrendFromHistory -HistoryDirectory $script:todayTrendHistory
    $script:todayTrend=$trend
    # The WHAT CHANGED tile summarises this same trend (until 1.7 it compared only the last two watched-folder checks,
    # which could contradict the trend card on the same page).
    (D 'TodayChange').Text=$trend.ShortText
    (D 'TodayTrendHeadline').Text=$trend.Headline;(D 'TodayTrendHeadline').Foreground=$(switch($trend.Direction){'Fell'{'#B42318'}'Rose'{'#18864B'}default{'#172033'}})
    (D 'TodayTrendPeriod').Text=$trend.PeriodText;Set-TodayTrendLine 'TodayTrendValues' $trend.ValuesText;Set-TodayTrendLine 'TodayTrendLast' $trend.LastText
    Set-TodayTrendLine 'TodayTrendGaps' $trend.GapText;Set-TodayTrendLine 'TodayTrendSkipped' $trend.SkippedText;(D 'TodayTrendNote').Text=$trend.Note
    if($trend.State -eq 'Empty'){(D 'TodayTrendChartPanel').Visibility='Collapsed';return}
    (D 'TodayTrendChartPanel').Visibility='Visible'
    # Dots are saved measurements; lines join only readings without a gap between them, so a gap is never drawn as measured.
    $brush=[Windows.Media.SolidColorBrush][Windows.Media.Color]::FromRgb(0x17,0x69,0xE0)
    foreach($segment in @(Get-FreeSpaceTrendSegments $trend -Width $chart.Width -Height $chart.Height)){
        $points=@($segment)
        if($points.Count -ge 2){$line=New-Object Windows.Shapes.Polyline;$line.Stroke=$brush;$line.StrokeThickness=2;foreach($p in $points){$line.Points.Add((New-Object Windows.Point $p.X,$p.Y))};[void]$chart.Children.Add($line)}
        foreach($p in $points){$dot=New-Object Windows.Shapes.Ellipse;$dot.Width=6;$dot.Height=6;$dot.Fill=$brush;[Windows.Controls.Canvas]::SetLeft($dot,$p.X-3);[Windows.Controls.Canvas]::SetTop($dot,$p.Y-3);[void]$chart.Children.Add($dot)}
    }
    $fmt={param($t)[TimeZoneInfo]::ConvertTimeFromUtc($t,[TimeZoneInfo]::Local).ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)}
    (D 'TodayTrendAxisStart').Text=& $fmt $trend.First.TimeUtc;(D 'TodayTrendAxisEnd').Text=$(if($trend.ReadingCount -ge 2){& $fmt $trend.Last.TimeUtc}else{''})
    (D 'TodayTrendLegend').Text=if($trend.GapCount){"Dots are saved measurements; higher means more free space. The line breaks where there is a gap of more than $($trend.GapDays) days."}else{'Dots are saved measurements; higher means more free space.'}
    [Windows.Automation.AutomationProperties]::SetName($chart,("Free-space chart. "+$trend.Headline+'. '+$trend.PeriodText))
}
function Update-TodayGrowth {
    # Top growing watched locations (1.7): read-only over the saved watched-folder checks (Modules\TopGrowers.psm1). Never writes.
    # A failure here only affects this card: it never stops a scan, a check or the rest of Today from showing.
    try{Show-TodayGrowth}
    catch{
        $script:todayGrowth=$null;try{Write-UiError ('Top growing locations: '+$_.Exception.ToString())}catch{}
        (D 'TodayGrowthHeadline').Text='Growing locations could not be shown';(D 'TodayGrowthPeriod').Text='Nothing was changed. Details were saved locally.';(D 'TodayGrowthNote').Text=''
        foreach($n in 'TodayGrowthDetail','TodayGrowthMore','TodayGrowthSmall','TodayGrowthSkipped','TodayGrowthAttrNote'){Set-TodayTrendLine $n ''};(D 'TodayGrowthRows').Visibility='Collapsed';$script:todayGrowthAttr=@()
    }
}
function Get-TodayGrowthAssociations {
    # Where the app-to-location associations come from (read-only, nothing new is collected): the program list loaded in this
    # session, else the newest saved program inventory (Reports\Maintenance-*). Result: Available + Associations + SourceText.
    $programs=$null;$text='';$key=''
    if($null -ne $script:todayGrowthPrograms){$programs=@($script:todayGrowthPrograms);$text='the program list';$key='seam:'+[Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($script:todayGrowthPrograms)}
    else{
        $session=$null;try{$session=@($script:programs)}catch{}
        if($session -and $session.Count){$programs=$session;$text='the program list loaded in this session';$key='session:'+[Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($script:programs)+':'+$session.Count}
        else{
            $inv=Read-LatestProgramInventory -ReportsDirectory $script:DataPaths.Reports
            if($inv.State -eq 'Read' -and @($inv.Programs).Count){$programs=@($inv.Programs);$text="the program inventory saved $($inv.TimeText)";$key='saved:'+$inv.Folder+':'+[Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($inv)}
        }
    }
    if($null -eq $programs){return [pscustomobject]@{Available=$false;Associations=@();SourceText=''}}
    # Mapping every program touches the disk (existence checks only), so it is reused for a minute.
    $c=$script:todayGrowthAssocCache;if($c -and $c.Key -eq $key -and ([datetime]::UtcNow-$c.At).TotalSeconds -lt 60){return $c.Value}
    $v=[pscustomobject]@{Available=$true;Associations=@(Get-ProgramAssociations $programs);SourceText=$text}
    $script:todayGrowthAssocCache=@{Key=$key;At=[datetime]::UtcNow;Value=$v};return $v
}
function Test-TodayGrowthFolderOpenable([string]$Path){
    # Open folder opens exactly the shown folder, and only a real folder that is not (under) a link.
    try{return ([IO.Directory]::Exists($Path) -and (Test-NoReparseAncestor $Path))}catch{return $false}
}
function Update-TodayGrowthOpenButtons([bool]$Busy=$false){
    # Open folder is offered only for a real folder that is not (under) a link. Set-ScanningState re-enables every companion
    # control when an operation ends, so it calls this again to reapply the rule; while an operation runs they stay disabled.
    $rows=@();if($script:todayGrowth){$rows=@($script:todayGrowth.Rows)}
    for($i=1;$i -le [math]::Min(3,$rows.Count);$i++){
        $r=$rows[$i-1];$open=D "TodayGrow${i}Open";$ok=Test-TodayGrowthFolderOpenable $r.Path;$open.IsEnabled=($ok -and -not $Busy)
        $open.ToolTip=$(if($ok){"Open $($r.Path) in File Explorer"}else{'Not available: the folder was not found or is a link (links are not followed).'})
    }
}
function Show-TodayGrowthAttribution($Rows) {
    # The Likely app label is an inference, so it sits in its own box under the measured numbers and is never part of them.
    $ctx=$null;if(@($Rows).Count){$ctx=Get-TodayGrowthAssociations}
    $results=@();$i=0
    foreach($r in @($Rows)){
        $i++;$a=$null;if($ctx -and $ctx.Available){$a=Get-GrowthAttribution $r $ctx.Associations};$results+=,$a
        $box=D "TodayGrow${i}AttrBox"
        if($a){$box.Visibility='Visible';(D "TodayGrow${i}Attr").Text=$a.Label;(D "TodayGrow${i}Evidence").Text=$a.Evidence;(D "TodayGrow${i}Attr").FontWeight=$(if($a.Status -eq 'Attributed'){'SemiBold'}else{'Normal'})}else{$box.Visibility='Collapsed';(D "TodayGrow${i}Attr").Text='';(D "TodayGrow${i}Evidence").Text=''}
        $open=D "TodayGrow${i}Open";$open.Tag=[string]$i;[Windows.Automation.AutomationProperties]::SetName($open,"Open folder: $($r.Name)")
        $row=D "TodayGrow$i";[Windows.Automation.AutomationProperties]::SetName($row,("$($r.Name), $($r.IncreaseText). $($r.DetailText)"+$(if($a){". $($a.Label) (inferred). $($a.Evidence)"}else{''})))
    }
    $script:todayGrowthAttr=@($results);Update-TodayGrowthOpenButtons (Test-AnyOperationActive)   # drawn during an operation: stay disabled until Set-ScanningState releases the lock
    if($ctx -and $ctx.Available){Set-TodayTrendLine 'TodayGrowthAttrNote' "Likely app labels are inferred from the app-to-location links App storage uses, taken from $($ctx.SourceText). They are not measured and not proof of cause; an app is named only when exactly one program is linked to the folder."}
    elseif($ctx){Set-TodayTrendLine 'TodayGrowthAttrNote' 'No application is named: no program inventory is available yet. Run the program inventory on the Programs page, then return here.'}
    else{Set-TodayTrendLine 'TodayGrowthAttrNote' ''}
}
function Show-TodayGrowth {
    $g=Get-TopGrowingLocationsFromHistory -HistoryDirectory $script:todayGrowthHistory
    $script:todayGrowth=$g
    (D 'TodayGrowthHeadline').Text=$g.Headline;(D 'TodayGrowthHeadline').Foreground=$(if($g.GrowerCount -gt 0){'#B42318'}else{'#172033'})
    Set-TodayTrendLine 'TodayGrowthPeriod' $g.PeriodText;Set-TodayTrendLine 'TodayGrowthDetail' $g.Detail;Set-TodayTrendLine 'TodayGrowthMore' $g.MoreText;Set-TodayTrendLine 'TodayGrowthSmall' $g.SmallChangesText;Set-TodayTrendLine 'TodayGrowthSkipped' $g.SkippedText
    (D 'TodayGrowthNote').Text=$g.Note
    $rows=@($g.Rows);(D 'TodayGrowthRows').Visibility=$(if($rows.Count){'Visible'}else{'Collapsed'})
    foreach($i in 1..3){
        $row=D "TodayGrow$i";if($i -gt $rows.Count){$row.Visibility='Collapsed';continue}
        $r=$rows[$i-1];$row.Visibility='Visible'
        (D "TodayGrow${i}Rank").Text=[string]$r.Rank;(D "TodayGrow${i}Name").Text=$r.Name;(D "TodayGrow${i}Path").Text=$r.Path;(D "TodayGrow${i}Path").ToolTip=$r.Path
        (D "TodayGrow${i}Detail").Text=$r.DetailText;(D "TodayGrow${i}Amount").Text=$r.AmountText
        [Windows.Automation.AutomationProperties]::SetName($row,("$($r.Name), $($r.IncreaseText). $($r.DetailText)"))
    }
    Show-TodayGrowthAttribution $rows   # after the measured rows are drawn; a failure here is caught by Update-TodayGrowth
}
foreach($openIndex in 1..3){(D "TodayGrow${openIndex}Open").Add_Click({
    $i=[int]$args[0].Tag;$rows=@($script:todayGrowth.Rows);if($i -lt 1 -or $i -gt $rows.Count){return};$path=[string]$rows[$i-1].Path
    if(-not (Test-TodayGrowthFolderOpenable $path)){& $script:todayNotify 'That folder was not found or is a link, so it was not opened. Links are never followed.' 'Open folder';return}
    try{& $script:todayOpenLocation $path $false}catch{& $script:todayNotify ('The folder could not be opened: '+$_.Exception.Message) 'Open folder'}
})}
function Update-Today {
    Update-TodayTrend;Update-TodayGrowth
    $summary=Get-TodaySummary $script:companionHistory
    (D 'TodayFree').Text=Format-CompanionSize $summary.Drive.Free;(D 'TodayHealth').Text=$summary.Health   # WHAT CHANGED is set by Update-TodayTrend
    (D 'TodayMonitor').Text=if($summary.MonitoringEnabled){'Enabled'}else{'Off'}
    if($summary.SnoozeUntilUtc){(D 'TodayMonitor').Text+=' / snoozed'}
    (D 'TodayChecked').Text='Last watched-folder check: '+$summary.LastChecked;(D 'TodayCoverage').Text=$summary.Coverage
    (D 'TodayRecommendations').ItemsSource=@($summary.Recommendations)
    $history=@($summary.History|Select-Object -Last 10|Sort-Object When -Descending|ForEach-Object{[pscustomobject]@{When=$_.When;FreeSize=(Format-CompanionSize $_.Free);AlertCount=$_.AlertCount}})
    (D 'TodayHistory').ItemsSource=$history
}
function Load-MonitorSettings {
    $settings=Read-QuietSettings $script:companionHistory
    $script:watchRows=@(Get-DefaultWatchDefinitions|ForEach-Object{[pscustomobject]@{Id=$_.Id;Name=$_.Name;Path=$_.Path;Selected=($_.Id -in $settings.WatchIds)}})
    (D 'MonitorWatches').ItemsSource=$script:watchRows
    (D 'MonitorInterval').Text=[string]$settings.IntervalHours;(D 'MonitorLowGB').Text=[string]$settings.LowFreeGB;(D 'MonitorLogGB').Text=[string]$settings.LogWarningGB;(D 'MonitorCacheGB').Text=[string]$settings.CacheWarningGB;(D 'MonitorGrowthGB').Text=[string]$settings.GrowthWarningGB;(D 'MonitorNotifications').IsChecked=[bool]$settings.Notifications
    (D 'MonitorState').Text=if($settings.Enabled){'Enabled - read-only scheduled checks'}else{'Off - no scheduled monitoring'}
    if($settings.SnoozeUntilUtc){(D 'MonitorState').Text+=' | Snoozed until '+$settings.SnoozeUntilUtc}
    # Settings copied from an earlier app folder can say 'on' while no task exists for this folder (tasks belong to one folder).
    if($settings.Enabled -and -not $script:IsSelfTest){try{if(-not (Get-QuietNativeTask (Get-QuietTaskName $PSScriptRoot))){(D 'MonitorState').Text='On in your earlier settings, but no monitoring task exists for this app folder yet. Save and enable to resume here, or Disable to turn it off.'}}catch{}}
}
function Get-MonitorFormSettings {
    [void](D 'MonitorWatches').CommitEdit([Windows.Controls.DataGridEditingUnit]::Cell,$true);[void](D 'MonitorWatches').CommitEdit([Windows.Controls.DataGridEditingUnit]::Row,$true)
    $settings=Read-QuietSettings $script:companionHistory
    # Only the schedule is edited here; warning thresholds are shared and edited on the Settings page (1.6.6).
    $value=0;if(-not [int]::TryParse((D 'MonitorInterval').Text,[ref]$value) -or $value -lt 1 -or $value -gt 24){throw 'Enter a check interval from 1 to 24 hours.'};$settings.IntervalHours=$value
    $settings.WatchIds=@($script:watchRows|Where-Object Selected|ForEach-Object Id);$settings.Notifications=[bool](D 'MonitorNotifications').IsChecked
    return $settings
}
function Update-AppStorageCleanupButton {
    # From Findings: shown only once the selected app's own measurement succeeded; hidden before, and after a failure, a cancellation or
    # a change of app. The Programs-page path keeps the button as before. The destination (Safe Cleanup) and its safeguards are unchanged.
    $show=(-not $script:storageFromFindings) -or ($null -ne $script:storageProgram -and [object]::ReferenceEquals($script:storageMeasuredOk,$script:storageProgram))
    (D 'AppStorageCleanup').Visibility=$(if($show){'Visible'}else{'Collapsed'})
}
function Set-AppStorageFailed([string]$Message){
    # A failed measurement keeps the app, its title and the Opened from Findings line; the results stay empty and Measure selected app can retry.
    (D 'AppStorageSummary').Text=$Message;(D 'AppStorageGrid').ItemsSource=@();$script:storageMeasuredOk=$null;Update-AppStorageCleanupButton
}
function Start-CompanionJob([string]$Mode='QuickCheck'){
    if(Test-AnyOperationActive){return}
    try{
        $script:companionMode=$Mode;$script:companionFolder=Join-Path $script:DataPaths.Reports ('Companion-'+(Get-Date -Format 'yyyyMMdd-HHmmss-fff'));[void][IO.Directory]::CreateDirectory($script:companionFolder)
        $worker=Join-Path $PSScriptRoot 'Companion-Worker.ps1'
        $arguments="-NoProfile -ExecutionPolicy Bypass -STA -File `"$worker`" -Mode $Mode -OutputDirectory `"$script:companionFolder`" -HistoryDirectory `"$script:companionHistory`""
        if($Mode -eq 'AppStorage'){
            if(-not $script:storageProgram){throw 'Select a program first.'}
            $programPath=Join-Path $script:companionFolder 'Program.json';Write-CompanionJson $programPath $script:storageProgram;$arguments+=" -ProgramFile `"$programPath`""
            (D 'AppStorageTitle').Text=([string]$script:storageProgram.Name).Trim();(D 'AppStorageSummary').Text='Measuring known locations...';(D 'AppStorageGrid').ItemsSource=@();$script:companionMeasured=$script:storageProgram;$script:storageMeasuredOk=$null;Update-AppStorageCleanupButton   # never show another app's rows under this one
        }
        $script:companionProcess=Start-Process powershell.exe -ArgumentList $arguments -WindowStyle Hidden -RedirectStandardError (Join-Path $script:companionFolder 'Error.txt') -RedirectStandardOutput (Join-Path $script:companionFolder 'Output.txt') -PassThru
        [void]$script:companionProcess.Handle;$script:companionStarted=Get-Date
        Set-ScanningState $true;(C 'CancelScan').IsEnabled=$false
        Start-Activity 'Companion' $(if($Mode -eq 'AppStorage'){'Measuring application storage'}else{'Checking watched locations'}) 'Starting a read-only check...' $true
        (D 'CancelCompanion').IsEnabled=$true;(D 'CancelAppStorage').IsEnabled=$true
        (D 'CompanionStatus').Text='Starting a read-only check...';$footer.Text='Read-only check running...';$companionTimer.Start()
    }catch{$companionTimer.Stop();if($script:companionProcess){try{if(-not $script:companionProcess.HasExited){Stop-Process -Id $script:companionProcess.Id -Force}}catch{};$script:companionProcess=$null}   # read-only worker: stopping it is allowed
        Set-ScanningState $false;Complete-Activity $_.Exception.Message 'Failed';Write-UiError $_.Exception.ToString();if($Mode -eq 'AppStorage'){Set-AppStorageFailed 'The measurement could not be started. Nothing was changed. Details were saved locally. Measure selected app to try again.'};if($CompanionSelfTest){$window.Tag='FAIL';$window.Close()}else{& $script:companionNotify $_.Exception.Message 'Unable to start check'}}
}
$companionTimer=New-Object Windows.Threading.DispatcherTimer;$companionTimer.Interval=[TimeSpan]::FromMilliseconds(700)
$companionTimer.Add_Tick({
    $appShown=$false   # set once this tick has shown the selected app's measured rows: a later failure must not wipe them
    try{
        if(-not $script:companionProcess){return};$process=$script:companionProcess;$process.Refresh()
        if(-not $process.HasExited){$text='Checking metadata...';$file=Join-Path $script:companionFolder 'Status.json';if(Test-Path -LiteralPath $file){try{$status=Get-Content -Raw $file|ConvertFrom-Json;$text=$status.Message;Update-Activity $text ([int]$status.Percent) $status.Updated}catch{}};$text+=' | Elapsed '+((Get-Date)-$script:companionStarted).ToString('hh\:mm\:ss');(D 'CompanionStatus').Text=$text;$footer.Text=$text;return}
        $companionTimer.Stop();$process.WaitForExit();if($null -eq $process.ExitCode -or $process.ExitCode -ne 0){$errorPath=Join-Path $script:companionFolder 'Failure.txt';throw $(if(Test-Path $errorPath){[string](Get-Content -Raw $errorPath)}else{'The check did not complete.'})}
        $result=Get-Content -Raw (Join-Path $script:companionFolder 'Result.json')|ConvertFrom-Json
        if($script:companionMode -eq 'AppStorage' -and (-not [object]::ReferenceEquals($script:companionMeasured,$script:storageProgram) -or [string]$(if($result.PSObject.Properties['ProgramId']){$result.ProgramId}) -ne [string]$(if($script:storageProgram.PSObject.Properties['Id']){$script:storageProgram.Id}))){(D 'AppStorageSummary').Text='The selected app changed during the measurement, so its results are not shown. Measure selected app to measure it.'}
        elseif($script:companionMode -eq 'AppStorage'){
            (D 'AppStorageGrid').ItemsSource=@($result.Rows)
            (D 'AppStorageSummary').Text=if($result.LocationsFound){"$($result.TotalSize) in known locations. Coverage: $(if($result.Complete){'complete within known locations'}else{'partial - limits/access errors'})."}else{'No known location was found. This does not mean the application uses no storage.'}
            (D 'AppStorageNotes').Text=$result.Notes;$script:storageMeasuredOk=$script:storageProgram;Update-AppStorageCleanupButton;$appShown=$true
        }
        $script:reportFolder=$script:companionFolder;Refresh-Reports;$script:companionProcess=$null;Set-ScanningState $false
        (D 'CancelCompanion').IsEnabled=$false;(D 'CancelAppStorage').IsEnabled=$false;(D 'AppStorageRefresh').IsEnabled=($null -ne $script:storageProgram)
        (D 'CompanionStatus').Text='Check complete. Nothing was removed.';$footer.Text='Read-only check complete';Complete-Activity 'Read-only check complete. Nothing was removed.';Update-Today
        if($CompanionSelfTest){
            if($script:companionPhase -eq 0){if(-not @($result.Rows).Count -or $result.TotalBytes -le 0){throw 'App storage fixture did not produce measured rows.'};Save-CompanionTestPreview 'ApplicationStorage';$script:companionPhase=1;Show-Page 7 'Today';Start-CompanionJob 'QuickCheck'}
            else{if(-not (Test-Path (Join-Path $script:companionHistory 'Quiet-State.json'))){throw 'Today baseline was not persisted.'};if((Read-QuietSettings $script:companionHistory).Enabled){throw 'A self-test must not enable monitoring.'};Save-CompanionTestPreview 'Today';Show-Page 8 'Quiet monitoring';Save-CompanionTestPreview 'Monitoring';$window.Tag='PASS';$window.Close()}
        }
    }catch{$companionTimer.Stop();if($script:companionProcess -and $script:companionProcess.HasExited){$script:companionProcess=$null};Set-ScanningState $false;Complete-Activity $_.Exception.Message 'Failed';Write-UiError ($_.Exception.ToString()+$_.ScriptStackTrace);$footer.Text='Check failed - see local diagnostics';if($script:companionMode -eq 'AppStorage' -and -not $appShown){Set-AppStorageFailed 'The measurement did not complete, so no sizes are shown. Nothing was changed. Details were saved locally. Measure selected app to try again.'};if($CompanionSelfTest){$window.Tag='FAIL';$window.Close()}else{& $script:companionNotify $_.Exception.Message 'Check failed'}}
})
foreach($name in @('CancelCompanion','CancelAppStorage')){(D $name).Add_Click({
    if($script:companionProcess){$companionTimer.Stop();if(-not $script:companionProcess.HasExited){Stop-Process -Id $script:companionProcess.Id -Force};$script:companionProcess=$null;Set-ScanningState $false;(D 'CancelCompanion').IsEnabled=$false;(D 'CancelAppStorage').IsEnabled=$false;(D 'CompanionStatus').Text='Read-only check cancelled.';if($script:companionMode -eq 'AppStorage'){(D 'AppStorageSummary').Text='Measurement cancelled. Nothing was removed. Measure selected app to try again.';$script:storageMeasuredOk=$null;Update-AppStorageCleanupButton};$footer.Text='Check cancelled';Complete-Activity 'Read-only check cancelled. Nothing was removed.' 'Cancelled'}
})}
(C 'NavToday').Add_Click({
    Update-Today;Show-Page 7 'Today'
    if($script:todayScan.State -eq 'Idle' -and (D 'TodayLastCleanup').Visibility -eq 'Visible'){$mainTabs.SelectedItem.Content.ScrollToTop()}
})
(C 'NavMonitoring').Add_Click({Load-MonitorSettings;Show-Page 8 'Quiet monitoring'})
(D 'TodayQuickCheck').Add_Click({Start-CompanionJob 'QuickCheck'})
(D 'CheckMonitorNow').Add_Click({Show-Page 7 'Today';Start-CompanionJob 'QuickCheck'})
(D 'TodayFullScan').Add_Click({Show-Page 0 'Full storage analysis'})
foreach($name in @('TodayReviewCleanup','AppStorageCleanup')){(D $name).Add_Click({Show-Page 2 'Safe Cleanup'})}
(D 'TodayEvidence').Add_Click({$s=Get-TodaySummary $script:companionHistory;$text="Last watched-folder check: $($s.LastChecked)`n$($s.Coverage)`n`n"+($s.Recommendations|ForEach-Object{"$($_.Title)`n$($_.Evidence)`nPath: $($_.Path)`nAction: $($_.Action)`n"}|Out-String);[void](Show-MaintenanceReview 'Today - recommendation evidence' $text -ReadOnly)})
(D 'AppStoragePrograms').Add_Click({Clear-AppStorageOrigin;Show-Page 5 'Installed Programs'})
(D 'AppStorageRefresh').Add_Click({Start-CompanionJob 'AppStorage'})
(M 'ViewAppStorage').Add_Click({$script:storageProgram=(M 'ProgramsGrid').SelectedItem;if($script:storageProgram){Clear-AppStorageOrigin;Show-Page 9 'Application storage';Start-CompanionJob 'AppStorage'}})
# ---- Findings -> App storage (Scan-to-action increment 2) -------------------------------------------------------------------
# View app storage is offered only when the selected finding's path matches exactly ONE program in the newest saved program inventory,
# by the same rules as Today's Likely app (Get-FindingAppTarget in Modules\GrowthAttribution.psm1). It carries that program's inventory
# id and record. The click re-reads the inventory, re-runs the match and opens App storage with the app selected. It is read-only:
# it starts no measurement, scan, cleanup or uninstall; Measure selected app runs the existing measurement when the user clicks it.
$script:findingsAppTarget=$null;$script:findingsAssocCache=$null;$script:appStorageDefaultNotes=(D 'AppStorageNotes').Text
function Get-FindingsInventoryContext([bool]$Fresh=$false){
    # The newest saved inventory and its associations. Mapping touches the disk (existence checks only, about 3 ms per program), so
    # while rows are selected it is reused until a different inventory is saved; the click always maps again ($Fresh) and re-checks.
    # (Review finding: a 60-second expiry made arrowing through rows stall every minute on large inventories.)
    # -NewestOnly: unlike Today, Findings does not fall back to an older inventory when the newest one cannot be read (owner, 2026-11-23).
    $inv=Read-LatestProgramInventory -ReportsDirectory $script:DataPaths.Reports -NewestOnly
    if($inv.State -ne 'Read'){return [pscustomobject]@{Inventory=$inv;Associations=$null}}
    $key=$inv.Folder+':'+[Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($inv);$c=$script:findingsAssocCache
    if(-not $Fresh -and $c -and $c.Key -eq $key){return [pscustomobject]@{Inventory=$inv;Associations=$c.Value}}
    $assoc=@(Get-ProgramAssociations $inv.Programs);$script:findingsAssocCache=@{Key=$key;At=[datetime]::UtcNow;Value=$assoc}
    return [pscustomobject]@{Inventory=$inv;Associations=$assoc}
}
function Get-SelectedFindingRow {
    # The selected row only while it is one of the current scan's findings (a new scan replaces them).
    $row=$findingsGrid.SelectedItem;if($null -eq $row -or $row -is [string] -or -not $row.PSObject.Properties['Path']){return $null}
    foreach($r in @($script:allRows)){if([object]::ReferenceEquals($r,$row)){return $row}};return $null
}
function Set-FindingsAppStorageNote([string]$Text,[bool]$Refresh=$false){
    $n=C 'FindingsAppStorageNote';$n.Text=$Text;$n.ToolTip=$(if($Text){$Text}else{$null});$n.Visibility=$(if($Text){'Visible'}else{'Collapsed'})
    $r=C 'FindingsRefreshInventory';$r.Visibility=$(if($Refresh){'Visible'}else{'Collapsed'});$r.IsEnabled=(-not (Test-AnyOperationActive))
}
function Test-FindingsRefreshAction($Target){return ($null -ne $Target -and $Target.PSObject.Properties['Action'] -and $Target.Action -eq 'RefreshInventory')}
function Update-FindingsAppStorageButton([bool]$Busy=$false,[switch]$Reapply){
    # -Reapply (from Set-ScanningState): only re-sets IsEnabled from the target computed at selection, without mapping the inventory
    # again at the start and end of every operation. The click re-checks everything anyway.
    $button=C 'FindingsAppStorage'
    if($Reapply){$button.IsEnabled=(-not $Busy -and $null -ne $script:findingsAppTarget -and $script:findingsAppTarget.State -eq 'Ready' -and $null -ne (Get-SelectedFindingRow));(C 'FindingsRefreshInventory').IsEnabled=(-not $Busy);return}
    try{
        $row=Get-SelectedFindingRow
        if($null -eq $row){$script:findingsAppTarget=$null;$button.IsEnabled=$false;Set-FindingsAppStorageNote '';return}
        $ctx=Get-FindingsInventoryContext
        $t=Get-FindingAppTarget -Path ([string]$row.Path) -Inventory $ctx.Inventory -Associations $ctx.Associations;$script:findingsAppTarget=$t
        if($t.State -eq 'Ready'){$button.IsEnabled=(-not $Busy);Set-FindingsAppStorageNote "$($t.App), identified from the saved program inventory.";$button.ToolTip="Open Application storage with $($t.App) selected. Nothing is measured until you choose Measure selected app."}
        else{$button.IsEnabled=$false;Set-FindingsAppStorageNote $t.Message (Test-FindingsRefreshAction $t);$button.ToolTip='Select a finding whose folder matches exactly one app in the saved program inventory.'}
    }catch{$script:findingsAppTarget=$null;$button.IsEnabled=$false;Set-FindingsAppStorageNote 'No single app could be identified for this folder.';try{Write-UiError ('View app storage: '+$_.Exception.ToString())}catch{}}
}
function Clear-AppStorageOrigin {$o=D 'AppStorageOrigin';$o.Text='';$o.ToolTip=$null;$o.Visibility='Collapsed';$script:storageFromFindings=$false;Update-AppStorageCleanupButton}
function Open-AppStorageFromFindings($Target){
    # Navigation and selection only. The previous app's results are cleared so the new selection never shows another app's measurements.
    $script:storageProgram=$Target.Program;$script:storageFromFindings=$true;$script:storageMeasuredOk=$null;Update-AppStorageCleanupButton
    (D 'AppStorageGrid').ItemsSource=@();(D 'AppStorageTitle').Text=$Target.App
    $o=D 'AppStorageOrigin';$o.Text='Opened from Findings '+[char]0xB7+' '+(Format-PathLeadingEllipsis $Target.Path 70);$o.ToolTip=$Target.Path;$o.Visibility='Visible'
    (D 'AppStorageSummary').Text='Measure this app to see the sizes of its known storage locations.';(D 'AppStorageNotes').Text=$script:appStorageDefaultNotes
    (D 'AppStorageRefresh').IsEnabled=(-not (Test-AnyOperationActive))
    if(-not $script:activity.Active){(C 'ActivityPanel').Visibility='Collapsed'}   # an earlier "Finished" panel is not about this app
    Show-Page 9 'Application storage'
}
$findingsGrid.Add_SelectionChanged({Update-FindingsAppStorageButton (Test-AnyOperationActive)})
# Coming back to Findings re-evaluates the selected row (review finding: after refreshing the inventory in Installed Programs the old refusal stayed).
(C 'NavFindings').Add_Click({Update-FindingsAppStorageButton (Test-AnyOperationActive)})
(C 'FindingsRefreshInventory').Add_Click({if(-not (Test-AnyOperationActive)){(C 'NavPrograms').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))}})   # opens Installed Programs; refreshing stays the user's choice there
(C 'FindingsAppStorage').Add_Click({
    if(Test-AnyOperationActive){return}
    try{
        $earlier=$script:findingsAppTarget;$row=Get-SelectedFindingRow;$fresh=$null
        if($row){$window.Cursor=[Windows.Input.Cursors]::Wait;try{$ctx=Get-FindingsInventoryContext $true;$fresh=Get-FindingAppTarget -Path ([string]$row.Path) -Inventory $ctx.Inventory -Associations $ctx.Associations}finally{$window.Cursor=$null}}
        $why=Test-FindingAppTargetCurrent $earlier $fresh
        if($why){$script:findingsAppTarget=$fresh;(C 'FindingsAppStorage').IsEnabled=($null -ne $fresh -and $fresh.State -eq 'Ready');Set-FindingsAppStorageNote $why (Test-FindingsRefreshAction $fresh);return}   # stay on Findings
        Open-AppStorageFromFindings $fresh
    }catch{try{Write-UiError ('View app storage: '+$_.Exception.ToString())}catch{};(C 'FindingsAppStorage').IsEnabled=$false;Set-FindingsAppStorageNote 'Application storage could not be opened for this folder. Nothing was changed.'}
})
(D 'EnableMonitor').Add_Click({
    try{
        $settings=Get-MonitorFormSettings
        $details="Enable a limited-permission Windows scheduled task every $($settings.IntervalHours) hours while signed in?`n`nRead-only checks: $($settings.WatchIds -join ', ')`nNo cleanup, uninstall or network calls. Only new/escalated threshold alerts notify. The first scheduled run begins in about five minutes.`n`nApplication folder: $PSScriptRoot`nData folder: $($script:DataPaths.DataRoot)"
        if(-not(Show-MaintenanceReview 'Enable quiet monitoring' $details)){return}
        $settings.SnoozeUntilUtc='';Set-QuietSchedule $PSScriptRoot $script:companionHistory $settings $true -Confirm:$false
        Load-MonitorSettings;Update-Today
    }catch{[Windows.MessageBox]::Show($_.Exception.Message,'Monitoring could not be enabled')}
})
(D 'DisableMonitor').Add_Click({try{$settings=Read-QuietSettings $script:companionHistory;Set-QuietSchedule $PSScriptRoot $script:companionHistory $settings $false -Confirm:$false;Load-MonitorSettings;Update-Today}catch{[Windows.MessageBox]::Show($_.Exception.Message,'Monitoring could not be disabled')}})
(D 'SnoozeMonitor').Add_Click({try{$settings=Read-QuietSettings $script:companionHistory;$settings.SnoozeUntilUtc=[datetime]::UtcNow.AddHours(24).ToString('o');Write-CompanionJson (Join-Path $script:companionHistory 'Quiet-Settings.json') $settings;Load-MonitorSettings;Update-Today}catch{[Windows.MessageBox]::Show($_.Exception.Message,'Snooze failed')}})
$window.Add_Closing({param($sender,$e) if($e.Cancel){return};if($script:companionProcess -and -not $script:companionProcess.HasExited){$companionTimer.Stop();Stop-Process -Id $script:companionProcess.Id -Force}})
Load-MonitorSettings;Update-Today
if($CompanionSelfTest){$window.Add_ContentRendered({
    if($mainTabs.SelectedIndex -ne 7 -or $window.WindowState -ne [Windows.WindowState]::Maximized){throw 'Startup must display Today maximized.'}
    if(-not $SelfTestTarget){throw 'Provide a nonempty fixture folder using -SelfTestTarget.'}
    $script:storageProgram=[pscustomobject]@{Id='CompanionFixture';Name='CDSA storage fixture';Publisher='Fixture';InstallLocation=$SelfTestTarget;Kind='Desktop'}
    Show-Page 9 'Application storage';Start-CompanionJob 'AppStorage'
    if((C 'StartScan').IsEnabled -or (D 'TodayQuickCheck').IsEnabled -or -not (D 'CancelAppStorage').IsEnabled){throw 'Companion operation lock/cancel state is incorrect.'}
    if((C 'ActivityPanel').Visibility -ne 'Visible' -or -not (C 'CancelActivity').IsEnabled -or -not (C 'ActivityProgress').IsIndeterminate){throw 'A running companion check must show pinned progress and global cancellation.'}
    Save-CompanionTestPreview 'ApplicationStorage-Running'
})}
