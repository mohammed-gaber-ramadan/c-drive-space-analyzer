#requires -Version 5.1
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ProgramMaintenance.psm1')

function Get-NaturalVersionKey([string]$Version){
    return [regex]::Replace($Version.ToLowerInvariant(),'\d+',{param($m)$m.Value.PadLeft(16,'0')})
}

function Add-ProgramRecommendations {
    param([object[]]$Programs,[object[]]$Previous=@(),[string[]]$RunningPaths=@(),[datetime]$Now=[datetime]::UtcNow,[int]$InactiveDays=90)
    $history=@{};foreach($p in $Previous){if($p -and $p.PSObject.Properties['Id']){$history[$p.Id]=$p}}
    foreach($p in $Programs){
        $prior=if($history.ContainsKey($p.Id)){$history[$p.Id]}else{$null}
        $first=$Now.ToString('o');$last=''
        if($prior -and $prior.PSObject.Properties['FirstObservedUtc']){$first=$prior.FirstObservedUtc}
        if($prior -and $prior.PSObject.Properties['LastSeenRunningUtc']){$last=$prior.LastSeenRunningUtc}
        $parsed=[datetime]::MinValue
        if(-not [datetime]::TryParse([string]$first,[ref]$parsed) -or $parsed -gt $Now){$first=$Now.ToString('o')}
        if($last -and (-not [datetime]::TryParse([string]$last,[ref]$parsed) -or $parsed -gt $Now)){$last=''}
        if($p.InstallLocation){foreach($running in $RunningPaths){if($running -and (Test-PathInside $running $p.InstallLocation)){$last=$Now.ToString('o');break}}}
        $peers=@($Programs|Where-Object{$_.Id -ne $p.Id -and $_.Name -eq $p.Name -and $_.Publisher -eq $p.Publisher})
        $newer=@($peers|Where-Object{(Get-NaturalVersionKey $_.Version) -gt (Get-NaturalVersionKey $p.Version)})
        $evidence=[Collections.Generic.List[string]]::new()
        $shared=$p.Name -match '(?i)runtime|redistributable|framework|sdk|driver|visual c\+\+|\.net|webview'
        if($shared){$evidence.Add('Shared runtime/SDK/driver: dependencies may require side-by-side versions. Keep unless you verify dependants.')}
        elseif($newer.Count){$evidence.Add("Older installed version; $($newer[0].Version) is also registered. Review compatibility and saved data before uninstalling.")}
        elseif($peers.Count){$evidence.Add('Another installation with the same name/publisher exists. Review scope and location; separate installations may be intentional.')}
        $usage='Unknown - no reliable usage observation'
        if($last){$days=[int]($Now-[datetime]$last).TotalDays;$usage="Observed running $days day(s) ago (sampled during scans)";if($days -ge $InactiveDays -and -not $shared){$evidence.Add("Not observed running for $days days. Sampling does not prove unused; consider whether you still need it.")}}
        elseif(($Now-[datetime]$first).TotalDays -ge $InactiveDays -and -not $shared){$evidence.Add("Not seen running since monitoring began on $(([datetime]$first).ToString('yyyy-MM-dd')). Observation is limited to scan times.")}
        if(-not $evidence.Count){$evidence.Add('No uninstall recommendation from current evidence.')}
        foreach($pair in @{FirstObservedUtc=$first;LastSeenRunningUtc=$last;UsageEvidence=$usage;Recommendation=($evidence -join ' ');VersionSortKey=(Get-NaturalVersionKey $p.Version);ScopeLabel=$(if($p.Scope -eq 'LocalMachine'){'All users'}else{'Current user'})}.GetEnumerator()){$p|Add-Member -NotePropertyName $pair.Key -NotePropertyValue $pair.Value -Force}
    }
    return @($Programs)
}

