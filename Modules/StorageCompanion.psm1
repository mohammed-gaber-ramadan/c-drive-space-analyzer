#requires -Version 5.1
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ProgramMaintenance.psm1')
Import-Module (Join-Path $PSScriptRoot 'AppData.psm1')

function Format-CompanionSize([int64]$Bytes){
    if($Bytes -ge 1GB){return ('{0:N2} GB' -f ($Bytes/1GB))}
    return ('{0:N1} MB' -f ($Bytes/1MB))
}
function Write-CompanionJson([string]$Path,$Value){
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Path)))
    $temp=$Path+'.'+[guid]::NewGuid().ToString('N')+'.new'
    [IO.File]::WriteAllText($temp,(ConvertTo-Json -InputObject $Value -Depth 18),[Text.UTF8Encoding]::new($false))
    if([IO.File]::Exists($Path)){[IO.File]::Replace($temp,$Path,($Path+'.previous'))}else{[IO.File]::Move($temp,$Path)}
}
function Read-CompanionJson([string]$Path,$Default=$null){
    try{if([IO.File]::Exists($Path)){return [IO.File]::ReadAllText($Path)|ConvertFrom-Json}}catch{}
    return $Default
}
function Get-CompanionDrive {
    $drive=[IO.DriveInfo]'C:\'
    return [pscustomobject]@{Capacity=[int64]$drive.TotalSize;Free=[int64]$drive.AvailableFreeSpace;Used=[int64]($drive.TotalSize-$drive.AvailableFreeSpace)}
}

function Measure-CompanionFolder {
    [CmdletBinding()]param([string]$Path,[ValidateRange(1,1000000)][int]$MaximumEntries=50000,[ValidateRange(1,300)][int]$MaximumSeconds=15,[string]$DefaultCategory='Application data',[scriptblock]$Progress={param($text)})
    $bytes=[int64]0;$files=0;$entries=0;$errors=0;$links=0;$complete=$true;$exists=$true
    $categories=@{'Installation'=[int64]0;'Application data'=[int64]0;'Caches'=[int64]0;'Logs'=[int64]0}
    $clock=[Diagnostics.Stopwatch]::StartNew();$stack=[Collections.Generic.Stack[string]]::new();$lastPublished=0.0
    try{
        $Path=Get-LocalPath $Path
        if(-not(Test-NoReparseAncestor $Path)){throw 'Linked paths are excluded.'}
        try{$attributes=[IO.File]::GetAttributes($Path);if(($attributes -band [IO.FileAttributes]::Directory) -eq 0){throw 'Expected a directory.'};$stack.Push($Path)}
        catch [IO.DirectoryNotFoundException]{$exists=$false}
        catch [IO.FileNotFoundException]{$exists=$false}
        while($stack.Count){
            if($entries -ge $MaximumEntries -or $clock.Elapsed.TotalSeconds -ge $MaximumSeconds){$complete=$false;break}
            $dir=$stack.Pop()
            try{
                foreach($entry in [IO.Directory]::EnumerateFileSystemEntries($dir)){
                    if($entries -ge $MaximumEntries -or $clock.Elapsed.TotalSeconds -ge $MaximumSeconds){$complete=$false;break};$entries++
                    if($clock.Elapsed.TotalSeconds-$lastPublished -ge 1){$lastPublished=$clock.Elapsed.TotalSeconds;try{& $Progress "Read $files files ($entries entries): $dir"}catch{}}
                    try{
                        $attr=[IO.File]::GetAttributes($entry)
                        if(($attr -band [IO.FileAttributes]::ReparsePoint) -ne 0){$links++;$complete=$false;continue}
                        if(($attr -band [IO.FileAttributes]::Directory) -ne 0){$stack.Push($entry);continue}
                        $file=[IO.FileInfo]$entry;$bytes+=$file.Length;$files++
                        $relative=$entry.Substring($Path.Length)
                        $category=$DefaultCategory
                        if($relative -match '(?i)\\logs?\\'){$category='Logs'}
                        elseif($relative -match '(?i)\\(cache|caches|code cache|gpucache|content_cache|npm-cache|_cacache)\\'){$category='Caches'}
                        if(-not $categories.ContainsKey($category)){$categories[$category]=[int64]0};$categories[$category]+=$file.Length
                    }catch{$errors++;$complete=$false}
                }
            }catch{$errors++;$complete=$false}
        }
    }catch{$errors++;$complete=$false}
    return [pscustomobject]@{Path=$Path;Bytes=$bytes;Size=(Format-CompanionSize $bytes);Files=$files;Entries=$entries;Complete=$complete;Exists=$exists;Errors=$errors;LinksSkipped=$links;Categories=[pscustomobject]$categories;DurationSeconds=[math]::Round($clock.Elapsed.TotalSeconds,2)}
}

