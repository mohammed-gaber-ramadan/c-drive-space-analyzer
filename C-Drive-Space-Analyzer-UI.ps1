#requires -Version 5.1
param([switch]$SelfTest,[string]$SelfTestTarget,[switch]$MaintenanceSelfTest,[switch]$MaintenanceCancelSelfTest,[switch]$CompanionSelfTest,[switch]$ProgressSelfTest,[switch]$CleanupSelfTest,[switch]$CleanupRestartSelfTest,[switch]$SettingsSelfTest,[switch]$TodayScanSelfTest,[switch]$TodayTrendSelfTest,[switch]$TodayGrowthSelfTest,[switch]$FindingsAppStorageSelfTest)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Xaml

$enginePath=Join-Path $PSScriptRoot 'C-Drive-Space-Analyzer.ps1'
. $enginePath -LibraryMode

# Per-user data folder and shared settings (1.6.6, Modules\AppData.psm1). Self-tests never touch the real data folder:
# without an explicit CDSA_DATA_ROOT they get a disposable one, and they do not import the app folder's data.
$script:IsSelfTest=[bool]($SelfTest -or $MaintenanceSelfTest -or $MaintenanceCancelSelfTest -or $CompanionSelfTest -or $ProgressSelfTest -or $CleanupSelfTest -or $CleanupRestartSelfTest -or $SettingsSelfTest -or $TodayScanSelfTest -or $TodayTrendSelfTest -or $TodayGrowthSelfTest -or $FindingsAppStorageSelfTest)
if($script:IsSelfTest -and -not $env:CDSA_DATA_ROOT){$env:CDSA_DATA_ROOT=Join-Path $env:TEMP ('CDSA-SelfTest-'+[guid]::NewGuid().ToString('N'))}
$script:AppVersion=(Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'Version.json')|ConvertFrom-Json).Version
$script:DataPaths=Invoke-StartupDataMaintenance -AppDirectory $PSScriptRoot -AppVersion $script:AppVersion -NoMigration:$script:IsSelfTest
$script:SharedSettings=Get-AnalyzerSettings

[xml]$xaml=@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
 Title="C Drive Space Analyzer" Width="1380" Height="850" MinWidth="1080" MinHeight="700" WindowStartupLocation="CenterScreen" WindowState="Maximized"
 Background="#F3F6FA" FontFamily="Segoe UI" Foreground="#172033">
 <Window.Resources>
  <SolidColorBrush x:Key="Primary" Color="#1769E0"/><SolidColorBrush x:Key="Navy" Color="#12213A"/>
  <Style TargetType="Button" x:Key="PrimaryButton"><Setter Property="Background" Value="{StaticResource Primary}"/><Setter Property="Foreground" Value="White"/><Setter Property="BorderThickness" Value="0"/><Setter Property="Padding" Value="18,10"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button"><Border Background="{TemplateBinding Background}" CornerRadius="7" Padding="{TemplateBinding Padding}"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border></ControlTemplate></Setter.Value></Setter><Style.Triggers><Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.4"/><Setter Property="Cursor" Value="Arrow"/></Trigger></Style.Triggers></Style>
  <Style TargetType="Button" x:Key="SecondaryButton" BasedOn="{StaticResource PrimaryButton}"><Setter Property="Background" Value="#E7EFFB"/><Setter Property="Foreground" Value="#1455B3"/></Style>
  <Style TargetType="Button" x:Key="NavButton"><Setter Property="Background" Value="Transparent"/><Setter Property="Foreground" Value="#C9D6E8"/><Setter Property="HorizontalContentAlignment" Value="Left"/><Setter Property="BorderThickness" Value="0"/><Setter Property="Padding" Value="18,13"/><Setter Property="Margin" Value="10,3"/><Setter Property="FontSize" Value="14"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button"><Border Background="{TemplateBinding Background}" Padding="{TemplateBinding Padding}" CornerRadius="6"><ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"/></Border></ControlTemplate></Setter.Value></Setter><Style.Triggers><Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.55"/><Setter Property="Cursor" Value="Arrow"/></Trigger></Style.Triggers></Style>
  <Style TargetType="Border" x:Key="Card"><Setter Property="Background" Value="White"/><Setter Property="CornerRadius" Value="12"/><Setter Property="Padding" Value="20"/><Setter Property="Margin" Value="0,0,16,16"/><Setter Property="Effect"><Setter.Value><DropShadowEffect BlurRadius="12" ShadowDepth="1" Opacity="0.09"/></Setter.Value></Setter></Style>
  <Style TargetType="DataGrid"><Setter Property="Background" Value="White"/><Setter Property="BorderThickness" Value="0"/><Setter Property="GridLinesVisibility" Value="Horizontal"/><Setter Property="HorizontalGridLinesBrush" Value="#E9EEF5"/><Setter Property="RowHeight" Value="38"/><Setter Property="HeadersVisibility" Value="Column"/><Setter Property="AutoGenerateColumns" Value="False"/><Setter Property="IsReadOnly" Value="True"/><Setter Property="SelectionMode" Value="Single"/><Setter Property="SelectionUnit" Value="FullRow"/></Style>
  <Style TargetType="DataGridColumnHeader"><Setter Property="Background" Value="#EEF3F9"/><Setter Property="Foreground" Value="#526277"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Padding" Value="10"/><Setter Property="BorderThickness" Value="0"/></Style>
  <Style TargetType="TextBox"><Setter Property="Padding" Value="10,8"/><Setter Property="BorderBrush" Value="#CDD7E5"/><Setter Property="BorderThickness" Value="1"/></Style>
 </Window.Resources>
 <Grid>
  <Grid.ColumnDefinitions><ColumnDefinition Width="230"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
  <Border Grid.Column="0" Background="{StaticResource Navy}"><Grid><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
   <StackPanel Margin="20,25,15,20"><TextBlock Text="C DRIVE" FontSize="22" FontWeight="Bold" Foreground="White"/><TextBlock Text="SPACE ANALYZER" FontSize="12" Foreground="#78A9EC" FontWeight="SemiBold"/></StackPanel>