function Get-ProgramTableRows {
    param([object[]]$Programs,[string]$Query='',[string]$SortBy='Name',[bool]$Descending=$false,[switch]$RecommendationsOnly)
    $allowed=@('Name','Version','Publisher','Kind','Scope','ReportedBytes','PhysicalDrive','InstallLocation','UsageEvidence','Recommendation')
    if($SortBy -notin $allowed){$SortBy='Name'}
    $rows=@($Programs|Where-Object{(-not $Query -or ([string]$_.Name).IndexOf($Query,[StringComparison]::OrdinalIgnoreCase) -ge 0 -or ([string]$_.Publisher).IndexOf($Query,[StringComparison]::OrdinalIgnoreCase) -ge 0) -and (-not $RecommendationsOnly -or $_.Recommendation -notlike 'No uninstall recommendation*')})
    $key=if($SortBy -eq 'Version'){'VersionSortKey'}else{$SortBy}
    return @($rows|Sort-Object -Property @{Expression={if($key -eq 'ReportedBytes'){[int64]$_.ReportedBytes}else{$_.$key}};Descending=$Descending},@{Expression='Name';Descending=$false})
}

function Get-ProgramResiduePaths($Program){
    $paths=[Collections.Generic.List[string]]::new();$name=[string]$Program.Name;$publisher=[string]$Program.Publisher
    if($name -notmatch '^[\p{L}\p{Nd}][\p{L}\p{Nd} ._()+-]{2,99}$'){return @()}
    foreach($root in @($env:LOCALAPPDATA,$env:APPDATA,$env:ProgramData)){
        if(-not $root){continue};$paths.Add((Join-Path $root $name))
        if($publisher -match '^[\p{L}\p{Nd}][\p{L}\p{Nd} ._()+-]{2,79}$'){$paths.Add((Join-Path (Join-Path $root $publisher) $name))}
    }
    if($Program.InstallLocation){try{$paths.Add((Get-LocalPath $Program.InstallLocation))}catch{}}
    return @($paths|Select-Object -Unique)
}

function Get-ResidueTreeState([string]$Path,[int]$Limit=20000){
    if(-not [IO.Directory]::Exists($Path) -or -not(Test-NoReparseAncestor $Path)){throw 'Folder is unavailable or linked.'}
    $stack=[Collections.Generic.Stack[string]]::new();$stack.Push($Path);$lines=[Collections.Generic.List[string]]::new();[int64]$bytes=0;$files=0;$dirs=0
    while($stack.Count){
        $dir=$stack.Pop();$dirs++;if(($files+$dirs) -gt $Limit){throw 'Folder exceeds the review limit; inspect manually.'}
        foreach($child in [IO.Directory]::EnumerateFileSystemEntries($dir)){
            $attributes=[IO.File]::GetAttributes($child)
            if(($attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw 'Folder contains links; inspect manually.'}
            if(($attributes -band [IO.FileAttributes]::Directory) -ne 0){$stack.Push($child);$lines.Add('D|'+$child)}
            else{$f=[IO.FileInfo]$child;$files++;$bytes+=$f.Length;$lines.Add("F|$child|$($f.Length)|$($f.LastWriteTimeUtc.Ticks)")}
            if(($files+$dirs+$stack.Count) -gt $Limit){throw 'Folder exceeds the review limit; inspect manually.'}
        }
    }
    $sha=[Security.Cryptography.SHA256]::Create()
    try{$hash=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes((@($lines|Sort-Object)-join "`n")))).Replace('-','')}finally{$sha.Dispose()}
    return [pscustomobject]@{Bytes=$bytes;Files=$files;Hash=$hash}
}

function Test-ProgramAbsent($Program,[object[]]$Installed){
    foreach($active in $Installed){if($active.Id -eq $Program.Id -or $active.Name -eq $Program.Name){return $false}}
    return $true
}

function Test-RecordedRegistrationAbsent($Program,[object[]]$Installed){
    foreach($active in $Installed){
        if($active.Id -eq $Program.Id){return $false}
        if($active.PSObject.Properties['RegistrationIds'] -and $Program.Id -in $active.RegistrationIds){return $false}
        if($active.Name -eq $Program.Name -and $active.Version -eq $Program.Version -and $active.Scope -eq $Program.Scope -and $active.InstallLocation -eq $Program.InstallLocation){return $false}
    }
    return $true
}