function Get-AppStorageLocations($Program){
    $rows=[Collections.Generic.List[object]]::new()
    if($Program.InstallLocation){try{$full=Get-LocalPath $Program.InstallLocation
        if($full -notin @([IO.Path]::GetPathRoot($full),$env:USERPROFILE,$env:SystemRoot,$env:ProgramFiles,${env:ProgramFiles(x86)},$env:ProgramData,$env:LOCALAPPDATA,$env:APPDATA)){$rows.Add([pscustomobject]@{Path=$full;Category='Installation';Evidence='Registered installation location; may be shared.';Basis='Install'})}
    }catch{}}
    if($Program.Name -match '^[\p{L}\p{Nd}][\p{L}\p{Nd} ._()+-]{2,99}$'){
        foreach($root in @($env:LOCALAPPDATA,$env:APPDATA)){
            $rows.Add([pscustomobject]@{Path=(Join-Path $root $Program.Name);Category='Application data';Evidence='Exact application-name folder; ownership is inferred.';Basis='Name'})
            if($Program.Publisher -match '^[\p{L}\p{Nd}][\p{L}\p{Nd} ._()+-]{2,79}$'){$rows.Add([pscustomobject]@{Path=(Join-Path (Join-Path $root $Program.Publisher) $Program.Name);Category='Application data';Evidence='Publisher/application-name folder; ownership is inferred.';Basis='Publisher'})}
        }
    }
    $known=@()
    switch -Regex ($Program.Name){
        '(?i)OneDrive'{$known+=Join-Path $env:LOCALAPPDATA 'Microsoft\OneDrive';break}
        '(?i)Google Drive'{$known+=Join-Path $env:LOCALAPPDATA 'Google\DriveFS';break}
        '(?i)Visual Studio Code|^VS Code$'{$known+=Join-Path $env:APPDATA 'Code';$known+=Join-Path $env:USERPROFILE '.vscode';break}
        '(?i)^Cursor'{$known+=Join-Path $env:APPDATA 'Cursor';break}
        '(?i)Codex'{$known+=Join-Path $env:USERPROFILE '.codex';break}
    }
    $package=@();if($Program.PSObject.Properties['PackageFamilyName'] -and $Program.PackageFamilyName){$package+=Join-Path (Join-Path $env:LOCALAPPDATA 'Packages') $Program.PackageFamilyName}
    # Basis (1.7): how the location was tied to the program. Known and Package come from a fixed list / a registered package family; Name and Publisher are folder-name matches; Install may be shared.
    foreach($path in $known){$rows.Add([pscustomobject]@{Path=$path;Category='Application data';Evidence='Known application profile; excludes synchronized user folders.';Basis='Known'})}
    foreach($path in $package){$rows.Add([pscustomobject]@{Path=$path;Category='Application data';Evidence='Known application profile; excludes synchronized user folders.';Basis='Package'})}
    $selected=[Collections.Generic.List[object]]::new()
    foreach($row in @($rows|Sort-Object {$_.Path.Length})){
        if(-not [IO.Directory]::Exists($row.Path)){continue};$overlap=$false
        foreach($parent in $selected){if($row.Path -eq $parent.Path -or (Test-PathInside $row.Path $parent.Path)){$overlap=$true;break}}
        if(-not $overlap){$selected.Add($row)}
    }
    return $selected.ToArray()
}