<StackPanel Grid.Row="1"><Button Name="NavToday" Content="Today" Style="{StaticResource NavButton}"/><Button Name="NavOverview" Content="Full storage analysis" Style="{StaticResource NavButton}"/><Button Name="NavFindings" Content="Findings" Style="{StaticResource NavButton}"/><Button Name="NavCleanup" Content="Safe Cleanup" Style="{StaticResource NavButton}"/><Button Name="NavPrograms" Content="Installed Programs" Style="{StaticResource NavButton}"/><Button Name="NavLeftovers" Content="Temp Files and Leftovers" Style="{StaticResource NavButton}"/><Button Name="NavMonitoring" Content="Quiet monitoring" Style="{StaticResource NavButton}"/><Button Name="NavReports" Content="Reports &amp; History" Style="{StaticResource NavButton}"/><Button Name="NavSettings" Content="Settings" Style="{StaticResource NavButton}"/><Button Name="NavAbout" Content="About" Style="{StaticResource NavButton}"/></StackPanel>
   <StackPanel Grid.Row="2" Margin="20"><TextBlock Text="LOCAL &amp; PRIVATE" Foreground="#65D49B" FontWeight="SemiBold"/><TextBlock Text="No data leaves this PC" Foreground="#96A8C0" FontSize="11" Margin="0,4,0,0"/></StackPanel>
  </Grid></Border>
  <Grid Grid.Column="1"><Grid.RowDefinitions><RowDefinition Height="72"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="42"/></Grid.RowDefinitions>
   <Border Background="White" BorderBrush="#E4EAF2" BorderThickness="0,0,0,1"><Grid Margin="26,0"><TextBlock Name="PageTitle" Text="Overview" FontSize="24" FontWeight="SemiBold" VerticalAlignment="Center"/><StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center"><Button Name="OpenReportsTop" Content="Open reports" Style="{StaticResource SecondaryButton}" Margin="0,0,10,0"/><Button Name="StartScanTop" Content="Start new scan" Style="{StaticResource PrimaryButton}"/></StackPanel></Grid></Border>
   <Border Name="ActivityPanel" Grid.Row="1" Visibility="Collapsed" Background="#EDF4FF" BorderBrush="#CDDDF4" BorderThickness="0,0,0,1" Padding="26,14"><Grid><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
    <StackPanel><Grid><TextBlock Name="ActivityTitle" FontSize="17" FontWeight="SemiBold"/><TextBlock Name="ActivityPercent" HorizontalAlignment="Right" Foreground="#1455B3" FontWeight="SemiBold"/></Grid><TextBlock Name="ActivityMessage" TextWrapping="Wrap" TextTrimming="CharacterEllipsis" MaxHeight="60" Margin="0,5,0,8" ToolTip="{Binding Text,RelativeSource={RelativeSource Self}}"/><ProgressBar Name="ActivityProgress" Height="9" Minimum="0" Maximum="100" Foreground="#1769E0"/><ProgressBar Name="ActivityPulse" Height="2" IsIndeterminate="True" Foreground="#7DA9EB" Margin="0,3,0,0"/><Grid Margin="0,6,0,0"><Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions><TextBlock Name="ActivityElapsed" FontWeight="SemiBold" Foreground="#526277"/><TextBlock Name="ActivityHealth" Grid.Column="1" Margin="18,0,0,0" Foreground="#627188" TextWrapping="Wrap"/></Grid></StackPanel>
    <StackPanel Grid.Column="1" VerticalAlignment="Center" Margin="22,0,0,0"><Button Name="CancelActivity" Content="Cancel scan" Style="{StaticResource SecondaryButton}"/><Button Name="DismissActivity" Content="Dismiss" Visibility="Collapsed" Style="{StaticResource SecondaryButton}"/></StackPanel>
   </Grid></Border>
   <TabControl Name="MainTabs" Grid.Row="2" Background="Transparent" BorderThickness="0"><TabControl.Resources><Style TargetType="TabItem"><Setter Property="Visibility" Value="Collapsed"/></Style></TabControl.Resources>
    <TabItem><ScrollViewer Name="AnalysisScroll" VerticalScrollBarVisibility="Auto"><StackPanel Margin="26">
     <TextBlock Text="C: drive status" FontSize="16" FontWeight="SemiBold" Margin="0,0,0,14"/>
     <UniformGrid Columns="4"><Border Style="{StaticResource Card}"><StackPanel><TextBlock Text="CAPACITY" Foreground="#6C7B90"/><TextBlock Name="CapacityText" Text="-" FontSize="25" FontWeight="Bold" Margin="0,8,0,0"/></StackPanel></Border><Border Style="{StaticResource Card}"><StackPanel><TextBlock Text="USED" Foreground="#6C7B90"/><TextBlock Name="UsedText" Text="-" FontSize="25" FontWeight="Bold" Margin="0,8,0,0"/></StackPanel></Border><Border Style="{StaticResource Card}"><StackPanel><TextBlock Text="FREE" Foreground="#6C7B90"/><TextBlock Name="FreeText" Text="-" FontSize="25" FontWeight="Bold" Margin="0,8,0,0"/></StackPanel></Border><Border Style="{StaticResource Card}"><StackPanel><TextBlock Text="DRIVE HEALTH" Foreground="#6C7B90"/><TextBlock Name="HealthText" Text="-" FontSize="25" FontWeight="Bold" Margin="0,8,0,0"/></StackPanel></Border></UniformGrid>
     <Border Style="{StaticResource Card}" Margin="0,4,0,16"><StackPanel><TextBlock Text="Run a storage diagnosis" FontSize="19" FontWeight="SemiBold"/><TextBlock Text="Analyze what fills C:, identify abnormal growth, and surface safe cleanup opportunities." Foreground="#627188" Margin="0,6,0,18"/>
      <WrapPanel><CheckBox Name="ExhaustiveCheck" Content="Exhaustive full C: folder tree" Margin="0,0,28,12" VerticalAlignment="Center"/><TextBlock Text="Drill-down depth" VerticalAlignment="Center" Margin="0,0,8,12"/><ComboBox Name="DepthCombo" Width="70" SelectedIndex="2" Margin="0,0,28,12" HorizontalContentAlignment="Center" VerticalContentAlignment="Center"><ComboBoxItem Content="1" HorizontalContentAlignment="Center"/><ComboBoxItem Content="2" HorizontalContentAlignment="Center"/><ComboBoxItem Content="3" HorizontalContentAlignment="Center"/><ComboBoxItem Content="4" HorizontalContentAlignment="Center"/><ComboBoxItem Content="5" HorizontalContentAlignment="Center"/></ComboBox><TextBlock Text="Minimum folder (MB)" VerticalAlignment="Center" Margin="0,0,8,12"/><TextBox Name="MinSizeText" Text="100" Width="90" Margin="0,0,0,12"/></WrapPanel>
      <StackPanel Orientation="Horizontal"><Button Name="StartScan" Content="Start analysis" Style="{StaticResource PrimaryButton}" Margin="0,0,10,0"/><Button Name="CancelScan" Content="Cancel" Style="{StaticResource SecondaryButton}" IsEnabled="False"/></StackPanel>
      <Grid Margin="0,20,0,8"><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="70"/></Grid.ColumnDefinitions><ProgressBar Name="ScanProgress" Height="10" Minimum="0" Maximum="100" Foreground="{StaticResource Primary}"/><TextBlock Name="PercentText" Grid.Column="1" Text="0%" HorizontalAlignment="Right" FontWeight="SemiBold" Foreground="#1769E0"/></Grid><TextBlock Name="ScanStatus" Text="Ready to scan." Foreground="#627188"/><TextBlock Name="HeartbeatText" Text="" Foreground="#8795A8" FontSize="11" Margin="0,4,0,0"/>
     </StackPanel></Border>
     <Border Style="{StaticResource Card}"><StackPanel><TextBlock Text="Latest diagnosis" FontSize="18" FontWeight="SemiBold"/><TextBlock Name="DiagnosisText" Text="Run an analysis to see why C: is full." TextWrapping="Wrap" FontSize="14" Margin="0,12,0,0"/></StackPanel></Border>
    </StackPanel></ScrollViewer></TabItem>
    <TabItem><Grid Margin="26"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions><Grid Margin="0,0,0,14"><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="220"/></Grid.ColumnDefinitions><TextBlock Text="All measured storage findings" FontSize="19" FontWeight="SemiBold"/><StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center" Margin="12,0,10,0"><TextBlock Name="FindingsAppStorageNote" Text="" Visibility="Collapsed" MaxWidth="420" TextWrapping="Wrap" VerticalAlignment="Center" Foreground="#627188"/><Button Name="FindingsRefreshInventory" Content="Open Installed Programs" Style="{StaticResource SecondaryButton}" Margin="10,0,0,0" Visibility="Collapsed" ToolTip="Open Installed Programs, where the program inventory can be refreshed."/></StackPanel><Button Name="FindingsAppStorage" Grid.Column="2" Content="View app storage" Style="{StaticResource SecondaryButton}" Margin="0,0,10,0" IsEnabled="False" ToolTip="Select a finding whose folder matches exactly one app in the saved program inventory."/><TextBox Name="SearchBox" Grid.Column="3" Text="" ToolTip="Search paths, categories, or safety labels"/></Grid><DataGrid Name="FindingsGrid" Grid.Row="1"><DataGrid.Columns><DataGridTextColumn Header="Size" Binding="{Binding Size}" Width="90"/><DataGridTextColumn Header="Safety" Binding="{Binding Safety}" Width="145"/><DataGridTextColumn Header="Source" Binding="{Binding Source}" Width="150"/><DataGridTextColumn Header="Category" Binding="{Binding Category}" Width="170"/><DataGridTextColumn Header="Path" Binding="{Binding Path}" Width="*"/><DataGridTextColumn Header="Cleanup" Binding="{Binding CleanupEligible}" Width="85"/></DataGrid.Columns></DataGrid></Grid></TabItem>
    <TabItem><Grid Margin="26"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions><StackPanel><TextBlock Text="Safe Cleanup" FontSize="21" FontWeight="SemiBold"/><TextBlock Text="Only recognized rebuildable caches, temporary data, crash dumps, and diagnostic logs appear here. Tick one or more items, or choose Clean All, then review the combined confirmation." Foreground="#627188" Margin="0,6,0,16"/></StackPanel><Border Name="CleanupResultsHost" Grid.Row="1"/><DataGrid Name="CleanupGrid" Grid.Row="2" IsReadOnly="False" SelectionMode="Extended"><DataGrid.Columns><DataGridCheckBoxColumn Header="Select" Binding="{Binding Selected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}" Width="65"/><DataGridTextColumn Header="Size" Binding="{Binding Size}" Width="100" IsReadOnly="True"/><DataGridTextColumn Header="Category" Binding="{Binding Category}" Width="190" IsReadOnly="True"/><DataGridTextColumn Header="Path" Binding="{Binding Path}" Width="*" IsReadOnly="True"/><DataGridTextColumn Header="Recommendation" Binding="{Binding Recommendation}" Width="340" IsReadOnly="True"/></DataGrid.Columns></DataGrid><Grid Name="CleanupActions" Grid.Row="3" Margin="0,14,0,0"><Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions><Button Name="SelectAllCleanup" Content="Select all" Style="{StaticResource SecondaryButton}" Margin="0,0,8,0"/><Button Name="ClearCleanupSelection" Grid.Column="1" Content="Clear selection" Style="{StaticResource SecondaryButton}" Margin="0,0,8,0"/><Button Name="CleanSelected" Grid.Column="2" Content="Review and clean selected" Style="{StaticResource PrimaryButton}" IsEnabled="False" Margin="0,0,8,0"/><Button Name="CleanAll" Grid.Column="3" Content="Review and clean all" Style="{StaticResource PrimaryButton}" IsEnabled="False"/><TextBlock Name="CleanupSummary" Grid.Column="4" Text="No cleanup-eligible items loaded." TextWrapping="Wrap" VerticalAlignment="Center" Margin="16,0,0,0" Foreground="#627188"/></Grid></Grid></TabItem>
    <TabItem><Grid Margin="26"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions><StackPanel Orientation="Horizontal"><TextBlock Text="Reports &amp; scan history" FontSize="21" FontWeight="SemiBold"/><Button Name="RefreshReports" Content="Refresh" Style="{StaticResource SecondaryButton}" Margin="20,0,0,0"/></StackPanel><ListBox Name="ReportsList" Grid.Row="1" Margin="0,18,0,0" BorderThickness="0" Background="White" FontSize="14"/></Grid></TabItem>
    <TabItem><StackPanel Margin="40" MaxWidth="700" HorizontalAlignment="Left"><TextBlock Text="C Drive Space Analyzer" FontSize="28" FontWeight="Bold"/><TextBlock Name="AboutVersion" Foreground="#1769E0" FontWeight="SemiBold" Margin="0,4,0,24"/><TextBlock Text="A local Windows 11 storage diagnostic and controlled safe-cleanup utility." FontSize="16" TextWrapping="Wrap"/><Border Background="#EAF3FF" CornerRadius="9" Padding="18" Margin="0,24,0,0"><TextBlock Text="Analysis is read-only. Cleanup never starts automatically, works only through narrow known-safe handlers, and always requires confirmation." TextWrapping="Wrap"/></Border><TextBlock Text="Privacy" FontSize="18" FontWeight="SemiBold" Margin="0,28,0,8"/><TextBlock Text="Default scans stay local. Shortcut and exact app registry metadata are inspected for the requested cleanup workflow. The optional confirmed WinGet update query may contact its public source. Backups and reports stay on this computer." TextWrapping="Wrap"/></StackPanel></TabItem>
   </TabControl>
   <Border Grid.Row="3" Background="White" BorderBrush="#E4EAF2" BorderThickness="0,1,0,0"><TextBlock Name="FooterStatus" Text="Ready - Local-only analysis" VerticalAlignment="Center" Margin="26,0" Foreground="#627188"/></Border>
  </Grid>
 </Grid>
