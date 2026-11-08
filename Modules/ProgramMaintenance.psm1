#requires -Version 5.1
Set-StrictMode -Version Latest

function Get-Field($Object, [string]$Name, $Default = '') {
    if ($null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name]) { return $Object.$Name }
    return $Default
}

function Get-LocalPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'An empty path is not allowed.' }
    $expanded = [Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"'))
    if ($expanded -notmatch '^[A-Za-z]:\\' -or $expanded.StartsWith('\\')) { throw 'Only absolute local drive paths are supported.' }
    $full = [IO.Path]::GetFullPath($expanded).TrimEnd('\')
    if ($full.Length -le 3 -or $full.Substring(2).Contains(':')) { throw 'Drive roots and alternate data streams are not supported.' }
    return $full
}

function Test-PathInside([string]$Path, [string]$Root) {
    return $Path.StartsWith(($Root.TrimEnd('\') + '\'), [StringComparison]::OrdinalIgnoreCase)
}

function Test-NoReparseAncestor([string]$Path) {
    try {
        $current = Get-LocalPath $Path
        while ($current -and $current.Length -gt 3) {
            if (Test-Path -LiteralPath $current) {
                if (([IO.File]::GetAttributes($current) -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
            }
            $current = [IO.Path]::GetDirectoryName($current)
        }
        return $true
    } catch { return $false }
}

function Format-MaintenanceSize([int64]$Bytes) {
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    return ('{0:N1} MB' -f ($Bytes / 1MB))
}

function Convert-ProgramRecord($Record, [string]$Id, [string]$Scope) {
    $name = [string](Get-Field $Record 'DisplayName')
    if (-not $name -or (Get-Field $Record 'SystemComponent' 0) -eq 1 -or (Get-Field $Record 'ParentKeyName')) { return }
    $location = [string](Get-Field $Record 'InstallLocation')
    $drive = 'Unknown'; $locationState = 'Not supplied'; $normal = ''
    if ($location) { try { $normal = Get-LocalPath $location; $drive = [IO.Path]::GetPathRoot($normal); $locationState = if ([IO.Directory]::Exists($normal)) { 'Present' } else { 'Not accessible / absent' } } catch { $locationState = 'Unresolved metadata' } }
    [int64]$reported = 0
    [void][int64]::TryParse([string](Get-Field $Record 'EstimatedSize' 0), [ref]$reported)
    [pscustomobject]@{
        Id=$Id; Name=$name; Version=[string](Get-Field $Record 'DisplayVersion'); Publisher=[string](Get-Field $Record 'Publisher')
        Scope=$Scope; Kind='Desktop'; InstallLocation=$normal; PhysicalDrive=$drive; LocationState=$locationState
        ReportedBytes=($reported * 1KB); ReportedSize=(Format-MaintenanceSize ($reported * 1KB))
        UninstallString=[string](Get-Field $Record 'UninstallString'); ProductCode=($Id -split '\\')[-1]
        WindowsInstaller=((Get-Field $Record 'WindowsInstaller' 0) -eq 1); NoRemove=((Get-Field $Record 'NoRemove' 0) -eq 1)
        Note='Registered size is metadata, not measured C: usage.'
    }
}

function Merge-ProgramRegistrations([object[]]$Programs) {
    $groups=[ordered]@{}
    foreach($program in @($Programs|Sort-Object Id)){
        # Registry32/64 may expose the same physical HKCU key. Keep distinct scopes,
        # versions, product codes, locations and commands as separate installations.
        $leaf=($program.Id -split '\\')[-1]
        $key=(ConvertTo-Json -InputObject @($program.Kind,$program.Scope,$leaf,$program.Name,$program.Version,$program.Publisher,$program.InstallLocation,$program.UninstallString) -Compress).ToLowerInvariant()
        if(-not $groups.Contains($key)){$copy=$program.PSObject.Copy();$copy|Add-Member RegistrationIds @($program.Id) -Force;$groups[$key]=$copy}
        else{$groups[$key].RegistrationIds=@($groups[$key].RegistrationIds)+@($program.Id)}
    }
    return @($groups.Values|Sort-Object Name,Version)
}

function Get-InstalledPrograms {
    [CmdletBinding()]param([switch]$DesktopOnly)
    $rows = [Collections.Generic.List[object]]::new()
    $script:inventoryWarnings=[Collections.Generic.List[string]]::new()
    foreach ($hiveName in @('LocalMachine','CurrentUser')) {
        foreach ($viewName in @('Registry64','Registry32')) {
            $base=$null; $root=$null
            try {
                $hive=[Microsoft.Win32.RegistryHive]::$hiveName; $view=[Microsoft.Win32.RegistryView]::$viewName
                $base=[Microsoft.Win32.RegistryKey]::OpenBaseKey($hive,$view)
                $root=$base.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',$false)
                if ($null -eq $root) { continue }
                foreach ($keyName in $root.GetSubKeyNames()) {
                    $key=$null
                    try {
                        $key=$root.OpenSubKey($keyName,$false); if ($null -eq $key) { continue }
                        $values=[ordered]@{}
                        foreach($field in @('DisplayName','DisplayVersion','Publisher','InstallLocation','EstimatedSize','UninstallString','WindowsInstaller','SystemComponent','ParentKeyName','NoRemove')) { $values[$field]=$key.GetValue($field) }
                        $row=Convert-ProgramRecord ([pscustomobject]$values) "$hiveName\$viewName\$keyName" $hiveName
                        if($row){$rows.Add($row)}
                    } catch { Write-Verbose $_.Exception.Message } finally { if($key){$key.Dispose()} }
                }
            } catch { $script:inventoryWarnings.Add("Unable to read $hiveName/$viewName program registrations.") } finally { if($root){$root.Dispose()};if($base){$base.Dispose()} }
        }
    }
    if (-not $DesktopOnly -and (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue)) {
        try {
            foreach($p in @(Get-AppxPackage -ErrorAction Stop)) {
                if ((Get-Field $p 'IsFramework' $false) -or (Get-Field $p 'NonRemovable' $false) -or (Get-Field $p 'IsResourcePackage' $false)) { continue }
                $rows.Add([pscustomobject]@{Id=('Appx\'+$p.PackageFullName);PackageFamilyName=[string](Get-Field $p 'PackageFamilyName');Name=$p.Name;Version=[string]$p.Version;Publisher=[string]$p.Publisher;Scope='CurrentUser';Kind='Store';InstallLocation=[string]$p.InstallLocation;PhysicalDrive=[IO.Path]::GetPathRoot($p.InstallLocation);LocationState='Registered';ReportedBytes=0;ReportedSize='Not supplied';UninstallString='';ProductCode='';WindowsInstaller=$false;NoRemove=$false;Note='Use Windows Installed Apps for Store package removal.'})
            }
        } catch { $script:inventoryWarnings.Add('Microsoft Store package inventory was unavailable. Desktop results are still shown.') }
    }
    elseif(-not $DesktopOnly){$script:inventoryWarnings.Add('Microsoft Store package command is unavailable. Desktop results are still shown.')}
    return @(Merge-ProgramRegistrations @($rows|Sort-Object Id -Unique))
}

function Get-InventoryWarnings { return @($script:inventoryWarnings.ToArray()) }

function Get-UninstallPlan {
    [CmdletBinding()]param([Parameter(Mandatory)]$Program)
    $settings = { [pscustomobject]@{Method='Windows Settings';FilePath='ms-settings:appsfeatures';Arguments='';Command='Windows Settings > Apps > Installed apps';Reason='Use Windows to review and remove this application.'} }
    if ($Program.NoRemove -or $Program.Kind -eq 'Store') { return (& $settings) }
    if ($Program.WindowsInstaller -and $Program.ProductCode -match '^\{[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\}$') {
        $exe=Join-Path $env:SystemRoot 'System32\msiexec.exe'
        return [pscustomobject]@{Method='MSI';FilePath=$exe;Arguments="/x $($Program.ProductCode) /norestart";Command="$exe /x $($Program.ProductCode) /norestart";Reason='Interactive Windows Installer removal. Windows may request elevation.'}
    }
    $command=[Environment]::ExpandEnvironmentVariables([string]$Program.UninstallString).Trim();$exe='';$arguments=''
    if ($command -match '^"([A-Za-z]:\\[^"\r\n]+\.exe)"\s*(.*)$') { $exe=$matches[1];$arguments=$matches[2] }
    elseif ($command -match '^([A-Za-z]:\\[^"\r\n]*?\.exe)(?:\s+(.*))?$') { $exe=$matches[1];$arguments=[string]$matches[2] }
    if (-not $exe -or -not [IO.File]::Exists($exe) -or -not (Test-NoReparseAncestor $exe)) { return (& $settings) }
    # Never execute command shells or generic script/DLL hosts from registry metadata.
    if ([IO.Path]::GetFileName($exe) -match '^(cmd|powershell|pwsh|wscript|cscript|rundll32|regsvr32|mshta|msiexec)\.exe$' -or $arguments -match '[\r\n]') { return (& $settings) }
    return [pscustomobject]@{Method='Vendor';FilePath=$exe;Arguments=$arguments;Command=('"'+$exe+'" '+$arguments);Reason='Runs the registered vendor uninstaller with its existing arguments. Windows may request elevation.'}
}

function Write-MaintenanceAudit([string]$HistoryDirectory, $Record) {
    [void][IO.Directory]::CreateDirectory($HistoryDirectory)
    $path=Join-Path $HistoryDirectory 'Maintenance-Audit.jsonl'
    if ((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).Length -ge 5MB) {
        $old=Join-Path $HistoryDirectory 'Maintenance-Audit.previous.jsonl'
        if(Test-Path -LiteralPath $old){[IO.File]::Delete($old)}
        [IO.File]::Move($path,$old)
    }
    [IO.File]::AppendAllText($path, (($Record|ConvertTo-Json -Depth 8 -Compress)+[Environment]::NewLine),[Text.UTF8Encoding]::new($false))
}

function Start-RegisteredUninstall {
    [CmdletBinding(SupportsShouldProcess)]param([Parameter(Mandatory)]$Program,[Parameter(Mandatory)][string]$HistoryDirectory)
    # Re-read registry/package metadata just before launch; do not execute stale report commands.
    $fresh=@(Get-InstalledPrograms | Where-Object Id -eq $Program.Id)
    if($fresh.Count -ne 1){throw 'This registration changed or disappeared. Refresh the program list first.'}
    $plan=Get-UninstallPlan $fresh[0]
    if($plan.Command -ne (Get-UninstallPlan $Program).Command){throw 'The uninstaller changed since preview. Refresh and review it again.'}
    if(-not $PSCmdlet.ShouldProcess($Program.Name,$plan.Command)){return}
    Write-MaintenanceAudit $HistoryDirectory ([pscustomobject]@{When=(Get-Date).ToString('o');Action='Uninstall requested';Program=$fresh[0];Plan=$plan})
    # Persist exact app identity/locations before vendor code changes registrations.
    $context=Join-Path $HistoryDirectory 'Uninstall-Context.json';$contexts=@()
    if(Test-Path -LiteralPath $context){try{$contexts=@(Get-Content -Raw -LiteralPath $context|ConvertFrom-Json)}catch{}}
    $fresh[0]|Add-Member RequestedAtUtc ([datetime]::UtcNow.ToString('o')) -Force
    $contexts=@(@($contexts|Where-Object{$_.Id -ne $fresh[0].Id})+@($fresh[0]))
    ConvertTo-Json -InputObject $contexts -Depth 12|Set-Content -LiteralPath $context -Encoding UTF8
    if($plan.Method -eq 'Windows Settings'){Start-Process $plan.FilePath;return}
    $parameters=@{FilePath=$plan.FilePath;PassThru=$true}
    if($plan.Arguments){$parameters.ArgumentList=$plan.Arguments}
    return Start-Process @parameters
}

function Get-NameKey([string]$Name) { return ($Name.ToLowerInvariant() -replace '[^\p{L}\p{Nd}]','') }

function Get-DisappearedPrograms([object[]]$Previous,[object[]]$Current) {
    $ids=@{};$names=@{}
    foreach($p in $Current){if($p -and $p.PSObject.Properties['Id'] -and $p.PSObject.Properties['Name'] -and $p.Id -and $p.Name){$ids[$p.Id]=$true;$names[(Get-NameKey $p.Name)]=$true}}
    return @($Previous | Where-Object { $_ -and $_.PSObject.Properties['Id'] -and $_.PSObject.Properties['Name'] -and $_.Id -and $_.Name -and -not $ids.ContainsKey($_.Id) -and -not $names.ContainsKey((Get-NameKey $_.Name)) })
}

function Get-MaintenanceFiles {
    param([string[]]$Roots,[int]$Limit=100000,[scriptblock]$Progress={param($count,$path)})
    $stack=[Collections.Generic.Stack[string]]::new();$visited=@{};$count=0;$folderLimit=20000
    foreach($root in $Roots){if([IO.Directory]::Exists($root) -and (Test-NoReparseAncestor $root)){$stack.Push($root)}}
    while($stack.Count -gt 0 -and $count -lt $Limit -and $visited.Count -lt $folderLimit){
        $dir=$stack.Pop();if($visited.ContainsKey($dir)){continue};$visited[$dir]=$true
        try{
            foreach($file in [IO.Directory]::EnumerateFiles($dir)){
                if($count -ge $Limit){break};$count++
                if(($count % 250) -eq 0){& $Progress $count $dir}
                try{if(([IO.File]::GetAttributes($file) -band [IO.FileAttributes]::ReparsePoint) -eq 0){[IO.FileInfo]$file}}catch{}
            }
            foreach($child in [IO.Directory]::EnumerateDirectories($dir)){try{if(([IO.File]::GetAttributes($child) -band [IO.FileAttributes]::ReparsePoint) -eq 0){$stack.Push($child)}}catch{}}
        }catch{Write-Verbose "Skipped inaccessible directory: $dir"}
    }
    & $Progress $count $(if($count -ge $Limit -or $visited.Count -ge $folderLimit){'Configured traversal limit reached; results are partial.'}else{'Traversal finished.'})
}

function Get-ShortcutState([string]$Target) {
    if([string]::IsNullOrWhiteSpace($Target)){return 'Unknown'}
    $targetExpanded=[Environment]::ExpandEnvironmentVariables($Target)
    # Network/removable drives, shell IDs, advertised MSI and Store links are not broken-file evidence.
    if($targetExpanded -notmatch '^[A-Za-z]:\\'){return 'Unknown'}
    try{
        $drive=[IO.DriveInfo][IO.Path]::GetPathRoot($targetExpanded)
        if(-not $drive.IsReady -or $drive.DriveType -ne [IO.DriveType]::Fixed){return 'Unknown'}
        if([IO.File]::Exists($targetExpanded) -or [IO.Directory]::Exists($targetExpanded)){return 'Valid'}
        $parent=[IO.Path]::GetDirectoryName($targetExpanded)
        # Resolve every missing ancestor; permission errors are never treated as absence.
        while($parent -and -not [IO.Directory]::Exists($parent)){$parent=[IO.Path]::GetDirectoryName($parent)}
        if(-not $parent){return 'Unknown'}
        [void][IO.Directory]::GetFileSystemEntries($parent)
        try{[void][IO.File]::GetAttributes($targetExpanded);return 'Valid'}
        catch [IO.FileNotFoundException]{return 'Missing'}
        catch [IO.DirectoryNotFoundException]{return 'Missing'}
        catch{return 'Unknown'}
    }catch{return 'Unknown'}
}

function New-MaintenanceFinding([IO.FileInfo]$File,[string]$Kind,[string]$Evidence,[string]$Target='') {
    [pscustomobject]@{Selected=$false;Kind=$Kind;Path=$File.FullName;Bytes=[int64]$File.Length;Size=(Format-MaintenanceSize $File.Length);LastWriteUtc=$File.LastWriteTimeUtc.ToString('o');Target=$Target;Evidence=$Evidence;Classification='Review first';CanRecycle=$true;Recommendation='Review this file, then send it to Recycle Bin if no longer needed.'}
}

function Find-MaintenanceCandidates {
    [CmdletBinding()]param([object[]]$Programs=@(),[object[]]$RemovedPrograms=@(),[string]$FormerProgramName='',[int]$MinimumAgeDays=14,[int]$MaxFiles=100000,[int]$MaxFindings=2000,[string[]]$TempRoots=@(),[string[]]$ShortcutRoots=@(),[string[]]$DataRoots=@(),[scriptblock]$Progress={param($count,$path)})
    if(-not $TempRoots){$TempRoots=@((Join-Path $env:LOCALAPPDATA 'Temp'))}
    if(-not $ShortcutRoots){$ShortcutRoots=@([Environment]::GetFolderPath('Desktop'),[Environment]::GetFolderPath('StartMenu'),[Environment]::GetFolderPath('CommonStartMenu'),[Environment]::GetFolderPath('CommonDesktopDirectory'))}
    if(-not $DataRoots){$DataRoots=@($env:LOCALAPPDATA,$env:APPDATA)}
    $rows=[Collections.Generic.List[object]]::new();$seen=@{};$cutoff=[datetime]::UtcNow.AddDays(-[Math]::Max(1,$MinimumAgeDays))
    foreach($f in (Get-MaintenanceFiles $TempRoots $MaxFiles $Progress)){
        if($rows.Count -ge $MaxFindings){break}
        if($f.LastWriteTimeUtc -lt $cutoff -and $f.Extension -in @('.tmp','.temp','.log','.dmp') -and -not $seen.ContainsKey($f.FullName)){
            $rows.Add((New-MaintenanceFinding $f 'Old temporary file' "In a temporary root; last modified more than $MinimumAgeDays days ago."));$seen[$f.FullName]=$true
        }
    }
    $shell=$null
    try{
        $shell=New-Object -ComObject WScript.Shell
        foreach($f in (Get-MaintenanceFiles $ShortcutRoots $MaxFiles $Progress)){
            if($rows.Count -ge $MaxFindings){break};if($f.Extension -ne '.lnk' -or $seen.ContainsKey($f.FullName)){continue}
            $link=$null
            try{$link=$shell.CreateShortcut($f.FullName);$target=[string]$link.TargetPath
                if((Get-ShortcutState $target) -eq 'Missing'){$rows.Add((New-MaintenanceFinding $f 'Broken shortcut' 'The shortcut target is missing on an available fixed local drive.' $target));$seen[$f.FullName]=$true}
            }catch{Write-Verbose $_.Exception.Message}finally{if($link){[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($link)}}
        }
    }finally{if($shell){[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)}}
    $activeNames=@{};foreach($p in $Programs){$activeNames[(Get-NameKey $p.Name)]=$true}
    # Exact names only. Absence of a registration is evidence for review, never proof of disposable data.
    foreach($root in $DataRoots){
        if(-not(Test-NoReparseAncestor $root)){continue}
        try{foreach($dir in [IO.Directory]::EnumerateDirectories($root)){
            if($rows.Count -ge $MaxFindings){break};if(-not(Test-NoReparseAncestor $dir)){continue}
            $leaf=[IO.Path]::GetFileName($dir);$key=Get-NameKey $leaf
            if($key.Length -lt 4 -or $key -in @('microsoft','google','apple','adobe','packages','programs','temp','cache','docker','wsl') -or $activeNames.ContainsKey($key)){continue}
            $match=@($RemovedPrograms|Where-Object{(Get-NameKey $_.Name) -eq $key})
            $evidence=''
            if($match.Count -gt 0){$evidence="Exact folder name matches a previously registered program now absent: $($match[0].Name). It may contain retained user data."}
            elseif($FormerProgramName -and $key -eq (Get-NameKey $FormerProgramName)){$evidence='Exact folder name matches the former program name you supplied. No matching active registration was found; ownership is unverified.'}
            if($evidence){$rows.Add([pscustomobject]@{Selected=$false;Kind='Possible uninstall leftover';Path=$dir;Bytes=0;Size='Not measured';LastWriteUtc='';Target='';Evidence=$evidence;Classification='Review first';CanRecycle=$false;Recommendation='Open and inspect this folder. Saved data and shared components must be retained; it is excluded from bulk removal.'})}
        }}catch{Write-Verbose $_.Exception.Message}
    }
    return $rows.ToArray()
}

function Test-MaintenanceCandidate {
    param($Finding,[int]$MinimumAgeDays=14)
    try{
        $path=Get-LocalPath $Finding.Path
        if(-not $Finding.CanRecycle -or -not [IO.File]::Exists($path) -or -not(Test-NoReparseAncestor $path)){return $false}
        $file=[IO.FileInfo]$path
        if($file.Length -ne [int64]$Finding.Bytes -or $file.LastWriteTimeUtc.ToString('o') -ne $Finding.LastWriteUtc){return $false}
        if($Finding.Kind -eq 'Old temporary file'){
            return ((Test-PathInside $path (Join-Path $env:LOCALAPPDATA 'Temp')) -and $file.Extension -in @('.tmp','.temp','.log','.dmp') -and $file.LastWriteTimeUtc -lt [datetime]::UtcNow.AddDays(-$MinimumAgeDays))
        }
        if($Finding.Kind -eq 'Broken shortcut' -and $file.Extension -eq '.lnk'){
            $allowed=$false;foreach($root in @([Environment]::GetFolderPath('Desktop'),[Environment]::GetFolderPath('StartMenu'),[Environment]::GetFolderPath('CommonStartMenu'),[Environment]::GetFolderPath('CommonDesktopDirectory'))){if($root -and (Test-PathInside $path $root)){$allowed=$true}}
            if(-not $allowed){return $false}
            $shell=$null;$link=$null
            try{$shell=New-Object -ComObject WScript.Shell;$link=$shell.CreateShortcut($path);return ([string]$link.TargetPath -eq $Finding.Target -and (Get-ShortcutState $link.TargetPath) -eq 'Missing')}
            finally{if($link){[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($link)};if($shell){[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)}}
        }
        return $false
    }catch{return $false}
}

function Move-MaintenanceItemToRecycleBin {
    [CmdletBinding(SupportsShouldProcess,ConfirmImpact='High')]param([Parameter(Mandatory)]$Finding,[Parameter(Mandatory)][string]$HistoryDirectory,[int]$MinimumAgeDays=14)
    if(-not(Test-MaintenanceCandidate $Finding $MinimumAgeDays)){throw 'This item changed, is outside the supported roots, or needs manual review. Scan again.'}
    if(-not $PSCmdlet.ShouldProcess($Finding.Path,'Send reviewed file to Recycle Bin')){return}
    # Audit intent before mutation; never fall back to permanent deletion.
    Write-MaintenanceAudit $HistoryDirectory ([pscustomobject]@{When=(Get-Date).ToString('o');Action='Recycle requested';Path=$Finding.Path;Bytes=$Finding.Bytes;Evidence=$Finding.Evidence})
    Add-Type -AssemblyName Microsoft.VisualBasic
    [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($Finding.Path,[Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,[Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin,[Microsoft.VisualBasic.FileIO.UICancelOption]::ThrowException)
    $gone=-not [IO.File]::Exists($Finding.Path)
    Write-MaintenanceAudit $HistoryDirectory ([pscustomobject]@{When=(Get-Date).ToString('o');Action='Recycle result';Path=$Finding.Path;VerifiedAbsent=$gone;Bytes=$Finding.Bytes})
    return $gone
}

Export-ModuleMember -Function Get-InstalledPrograms,Merge-ProgramRegistrations,Get-InventoryWarnings,Convert-ProgramRecord,Get-UninstallPlan,Start-RegisteredUninstall,Get-DisappearedPrograms,Find-MaintenanceCandidates,Test-MaintenanceCandidate,Move-MaintenanceItemToRecycleBin,Write-MaintenanceAudit,Test-NoReparseAncestor,Get-LocalPath,Test-PathInside,Get-ShortcutState