function Get-ApplicationStorage {
    param($Program,[int]$MaximumEntries=100000,[int]$MaximumSeconds=60,[scriptblock]$Progress={param($text)})
    $locations=@(Get-AppStorageLocations $Program);$rows=@();[int64]$total=0;$allComplete=$true
    $clock=[Diagnostics.Stopwatch]::StartNew();$remaining=$MaximumEntries;$completed=0;$publish=$Progress
    foreach($location in $locations){
        $locationPercent=[int](90*$completed/[math]::Max(1,$locations.Count));& $publish ("Measuring location $($completed+1) of $($locations.Count): "+$location.Path) $locationPercent
        if($remaining -le 0 -or $clock.Elapsed.TotalSeconds -ge $MaximumSeconds){$allComplete=$false;break}
        $s=Measure-CompanionFolder $location.Path -MaximumEntries $remaining -MaximumSeconds ([math]::Max(1,[int]($MaximumSeconds-$clock.Elapsed.TotalSeconds))) -DefaultCategory $location.Category -Progress {param($text) & $publish $text $locationPercent}
        $completed++
        $remaining-=$s.Entries;$total+=$s.Bytes;if(-not $s.Complete){$allComplete=$false}
        foreach($category in $s.Categories.PSObject.Properties){if([int64]$category.Value -gt 0){$rows+=[pscustomobject]@{Category=$category.Name;Path=$location.Path;Bytes=[int64]$category.Value;Size=(Format-CompanionSize $category.Value);Coverage=$(if($s.Complete){'Complete'}else{'Partial'});Evidence=$location.Evidence}}}
        if($s.Bytes -eq 0){$rows+=[pscustomobject]@{Category=$location.Category;Path=$location.Path;Bytes=0;Size=$(if($s.Complete){'0 MB'}else{'Unknown'});Coverage=$(if($s.Complete){'Complete'}else{'Partial'});Evidence=$location.Evidence}}
    }
    return [pscustomobject]@{ProgramId=$Program.Id;Name=$Program.Name;MeasuredAtUtc=[datetime]::UtcNow.ToString('o');TotalBytes=$total;TotalSize=(Format-CompanionSize $total);Complete=$allComplete;LocationsFound=$locations.Count;Rows=$rows;Notes='Logical file sizes in known nonoverlapping locations. Ownership may be inferred/shared; physical allocation and reclaimable space can differ. Unknown locations and synced user content are not included.'}
}

