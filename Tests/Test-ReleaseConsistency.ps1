#requires -Version 5.1
# Verifies that the release version is stated consistently across settings and documentation headers.
$ErrorActionPreference='Stop';Set-StrictMode -Version Latest
$app=Split-Path $PSScriptRoot -Parent
$script:checks=0;function Assert([bool]$Condition,[string]$Name){if(-not $Condition){throw "FAILED: $Name"};$script:checks++}
function Read-Json([string]$Name){return Get-Content -Raw -LiteralPath (Join-Path $app $Name)|ConvertFrom-Json}

$version=(Read-Json 'Version.json').Version
Assert ($version -match '^\d+\.\d+\.\d+$') "Version.json holds a semantic version ($version)"
foreach($name in @('Settings.json','Maintenance-Settings.json')){Assert ((Read-Json $name).Version -eq $version) "$name version matches $version"}

$releaseHeading=@(Get-Content -LiteralPath (Join-Path $app 'RELEASE-NOTES.md')|Where-Object{$_ -match '^# '})[0]
Assert ($releaseHeading -match [regex]::Escape($version)+'\s*$') "RELEASE-NOTES.md top heading names $version"

# Any top-level document heading that carries a version must carry the current one.
foreach($doc in @(Get-ChildItem -LiteralPath $app -Filter '*.md' -File)){
    $heading=@(Get-Content -LiteralPath $doc.FullName -TotalCount 5|Where-Object{$_ -match '^# '})|Select-Object -First 1
    if($heading -and $heading -match '(\d+\.\d+\.\d+)'){Assert ($matches[1] -eq $version) "$($doc.Name) heading version $($matches[1]) matches $version"}
}
$readme=Get-Content -Raw -LiteralPath (Join-Path $app 'README.md')
foreach($m in [regex]::Matches($readme,'Version (\d+\.\d+\.\d+)')){Assert ($m.Groups[1].Value -eq $version) "README version mention $($m.Groups[1].Value) matches $version"}
Write-Output "$script:checks release-consistency checks passed for version $version."