function Test-ExclusiveResiduePath([string]$Path,$Program,[object[]]$Installed){
    try{
        $full=Get-LocalPath $Path
        if($Program.Kind -ne 'Desktop' -or -not(Test-RecordedRegistrationAbsent $Program $Installed) -or -not(Test-NoReparseAncestor $full)){return $false}
        if(@($Installed|Where-Object Name -eq $Program.Name).Count -and $full -ne $Program.InstallLocation){return $false} # Shared AppData is retained while another version remains.
        $leaf=[IO.Path]::GetFileName($full)
        if($leaf -match '^(?i)(microsoft|google|apple|adobe|packages|programs|temp|cache|common files|windows|users|documents|desktop|downloads|onedrive|dropbox|box|data|software)$'){return $false}
        $allowed=@(Get-ProgramResiduePaths $Program);if($full -notin $allowed){return $false}
        foreach($active in $Installed){if($active.InstallLocation -and ($full -eq $active.InstallLocation -or (Test-PathInside $active.InstallLocation $full) -or (Test-PathInside $full $active.InstallLocation))){return $false}}
        # Only app-specific subdirectories inside managed installation/data roots.
        $roots=@($env:LOCALAPPDATA,$env:APPDATA,$env:ProgramData,$env:ProgramFiles,${env:ProgramFiles(x86)})
        foreach($root in $roots){if($root -and (Test-PathInside $full $root)){return $true}}
        # A specifically recorded external installation can also be reviewed, but
        # never a drive root, broad vendor folder or a name-only disk search result.
        $nameKey=($Program.Name.ToLowerInvariant() -replace '[^\p{L}\p{Nd}]','')
        $leafKey=($leaf.ToLowerInvariant() -replace '[^\p{L}\p{Nd}]','')
        if($full -eq $Program.InstallLocation -and $leafKey -eq $nameKey -and [IO.Path]::GetDirectoryName($full).Length -gt 3 -and -not $full.StartsWith($env:SystemRoot,[StringComparison]::OrdinalIgnoreCase)){return $true}
        return $false
    }catch{return $false}
}

function Get-ResidueRegistryPaths($Program){
    $name=[string]$Program.Name;$publisher=[string]$Program.Publisher
    if($name -notmatch '^[\p{L}\p{Nd}][\p{L}\p{Nd} ._()+-]{3,99}$' -or $name -match '^(?i)(microsoft|google|apple|adobe|classes|policies|windows|software|system|packages)$'){return @()}
    $paths=@("Software\$name")
    if($publisher -match '^[\p{L}\p{Nd}][\p{L}\p{Nd} ._()+-]{2,79}$' -and $publisher -notmatch '^(?i)(Microsoft|Classes|Policies|Windows|System)$'){$paths+= "Software\$publisher\$name"}
    return $paths
}

