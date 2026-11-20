#requires -Version 5.1
# Likely app behind a growing location (1.7, increment 3). A labelled INFERENCE shown beside, never inside, the measured growth.
#
# Input: a growth row (only its Path is read) and app-to-location associations. The associations are the ones App storage already
# uses (Get-AppStorageLocations in StorageCompanion.psm1) for each program in the saved program inventory; nothing new is collected.
# Output: Attributed {App, Evidence, Kind} or Unknown with a reason. Pure over its inputs apart from one read-only link check
# (Test-NoReparseAncestor); nothing is written, moved, renamed or deleted, and links are never followed.
#
# Matching rules (documented in the PR, tested in Tests\Test-GrowthAttribution.ps1):
#  1. A location matches an association when its normalized path equals the association root or lies inside it, compared by whole
#     path segments (drive-letter path, case-insensitive, / and a trailing \ ignored; ...\Foo never matches ...\Foobar). A location
#     that is a PARENT of a root is not matched: it holds more than that app's data.
#  2. Only two association bases are strong enough to name an app: Known (App storage's fixed list of application profiles) and
#     Package (a registered Store package family folder). Name / Publisher (a folder that merely has the app's name) are never
#     enough, and Install (a registered installation folder, which App storage itself marks "may be shared") is treated as shared.
#  3. Attributed only when exactly ONE program has a strong claim and no OTHER program has any claim (strong or weak) on the location.
#     Another program's claim means Ambiguous. Only weak claims: Install -> Shared, otherwise NameOnly. No claim -> Unmapped.
#  4. A location, or an association root, that is or sits under a link (junction, symlink, cloud placeholder) is not used: the
#     location is Linked (not checked), a linked root drops out. Nothing is guessed from a folder name alone.
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ProgramMaintenance.psm1')
Import-Module (Join-Path $PSScriptRoot 'StorageCompanion.psm1')
Import-Module (Join-Path $PSScriptRoot 'TopGrowers.psm1')    # Get-GrowthPathKey: the same path normalization as the growth model

$script:AttributionMaxPrograms=3000
$script:AttributionMaxInventoryBytes=64MB
$script:inventoryCache=$null
$script:StrongBasis=@('Known','Package')
$script:BasisText=@{Known='known application profile';Package='Store package folder';Install='registered installation folder';Name='folder with the same name';Publisher='folder with the same publisher and name'}

function Get-AttributionField($Object,[string]$Name){if($null -ne $Object -and $Object -isnot [string] -and $Object.PSObject.Properties[$Name]){return $Object.$Name};return $null}

function Test-KnownProgramName([string]$Name){
    # Whole-name patterns for the programs App storage lists as known profiles (StorageCompanion.psm1 Get-AppStorageLocations).
    return ($Name.Trim() -match '^(?i)(Microsoft OneDrive|OneDrive|Google Drive|Google Drive for desktop|Microsoft Visual Studio Code( \((User|System)\))?|Visual Studio Code( \((User|System)\))?|VS Code|Cursor|OpenAI Codex|Codex)$')
}
function Get-ProgramAssociations {
    # Programs (saved inventory records) -> flat association rows {ProgramId, App, Root, Basis}. Uses App storage's own mapping; a program it cannot map is skipped.
    param($Programs,[int]$Max=$script:AttributionMaxPrograms)
    $out=[Collections.Generic.List[object]]::new();$n=0;$incomplete=$false
    foreach($p in @($Programs)){
        if($null -eq $p -or $p -is [string]){continue};$n++;if($n -gt $Max){break}
        try{
            $name=[string](Get-AttributionField $p 'Name');if([string]::IsNullOrWhiteSpace($name)){continue}
            $id=[string](Get-AttributionField $p 'Id');if([string]::IsNullOrWhiteSpace($id)){$id='name:'+$name}
            foreach($l in @(Get-AppStorageLocations $p)){
                $b=Get-AttributionField $l 'Basis'
                # App storage picks its "known profiles" with loose name patterns (e.g. "Visual Studio Code Insiders" also matches). Attribution trusts
                # a Known profile only when the whole program name is the expected one; otherwise it is only a weak, name-like claim.
                if($b -eq 'Known' -and -not (Test-KnownProgramName $name)){$b='KnownLoose'}
                if($b -is [string] -and $b){$out.Add([pscustomobject]@{ProgramId=$id;App=$name.Trim();Root=[string]$l.Path;Basis=$b})}
            }
        }catch{$incomplete=$true}   # a program that could not be mapped might have claimed a folder, so "exactly one program" can no longer be proven
    }
    if($incomplete -or $n -gt $Max){$out.Add([pscustomobject]@{ProgramId='';App='';Root='';Basis='Incomplete'})}
    return $out.ToArray()
}

