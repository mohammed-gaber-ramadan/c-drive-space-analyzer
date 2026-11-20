#requires -Version 5.1
# Likely app behind a growing location (Modules\GrowthAttribution.psm1). Every expected value below (which app, which kind, which
# reason, which evidence wording) is written by hand from the manifest in the comments, never computed with the code under test.
# Real junctions are created inside the disposable -TestDirectory only. The test proves the attribution is read-only: the History
# folder, the Reports folder and every fixture file (list, SHA-256, length, last-write time) are identical before and after, and
# the growth rows (folder, increase, sizes, times, order) are exactly what the growth model alone produces.
param([string]$TestDirectory=(Join-Path $env:TEMP ('cdsa-attrib-'+[guid]::NewGuid().ToString('N'))))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(-not [IO.Path]::IsPathRooted($TestDirectory)){throw 'Pass an absolute, disposable -TestDirectory.'}
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Modules\TopGrowers.psm1') -Force
Import-Module (Join-Path $root 'Modules\GrowthAttribution.psm1') -Force
$script:passed=0
function Assert([bool]$Condition,[string]$Message){if(-not $Condition){throw "FAILED: $Message"};$script:passed++;Write-Host "ok - $Message"}
$TestDirectory=[IO.Path]::GetFullPath($TestDirectory).TrimEnd('\')
if([IO.Directory]::Exists($TestDirectory)){throw "Test directory already exists: $TestDirectory (pass a new disposable folder)"}
[void][IO.Directory]::CreateDirectory($TestDirectory)
$GB=[int64]1073741824
function Get-FolderState([string]$Dir){
    if(-not [IO.Directory]::Exists($Dir)){return '<no folder>'}
    $sha=[Security.Cryptography.SHA256]::Create()
    try{return @([IO.Directory]::GetFiles($Dir,'*',[IO.SearchOption]::AllDirectories)|Sort-Object|ForEach-Object{$i=New-Object IO.FileInfo $_;"$($i.FullName)|$($i.Length)|$($i.LastWriteTimeUtc.Ticks)|"+[BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($_)))}) -join "`n"}finally{$sha.Dispose()}
}
function A([string]$Id,[string]$App,[string]$Root,[string]$Basis){[pscustomobject]@{ProgramId=$Id;App=$App;Root=$Root;Basis=$Basis}}
function Row([string]$Path){[pscustomobject]@{Rank=1;Name='x';Path=$Path;IncreaseBytes=1;PreviousBytes=1;CurrentBytes=2}}
$noLinks={param($p) $true}
$junction=$null;$junctionTarget=$null
$savedEnv=@{LOCALAPPDATA=$env:LOCALAPPDATA;APPDATA=$env:APPDATA;USERPROFILE=$env:USERPROFILE}
try{
    $fx=Join-Path $TestDirectory 'fixture';$L=Join-Path $fx 'Local';$P=Join-Path $fx 'Programs'
    foreach($d in 'Local\Alpha\logs','Local\Foo\cache','Local\Foobar','Programs\Shared\cache','real\Data','Reports','History'){[void][IO.Directory]::CreateDirectory((Join-Path $fx $d))}
    [IO.File]::WriteAllText((Join-Path $fx 'real\Data\marker.txt'),'target of the junction; must never be read or changed');[IO.File]::WriteAllText((Join-Path $fx 'Local\Alpha\logs\a.log'),'log')

    # ==== 1. Matching rules (pure; associations are the manifest) =====================================================
    # Manifest (association rows: program, basis, root):
    #   Alpha  Known    L\Alpha            Beta   Known    L\Foo              Gamma Install  P\Shared
    #   Delta  Known    L\Twin             Epsilon Package L\Twin             (two programs, same root)
    #   Zeta   Known    L\Outer            Eta    Known    L\Outer\Inner      (nested roots, two programs)
    #   Theta  Known    L\Mix              Iota   Name     L\Mix              (strong claim + another program's folder-name claim)
    #   Kappa  Name     L\Kappa            Lambda Known    L\Multi + Lambda Install L\Multi (one program, two rows)
    #   Mu     Known    L\Parent\App       (a PARENT of this root is not matched)
    $assoc=@((A 'p1' 'Alpha' "$L\Alpha" 'Known'),(A 'p2' 'Beta' "$L\Foo" 'Known'),(A 'p3' 'Gamma' "$P\Shared" 'Install'),(A 'p4' 'Delta' "$L\Twin" 'Known'),(A 'p5' 'Epsilon' "$L\Twin" 'Package'),
        (A 'p6' 'Zeta' "$L\Outer" 'Known'),(A 'p7' 'Eta' "$L\Outer\Inner" 'Known'),(A 'p8' 'Theta' "$L\Mix" 'Known'),(A 'p9' 'Iota' "$L\Mix" 'Name'),(A 'p10' 'Kappa' "$L\Kappa" 'Name'),
        (A 'p11' 'Lambda' "$L\Multi" 'Known'),(A 'p11' 'Lambda' "$L\Multi" 'Install'),(A 'p12' 'Mu' "$L\Parent\App" 'Known'))
    $rowBefore=ConvertTo-Json (Row "$L\Alpha\logs") -Compress
    $r=Get-GrowthAttribution (Row "$L\Alpha\logs") $assoc $noLinks
    Assert ($r.Status -eq 'Attributed' -and $r.App -eq 'Alpha' -and $r.Kind -eq 'Known' -and $r.Label -eq 'Likely app: Alpha') 'A location inside a Known root is attributed: Likely app: Alpha, kind Known'
    Assert ($r.Evidence -like "*inside $L\Alpha*Alpha's data location*known application profile*not proof*") "Evidence names the root, the app and the basis and says inferred/not proof: '$($r.Evidence)'"
    Assert ((ConvertTo-Json (Row "$L\Alpha\logs") -Compress) -eq $rowBefore) 'The growth row is not modified'
    $r=Get-GrowthAttribution (Row "$L\Alpha") $assoc $noLinks
    Assert ($r.Status -eq 'Attributed' -and $r.App -eq 'Alpha' -and $r.Evidence -like "This folder is listed as Alpha's data location*") "A location equal to the root: exact-match wording ('$($r.Evidence)')"
    $r=Get-GrowthAttribution (Row ($L.ToUpper()+'/alpha\LOGS\')) $assoc $noLinks
    Assert ($r.Status -eq 'Attributed' -and $r.App -eq 'Alpha') 'Case, forward slash and trailing backslash are normalized'
    $r=Get-GrowthAttribution (Row "$L\Foobar") $assoc $noLinks
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Unmapped' -and $r.App -eq '') '...\Foobar is NOT matched by the root ...\Foo (path-prefix lookalike): Unmapped'
    $r=Get-GrowthAttribution (Row "$L\Foo\cache") $assoc $noLinks
    Assert ($r.Status -eq 'Attributed' -and $r.App -eq 'Beta') '...\Foo\cache IS inside the root ...\Foo: Beta'
    $r=Get-GrowthAttribution (Row "$P\Shared\cache") $assoc $noLinks
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Shared' -and $r.App -eq '' -and $r.Label -eq 'Likely app: not named' -and $r.Evidence -like '*possibly shared*') 'Inside a registered installation folder (marked shared): Unknown, reason Shared'
    $r=Get-GrowthAttribution (Row "$L\Twin\data") $assoc $noLinks
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Ambiguous' -and (@($r.Apps) -join ',') -eq 'Delta,Epsilon' -and $r.Evidence -like '*Delta, Epsilon*no single app*') 'Two programs claim the same root: Unknown, reason Ambiguous (Delta, Epsilon)'
    $r=Get-GrowthAttribution (Row "$L\Outer\Inner\x") $assoc $noLinks
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Ambiguous' -and (@($r.Apps) -join ',') -eq 'Eta,Zeta') 'Nested roots of two programs both contain the location: Ambiguous (Eta, Zeta)'
    $r=Get-GrowthAttribution (Row "$L\Outer\y") $assoc $noLinks
    Assert ($r.Status -eq 'Attributed' -and $r.App -eq 'Zeta') 'Only the outer root contains ...\Outer\y: Zeta'
    $r=Get-GrowthAttribution (Row "$L\Mix\z") $assoc $noLinks
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Ambiguous') 'A strong claim plus another program''s folder-name claim is Ambiguous, never resolved by guessing'
    $r=Get-GrowthAttribution (Row "$L\Kappa\q") $assoc $noLinks
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'NameOnly' -and $r.Evidence -like '*same name as Kappa*not enough*') 'Only a folder-name match: Unknown, reason NameOnly (never guessed from the folder name)'
    $r=Get-GrowthAttribution (Row "$L\Multi\m") $assoc $noLinks
    Assert ($r.Status -eq 'Attributed' -and $r.App -eq 'Lambda') 'One program with a Known row and an Install row is still one program: Lambda'
    $r=Get-GrowthAttribution (Row "$L\Parent") $assoc $noLinks
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Unmapped') 'A location that is a PARENT of a root is not matched (it holds more than that app''s data)'
    $r=Get-GrowthAttribution (Row "$L\Nothing\here") $assoc $noLinks
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Unmapped' -and $r.Evidence -eq 'No app is associated with this folder in App storage.') 'No association: Unknown, reason Unmapped'
    $r=Get-GrowthAttribution (Row "$L\Alpha\logs") @() $noLinks
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Unmapped') 'No associations at all: Unmapped'
    foreach($bad in '','relative\path',"$L\Alpha\..\Beta",'\\server\share\x','C:\'){$r=Get-GrowthAttribution (Row $bad) $assoc $noLinks;Assert ($r.Status -eq 'Unknown') "An unusable path ('$bad') is never attributed"}
    $r=Get-GrowthAttribution (Row "$L\Alpha\logs") (@(A 'p1' 'Alpha' "$L\Alpha" 'Known')+@($null,'junk',[pscustomobject]@{Root=5})) $noLinks
    Assert ($r.Status -eq 'Attributed' -and $r.App -eq 'Alpha') 'Malformed association records are ignored'
    # An association root that is a link drops out (not followed): the same location is then unmapped.
    $rootsOnly={param($p) $p -ne "$L\Alpha"}
    $r=Get-GrowthAttribution (Row "$L\Alpha\logs") $assoc $rootsOnly
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Unmapped') 'A linked association root is not used'

    # ==== 2. Junctions (real, inside the disposable folder): nothing is followed ======================================
    $junction=Join-Path $fx 'link';$junctionTarget=Join-Path $fx 'real';[void](New-Item -ItemType Junction -Path $junction -Target $junctionTarget)
    Assert (([IO.File]::GetAttributes($junction) -band [IO.FileAttributes]::ReparsePoint) -ne 0) 'Fixture: the junction exists'
    $stateBeforeLink=Get-FolderState $fx
    $r=Get-GrowthAttribution (Row "$junction\Data") @((A 'j1' 'Juno' $junction 'Known'),(A 'j2' 'Juno' "$fx\real" 'Known'))
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Linked' -and $r.App -eq '' -and $r.Evidence -like '*never followed*') 'A location under a junction is Unknown (Linked) with the REAL link check, even when an app root matches'
    $r=Get-GrowthAttribution (Row $junction) @((A 'j1' 'Juno' $junction 'Known'))
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Linked') 'A location that is itself a junction is Unknown (Linked)'
    $r=Get-GrowthAttribution (Row "$fx\Local\Alpha\logs") @((A 'p1' 'Alpha' "$fx\Local\Alpha" 'Known'))
    Assert ($r.Status -eq 'Attributed' -and $r.App -eq 'Alpha') 'The real link check lets an ordinary folder through (junction test is not simply always-unknown)'
    Assert ((Get-FolderState $fx) -eq $stateBeforeLink -and [IO.File]::ReadAllText((Join-Path $fx 'real\Data\marker.txt')) -eq 'target of the junction; must never be read or changed') 'The junction target is unchanged'

    # ==== 3. Associations from programs (App storage's own mapping) with disposable app-data folders ==================
    # Manifest: L2 = fixture Local, R2 = fixture Roaming, U2 = fixture user profile (the environment is pointed here and restored).
    #   Microsoft OneDrive  -> Known    L2\Microsoft\OneDrive
    #   Visual Studio Code  -> Known    R2\Code and U2\.vscode
    #   Code                -> Name     R2\Code   (a program that merely has the folder's name)
    #   Store Thing         -> Package  L2\Packages\Vendor.Thing_abc
    #   Shared Tool         -> Install  fx\Programs\Shared (registered installation location)
    $L2=Join-Path $fx 'Local2';$R2=Join-Path $fx 'Roaming2';$U2=Join-Path $fx 'User2'
    foreach($d in "$L2\Microsoft\OneDrive\logs","$R2\Code\Cache","$U2\.vscode","$L2\Packages\Vendor.Thing_abc\LocalCache","$L2\Temp"){[void][IO.Directory]::CreateDirectory($d)}
    $env:LOCALAPPDATA=$L2;$env:APPDATA=$R2;$env:USERPROFILE=$U2
    $programs=@([pscustomobject]@{Id='i1';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},[pscustomobject]@{Id='i2';Name='Visual Studio Code';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},
        [pscustomobject]@{Id='i3';Name='Code';Publisher='';InstallLocation='';Kind='Desktop'},[pscustomobject]@{Id='i4';Name='Store Thing';Publisher='Vendor';InstallLocation='';Kind='Store';PackageFamilyName='Vendor.Thing_abc'},
        [pscustomobject]@{Id='i5';Name='Shared Tool';Publisher='Vendor';InstallLocation="$P\Shared";Kind='Desktop'},[pscustomobject]@{Name='';Id='i6'},'junk',$null)
    $mapped=@(Get-ProgramAssociations $programs)
    $fromOneDrive=@($mapped|Where-Object{$_.ProgramId -eq 'i1'})
    Assert ($fromOneDrive.Count -eq 1 -and $fromOneDrive[0].Basis -eq 'Known' -and $fromOneDrive[0].Root -eq "$L2\Microsoft\OneDrive" -and $fromOneDrive[0].App -eq 'Microsoft OneDrive') 'OneDrive maps to its Known profile folder'
    Assert (@($mapped|Where-Object{$_.ProgramId -eq 'i4' -and $_.Basis -eq 'Package' -and $_.Root -eq "$L2\Packages\Vendor.Thing_abc"}).Count -eq 1) 'A Store package maps through its registered package family (Package)'
    Assert (@($mapped|Where-Object{$_.ProgramId -eq 'i3' -and $_.Basis -eq 'Name' -and $_.Root -eq "$R2\Code"}).Count -eq 1) 'A program named Code maps to R2\Code by folder name only (Name basis)'
    Assert (@($mapped|Where-Object{$_.ProgramId -eq 'i5' -and $_.Basis -eq 'Install'}).Count -eq 1) 'A registered installation folder maps with the Install basis'
    $r=Get-GrowthAttribution (Row "$L2\Microsoft\OneDrive\logs") $mapped
    Assert ($r.Status -eq 'Attributed' -and $r.App -eq 'Microsoft OneDrive' -and $r.Kind -eq 'Known') 'OneDrive diagnostic logs -> Likely app: Microsoft OneDrive'
    $r=Get-GrowthAttribution (Row "$L2\Packages\Vendor.Thing_abc\LocalCache") $mapped
    Assert ($r.Status -eq 'Attributed' -and $r.App -eq 'Store Thing' -and $r.Kind -eq 'Package' -and $r.Evidence -like '*Store package folder*') 'A Store package cache -> Likely app: Store Thing (Package)'
    $r=Get-GrowthAttribution (Row "$R2\Code\Cache") $mapped
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Ambiguous' -and (@($r.Apps) -join ',') -eq 'Code,Visual Studio Code') 'VS Code cache is claimed by VS Code (Known) and by a program merely named Code: Ambiguous, not guessed'
    $r=Get-GrowthAttribution (Row "$L2\Temp") $mapped
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Unmapped') 'User temporary data has no association: Unmapped'
    $r=Get-GrowthAttribution (Row "$P\Shared\cache") $mapped
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Shared') 'A cache inside a registered installation folder: Shared'
    # Review findings: (a) a loose name match is not a known profile; (b) a program that cannot be mapped means uniqueness is unproven.
    $insiders=@(Get-ProgramAssociations @([pscustomobject]@{Id='v1';Name='Visual Studio Code Insiders';Publisher='Microsoft';InstallLocation='';Kind='Desktop'}))
    Assert (@($insiders|Where-Object{$_.Root -eq "$R2\Code"})[0].Basis -eq 'KnownLoose') '"Visual Studio Code Insiders" matches App storage''s VS Code pattern only loosely: not a Known profile'
    $r=Get-GrowthAttribution (Row "$R2\Code\CachedData") $insiders $noLinks
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'NameOnly' -and $r.App -eq '') 'A stale stable-VS Code folder is NOT attributed to "Visual Studio Code Insiders"'
    $partial=@(Get-ProgramAssociations @([pscustomobject]@{Id='i1';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},[pscustomobject]@{Id='bad';Name='Broken record'}))   # no Publisher/InstallLocation: App storage cannot map it
    Assert (@($partial|Where-Object{$_.Basis -eq 'Incomplete'}).Count -eq 1) 'A program that cannot be mapped marks the associations incomplete'
    $r=Get-GrowthAttribution (Row "$L2\Microsoft\OneDrive\logs") $partial $noLinks
    Assert ($r.Status -eq 'Unknown' -and $r.Reason -eq 'Incomplete' -and $r.App -eq '') 'With incomplete associations the otherwise unique OneDrive match is not named'
    $capped=@(Get-ProgramAssociations @($programs[0],$programs[1],$programs[2]) -Max 2)
    Assert (@($capped|Where-Object{$_.Basis -eq 'Incomplete'}).Count -eq 1) 'A program list cut off at the cap is marked incomplete'
    $env:LOCALAPPDATA=$savedEnv.LOCALAPPDATA;$env:APPDATA=$savedEnv.APPDATA;$env:USERPROFILE=$savedEnv.USERPROFILE

    # ==== 4. Saved program inventory (Reports\Maintenance-*), read-only ==============================================
    $reports=Join-Path $fx 'Reports';function Write-Inv([string]$Name,[string]$Json){$d=Join-Path $reports $Name;[void][IO.Directory]::CreateDirectory($d);[IO.File]::WriteAllText((Join-Path $d 'Maintenance-Results.json'),$Json,[Text.UTF8Encoding]::new($false))}
    Assert ((Read-LatestProgramInventory -ReportsDirectory (Join-Path $fx 'NoReports')).State -eq 'Missing') 'No Reports folder: Missing'
    Assert ((Read-LatestProgramInventory -ReportsDirectory $reports).State -eq 'Missing') 'No inventory folders: Missing'
    Write-Inv 'Maintenance-20261118-100000-000' '{"Programs":[{"Id":"o","Name":"Old App"}]}'
    Write-Inv 'Maintenance-20261119-100000-000' '{"Programs":[{"Id":"n","Name":"New App"}]}'
    Write-Inv 'Maintenance-20261120-100000-000' '{ not json'
    Write-Inv 'Maintenance-bogus' '{"Programs":[{"Id":"b","Name":"Bogus"}]}'
    $evil=Join-Path $fx 'evil';[void][IO.Directory]::CreateDirectory($evil);[IO.File]::WriteAllText((Join-Path $evil 'Maintenance-Results.json'),'{"Programs":[{"Id":"e","Name":"Evil"}]}')
    [void](New-Item -ItemType Junction -Path (Join-Path $reports 'Maintenance-20261121-100000-000') -Target $evil)
    $stateReports=Get-FolderState $reports
    $inv=Read-LatestProgramInventory -ReportsDirectory $reports
    Assert ($inv.State -eq 'Read' -and $inv.Folder -eq 'Maintenance-20261119-100000-000' -and $inv.TimeText -eq '2026-11-19 10:00' -and @($inv.Programs).Count -eq 1 -and $inv.Programs[0].Name -eq 'New App') 'Newest usable inventory wins: a malformed newer one, a junction folder and a non-matching name are skipped'
    Assert ((Get-FolderState $reports) -eq $stateReports) 'Reports folder unchanged after reading'
    [IO.Directory]::Delete((Join-Path $reports 'Maintenance-20261121-100000-000'),$false)   # removes the junction only
    [IO.File]::WriteAllText((Join-Path $reports 'Maintenance-20261119-100000-000\Maintenance-Results.json'),'[1,2]');[IO.File]::WriteAllText((Join-Path $reports 'Maintenance-20261118-100000-000\Maintenance-Results.json'),'{"Other":1}')
    Assert ((Read-LatestProgramInventory -ReportsDirectory $reports).State -ne 'Read') 'Every inventory malformed: not Read (nothing is guessed)'

    # ==== 5. With the growth model: rows unchanged, states preserved, no attribution without comparable checks ========
    $hist=Join-Path $fx 'History'
    function W([string]$Name,[string]$Path,$Bytes){[ordered]@{Id=($Name.ToLower() -replace '\W','');Name=$Name;Kind='Folder';Path=$Path;Bytes=$Bytes;Size='x';Files=1;Complete=$true;Exists=$true;Errors=0}}
    function Chk([string]$At,$Watches){[ordered]@{CheckedAtUtc=$At;Drive=[ordered]@{Capacity=(256*$GB);Free=(100*$GB);Used=0};Watches=@($Watches)}}
    $Now=[datetime]::SpecifyKind([datetime]'2026-11-20T12:00:00',[DateTimeKind]::Utc)
    # Manifest: Alpha logs 1 -> 6 GB (+5), Foobar 2 -> 5 GB (+3), Shared cache 1 -> 2 GB (+1)
    $prevW=@((W 'Alpha logs' "$L\Alpha\logs" (1*$GB)),(W 'Foobar' "$L\Foobar" (2*$GB)),(W 'Shared cache' "$P\Shared\cache" (1*$GB)))
    $curW=@((W 'Alpha logs' "$L\Alpha\logs" (6*$GB)),(W 'Foobar' "$L\Foobar" (5*$GB)),(W 'Shared cache' "$P\Shared\cache" (2*$GB)))
    function Save-State($Doc){[IO.File]::WriteAllText((Join-Path $hist 'Quiet-State.json'),(ConvertTo-Json -InputObject $Doc -Depth 8),[Text.UTF8Encoding]::new($false))}
    Save-State ([ordered]@{Current=(Chk '2026-11-19T10:00:00.0000000Z' $curW);Previous=(Chk '2026-11-18T10:00:00.0000000Z' $prevW);Alerts=@();ActiveKeys=@();History=@()})
    $stateAll=Get-FolderState $fx
    $g=Get-TopGrowingLocationsFromHistory -HistoryDirectory $hist -NowUtc $Now -TimeZone ([TimeZoneInfo]::Utc)
    $gJson=ConvertTo-Json $g -Depth 6 -Compress
    $results=@(foreach($row in @($g.Rows)){Get-GrowthAttribution $row $assoc $noLinks})
    Assert ($g.State -eq 'Normal' -and @($g.Rows).Count -eq 3 -and (@($g.Rows|ForEach-Object{$_.IncreaseBytes}) -join ',') -eq "$(5*$GB),$(3*$GB),$GB") 'Growth rows (Alpha logs +5 GB, Foobar +3 GB, Shared cache +1 GB) and their ranking are exactly the growth model''s'
    Assert ((@($results|ForEach-Object{if($_.Status -eq 'Attributed'){$_.App}else{$_.Reason}}) -join ',') -eq 'Alpha,Unmapped,Shared') 'Attribution per row: Alpha, then Unmapped (Foobar lookalike), Shared'
    Assert ((ConvertTo-Json $g -Depth 6 -Compress) -eq $gJson) 'Attributing does not change the growth result (numbers, ranking, texts, state)'
    Assert ((Get-FolderState $fx) -eq $stateAll) 'History and every fixture file unchanged (SHA-256, length, last-write time; nothing added or removed)'
    # No comparable checks: no rows, so there is nothing to attribute.
    Save-State ([ordered]@{Current=(Chk '2026-11-19T10:00:00.0000000Z' $curW);Previous=$null;Alerts=@();ActiveKeys=@();History=@()})
    $g1=Get-TopGrowingLocationsFromHistory -HistoryDirectory $hist -NowUtc $Now -TimeZone ([TimeZoneInfo]::Utc)
    Assert ($g1.State -eq 'NoComparable' -and @($g1.Rows).Count -eq 0 -and @(@($g1.Rows)|ForEach-Object{Get-GrowthAttribution $_ $assoc $noLinks}).Count -eq 0) 'No comparable checks: no rows and no attribution'
    Assert ($g1.Note -notlike '*application*') 'The growth model''s own note no longer promises an application (the label is a separate, labelled inference)'
    Write-Host "PASS - $($script:passed) checks"
}finally{
    $env:LOCALAPPDATA=$savedEnv.LOCALAPPDATA;$env:APPDATA=$savedEnv.APPDATA;$env:USERPROFILE=$savedEnv.USERPROFILE
    foreach($j in @((Join-Path $TestDirectory 'fixture\link'),(Join-Path $TestDirectory 'fixture\Reports\Maintenance-20261121-100000-000'))){try{if([IO.Directory]::Exists($j) -and ([IO.File]::GetAttributes($j) -band [IO.FileAttributes]::ReparsePoint)){[IO.Directory]::Delete($j,$false)}}catch{}}   # remove the junctions only, never their targets
    try{if([IO.Directory]::Exists($TestDirectory)){[IO.Directory]::Delete($TestDirectory,$true)}}catch{Write-Host "Cleanup note: $($_.Exception.Message)"}
}
