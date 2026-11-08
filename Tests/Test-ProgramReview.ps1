#requires -Version 5.1
[CmdletBinding()]param([Parameter(Mandatory)][string]$TestDirectory,[switch]$VerifyRemoval)
$ErrorActionPreference='Stop';Set-StrictMode -Version Latest
$app=Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $app 'Modules\ProgramMaintenance.psm1') -Force
Import-Module (Join-Path $app 'Modules\ProgramReview.psm1') -Force
$script:checks=0
function Assert([bool]$Condition,[string]$Message){if(-not $Condition){throw "FAILED: $Message"};$script:checks++;Write-Host "PASS $Message"}
function Program([string]$Name,[string]$Version,[string]$Id,[int64]$KB=0){return Convert-ProgramRecord ([pscustomobject]@{DisplayName=$Name;DisplayVersion=$Version;Publisher='Fixture Publisher';EstimatedSize=$KB;InstallLocation='C:\Fixture App';UninstallString='C:\Fixture\uninstall.exe'}) $Id 'CurrentUser'}
$a=Program 'Fixture App' '2.0' 'CurrentUser\Registry64\App' 1024
$b=Program 'Fixture App' '2.0' 'CurrentUser\Registry32\App' 1024
$c=Program 'Fixture App' '1.0' 'CurrentUser\Registry64\Older' 2048
$merged=@(Merge-ProgramRegistrations @($a,$b,$c))
Assert ($merged.Count -eq 2) 'Mirror duplicates merge while distinct versions remain'
Assert (@($merged|Where-Object Version -eq '2.0')[0].RegistrationIds.Count -eq 2) 'All registration aliases preserved'
$otherScope=$b.PSObject.Copy();$otherScope.Scope='LocalMachine';Assert (@(Merge-ProgramRegistrations @($a,$otherScope)).Count -eq 2) 'Machine/user installs are not wrongly merged'
$otherPath=$b.PSObject.Copy();$otherPath.InstallLocation='E:\Other';Assert (@(Merge-ProgramRegistrations @($a,$otherPath)).Count -eq 2) 'Separate installation locations remain distinct'
$now=[datetime]'2026-11-07T12:00:00Z'
$rows=@(Add-ProgramRecommendations @($a,$c) -Now $now)
Assert (($rows|Where-Object Version -eq '1.0').Recommendation -like 'Older installed version*') 'Older coinstalled version gets an evidence-based review recommendation'
Assert ($a.UsageEvidence -like 'Unknown*') 'Unknown usage is not invented from install date'
$previous=$a.PSObject.Copy();$previous.LastSeenRunningUtc=$now.AddDays(-130).ToString('o')
$used=@(Add-ProgramRecommendations @($a) -Previous @($previous) -Now $now)[0]
Assert ($used.Recommendation -like '*Not observed running for 130 days*') 'Long inactivity recommendation explicitly describes sampled evidence'
$sampled=@(Add-ProgramRecommendations @($a) -RunningPaths @('C:\Fixture App\main.exe') -Now $now)[0]
Assert ($sampled.LastSeenRunningUtc -eq $now.ToString('o')) 'A running process updates usage observation'
$runtime=Program '.NET Runtime' '6.0' 'CurrentUser\Registry64\Runtime6'
$runtime2=Program '.NET Runtime' '8.0' 'CurrentUser\Registry64\Runtime8'
$runtimes=@(Add-ProgramRecommendations @($runtime,$runtime2))
Assert ($runtimes[0].Recommendation -like 'Shared runtime*') 'Side-by-side runtimes receive keep/dependency advice'
$sortData=@(Add-ProgramRecommendations @((Program 'Size A' '2.9' 'A' 1024),(Program 'Size B' '2.10' 'B' 1048576),(Program 'Size C' '1.0' 'C' 30)))
Assert ((Get-ProgramTableRows $sortData -SortBy ReportedBytes)[0].Name -eq 'Size C') 'Size ascending is numeric'
Assert ((Get-ProgramTableRows $sortData -SortBy ReportedBytes -Descending $true)[0].Name -eq 'Size B') 'Size descending is numeric'
Assert ((Get-ProgramTableRows $sortData -SortBy Version -Descending $true)[0].Version -eq '2.10') 'Version 2.10 sorts above 2.9'
Assert (@(Get-ProgramTableRows $sortData -Query 'size b').Count -eq 1) 'Case-insensitive name search works'
Assert (@(Get-ProgramTableRows $sortData -Query '[abc]').Count -eq 0) 'Search is literal rather than wildcard matching'
foreach($column in @('Name','Version','Publisher','Kind','Scope','ReportedBytes','PhysicalDrive','InstallLocation','UsageEvidence','Recommendation')){
    Assert (@(Get-ProgramTableRows $sortData -SortBy $column -Descending $true).Count -eq 3) "Sort column $column accepts all rows"
}
$root=Join-Path ([IO.Path]::GetFullPath($TestDirectory)) ([guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($root)
$savedLocal=$env:LOCALAPPDATA;$savedRoam=$env:APPDATA;$savedData=$env:ProgramData
$fixtureName='CDriveAnalyzerFixture'+[guid]::NewGuid().ToString('N')
$regPath='Software\'+$fixtureName
try{
    $env:LOCALAPPDATA=Join-Path $root 'Local';$env:APPDATA=Join-Path $root 'Roaming'
    $program=Program $fixtureName '1.0' ('Fixture\Registry64\'+$fixtureName)
    $program.InstallLocation=Join-Path $env:LOCALAPPDATA $fixtureName
    [void][IO.Directory]::CreateDirectory($program.InstallLocation)
    [IO.File]::WriteAllText((Join-Path $program.InstallLocation 'saved-data.txt'),'Disposable retained data fixture')
    $state=Get-ResidueTreeState $program.InstallLocation
    Assert ($state.Files -eq 1) 'Folder inventory measures retained data'
    Assert (Test-ExclusiveResiduePath $program.InstallLocation $program @()) 'Exact isolated uninstalled-app folder can be reviewed'
    Assert (-not(Test-ExclusiveResiduePath $env:LOCALAPPDATA $program @())) 'AppData root itself is never a removal target'
    Assert (-not(Test-ExclusiveResiduePath $program.InstallLocation $program @($program))) 'Reinstalled programs block residue cleanup'
    $shared=Program 'Other App' '1.0' 'Other';$shared.InstallLocation=$program.InstallLocation
    Assert (-not(Test-ExclusiveResiduePath $program.InstallLocation $program @($shared))) 'Other registered app ownership blocks removal'
    $newVersion=$program.PSObject.Copy();$newVersion.Id='NewVersion';$newVersion.Version='2.0';$newVersion.InstallLocation=$program.InstallLocation+'-v2'
    Assert (Test-ExclusiveResiduePath $program.InstallLocation $program @($newVersion)) 'An absent older version can expose its exclusive installation folder while a distinct newer version remains'
    $folder=@(Find-ProgramResidues -Removed @($program) -Installed @()|Where-Object Kind -eq 'Reviewed app folder')[0]
    Assert ($folder.CanSelect -and $folder.RequiresExplicitSelection) 'Retained folders require individual explicit selection'
    if($VerifyRemoval){
        $history=Join-Path $root 'History'
        $answer=Invoke-ReviewedResidueRemoval $folder $history -Confirm:$false
        Assert ($answer.Success -and -not [IO.Directory]::Exists($program.InstallLocation)) 'Actual disposable folder is recycled'
        [void][IO.Directory]::CreateDirectory($program.InstallLocation);[IO.File]::WriteAllText((Join-Path $program.InstallLocation 'changed.txt'),'new')
        $rejected=$false;try{Invoke-ReviewedResidueRemoval $folder $history -Confirm:$false}catch{$rejected=$true}
        Assert $rejected 'Changed folder snapshot is rejected'
        $key=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($regPath)
        try{$key.SetValue('Text','Fixture');$key.SetValue('Number',42,[Microsoft.Win32.RegistryValueKind]::DWord);$key.SetValue('Binary',[byte[]]@(1,2,3),[Microsoft.Win32.RegistryValueKind]::Binary);$key.SetValue('Multi',[string[]]@('a','b'),[Microsoft.Win32.RegistryValueKind]::MultiString)}finally{$key.Dispose()}
        $registry=@(Find-ProgramResidues -Removed @($program) -Installed @()|Where-Object Kind -eq 'Registry residue')[0]
        Assert ($registry.CanSelect) 'Exact fixture registry key can be explicitly reviewed'
        $sharedRegistry=@(Find-ProgramResidues -Removed @($program) -Installed @($newVersion)|Where-Object Kind -eq 'Registry residue')[0]
        Assert (-not $sharedRegistry.CanSelect) 'Registry data remains protected while another app version is installed'
        $answer=Invoke-ReviewedResidueRemoval $registry $history -Confirm:$false
        $check=[Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($regPath)
        Assert ($answer.Success -and $null -eq $check) 'Exact fixture key is removed only after verified backup'
        $backup=Get-ChildItem (Join-Path $history 'Registry-Backups') -Filter *.json|Select-Object -First 1
        Restore-ResidueRegistryBackup $backup.FullName -Confirm:$false
        $restored=[Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($regPath)
        try{Assert ($restored.GetValue('Text') -eq 'Fixture' -and $restored.GetValue('Number') -eq 42) 'Registry text and integer values restore correctly';Assert (($restored.GetValue('Binary') -join ',') -eq '1,2,3') 'Registry binary values restore correctly';Assert (($restored.GetValue('Multi') -join ',') -eq 'a,b') 'Registry multi-string values restore correctly'}finally{$restored.Dispose()}
        $rejected=$false;try{Restore-ResidueRegistryBackup $backup.FullName -Confirm:$false}catch{$rejected=$true};Assert $rejected 'Registry restore refuses to overwrite existing data'
    }
}finally{
    $env:LOCALAPPDATA=$savedLocal;$env:APPDATA=$savedRoam;$env:ProgramData=$savedData
    # Only this unique test-owned key is ever removed by the test harness.
    if($VerifyRemoval -and $regPath -match '^Software\\CDriveAnalyzerFixture[0-9a-f]{32}$'){[Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($regPath,$false)}
}
Write-Host "$script:checks review/sort/residue checks passed. Artifacts: $root"