function Get-RegistryTreeSnapshot([Microsoft.Win32.RegistryKey]$Key,[string]$Relative='',[int]$Depth=0,$Budget=$null){
    if($null -eq $Budget){$Budget=[pscustomobject]@{Count=0}};$Budget.Count++
    if($Budget.Count -gt 2000){throw 'Registry subtree exceeds the review entry limit.'}
    if($Depth -gt 20){throw 'Registry subtree exceeds review depth.'}
    $values=@();foreach($name in $Key.GetValueNames()){
        $kind=$Key.GetValueKind($name).ToString();$value=$Key.GetValue($name,$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $Budget.Count++;if($Budget.Count -gt 2000 -or ([string]$value).Length -gt 1MB){throw 'Registry values exceed the review limit.'}
        $values+= [pscustomobject]@{Name=$name;Kind=$kind;Value=$value}
    }
    $children=@();foreach($name in $Key.GetSubKeyNames()){$child=$Key.OpenSubKey($name,$false);try{$children+=Get-RegistryTreeSnapshot $child $name ($Depth+1) $Budget}finally{$child.Dispose()}}
    return [pscustomobject]@{Name=$Relative;Values=$values;Children=$children}
}

function Test-ExclusiveRegistryResidue([string]$Path,$Program,[object[]]$Installed){
    if($Path -notin @(Get-ResidueRegistryPaths $Program) -or -not(Test-ProgramAbsent $Program $Installed) -or $Program.NoRemove){return $false}
    $nameKey=($Program.Name.ToLowerInvariant() -replace '[^\p{L}\p{Nd}]','')
    $companyKey=($Program.Publisher.ToLowerInvariant() -replace '(?i)\b(incorporated|inc|llc|ltd|limited|corporation|corp)\b','' -replace '[^\p{L}\p{Nd}]','')
    if($Path -eq ('Software\'+$Program.Name) -and $nameKey -eq $companyKey){
        if(@($Installed|Where-Object{$_.Publisher -eq $Program.Publisher}).Count){return $false}
    }
    return $true
}

function Get-RegistrySnapshotHash($Snapshot){
    $json=$Snapshot|ConvertTo-Json -Depth 70 -Compress;$sha=[Security.Cryptography.SHA256]::Create()
    try{return [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($json))).Replace('-','')}finally{$sha.Dispose()}
}

function Find-ProgramResidues {
    param([object[]]$Removed,[object[]]$Installed,[scriptblock]$Progress={param($message)},[int]$MaximumPrograms=100,[int]$MaximumFindings=500)
    $results=[Collections.Generic.List[object]]::new();$seen=@{}
    foreach($p in @($Removed|Sort-Object @{Expression={if($_.PSObject.Properties['RequestedAtUtc']){$_.RequestedAtUtc}else{''}};Descending=$true}|Select-Object -First $MaximumPrograms)){
        if($results.Count -ge $MaximumFindings){break}
        if(-not(Test-RecordedRegistrationAbsent $p $Installed)){continue}; & $Progress "Checking retained folders and registry for $($p.Name)"
        foreach($path in @(Get-ProgramResiduePaths $p)){
            if($seen.ContainsKey($path) -or -not [IO.Directory]::Exists($path)){continue};$seen[$path]=$true
            $can=Test-ExclusiveResiduePath $path $p $Installed;$hash='';$bytes=0;$size='Inspect manually'
            try{$state=Get-ResidueTreeState $path;$hash=$state.Hash;$bytes=$state.Bytes;$size=('{0:N1} MB' -f ($bytes/1MB))}catch{$can=$false}
            $results.Add([pscustomobject]@{Selected=$false;Kind='Reviewed app folder';Path=$path;Bytes=$bytes;Size=$size;LastWriteUtc='';Target='';Evidence="Recorded location or exact app-specific name for removed $($p.Name). May contain saved data; inspect before confirming.";Classification='Review first';CanRecycle=$can;CanSelect=$can;Action='Recycle reviewed folder';Recommendation='Inspect contents. Keep it or explicitly recycle this entire folder.';Program=$p;Fingerprint=$hash;RequiresExplicitSelection=$true})
        }
        foreach($hiveName in @('CurrentUser','LocalMachine')){foreach($viewName in @('Registry64','Registry32')){
            if($hiveName -eq 'CurrentUser' -and $viewName -eq 'Registry32'){continue} # App-specific HKCU Software keys are shared between views.
            $base=$null
            try{$base=[Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::$hiveName,[Microsoft.Win32.RegistryView]::$viewName)
                foreach($path in @(Get-ResidueRegistryPaths $p)){
                    $id="$hiveName\$viewName\$path";if($seen.ContainsKey($id)){continue}
                    $key=$base.OpenSubKey($path,$false);if(-not $key){continue}
                    try{$snapshot=Get-RegistryTreeSnapshot $key;$hash=Get-RegistrySnapshotHash $snapshot}finally{$key.Dispose()}
                    $seen[$id]=$true;$can=($hiveName -eq 'CurrentUser' -and $p.Kind -eq 'Desktop' -and (Test-ExclusiveRegistryResidue $path $p $Installed))
                    $results.Add([pscustomobject]@{Selected=$false;Kind='Registry residue';Path=$id;Bytes=0;Size='Registry';LastWriteUtc='';Target='';Evidence="Exact app-specific key matches removed $($p.Name). Shared publisher roots are excluded.";Classification='Review first';CanRecycle=$false;CanSelect=$can;Action=$(if($can){'Back up and remove key'}else{'Inspect only - machine key'});Recommendation='Keep or explicitly back up and remove. Registry keys cannot go to Recycle Bin.';Program=$p;Fingerprint=$hash;RequiresExplicitSelection=$true})
                }
            }catch{Write-Verbose $_.Exception.Message}finally{if($base){$base.Dispose()}}
        }}
    }
    return @($results.ToArray()|Select-Object -First $MaximumFindings)
}

function Invoke-ReviewedResidueRemoval {
    [CmdletBinding(SupportsShouldProcess,ConfirmImpact='High')]param($Finding,[string]$HistoryDirectory)
    $installed=@(Get-InstalledPrograms)
    $warnings=@(Get-InventoryWarnings|Where-Object{$_ -notlike 'Microsoft Store*' -or $Finding.Program.Kind -eq 'Store'})
    if($warnings.Count -or -not(Test-RecordedRegistrationAbsent $Finding.Program $installed)){throw 'Program absence is unverified. Refresh inventory; keep this item for now.'}
    if($Finding.Kind -eq 'Reviewed app folder'){
        if(-not(Test-ExclusiveResiduePath $Finding.Path $Finding.Program $installed)){throw 'Folder is shared, linked, outside supported roots, or still belongs to an installed program.'}
        $state=Get-ResidueTreeState $Finding.Path;if($state.Hash -ne $Finding.Fingerprint){throw 'Folder contents changed. Scan again before removal.'}
        if(-not $PSCmdlet.ShouldProcess($Finding.Path,'Recycle reviewed app folder including its retained data')){return}
        Write-MaintenanceAudit $HistoryDirectory ([pscustomobject]@{When=[datetime]::UtcNow.ToString('o');Action='Reviewed folder recycle requested';Path=$Finding.Path;Fingerprint=$state.Hash})
        Add-Type -AssemblyName Microsoft.VisualBasic
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($Finding.Path,[Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,[Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin,[Microsoft.VisualBasic.FileIO.UICancelOption]::ThrowException)
        $gone=-not [IO.Directory]::Exists($Finding.Path)
        Write-MaintenanceAudit $HistoryDirectory ([pscustomobject]@{When=[datetime]::UtcNow.ToString('o');Action='Reviewed folder recycle result';Path=$Finding.Path;VerifiedAbsent=$gone})
        return [pscustomobject]@{Success=$gone;Message='Folder sent to Recycle Bin.'}
    }
    if($Finding.Kind -ne 'Registry residue' -or $Finding.Path -notmatch '^CurrentUser\\(Registry32|Registry64)\\(.+)$'){throw 'Only exact app-specific current-user registry residues can be removed.'}
    $viewName=$matches[1];$subkey=$matches[2]
    if(-not(Test-ExclusiveRegistryResidue $subkey $Finding.Program $installed)){throw 'Registry path is outside the approved app-specific scope or may be shared.'}
    $base=[Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::CurrentUser,[Microsoft.Win32.RegistryView]::$viewName)
    try{
        $key=$base.OpenSubKey($subkey,$false);if(-not $key){throw 'Registry key already disappeared.'}
        try{$snapshot=Get-RegistryTreeSnapshot $key;Assert-RegistryBackupNode $snapshot;$hash=Get-RegistrySnapshotHash $snapshot}finally{$key.Dispose()}
        if($hash -ne $Finding.Fingerprint){throw 'Registry data changed. Scan again.'}
        if(-not $PSCmdlet.ShouldProcess($Finding.Path,'Back up then remove this exact registry subtree')){return}
        $backupDir=Join-Path $HistoryDirectory 'Registry-Backups';[void][IO.Directory]::CreateDirectory($backupDir)
        $backup=Join-Path $backupDir ([guid]::NewGuid().ToString('N')+'.json')
        $record=[pscustomobject]@{Hive='CurrentUser';View=$viewName;SubKey=$subkey;Snapshot=$snapshot;Fingerprint=$hash}
        $json=$record|ConvertTo-Json -Depth 80
        [IO.File]::WriteAllText($backup,$json,[Text.UTF8Encoding]::new($false))
        if((Get-RegistrySnapshotHash (([IO.File]::ReadAllText($backup)|ConvertFrom-Json).Snapshot)) -ne $hash){throw 'Registry backup verification failed. Key retained.'}
        Write-MaintenanceAudit $HistoryDirectory ([pscustomobject]@{When=[datetime]::UtcNow.ToString('o');Action='Registry removal requested';Path=$Finding.Path;Backup=$backup})
        $base.DeleteSubKeyTree($subkey,$false)
        Write-MaintenanceAudit $HistoryDirectory ([pscustomobject]@{When=[datetime]::UtcNow.ToString('o');Action='Registry key removed';Path=$Finding.Path;Backup=$backup})
        return [pscustomobject]@{Success=$true;Message="Registry key removed. Restore backup: $backup"}
    }finally{$base.Dispose()}
}

function Restore-ResidueRegistryBackup {
    [CmdletBinding(SupportsShouldProcess,ConfirmImpact='High')]param([Parameter(Mandatory)][string]$BackupPath)
    $record=Get-Content -Raw -LiteralPath $BackupPath|ConvertFrom-Json
    if($record.Hive -ne 'CurrentUser' -or $record.View -notin @('Registry32','Registry64') -or $record.SubKey -notmatch '^Software\\[^\\]+(?:\\[^\\]+)?$' -or $record.SubKey -match '(?i)^Software\\(Classes|Microsoft|Policies|Windows)(\\|$)'){throw 'Unsupported backup scope.'}
    if((Get-RegistrySnapshotHash $record.Snapshot) -ne $record.Fingerprint){throw 'Backup fingerprint mismatch.'}
    Assert-RegistryBackupNode $record.Snapshot
    $base=[Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::CurrentUser,[Microsoft.Win32.RegistryView]::$($record.View))
    try{
        $existing=$base.OpenSubKey($record.SubKey);if($existing){$existing.Dispose();throw 'A key already exists at this path. Restore refuses to overwrite it.'}
        if(-not $PSCmdlet.ShouldProcess($record.SubKey,'Restore backed-up registry subtree')){return}
        $root=$base.CreateSubKey($record.SubKey)
        try{Restore-RegistryNode $root $record.Snapshot}finally{$root.Dispose()}
    }finally{$base.Dispose()}
}
function Assert-RegistryBackupNode($Node,[int]$Depth=0,$Budget=$null){
    if($null -eq $Budget){$Budget=[pscustomobject]@{Count=0}};$Budget.Count++
    if($Depth -gt 20 -or $Budget.Count -gt 2000){throw 'Backup exceeds supported size/depth.'}
    if($Depth -gt 0 -and (-not $Node.Name -or $Node.Name -match '[\\/\x00]')){throw 'Invalid nested registry key name.'}
    foreach($v in $Node.Values){$Budget.Count++;if($Budget.Count -gt 2000 -or $v.Kind -notin @('String','ExpandString','Binary','DWord','QWord','MultiString','None')){throw 'Unsupported registry value type or size.'}}
    foreach($child in $Node.Children){Assert-RegistryBackupNode $child ($Depth+1) $Budget}
}
function Restore-RegistryNode($Key,$Node){
    foreach($v in $Node.Values){$kind=[Microsoft.Win32.RegistryValueKind]::$($v.Kind);$value=$v.Value
        switch($kind){'Binary'{$value=[byte[]]$value};'None'{$value=[byte[]]$value};'DWord'{$value=[int]$value};'QWord'{$value=[long]$value};'MultiString'{$value=[string[]]$value}}
        $Key.SetValue($v.Name,$value,$kind)
    }
    foreach($child in $Node.Children){$keyChild=$Key.CreateSubKey($child.Name);try{Restore-RegistryNode $keyChild $child}finally{$keyChild.Dispose()}}
}
Export-ModuleMember -Function Get-NaturalVersionKey,Add-ProgramRecommendations,Get-ProgramTableRows,Find-ProgramResidues,Invoke-ReviewedResidueRemoval,Restore-ResidueRegistryBackup,Get-ResidueTreeState,Test-ExclusiveResiduePath,Test-RecordedRegistrationAbsent,Get-ResidueRegistryPaths,Get-RegistryTreeSnapshot,Get-RegistrySnapshotHash
