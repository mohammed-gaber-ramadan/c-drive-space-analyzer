#requires -Version 5.1
# -Label marks a pre-release package in its file name only (for example rc1-private), so the final release builds from the same commit.
[CmdletBinding()]param([Parameter(Mandatory)][string]$StagingDirectory,[Parameter(Mandatory)][string]$PackageDirectory,[ValidatePattern('^[a-z0-9]+(-[a-z0-9]+)*$')][string]$Label)
$ErrorActionPreference='Stop'
$version=(Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'Version.json')|ConvertFrom-Json).Version

# Explicit release allow-list. Only runtime files and user-facing documentation are packaged.
$runtimeFiles=@(
    'Run C Drive Space Analyzer.cmd','C-Drive-Space-Analyzer-UI.ps1','C-Drive-Space-Analyzer.ps1','Activity-UI.ps1',
    'ProgramMaintenance-UI.ps1','Maintenance-Worker.ps1','Companion-UI.ps1','Companion-Worker.ps1','Quiet-Monitor.ps1',
    'SafeCleanup-UI.ps1','SafeCleanup-Worker.ps1','Settings-UI.ps1','TodayScan-UI.ps1',
    'Version.json','Sample-Report.html',
    'LICENSE','README.md','RELEASE-NOTES.md','ARCHITECTURE.md','SAFETY-MODEL.md','DAILY-STORAGE.md','CLEANUP-HANDLERS.md',
    'UNINSTALL-AND-LEFTOVERS.md','TEST-RESULTS.md','CONTRIBUTING.md'
)
$runtimeFolders=@('Modules','Views')
# The shipped -ProgressSelfTest and -CleanupSelfTest/-CleanupRestartSelfTest switches dot-source these files,
# so they are the only test files packaged (needed for verification from an extracted release).
$runtimeTestFiles=@('Tests\Progress-UI.SelfTest.ps1','Tests\Cleanup-UI.SelfTest.ps1','Tests\Settings-UI.SelfTest.ps1','Tests\TodayScan-UI.SelfTest.ps1','Tests\TodayTrend-UI.SelfTest.ps1','Tests\TodayGrowth-UI.SelfTest.ps1','Tests\FindingsAppStorage-UI.SelfTest.ps1')
# Repository-only files. Every root file must be classified, so a new script cannot be silently left out or shipped.
# Settings.json and Maintenance-Settings.json are not shipped (1.6.6): defaults live in code and user settings live in the
# per-user data folder, so extracting a new version over an old folder no longer replaces an earlier customized file.
# '.git' is a file (not a folder) in a git worktree (issue #8). It is never copied: packaging uses the allow-list above.
$developmentFiles=@('Build-Release.ps1','CLAUDE.md','ROADMAP.md','GALION-REVIEW.md','.gitignore','.gitattributes','Settings.json','Maintenance-Settings.json','.git')

$unclassified=@(Get-ChildItem -LiteralPath $PSScriptRoot -File -Force|Where-Object{$_.Name -notin $runtimeFiles -and $_.Name -notin $developmentFiles}|ForEach-Object Name)
if($unclassified.Count){throw ('Unclassified root file(s); add them to the runtime or development list in Build-Release.ps1: '+($unclassified -join ', '))}
foreach($relative in @($runtimeFiles+$runtimeFolders+$runtimeTestFiles)){if(-not(Test-Path -LiteralPath (Join-Path $PSScriptRoot $relative))){throw "Release input is missing: $relative"}}

$stage=Join-Path $StagingDirectory ([guid]::NewGuid().ToString('N'))
$app=Join-Path $stage 'C-Drive-Space-Analyzer'
[void][IO.Directory]::CreateDirectory($app)
foreach($name in $runtimeFiles){Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $app}
foreach($name in $runtimeFolders){Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination (Join-Path $app $name) -Recurse}
foreach($relative in $runtimeTestFiles){$target=Join-Path $app $relative;[void][IO.Directory]::CreateDirectory((Split-Path $target -Parent));Copy-Item -LiteralPath (Join-Path $PSScriptRoot $relative) -Destination $target}
foreach($name in @('Reports','History')){[void][IO.Directory]::CreateDirectory((Join-Path $app $name))}
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$zip=Join-Path $PackageDirectory ("C-Drive-Space-Analyzer-v$version"+$(if($Label){"-$Label"}else{''})+'.zip')
Compress-Archive -LiteralPath $app -DestinationPath $zip -Force

# Verify the archive: nothing outside the allow-list, and empty runtime-data folders only.
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive=[IO.Compression.ZipFile]::OpenRead($zip)
try{
    foreach($entry in $archive.Entries){
        $relative=($entry.FullName -replace '/','\') -replace '^C-Drive-Space-Analyzer\\',''
        if($relative -in @('Reports\','History\')){continue}
        $ok=($relative -in $runtimeFiles) -or ($relative -in $runtimeTestFiles) -or (($relative -split '\\')[0] -in $runtimeFolders)
        if(-not $ok){throw "Unexpected file in release archive: $($entry.FullName)"}
    }
}finally{$archive.Dispose()}
Write-Output $zip
