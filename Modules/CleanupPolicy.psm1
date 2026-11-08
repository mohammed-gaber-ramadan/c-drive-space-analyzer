#requires -Version 5.1
Import-Module (Join-Path $PSScriptRoot 'ProgramMaintenance.psm1')

function Get-ApprovedCleanupRoots {
    $roots=[Collections.Generic.List[string]]::new()
    foreach($relative in @('Temp','CrashDumps','npm-cache','pip\Cache','Microsoft\OneDrive\logs','Google\DriveFS\Logs')){
        $roots.Add((Join-Path $env:LOCALAPPDATA $relative))
    }
    $roots.Add((Join-Path $env:APPDATA 'npm-cache'))
    foreach($app in @('Asana','Slack','Canva','Code','Cursor','Televzr Light')){
        foreach($cache in @('Cache','Code Cache','GPUCache')){$roots.Add((Join-Path (Join-Path $env:APPDATA $app) $cache))}
    }
    return $roots.ToArray()
}

function Test-ApprovedCleanupRoot([string]$Path) {
    try{
        $full=Get-LocalPath $Path
        if(-not(Test-NoReparseAncestor $full)){return $false}
        foreach($root in @(Get-ApprovedCleanupRoots)){if($full.Equals($root.TrimEnd('\'),[StringComparison]::OrdinalIgnoreCase)){return $true}}
        return $false
    }catch{return $false}
}
Export-ModuleMember -Function Test-ApprovedCleanupRoot,Get-ApprovedCleanupRoots
