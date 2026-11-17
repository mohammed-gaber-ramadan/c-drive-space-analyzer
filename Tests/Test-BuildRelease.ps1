#requires -Version 5.1
# Builds the release package from a normal git checkout and from a git worktree of it (issue #8: inside a worktree
# `.git` is a file, not a folder) and checks both archives. Everything happens in a throwaway git repository created
# under -TestDirectory; the real repository and its worktree list are never touched.
# -AppDirectory tests another copy (for example an older checkout, to show the failure before the fix).
[CmdletBinding()]param([Parameter(Mandatory)][string]$TestDirectory,[string]$AppDirectory)
$ErrorActionPreference='Stop';Set-StrictMode -Version Latest
$script:checks=0;function Assert([bool]$Condition,[string]$Name){if(-not $Condition){throw "FAILED: $Name"};$script:checks++}
function Invoke-Git([string]$Repo){
    $old=$ErrorActionPreference;$ErrorActionPreference='Continue'
    try{$out=& git -C $Repo -c user.name=cdsa-test -c user.email=cdsa-test@invalid -c core.autocrlf=false @args 2>&1}finally{$ErrorActionPreference=$old}
    if($LASTEXITCODE -ne 0){throw "git $($args -join ' ') failed in ${Repo}: $($out|Out-String)"};return $out
}
function Invoke-Build([string]$Root,[string]$Name,[string[]]$Extra=@()){
    $stage=Join-Path $run "$Name-stage";$dist=Join-Path $run "$Name-dist"
    $old=$ErrorActionPreference;$ErrorActionPreference='Continue'
    try{$out=& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root 'Build-Release.ps1') -StagingDirectory $stage -PackageDirectory $dist @Extra 2>&1|Out-String;$code=$LASTEXITCODE}finally{$ErrorActionPreference=$old}
    $zip=@(Get-ChildItem -LiteralPath $dist -Filter '*.zip' -File -ErrorAction SilentlyContinue)
    return [pscustomobject]@{ExitCode=$code;Output=$out;Zip=$(if($zip.Count -eq 1){$zip[0].FullName}else{$null})}
}
function Get-ZipEntries([string]$Zip){
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $a=[IO.Compression.ZipFile]::OpenRead($Zip)
    try{return @($a.Entries|ForEach-Object{(($_.FullName -replace '\\','/') -replace '^C-Drive-Space-Analyzer/','')}|Sort-Object)}finally{$a.Dispose()}
}

if(-not $AppDirectory){$AppDirectory=Split-Path $PSScriptRoot -Parent}
$TestDirectory=[IO.Path]::GetFullPath($TestDirectory);$AppDirectory=[IO.Path]::GetFullPath($AppDirectory)
$run=Join-Path $TestDirectory ('Run-'+[DateTime]::Now.ToString('yyyyMMdd-HHmmss-fff'))
$checkout=Join-Path $run 'checkout';$worktree=Join-Path $run 'worktree'
[void][IO.Directory]::CreateDirectory($checkout)

# Source files: what git tracks (or would track) in the app copy. Ignored runtime data (History, Reports, dist) is left out.
$files=@(Invoke-Git $AppDirectory ls-files -co --exclude-standard|ForEach-Object{"$_"}|Where-Object{Test-Path -LiteralPath (Join-Path $AppDirectory $_) -PathType Leaf}|Sort-Object -Unique)
Assert ($files.Count -gt 20) "the app copy lists its source files ($($files.Count))"
foreach($f in $files){$target=Join-Path $checkout $f;[void][IO.Directory]::CreateDirectory((Split-Path $target -Parent));Copy-Item -LiteralPath (Join-Path $AppDirectory $f) -Destination $target}
[void](Invoke-Git $checkout init -q)
[void](Invoke-Git $checkout add -A)
[void](Invoke-Git $checkout commit -q -m fixture)
[void](Invoke-Git $checkout worktree add -q --detach $worktree HEAD)
Assert (Test-Path -LiteralPath (Join-Path $checkout '.git') -PathType Container) 'the normal checkout has a .git folder'
Assert (Test-Path -LiteralPath (Join-Path $worktree '.git') -PathType Leaf) 'the worktree has a .git file (the issue #8 condition)'

