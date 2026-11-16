#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OutputDirectory,
    [string]$HistoryDirectory,
    [string]$SettingsPath,
    [string]$RecycleRequest,
    [string]$QueryFile,
    [switch]$UpdateCheck
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
# Default locations: the per-user data folder (Modules\AppData.psm1), shared with the UI and the other workers.
Import-Module (Join-Path $PSScriptRoot 'Modules\AppData.psm1') -Force
if(-not $HistoryDirectory){$HistoryDirectory=(Get-CdsaPaths).History}
if(-not $SettingsPath){$SettingsPath=(Get-CdsaPaths).MaintenanceSettings}
Import-Module (Join-Path $PSScriptRoot 'Modules\ProgramMaintenance.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'Modules\ProgramReview.psm1') -Force
[void][IO.Directory]::CreateDirectory($OutputDirectory)
[void][IO.Directory]::CreateDirectory($HistoryDirectory)
$statusPath=Join-Path $OutputDirectory 'Status.json'
function Publish-Status([int]$Percent,[string]$Message){
    try{[IO.File]::WriteAllText($statusPath,([pscustomobject]@{Percent=$Percent;Message=$Message;Updated=[datetime]::UtcNow.ToString('o')}|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))}catch{}
}
function Read-Array([string]$Path){
    if(Test-Path -LiteralPath $Path){try{$json=[IO.File]::ReadAllText($Path)|ConvertFrom-Json;return @($json)}catch{Write-Warning "Unreadable history ignored: $Path"}}
    return @()
}
function Save-Json([string]$Path,$Value){
    $temp=$Path+'.new';$json=ConvertTo-Json -InputObject $Value -Depth 10
    [IO.File]::WriteAllText($temp,$json,[Text.UTF8Encoding]::new($false))
    if([IO.File]::Exists($Path)){[IO.File]::Replace($temp,$Path,($Path+'.previous'))}else{[IO.File]::Move($temp,$Path)}
}
try{
    if($UpdateCheck){
        Publish-Status 10 'Querying Windows Package Manager for available updates (no changes)...'
        $winget=Get-Command winget.exe -ErrorAction SilentlyContinue
        $report=Join-Path $OutputDirectory 'Available-Updates.txt'
        if(-not $winget){[IO.File]::WriteAllText($report,'Windows Package Manager is unavailable. No update status can be verified on this computer.');Publish-Status 100 'Windows Package Manager unavailable.';exit 0}
        $stdout=Join-Path $OutputDirectory 'Winget-Output.txt';$stderr=Join-Path $OutputDirectory 'Winget-Error.txt'
        $child=Start-Process -FilePath $winget.Source -ArgumentList 'list --upgrade-available --disable-interactivity --source winget' -WindowStyle Hidden -RedirectStandardOutput $stdout -RedirectStandardError $stderr -PassThru
        [void]$child.Handle
        if(-not $child.WaitForExit(90000)){$child.Kill();throw 'Update query exceeded 90 seconds. No applications were changed.'}
        $child.WaitForExit()
        $text="Read-only available-update query. No installs, updates, or uninstalls were performed.`r`nWinGet exit code: $($child.ExitCode)`r`nSource agreements are not accepted automatically. If a source needs setup, run WinGet manually first.`r`n`r`n"+[string](Get-Content -Raw -LiteralPath $stdout)+[string](Get-Content -Raw -LiteralPath $stderr)
        [IO.File]::WriteAllText($report,$text);Publish-Status 100 'Available-update report ready.';exit 0
    }
    $age=14;$maxFiles=100000;$maxFindings=2000;$inactiveDays=90
    try{
        $config=Get-Content -Raw -LiteralPath $SettingsPath|ConvertFrom-Json
        $age=[Math]::Max(1,[Math]::Min(3650,[int]$config.TemporaryMinimumAgeDays))
        $maxFiles=[Math]::Max(100,[Math]::Min(1000000,[int]$config.MaximumFilesPerArea))
        $maxFindings=[Math]::Max(10,[Math]::Min(10000,[int]$config.MaximumFindings))
        if($config.PSObject.Properties['InactiveReviewDays']){$inactiveDays=[Math]::Max(1,[Math]::Min(3650,[int]$config.InactiveReviewDays))}
    }catch{Write-Warning 'Maintenance settings unavailable or invalid; using safe defaults.'}
    if($RecycleRequest){
        $request=@(Read-Array $RecycleRequest);$results=[Collections.Generic.List[object]]::new();$i=0
        $keepDecisions=@(Read-Array (Join-Path $HistoryDirectory 'Kept-Items.json'))
        foreach($finding in $request){
            $i++;Publish-Status ([int](90*$i/[Math]::Max(1,$request.Count))) "Rechecking and recycling $i of $($request.Count)"
            try{
                if(@($keepDecisions|Where-Object Path -eq $finding.Path).Count){throw 'This item is marked Keep. Reset keep decisions before removing it.'}
                if($finding.Kind -in @('Reviewed app folder','Registry residue')){$answer=Invoke-ReviewedResidueRemoval $finding $HistoryDirectory -Confirm:$false;$gone=$answer.Success;$message=$answer.Message}
                else{$gone=Move-MaintenanceItemToRecycleBin $finding $HistoryDirectory -MinimumAgeDays $age -Confirm:$false;$message='Sent to Recycle Bin; recoverable until you empty it.'}
                $results.Add([pscustomobject]@{Path=$finding.Path;Success=[bool]$gone;Message=$message})
            }
            catch{$results.Add([pscustomobject]@{Path=$finding.Path;Success=$false;Message=$_.Exception.Message})}
        }
        Save-Json (Join-Path $OutputDirectory 'Recycle-Results.json') $results.ToArray()
        Publish-Status 100 'File recycling complete. Recycle Bin still occupies disk space until emptied.'
        exit 0
    }
    Publish-Status 5 'Reading desktop and Microsoft Store registrations...'
    $catalogPath=Join-Path $HistoryDirectory 'Installed-Programs.json'
    $removedPath=Join-Path $HistoryDirectory 'Removed-Programs.json'
    $previous=@(Read-Array $catalogPath)
    $programs=@(Get-InstalledPrograms)
    $inventoryWarnings=@(Get-InventoryWarnings)
    $runningPaths=@(Get-Process -ErrorAction SilentlyContinue | ForEach-Object {try{if($_.Path){$_.Path}}catch{}})
    $usagePath=Join-Path $HistoryDirectory 'Program-Usage.json';$priorUsage=@(Read-Array $usagePath)
    $programs=@(Add-ProgramRecommendations -Programs $programs -Previous $priorUsage -RunningPaths $runningPaths -InactiveDays $inactiveDays)
    Save-Json $usagePath @($programs|Select-Object Id,Name,FirstObservedUtc,LastSeenRunningUtc)
    $disappeared=if(-not $inventoryWarnings.Count){@(Get-DisappearedPrograms $previous $programs)}else{@()}
    $removed=@(@(Read-Array $removedPath)+@($disappeared)|Where-Object{$null -ne $_ -and $_.PSObject.Properties['Id']}|Sort-Object Id -Unique)
    # Retain only programs no longer represented; reinstalls do not become cleanup candidates.
    $removed=@(Get-DisappearedPrograms $removed $programs)
    Publish-Status 25 'Scanning old temporary files and local broken shortcuts...'
    $formerName='';if($QueryFile){$query=Get-Content -Raw -LiteralPath $QueryFile|ConvertFrom-Json;$formerName=[string]$query.FormerProgramName}
    # Explicitly recorded uninstall context still works if Store inventory is unavailable.
    # It is treated only as candidate evidence; removal always revalidates current registrations.
    $uninstallContext=@(Read-Array (Join-Path $HistoryDirectory 'Uninstall-Context.json'))
    $confirmedContexts=@($uninstallContext|Where-Object{$_ -and $_.PSObject.Properties['Version'] -and (Test-RecordedRegistrationAbsent $_ $programs)})
    $removed=@(@($removed)+$confirmedContexts|Sort-Object Id -Unique)
    $candidates=@(Find-MaintenanceCandidates -Programs $programs -RemovedPrograms $removed -FormerProgramName $formerName -MinimumAgeDays $age -MaxFiles $maxFiles -MaxFindings $maxFindings -Progress {param($count,$path) Publish-Status 55 "Checked $count entries: $path"})
    $residues=@(Find-ProgramResidues -Removed $removed -Installed $programs -Progress {param($message) Publish-Status 75 $message})
    $residuePaths=@{};foreach($r in $residues){$residuePaths[$r.Path]=$true}
    $candidates=@(@($candidates|Where-Object{-not $residuePaths.ContainsKey($_.Path)})+$residues)
    $kept=@(Read-Array (Join-Path $HistoryDirectory 'Kept-Items.json'))
    foreach($c in $candidates){
        if(-not $c.PSObject.Properties['CanSelect']){$c|Add-Member CanSelect ([bool]$c.CanRecycle)}
        if(-not $c.PSObject.Properties['Action']){$c|Add-Member Action $(if($c.CanRecycle){'Recycle file'}else{'Inspect only'})}
        if(-not $c.PSObject.Properties['RequiresExplicitSelection']){$c|Add-Member RequiresExplicitSelection $false}
        $c|Add-Member Kept (@($kept|Where-Object Path -eq $c.Path).Count -gt 0) -Force
        if($c.Kept){$c.CanSelect=$false}
    }
    Publish-Status 90 'Writing installed-program and leftover reports...'
    $result=[pscustomobject]@{SchemaVersion=1;ScannedAt=[datetime]::UtcNow.ToString('o');Programs=$programs;Candidates=$candidates;RemovedPrograms=$removed;InventoryWarnings=$inventoryWarnings;MinimumAgeDays=$age;Limits="Up to $maxFiles files and 20,000 folders per temp/shortcut area, $maxFindings temporary/shortcut findings, and 500 residues across 100 removed apps. Known app locations and exact registry names only; inaccessible/shared items are retained.";Notes='Reported program sizes are registration metadata. Retained folders and user registry keys require individual review. Registry removals have verified backups; files/folders go to Recycle Bin. Usage observations are sampled during scans. Analysis itself is read-only except for reports/history.'}
    Save-Json (Join-Path $OutputDirectory 'Maintenance-Results.json') $result
    $programs|Select-Object Name,Version,Publisher,Kind,Scope,ReportedSize,InstallLocation,PhysicalDrive,LocationState,UsageEvidence,Recommendation,Note|Export-Csv -NoTypeInformation -Encoding UTF8 -LiteralPath (Join-Path $OutputDirectory 'Installed-Programs.csv')
    $candidates|Select-Object Kind,Size,Path,Target,Classification,CanSelect,Action,Kept,Evidence,Recommendation|Export-Csv -NoTypeInformation -Encoding UTF8 -LiteralPath (Join-Path $OutputDirectory 'Leftovers.csv')
    $programHtml=($programs|Select-Object Name,Version,Publisher,Kind,ReportedSize,InstallLocation,PhysicalDrive|ConvertTo-Html -Fragment|Out-String)
    $candidateHtml=($candidates|Select-Object Kind,Size,Path,Classification,Action,Kept,Evidence,Recommendation|ConvertTo-Html -Fragment|Out-String)
    $style='<style>body{font:15px Segoe UI;color:#172033;margin:32px}table{border-collapse:collapse;width:100%}th,td{padding:9px;border:1px solid #dde4ee;text-align:left;word-break:break-word}th{background:#e7effb}h1,h2{color:#1769e0}</style>'
    ConvertTo-Html -Title 'Programs and leftovers' -Head $style -Body ("<h1>Programs and leftovers</h1><p>$($result.Notes)</p><p>$($result.Limits)</p><h2>Installed programs</h2>"+$programHtml+'<h2>Review candidates</h2>'+$candidateHtml)|Set-Content -LiteralPath (Join-Path $OutputDirectory 'Programs-and-Leftovers.html') -Encoding UTF8
    if(-not $inventoryWarnings.Count){Save-Json $catalogPath $programs;Save-Json $removedPath $removed}
    Publish-Status 100 'Program inventory and leftover scan complete.'
    exit 0
}catch{
    $detail=$_.Exception.ToString()+[Environment]::NewLine+$_.ScriptStackTrace
    [IO.File]::WriteAllText((Join-Path $OutputDirectory 'Failure.txt'),$detail)
    Publish-Status 0 ('Maintenance failed: '+$_.Exception.Message)
    Write-Error $detail -ErrorAction Continue
    exit 1
}