function Get-DefaultWatchDefinitions {
    return @(
        [pscustomobject]@{Id='OneDriveLogs';Name='OneDrive diagnostic logs';Kind='Logs';Path=(Join-Path $env:LOCALAPPDATA 'Microsoft\OneDrive\logs')},
        [pscustomobject]@{Id='GoogleDriveLogs';Name='Google Drive diagnostic logs';Kind='Logs';Path=(Join-Path $env:LOCALAPPDATA 'Google\DriveFS\Logs')},
        [pscustomobject]@{Id='UserTemp';Name='User temporary data';Kind='Cache';Path=(Join-Path $env:LOCALAPPDATA 'Temp')},
        [pscustomobject]@{Id='PipCache';Name='Python pip cache';Kind='Cache';Path=(Join-Path $env:LOCALAPPDATA 'pip\Cache')},
        [pscustomobject]@{Id='NpmCache';Name='Node npm cache';Kind='Cache';Path=(Join-Path $env:LOCALAPPDATA 'npm-cache')},
        [pscustomobject]@{Id='VSCodeCache';Name='VS Code cache';Kind='Cache';Path=(Join-Path $env:APPDATA 'Code\Cache')}
    )
}
function New-QuietSettings {
    return [pscustomobject]@{Enabled=$false;IntervalHours=6;LowFreeGB=10;LogWarningGB=1;CacheWarningGB=2;GrowthWarningGB=1;WatchIds=@('OneDriveLogs','GoogleDriveLogs','UserTemp','PipCache','NpmCache','VSCodeCache');SnoozeUntilUtc='';Notifications=$true}
}
function Read-QuietSettings([string]$HistoryDirectory){
    $default=New-QuietSettings;$loaded=Read-CompanionJson (Join-Path $HistoryDirectory 'Quiet-Settings.json')
    if($loaded){foreach($p in $default.PSObject.Properties){if($loaded.PSObject.Properties[$p.Name]){$default.($p.Name)=$loaded.($p.Name)}}}
    $default.Enabled=($default.Enabled -is [bool] -and $default.Enabled)
    $default.Notifications=($default.Notifications -is [bool] -and $default.Notifications)
    $interval=6;if(-not [int]::TryParse([string]$default.IntervalHours,[ref]$interval)){$interval=6};$default.IntervalHours=[math]::Max(1,[math]::Min(24,$interval))
    foreach($key in @('LowFreeGB','LogWarningGB','CacheWarningGB','GrowthWarningGB')){$number=1.0;if(-not [double]::TryParse([string]$default.$key,[ref]$number) -or [double]::IsNaN($number) -or [double]::IsInfinity($number)){$number=$(if($key -eq 'LowFreeGB'){10}else{1})};$default.$key=[math]::Max(1,[math]::Min(1000,$number))}
    $valid=@(Get-DefaultWatchDefinitions|ForEach-Object Id);$default.WatchIds=@($default.WatchIds|Where-Object{$_ -in $valid}|Select-Object -Unique)
    # Shared warning thresholds (1.6.6) come from the one settings file beside History ($HistoryDirectory\..\Settings.json),
    # so Today, quiet monitoring, full scans and the drive cards always agree. Quiet-Settings.json keeps only the schedule,
    # watched locations, notifications and snooze; any thresholds still stored there are ignored.
    $shared=(Read-CdsaSettings (Join-Path (Split-Path ([IO.Path]::GetFullPath($HistoryDirectory)) -Parent) 'Settings.json')).Values
    $default.LowFreeGB=[double]$shared.LowFreeSpaceGB;$default.LogWarningGB=[double]$shared.LogWarningGB;$default.CacheWarningGB=[double]$shared.CacheWarningGB;$default.GrowthWarningGB=[double]$shared.GrowthWarningGB
    $snooze=[datetime]::MinValue;if($default.SnoozeUntilUtc -and (-not [datetime]::TryParse([string]$default.SnoozeUntilUtc,[ref]$snooze) -or $snooze -le [datetime]::UtcNow)){$default.SnoozeUntilUtc=''}
    return $default
}

function Test-QuietState($State){
    if(-not $State){return $false}
    foreach($name in @('Current','Previous','Alerts','ActiveKeys','History')){if(-not $State.PSObject.Properties[$name]){return $false}}
    if(-not $State.Current){return $false}
    foreach($name in @('CheckedAtUtc','Drive','Watches')){if(-not $State.Current.PSObject.Properties[$name]){return $false}}
    if(-not $State.Current.Drive -or -not $State.Current.Drive.PSObject.Properties['Free']){return $false}
    $when=[datetime]::MinValue;$bytes=[int64]0
    if(-not [datetime]::TryParse([string]$State.Current.CheckedAtUtc,[ref]$when) -or -not [int64]::TryParse([string]$State.Current.Drive.Free,[ref]$bytes)){return $false}
    foreach($watch in $State.Current.Watches){
        foreach($name in @('Id','Name','Kind','Path','Bytes','Complete','Exists')){if(-not $watch -or -not $watch.PSObject.Properties[$name]){return $false}}
        if(-not [int64]::TryParse([string]$watch.Bytes,[ref]$bytes) -or $watch.Complete -isnot [bool] -or $watch.Exists -isnot [bool]){return $false}
    }
    foreach($alert in $State.Alerts){foreach($name in @('Key','Severity','Title','Evidence','Path','Action')){if(-not $alert -or -not $alert.PSObject.Properties[$name]){return $false}}}
    if($State.Previous -and (-not $State.Previous.PSObject.Properties['Drive'] -or -not $State.Previous.Drive -or -not $State.Previous.Drive.PSObject.Properties['Free'] -or -not [int64]::TryParse([string]$State.Previous.Drive.Free,[ref]$bytes))){return $false}
    return $true
}

