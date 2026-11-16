#requires -Version 5.1
# Per-user data folder, the one authoritative settings model, and the one-time migration from the app folder (1.6.6).
#
# Data folder: $env:CDSA_DATA_ROOT when set (tests, isolated self-tests), otherwise %LOCALAPPDATA%\CDriveSpaceAnalyzer.
# Every entry point (WPF UI, CLI engine, workers, scheduled monitor) resolves paths through Get-CdsaPaths, so they all
# read and write the same place. Layout:
#   <root>\Settings.json              shared settings (scan preferences, shared warnings, retention)
#   <root>\Maintenance-Settings.json  maintenance limits (unchanged keys)
#   <root>\History\                   snapshots, quiet settings/state, Keep decisions, inventories, audits, registry backups
#   <root>\Reports\                   the app's own report folders
#   <root>\Migration\Migration.json   migration record; Backup-<timestamp>\ holds an untouched copy of the legacy data
#
# Migration copies, verifies (length + SHA-256) and never deletes or edits the source. It never overwrites an existing
# file in the data folder and never follows links. Conflicting customized thresholds are kept for a one-time choice.
Set-StrictMode -Version Latest

$script:SettingsSchemaVersion=2
# Definitions: the single source of defaults, ranges and labels. Group drives the Settings page sections.
$script:SettingDefinitions=@(
    [pscustomobject]@{Key='DefaultMinimumSizeMB';Group='Scan';Label='Minimum folder size to report';Unit='MB';Type='Int';Default=100;Min=1;Max=102400;ZeroAllowed=$false;Help='Folders smaller than this are not listed in a full scan.'}
    [pscustomobject]@{Key='DefaultScanDepth';Group='Scan';Label='Drill-down depth';Unit='levels';Type='Int';Default=3;Min=1;Max=5;ZeroAllowed=$false;Help='How many folder levels a full scan opens below the profile areas.'}
    [pscustomobject]@{Key='LargeFileMB';Group='Scan';Label='Large-file size';Unit='MB';Type='Int';Default=1024;Min=1;Max=1048576;ZeroAllowed=$false;Help='Files at least this size are listed as large files.'}
    [pscustomobject]@{Key='LargestFiles';Group='Scan';Label='Large files to list';Unit='files';Type='Int';Default=50;Min=10;Max=500;ZeroAllowed=$false;Help='How many of the largest files a full scan lists.'}
    [pscustomobject]@{Key='LowFreeSpaceGB';Group='Warnings';Label='Critical free space below';Unit='GB';Type='Number';Default=10;Min=1;Max=999;ZeroAllowed=$false;Help='Drive cards show Critical, and Today and quiet monitoring alert, below this free space.'}
    [pscustomobject]@{Key='LowFreeWarningGB';Group='Warnings';Label='Low free space below';Unit='GB';Type='Number';Default=20;Min=1;Max=1000;ZeroAllowed=$false;Help='Drive cards show Low below this free space. Must be higher than the critical value.'}
    [pscustomobject]@{Key='LogWarningGB';Group='Warnings';Label='Log folder warning at';Unit='GB';Type='Number';Default=1;Min=1;Max=1000;ZeroAllowed=$false;Help='Log folders at least this large are flagged in scans, Today and monitoring.'}
    [pscustomobject]@{Key='CacheWarningGB';Group='Warnings';Label='Cache or temp warning at';Unit='GB';Type='Number';Default=2;Min=1;Max=1000;ZeroAllowed=$false;Help='Cache and temporary folders at least this large are flagged.'}
    [pscustomobject]@{Key='GrowthWarningGB';Group='Warnings';Label='Growth warning at';Unit='GB';Type='Number';Default=1;Min=1;Max=1000;ZeroAllowed=$false;Help='A location that grew by at least this much since the last check is flagged.'}
    [pscustomobject]@{Key='GrowthWarningPercent';Group='Warnings';Label='Growth warning at';Unit='%';Type='Int';Default=100;Min=1;Max=10000;ZeroAllowed=$false;Help='Full scans also flag a location that grew by at least this percentage.'}
    [pscustomobject]@{Key='SnapshotsRetained';Group='Retention';Label='Scan snapshots to keep';Unit='snapshots';Type='Int';Default=60;Min=5;Max=1000;ZeroAllowed=$true;Help='Older scan snapshots are removed. 0 keeps all.'}
    [pscustomobject]@{Key='ReportsRetainedPerKind';Group='Retention';Label='Report folders to keep per kind';Unit='folders';Type='Int';Default=30;Min=5;Max=1000;ZeroAllowed=$true;Help='Older report folders of each kind are removed. 0 keeps all.'}
)
# Legacy (1.5.x) Settings.json keys that carry a user preference into the new model.
$script:LegacySettingAliases=@{LargeFolderMB='DefaultMinimumSizeMB';ScanDepth='DefaultScanDepth'}
# Legacy defaults used to decide whether a legacy value was customized.
$script:LegacySettingDefaults=@{LargeFolderMB=100;ScanDepth=3;LargeFileMB=1024;LargestFiles=50;LogWarningGB=1;CacheWarningGB=2;GrowthWarningGB=1;GrowthWarningPercent=100;LowFreeSpaceGB=10;SnapshotsRetained=60;ReportsRetainedPerKind=30}
# Shared thresholds also held by legacy History\Quiet-Settings.json (Today and quiet monitoring).
$script:LegacyQuietThresholds=@{LowFreeGB='LowFreeSpaceGB';LogWarningGB='LogWarningGB';CacheWarningGB='CacheWarningGB';GrowthWarningGB='GrowthWarningGB'}
$script:LegacyQuietDefaults=@{LowFreeGB=10;LogWarningGB=1;CacheWarningGB=2;GrowthWarningGB=1}
# The app's own report folder names (same patterns as HistoryRetention.psm1).
$script:ReportFolderPattern='^(Scan-\d{8}-\d{6}|Companion-\d{8}-\d{6}-\d{3}|Maintenance-\d{8}-\d{6}-\d{3}|Cleanup-\d{8}-\d{6}-\d{3})$'