</Window>
'@

$reader=New-Object System.Xml.XmlNodeReader $xaml
$window=[Windows.Markup.XamlReader]::Load($reader)
function C([string]$name){$control=$window.FindName($name);if($null -eq $control){throw "Required UI control was not found: $name"};return $control}

$mainTabs=C 'MainTabs';$pageTitle=C 'PageTitle';$findingsGrid=C 'FindingsGrid';$cleanupGrid=C 'CleanupGrid';$scanProgress=C 'ScanProgress';$scanStatus=C 'ScanStatus';$footer=C 'FooterStatus';$percentText=C 'PercentText';$heartbeatText=C 'HeartbeatText'
$script:scanProcess=$null;$script:scanOrigin='Full';$script:scanFolder=$null;$script:progressFile=$null;$script:errorFile=$null;$script:outputFile=$null;$script:scanStarted=$null;$script:lastProgressUpdate=$null;$script:maxProgress=0;$script:allRows=@();$script:safeRows=@();$script:reportFolder=$null
$script:maintenanceControls=@{};$script:maintenanceProcess=$null;$script:companionControls=@{};$script:companionProcess=$null;$script:cleanupProcess=$null
# One shared lock: no new operation starts while any background worker (scan, maintenance, companion, Safe Cleanup) runs.
$script:cleanupBusy=$false
function Test-AnyOperationActive {if($script:cleanupBusy){return $true};foreach($process in @($script:scanProcess,$script:maintenanceProcess,$script:companionProcess,$script:cleanupProcess)){if($process -and -not $process.HasExited){return $true}};return $false}
. (Join-Path $PSScriptRoot 'Activity-UI.ps1')

