#requires -Version 5.1
param([switch]$Scheduled,[switch]$NoNotification,[string]$HistoryDirectory,[string]$DataRoot)
$ErrorActionPreference='Stop';Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'Modules\StorageCompanion.psm1') -Force
# The scheduled task passes -DataRoot (registered by 1.6.6+). Older tasks pass nothing and use the per-user data folder.
Import-Module (Join-Path $PSScriptRoot 'Modules\AppData.psm1') -Force
if($DataRoot){$env:CDSA_DATA_ROOT=$DataRoot}
if(-not $HistoryDirectory){$HistoryDirectory=(Initialize-CdsaData -AppDirectory $PSScriptRoot).History}
$mutex=New-Object Threading.Mutex($false,('Local\'+(Get-QuietTaskName $PSScriptRoot)))
$owned=$false
try{
    try{$owned=$mutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$owned=$true}
    if(-not $owned){exit 0}
    $result=Invoke-QuietCheck -HistoryDirectory $HistoryDirectory -Scheduled:$Scheduled
    if($result.PSObject.Properties['Skipped'] -and $result.Skipped){exit 0}
    $settings=Read-QuietSettings $HistoryDirectory
    if($Scheduled -and $settings.Notifications -and -not $NoNotification -and @($result.NewAlerts).Count){
        Add-Type -AssemblyName System.Windows.Forms,System.Drawing
        $icon=New-Object Windows.Forms.NotifyIcon
        try{
            $icon.Icon=[Drawing.SystemIcons]::Information;$icon.Visible=$true
            $icon.BalloonTipTitle='C Drive Space Analyzer - storage change'
            $icon.BalloonTipText=($result.NewAlerts|Select-Object -First 2|ForEach-Object Title)-join "`n"
            $icon.ShowBalloonTip(6000);Start-Sleep -Seconds 7
        }finally{$icon.Dispose()}
    }
    exit 0
}catch{
    [void][IO.Directory]::CreateDirectory($HistoryDirectory)
    [IO.File]::WriteAllText((Join-Path $HistoryDirectory 'Last-Monitor-Error.txt'),($_.Exception.ToString()+"`n"+$_.ScriptStackTrace))
    exit 1
}finally{if($owned){$mutex.ReleaseMutex()};$mutex.Dispose()}