function Compare-QuietSnapshots($Current,$Previous,$Settings,[string[]]$PreviouslyActive=@()){
    $alerts=[Collections.Generic.List[object]]::new()
    if($Current.Drive.Free -lt $Settings.LowFreeGB*1GB){$alerts.Add([pscustomobject]@{Key='DiskFree:Low';Severity='High';Title='C: free space is below your budget';Evidence=((Format-CompanionSize $Current.Drive.Free)+' available.');Path='C:\';Action='Run storage analysis';Bytes=$Current.Drive.Free})}
    foreach($watch in $Current.Watches){
        if(-not $watch.Complete -or -not $watch.Exists){continue}
        $threshold=if($watch.Kind -eq 'Logs'){$Settings.LogWarningGB*1GB}else{$Settings.CacheWarningGB*1GB}
        if($watch.Bytes -ge $threshold){$level=if($watch.Bytes -ge 10GB){'Critical'}else{'Warning'};$alerts.Add([pscustomobject]@{Key=($watch.Id+':Size:'+ $level);Severity=$level;Title=($watch.Name+' exceeds your threshold');Evidence=((Format-CompanionSize $watch.Bytes)+' measured. Review before cleanup.');Path=$watch.Path;Action='Review supported cleanup';Bytes=$watch.Bytes})}
        if($Previous){$before=@($Previous.Watches|Where-Object{$_.Id -eq $watch.Id -and $_.Path -eq $watch.Path -and $_.Complete -and $_.Exists});if($before.Count){$growth=$watch.Bytes-[int64]$before[0].Bytes;if($growth -ge $Settings.GrowthWarningGB*1GB){$level=if($growth -ge 5GB){'High'}else{'Warning'};$alerts.Add([pscustomobject]@{Key=($watch.Id+':Growth:'+ $level);Severity=$level;Title=($watch.Name+' grew since the previous check');Evidence=('Increased by '+(Format-CompanionSize $growth)+'.');Path=$watch.Path;Action='Inspect growth and application health';Bytes=$growth})}}}
    }
    $new=@($alerts|Where-Object{$_.Key -notin $PreviouslyActive})
    return [pscustomobject]@{Alerts=$alerts.ToArray();NewAlerts=$new;ActiveKeys=@($alerts|ForEach-Object Key)}
}

function Invoke-QuietCheck {
    param([string]$HistoryDirectory,[switch]$Scheduled,[scriptblock]$Progress={param($text)})
    $settings=Read-QuietSettings $HistoryDirectory;$now=[datetime]::UtcNow;$snoozed=$false;$parsed=[datetime]::MinValue
    if($settings.SnoozeUntilUtc -and [datetime]::TryParse([string]$settings.SnoozeUntilUtc,[ref]$parsed)){$snoozed=($parsed -gt $now)}
    if($Scheduled -and (-not $settings.Enabled -or $snoozed)){return [pscustomobject]@{Skipped=$true;Reason='Monitoring disabled or snoozed.'}}
    $file=Join-Path $HistoryDirectory 'Quiet-State.json';$state=Read-CompanionJson $file
    $watches=@();$clock=[Diagnostics.Stopwatch]::StartNew();$definitions=@(Get-DefaultWatchDefinitions|Where-Object{$_.Id -in $settings.WatchIds});$completed=0;$publish=$Progress
    foreach($watch in $definitions){
        $watchPercent=[int](90*$completed/[math]::Max(1,$definitions.Count));& $publish ("Checking location $($completed+1) of $($definitions.Count): "+$watch.Name) $watchPercent
        if($clock.Elapsed.TotalSeconds -ge 60){$s=[pscustomobject]@{Bytes=0;Files=0;Complete=$false;Exists=$true;Errors=0}}else{$s=Measure-CompanionFolder $watch.Path -MaximumSeconds ([math]::Max(1,[int][math]::Min(10,60-$clock.Elapsed.TotalSeconds))) -Progress {param($text) & $publish $text $watchPercent}}
        $completed++
        $watches+=[pscustomobject]@{Id=$watch.Id;Name=$watch.Name;Kind=$watch.Kind;Path=$watch.Path;Bytes=$s.Bytes;Size=$(if($s.Complete){Format-CompanionSize $s.Bytes}else{'Partial / unknown'});Files=$s.Files;Complete=$s.Complete;Exists=$s.Exists;Errors=$s.Errors}
    }
    $current=[pscustomobject]@{CheckedAtUtc=$now.ToString('o');Drive=(Get-CompanionDrive);Watches=$watches}
    $previous=$null;$active=@();$history=@()
    if(Test-QuietState $state){$previous=$state.Current;$active=@($state.ActiveKeys);$history=@($state.History|Where-Object{$_ -and $_.PSObject.Properties['When'] -and $_.PSObject.Properties['Free'] -and $_.PSObject.Properties['AlertCount']})}
    $comparison=Compare-QuietSnapshots $current $previous $settings $active
    $history=@(@($history|Select-Object -Last 59)+@([pscustomobject]@{When=$now.ToString('o');Free=$current.Drive.Free;AlertCount=$comparison.Alerts.Count}))
    $alerts=@($comparison.Alerts|ForEach-Object{$_|Add-Member DetectedAtUtc $now.ToString('o') -Force;$_})
    $result=[pscustomobject]@{Current=$current;Previous=$previous;Alerts=$alerts;NewAlerts=$comparison.NewAlerts;ActiveKeys=$comparison.ActiveKeys;History=$history}
    Write-CompanionJson $file $result
    return $result
}

function Get-TodaySummary([string]$HistoryDirectory,$DriveOverride=$null){
    $drive=if($DriveOverride){$DriveOverride}else{Get-CompanionDrive};$quiet=Read-CompanionJson (Join-Path $HistoryDirectory 'Quiet-State.json');$settings=Read-QuietSettings $HistoryDirectory
    if(-not(Test-QuietState $quiet)){$quiet=$null}
    $recommendations=@();$change='No previous watched-folder check yet.';$checked='Not checked yet';$coverage='Run a quick check or full analysis to establish a baseline.'
    if($quiet -and $quiet.PSObject.Properties['Current']){
        $checked=([datetime]$quiet.Current.CheckedAtUtc).ToLocalTime().ToString('yyyy-MM-dd HH:mm')
        $recommendations=@($quiet.Alerts|Sort-Object @{Expression={@('Critical','High','Warning').IndexOf($_.Severity)}}|Select-Object -First 3)
        if($quiet.Previous){$delta=[int64]$quiet.Current.Drive.Free-[int64]$quiet.Previous.Drive.Free;$change=('Free-space change between the last two checks: '+(Format-CompanionSize $delta)+'.')}
        $partial=@($quiet.Current.Watches|Where-Object{-not $_.Complete}).Count;$coverage="$(@($quiet.Current.Watches).Count) watched locations; $partial partial or inaccessible. Displayed recommendations use saved checks, not a full live scan."
    }
    $recommendations=@($recommendations|Where-Object{$_.Key -ne 'DiskFree:Low'})
    if($drive.Free -lt $settings.LowFreeGB*1GB){$recommendations=@([pscustomobject]@{Title='C: free space needs attention';Evidence=((Format-CompanionSize $drive.Free)+' available now; below your free-space budget.');Path='C:\';Action='Run storage analysis';Severity='High'})+$recommendations}
    if(-not $recommendations.Count){$recommendations=@([pscustomobject]@{Title=$(if($quiet){'No current threshold alerts in the last check'}else{'Establish your storage baseline'});Evidence='Run a watched-folder check for selected hotspots, or a full analysis to explore all accessible storage.';Path='';Action='Run storage analysis';Severity='Info'})}
    $recommendations=@($recommendations|Select-Object -First 3)
    $history=if($quiet){@($quiet.History|Where-Object{$_ -and $_.PSObject.Properties['When'] -and $_.PSObject.Properties['Free'] -and $_.PSObject.Properties['AlertCount']})}else{@()}
    return [pscustomobject]@{Drive=$drive;Health=$(if($drive.Free -lt $settings.LowFreeGB*1GB){'Needs attention'}else{'Within free-space budget'});Change=$change;LastChecked=$checked;Coverage=$coverage;Recommendations=$recommendations;MonitoringEnabled=[bool]$settings.Enabled;SnoozeUntilUtc=$settings.SnoozeUntilUtc;History=@($history)}
}

function Get-QuietTaskName([string]$ApplicationDirectory){
    $sha=[Security.Cryptography.SHA256]::Create();try{$key=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath($ApplicationDirectory).ToLowerInvariant()))).Replace('-','').Substring(0,12)}finally{$sha.Dispose()}
    return ('CDSA-Quiet-'+$key)
}
function Get-QuietNativeTask([string]$Name){
    # The ScheduledTasks CIM provider can miss tasks on some Windows installations.
    # Query the Task Scheduler service directly for ownership and lifecycle checks.
    $service=New-Object -ComObject Schedule.Service;$service.Connect();$folder=$service.GetFolder('\')
    try{return $folder.GetTask($Name)}catch{
        $errorCode=$_.Exception.HResult
        if($_.Exception.InnerException){$errorCode=$_.Exception.InnerException.HResult}
        if($errorCode -in @(-2147024894,-2147216625)){return $null}
        throw
    }
}
function Set-QuietSchedule {
    [CmdletBinding(SupportsShouldProcess)]param([string]$ApplicationDirectory,[string]$HistoryDirectory,$Settings,[bool]$Enabled)
    $name=Get-QuietTaskName $ApplicationDirectory;$scriptPath=Join-Path ([IO.Path]::GetFullPath($ApplicationDirectory)) 'Quiet-Monitor.ps1'
    if(-not [IO.File]::Exists($scriptPath)){throw 'Monitor script is missing. Extract the complete package first.'}
    if(-not $PSCmdlet.ShouldProcess($name,$(if($Enabled){'Enable read-only per-user scheduled checks'}else{'Disable scheduled checks'}))){return}
    $existing=Get-QuietNativeTask $name
    if($existing -and $existing.Definition.RegistrationInfo.Description -ne ('CDSA read-only monitoring: '+$scriptPath)){throw 'Task ownership did not match. No task changed.'}
    if($Enabled){
        $Settings.Enabled=$false;Write-CompanionJson (Join-Path $HistoryDirectory 'Quiet-Settings.json') $Settings
        $exe=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        # The task names its data folder explicitly, so the monitor reads the same place as the app that enabled it.
        $dataRoot=Split-Path ([IO.Path]::GetFullPath($HistoryDirectory)) -Parent;if($dataRoot.EndsWith('\')){$dataRoot+='.'}  # 'X:\' would end the quoted argument with \"
        $action=New-ScheduledTaskAction -Execute $exe -Argument ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$scriptPath`" -Scheduled -DataRoot `"$dataRoot`"")
        $principal=New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
        $trigger=New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(5)) -RepetitionInterval ([TimeSpan]::FromHours([int]$Settings.IntervalHours)) -RepetitionDuration ([TimeSpan]::FromDays(3650))
        $options=New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::FromMinutes(3)) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -Principal $principal -Settings $options -Description ('CDSA read-only monitoring: '+$scriptPath) -Force -ErrorAction Stop|Out-Null
        $registered=Get-QuietNativeTask $name
        if(-not $registered -or $registered.Definition.RegistrationInfo.Description -ne ('CDSA read-only monitoring: '+$scriptPath) -or $registered.Definition.Principal.RunLevel -ne 0){throw 'Windows did not verify a limited-permission monitoring task. Monitoring remains disabled.'}
        $Settings.Enabled=$true
    }else{
        if($existing){
            $existing.Stop(0)
            $service=New-Object -ComObject Schedule.Service;$service.Connect();$service.GetFolder('\').DeleteTask($name,0)
            if(Get-QuietNativeTask $name){throw 'Windows did not remove the owned monitoring task.'}
        }
        $Settings.Enabled=$false
    }
    Write-CompanionJson (Join-Path $HistoryDirectory 'Quiet-Settings.json') $Settings
}
Export-ModuleMember -Function Format-CompanionSize,Write-CompanionJson,Read-CompanionJson,Get-CompanionDrive,Measure-CompanionFolder,Get-AppStorageLocations,Get-ApplicationStorage,Get-DefaultWatchDefinitions,New-QuietSettings,Read-QuietSettings,Compare-QuietSnapshots,Invoke-QuietCheck,Get-TodaySummary,Get-QuietTaskName,Get-QuietNativeTask,Set-QuietSchedule
