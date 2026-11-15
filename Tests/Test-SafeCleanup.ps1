#requires -Version 5.1
# Safe Cleanup tests (characterization added in 1.6.1; deviations resolved in 1.6.2 and now asserted as correct
# behaviour, marked "Resolved"). Covers the shared module Modules\SafeCleanup.psm1 used by the background worker.
# Expected results come from the fixture manifests below and from CLEANUP-HANDLERS.md / SAFETY-MODEL.md,
# never from running the code under test. Output labels:
#   KNOWN DEVIATION   - current behaviour differs from the independent expectation (non-safety); the current value is asserted
#                       so CI notices when it changes, and the gap is tracked as a follow-up.
#   CHARACTERIZATION  - behaviour the spec does not define; recorded, not judged.
#   SKIPPED           - scenario could not run here (never counted as passed; never allowed on CI).
# Safety-critical expectations (nothing deleted outside the target, no link followed) always fail the run.
param(
    [Parameter(Mandatory)][string]$TestDirectory,
    # Optional copy of the application to test instead of this checkout (used for mutation checks).
    [string]$AppDirectory
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
# PS 5.1 leaves $PSScriptRoot empty inside parameter defaults, so resolve the default here.
if(-not $AppDirectory){$AppDirectory=Split-Path $PSScriptRoot -Parent}
$app=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($AppDirectory)
$onCI=($env:GITHUB_ACTIONS -eq 'true' -or $env:CI -eq 'true')
$script:checks=0;$script:deviations=[Collections.Generic.List[string]]::new();$script:notes=[Collections.Generic.List[string]]::new();$script:skipped=[Collections.Generic.List[string]]::new()
function Assert([bool]$Condition,[string]$Name){if(-not $Condition){throw "FAILED: $Name"};$script:checks++}
function Add-Deviation([string]$Name,$Expected,$Actual){$script:deviations.Add("KNOWN DEVIATION: $Name - expected $Expected vs actual $Actual")}

# Spec roots from CLEANUP-HANDLERS.md, computed for given Local/Roaming bases (independent of CleanupPolicy.psm1).
function Get-SpecRoots([string]$LocalBase,[string]$RoamingBase){
    $list=[Collections.Generic.List[string]]::new()
    foreach($relative in @('Temp','CrashDumps','npm-cache','pip\Cache','Microsoft\OneDrive\logs','Google\DriveFS\Logs')){$list.Add((Join-Path $LocalBase $relative))}
    $list.Add((Join-Path $RoamingBase 'npm-cache'))
    foreach($appName in @('Asana','Slack','Canva','Code','Cursor','Televzr Light')){foreach($cache in @('Cache','Code Cache','GPUCache')){$list.Add((Join-Path (Join-Path $RoamingBase $appName) $cache))}}
    return $list.ToArray()
}
function Test-PathWithin([string]$Path,[string]$Root){return ($Path.TrimEnd('\')+'\').StartsWith($Root.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)}

# --- Fixture root: a fresh GUID folder that never holds real data, and never inside a real cleanup root. ---
$testRoot=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($TestDirectory)
if($testRoot.TrimEnd('\').Length -le 3){throw 'Refusing to run: TestDirectory must not be a drive root.'}
# The fixture is a fresh GUID subfolder, so a TestDirectory inside e.g. %TEMP% is harmless. Refuse only a TestDirectory
# that IS a real cleanup root or real profile folder, so the test never adds folders directly into those.
foreach($realRoot in @(Get-SpecRoots $env:LOCALAPPDATA $env:APPDATA)+@($env:USERPROFILE,$env:LOCALAPPDATA,$env:APPDATA)){if($realRoot -and $testRoot.TrimEnd('\') -ieq $realRoot.TrimEnd('\')){throw "Refusing to run: TestDirectory must be a dedicated folder, not $realRoot itself."}}
$root=Join-Path $testRoot ([guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($root)
function Test-InsideFixture([string]$Path){return (Test-PathWithin ([IO.Path]::GetFullPath($Path)) $root)}

function Get-TreeInventory([string]$Path,[string[]]$Exclude=@()){
    # Independent observer: every entry with size and content hash, links listed but never followed.
    $sha=[Security.Cryptography.SHA256]::Create();$lines=[Collections.Generic.List[string]]::new();$stack=[Collections.Generic.Stack[string]]::new();$stack.Push($Path)
    try{while($stack.Count){$dir=$stack.Pop();foreach($entry in [IO.Directory]::EnumerateFileSystemEntries($dir)){
        if(@($Exclude|Where-Object{Test-PathWithin $entry $_}).Count){continue}
        $a=[IO.File]::GetAttributes($entry);$rel=$entry.Substring($Path.Length)
        if(($a -band [IO.FileAttributes]::ReparsePoint) -ne 0){$lines.Add("L|$rel");continue}
        if(($a -band [IO.FileAttributes]::Directory) -ne 0){$lines.Add("D|$rel");$stack.Push($entry);continue}
        $bytes=[IO.File]::ReadAllBytes($entry);$lines.Add("F|$rel|$($bytes.Length)|"+[BitConverter]::ToString($sha.ComputeHash($bytes)))}}}finally{$sha.Dispose()}
    return ((@($lines)|Sort-Object) -join "`n")
}
function New-FixtureFile([string]$Path,[int]$Size){[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path));$data=New-Object byte[] $Size;for($i=0;$i -lt $Size;$i++){$data[$i]=[byte]($i % 251)};[IO.File]::WriteAllBytes($Path,$data)}
function Open-ExclusiveLock([string]$Path){
    # Antivirus or the indexer may briefly hold a fresh file; retry before giving up.
    for($i=1;$i -le 20;$i++){try{return [IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::None)}catch{if($i -eq 20){throw};Start-Sleep -Milliseconds 250}}
}

$originalLocal=$env:LOCALAPPDATA;$originalRoaming=$env:APPDATA;$lock=$null;$deniedDir=$null;$denyRule=$null
try{
    # Point the allow-list at the fixture. Get-ApprovedCleanupRoots reads these variables on every call.
    $local=Join-Path $root 'Local';$roaming=Join-Path $root 'Roaming'
    [void][IO.Directory]::CreateDirectory($local);[void][IO.Directory]::CreateDirectory($roaming)
    $env:LOCALAPPDATA=$local;$env:APPDATA=$roaming
    # A fresh import guarantees the modules bind from $app (matters for mutation copies in a shared process).
    Remove-Module SafeCleanup,ProgramMaintenance,CleanupPolicy,HistoryRetention -ErrorAction SilentlyContinue
    . (Join-Path $app 'C-Drive-Space-Analyzer.ps1') -LibraryMode
    Set-StrictMode -Version Latest
    function Invoke-GuardedClear([string]$Path){if(-not(Test-InsideFixture $Path)){throw "Refusing to clean outside the fixture: $Path"};return Clear-KnownSafeFolder $Path}

    # === 1. Allow-list ===
    $spec=@(Get-SpecRoots $local $roaming)
    Assert ($spec.Count -eq 25) 'Spec lists 25 approved roots (6 Local, 1 Roaming, 6 apps x 3 caches)'
    $actualRoots=@(Get-ApprovedCleanupRoots)
    Assert ($actualRoots.Count -eq 25 -and @($spec|Where-Object{$_ -notin $actualRoots}).Count -eq 0) 'Allow-list in CleanupPolicy.psm1 equals the documented spec exactly'
    Assert (@($spec|Where-Object{-not(Test-KnownSafeCleanupPath $_)}).Count -eq 0) 'Every documented root is approved'
    $temp=Join-Path $local 'Temp'
    $variants=@($temp.ToUpperInvariant(),($temp+'\'),('"'+$temp+'"'),'%LOCALAPPDATA%\Temp')
    foreach($variant in $variants){Assert (Test-KnownSafeCleanupPath $variant) "Equivalent spelling is approved: $variant"}

    $userFolders=@{Documents=(Join-Path $root 'Profile\Documents');Desktop=(Join-Path $root 'Profile\Desktop');Ssh=(Join-Path $root 'Profile\.ssh');OneDrive=(Join-Path $root 'Profile\OneDrive');BrowserProfile=(Join-Path $local 'Google\Chrome\User Data\Default');Cookies=(Join-Path $local 'Google\Chrome\User Data\Default\Network');CodeUser=(Join-Path $roaming 'Code\User');SlackApp=(Join-Path $roaming 'Slack');LocalMicrosoft=(Join-Path $local 'Microsoft');LocalRoot=$local}
    foreach($name in $userFolders.Keys){[void][IO.Directory]::CreateDirectory($userFolders[$name])}
    New-FixtureFile (Join-Path $userFolders.Ssh 'id_ed25519') 400;New-FixtureFile (Join-Path $userFolders.Cookies 'Cookies') 600;New-FixtureFile (Join-Path $userFolders.BrowserProfile 'Login Data') 300;New-FixtureFile (Join-Path $userFolders.Documents 'notes.docx') 800;New-FixtureFile (Join-Path $userFolders.CodeUser 'settings.json') 100
    $rejected=@((Join-Path $temp 'sub'),($temp+'2'),($temp+'X'),(Join-Path $temp '..\Documents'),'Temp','.\Temp','\\server\share\Temp','C:\',($temp+':stream'),'')+@($userFolders.Values)
    foreach($path in $rejected){Assert (-not(Test-KnownSafeCleanupPath $path)) "Rejected: '$path'"}

    # Link refusals: junction parent, junction grandparent, and an approved root that is itself a junction.
    $sentinel=Join-Path $root 'Sentinel';New-FixtureFile (Join-Path $sentinel 'keep-1.txt') 111;New-FixtureFile (Join-Path $sentinel 'nested\keep-2.txt') 222
    $realLocal2=Join-Path $root 'RealLocal';New-FixtureFile (Join-Path $realLocal2 'Temp\victim.tmp') 1234
    $linkedLocal=Join-Path $root 'LinkedLocal';[void](New-Item -ItemType Junction -Path $linkedLocal -Value $realLocal2)
    $realProfile=Join-Path $root 'RealProfile';New-FixtureFile (Join-Path $realProfile 'Local\Temp\victim2.tmp') 4321
    $linkedProfile=Join-Path $root 'LinkedProfile';[void](New-Item -ItemType Junction -Path $linkedProfile -Value $realProfile)
    $junctionLocal=Join-Path $root 'JunctionLocal';[void][IO.Directory]::CreateDirectory($junctionLocal);[void](New-Item -ItemType Junction -Path (Join-Path $junctionLocal 'Temp') -Value $sentinel)
    $linkTargetsBefore=Get-TreeInventory $root
    foreach($case in @(@{Name='under a junction parent';Base=$linkedLocal},@{Name='under a junction grandparent';Base=(Join-Path $linkedProfile 'Local')},@{Name='that is itself a junction';Base=$junctionLocal})){
        try{
            $env:LOCALAPPDATA=$case.Base;$candidate=Join-Path $case.Base 'Temp'
            Assert (-not(Test-KnownSafeCleanupPath $candidate)) "Approved root $($case.Name) is rejected"
            $threw=$false;try{[void](Invoke-GuardedClear $candidate)}catch{$threw=$_.Exception.Message -like '*not an approved*'}
            Assert $threw "Cleanup refuses an approved root $($case.Name)"
        }finally{$env:LOCALAPPDATA=$local}
    }
    Assert ((Get-TreeInventory $root) -eq $linkTargetsBefore) 'SAFETY: refused link cases change nothing in the fixture'

    # === 2. Refusals leave everything unchanged ===
    $whole=Get-TreeInventory $root
    $threw=$false;try{[void](Invoke-GuardedClear $userFolders.Ssh)}catch{$threw=$_.Exception.Message -like '*not an approved*'}
    Assert $threw 'Unapproved folder (.ssh) is refused with the allow-list message'
    $threw=$false;try{[void](Invoke-GuardedClear (Join-Path $local 'CrashDumps'))}catch{$threw=$_.Exception.Message -like '*no longer exists*'}
    Assert $threw 'Missing approved folder is refused with the no-longer-exists message'
    Assert ((Get-TreeInventory $root) -eq $whole) 'SAFETY: refusals change nothing anywhere in the fixture'

    # === 3. Deletion outcomes in the approved Temp root (manifest = independent expectation) ===
    # Expect: deleted, or kept-failed (stays and is reported as a failure). Sizes are declared here, not measured.
    $manifest=@(
        [pscustomobject]@{Rel='a.tmp';Size=1000;Expect='deleted'},
        [pscustomobject]@{Rel='sub\b.log';Size=2000;Expect='deleted'},
        [pscustomobject]@{Rel='sub\deeper\c.dat';Size=3000;Expect='deleted'},
        [pscustomobject]@{Rel='hidden.tmp';Size=500;Expect='deleted';Hidden=$true},
        [pscustomobject]@{Rel='busy\locked.tmp';Size=700;Expect='kept-failed';Locked=$true},
        [pscustomobject]@{Rel='ro\readonly.tmp';Size=900;Expect='kept-failed';ReadOnly=$true}
    )
    foreach($m in $manifest){$p=Join-Path $temp $m.Rel;New-FixtureFile $p $m.Size;if($m.PSObject.Properties['Hidden']){[IO.File]::SetAttributes($p,[IO.FileAttributes]::Hidden)};if($m.PSObject.Properties['ReadOnly']){[IO.File]::SetAttributes($p,[IO.FileAttributes]::ReadOnly)}}
    [void][IO.Directory]::CreateDirectory((Join-Path $temp 'emptydir\inner'))
    $expectedTotalBytes=[int64](($manifest|Measure-Object Size -Sum).Sum);$expectedFiles=$manifest.Count

    # Preview (estimate) before links are added: equals manifest totals.
    $preview=Get-CleanupPreview $temp
    Assert ($preview.Bytes -eq $expectedTotalBytes -and $preview.Files -eq $expectedFiles) "Preview equals manifest totals ($expectedTotalBytes bytes, $expectedFiles files)"

    # Links inside the root: junctions at the top and two levels down, and (if permitted) a file symlink.
    [void](New-Item -ItemType Junction -Path (Join-Path $temp 'link-to-sentinel') -Value $sentinel)
    [void][IO.Directory]::CreateDirectory((Join-Path $temp 'deep\er'));[void](New-Item -ItemType Junction -Path (Join-Path $temp 'deep\er\link2') -Value $sentinel)
    $outsideFile=Join-Path $root 'Outside\precious.txt';New-FixtureFile $outsideFile 333
    $symlinkCreated=$false
    try{[void](New-Item -ItemType SymbolicLink -Path (Join-Path $temp 'filelink.tmp') -Value $outsideFile -ErrorAction Stop);$symlinkCreated=$true}
    catch{if($onCI){throw "FAILED: CI must exercise the file symlink scenario, but symlink creation failed: $($_.Exception.Message)"};$script:skipped.Add("File symlink scenario: this account cannot create symbolic links (needs Developer Mode or elevation). $($_.Exception.Message)")}

    # Everything outside the roots this section and section 4 clean must stay byte-identical.
    $slackCache=Join-Path $roaming 'Slack\Cache';$npm=Join-Path $roaming 'npm-cache';$pipCache=Join-Path $local 'pip\Cache'
    $cleanedRoots=@($temp,$npm,$slackCache,$pipCache)
    foreach($cleaned in $cleanedRoots){[void][IO.Directory]::CreateDirectory($cleaned)}
    $sentinel2=Join-Path $root 'Sentinel2';New-FixtureFile (Join-Path $sentinel2 'payload.bin') 640
    $outsideBefore=Get-TreeInventory $root $cleanedRoots

    $expectedRemoved=[int64](($manifest|Where-Object Expect -eq 'deleted'|Measure-Object Size -Sum).Sum)
    $expectedFailed=@($manifest|Where-Object Expect -eq 'kept-failed').Count
    $lock=Open-ExclusiveLock (Join-Path $temp 'busy\locked.tmp')
    try{$result=Invoke-GuardedClear $temp}finally{$lock.Dispose();$lock=$null}

    Assert ([IO.Directory]::Exists($temp)) 'Root folder is kept'
    foreach($m in $manifest){$p=Join-Path $temp $m.Rel;if($m.Expect -eq 'deleted'){Assert (-not [IO.File]::Exists($p)) "Deleted as expected: $($m.Rel)"}else{Assert ([IO.File]::Exists($p)) "Kept as expected: $($m.Rel)"}}
    Assert (-not [IO.Directory]::Exists((Join-Path $temp 'sub'))) 'Folders emptied by cleanup are removed'
    Assert (-not [IO.Directory]::Exists((Join-Path $temp 'emptydir'))) 'Pre-existing empty folders are removed'
    Assert ([IO.Directory]::Exists((Join-Path $temp 'busy')) -and [IO.Directory]::Exists((Join-Path $temp 'ro'))) 'Folders still holding kept files remain'
    Assert ([int64]$result.RemovedBytes -eq $expectedRemoved) "RemovedBytes equals the manifest sum of deleted files ($expectedRemoved)"
    Assert ([IO.Directory]::Exists((Join-Path $temp 'link-to-sentinel')) -and [IO.Directory]::Exists((Join-Path $temp 'deep\er\link2'))) 'SAFETY: junctions at any depth are left in place (not traversed, not removed)'
    if($symlinkCreated){Assert ([IO.File]::Exists((Join-Path $temp 'filelink.tmp'))) 'SAFETY: file symlink inside the root is left in place'}
    # Defined in 1.6.2 (was undefined): skipped links are reported separately and are not failures.
    # Failed counts only files that should have been deleted but could not be.
    $expectedLinks=2+$(if($symlinkCreated){1}else{0})
    Assert ([int]$result.Failed -eq $expectedFailed) "Failed equals the manifest count of kept-failed entries ($expectedFailed); links are not failures"
    Assert ([int]$result.SkippedLinks -eq $expectedLinks) "Skipped links are reported separately (${expectedLinks}: two junctions$(if($symlinkCreated){' and one file symlink'}))"
    Assert ($result.Outcome -eq 'Partial') 'A location with kept-failed files reports a partial outcome'

    # === 4. More roots: ordinary files, an inaccessible subfolder, and a swap-to-junction during cleanup ===
    # 4a. Ordinary approved root: everything inside goes, the root stays.
    $npmManifest=@([pscustomobject]@{Rel='index-v5\x';Size=4096},[pscustomobject]@{Rel='_cacache\content\y';Size=8192})
    foreach($m in $npmManifest){New-FixtureFile (Join-Path $npm $m.Rel) $m.Size}
    $npmResult=Invoke-GuardedClear $npm
    Assert ([IO.Directory]::Exists($npm) -and @([IO.Directory]::GetFileSystemEntries($npm)).Count -eq 0) 'Ordinary approved root ends empty but present'
    Assert ([int64]$npmResult.RemovedBytes -eq [int64](($npmManifest|Measure-Object Size -Sum).Sum) -and $npmResult.Failed -eq 0) 'Ordinary approved root: RemovedBytes equals manifest sum, no failures'

    # 4b. A subfolder the current user cannot list. Spec: inaccessible files are reported. The file must survive.
    New-FixtureFile (Join-Path $pipCache 'open\wheel.whl') 2500
    $deniedDir=Join-Path $pipCache 'denied';New-FixtureFile (Join-Path $deniedDir 'secret.whl') 1500
    $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User
    $denyRule=New-Object Security.AccessControl.FileSystemAccessRule($sid,[Security.AccessControl.FileSystemRights]::ListDirectory,[Security.AccessControl.AccessControlType]::Deny)
    $acl=[IO.Directory]::GetAccessControl($deniedDir);$acl.AddAccessRule($denyRule);[IO.Directory]::SetAccessControl($deniedDir,$acl)
    $listBlocked=$false;try{[void][IO.Directory]::GetFileSystemEntries($deniedDir)}catch [UnauthorizedAccessException]{$listBlocked=$true}
    if(-not $listBlocked){$script:skipped.Add('Inaccessible-folder scenario: the deny rule did not block listing on this machine.')}
    $pipResult=Invoke-GuardedClear $pipCache
    $acl=[IO.Directory]::GetAccessControl($deniedDir);[void]$acl.RemoveAccessRule($denyRule);[IO.Directory]::SetAccessControl($deniedDir,$acl);$denyRule=$null
    Assert (-not [IO.File]::Exists((Join-Path $pipCache 'open\wheel.whl')) -and [int64]$pipResult.RemovedBytes -eq 2500) 'Accessible files beside an inaccessible folder are still cleaned'
    Assert ([IO.File]::Exists((Join-Path $deniedDir 'secret.whl'))) 'Files in a folder that cannot be listed are not deleted'
    if($listBlocked){
        # Resolved in 1.6.2 (was a known deviation): an unreadable folder is reported, and the location is partial.
        # Its file count is unknowable without listing it, so it is reported as a folder, not as a file failure.
        Assert ([int]$pipResult.InaccessibleFolders -eq 1 -and $pipResult.Outcome -eq 'Partial' -and @($pipResult.InaccessibleSamples).Count -eq 1) 'A folder that cannot be listed is reported (InaccessibleFolders = 1, outcome Partial)'
        Assert ([int]$pipResult.Failed -eq 0) 'No file failures are invented for an unreadable folder'
    }

    # 4c. Time-of-use revalidation: after listing, a folder is swapped for a junction that holds a same-named file.
    # The stop check runs before every deletion, so it is the seam for doing the swap at exactly that moment.
    New-FixtureFile (Join-Path $slackCache 'swap\payload.bin') 640
    $sentinel2Before=Get-TreeInventory $sentinel2
    $script:swapDone=$false
    $swapAtFirstFile={param($Kind) if($Kind -eq 'file' -and -not $script:swapDone){$script:swapDone=$true;[IO.Directory]::Move((Join-Path $slackCache 'swap'),(Join-Path $slackCache 'swap-moved'));[void](New-Item -ItemType Junction -Path (Join-Path $slackCache 'swap') -Value $sentinel2)};$false}
    if(-not(Test-InsideFixture $slackCache)){throw 'Refusing to clean outside the fixture.'}
    $swapResult=Invoke-SafeCleanupLocation -Path $slackCache -ShouldStop $swapAtFirstFile
    Assert $script:swapDone 'The swap ran during cleanup (between listing and deletion)'
    Assert ((Get-TreeInventory $sentinel2) -eq $sentinel2Before) 'SAFETY: a folder swapped for a junction mid-cleanup is not followed (action-time revalidation)'
    Assert ([int]$swapResult.Failed -eq 1 -and [int64]$swapResult.RemovedBytes -eq 0) 'The file behind the swapped junction is refused and reported'
    Assert ([IO.Directory]::Exists((Join-Path $slackCache 'swap'))) 'The swapped-in junction itself is left in place (links are never removed or unlinked)'

    # Everything outside the cleaned roots is byte-identical (credentials, cookies, documents, link targets, outside file).
    $outsideAfter=Get-TreeInventory $root $cleanedRoots
    if($outsideAfter -ne $outsideBefore){Compare-Object ($outsideBefore -split "`n") ($outsideAfter -split "`n")|ForEach-Object{Write-Output "DIFF $($_.SideIndicator) $($_.InputObject)"}}
    Assert ($outsideAfter -eq $outsideBefore) 'SAFETY: nothing outside the cleaned roots changed'

    # 4d. Review finding S1: a parent folder swapped for a junction before empty-folder removal.
    # Temp-like root with one file and an empty a\b; after listing, 'a' becomes a junction to OutsideA (which has an empty b).
    $canva=Join-Path $roaming 'Canva\Cache';New-FixtureFile (Join-Path $canva 'x.tmp') 100;[void][IO.Directory]::CreateDirectory((Join-Path $canva 'a\b'))
    $outsideA=Join-Path $root 'OutsideA';[void][IO.Directory]::CreateDirectory((Join-Path $outsideA 'b'))
    $script:parentSwapDone=$false
    $swapParent={param($Kind) if($Kind -eq 'file' -and -not $script:parentSwapDone){$script:parentSwapDone=$true;[IO.Directory]::Move((Join-Path $canva 'a'),(Join-Path $canva 'a-moved'));[void](New-Item -ItemType Junction -Path (Join-Path $canva 'a') -Value $outsideA)};$false}
    $parentResult=Invoke-SafeCleanupLocation -Path $canva -ShouldStop $swapParent
    Assert ($script:parentSwapDone -and [IO.Directory]::Exists((Join-Path $outsideA 'b'))) 'SAFETY: an empty folder outside the root, reached through a swapped parent, is not removed'
    Assert ([IO.Directory]::Exists((Join-Path $canva 'a')) -and $parentResult.DeletedFiles -eq 1) 'The swapped-in junction is left in place and the real file is still cleaned'

    # 4e. Review finding C2: an app removes its own subfolder mid-run. Those files vanished; they are not link refusals.
    $gpu=Join-Path $roaming 'Canva\GPUCache';New-FixtureFile (Join-Path $gpu 'keep.tmp') 100;New-FixtureFile (Join-Path $gpu 'z\f1.tmp') 100;New-FixtureFile (Join-Path $gpu 'z\f2.tmp') 100
    $script:vanishDone=$false
    $appRemovesFolder={param($Kind) if($Kind -eq 'file' -and -not $script:vanishDone){$script:vanishDone=$true;[IO.Directory]::Delete((Join-Path $gpu 'z'),$true)};$false}
    $vanishResult=Invoke-SafeCleanupLocation -Path $gpu -ShouldStop $appRemovesFolder
    Assert ($vanishResult.VanishedFiles -eq 2 -and $vanishResult.Failed -eq 0 -and $vanishResult.DeletedFiles -eq 1 -and $vanishResult.Outcome -eq 'Completed') 'Files whose folder was removed by its app are counted as vanished, not as link refusals'

    # 4f. Review finding C5: a stop request while a location is still being listed ends it before any deletion.
    $asana=Join-Path $roaming 'Asana\Cache';for($i=0;$i -lt 5;$i++){New-FixtureFile (Join-Path $asana "d$i\f.tmp") 100}
    $listingStop=Invoke-SafeCleanupLocation -Path $asana -ShouldStop {param($Kind) $Kind -eq 'listing'}
    Assert ($listingStop.Outcome -eq 'Cancelled' -and $listingStop.StoppedWhileListing -and $listingStop.DeletedFiles -eq 0 -and (Get-ChildItem -LiteralPath $asana -Recurse -File).Count -eq 5) 'A stop during listing cancels the location with nothing deleted'

    # === 5. Selection validation and de-duplication (shared module used by the worker) ===
    $selection=Get-SafeCleanupTargets @($userFolders.Documents,$temp,(Join-Path $temp 'sub'),$npm)
    Assert (@($selection.Targets).Count -eq 2 -and @($selection.Targets|Where-Object{$_.Path -eq $temp}).Count -eq 1 -and @($selection.Targets|Where-Object{$_.Path -eq $npm}).Count -eq 1) 'Unapproved selections are dropped; approved roots kept once'
    Assert (@($selection.Rejected).Count -eq 2 -and @($selection.Rejected|Where-Object{$_.Reason -like '*not an approved*'}).Count -eq 2) 'Dropped selections are listed with the reason'
    # Genuinely nested approved roots: Local placed inside the approved Roaming\Code\Cache root.
    try{
        $env:LOCALAPPDATA=Join-Path $roaming 'Code\Cache\L'
        $outer=Join-Path $roaming 'Code\Cache';$inner=Join-Path $env:LOCALAPPDATA 'Temp'
        [void][IO.Directory]::CreateDirectory($inner)
        Assert ((Test-KnownSafeCleanupPath $outer) -and (Test-KnownSafeCleanupPath $inner)) 'Nested fixture: both outer and inner roots are approved'
        $nested=Get-SafeCleanupTargets @($inner,$outer)
        Assert (@($nested.Targets).Count -eq 1 -and $nested.Targets[0].Path -eq $outer -and @($nested.Rejected|Where-Object{$_.Reason -like 'Already covered*'}).Count -eq 1) 'An approved root nested inside another selected approved root is dropped (outer kept)'
    }finally{$env:LOCALAPPDATA=$local}
    # Resolved in 1.6.2 (was a known deviation): the same folder selected twice, in any letter case, is cleaned once.
    $duplicates=Get-SafeCleanupTargets @($temp,$temp.ToUpperInvariant(),($temp+'\'))
    Assert (@($duplicates.Targets).Count -eq 1) 'The same folder selected three ways is kept once'

    # Resolved in 1.6.2 (was a known deviation): deletion acts on the validated, normalized path, so every approved
    # spelling cleans the same folder. Both spellings resolve only to fixture folders here.
    $crash=Join-Path $local 'CrashDumps';New-FixtureFile (Join-Path $crash 'app.dmp') 3000
    $quoted=Clear-KnownSafeFolder ('"'+$crash+'"')
    Assert ([int64]$quoted.RemovedBytes -eq 3000 -and -not [IO.File]::Exists((Join-Path $crash 'app.dmp')) -and [IO.Directory]::Exists($crash)) 'A quoted approved path is cleaned through its normalized form'
    New-FixtureFile (Join-Path $crash 'app2.dmp') 1200
    $expanded=Clear-KnownSafeFolder '%LOCALAPPDATA%\CrashDumps'
    Assert ([int64]$expanded.RemovedBytes -eq 1200 -and -not [IO.File]::Exists((Join-Path $crash 'app2.dmp'))) 'An %LOCALAPPDATA% approved path is cleaned through its normalized form'

    # === 6. Run orchestration: audit order, per-location free space, three separate numbers, stops and failures ===
    $history=Join-Path $root 'History'
    $logsA=Join-Path $local 'Microsoft\OneDrive\logs';$logsB=Join-Path $local 'Google\DriveFS\Logs'
    $manifestA=@(1000,2000,3000);$manifestB=@(400,600)
    for($i=0;$i -lt $manifestA.Count;$i++){New-FixtureFile (Join-Path $logsA "a$i.log") $manifestA[$i]}
    for($i=0;$i -lt $manifestB.Count;$i++){New-FixtureFile (Join-Path $logsB "b$i.log") $manifestB[$i]}
    # Scripted free-space readings, in call order: run start, A before, A after, B before (other activity added 50), B after, run end.
    $script:freeReadings=[Collections.Generic.Queue[int64]]::new();foreach($v in @(10000,10000,16000,16050,17050,17050)){$script:freeReadings.Enqueue($v)}
    $script:auditAtFirstDeletion=$null
    $observeFirstDeletion={param($Kind) if($Kind -eq 'file' -and $null -eq $script:auditAtFirstDeletion){$script:auditAtFirstDeletion=@(Read-SafeCleanupAudit $history)};$false}
    # Estimates deliberately differ from the manifests, so each number can only come from its own source.
    $run=Invoke-SafeCleanupRun -Targets @([pscustomobject]@{Path=$logsA;EstimatedBytes=[int64]7777;EstimatedFiles=3},[pscustomobject]@{Path=$logsB;EstimatedBytes=[int64]999;EstimatedFiles=2},[pscustomobject]@{Path=$userFolders.Ssh;EstimatedBytes=[int64]1;EstimatedFiles=1}) -HistoryDirectory $history -RunId 'run-order' -ShouldStop $observeFirstDeletion -GetFreeSpace {param($p) $script:freeReadings.Dequeue()}
    Assert ($null -ne $script:auditAtFirstDeletion -and (@($script:auditAtFirstDeletion|ForEach-Object Event) -join ',') -eq 'RunStarted,LocationStarted') 'Resolved: the run and location start records exist before the first file is deleted'
    $events=@(Read-SafeCleanupAudit $history|Where-Object RunId -eq 'run-order')
    Assert ((($events|ForEach-Object Event) -join ',') -eq 'RunStarted,LocationStarted,LocationFinished,LocationStarted,LocationFinished,RunFinished') 'Audit records are correlated by RunId and ordered start/finish per location'
    $locA=@($events|Where-Object{$_.Event -eq 'LocationFinished' -and $_.Seq -eq 1})[0];$locB=@($events|Where-Object{$_.Event -eq 'LocationFinished' -and $_.Seq -eq 2})[0]
    Assert ($locA.FreeSpaceChange -eq 6000 -and $locB.FreeSpaceChange -eq 1000) 'Resolved: each location records its own free-space change (6000 and 1000), not a running total'
    Assert ($locA.DeletedBytes -eq 6000 -and $locA.DeletedFiles -eq 3 -and $locB.DeletedBytes -eq 1000 -and $locB.DeletedFiles -eq 2) "Deleted bytes and files per location equal the manifests (A: $($locA.DeletedBytes) bytes/$($locA.DeletedFiles) files, B: $($locB.DeletedBytes)/$($locB.DeletedFiles))"
    Assert ($locA.EstimatedBytes -eq 7777 -and $locB.EstimatedBytes -eq 999) 'Estimated bytes are carried from the confirmation, never replaced by measured values'
    $runEnd=@($events|Where-Object Event -eq 'RunFinished')[0]
    Assert ($runEnd.DeletedBytes -eq 7000 -and $runEnd.EstimatedBytes -eq 8776 -and $runEnd.FreeSpaceChange -eq 7050) "Run totals keep estimate of accepted locations (8776), deleted (7000) and free-space change (7050) separate (got $($runEnd.EstimatedBytes)/$($runEnd.DeletedBytes)/$($runEnd.FreeSpaceChange))"
    Assert ($runEnd.Outcome -eq 'Partial') 'A run whose request included a refused folder reports Partial, not Completed'
    Assert (@($run.Rejected|Where-Object{$_.Requested -eq $userFolders.Ssh}).Count -eq 1 -and [IO.File]::Exists((Join-Path $userFolders.Ssh 'id_ed25519'))) 'A request that includes an unapproved folder is refused at action time, even without UI validation'
    # Cooperative stop at a safe boundary: the stop check says stop after exactly 3 deletions.
    $stopRoot=Join-Path $local 'npm-cache';for($i=0;$i -lt 8;$i++){New-FixtureFile (Join-Path $stopRoot "s$i.bin") 100}
    $script:fileChecks=0
    $stopAfterThree={param($Kind) if($Kind -ne 'file'){return $false};$script:fileChecks++;return ($script:fileChecks -gt 3)}
    $stopRun=Invoke-SafeCleanupRun -Targets @($stopRoot) -HistoryDirectory $history -RunId 'run-stop' -ShouldStop $stopAfterThree -GetStopReason {'Test stop'}
    Assert ($stopRun.Outcome -eq 'Cancelled' -and $stopRun.StopReason -eq 'Test stop' -and $stopRun.DeletedFiles -eq 3 -and (Get-ChildItem -LiteralPath $stopRoot -File).Count -eq 5) 'A stop request ends the run after exactly 3 deletions and leaves the other 5 files untouched'
    # An unexpected failure mid-location keeps the counts of what was already deleted.
    $failRoot=Join-Path $roaming 'Cursor\Cache';for($i=0;$i -lt 6;$i++){New-FixtureFile (Join-Path $failRoot "f$i.bin") 100}
    $script:fileChecks=0
    $failAfterTwo={param($Kind) if($Kind -ne 'file'){return $false};$script:fileChecks++;if($script:fileChecks -gt 2){throw 'Injected failure'};return $false}
    $failRun=Invoke-SafeCleanupRun -Targets @($failRoot) -HistoryDirectory $history -RunId 'run-fail' -ShouldStop $failAfterTwo
    $failLocation=@($failRun.Locations)[0]
    Assert ($failRun.Outcome -eq 'Failed' -and $failRun.Error -like '*Injected failure*' -and $failLocation.Outcome -eq 'Failed' -and $failLocation.DeletedFiles -eq 2 -and $failRun.DeletedFiles -eq 2) 'A failure records the 2 deletions that happened before it (no under-reporting)'
    # Review finding C1: the audit file is locked (antivirus, indexer) exactly when the location's finish record is
    # written. The run must still count the 4 deletions, and the restart report must not claim fewer.
    $lockedRoot=Join-Path $roaming 'Televzr Light\Cache';for($i=0;$i -lt 4;$i++){New-FixtureFile (Join-Path $lockedRoot "l$i.bin") 250}
    $lockHistory=Join-Path $root 'LockHistory';$script:freeCalls=0;$script:auditLock=$null
    $lockOnFinish={param($p) $script:freeCalls++
        if($script:freeCalls -eq 3){$script:auditLock=[IO.File]::Open((Join-Path $lockHistory 'Cleanup-Audit.jsonl'),[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::None)}
        if($script:freeCalls -eq 4 -and $script:auditLock){$script:auditLock.Dispose();$script:auditLock=$null}
        return [int64]1000}
    $lockedRun=Invoke-SafeCleanupRun -Targets @($lockedRoot) -HistoryDirectory $lockHistory -RunId 'locked-audit' -GetFreeSpace $lockOnFinish
    if($script:auditLock){$script:auditLock.Dispose()}
    $lockedFinish=@(Read-SafeCleanupAudit $lockHistory|Where-Object{$_.RunId -eq 'locked-audit' -and $_.Event -eq 'RunFinished'})[0]
    Assert ($lockedRun.Outcome -eq 'Failed' -and $lockedFinish.DeletedFiles -eq 4 -and $lockedFinish.DeletedBytes -eq 1000) 'A failed finish-record write still leaves run totals of 4 deleted files (1000 bytes)'
    $lockedSummary=@(Get-SafeCleanupRunSummaries $lockHistory|Where-Object RunId -eq 'locked-audit')[0]
    $lockedReport=Get-SafeCleanupRunReport $lockedSummary
    Assert ($lockedReport -like '*Known: 4 file(s) deleted*' -and $lockedReport -like "*Unknown: no detailed result was recorded for $lockedRoot*") 'The report uses the run totals and labels the location without a recorded result'
    # Review finding C5 at run level: stop while listing gives a cancelled location with an unknown remaining size.
    $listingRun=Invoke-SafeCleanupRun -Targets @($asana) -HistoryDirectory $history -RunId 'run-listing-stop' -ShouldStop {param($Kind) $Kind -eq 'listing'} -GetStopReason {'Test stop while listing'}
    $listingLocation=@($listingRun.Locations)[0]
    Assert ($listingRun.Outcome -eq 'Cancelled' -and $listingLocation.DeletedFiles -eq 0 -and $null -eq $listingLocation.RemainingBytes) 'A run stopped while listing deletes nothing and does not re-measure (remaining size unknown)'
    # Review finding C3 (same thread is re-entrant; other callers are tested in Test-SafeCleanupWorker): a RunId that
    # already exists in the audit is never reused, so a new run cannot be hidden behind an earlier report.
    $reuse=Invoke-SafeCleanupRun -Targets @($asana) -HistoryDirectory $history -RunId 'run-order' -ShouldStop {param($Kind) $Kind -eq 'listing'}
    Assert ($reuse.RunId -ne 'run-order') 'An existing RunId is replaced with a fresh one'

    # === 7. Audit format and interrupted-run reporting ===
    $lines=@([IO.File]::ReadAllLines((Join-Path $history 'Cleanup-Audit.jsonl'))|Where-Object{$_})
    Assert (@($lines|Where-Object{$_ -notmatch '^\{.*\}$'}).Count -eq 0 -and @($lines|ForEach-Object{($_|ConvertFrom-Json).RunId}).Count -eq $lines.Count) 'Every audit line is one complete JSON object with a RunId'
    $crashHistory=Join-Path $root 'CrashHistory'
    Write-SafeCleanupAudit $crashHistory ([pscustomobject]@{Event='RunStarted';RunId='crashed';Locations=@($logsA,$logsB)})
    Write-SafeCleanupAudit $crashHistory ([pscustomobject]@{Event='LocationStarted';RunId='crashed';Seq=1;Path=$logsA})
    Write-SafeCleanupAudit $crashHistory ([pscustomobject]@{Event='LocationFinished';RunId='crashed';Seq=1;Path=$logsA;DeletedBytes=[int64]6000;DeletedFiles=3})
    Write-SafeCleanupAudit $crashHistory ([pscustomobject]@{Event='LocationStarted';RunId='crashed';Seq=2;Path=$logsB})
    $unreported=@(Get-UnreportedSafeCleanupRuns $crashHistory)
    Assert ($unreported.Count -eq 1 -and -not $unreported[0].Finished -and @($unreported[0].OpenLocations).Count -eq 1) 'A run with no finish record is detected as interrupted with one open location'
    $report=Get-SafeCleanupRunReport $unreported[0]
    Assert ($report -like '*3 file(s) deleted*' -and $report -like "*Unknown: how much of $logsB*" -and $report -like '*Nothing resumes automatically*') 'The report states known totals, labels the open location as unknown and says nothing resumes'
    Complete-SafeCleanupRunReport $crashHistory $unreported[0] 'Test'
    Assert (@(Get-UnreportedSafeCleanupRuns $crashHistory).Count -eq 0 -and @(Read-SafeCleanupAudit $crashHistory|Where-Object Event -eq 'RunInterrupted').Count -eq 1) 'The interrupted run is recorded once and not reported again'
}finally{
    if($lock){$lock.Dispose()}
    if($denyRule -and $deniedDir -and [IO.Directory]::Exists($deniedDir)){try{$acl=[IO.Directory]::GetAccessControl($deniedDir);[void]$acl.RemoveAccessRule($denyRule);[IO.Directory]::SetAccessControl($deniedDir,$acl)}catch{}}
    $env:LOCALAPPDATA=$originalLocal;$env:APPDATA=$originalRoaming
    $readOnly=Join-Path $root 'Local\Temp\ro\readonly.tmp';if([IO.File]::Exists($readOnly)){[IO.File]::SetAttributes($readOnly,[IO.FileAttributes]::Normal)}
}
if($env:LOCALAPPDATA -ne $originalLocal -or $env:APPDATA -ne $originalRoaming){throw 'FAILED: environment variables were not restored'};$script:checks++

foreach($line in $script:skipped){Write-Output "SKIPPED: $line"}
foreach($line in $script:notes){Write-Output $line}
foreach($line in $script:deviations){Write-Output $line}
Write-Output "$script:checks safe-cleanup characterization checks passed; $($script:skipped.Count) skipped; $($script:deviations.Count) known deviation(s). Fixture: $root"