function Read-LatestProgramInventory {
    # Read-only: the newest saved program inventory (Reports\Maintenance-yyyyMMdd-HHmmss-fff\Maintenance-Results.json).
    # State: Missing | Read | Unreadable (malformed, too large, in use, linked). Reports\ is the app's own folder; a link anywhere is not followed.
    param([Parameter(Mandatory)][string]$ReportsDirectory)
    $none=[pscustomobject]@{State='Missing';Programs=@();TimeText='';Folder=''}
    try{
        if(-not [IO.Directory]::Exists($ReportsDirectory)){return $none}
        if(-not(Test-NoReparseAncestor $ReportsDirectory)){$none.State='Unreadable';return $none}
        $names=@([IO.Directory]::GetDirectories($ReportsDirectory)|ForEach-Object{[IO.Path]::GetFileName($_)}|Where-Object{$_ -match '^Maintenance-\d{8}-\d{6}-\d{3}$'}|Sort-Object -Descending)
        foreach($name in $names){   # newest first; a newer folder without a usable results file falls back to the next one
            $dir=Join-Path $ReportsDirectory $name;$file=Join-Path $dir 'Maintenance-Results.json'
            if(-not [IO.File]::Exists($file)){continue}
            if(([IO.File]::GetAttributes($dir) -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or ([IO.File]::GetAttributes($file) -band [IO.FileAttributes]::ReparsePoint) -ne 0){continue}
            $info=New-Object IO.FileInfo $file;if($info.Length -gt $script:AttributionMaxInventoryBytes){$none.State='Unreadable';continue}
            $cacheKey="$file|$($info.Length)|$($info.LastWriteTimeUtc.Ticks)";if($script:inventoryCache -and $script:inventoryCache.Key -eq $cacheKey){return $script:inventoryCache.Result}   # parsing a large inventory on every visit to Today would be slow
            $doc=$null;try{$doc=[IO.File]::ReadAllText($file)|ConvertFrom-Json}catch{$none.State='Unreadable';continue}
            if($null -eq $doc -or $doc -is [string] -or $doc -is [array] -or -not $doc.PSObject.Properties['Programs']){$none.State='Unreadable';continue}
            $when=[datetime]::MinValue;$text='';if([datetime]::TryParseExact($name.Substring(12,15),'yyyyMMdd-HHmmss',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$when)){$text=$when.ToString('yyyy-MM-dd HH:mm',[Globalization.CultureInfo]::InvariantCulture)}
            $res=[pscustomobject]@{State='Read';Programs=@($doc.Programs);TimeText=$text;Folder=$name};$script:inventoryCache=@{Key=$cacheKey;Result=$res}
            return $res
        }
        return $none
    }catch{$none.State='Unreadable';return $none}
}

function New-AttributionResult([string]$Status,[string]$Reason,[string]$App,[string]$Kind,[string]$Evidence,[string[]]$Apps=@()){
    $label=if($Status -eq 'Attributed'){"Likely app: $App"}else{'Likely app: not named'}
    return [pscustomobject]@{Status=$Status;Reason=$Reason;App=$App;Kind=$Kind;Evidence=$Evidence;Apps=@($Apps);Label=$label}
}

function Get-GrowthAttribution {
    # Pure (plus the injectable link check): one growth row + associations -> Attributed or Unknown. Never changes the row.
    # -LinkCheck takes a path and returns $true when it and its parents are not links (default: Test-NoReparseAncestor).
    param($Row,$Associations,[scriptblock]$LinkCheck={param($p) Test-NoReparseAncestor $p})
    $path=Get-AttributionField $Row 'Path';$key=Get-GrowthPathKey $path
    if($null -eq $key){return New-AttributionResult 'Unknown' 'Unmapped' '' '' 'This location is not a usable drive path, so no app can be matched.'}
    $safe=$false;try{$safe=[bool](& $LinkCheck $path)}catch{$safe=$false}
    if(-not $safe){return New-AttributionResult 'Unknown' 'Linked' '' '' 'This folder, or one of its parents, is a link (junction or symlink). Links are never followed, so no app is named.'}
    $claims=[Collections.Generic.List[object]]::new()
    foreach($a in @($Associations)){
        $rootKey=Get-GrowthPathKey (Get-AttributionField $a 'Root');if($null -eq $rootKey){continue}
        if($key -ne $rootKey -and -not $key.StartsWith($rootKey+'\',[StringComparison]::Ordinal)){continue}   # whole path segments only: ...\FOO never matches ...\FOOBAR
        $safeRoot=$false;try{$safeRoot=[bool](& $LinkCheck ([string](Get-AttributionField $a 'Root')))}catch{$safeRoot=$false}
        if(-not $safeRoot){continue}   # a root that is or sits under a link is dropped, never followed
        $claims.Add([pscustomobject]@{Id=[string](Get-AttributionField $a 'ProgramId');App=[string](Get-AttributionField $a 'App');Root=[string](Get-AttributionField $a 'Root');RootKey=$rootKey;Basis=[string](Get-AttributionField $a 'Basis');Exact=($key -eq $rootKey)})
    }
    if($claims.Count -eq 0){return New-AttributionResult 'Unknown' 'Unmapped' '' '' 'No app is associated with this folder in App storage.'}
    # Associations flagged incomplete (a program could not be mapped, or the list was cut off): uniqueness cannot be proven, so nothing is named.
    $incomplete=@($Associations|Where-Object{(Get-AttributionField $_ 'Basis') -eq 'Incomplete'}).Count -gt 0
    $programs=@($claims|Group-Object Id);$strong=@($claims|Where-Object{$_.Basis -in $script:StrongBasis});$strongIds=@($strong|ForEach-Object Id|Select-Object -Unique)
    if($programs.Count -gt 1){
        $names=@($claims|ForEach-Object App|Select-Object -Unique|Sort-Object);$shown=@($names|Select-Object -First 3)
        return New-AttributionResult 'Unknown' 'Ambiguous' '' '' "More than one program is associated with this folder in App storage ($($shown -join ', ')$(if($names.Count -gt 3){', ...'})), so no single app is named." $names
    }
    if($strongIds.Count -eq 1 -and $incomplete){return New-AttributionResult 'Unknown' 'Incomplete' '' '' 'The program list could not be read completely, so it cannot be shown that only one program is linked to this folder. No app is named.'}
    if($strongIds.Count -eq 1){
        # Most specific strong claim for the one program (longest root) is quoted as the evidence.
        $c=@($strong|Sort-Object @{Expression={$_.RootKey.Length};Descending=$true})[0];$what=$script:BasisText[$c.Basis]
        $ev=if($c.Exact){"This folder is listed as $($c.App)'s data location in App storage ($what). Inferred from the program inventory, not proof."}else{"This folder is inside $($c.Root), which App storage lists as $($c.App)'s data location ($what). Inferred from the program inventory, not proof."}
        return New-AttributionResult 'Attributed' '' $c.App $c.Basis $ev @($c.App)
    }
    $app=[string]$claims[0].App
    if(@($claims|Where-Object{$_.Basis -eq 'Install'}).Count){return New-AttributionResult 'Unknown' 'Shared' '' '' "This folder is inside an installation folder registered by $app. App storage marks such folders as possibly shared, so no app is named." @($app)}
    if(@($claims|Where-Object{$_.Basis -eq 'KnownLoose'}).Count){return New-AttributionResult 'Unknown' 'NameOnly' '' '' "Only a loosely matching program name ($app) points at this folder, which is not enough to name an app." @($app)}
    return New-AttributionResult 'Unknown' 'NameOnly' '' '' "Only a folder with the same name as $app was found. A matching name alone is not enough to name an app." @($app)
}

Export-ModuleMember -Function Get-ProgramAssociations,Read-LatestProgramInventory,Get-GrowthAttribution
