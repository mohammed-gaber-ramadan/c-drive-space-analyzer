#requires -Version 5.1
param([Parameter(Mandatory)][string]$TestDirectory)
$ErrorActionPreference='Stop'
$app=Split-Path $PSScriptRoot -Parent
$root=Join-Path ([IO.Path]::GetFullPath($TestDirectory)) ([guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$history=Join-Path $root 'History';[void][IO.Directory]::CreateDirectory($history)
$badConfig=Join-Path $root 'Bad-Settings.json';[IO.File]::WriteAllText($badConfig,'{invalid JSON')
[IO.File]::WriteAllText((Join-Path $history 'Installed-Programs.json'),'{broken history')
$worker=Join-Path $app 'Maintenance-Worker.ps1'
$script:checks=0
function Run-Worker([string]$Suffix,[string]$Extra=''){
    $folder=Join-Path $root $Suffix;[void][IO.Directory]::CreateDirectory($folder)
    $arguments="-NoProfile -ExecutionPolicy Bypass -STA -File `"$worker`" -OutputDirectory `"$folder`" -HistoryDirectory `"$history`" -SettingsPath `"$badConfig`" $Extra"
    $p=Start-Process powershell.exe -ArgumentList $arguments -WindowStyle Hidden -RedirectStandardOutput (Join-Path $folder 'Output.txt') -RedirectStandardError (Join-Path $folder 'Error.txt') -PassThru -Wait
    return [pscustomobject]@{ExitCode=$p.ExitCode;Folder=$folder}
}
$first=Run-Worker 'First'
if($first.ExitCode -ne 0){throw (Get-Content -Raw (Join-Path $first.Folder 'Error.txt'))};$script:checks++
$data=Get-Content -Raw (Join-Path $first.Folder 'Maintenance-Results.json')|ConvertFrom-Json
if($data.SchemaVersion -ne 1 -or -not $data.Limits){throw 'Invalid result schema'};$script:checks++
if(@($data.Programs|Where-Object{-not $_.PSObject.Properties['UsageEvidence'] -or -not $_.PSObject.Properties['VersionSortKey']}).Count){throw 'Recommendation/sort fields missing.'};$script:checks++
foreach($name in @('Installed-Programs.csv','Leftovers.csv','Programs-and-Leftovers.html','Status.json')){if(-not(Test-Path -LiteralPath (Join-Path $first.Folder $name))){throw "Missing export: $name"};$script:checks++}
$second=Run-Worker 'Repeated'
if($second.ExitCode -ne 0){throw 'Repeated refresh failed.'};$script:checks++
$badQuery=Join-Path $root 'Bad-Query.json';[IO.File]::WriteAllText($badQuery,'invalid')
$failure=Run-Worker 'Failure' ("-QueryFile `"$badQuery`"")
if($failure.ExitCode -eq 0 -or -not(Test-Path -LiteralPath (Join-Path $failure.Folder 'Failure.txt'))){throw 'Worker failure was not signaled clearly.'};$script:checks++
$emptyRequest=Join-Path $root 'Empty-Request.json';[IO.File]::WriteAllText($emptyRequest,'[]')
$empty=Run-Worker 'Empty-Recycle' ("-RecycleRequest `"$emptyRequest`"")
if($empty.ExitCode -ne 0){throw 'Empty removal request should complete without deleting anything.'};$script:checks++
$keptPath=Join-Path $root 'keep.tmp';[IO.File]::WriteAllText($keptPath,'kept fixture')
$requestPath=Join-Path $root 'Kept-Request.json'
ConvertTo-Json -InputObject @([pscustomobject]@{Path=$keptPath;Kind='Old temporary file';CanRecycle=$true})|Set-Content -LiteralPath $requestPath
ConvertTo-Json -InputObject @([pscustomobject]@{Path=$keptPath})|Set-Content -LiteralPath (Join-Path $history 'Kept-Items.json')
$kept=Run-Worker 'Keep-Protection' ("-RecycleRequest `"$requestPath`"")
$result=@(Get-Content -Raw (Join-Path $kept.Folder 'Recycle-Results.json')|ConvertFrom-Json)[0]
if($result.Success -or $result.Message -notlike '*marked Keep*' -or -not [IO.File]::Exists($keptPath)){throw 'Saved keep decision was not enforced by worker.'};$script:checks++
# Test the optional query with a harmless local WinGet stand-in; never contact a source.
$bin=Join-Path $root 'Stub';[void][IO.Directory]::CreateDirectory($bin)
Add-Type -TypeDefinition 'using System; public static class FixtureWinget { public static int Main(string[] args) { if(String.Join(" ",args)!="list --upgrade-available --disable-interactivity --source winget") return 91; Console.WriteLine("FixtureApp 1.0 2.0 winget"); return 0; } }' -OutputAssembly (Join-Path $bin 'winget.exe') -OutputType ConsoleApplication
$previousPath=$env:PATH
try{$env:PATH=$bin+';'+$previousPath;$updates=Run-Worker 'Update-Stub' '-UpdateCheck'}finally{$env:PATH=$previousPath}
if($updates.ExitCode -ne 0 -or (Get-Content -Raw (Join-Path $updates.Folder 'Available-Updates.txt')) -notlike '*FixtureApp 1.0 2.0*'){throw 'Read-only update query failed.'};$script:checks++
Write-Host "$script:checks worker integration checks passed. Artifacts: $root"