function Update-DriveCards {
 $d=Get-PSDrive C;[int64]$cap=$d.Used+$d.Free;$pct=if($cap){[math]::Round($d.Free/$cap*100,1)}else{0}
 (C 'CapacityText').Text=Format-Size $cap;(C 'UsedText').Text=Format-Size $d.Used;(C 'FreeText').Text=Format-Size $d.Free
 # Shared warning thresholds (Settings page); defaults keep the earlier 10 GB critical / 20 GB low colours.
 $critical=[double]$script:SharedSettings.LowFreeSpaceGB*1GB;$low=[math]::Max([double]$script:SharedSettings.LowFreeWarningGB,[double]$script:SharedSettings.LowFreeSpaceGB)*1GB
 $h=if($d.Free -lt $critical){'Critical'}elseif($d.Free -lt $low){'Low'}else{'Good'};(C 'HealthText').Text="$h ($pct% free)";(C 'HealthText').Foreground=if($h -eq 'Good'){'#18864B'}elseif($h -eq 'Low'){'#B86B00'}else{'#C73737'}
}
function Show-Page([int]$index,[string]$title){
 $mainTabs.SelectedIndex=$index;$pageTitle.Text=$title
 foreach($entry in @{NavToday=7;NavOverview=0;NavFindings=1;NavCleanup=2;NavReports=3;NavAbout=4;NavPrograms=5;NavLeftovers=6;NavMonitoring=8;NavSettings=10}.GetEnumerator()){
  $button=C $entry.Key;$button.Background=$(if($entry.Value -eq $index){'#243C5B'}else{'Transparent'});$button.Foreground=$(if($entry.Value -eq $index){'White'}else{'#C9D6E8'})
 }
}
@(@('NavOverview',0,'Full storage analysis'),@('NavFindings',1,'Findings'),@('NavCleanup',2,'Safe Cleanup'),@('NavReports',3,'Reports & History'),@('NavAbout',4,'About'))|ForEach-Object{$n=$_[0];$i=[int]$_[1];$t=$_[2];(C $n).Add_Click({Show-Page $i $t}.GetNewClosure())}

