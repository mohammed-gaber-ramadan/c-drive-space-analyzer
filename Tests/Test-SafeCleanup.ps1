#requires -Version 5.1
# Characterization tests for Safe Cleanup (roadmap 1.6 increment 1). Production code is read, never changed.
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
    Remove-Module ProgramMaintenance,CleanupPolicy,HistoryRetention -ErrorAction SilentlyContinue
    . (Join-Path $app 'C-Drive-Space-Analyzer.ps1') -LibraryMode
    Set-StrictMode -Version Latest
    function Invoke-GuardedClear([string]$Path){if(-not(Test-InsideFixture $Path)){throw "Refusing to clean outside the fixture: $Path"};return Clear-KnownSafeFolder $Path}

    # Shadow the per-file link check so a test can swap a folder for a junction between enumeration and deletion
    # (time-of-check vs time-of-use). It always delegates to the real module function.
    # Delegation runs inside the module's own scope; '& <FunctionInfo>' would resolve the name again and recurse into this shadow.
    $script:maintenanceModule=Get-Module ProgramMaintenance
    $script:swapAction=$null
    function Test-NoReparseAncestor([string]$Path){if($script:swapAction){$action=$script:swapAction;$script:swapAction=$null;& $action};return (& $script:maintenanceModule {param($p) Test-NoReparseAncestor $p} $Path)}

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
    if($symlinkCreated){
        Assert ([IO.File]::Exists((Join-Path $temp 'filelink.tmp'))) 'SAFETY: file symlink inside the root is left in place'
        # The spec says links are skipped but not whether a skipped link counts as a failure.
        $script:notes.Add("CHARACTERIZATION: Failed = $($result.Failed) with $expectedFailed manifest failures; a skipped file symlink is counted as a failure, skipped junctions are not.")
        Assert ([int]$result.Failed -in @($expectedFailed,($expectedFailed+1))) "Failed covers the manifest failures ($expectedFailed), with the skipped symlink characterized separately"
    }else{
        Assert ([int]$result.Failed -eq $expectedFailed) "Failed equals the manifest count of kept-failed entries ($expectedFailed)"
    }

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
        if([int]$pipResult.Failed -ne 1){Add-Deviation 'A subfolder that cannot be listed is skipped silently; its file is neither deleted nor counted in Failed, although the spec says inaccessible files are reported' 'Failed = 1 (reported)' "Failed = $($pipResult.Failed)"}
        Assert ([int]$pipResult.Failed -eq 0) 'Current behaviour recorded: inaccessible folder is not counted in Failed (known deviation; update when reporting is added)'
    }

    # 4c. Time-of-use revalidation: after enumeration, a folder is swapped for a junction that holds a same-named file.
    New-FixtureFile (Join-Path $slackCache 'swap\payload.bin') 640
    $sentinel2Before=Get-TreeInventory $sentinel2
    $script:swapAction={[IO.Directory]::Move((Join-Path $slackCache 'swap'),(Join-Path $slackCache 'swap-moved'));[void](New-Item -ItemType Junction -Path (Join-Path $slackCache 'swap') -Value $sentinel2)}.GetNewClosure()
    $swapResult=Invoke-GuardedClear $slackCache
    Assert ($null -eq $script:swapAction) 'The swap ran during cleanup (between enumeration and deletion)'
    Assert ((Get-TreeInventory $sentinel2) -eq $sentinel2Before) 'SAFETY: a folder swapped for a junction mid-cleanup is not followed (action-time revalidation)'
    Assert ([int]$swapResult.Failed -eq 1 -and [int64]$swapResult.RemovedBytes -eq 0) 'The file behind the swapped junction is refused and reported'

    # Everything outside the cleaned roots is byte-identical (credentials, cookies, documents, link targets, outside file).
    $outsideAfter=Get-TreeInventory $root $cleanedRoots
    if($outsideAfter -ne $outsideBefore){Compare-Object ($outsideBefore -split "`n") ($outsideAfter -split "`n")|ForEach-Object{Write-Output "DIFF $($_.SideIndicator) $($_.InputObject)"}}
    Assert ($outsideAfter -eq $outsideBefore) 'SAFETY: nothing outside the cleaned roots changed'

    # === 5. Selection de-duplication (function lives in the UI script; loaded via the parser, not run as a script) ===
    $tokens=$null;$parseErrors=$null
    $uiAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $app 'C-Drive-Space-Analyzer-UI.ps1'),[ref]$tokens,[ref]$parseErrors)
    $dedupe=$uiAst.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-DeduplicatedCleanupItems'},$true)
    Assert ($null -ne $dedupe) 'Get-DeduplicatedCleanupItems found in the UI script'
    . ([scriptblock]::Create($dedupe.Extent.Text))
    $chosen=@(Get-DeduplicatedCleanupItems @([pscustomobject]@{Path=$userFolders.Documents},[pscustomobject]@{Path=$temp},[pscustomobject]@{Path=(Join-Path $temp 'sub')},[pscustomobject]@{Path=$npm}))
    Assert ($chosen.Count -eq 2 -and @($chosen|Where-Object{$_.Path -eq $temp}).Count -eq 1 -and @($chosen|Where-Object{$_.Path -eq $npm}).Count -eq 1) 'Unapproved selections are dropped; approved roots kept once'
    # Genuinely nested approved roots: Local placed inside the approved Roaming\Code\Cache root.
    try{
        $env:LOCALAPPDATA=Join-Path $roaming 'Code\Cache\L'
        $outer=Join-Path $roaming 'Code\Cache';$inner=Join-Path $env:LOCALAPPDATA 'Temp'
        Assert ((Test-KnownSafeCleanupPath $outer) -and (Test-KnownSafeCleanupPath $inner)) 'Nested fixture: both outer and inner roots are approved'
        $nested=@(Get-DeduplicatedCleanupItems @([pscustomobject]@{Path=$inner},[pscustomobject]@{Path=$outer}))
        Assert ($nested.Count -eq 1 -and $nested[0].Path -eq $outer) 'An approved root nested inside another selected approved root is dropped (outer kept)'
    }finally{$env:LOCALAPPDATA=$local}
    $duplicates=@(Get-DeduplicatedCleanupItems @([pscustomobject]@{Path=$temp},[pscustomobject]@{Path=$temp.ToUpperInvariant()}))
    if($duplicates.Count -ne 1){Add-Deviation 'Same folder selected twice is returned twice by Get-DeduplicatedCleanupItems (prefix check needs a trailing backslash); the confirmation estimate would double-count. Not reachable from the current UI because scan rows are unique per path' 1 $duplicates.Count}
    Assert ($duplicates.Count -eq 2) 'Current behaviour recorded: duplicate selection returns 2 (known deviation; update when fixed)'

    # Validation normalizes a path, but the deletion step uses the raw string it was given.
    # Called directly: both spellings resolve only to the fixture Temp (LOCALAPPDATA points into the fixture here).
    foreach($variant in @(('"'+$temp+'"'),'%LOCALAPPDATA%\Temp')){
        $outcome='cleaned';try{[void](Clear-KnownSafeFolder $variant)}catch{$outcome=$_.Exception.Message}
        if($outcome -ne 'cleaned'){Add-Deviation "Approved spelling '$variant' passes validation but cleanup acts on the raw string (safe refusal)" 'cleaned via the normalized path' $outcome}
        Assert ($outcome -like '*no longer exists*') "Current behaviour recorded: '$variant' is refused at the deletion step"
    }

    # === 6. Batch orchestration (UI script; inspected statically because it needs a window) ===
    $batch=$uiAst.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-BatchCleanup'},$true)
    Assert ($null -ne $batch) 'Invoke-BatchCleanup found in the UI script'
    $batchText=$batch.Extent.Text
    $auditCalls=@($batch.FindAll({param($node) $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Write-CleanupAudit'},$true))
    $clearCalls=@($batch.FindAll({param($node) $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Clear-KnownSafeFolder'},$true))
    Assert ($auditCalls.Count -eq 1 -and $clearCalls.Count -eq 1) 'Batch cleanup has one clear call and one audit call per location'
    if($auditCalls[0].Extent.StartOffset -gt $clearCalls[0].Extent.StartOffset){Add-Deviation 'Safe Cleanup writes its audit only after deleting; a crash mid-clean leaves no record (SAFETY-MODEL/CLAUDE.md expect an audit before and after)' 'audit record before deletion' 'audit written after deletion only'}
    if($auditCalls[0].Extent.Text -match '\$freeBefore'){Add-Deviation 'Per-location audit ActualReclaimed is measured from free space before the whole batch, so from the 2nd location on it includes space freed by earlier locations' 'free-space change for that location only' 'cumulative since batch start'}
    Assert ($auditCalls[0].Extent.Text -match '\$freeBefore') 'Current behaviour recorded: per-location audit uses the batch-start free space (known deviation; update when fixed)'

    # === 7. Audit semantics: three distinct numbers stay distinct ===
    $history=Join-Path $root 'History'
    $before=[pscustomobject]@{Path=$temp;Files=10;Bytes=[int64]1000};$after=[pscustomobject]@{Path=$temp;Files=2;Bytes=[int64]300};$cleanResult=[pscustomobject]@{RemovedBytes=[int64]700;Failed=2}
    [void](Write-CleanupAudit $before $after ([int64]5000) ([int64]5600) $cleanResult -HistoryDirectory $history)
    $lines=@([IO.File]::ReadAllLines((Join-Path $history 'Cleanup-Audit.jsonl'))|Where-Object{$_})
    Assert ($lines.Count -eq 1) 'One audit record is one line'
    $record=$lines[0]|ConvertFrom-Json
    Assert ($record.SizeBefore -eq 1000 -and $record.FilesBefore -eq 10) 'Estimated bytes (SizeBefore) are the pre-cleanup preview'
    Assert ($record.DeletedBytes -eq 700 -and $record.Failures -eq 2) 'DeletedBytes are the bytes actually removed'
    Assert ($record.ActualReclaimed -eq 600 -and $record.DriveFreeBefore -eq 5000 -and $record.DriveFreeAfter -eq 5600) 'ActualReclaimed is the measured free-space change'
    Assert ($record.SizeAfter -eq 300 -and $record.FilesAfter -eq 2) 'Post-cleanup measurement is recorded separately'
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
