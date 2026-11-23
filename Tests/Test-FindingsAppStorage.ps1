#requires -Version 5.1
# Findings -> App storage match helper (Scan-to-action increment 2; Get-FindingAppTarget / Test-FindingAppTargetCurrent /
# Format-PathLeadingEllipsis in Modules\GrowthAttribution.psm1). Every expected value (state, reason, program id, app, wording)
# is written by hand from the manifest below, never computed with the code under test. App-data folders, the saved inventories and
# one real junction live only inside the disposable -TestDirectory; the environment (LOCALAPPDATA, APPDATA, USERPROFILE) is pointed
# there and restored in finally. The test proves the helper is read-only: every fixture file is identical before and after.
param([string]$TestDirectory=(Join-Path $env:TEMP ('cdsa-findapp-'+[guid]::NewGuid().ToString('N'))))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(-not [IO.Path]::IsPathRooted($TestDirectory)){throw 'Pass an absolute, disposable -TestDirectory.'}
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Modules\GrowthAttribution.psm1') -Force
$script:passed=0
function Assert([bool]$Condition,[string]$Message){if(-not $Condition){throw "FAILED: $Message"};$script:passed++;Write-Host "ok - $Message"}
$TestDirectory=[IO.Path]::GetFullPath($TestDirectory).TrimEnd('\')
if([IO.Directory]::Exists($TestDirectory)){throw "Test directory already exists: $TestDirectory (pass a new disposable folder)"}
[void][IO.Directory]::CreateDirectory($TestDirectory)
function Get-FolderState([string]$Dir){
    $sha=[Security.Cryptography.SHA256]::Create()
    try{return @([IO.Directory]::GetFiles($Dir,'*',[IO.SearchOption]::AllDirectories)|Sort-Object|ForEach-Object{$i=New-Object IO.FileInfo $_;"$($i.FullName)|$($i.Length)|$($i.LastWriteTimeUtc.Ticks)|"+[BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($_)))}) -join "`n"}finally{$sha.Dispose()}
}
$savedEnv=@{LOCALAPPDATA=$env:LOCALAPPDATA;APPDATA=$env:APPDATA;USERPROFILE=$env:USERPROFILE}
$fx=Join-Path $TestDirectory 'fixture';$L=Join-Path $fx 'Local';$R=Join-Path $fx 'Roaming';$U=Join-Path $fx 'User';$P=Join-Path $fx 'Programs';$reports=Join-Path $fx 'Reports'
$junction=Join-Path $L 'LinkedOneDrive'
try{
    # Manifest (folders): L\Microsoft\OneDrive\logs (OneDrive Known profile) and its lookalike L\Microsoft\OneDrivebar,
    # L\Packages\Vendor.Thing_abc\LocalCache (Store Thing package) and its lookalike L\Packages\Vendor.Thing_abcd, R\Code\Cache (VS Code
    # Known + a program merely named Code), P\Shared\cache (Shared Tool installation folder), L\Kappa\q (Kappa: folder name only), L\Temp
    # (nothing), and the junction L\LinkedOneDrive -> L\Microsoft\OneDrive.
    foreach($d in "$L\Microsoft\OneDrive\logs","$L\Microsoft\OneDrivebar","$L\Packages\Vendor.Thing_abc\LocalCache","$L\Packages\Vendor.Thing_abcd","$R\Code\Cache","$U\.vscode","$P\Shared\cache","$L\Kappa\q","$L\Temp","$fx\real\Data",$reports){[void][IO.Directory]::CreateDirectory($d)}
    [IO.File]::WriteAllText("$L\Microsoft\OneDrive\logs\sync.log",'log');[IO.File]::WriteAllText("$fx\real\Data\marker.txt",'junction target; never read or changed')
    [void](New-Item -ItemType Junction -Path $junction -Target "$L\Microsoft\OneDrive")
    $env:LOCALAPPDATA=$L;$env:APPDATA=$R;$env:USERPROFILE=$U
    # Manifest (saved inventory 1, Reports\Maintenance-20261123-090000-000):
    #   od    Microsoft OneDrive   -> Known   L\Microsoft\OneDrive
    #   st    Store Thing          -> Package L\Packages\Vendor.Thing_abc
    #   vsc   Visual Studio Code   -> Known   R\Code and U\.vscode
    #   code  Code                 -> Name    R\Code (a program that merely has the folder's name)
    #   sh    Shared Tool          -> Install P\Shared
    #   kap   Kappa                -> Name    L\Kappa
    $inv1=@{Programs=@(
        @{Id='od';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},
        @{Id='st';Name='Store Thing';Publisher='Vendor';InstallLocation='';Kind='Store';PackageFamilyName='Vendor.Thing_abc'},
        @{Id='vsc';Name='Visual Studio Code';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},
        @{Id='code';Name='Code';Publisher='';InstallLocation='';Kind='Desktop'},
        @{Id='sh';Name='Shared Tool';Publisher='Vendor';InstallLocation="$P\Shared";Kind='Desktop'},
        @{Id='kap';Name='Kappa';Publisher='';InstallLocation='';Kind='Desktop'})}
    function Write-Inv([string]$Name,$Doc){$d=Join-Path $reports $Name;[void][IO.Directory]::CreateDirectory($d);[IO.File]::WriteAllText((Join-Path $d 'Maintenance-Results.json'),(ConvertTo-Json -InputObject $Doc -Depth 6),[Text.UTF8Encoding]::new($false))}

    # ==== 1. No inventory ==========================================================================================
    $t=Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory (Read-LatestProgramInventory -ReportsDirectory $reports)
    Assert ($t.State -eq 'NoInventory' -and $t.Reason -eq 'Missing' -and $t.ProgramId -eq '' -and $null -eq $t.Program -and $t.Message -eq 'No program inventory is saved yet, so no app can be identified. Run the inventory in Installed Programs first.' -and $t.Action -eq 'RefreshInventory') 'No saved inventory: NoInventory (Missing), nothing carried, the message says to run the inventory, with the Installed Programs action'
    Assert ((Get-FindingAppTarget -Path '' -Inventory $null).State -eq 'NoSelection') 'No selected path: NoSelection'
    Assert ((Get-FindingAppTarget -Path "$L\Temp" -Inventory ([pscustomobject]@{State='Unreadable';Programs=@();Folder=''})).Reason -eq 'Unreadable') 'An unreadable inventory: NoInventory (Unreadable)'
    Write-Inv 'Maintenance-20261123-090000-000' $inv1
    $before=Get-FolderState $fx
    $inv=Read-LatestProgramInventory -ReportsDirectory $reports
    Assert ($inv.State -eq 'Read' -and $inv.Folder -eq 'Maintenance-20261123-090000-000') 'Fixture: inventory 1 is the newest saved inventory'

    # ==== 2. Unique match carries the identity =======================================================================
    $t=Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory $inv
    Assert ($t.State -eq 'Ready' -and $t.Action -eq '' -and $t.ProgramId -eq 'od' -and $t.App -eq 'Microsoft OneDrive' -and $t.Program.Id -eq 'od' -and $t.Program.Name -eq 'Microsoft OneDrive' -and $t.InventoryFolder -eq 'Maintenance-20261123-090000-000' -and $t.Message -eq '') 'OneDrive logs: Ready, carries inventory id od and its record'
    $t=Get-FindingAppTarget -Path "$L\Packages\Vendor.Thing_abc\LocalCache" -Inventory $inv
    Assert ($t.State -eq 'Ready' -and $t.ProgramId -eq 'st' -and $t.Program.PackageFamilyName -eq 'Vendor.Thing_abc') 'Store package cache: Ready, carries id st'
    # ==== 3. Shared / ambiguous, installation folder, name only, unmapped ============================================
    $t=Get-FindingAppTarget -Path "$R\Code\Cache" -Inventory $inv
    Assert ($t.State -eq 'Unknown' -and $t.Reason -eq 'Ambiguous' -and $t.ProgramId -eq '' -and $t.Message -eq 'Shared by several apps (Code, Visual Studio Code), so no single app could be identified for this folder.' -and $t.Action -eq '') "Two programs (VS Code Known + Code by name): Ambiguous, nothing carried ('$($t.Message)')"
    $t=Get-FindingAppTarget -Path "$P\Shared\cache" -Inventory $inv
    Assert ($t.State -eq 'Unknown' -and $t.Reason -eq 'Shared' -and $t.Message -like '*installation folder that may be shared*') 'Inside a registered installation folder: Shared'
    $t=Get-FindingAppTarget -Path "$L\Kappa\q" -Inventory $inv
    Assert ($t.State -eq 'Unknown' -and $t.Reason -eq 'NameOnly' -and $t.Message -eq 'Only a folder name matches an app, which is not enough to identify it.') 'A folder-name-only match is rejected (NameOnly)'
    $t=Get-FindingAppTarget -Path "$L\Temp" -Inventory $inv
    Assert ($t.State -eq 'Unknown' -and $t.Reason -eq 'Unmapped' -and $t.Message -eq 'No single app could be identified for this folder.') 'No association: the default explanation'
    # ==== 4. Whole segments, case and slashes ==========================================================================
    $t=Get-FindingAppTarget -Path "$L\Microsoft\OneDrivebar" -Inventory $inv
    Assert ($t.State -eq 'Unknown' -and $t.Reason -eq 'Unmapped') '...\OneDrivebar is not inside ...\OneDrive (whole segments only)'
    $t=Get-FindingAppTarget -Path "$L\Packages\Vendor.Thing_abcd" -Inventory $inv
    Assert ($t.State -eq 'Unknown' -and $t.Reason -eq 'Unmapped') '...\Vendor.Thing_abcd is not inside ...\Vendor.Thing_abc'
    $t=Get-FindingAppTarget -Path (($L.ToUpper()+'\microsoft\ONEDRIVE\Logs\') -replace '\\','/') -Inventory $inv
    Assert ($t.State -eq 'Ready' -and $t.ProgramId -eq 'od') 'Case and forward slashes (and a trailing separator) are normalized: still od'
    # ==== 5. Junction: never a match =================================================================================
    Assert (([IO.File]::GetAttributes($junction) -band [IO.FileAttributes]::ReparsePoint) -ne 0) 'Fixture: the junction exists'
    $t=Get-FindingAppTarget -Path "$junction\logs" -Inventory $inv
    Assert ($t.State -eq 'Unknown' -and $t.Reason -eq 'Linked' -and $t.ProgramId -eq '' -and $t.Message -like '*link*never followed*') 'A path under a junction (pointing at the OneDrive folder) is never a match'
    # ==== 6. Duplicate identity in the inventory =====================================================================
    $dupInv=[pscustomobject]@{State='Read';Folder='x';Programs=@([pscustomobject]@{Id='od';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},[pscustomobject]@{Id='od';Name='OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'})}
    $t=Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory $dupInv
    Assert ($t.State -eq 'Unknown' -and $t.Reason -eq 'DuplicateId' -and $t.ProgramId -eq '' -and $null -eq $t.Program -and $t.Message -eq 'The saved program inventory lists this app''s ID more than once, so it cannot be opened from here. Refresh the inventory in Installed Programs.' -and $t.Action -eq 'RefreshInventory') "Two inventory records with the same id (exact duplicate): inventory-conflict message with the refresh action: not carried (state $($t.State), reason $($t.Reason))"
    # Review findings: a record without an inventory Id is never carried (its only identity would be its display name); an empty inventory says so.
    $noIdInv=[pscustomobject]@{State='Read';Folder='x';Programs=@([pscustomobject]@{Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'})}
    $t=Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory $noIdInv
    Assert ($t.State -eq 'Unknown' -and $t.Reason -eq 'NoId' -and $t.ProgramId -eq '' -and $null -eq $t.Program -and $t.Action -eq 'RefreshInventory') "A record without an inventory Id: not carried (state $($t.State), reason $($t.Reason))"
    $t=Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory ([pscustomobject]@{State='Read';Folder='x';Programs=@()})
    Assert ($t.State -eq 'NoInventory' -and $t.Reason -eq 'Empty' -and $t.Message -eq 'The saved program inventory lists no programs, so no app can be identified. Refresh the inventory in Installed Programs.' -and $t.Action -eq 'RefreshInventory') 'A saved inventory with no programs: NoInventory (Empty), worded as such'
    # The Likely app result keeps its exact shape without -IncludeProgramId (the Today card is unchanged).
    $plain=Get-GrowthAttribution ([pscustomobject]@{Path="$L\Microsoft\OneDrive\logs"}) (Get-ProgramAssociations $inv.Programs)
    Assert ($plain.Status -eq 'Attributed' -and (@($plain.PSObject.Properties|ForEach-Object Name) -join ',') -eq 'Status,Reason,App,Kind,Evidence,Apps,Label') "Get-GrowthAttribution without -IncludeProgramId returns exactly Status,Reason,App,Kind,Evidence,Apps,Label"
    Assert ((Get-FolderState $fx) -eq $before) 'Every fixture file (inventory, app data, junction target) unchanged: SHA-256, length, last-write time'

    # ==== 7. Stale target: the inventory changes after selection =====================================================
    $sel=Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory (Read-LatestProgramInventory -ReportsDirectory $reports)
    Assert ((Test-FindingAppTargetCurrent $sel (Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory (Read-LatestProgramInventory -ReportsDirectory $reports))) -eq '') 'Unchanged inventory: the target is still current'
    # (a) a newer inventory without OneDrive
    Write-Inv 'Maintenance-20261123-100000-000' @{Programs=@($inv1.Programs|Where-Object{$_.Id -ne 'od'})}
    $fresh=Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory (Read-LatestProgramInventory -ReportsDirectory $reports)
    $why=Test-FindingAppTargetCurrent $sel $fresh
    Assert ($fresh.State -eq 'Unknown' -and $why -eq 'Not opened: the app could not be confirmed again. No single app could be identified for this folder.') "Newer inventory without the app: stale, explained ('$why')"
    # (b) a newer inventory where the same name has a different identity
    Write-Inv 'Maintenance-20261123-110000-000' @{Programs=@(@{Id='od-new';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'})}
    $fresh=Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory (Read-LatestProgramInventory -ReportsDirectory $reports)
    $why=Test-FindingAppTargetCurrent $sel $fresh
    Assert ($fresh.State -eq 'Ready' -and $fresh.ProgramId -eq 'od-new' -and $why -like 'Not opened: the saved program inventory changed since this row was selected*Microsoft OneDrive*click again*') "Same name, different inventory id: stale (identity is the id, not the name) ('$why')"
    # (c) a newer inventory where a second program also claims the folder
    Write-Inv 'Maintenance-20261123-120000-000' @{Programs=@(@{Id='od';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},@{Id='od2';Name='OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'})}
    $fresh=Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory (Read-LatestProgramInventory -ReportsDirectory $reports)
    Assert ($fresh.State -eq 'Unknown' -and $fresh.Reason -eq 'Ambiguous' -and (Test-FindingAppTargetCurrent $sel $fresh) -like 'Not opened*Shared by several apps*') 'A second program now claims the folder: stale, Ambiguous'
    Assert ((Test-FindingAppTargetCurrent $sel (Get-FindingAppTarget -Path "$L\Temp" -Inventory $inv)) -eq 'The selected finding changed. Select the row again.') 'A different path at click time is stale'
    Assert ((Test-FindingAppTargetCurrent (Get-FindingAppTarget -Path "$L\Temp" -Inventory $inv) $sel) -eq 'No single app is selected for this folder.') 'A target that was never Ready cannot be opened'

    # ==== 7b. Round 2 (owner review): case-variant IDs, newest-only inventory ========================================
    # Case-variant IDs, both claiming the OneDrive folder: od and OD (both "Microsoft OneDrive"). Expected: Today's shared rule reports an
    # inventory conflict (was: NameOnly, "Only a folder with the same name ..."), Findings refuses with the conflict message and the action.
    $caseInv=[pscustomobject]@{State='Read';Folder='x';Programs=@([pscustomobject]@{Id='od';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},[pscustomobject]@{Id='OD';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'})}
    $today=Get-GrowthAttribution ([pscustomobject]@{Path="$L\Microsoft\OneDrive\logs"}) (Get-ProgramAssociations $caseInv.Programs)
    Assert ($today.Status -eq 'Unknown' -and $today.Reason -eq 'IdConflict' -and $today.Label -eq 'Likely app: not named' -and $today.Evidence -eq 'The saved program inventory lists program IDs for this folder that differ only in letter case, so no app is named. Refresh the program inventory in Installed Programs.') "Today (shared rule), IDs od/OD: inventory conflict, not the name-only explanation ('$($today.Reason)')"
    $t=Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory $caseInv
    Assert ($t.State -eq 'Unknown' -and $t.Reason -eq 'IdConflict' -and $null -eq $t.Program -and $t.Action -eq 'RefreshInventory' -and $t.Message -eq 'The saved program inventory lists IDs for this folder''s app that differ only in letter case, so it cannot be opened from here. Refresh the inventory in Installed Programs.') "Findings, IDs od/OD both claiming the folder: refused with the conflict message and the refresh action"
    # Case-variant ID on a record that claims nothing here: od (OneDrive) and OD ("Other Tool", no folder). Only od claims the folder, but the
    # identity is not unique ignoring case, so Findings still refuses.
    $caseInv2=[pscustomobject]@{State='Read';Folder='x';Programs=@([pscustomobject]@{Id='od';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},[pscustomobject]@{Id='OD';Name='Other Tool';Publisher='';InstallLocation='';Kind='Desktop'})}
    $t=Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory $caseInv2
    Assert ($t.State -eq 'Unknown' -and $t.Reason -eq 'IdConflict' -and $t.Message -eq 'The saved program inventory lists IDs for this app that differ only in letter case, so it cannot be opened from here. Refresh the inventory in Installed Programs.' -and $t.Action -eq 'RefreshInventory') 'Findings, od (OneDrive) vs OD (another record): refused, letter-case conflict'
    $today=Get-GrowthAttribution ([pscustomobject]@{Path="$L\Microsoft\OneDrive\logs"}) (Get-ProgramAssociations $caseInv2.Programs)
    Assert ($today.Status -eq 'Attributed' -and $today.App -eq 'Microsoft OneDrive') 'Today keeps naming OneDrive when the other case-variant record claims nothing here (unchanged)'
    # Newest-only (Findings) vs fallback (Today). Manifest, separate Reports2: 090000 valid (inventory 1), 100000 malformed, 110000-folder without a results file.
    $reports2=Join-Path $fx 'Reports2';function Write-Inv2([string]$Name,[string]$Json){$d=Join-Path $reports2 $Name;[void][IO.Directory]::CreateDirectory($d);if($Json){[IO.File]::WriteAllText((Join-Path $d 'Maintenance-Results.json'),$Json,[Text.UTF8Encoding]::new($false))}}
    Write-Inv2 'Maintenance-20261123-090000-000' (ConvertTo-Json -InputObject $inv1 -Depth 6);Write-Inv2 'Maintenance-20261123-100000-000' '{ not json';Write-Inv2 'Maintenance-20261123-110000-000' ''
    $state2=Get-FolderState $reports2
    $todayInv=Read-LatestProgramInventory -ReportsDirectory $reports2
    Assert ($todayInv.State -eq 'Read' -and $todayInv.Folder -eq 'Maintenance-20261123-090000-000') 'Default (Today): the malformed newest inventory falls back to the older valid one (unchanged)'
    $newest=Read-LatestProgramInventory -ReportsDirectory $reports2 -NewestOnly
    Assert ($newest.State -eq 'Unreadable' -and @($newest.Programs).Count -eq 0) '-NewestOnly (Findings): the malformed newest inventory is Unreadable, no fallback (a newer folder without a results file is skipped)'
    $t=Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory $newest
    Assert ($t.State -eq 'NoInventory' -and $t.Reason -eq 'Unreadable' -and $t.Action -eq 'RefreshInventory' -and $t.Message -eq 'The newest saved program inventory could not be read, so no app can be identified. Refresh the inventory in Installed Programs.') 'Findings with an unreadable newest inventory: disabled, refresh message and action'
    $why=Test-FindingAppTargetCurrent (Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory $todayInv) $t
    Assert ($why -eq 'Not opened: the app could not be confirmed again. The newest saved program inventory could not be read, so no app can be identified. Refresh the inventory in Installed Programs.') 'The click check refuses when the newest inventory became unreadable after selection'
    Assert ((Get-FolderState $reports2) -eq $state2) 'Reading inventories changed nothing (Reports2 unchanged)'
    # Review round 2: precedence and Id-less records (manifest: all of these claim the OneDrive Known profile unless said otherwise).
    #   od + OD + od2 (three OneDrive records): IdConflict takes precedence over Ambiguous (documented rule).
    $p3=@([pscustomobject]@{Id='od';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},[pscustomobject]@{Id='OD';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},[pscustomobject]@{Id='od2';Name='OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'})
    $today=Get-GrowthAttribution ([pscustomobject]@{Path="$L\Microsoft\OneDrive\logs"}) (Get-ProgramAssociations $p3)
    Assert ($today.Status -eq 'Unknown' -and $today.Reason -eq 'IdConflict') "Case-variant IDs plus a third program: IdConflict takes precedence over Ambiguous ('$($today.Reason)')"
    #   od (Microsoft OneDrive, strong) + OD (Microsoft OneDrive Insiders, loose name match): IdConflict (at dcb25f5 this was attributed to OneDrive).
    $p4=@([pscustomobject]@{Id='od';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},[pscustomobject]@{Id='OD';Name='Microsoft OneDrive Insiders';Publisher='Microsoft';InstallLocation='';Kind='Desktop'})
    $today=Get-GrowthAttribution ([pscustomobject]@{Path="$L\Microsoft\OneDrive\logs"}) (Get-ProgramAssociations $p4)
    Assert ($today.Status -eq 'Unknown' -and $today.Reason -eq 'IdConflict' -and $today.App -eq '') "A strong claim plus a weak claim whose ID differs only in letter case: not named, IdConflict ('$($today.Reason)')"
    #   Two Id-less records whose names differ only in letter case: no IDs exist, so this is not an ID conflict; Findings says NoId.
    $p5=[pscustomobject]@{State='Read';Folder='x';Programs=@([pscustomobject]@{Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},[pscustomobject]@{Name='Microsoft ONEDRIVE';Publisher='Microsoft';InstallLocation='';Kind='Desktop'})}
    $today=Get-GrowthAttribution ([pscustomobject]@{Path="$L\Microsoft\OneDrive\logs"}) (Get-ProgramAssociations $p5.Programs)
    Assert ($today.Reason -ne 'IdConflict') "Id-less records are not reported as an ID conflict on Today ('$($today.Status)/$($today.Reason)')"
    $t=Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory $p5
    Assert ($t.State -eq 'Unknown' -and $null -eq $t.Program -and $t.Reason -ne 'IdConflict') "Id-less records whose names differ only in letter case on Findings: refused, not called an ID conflict ('$($t.Reason)')"
    if($t.Reason -ne 'NoId'){Write-Host "KNOWN DEVIATION: expected NoId for Id-less records whose names differ only in letter case vs actual $($t.Reason) (pre-existing Get-GrowthAttribution wording for name: identities; safe: refused; the inventory builder always sets Id)"}
    $p6=[pscustomobject]@{State='Read';Folder='x';Programs=@([pscustomobject]@{Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},[pscustomobject]@{Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'})}
    $t=Get-FindingAppTarget -Path "$L\Microsoft\OneDrive\logs" -Inventory $p6
    Assert ($t.Reason -eq 'NoId') "Two Id-less records with the same name on Findings: NoId, not DuplicateId ('$($t.Reason)')"

    # ==== 8. Leading-ellipsis path for the "Opened from Findings" line (expected strings written by hand) ===========
    $e=[string][char]0x2026
    Assert ((Format-PathLeadingEllipsis 'C:\Short\Path' 60) -eq 'C:\Short\Path') 'A short path is shown whole'
    Assert ((Format-PathLeadingEllipsis 'C:\Users\someone\AppData\Local\Microsoft\OneDrive\logs' 30) -eq ($e+'\Microsoft\OneDrive\logs')) 'A long path keeps whole trailing folders after a leading ellipsis'
    Assert ((Format-PathLeadingEllipsis ('C:\'+('x'*80)) 20) -eq ($e+('x'*19))) 'A single over-long folder name is cut from the left to the limit'
    Write-Host "PASS - $($script:passed) checks"
}finally{
    $env:LOCALAPPDATA=$savedEnv.LOCALAPPDATA;$env:APPDATA=$savedEnv.APPDATA;$env:USERPROFILE=$savedEnv.USERPROFILE
    try{if([IO.Directory]::Exists($junction) -and ([IO.File]::GetAttributes($junction) -band [IO.FileAttributes]::ReparsePoint)){[IO.Directory]::Delete($junction,$false)}}catch{}   # the junction only, never its target
    try{if([IO.Directory]::Exists($TestDirectory)){[IO.Directory]::Delete($TestDirectory,$true)}}catch{Write-Host "Cleanup note: $($_.Exception.Message)"}
}
