#requires -Version 5.1
param([Parameter(Mandatory)][string]$TestDirectory)
$ErrorActionPreference='Stop';Set-StrictMode -Version Latest
$app=Split-Path $PSScriptRoot -Parent;Import-Module (Join-Path $app 'Modules\StorageCompanion.psm1') -Force
$script:checks=0;function Assert([bool]$Condition,[string]$Name){if(-not $Condition){throw "FAILED: $Name"};$script:checks++}
$root=Join-Path ([IO.Path]::GetFullPath($TestDirectory)) ([guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($root)
$folder=Join-Path $root 'App';foreach($leaf in @('logs','Cache','data')){[void][IO.Directory]::CreateDirectory((Join-Path $folder $leaf))}
[IO.File]::WriteAllBytes((Join-Path $folder 'main.exe'),(New-Object byte[] 4096));[IO.File]::WriteAllBytes((Join-Path $folder 'logs\trace.log'),(New-Object byte[] 2048));[IO.File]::WriteAllBytes((Join-Path $folder 'Cache\cache.bin'),(New-Object byte[] 1024));[IO.File]::WriteAllBytes((Join-Path $folder 'data\saved.txt'),(New-Object byte[] 512))
$s=Measure-CompanionFolder $folder -DefaultCategory Installation
Assert ($s.Complete -and $s.Bytes -eq 7680 -and $s.Files -eq 4) 'Recursive logical sizes and counts'
Assert ($s.Categories.Logs -eq 2048 -and $s.Categories.Caches -eq 1024) 'Logs and cache separated from other data'
Assert ((Measure-CompanionFolder $folder -MaximumEntries 1).Complete -eq $false) 'Traversal cap produces partial coverage'
Assert ((Measure-CompanionFolder (Join-Path $root 'missing')).Exists -eq $false) 'Absent application location handled'
$outside=Join-Path $root 'Outside';[void][IO.Directory]::CreateDirectory($outside);[IO.File]::WriteAllText((Join-Path $outside 'keep'),'outside');$link=Join-Path $folder 'Linked';[void](New-Item -ItemType Junction -Path $link -Target $outside)
Assert (-not (Measure-CompanionFolder $link).Complete) 'Linked roots rejected'
Assert ((Measure-CompanionFolder $folder).LinksSkipped -eq 1) 'Child junctions skipped without following them'
$program=[pscustomobject]@{Id='Fixture';Name='Fixture App';Publisher='Fixture';InstallLocation=$folder;Kind='Desktop'}
$storage=Get-ApplicationStorage $program
Assert ($storage.TotalBytes -eq 7680 -and -not $storage.Complete) 'App storage counts once and propagates partial coverage'
Assert (@($storage.Rows|Where-Object Category -eq 'Logs').Count -eq 1) 'App detail rows include measured log category'
$script:events=[Collections.Generic.List[object]]::new()
[void](Get-ApplicationStorage $program -Progress {param($message,$percent) $script:events.Add([pscustomobject]@{Message=$message;Percent=$percent})})
Assert (@($script:events|Where-Object Message -like '*location 1 of 1*').Count -gt 0) 'Application progress identifies its current location and total'
Assert (@($script:events|Where-Object {$_.Percent -lt 0 -or $_.Percent -ge 100}).Count -eq 0) 'Running measurement percentages stay below completion'
Assert ([IO.File]::Exists((Join-Path $outside 'keep'))) 'Measurement is read-only'
$settings=New-QuietSettings
Assert (-not $settings.Enabled) 'Monitoring defaults off'
Assert ($settings.IntervalHours -eq 6) 'Default quiet interval'
$current=[pscustomobject]@{Drive=[pscustomobject]@{Free=20GB};Watches=@([pscustomobject]@{Id='OneDriveLogs';Name='OneDrive logs';Kind='Logs';Path='C:\Fixture\logs';Bytes=21GB;Complete=$true;Exists=$true})}
$prior=[pscustomobject]@{Drive=[pscustomobject]@{Free=40GB};Watches=@([pscustomobject]@{Id='OneDriveLogs';Name='OneDrive logs';Kind='Logs';Path='C:\Fixture\logs';Bytes=40MB;Complete=$true;Exists=$true})}
$comparison=Compare-QuietSnapshots $current $prior $settings
Assert (@($comparison.Alerts).Count -eq 2) 'Runaway log threshold and growth detected from metadata fixture'
Assert (@($comparison.NewAlerts).Count -eq 2) 'First meaningful conditions notify'
$repeat=Compare-QuietSnapshots $current $prior $settings $comparison.ActiveKeys
Assert (@($repeat.NewAlerts).Count -eq 0) 'Unchanged conditions stay quiet'
$current.Watches[0].Bytes=22GB;$repeat=Compare-QuietSnapshots $current $prior $settings $comparison.ActiveKeys
Assert (@($repeat.NewAlerts).Count -eq 0) 'Same severity does not generate repeated notifications'
$current.Watches[0].Complete=$false
Assert (@((Compare-QuietSnapshots $current $prior $settings).Alerts).Count -eq 0) 'Partial measurements cannot create growth alerts'
$current.Watches[0].Complete=$true;$current.Watches[0].Bytes=0;$current.Drive.Free=1GB
Assert (@((Compare-QuietSnapshots $current $null $settings).Alerts).Count -eq 1) 'Low free-space budget alert'
$settings.LowFreeGB=1;$current.Drive.Free=2GB
Assert (@((Compare-QuietSnapshots $current $null $settings).Alerts).Count -eq 0) 'Custom thresholds respected'
$stateDir=Join-Path $root 'State';$settings=New-QuietSettings;$settings.WatchIds=@();Write-CompanionJson (Join-Path $stateDir 'Quiet-Settings.json') $settings
Assert ((Invoke-QuietCheck $stateDir -Scheduled).Skipped) 'Disabled scheduler performs no scan'
Assert (-not(Test-Path (Join-Path $stateDir 'Quiet-State.json'))) 'Disabled scheduler does not create snapshots'
$settings.Enabled=$true;$settings.SnoozeUntilUtc=[datetime]::UtcNow.AddDays(1).ToString('o');Write-CompanionJson (Join-Path $stateDir 'Quiet-Settings.json') $settings
Assert ((Invoke-QuietCheck $stateDir -Scheduled).Skipped) 'Snoozed monitoring performs no scan'
$result=Invoke-QuietCheck $stateDir
Assert ($null -ne $result.Current -and (Test-Path (Join-Path $stateDir 'Quiet-State.json'))) 'Manual quick check establishes a local baseline'
$summary=Get-TodaySummary $stateDir
Assert ($summary.LastChecked -ne 'Not checked yet') 'Today loads last-check time'
Assert (@($summary.Recommendations).Count -gt 0) 'Today has an honest empty/recommendation state'
$result=Invoke-QuietCheck $stateDir
Assert (@($result.NewAlerts).Count -eq 0) 'Repeated stable manual check has no new alerts'
[IO.File]::WriteAllText((Join-Path $stateDir 'Quiet-Settings.json'),'{broken')
Assert (-not (Read-QuietSettings $stateDir).Enabled) 'Corrupt config defaults to monitoring off'
Write-CompanionJson (Join-Path $stateDir 'Quiet-Settings.json') ([pscustomobject]@{Enabled='yes';IntervalHours='bad';LowFreeGB='bad';WatchIds=@('UnknownRoot');SnoozeUntilUtc='bad'})
$safe=Read-QuietSettings $stateDir
Assert (-not $safe.Enabled -and $safe.IntervalHours -eq 6) 'Malformed typed settings cannot enable a task or crash startup'
Assert (@($safe.WatchIds).Count -eq 0) 'Unknown watch IDs are rejected'
Assert ($safe.SnoozeUntilUtc -eq '') 'Invalid snooze date is ignored'
Write-CompanionJson (Join-Path $stateDir 'Quiet-State.json') ([pscustomobject]@{Current=[pscustomobject]@{Watches=@()}})
Assert ((Get-TodaySummary $stateDir).LastChecked -eq 'Not checked yet') 'Malformed state gives an honest fresh Today state'
$healthy=[pscustomobject]@{Free=30GB;Capacity=100GB;Used=70GB};$low=[pscustomobject]@{Free=1GB;Capacity=100GB;Used=99GB}
Assert ((Get-TodaySummary $stateDir $low).Recommendations[0].Title -eq 'C: free space needs attention') 'Today prioritizes live low space over old saved results'
Assert ((Get-TodaySummary $stateDir $healthy).Recommendations[0].Title -eq 'Establish your storage baseline') 'Fresh healthy Today asks for a baseline instead of claiming a scan passed'
$settings=New-QuietSettings;$settings.WatchIds=@();Write-CompanionJson (Join-Path $stateDir 'Quiet-Settings.json') $settings
$result=Invoke-QuietCheck $stateDir
$result.History=@(1..65|ForEach-Object{[pscustomobject]@{When=[datetime]::UtcNow.ToString('o');Free=30GB;AlertCount=0}});Write-CompanionJson (Join-Path $stateDir 'Quiet-State.json') $result
Assert (@((Invoke-QuietCheck $stateDir).History).Count -eq 60) 'Quiet history is bounded to 60 checks'
Assert ((Get-QuietTaskName $root) -eq (Get-QuietTaskName $root)) 'Scheduled task identity stable for installation'
Assert ((Get-QuietTaskName $root) -ne (Get-QuietTaskName ($root+'2'))) 'Separate installation task identities do not collide'
Set-QuietSchedule -ApplicationDirectory $app -HistoryDirectory $stateDir -Settings (New-QuietSettings) -Enabled $true -WhatIf
Assert (-not (Read-QuietSettings $stateDir).Enabled) 'Schedule WhatIf does not enable or mutate configuration'
Write-Host "$script:checks storage/Today/quiet-monitor assertions passed. Artifacts: $root"