function Get-CdsaDataRoot {
    $override=$env:CDSA_DATA_ROOT
    if($override){if(-not [IO.Path]::IsPathRooted($override)){throw "CDSA_DATA_ROOT must be an absolute path (got '$override')."};return [IO.Path]::GetFullPath($override).TrimEnd('\')}
    if(-not $env:LOCALAPPDATA){throw 'LOCALAPPDATA is not set; the per-user data folder cannot be resolved.'}
    return (Join-Path $env:LOCALAPPDATA 'CDriveSpaceAnalyzer')
}

function Get-CdsaPaths {
    param([string]$DataRoot)
    if(-not $DataRoot){$DataRoot=Get-CdsaDataRoot}
    return [pscustomobject]@{
        DataRoot=$DataRoot;History=(Join-Path $DataRoot 'History');Reports=(Join-Path $DataRoot 'Reports')
        Settings=(Join-Path $DataRoot 'Settings.json');MaintenanceSettings=(Join-Path $DataRoot 'Maintenance-Settings.json')
        Migration=(Join-Path $DataRoot 'Migration');MigrationRecord=(Join-Path (Join-Path $DataRoot 'Migration') 'Migration.json')
        # While this file exists, automatic pruning of snapshots and report folders is paused (HistoryRetention.psm1):
        # the earlier retention preference could not be recovered and nothing has replaced it yet.
        RetentionHold=(Join-Path (Join-Path $DataRoot 'Migration') 'Retention-Hold.json')
    }
}

function Get-CdsaSettingDefinitions { return @($script:SettingDefinitions) }

function New-CdsaDefaultSettings {
    $o=[ordered]@{};foreach($d in $script:SettingDefinitions){$o[$d.Key]=$d.Default};return [pscustomobject]$o
}

function ConvertTo-CdsaSettingValue {
    # Parses one value against its definition. Returns @{Ok;Value;Message}. Text and numbers are both accepted.
    param($Definition,$Raw)
    $text=[string]$Raw;$text=$text.Trim()
    if($text -eq ''){return @{Ok=$false;Value=$null;Message='Enter a value.'}}
    $culture=[Globalization.CultureInfo]::InvariantCulture
    if($Definition.Type -eq 'Int'){
        $n=0;if(-not [int]::TryParse($text,[Globalization.NumberStyles]::Integer,$culture,[ref]$n)){return @{Ok=$false;Value=$null;Message='Enter a whole number.'}}
        $v=[double]$n
    }else{
        $n=0.0;if(-not [double]::TryParse($text,[Globalization.NumberStyles]::Float,$culture,[ref]$n) -or [double]::IsNaN($n) -or [double]::IsInfinity($n)){return @{Ok=$false;Value=$null;Message=$(if($text -match '^\d+,\d+$'){'Use a dot for decimals, for example 12.5.'}else{'Enter a number.'})}}
        $v=[math]::Round($n,1);if([math]::Abs($n-$v) -gt 1e-9){return @{Ok=$false;Value=$null;Message='Use at most one decimal place.'}}
    }
    if($Definition.ZeroAllowed -and $v -eq 0){return @{Ok=$true;Value=$(if($Definition.Type -eq 'Int'){[int]0}else{[double]0});Message=''}}
    if($v -lt $Definition.Min -or $v -gt $Definition.Max){
        $range="$($Definition.Min) to $($Definition.Max)";if($Definition.ZeroAllowed){$range="0 (keep all) or $range"}
        return @{Ok=$false;Value=$null;Message="Enter $range $($Definition.Unit)."}
    }
    if($Definition.Type -eq 'Int'){return @{Ok=$true;Value=[int]$v;Message=''}}
    return @{Ok=$true;Value=[double]$v;Message=''}
}

function ConvertFrom-CdsaStoredValue {
    # Reads a value stored by an earlier version or edited by hand. A number outside today's range is moved to the
    # nearest allowed value (earlier versions clamped retention to 5-1000 rather than rejecting it, so an old
    # "keep 2000 snapshots" must not become the default 60 and prune history). Returns @{Ok;Value;Adjusted;Message}.
    param($Definition,$Raw)
    $r=ConvertTo-CdsaSettingValue $Definition $Raw
    if($r.Ok){return @{Ok=$true;Value=$r.Value;Adjusted=$false;Message=''}}
    $n=0.0
    if(-not [double]::TryParse(([string]$Raw).Trim(),[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$n) -or [double]::IsNaN($n) -or [double]::IsInfinity($n)){return @{Ok=$false;Value=$null;Adjusted=$false;Message=$r.Message}}
    $v=[math]::Max([double]$Definition.Min,[math]::Min([double]$Definition.Max,$n))
    $v=if($Definition.Type -eq 'Int'){[int][math]::Round($v)}else{[double][math]::Round($v,1)}
    return @{Ok=$true;Value=$v;Adjusted=$true;Message="adjusted to $v, the nearest allowed value"}
}

function Test-CdsaSettings {
    # Validates a full set of values (object or hashtable keyed by setting). Returns a list of @{Key;Message} errors and
    # the parsed values. Cross-field rule: the low (warning) free-space value must be higher than the critical one.
    param([Parameter(Mandatory)]$Values)
    $errors=[Collections.Generic.List[object]]::new();$parsed=[ordered]@{}
    foreach($d in $script:SettingDefinitions){
        $raw=$null
        if($Values -is [Collections.IDictionary]){if($Values.Contains($d.Key)){$raw=$Values[$d.Key]}}elseif($Values.PSObject.Properties[$d.Key]){$raw=$Values.($d.Key)}
        $r=ConvertTo-CdsaSettingValue $d $raw
        if($r.Ok){$parsed[$d.Key]=$r.Value}else{$errors.Add([pscustomobject]@{Key=$d.Key;Message=$r.Message})}
    }
    if($parsed.Contains('LowFreeSpaceGB') -and $parsed.Contains('LowFreeWarningGB') -and $parsed['LowFreeWarningGB'] -le $parsed['LowFreeSpaceGB']){
        $errors.Add([pscustomobject]@{Key='LowFreeWarningGB';Message="Must be higher than the critical value ($($parsed['LowFreeSpaceGB']) GB)."})
    }
    return [pscustomobject]@{Valid=($errors.Count -eq 0);Errors=@($errors);Values=[pscustomobject]$parsed}
}

function Read-CdsaSettings {
    # Effective settings from a Settings.json. Missing or invalid keys use defaults in memory; the file is never rewritten
    # here. Legacy 1.5.x files are read through their aliases. Returns Values plus file status for the Settings page.
    param([string]$Path)
    if(-not $Path){$Path=(Get-CdsaPaths).Settings}
    $values=New-CdsaDefaultSettings;$exists=[IO.File]::Exists($Path);$readable=$true;$issues=[Collections.Generic.List[string]]::new();$loaded=$null
    if($exists){try{$loaded=[IO.File]::ReadAllText($Path)|ConvertFrom-Json;if($null -eq $loaded -or $loaded -isnot [pscustomobject]){throw 'not a JSON object'}}catch{$readable=$false;$loaded=$null;$issues.Add("Settings.json could not be read; defaults are in use and the file is kept as it is. $($_.Exception.Message)")}}
    if($loaded){
        foreach($alias in $script:LegacySettingAliases.GetEnumerator()){if($loaded.PSObject.Properties[$alias.Key] -and -not $loaded.PSObject.Properties[$alias.Value]){$loaded|Add-Member -NotePropertyName $alias.Value -NotePropertyValue $loaded.($alias.Key)}}
        foreach($d in $script:SettingDefinitions){
            if(-not $loaded.PSObject.Properties[$d.Key]){continue}
            $r=ConvertFrom-CdsaStoredValue $d $loaded.($d.Key)
            if($r.Ok){$values.($d.Key)=$r.Value;if($r.Adjusted){$issues.Add("$($d.Label): stored value '$($loaded.($d.Key))' is outside the allowed range and is used as $($r.Value). Save to keep it.")}}else{$issues.Add("$($d.Label): stored value '$($loaded.($d.Key))' is not valid ($($r.Message)); the default $($d.Default) is in use.")}
        }
        if($values.LowFreeWarningGB -le $values.LowFreeSpaceGB){$issues.Add("Low free space ($($values.LowFreeWarningGB) GB) is not above critical ($($values.LowFreeSpaceGB) GB); the drive cards treat both as critical until this is corrected.")}
    }
    return [pscustomobject]@{Path=$Path;Exists=$exists;Readable=$readable;Values=$values;Issues=@($issues)}
}

function Write-CdsaJsonAtomic {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)]$Value)
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Path)))
    $temp=$Path+'.'+[guid]::NewGuid().ToString('N')+'.new'
    [IO.File]::WriteAllText($temp,(ConvertTo-Json -InputObject $Value -Depth 10),[Text.UTF8Encoding]::new($false))
    if([IO.File]::Exists($Path)){[IO.File]::Replace($temp,$Path,($Path+'.previous'))}else{[IO.File]::Move($temp,$Path)}
}

