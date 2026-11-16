#requires -Version 5.1
param([Parameter(Mandatory)][string]$TestDirectory)
$ErrorActionPreference='Stop'
$app=Split-Path $PSScriptRoot -Parent;Import-Module (Join-Path $app 'Modules\StorageCompanion.psm1') -Force
$root=Join-Path ([IO.Path]::GetFullPath($TestDirectory)) ([guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($root)
Copy-Item -LiteralPath (Join-Path $app 'Quiet-Monitor.ps1') -Destination (Join-Path $root 'Quiet-Monitor.ps1')
Copy-Item -LiteralPath (Join-Path $app 'Modules') -Destination (Join-Path $root 'Modules') -Recurse
$history=Join-Path $root 'History';$settings=New-QuietSettings;$settings.Notifications=$false;$settings.WatchIds=@()
$name=Get-QuietTaskName $root
try{
    Set-QuietSchedule $root $history $settings $true -Confirm:$false
    $task=Get-QuietNativeTask $name
    if(-not $task){throw 'Registered task was not found.'}
    if($task.Definition.Principal.RunLevel -ne 0){throw 'Task unexpectedly requests elevated privileges.'}
    $arguments=$task.Definition.Actions.Item(1).Arguments
    if($arguments -notlike '*-Scheduled*' -or $arguments -notlike ('*'+$root+'*')){throw 'Task action is not bound to this installation.'}
    # 1.6.6: the task names its data folder (here the folder that holds the test History) explicitly.
    if($arguments -notlike ('*-DataRoot "'+$root+'"*')){throw "Task action does not name its data folder: $arguments"}
    if(-not (Read-QuietSettings $history).Enabled){throw 'Enable did not persist.'}
    [void]$task.Run($null)
    $deadline=[datetime]::UtcNow.AddSeconds(30)
    do{Start-Sleep -Milliseconds 500;$task=Get-QuietNativeTask $name}while([datetime]::UtcNow -lt $deadline -and ($task.State -eq 4 -or -not(Test-Path (Join-Path $history 'Quiet-State.json'))))
    if($task.LastTaskResult -ne 0 -or -not(Test-Path (Join-Path $history 'Quiet-State.json'))){throw ('Native task execution failed: '+$task.LastTaskResult)}
    Set-QuietSchedule $root $history $settings $false -Confirm:$false
    if(Get-QuietNativeTask $name){throw 'Disable did not remove the owned task.'}
    if((Read-QuietSettings $history).Enabled){throw 'Disable did not persist.'}
    Write-Host 'Six native scheduled-task checks passed, including an actual background run; no permanent task remains.'
}finally{
    $task=Get-QuietNativeTask $name
    if($task -and $task.Definition.RegistrationInfo.Description -eq ('CDSA read-only monitoring: '+(Join-Path $root 'Quiet-Monitor.ps1'))){Set-QuietSchedule $root $history $settings $false -Confirm:$false}
}