$normal=Invoke-Build $checkout 'checkout'
Assert ($normal.ExitCode -eq 0 -and $normal.Zip) "the build succeeds from a normal checkout: $($normal.Output)"
$wt=Invoke-Build $worktree 'worktree'
Assert ($wt.ExitCode -eq 0 -and $wt.Zip) "the build succeeds from a git worktree (issue #8): $($wt.Output)"

$a=Get-ZipEntries $normal.Zip;$b=Get-ZipEntries $wt.Zip
Assert ([IO.Path]::GetFileName($normal.Zip) -eq [IO.Path]::GetFileName($wt.Zip)) 'both builds name the package the same'
Assert (-not (Compare-Object $a $b)) ('both packages hold the same entries; differences: '+((Compare-Object $a $b|ForEach-Object{"$($_.SideIndicator) $($_.InputObject)"}) -join ', '))

# Expectations independent of the build script's own lists.
$devOnly=@('Build-Release.ps1','CLAUDE.md','ROADMAP.md','GALION-REVIEW.md','.gitignore','.gitattributes','Settings.json','Maintenance-Settings.json')
foreach($e in $b){
    $parts=@($e.TrimEnd('/') -split '/')
    Assert ($parts -notcontains '.git' -and $parts -notcontains '.github') "no git metadata is packaged ($e)"
    Assert ($e -notin $devOnly) "no development-only root file is packaged ($e)"
    if($parts[0] -eq 'Tests'){Assert ($e -like 'Tests/*.SelfTest.ps1') "only shipped self-test helpers are packaged from Tests ($e)"}
    if($parts[0] -in @('Reports','History')){Assert ($e -in @('Reports/','History/')) "runtime-data folders are packaged empty ($e)"}
}
foreach($required in @('Reports/','History/','Version.json','Run C Drive Space Analyzer.cmd','C-Drive-Space-Analyzer-UI.ps1')){Assert ($required -in $b) "the package contains $required"}
foreach($f in @($files|Where-Object{$_ -like 'Modules/*' -or $_ -like 'Views/*'})){Assert ($f -in $b) "every tracked module and view is packaged ($f)"}

# The allow-list must still refuse an unclassified root file inside a worktree.
Set-Content -LiteralPath (Join-Path $worktree 'stray.txt') -Value 'not classified'
$stray=Invoke-Build $worktree 'stray'
# The child's error text is wrapped at the console width (sometimes mid-word), so match it with all whitespace removed.
$flat=$stray.Output -replace '\s+',''
Assert ($stray.ExitCode -ne 0 -and $flat -match 'Unclassifiedrootfile') "an unclassified root file still fails the build in a worktree: $($stray.Output)"
Assert ($flat -match 'Build-Release\.ps1:stray\.txt(?![,\w.])') "exactly stray.txt is reported as unclassified, not .git: $($stray.Output)"
Remove-Item -LiteralPath (Join-Path $worktree 'stray.txt')

# A pre-release label changes only the package file name; an unsafe label is refused.
$version=(Get-Content -Raw -LiteralPath (Join-Path $worktree 'Version.json')|ConvertFrom-Json).Version
$labelled=Invoke-Build $worktree 'labelled' @('-Label','rc1-private')
Assert ($labelled.ExitCode -eq 0 -and $labelled.Zip -and [IO.Path]::GetFileName($labelled.Zip) -eq "C-Drive-Space-Analyzer-v$version-rc1-private.zip") "a labelled build names the package ...-v$version-rc1-private.zip: $($labelled.Output)"
Assert (-not (Compare-Object $b (Get-ZipEntries $labelled.Zip))) 'a labelled package holds the same entries'
$badLabel=Invoke-Build $worktree 'badlabel' @('-Label','..\x')
Assert ($badLabel.ExitCode -ne 0 -and -not $badLabel.Zip) 'an unsafe label is refused and builds nothing'

[void](Invoke-Git $checkout worktree remove --force $worktree)
Write-Output "$script:checks build-release checks passed (normal checkout and git worktree; $($b.Count) archive entries)."