function Save-CdsaSettings {
    # Validates, then writes Settings.json atomically (temp file + Replace, keeping Settings.json.previous). An existing
    # file that cannot be read is first kept as Settings.unreadable-<timestamp>.json, so nothing is silently lost.
    # Writes only settings: never touches monitoring, history, backups or Keep decisions.
    # -ReleaseRetentionHold: these values state the retention policy (the owner's Save on the Settings page, or settings
    # recovered from the earlier file the hold names), so automatic pruning may resume. Nothing else releases a hold.
    param([Parameter(Mandatory)]$Values,[string]$Path,[string]$AppVersion='',[switch]$ReleaseRetentionHold)
    if(-not $Path){$Path=(Get-CdsaPaths).Settings}
    $check=Test-CdsaSettings $Values
    if(-not $check.Valid){throw ('Settings were not saved: '+(@($check.Errors|ForEach-Object{"$($_.Key): $($_.Message)"}) -join '; '))}
    if([IO.File]::Exists($Path)){
        $state=Read-CdsaSettings $Path
        if(-not $state.Readable){Copy-Item -LiteralPath $Path -Destination ($Path -replace '\.json$',('.unreadable-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'.json'))}
    }
    $doc=[ordered]@{SchemaVersion=$script:SettingsSchemaVersion;AppVersion=$AppVersion;SavedAtUtc=[datetime]::UtcNow.ToString('o')}
    foreach($p in $check.Values.PSObject.Properties){$doc[$p.Name]=$p.Value}
    Write-CdsaJsonAtomic $Path ([pscustomobject]$doc)
    if($ReleaseRetentionHold){
        $hold=Join-Path (Join-Path (Split-Path ([IO.Path]::GetFullPath($Path)) -Parent) 'Migration') 'Retention-Hold.json'
        if([IO.File]::Exists($hold)){[IO.File]::Delete($hold)}
    }
    return $check.Values
}

function Get-CdsaFileHash([string]$Path){
    $sha=[Security.Cryptography.SHA256]::Create();$fs=[IO.File]::OpenRead($Path)
    try{return [BitConverter]::ToString($sha.ComputeHash($fs)).Replace('-','')}finally{$fs.Dispose();$sha.Dispose()}
}

function Get-CdsaLegacyItems {
    # Files under a legacy app folder that belong to the app's data, with their relative destination. Links (files or
    # folders with the reparse attribute) are never followed or copied; self-test leftovers are skipped.
    param([Parameter(Mandatory)][string]$SourceRoot)
    $items=[Collections.Generic.List[object]]::new();$skipped=[Collections.Generic.List[string]]::new()
    foreach($name in @('Settings.json','Maintenance-Settings.json')){
        $p=Join-Path $SourceRoot $name
        if([IO.File]::Exists($p)){if(([IO.File]::GetAttributes($p) -band [IO.FileAttributes]::ReparsePoint) -ne 0){$skipped.Add("$name (link)")}else{$items.Add([pscustomobject]@{Source=$p;Relative=$name;Kind='Settings'})}}
    }
    foreach($area in @('History','Reports')){
        $top=Join-Path $SourceRoot $area;if(-not [IO.Directory]::Exists($top)){continue}
        if(([IO.File]::GetAttributes($top) -band [IO.FileAttributes]::ReparsePoint) -ne 0){$skipped.Add("$area (link)");continue}
        $stack=[Collections.Generic.Stack[string]]::new();$stack.Push($top)
        while($stack.Count){
            $dir=$stack.Pop()
            foreach($entry in [IO.Directory]::GetFileSystemEntries($dir)){
                $rel=$entry.Substring($SourceRoot.TrimEnd('\').Length+1);$attr=[IO.File]::GetAttributes($entry)
                if(($attr -band [IO.FileAttributes]::ReparsePoint) -ne 0){$skipped.Add("$rel (link)");continue}
                if(($attr -band [IO.FileAttributes]::Directory) -ne 0){
                    $leaf=[IO.Path]::GetFileName($entry)
                    if($dir -eq $top -and $area -eq 'History' -and $leaf -like 'Companion-Test-*'){$skipped.Add("$rel (self-test data)");continue}
                    if($dir -eq $top -and $area -eq 'Reports' -and $leaf -notmatch $script:ReportFolderPattern){$skipped.Add("$rel (not an app report folder)");continue}
                    $stack.Push($entry);continue
                }
                if($area -eq 'Reports' -and $dir -eq $top){$skipped.Add("$rel (loose file in Reports)");continue}
                $items.Add([pscustomobject]@{Source=$entry;Relative=$rel;Kind=$area})
            }
        }
    }
    return [pscustomobject]@{Items=@($items);Skipped=@($skipped)}
}

function Copy-CdsaVerified {
    # Copies one file and verifies length and SHA-256. Never overwrites: an existing destination is left as it is
    # (identical -> 'Identical', different -> 'KeptExisting').
    param([string]$Source,[string]$Destination)
    $srcHash=Get-CdsaFileHash $Source
    if([IO.File]::Exists($Destination)){if((Get-CdsaFileHash $Destination) -eq $srcHash){return 'Identical'};return 'KeptExisting'}
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Destination))
    $temp=$Destination+'.'+[guid]::NewGuid().ToString('N')+'.copy'
    [IO.File]::Copy($Source,$temp,$false)
    if((Get-CdsaFileHash $temp) -ne $srcHash -or ([IO.FileInfo]$temp).Length -ne ([IO.FileInfo]$Source).Length){[IO.File]::Delete($temp);throw "Copy verification failed for $Source"}
    [IO.File]::Move($temp,$Destination)
    try{[IO.File]::SetLastWriteTimeUtc($Destination,[IO.File]::GetLastWriteTimeUtc($Source))}catch{}
    return 'Copied'
}

function Read-CdsaJsonOrNull([string]$Path){try{if([IO.File]::Exists($Path)){$o=[IO.File]::ReadAllText($Path)|ConvertFrom-Json;if($o -is [pscustomobject]){return $o}}}catch{};return $null}

function Get-CdsaRetentionHold {
    # The retention hold, or $null when there is none. A hold file that exists but cannot be read still counts as a
    # hold (pruning checks only that the file exists), with a generic reason, so the Settings page always explains it.
    param([string]$DataRoot)
    $path=(Get-CdsaPaths $DataRoot).RetentionHold
    if(-not [IO.File]::Exists($path)){return $null}
    $h=Read-CdsaJsonOrNull $path
    $field={param($name)if($h -and $h.PSObject.Properties[$name] -and $h.$name){[string]$h.$name}else{$null}}
    $reason=& $field 'Reason';if(-not $reason){$reason='The earlier settings could not be recovered.'}
    $state=& $field 'State';if(-not $state){$state='Unknown'}
    return [pscustomobject]@{Reason=$reason;Source=(& $field 'Source');State=$state;Path=$path}
}

function Get-CdsaSettingCandidates {
    # Customized values for shared and other settings found in a legacy folder, by setting key.
    # SettingsState: None (no file), Read, Unreadable (could not be opened, e.g. in use) or Malformed (opened, not valid).
    # Notes say only what actually happened (-SettingsBackedUp: a verified backup copy of Settings.json exists).
    param([string]$SourceRoot,[string]$SourceLabel,[bool]$SettingsBackedUp=$false)
    $found=@{};$notes=[Collections.Generic.List[string]]::new();$settingsState='None'
    $add={param($key,$value,$origin) $d=$script:SettingDefinitions|Where-Object Key -eq $key|Select-Object -First 1;$r=ConvertFrom-CdsaStoredValue $d $value
        if(-not $r.Ok){$notes.Add("$origin $key = '$value' was not imported ($($r.Message)); it is kept in the backup.");return}
        if($r.Adjusted){$notes.Add("$origin $key = '$value' was outside today's range and was $($r.Message).")}
        if(-not $found.ContainsKey($key)){$found[$key]=[Collections.Generic.List[object]]::new()};$found[$key].Add([pscustomobject]@{Origin=$origin;Value=$r.Value})}
    $settingsPath=Join-Path $SourceRoot 'Settings.json'
    if([IO.File]::Exists($settingsPath)){
        $s=$null;$raw=$null
        try{$raw=[IO.File]::ReadAllText($settingsPath);$settingsState='Read'}catch{$settingsState='Unreadable'}
        if($settingsState -eq 'Read'){try{$s=$raw|ConvertFrom-Json;if($s -isnot [pscustomobject]){throw 'not a JSON object'}}catch{$s=$null;$settingsState='Malformed'}}
        if($settingsState -eq 'Unreadable'){$notes.Add("$SourceLabel Settings.json could not be opened (it may be in use, or access was denied). It was not copied or imported and is unchanged in $SourceRoot. It is read again at the next start, or with Retry on the Settings page.")}
        elseif($settingsState -eq 'Malformed'){$notes.Add("$SourceLabel Settings.json is not valid settings data and was not imported; it is unchanged in $SourceRoot."+$(if($SettingsBackedUp){' A verified copy is in the migration backup.'}else{' It could not be backed up.'}))}
        else{foreach($name in $script:LegacySettingDefaults.Keys){
            if(-not $s.PSObject.Properties[$name]){continue}
            $key=if($script:LegacySettingAliases.ContainsKey($name)){$script:LegacySettingAliases[$name]}else{$name}
            $num=0.0;$isDefault=([double]::TryParse([string]$s.$name,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$num) -and $num -eq [double]$script:LegacySettingDefaults[$name])
            if(-not $isDefault){& $add $key $s.$name 'Full-scan settings'}
        }
        if($s.PSObject.Properties['LowFreeWarningGB']){& $add 'LowFreeWarningGB' $s.LowFreeWarningGB 'Full-scan settings'}}
    }
    $quietPath=Join-Path $SourceRoot 'History\Quiet-Settings.json'
    if([IO.File]::Exists($quietPath)){
        $q=Read-CdsaJsonOrNull $quietPath
        if($null -eq $q){$notes.Add("$SourceLabel Quiet-Settings.json could not be read; it is copied as it is.")}
        else{foreach($pair in $script:LegacyQuietThresholds.GetEnumerator()){
            if(-not $q.PSObject.Properties[$pair.Key]){continue}
            $num=0.0;$isDefault=([double]::TryParse([string]$q.($pair.Key),[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$num) -and $num -eq [double]$script:LegacyQuietDefaults[$pair.Key])
            if(-not $isDefault){& $add $pair.Value $q.($pair.Key) 'Today and monitoring settings'}
        }}
    }
    return [pscustomobject]@{Found=$found;Notes=@($notes);SettingsState=$settingsState}
}

function Invoke-CdsaMigration {
    # Copies a legacy app folder's data into the data folder. -Automatic runs once (skipped when a migration record
    # exists); without it (manual import of an earlier app folder) it always runs and appends to the record.
    # Steps: back up -> copy and verify -> merge settings (conflicts kept for a choice) -> write the record last.
    # -SettingsRetry: a retry after the earlier Settings.json could not be read. Everything else was already copied and
    # backed up, so only Settings.json is backed up again (repeated starts while it stays locked add no full copies).
    param([Parameter(Mandatory)][string]$SourceRoot,[string]$DataRoot,[switch]$Automatic,[string]$AppVersion='',[switch]$SettingsRetry)
    $paths=Get-CdsaPaths $DataRoot;$SourceRoot=[IO.Path]::GetFullPath($SourceRoot).TrimEnd('\')
    $sha=[Security.Cryptography.SHA256]::Create();try{$hash=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($paths.DataRoot.ToLowerInvariant()))).Replace('-','').Substring(0,16)}finally{$sha.Dispose()}
    $mutex=New-Object Threading.Mutex($false,"Local\CDSA-Data-$hash");$owned=$false
    try{
        try{$owned=$mutex.WaitOne(60000)}catch [Threading.AbandonedMutexException]{$owned=$true}
        if(-not $owned){throw 'Another process is migrating the data folder; try again in a moment.'}
        $record=Read-CdsaJsonOrNull $paths.MigrationRecord
        if($Automatic -and $record){return $record}
        # Read inside the mutex: another process may have resolved the hold while this one waited.
        $hold=Get-CdsaRetentionHold $paths.DataRoot
        if($SettingsRetry -and -not $hold){return $record}
        $fromHoldSource=[bool]($hold -and $hold.Source -and $hold.Source.TrimEnd('\') -ieq $SourceRoot)
        if($SourceRoot -ieq $paths.DataRoot -or $paths.DataRoot.StartsWith($SourceRoot+'\',[StringComparison]::OrdinalIgnoreCase) -or $SourceRoot.StartsWith($paths.DataRoot+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'The source folder must be separate from the data folder.'}
        foreach($d in @($paths.DataRoot,$paths.History,$paths.Reports,$paths.Migration)){[void][IO.Directory]::CreateDirectory($d)}
        $stamp=Get-Date -Format 'yyyyMMdd-HHmmss-fff'
        $legacy=Get-CdsaLegacyItems $SourceRoot
        $results=[Collections.Generic.List[object]]::new();$backupRoot=$null
        # 1. Backup: an untouched, verified copy of the legacy settings and History (Reports stay in place as they are).
        $toBackup=@($legacy.Items|Where-Object{$_.Kind -ne 'Reports' -and (-not $SettingsRetry -or $_.Relative -eq 'Settings.json')})
        # One file that cannot be read (locked, access denied) never stops the rest: it is recorded as failed and the
        # app still starts. A later Import from the same folder retries it (everything else is then already identical).
        $failed=[Collections.Generic.List[object]]::new()
        if($toBackup.Count){$backupRoot=Join-Path $paths.Migration "Backup-$stamp";foreach($i in $toBackup){try{[void](Copy-CdsaVerified $i.Source (Join-Path $backupRoot $i.Relative))}catch{$failed.Add([pscustomobject]@{Relative=$i.Relative;Step='Backup';Error=$_.Exception.Message})}}}
        # 2. Live copy into the data folder (History, Reports, Maintenance-Settings.json). Settings.json is merged below.
        # A settings retry copies nothing else: that was done by the run that created the hold.
        foreach($i in @($legacy.Items|Where-Object{$_.Relative -ne 'Settings.json' -and -not $SettingsRetry})){
            try{$outcome=Copy-CdsaVerified $i.Source (Join-Path $paths.DataRoot $i.Relative)}catch{$outcome='Failed';$failed.Add([pscustomobject]@{Relative=$i.Relative;Step='Copy';Error=$_.Exception.Message})}
            $results.Add([pscustomobject]@{Relative=$i.Relative;Outcome=$outcome})
        }
        # 3. Settings: carry customized values; conflicting values are kept for a one-time choice.
        $current=Read-CdsaSettings $paths.Settings;$values=$current.Values
        $settingsBackedUp=[bool]($backupRoot -and @($toBackup|Where-Object Relative -eq 'Settings.json').Count -and -not @($failed|Where-Object Relative -eq 'Settings.json').Count)
        $candidates=Get-CdsaSettingCandidates $SourceRoot 'The earlier' $settingsBackedUp
        $conflicts=[Collections.Generic.List[object]]::new();$applied=[Collections.Generic.List[object]]::new()
        foreach($key in @($candidates.Found.Keys|Sort-Object)){
            $options=[Collections.Generic.List[object]]::new()
            $def=$script:SettingDefinitions|Where-Object Key -eq $key|Select-Object -First 1
            if($current.Exists -and $current.Readable -and $values.$key -ne $def.Default){$options.Add([pscustomobject]@{Origin='Current settings';Value=$values.$key})}
            foreach($c in $candidates.Found[$key]){if(-not @($options|Where-Object{$_.Value -eq $c.Value}).Count){$options.Add($c)}}
            if($options.Count -eq 1){$values.$key=$options[0].Value;$applied.Add([pscustomobject]@{Key=$key;Value=$options[0].Value;Origin=$options[0].Origin})}
            elseif($options.Count -gt 1){$values.$key=$options[0].Value;$conflicts.Add([pscustomobject]@{Key=$key;Label=$def.Label;Unit=$def.Unit;Options=@($options);Provisional=$options[0].Value;Resolved=$false;Choice=$null})}
        }
        # A carried value can break the warning > critical rule; keep the critical value and raise the warning value.
        if($values.LowFreeWarningGB -le $values.LowFreeSpaceGB){$old=$values.LowFreeWarningGB;$values.LowFreeWarningGB=[math]::Min(1000,[double]$values.LowFreeSpaceGB*2);$applied.Add([pscustomobject]@{Key='LowFreeWarningGB';Value=$values.LowFreeWarningGB;Origin="Adjusted from $old so it stays above the critical value"})}
        $settingsOutcome='Unchanged';$holdReason=$null
        # The earlier retention preference (and the other earlier settings) are unknown when the earlier Settings.json
        # could not be opened or parsed and the data folder has no readable settings of its own. Then nothing is saved
        # (defaults must not pose as the recovered preference) and pruning is paused until the next successful read or
        # the owner's explicit save. A readable Settings.json already in the data folder stays in charge.
        # While a hold exists, only a successful read of the Settings.json it names (or the owner's Save) ends it: a
        # missing file, another folder's import, Reset or a conflict choice never save values that would end it.
        $holdNotes=[Collections.Generic.List[string]]::new()
        $newHold={param($state)
            $reason=if($state -eq 'Unreadable'){"The earlier Settings.json in $SourceRoot could not be opened (it may be in use)."}else{"The earlier Settings.json in $SourceRoot is not valid settings data."}
            Write-CdsaJsonAtomic $paths.RetentionHold ([pscustomobject]@{Reason=$reason;Source=$SourceRoot;State=$state;SinceUtc=[datetime]::UtcNow.ToString('o')});return $reason}
        if($hold -and -not ($fromHoldSource -and $candidates.SettingsState -eq 'Read')){
            if($fromHoldSource){
                $settingsOutcome='Deferred'
                if($candidates.SettingsState -in @('Unreadable','Malformed')){$holdReason=& $newHold $candidates.SettingsState}
                else{$holdReason=$hold.Reason;$holdNotes.Add("The earlier Settings.json is no longer in $SourceRoot, so the earlier limits cannot be recovered. Save your settings on the Settings page to decide them yourself.")}
            }else{
                $settingsOutcome='NotApplied';$holdReason=$hold.Reason
                if($candidates.SettingsState -ne 'None'){$holdNotes.Add("Settings from this folder were not applied, because the earlier settings from $($hold.Source) are still unresolved. Import this folder again after that, or save your settings on the Settings page.")}
            }
        }elseif($candidates.SettingsState -in @('Unreadable','Malformed') -and -not ($current.Exists -and $current.Readable)){
            $settingsOutcome='Deferred';$holdReason=& $newHold $candidates.SettingsState
        }elseif(-not $current.Exists -or $applied.Count -or $conflicts.Count -or $fromHoldSource){
            if($current.Exists -and -not $current.Readable){$settingsOutcome='KeptUnreadable';if($hold){$holdReason=$hold.Reason}}
            else{[void](Save-CdsaSettings $values $paths.Settings $AppVersion -ReleaseRetentionHold:$fromHoldSource);$settingsOutcome=$(if($current.Exists){'Merged'}else{'Created'})}
        }
        # 4. Record (written last: a crash before this point makes the next start repeat the steps; copies are idempotent).
        if($backupRoot -and -not [IO.Directory]::Exists($backupRoot)){$backupRoot=$null}
        $kind=if($Automatic){'Automatic'}elseif($SettingsRetry){'Settings retry'}else{'Manual import'}
        $entry=[pscustomobject]@{Source=$SourceRoot;Kind=$kind;CompletedAtUtc=[datetime]::UtcNow.ToString('o');Backup=$backupRoot
            Copied=@($results|Where-Object Outcome -eq 'Copied').Count;Identical=@($results|Where-Object Outcome -eq 'Identical').Count;KeptExisting=@($results|Where-Object Outcome -eq 'KeptExisting'|ForEach-Object Relative)
            Skipped=@($legacy.Skipped);Failed=@($failed);Retry=[bool]$SettingsRetry;Settings=$settingsOutcome;SettingsState=$candidates.SettingsState;SettingsBackedUp=$settingsBackedUp
            Complete=($failed.Count -eq 0 -and $settingsOutcome -ne 'Deferred');RetentionHold=[bool]$holdReason;Applied=@($applied);Notes=@(@($candidates.Notes)+@($holdNotes))}
        $allConflicts=[Collections.Generic.List[object]]::new()
        # An earlier open choice for the same setting keeps its options; new values are added to it, never dropped.
        if($record -and $record.PSObject.Properties['Conflicts']){foreach($c in @($record.Conflicts)){
            $same=@($conflicts|Where-Object Key -eq $c.Key)|Select-Object -First 1
            if($c.Resolved -or -not $same){$allConflicts.Add($c);continue}
            foreach($o in @($c.Options)){if(-not @($same.Options|Where-Object{$_.Value -eq $o.Value}).Count){$same.Options=@($same.Options)+$o}}
        }}
        foreach($c in $conflicts){$allConflicts.Add($c)}
        $runs=@();if($record -and $record.PSObject.Properties['Runs']){$runs=@($record.Runs)}
        # A retry that is still deferred replaces the previous deferred retry of the same folder, so repeated starts
        # while the file stays in use do not grow the record.
        if($SettingsRetry -and $settingsOutcome -eq 'Deferred' -and $runs.Count){$prev=$runs[-1]
            if($prev.PSObject.Properties['Kind'] -and $prev.Kind -eq 'Settings retry' -and $prev.Settings -eq 'Deferred' -and $prev.Source -ieq $SourceRoot){$runs=@($runs|Select-Object -First ($runs.Count-1))}}
        $newRecord=[pscustomobject]@{SchemaVersion=1;DataRoot=$paths.DataRoot;Runs=@($runs+$entry);Conflicts=@($allConflicts)}
        Write-CdsaJsonAtomic $paths.MigrationRecord $newRecord
        return $newRecord
    }finally{if($owned){$mutex.ReleaseMutex()};$mutex.Dispose()}
}

function Initialize-CdsaData {
    # Called by every entry point. Creates the data folder and runs the one-time automatic migration from the app
    # folder. Safe to call repeatedly and from several processes (mutex; record written last).
    # -NoMigration (isolated self-tests): record that nothing was imported, so the app folder's data is never copied.
    param([Parameter(Mandatory)][string]$AppDirectory,[string]$AppVersion='',[switch]$NoMigration)
    # Never stops the app from starting: a migration problem is returned as MigrationError (shown on the Settings page)
    # and the steps are repeated at the next start, because the record is written only when they finish.
    $paths=Get-CdsaPaths
    foreach($d in @($paths.DataRoot,$paths.History,$paths.Reports)){[void][IO.Directory]::CreateDirectory($d)}
    $migrationError=$null
    if(-not [IO.File]::Exists($paths.MigrationRecord)){
        try{
            # A data folder that is the app folder itself (a portable layout chosen with CDSA_DATA_ROOT) has nothing to import.
            if([IO.Path]::GetFullPath($AppDirectory).TrimEnd('\') -ieq $paths.DataRoot){$NoMigration=$true}
            if($NoMigration){Write-CdsaJsonAtomic $paths.MigrationRecord ([pscustomobject]@{SchemaVersion=1;DataRoot=$paths.DataRoot;Runs=@();Conflicts=@();Note='Isolated or portable data folder; nothing was imported.'})}
            else{[void](Invoke-CdsaMigration -SourceRoot $AppDirectory -Automatic -AppVersion $AppVersion)}
        }catch{$migrationError="Earlier data could not be copied yet: $($_.Exception.Message) It will be tried again at the next start."}
    }elseif(-not $NoMigration -and [IO.File]::Exists($paths.RetentionHold)){
        # An earlier migration could not open the earlier settings (in use): read them again at every start until that
        # works. A file that is not valid settings data does not heal by itself; it is retried from the Settings page.
        try{$hold=Get-CdsaRetentionHold $paths.DataRoot
            if($hold.State -eq 'Unreadable' -and $hold.Source -and [IO.File]::Exists((Join-Path $hold.Source 'Settings.json'))){[void](Invoke-CdsaMigration -SourceRoot $hold.Source -AppVersion $AppVersion -SettingsRetry)}}
        catch{$migrationError="Earlier settings could not be read again yet: $($_.Exception.Message) It will be tried again at the next start."}
    }
    $paths|Add-Member -NotePropertyName MigrationError -NotePropertyValue $migrationError
    return $paths
}

function Get-CdsaMigrationStatus {
    param([string]$DataRoot)
    $paths=Get-CdsaPaths $DataRoot;$record=Read-CdsaJsonOrNull $paths.MigrationRecord;$hold=Get-CdsaRetentionHold $paths.DataRoot
    $holdText=$null
    if($hold){
        $advice=if($hold.State -eq 'Unreadable'){'Close the program using the file and restart (or use Retry)'}elseif($hold.State -eq 'Malformed'){'Repair or replace that file and use Retry'}else{'Use Retry'}
        $holdText="Migration is incomplete. $($hold.Reason) Automatic removal of old snapshots and report folders is paused, so nothing imported is lost. $advice, or save your settings on this page to decide the limits yourself. "
    }
    if(-not $record){return [pscustomobject]@{Migrated=$false;Summary=$holdText+'No migration has run yet.';Pending=@();Record=$null;Hold=$hold}}
    $pending=@($record.Conflicts|Where-Object{-not $_.Resolved})
    if(-not @($record.Runs).Count){return [pscustomobject]@{Migrated=$true;Summary=$holdText+'This data folder is isolated (self-test) or is the app folder itself; nothing was imported.';Pending=$pending;Record=$record;Hold=$hold}}
    $last=@($record.Runs)[-1]
    $when=([datetime]$last.CompletedAtUtc).ToLocalTime().ToString('g')
    $backupFailed=@(@($last.Failed)|Where-Object{$_.Step -eq 'Backup'})
    if($last.Kind -eq 'Settings retry'){
        $summary="Earlier settings last tried again from $($last.Source) on $when"
        if($last.Backup){$summary+='; a verified backup copy of that Settings.json was made'}
    }else{
        $summary="Last $($last.Kind.ToLowerInvariant()) from $($last.Source) on ${when}: $($last.Copied) file(s) copied, $($last.Identical) already present"
        if(@($last.KeptExisting).Count){$summary+=", $(@($last.KeptExisting).Count) kept as they were in the data folder"}
        if($last.Backup -and $backupFailed.Count){$summary+=". The original data is unchanged; a backup copy was made, but $($backupFailed.Count) file(s) could not be backed up"}
        elseif($last.Backup){$summary+='. The original data is unchanged and a verified backup copy was made'}
        elseif($backupFailed.Count){$summary+=". The original data is unchanged; no backup copy could be made"}else{$summary+='. Nothing needed copying'}
    }
    $summary+='.'
    # Settings.json under a hold is explained by the hold message (and retried by Retry), not by Import.
    $otherFailed=@();if($last.PSObject.Properties['Failed']){$otherFailed=@(@($last.Failed)|Where-Object{-not ($hold -and $_.Relative -eq 'Settings.json')})}
    if($otherFailed.Count){$summary+=" $($otherFailed.Count) file(s) could not be copied ($((@($otherFailed)|Select-Object -First 3|ForEach-Object Relative) -join ', ')); close the program using them and use Import from the same folder to retry."}
    foreach($a in @($last.Applied|Where-Object{$_.Origin -like 'Adjusted*'})){$summary+=" $($a.Key) was set to $($a.Value) ($($a.Origin.ToLowerInvariant()))."}
    if($pending.Count){$summary+=" $($pending.Count) setting(s) need your choice."}
    if($last.PSObject.Properties['Notes']){foreach($n in @($last.Notes|Where-Object{$_ -like 'Settings from this folder were not applied*' -or $_ -like 'The earlier Settings.json is no longer*'})){$summary+=" $n"}}
    return [pscustomobject]@{Migrated=$true;Summary=$holdText+$summary;Pending=$pending;Record=$record;Hold=$hold}
}

function Resolve-CdsaSettingConflict {
    # Applies the owner's one-time choice for a conflicting migrated setting and marks it resolved.
    param([Parameter(Mandatory)][string]$Key,[Parameter(Mandatory)]$Value,[string]$DataRoot,[string]$AppVersion='')
    $paths=Get-CdsaPaths $DataRoot;$record=Read-CdsaJsonOrNull $paths.MigrationRecord
    if(-not $record){throw 'There is no migration record.'}
    $conflict=@($record.Conflicts|Where-Object{$_.Key -eq $Key -and -not $_.Resolved})|Select-Object -First 1
    if(-not $conflict){throw "No open choice for $Key."}
    if(-not @($conflict.Options|Where-Object{$_.Value -eq $Value}).Count){throw "$Value is not one of the offered values for $Key."}
    $values=(Read-CdsaSettings $paths.Settings).Values;$values.$Key=$Value;$note=$null
    # Keep the warning > critical rule: a chosen critical value at or above the warning value raises the warning value.
    if($values.LowFreeWarningGB -le $values.LowFreeSpaceGB){$old=$values.LowFreeWarningGB;$values.LowFreeWarningGB=[math]::Min(1000,[double]$values.LowFreeSpaceGB*2);$note="Low free space was raised from $old to $($values.LowFreeWarningGB) GB so it stays above the critical value."}
    [void](Save-CdsaSettings $values $paths.Settings $AppVersion)
    $conflict.Resolved=$true;$conflict.Choice=$Value
    if($note){$conflict|Add-Member -NotePropertyName Note -NotePropertyValue $note -Force}
    Write-CdsaJsonAtomic $paths.MigrationRecord $record
    return $note
}

Export-ModuleMember -Function Get-CdsaDataRoot,Get-CdsaPaths,Get-CdsaSettingDefinitions,New-CdsaDefaultSettings,ConvertTo-CdsaSettingValue,ConvertFrom-CdsaStoredValue,Test-CdsaSettings,Read-CdsaSettings,Save-CdsaSettings,Write-CdsaJsonAtomic,Get-CdsaFileHash,Get-CdsaLegacyItems,Invoke-CdsaMigration,Initialize-CdsaData,Get-CdsaMigrationStatus,Get-CdsaRetentionHold,Resolve-CdsaSettingConflict