function Refresh-Reports {
 $list=C 'ReportsList';$list.Items.Clear();$root=$script:DataPaths.Reports
 if(Test-Path $root){Get-ChildItem $root -Directory|Sort-Object LastWriteTime -Descending|ForEach-Object{[void]$list.Items.Add("$($_.LastWriteTime.ToString('yyyy-MM-dd HH:mm'))   $($_.FullName)")}}
}
function Write-UiError([string]$Message) {
 try{$folder=$script:DataPaths.History;New-Item -ItemType Directory -Force -Path $folder|Out-Null;Set-Content -LiteralPath (Join-Path $folder 'Last-UI-Error.txt') -Value ("{0}`r`n{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),$Message) -Encoding UTF8}catch{}
}
function Set-ScanningState([bool]$active) {
 foreach($name in @('NavToday','NavMonitoring','NavOverview','NavFindings','NavCleanup','NavPrograms','NavLeftovers','NavReports','NavSettings','NavAbout','OpenReportsTop','StartScanTop','StartScan','ExhaustiveCheck','DepthCombo','MinSizeText','SearchBox','RefreshReports','ReportsList','SelectAllCleanup','ClearCleanupSelection','CleanSelected','CleanAll','CleanupGrid','FindingsGrid')){(C $name).IsEnabled=(-not $active)}
 foreach($control in $script:maintenanceControls.Values){$control.IsEnabled=(-not $active)}
 foreach($control in $script:companionControls.Values){$control.IsEnabled=(-not $active)}
 if(-not $active -and $script:companionControls.Count){(D 'CancelCompanion').IsEnabled=$false;(D 'CancelAppStorage').IsEnabled=$false;(D 'AppStorageRefresh').IsEnabled=($null -ne $script:storageProgram)}
 if(-not $active -and $script:maintenanceControls.Count){(M 'CancelPrograms').IsEnabled=$false;(M 'CancelLeftovers').IsEnabled=$false}
 (C 'CancelScan').IsEnabled=$active
 if(-not $active){$hasSafe=($script:safeRows.Count -gt 0);(C 'CleanSelected').IsEnabled=$hasSafe;(C 'CleanAll').IsEnabled=$hasSafe;(C 'SelectAllCleanup').IsEnabled=$hasSafe;(C 'ClearCleanupSelection').IsEnabled=$hasSafe}
 if(Get-Command Update-SafeCleanupRetryButton -ErrorAction SilentlyContinue){Update-SafeCleanupRetryButton $active}
 if(-not $active -and (Get-Command Update-TodayGrowthOpenButtons -ErrorAction SilentlyContinue)){Update-TodayGrowthOpenButtons} # reapply: a missing folder or a link stays not available
 if(Get-Command Update-FindingsAppStorageButton -ErrorAction SilentlyContinue){Update-FindingsAppStorageButton $active -Reapply} # View app storage: only for a reliable single-app match, never while busy
}
function Load-ScanResults {
 $csv=Join-Path $script:scanFolder 'C-Drive-Space-Report.csv';if(-not(Test-Path $csv)){throw 'The scan process ended without creating a report.'}
 $items=[Collections.Generic.List[object]]::new()
 foreach($r in @(Import-Csv $csv)){$eligible=($r.Safety -eq 'Safe to clean' -and (Test-KnownSafeCleanupPath $r.Path));$items.Add([pscustomobject]@{Selected=$false;Size=$r.Size;Bytes=$(if($r.PSObject.Properties['Bytes']){$r.Bytes}else{''});PercentOfC=$r.PercentOfC;Safety=$r.Safety;Source=$r.Source;Category=$r.Category;Path=$r.Path;Recommendation=$r.Recommendation;CleanupEligible=$(if($eligible){'Yes'}else{'No'})})|Out-Null}
 $script:allRows=@($items);$findingsGrid.ItemsSource=$script:allRows;$script:safeRows=@($script:allRows|Where-Object CleanupEligible -eq 'Yes');$cleanupGrid.ItemsSource=$script:safeRows
 if(Get-Command Hide-SafeCleanupResults -ErrorAction SilentlyContinue){Hide-SafeCleanupResults} # a new scan replaces the list; show it
 (C 'CleanupSummary').Text="$($script:safeRows.Count) cleanup-eligible location(s) found.";$hasSafe=($script:safeRows.Count -gt 0);(C 'CleanSelected').IsEnabled=$hasSafe;(C 'CleanAll').IsEnabled=$hasSafe;(C 'SelectAllCleanup').IsEnabled=$hasSafe;(C 'ClearCleanupSelection').IsEnabled=$hasSafe
 $top=$script:allRows|Select-Object -First 1;(C 'DiagnosisText').Text=if($top){"The largest measured area is $($top.Path) at $($top.Size). Open Findings to review all results, or Safe Cleanup for controlled cleanup opportunities."}else{'No finding met the configured threshold.'}
 $script:reportFolder=$script:scanFolder;Refresh-Reports;Update-DriveCards
}
function Start-Analysis([ValidateSet('Full','Today')][string]$Origin='Full'){
 # 'Full': the options on the Full storage analysis page. 'Today': the saved scan settings (TodayScan-UI.ps1), and the
 # user stays on Today, where the results appear. Both run the same read-only scan engine.
 if(Test-AnyOperationActive){return}
 try{
  $stamp=Get-Date -Format 'yyyyMMdd-HHmmss';$script:scanFolder=Join-Path $script:DataPaths.Reports "Scan-$stamp";New-Item -ItemType Directory -Force -Path $script:scanFolder|Out-Null
  $script:progressFile=Join-Path $script:scanFolder 'Scan-Progress.json';$script:errorFile=Join-Path $script:scanFolder 'Scan-Error.txt';$script:outputFile=Join-Path $script:scanFolder 'Scan-Output.txt';$script:scanStarted=Get-Date;$script:lastProgressUpdate=$script:scanStarted;$script:maxProgress=0
  if($Origin -eq 'Today'){$o=Get-TodayScanOptions;$depth=$o.Depth;$minValue=$o.MinimumSizeMB;$fullTree=$o.FullDriveTree}
  else{$depth=[int]((C 'DepthCombo').SelectedItem.Content);$minValue=0;if(-not [int]::TryParse((C 'MinSizeText').Text,[ref]$minValue) -or $minValue -lt 1){throw 'Minimum folder size must be a positive whole number.'};$fullTree=[bool](C 'ExhaustiveCheck').IsChecked}
  $args="-NoProfile -ExecutionPolicy Bypass -File `"$enginePath`" -NoUI -Depth $depth -MinimumSizeMB $minValue -OutputDirectory `"$script:scanFolder`" -ProgressFile `"$script:progressFile`"";if($fullTree){$args+=' -FullDriveTree'};if($SelfTestTarget){$args+=" -TargetPaths `"$SelfTestTarget`" -SkipLargeFiles"}
  $script:scanProcess=Start-Process powershell.exe -ArgumentList $args -WindowStyle Hidden -RedirectStandardError $script:errorFile -RedirectStandardOutput $script:outputFile -PassThru
  [void]$script:scanProcess.Handle;$script:scanOrigin=$Origin
  if($Origin -eq 'Today'){Show-Page 7 'Today'}else{Show-Page 0 'Full storage analysis';(C 'AnalysisScroll').ScrollToTop()}
  $scanProgress.IsIndeterminate=$false;$scanProgress.Value=0;$percentText.Text='0%';$scanStatus.Text='Starting the scan engine...';$heartbeatText.Text="Process $($script:scanProcess.Id) is running.";$footer.Text='Analysis running...';Set-ScanningState $true
  Start-Activity 'Scan' 'Analyzing C: storage' 'Starting the scan engine...' $true;Set-TodayScanStatus 'Running';$timer.Start()
 }catch{Complete-Activity $_.Exception.Message 'Failed';if($Origin -eq 'Today'){Set-TodayScanStatus 'Failed' $_.Exception.Message};[Windows.MessageBox]::Show($_.Exception.Message,'Unable to start scan');Set-ScanningState $false}
}
$timer=New-Object Windows.Threading.DispatcherTimer;$timer.Interval=[TimeSpan]::FromMilliseconds(700)
$timer.Add_Tick({
 try{
  if(-not $script:scanProcess){return};$script:scanProcess.Refresh();$elapsed=(Get-Date)-$script:scanStarted
  if(Test-Path $script:progressFile){try{$p=Get-Content -Raw $script:progressFile|ConvertFrom-Json;$candidate=[Math]::Max(0,[Math]::Min(99,[int]$p.Percent));$script:maxProgress=[Math]::Max($script:maxProgress,$candidate);$scanProgress.Value=$script:maxProgress;$percentText.Text="$($script:maxProgress)%";$scanStatus.Text=$p.Message;$script:lastProgressUpdate=[datetime]$p.Updated;Update-Activity $p.Message $script:maxProgress $p.Updated}catch{}}
  if(-not $script:scanProcess.HasExited){$quiet=(Get-Date)-$script:lastProgressUpdate;$health=if($quiet.TotalSeconds -gt 90){'No recent progress update; a folder may be slow. You can cancel.'}else{'Scan process is running.'};$heartbeatText.Text="$health  Elapsed: $($elapsed.ToString('hh\:mm\:ss'))  Process: $($script:scanProcess.Id)";return}
  $timer.Stop();$script:scanProcess.WaitForExit();$exitCode=[int]$script:scanProcess.ExitCode;Set-ScanningState $false
  if($exitCode -ne 0){$detail='';if(Test-Path $script:errorFile){$rawError=[string](Get-Content -Raw $script:errorFile -ErrorAction SilentlyContinue);if(-not [string]::IsNullOrWhiteSpace($rawError)){$detail=$rawError.Trim()}};$scanStatus.Text="The scan engine stopped with exit code $exitCode.";$heartbeatText.Text=if($detail){'Error: '+(($detail -split "`r?`n")[0])}else{'The scan did not complete. No cleanup was performed.'};$footer.Text='Analysis failed';Complete-Activity $scanStatus.Text 'Failed';Set-TodayScanStatus 'Failed' "the scan engine stopped with exit code $exitCode";if($detail -and -not $ProgressSelfTest){[Windows.MessageBox]::Show($detail,'Scan error details')};return}
  Load-ScanResults;if($SelfTest -and $SelfTestTarget -and $script:allRows.Count -eq 0){throw 'The storage UI self-test requires a fixture of at least 1 MB and nonempty findings.'};$scanProgress.Value=100;$percentText.Text='100%';$scanStatus.Text="Analysis complete. $($script:allRows.Count) findings loaded.";$heartbeatText.Text="Completed in $($elapsed.ToString('hh\:mm\:ss')).";$footer.Text='Analysis complete - Results ready';Update-TodayScanResults;Update-TodayTrend;Complete-Activity $scanStatus.Text;Set-TodayScanStatus 'Complete';if($script:scanOrigin -eq 'Today'){Show-Page 7 'Today';$window.UpdateLayout();(D 'TodayResultsPanel').BringIntoView()}else{Show-Page 0 'Full storage analysis'};if($SelfTest){$window.Tag='PASS';$window.Close()}
 }catch{$timer.Stop();Set-ScanningState $false;$message=$_.Exception.ToString();Write-UiError $message;$scanStatus.Text='The interface could not finish processing the scan result.';$heartbeatText.Text=$_.Exception.Message;$footer.Text='Interface error - details saved';Complete-Activity $_.Exception.Message 'Failed';Set-TodayScanStatus 'Failed' 'the results could not be shown (details saved locally)';if($SelfTest){$window.Tag='FAIL';$window.Close()}elseif(-not $ProgressSelfTest){[Windows.MessageBox]::Show($_.Exception.Message,'Interface error')}}
})
(C 'StartScan').Add_Click({Start-Analysis});(C 'StartScanTop').Add_Click({Start-Analysis})
(C 'CancelScan').Add_Click({if($script:scanProcess){if(-not $script:scanProcess.HasExited){Stop-Process -Id $script:scanProcess.Id -Force};$script:scanProcess=$null;$timer.Stop();$scanProgress.IsIndeterminate=$false;$scanStatus.Text='Scan cancelled safely. No files were changed.';$heartbeatText.Text='The background scan process was stopped.';$footer.Text='Scan cancelled';Set-ScanningState $false;Complete-Activity $scanStatus.Text 'Cancelled';Set-TodayScanStatus 'Cancelled'}})
# Literal, case-insensitive search: wildcard characters such as [ or * in the query are matched as typed.
function Test-FindingMatch($Row,[string]$Query){foreach($field in @($Row.Path,$Row.Category,$Row.Safety)){if(([string]$field).IndexOf($Query,[StringComparison]::OrdinalIgnoreCase) -ge 0){return $true}};return $false}
(C 'SearchBox').Add_TextChanged({$q=(C 'SearchBox').Text.Trim();$findingsGrid.ItemsSource=if($q){@($script:allRows|Where-Object{Test-FindingMatch $_ $q})}else{$script:allRows}})
(C 'OpenReportsTop').Add_Click({$p=if($script:reportFolder){$script:reportFolder}else{$script:DataPaths.Reports};if(Test-Path $p){Start-Process explorer.exe $p}})
(C 'RefreshReports').Add_Click({Refresh-Reports})
(C 'ReportsList').Add_MouseDoubleClick({$text=(C 'ReportsList').SelectedItem;if($text){$p=($text -replace '^.*?\s{3}','');if(Test-Path $p){Start-Process explorer.exe $p}}})
(C 'SelectAllCleanup').Add_Click({foreach($item in $script:safeRows){$item.Selected=$true};$cleanupGrid.Items.Refresh()})
(C 'ClearCleanupSelection').Add_Click({foreach($item in $script:safeRows){$item.Selected=$false};$cleanupGrid.Items.Refresh()})
# Safe Cleanup itself (preview, confirmation, background worker, stop/close/restart handling) lives in SafeCleanup-UI.ps1.
$window.Add_Closing({param($sender,$eventArgs);if(-not (Confirm-CloseWithUnsavedSettings)){$eventArgs.Cancel=$true;return};if($script:scanProcess -and -not $script:scanProcess.HasExited){$answer=[Windows.MessageBox]::Show('A scan is still running. Cancel it and close?','C Drive Space Analyzer','YesNo','Question');if($answer -ne 'Yes'){$eventArgs.Cancel=$true}else{Stop-Process -Id $script:scanProcess.Id -Force}}})

. (Join-Path $PSScriptRoot 'ProgramMaintenance-UI.ps1')
. (Join-Path $PSScriptRoot 'Companion-UI.ps1')
. (Join-Path $PSScriptRoot 'SafeCleanup-UI.ps1')
. (Join-Path $PSScriptRoot 'Settings-UI.ps1')
. (Join-Path $PSScriptRoot 'TodayScan-UI.ps1')
$script:VersionInfo=Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'Version.json')|ConvertFrom-Json
$script:AppChannel=$(if($script:VersionInfo.PSObject.Properties['Channel']){[string]$script:VersionInfo.Channel}else{''})  # optional marker, e.g. 'private preview 1'; absent in a final release
(C 'AboutVersion').Text='Version '+$script:VersionInfo.Version+$(if($script:AppChannel){" ($script:AppChannel)"}else{''})
if($script:AppChannel){$window.Title="C Drive Space Analyzer ($script:AppChannel)"}
# Prune old application report folders and snapshots on startup (Companion/Maintenance folders accumulate between scans).
if($script:DataPaths.RetentionError){Write-UiError ('Retention skipped: '+$script:DataPaths.RetentionError)}
Update-DriveCards;Refresh-Reports
Show-Page 7 'Today'
# Report Safe Cleanup runs whose outcome was never shown (app closed, crashed or the PC stopped). Never resumes deletion.
if(-not $script:IsSelfTest){$window.Add_ContentRendered({Show-UnreportedSafeCleanupRuns;Show-PendingSettingsChoice})}
if($CleanupSelfTest -or $CleanupRestartSelfTest){. (Join-Path $PSScriptRoot 'Tests\Cleanup-UI.SelfTest.ps1')}
if($SelfTest){$window.Add_ContentRendered({(C 'MinSizeText').Text='1';Start-Analysis})}
if($ProgressSelfTest){. (Join-Path $PSScriptRoot 'Tests\Progress-UI.SelfTest.ps1')}
if($SettingsSelfTest){. (Join-Path $PSScriptRoot 'Tests\Settings-UI.SelfTest.ps1')}
if($TodayScanSelfTest){. (Join-Path $PSScriptRoot 'Tests\TodayScan-UI.SelfTest.ps1')}
if($TodayTrendSelfTest){. (Join-Path $PSScriptRoot 'Tests\TodayTrend-UI.SelfTest.ps1')}
if($TodayGrowthSelfTest){. (Join-Path $PSScriptRoot 'Tests\TodayGrowth-UI.SelfTest.ps1')}
if($FindingsAppStorageSelfTest){. (Join-Path $PSScriptRoot 'Tests\FindingsAppStorage-UI.SelfTest.ps1')}
[void]$window.ShowDialog()
if($CleanupSelfTest -or $CleanupRestartSelfTest){Complete-CleanupSelfTest}
if($script:IsSelfTest -and $window.Tag -ne 'PASS'){exit 1}
