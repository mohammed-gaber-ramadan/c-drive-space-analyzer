#requires -Version 5.1
[CmdletBinding()]param([Parameter(Mandatory)][string]$TestDirectory,[switch]$VerifyRecycle,[switch]$VerifyUninstallFixture)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$app=Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $app 'Modules\ProgramMaintenance.psm1') -Force
Import-Module (Join-Path $app 'Modules\CleanupPolicy.psm1') -Force
$script:checks=[Collections.Generic.List[object]]::new()
function Assert([bool]$Condition,[string]$Name){
    $script:checks.Add([pscustomobject]@{Test=$Name;Passed=$Condition})
    if(-not $Condition){throw "FAILED: $Name"}
}
function Put-File([string]$Path,[string]$Text='fixture'){
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path));[IO.File]::WriteAllText($Path,$Text)
}
$testRoot=Join-Path ([IO.Path]::GetFullPath($TestDirectory)) ([guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testRoot)
$oldLocal=$env:LOCALAPPDATA;$oldRoam=$env:APPDATA
try{
    $env:LOCALAPPDATA=Join-Path $testRoot 'Local';$env:APPDATA=Join-Path $testRoot 'Roaming'
    [void][IO.Directory]::CreateDirectory($env:APPDATA)
    $temp=Join-Path $env:LOCALAPPDATA 'Temp';$desktop=Join-Path $testRoot 'Desktop';$data=Join-Path $testRoot 'Data'
    foreach($root in @($temp,$desktop,$data)){[void][IO.Directory]::CreateDirectory($root)}
    $old=Join-Path $temp 'old.tmp';Put-File $old;[IO.File]::SetLastWriteTimeUtc($old,[datetime]::UtcNow.AddDays(-40))
    $young=Join-Path $temp 'recent.tmp';Put-File $young
    $doc=Join-Path $temp 'notes.docx';Put-File $doc;[IO.File]::SetLastWriteTimeUtc($doc,[datetime]::UtcNow.AddDays(-40))
    $unicode=Join-Path $temp (([string][char]0x0645)+'-old.log');Put-File $unicode;[IO.File]::SetLastWriteTimeUtc($unicode,[datetime]::UtcNow.AddDays(-40))
    $shell=New-Object -ComObject WScript.Shell
    $missing=Join-Path $testRoot 'Missing\app.exe'
    $lnk=$shell.CreateShortcut((Join-Path $desktop 'broken.lnk'));$lnk.TargetPath=$missing;$lnk.Save();[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($lnk)
    $lnk=$shell.CreateShortcut((Join-Path $desktop 'valid.lnk'));$lnk.TargetPath=$doc;$lnk.Save();[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($lnk)
    [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
    [void][IO.Directory]::CreateDirectory((Join-Path $data 'Former App'))
    [void][IO.Directory]::CreateDirectory((Join-Path $data 'Shared Vendor'))
    $oldProgram=[pscustomobject]@{Id='removed-id';Name='Former App'}
    $active=[pscustomobject]@{Id='active-id';Name='Shared Vendor'}
    $rows=@(Find-MaintenanceCandidates -Programs @($active) -RemovedPrograms @($oldProgram) -TempRoots @($temp) -ShortcutRoots @($desktop) -DataRoots @($data))
    Assert (@($rows|Where-Object Kind -eq 'Old temporary file').Count -eq 2) 'Only old supported temporary extensions become candidates; Unicode works'
    Assert (@($rows|Where-Object Kind -eq 'Broken shortcut').Count -eq 1) 'Missing fixed-local target detected; valid shortcut retained'
    Assert (@($rows|Where-Object Kind -eq 'Possible uninstall leftover').Count -eq 1) 'Observed uninstall yields exact-name review candidate'
    Assert (-not ($rows|Where-Object Kind -eq 'Possible uninstall leftover').CanRecycle) 'Potential user data is excluded from batch file removal'
    Assert (@(Find-MaintenanceCandidates -Programs @($active,[pscustomobject]@{Id='reinstall';Name='Former App'}) -RemovedPrograms @($oldProgram) -TempRoots @($temp) -ShortcutRoots @($desktop) -DataRoots @($data)|Where-Object Kind -eq 'Possible uninstall leftover').Count -eq 0) 'Reinstalled programs are not reported as abandoned'
    Assert (@(Get-DisappearedPrograms @($oldProgram) @([pscustomobject]@{Id='new';Name='Former App'})).Count -eq 0) 'Registration ID changes alone do not imply removal'
    Assert (@(Get-DisappearedPrograms @() @()).Count -eq 0) 'Empty program inventories handled'
    Assert (@(Get-DisappearedPrograms @([pscustomobject]@{Corrupt='yes'}) @()).Count -eq 0) 'Malformed history entries are ignored rather than attributed to removed programs'
    Assert ((Get-ShortcutState '\\offline-server\app.exe') -eq 'Unknown') 'Offline network paths are never classified as broken'
    Assert ((Get-ShortcutState 'shell:AppsFolder\Example') -eq 'Unknown') 'Shell and Store shortcut targets remain unknown'
    $outside=Join-Path $testRoot 'Outside';[void][IO.Directory]::CreateDirectory($outside)
    $junction=Join-Path $temp 'linked-folder';[void](New-Item -ItemType Junction -Path $junction -Target $outside)
    Assert (-not(Test-NoReparseAncestor $junction)) 'Junction roots rejected'
    $outsideFile=Join-Path $outside 'keep.tmp';Put-File $outsideFile;[IO.File]::SetLastWriteTimeUtc($outsideFile,[datetime]::UtcNow.AddDays(-40))
    Assert (@(Find-MaintenanceCandidates -TempRoots @($temp) -ShortcutRoots @($desktop) -DataRoots @($data)|Where-Object{$_.Path.Contains('linked-folder')}).Count -eq 0) 'Scanner never follows junctions'
    $oldFinding=$rows|Where-Object Path -eq $old
    Assert (Test-MaintenanceCandidate $oldFinding) 'Old file is revalidated against allowed temporary root'
    $forged=$oldFinding.PSObject.Copy();$forged.Path=$doc
    Assert (-not(Test-MaintenanceCandidate $forged)) 'Unsupported files cannot be recycled by modifying a finding'
    Put-File $old 'changed fixture'
    Assert (-not(Test-MaintenanceCandidate $oldFinding)) 'Changed files are rejected at action time'
    Assert (Test-ApprovedCleanupRoot $temp) 'Existing temporary cleanup stays available'
    Assert (-not(Test-ApprovedCleanupRoot (Join-Path $env:LOCALAPPDATA 'Microsoft\OneNote\16.0\cache'))) 'OneNote working cache is never a generic cleanup target'
    Assert (-not(Test-ApprovedCleanupRoot (Join-Path $testRoot 'Project\Cache'))) 'Unknown folders called Cache remain review-only'
    $record=[pscustomobject]@{DisplayName='Fixture App';DisplayVersion='1.0';InstallLocation='E:\Games\Fixture';EstimatedSize=40000000;UninstallString='';WindowsInstaller=0}
    $program=Convert-ProgramRecord $record 'LocalMachine\Registry64\fixture' 'LocalMachine'
    Assert ($program.PhysicalDrive -eq 'E:\' -and $program.ReportedBytes -eq 40000000KB) 'External installation drive is distinct from registered size'
    $msi=$program.PSObject.Copy();$msi.WindowsInstaller=$true;$msi.ProductCode='{12345678-1234-1234-1234-123456789012}'
    $plan=Get-UninstallPlan $msi
    Assert ($plan.Method -eq 'MSI' -and $plan.Arguments -eq '/x {12345678-1234-1234-1234-123456789012} /norestart') 'MSI removal uses interactive /x and suppresses automatic restart'
    $msi.ProductCode='bad-guid';Assert ((Get-UninstallPlan $msi).Method -eq 'Windows Settings') 'Malformed MSI metadata is not executed'
    $program.Kind='Store';Assert ((Get-UninstallPlan $program).Method -eq 'Windows Settings') 'Store apps use supported Windows Settings'
    $program.Kind='Desktop';$program.UninstallString='"'+$env:SystemRoot+'\System32\cmd.exe" /c echo unsafe'
    Assert ((Get-UninstallPlan $program).Method -eq 'Windows Settings') 'Command shells in uninstall metadata are not executed'
    $program.UninstallString='"'+$env:SystemRoot+'\System32\notepad.exe" /fixture'
    Assert ((Get-UninstallPlan $program).Method -eq 'Vendor') 'Quoted fully-qualified vendor command parsing'
    $program.UninstallString='missing.exe /uninstall';Assert ((Get-UninstallPlan $program).Method -eq 'Windows Settings') 'Ambiguous or missing executables fall back to Windows'
    $program.NoRemove=$true;Assert ((Get-UninstallPlan $program).Method -eq 'Windows Settings') 'Protected registration does not bypass NoRemove'
    $bounds=@(Find-MaintenanceCandidates -TempRoots @($temp) -ShortcutRoots @($desktop) -DataRoots @($data) -MaxFindings 1)
    Assert ($bounds.Count -le 1) 'Result cap bounds large scans'
    $queryRows=@(Find-MaintenanceCandidates -FormerProgramName 'Former App' -TempRoots @($temp) -ShortcutRoots @($desktop) -DataRoots @($data))
    Assert (@($queryRows|Where-Object Kind -eq 'Possible uninstall leftover').Count -eq 1) 'Historical manual uninstall can be searched by explicit former name'
    # Real handler regression test, isolated under fixture env. Never touches the user's Temp.
    . (Join-Path $app 'C-Drive-Space-Analyzer.ps1') -LibraryMode
    $largest=@(Get-LargeFiles -MinimumBytes 1 -Limit 2 -Roots @($temp) -Progress {param($pct,$message)})
    Assert ($largest.Count -eq 2) 'Large-file collection returns bounded nonempty results'
    # A full scan searches large files from the drive root; a drive root must qualify (it has no link ancestors).
    $driveRoots=@(Get-LargeFileRoots @('C:\'))
    Assert ($driveRoots.Count -eq 1 -and $driveRoots[0].Key -eq 'C:\') 'The drive root C:\ qualifies as a large-file search root'
    Assert (@($largest|Where-Object{$_.LikelyOwner -and $_.Classification -eq 'Review first'}).Count -eq 2) 'Large-file owner expression evaluates without silently discarding results'
    $stats=Get-FolderStats $temp;Assert ($stats.Files -eq 4) 'Original scan engine measures the fixture'
    $clear=Clear-KnownSafeFolder $temp
    Assert ((Get-FolderStats $temp).Files -eq 0 -and [IO.Directory]::Exists($temp)) 'Existing batch-cleanup handler clears fixture contents and keeps root'
    Assert ($clear.Failed -eq 0) 'Fixture cleanup completed without errors'
    Assert ([IO.File]::Exists($outsideFile)) 'Cleanup never removes data through junctions'
    # Recycle with WhatIf validates selection but must leave the file intact.
    Put-File $old;[IO.File]::SetLastWriteTimeUtc($old,[datetime]::UtcNow.AddDays(-40))
    $finding=@(Find-MaintenanceCandidates -TempRoots @($temp) -ShortcutRoots @($desktop) -DataRoots @($data)|Where-Object Path -eq $old)[0]
    Move-MaintenanceItemToRecycleBin $finding (Join-Path $testRoot 'Audit') -WhatIf
    Assert ([IO.File]::Exists($old)) 'Recycling WhatIf does not change a selected file'
    if($VerifyRecycle){
        $recycled=Move-MaintenanceItemToRecycleBin $finding (Join-Path $testRoot 'RecycleAudit') -Confirm:$false
        Assert ($recycled -and -not [IO.File]::Exists($old)) 'Real Recycle Bin handler moves only the selected disposable fixture'
    }
    Write-MaintenanceAudit (Join-Path $testRoot 'Audit') ([pscustomobject]@{Action='fixture';When=[datetime]::UtcNow.ToString('o')})
    Assert ((Get-Content -Raw (Join-Path $testRoot 'Audit\Maintenance-Audit.jsonl')|ConvertFrom-Json).Action -eq 'fixture') 'Structured audit record is readable'
    if($VerifyUninstallFixture){
        $exe=Join-Path $testRoot 'Fixture Vendor Uninstaller.exe'
        Add-Type -TypeDefinition 'public static class FixtureUninstaller { public static int Main(string[] args) { return 0; } }' -OutputAssembly $exe -OutputType ConsoleApplication
        $fake=Convert-ProgramRecord ([pscustomobject]@{DisplayName='Disposable uninstall fixture';UninstallString=('"'+$exe+'" /uninstall')}) 'Fixture\Only\Uninstaller' 'Fixture'
        $auditPath=Join-Path $testRoot 'UninstallAudit'
        $process=& (Get-Module ProgramMaintenance) {
            param($Fixture,$History)
            $original=${function:Get-InstalledPrograms}
            try{
                $script:testRegistration=$Fixture
                function script:Get-InstalledPrograms { return @($script:testRegistration) }
                Start-RegisteredUninstall $Fixture $History -Confirm:$false
            }finally{Set-Item function:script:Get-InstalledPrograms -Value $original}
        } $fake $auditPath
        [void]$process.Handle;$process.WaitForExit()
        Assert ($process.ExitCode -eq 0) 'Registered uninstall workflow launches a disposable vendor stub without touching installed programs'
        Assert ([IO.File]::Exists((Join-Path $auditPath 'Maintenance-Audit.jsonl'))) 'Uninstall audit intent is saved before launch'
    }
    $script:checks | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $testRoot 'Results.json') -Encoding UTF8
    Write-Host "$($script:checks.Count) checks passed. Fixture: $testRoot"
}finally{$env:LOCALAPPDATA=$oldLocal;$env:APPDATA=$oldRoam}
