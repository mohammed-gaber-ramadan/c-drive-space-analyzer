#requires -Version 5.1
param([Parameter(Mandatory)][string]$TestDirectory)
$ErrorActionPreference='Stop'
$app=Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $app 'Modules\StorageCompanion.psm1') -Force
$root=Join-Path ([IO.Path]::GetFullPath($TestDirectory)) ([guid]::NewGuid().ToString('N'))
$fixture=Join-Path $root 'App';[void][IO.Directory]::CreateDirectory($fixture)
[IO.File]::WriteAllBytes((Join-Path $fixture 'binary.dat'),(New-Object byte[] 4096))
$history=Join-Path $root 'History';$settings=New-QuietSettings;$settings.WatchIds=@()
Write-CompanionJson (Join-Path $history 'Quiet-Settings.json') $settings
$program=Join-Path $root 'Program.json'
Write-CompanionJson $program ([pscustomobject]@{Id='WorkerFixture';Name='Fixture <storage>';Publisher='Fixture';InstallLocation=$fixture;Kind='Desktop'})
function Run-Check([string]$Mode,[string]$Name,[string]$Extra=''){
    $out=Join-Path $root $Name;[void][IO.Directory]::CreateDirectory($out)
    $arguments="-NoProfile -ExecutionPolicy Bypass -File `"$app\Companion-Worker.ps1`" -Mode $Mode -HistoryDirectory `"$history`" -OutputDirectory `"$out`" $Extra"
    $p=Start-Process powershell.exe -ArgumentList $arguments -WindowStyle Hidden -RedirectStandardError (Join-Path $out 'Error.txt') -RedirectStandardOutput (Join-Path $out 'Output.txt') -PassThru
    [void]$p.Handle;$p.WaitForExit()
    return [pscustomobject]@{Code=$p.ExitCode;Folder=$out}
}
$checks=0
$result=Run-Check AppStorage 'Storage' ("-ProgramFile `"$program`"")
if($result.Code -ne 0){throw 'Storage worker failed.'};$checks++
$data=Get-Content -Raw (Join-Path $result.Folder 'Result.json')|ConvertFrom-Json
if($data.TotalBytes -ne 4096){throw 'Storage worker did not measure the fixture exactly once.'};$checks++
foreach($file in @('Application-Storage.csv','Application-Storage.html','Status.json')){if(-not(Test-Path (Join-Path $result.Folder $file))){throw "Missing export $file"};$checks++}
$status=Get-Content -Raw (Join-Path $result.Folder 'Status.json')|ConvertFrom-Json
if($status.Percent -ne 100 -or -not $status.Updated){throw 'Completed companion work must publish percentage and update time.'};$checks++
if((Get-Content -Raw (Join-Path $result.Folder 'Application-Storage.html')) -notmatch 'Fixture &lt;storage&gt;'){throw 'HTML application name was not encoded.'};$checks++
$result=Run-Check QuickCheck 'Quick'
if($result.Code -ne 0 -or -not(Test-Path (Join-Path $history 'Quiet-State.json'))){throw 'Quick-check worker failed to create its local baseline.'};$checks++
if((Read-QuietSettings $history).Enabled){throw 'Manual check unexpectedly enabled scheduled monitoring.'};$checks++
$result=Run-Check AppStorage 'Failure'
if($result.Code -eq 0 -or -not(Test-Path (Join-Path $result.Folder 'Failure.txt'))){throw 'Missing program did not produce an actionable failure.'};$checks++
Write-Host "$checks companion-worker integration checks passed. Artifacts: $root"
