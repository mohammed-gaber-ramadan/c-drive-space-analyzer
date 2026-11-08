#requires -Version 5.1
[CmdletBinding()]param([Parameter(Mandatory)][string]$StagingDirectory,[Parameter(Mandatory)][string]$PackageDirectory)
$ErrorActionPreference='Stop'
$version=(Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'Version.json')|ConvertFrom-Json).Version
$stage=Join-Path $StagingDirectory ([guid]::NewGuid().ToString('N'))
$app=Join-Path $stage 'C-Drive-Space-Analyzer'
[void][IO.Directory]::CreateDirectory($app)
Get-ChildItem -LiteralPath $PSScriptRoot -File | Copy-Item -Destination $app
foreach($name in @('Modules','Views','Tests')){Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination (Join-Path $app $name) -Recurse}
foreach($name in @('Reports','History')){[void][IO.Directory]::CreateDirectory((Join-Path $app $name))}
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$zip=Join-Path $PackageDirectory "C-Drive-Space-Analyzer-v$version.zip"
Compress-Archive -LiteralPath $app -DestinationPath $zip -Force
Write-Output $zip
