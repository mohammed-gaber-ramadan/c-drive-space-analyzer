#requires -Version 5.1
# C: free-space trend for Today (1.7, increment 1). Built only from measurements the app has already saved:
#  - full-scan snapshots   History\Snapshot-yyyyMMdd-HHmmss.json  (ScannedAt, Drive.Capacity, Drive.Free)
#  - watched-folder checks History\Quiet-State.json               (Current/Previous: CheckedAtUtc, Drive.Capacity, Drive.Free;
#                                                                  History[]: When, Free, AlertCount)
# Both writers measure only C: (scan engine: Win32_LogicalDisk C: / DriveInfo C:\; checks: Get-CompanionDrive).
# Read-only: files are opened for reading only and nothing is written, moved, renamed, deleted or "repaired".
# A record that fails validation is skipped and counted. Gaps are reported as gaps; nothing between two readings is
# interpolated. The change is last valid reading minus first valid reading.
Set-StrictMode -Version Latest

$script:TrendGapDays=7                 # consecutive readings further apart than this are a gap
$script:TrendMaxSnapshotFiles=1000     # bounded: the newest 1000 snapshot files (the retention maximum) are read
$script:TrendSnapshotPattern='^Snapshot-\d{8}-\d{6}\.json$'
$script:TrendSourceOrder=@{'Full scan'=0;'Watched-folder check'=1}
$script:TrendSnapshotCache=@{}

function Format-TrendSize([int64]$Bytes){
    # Same format as the scan reports and the Today results; a nonzero amount below 1 KB is never shown as "0 KB".
    if($Bytes -gt 0 -and $Bytes -lt 1KB){return 'less than 1 KB'}
    if($Bytes -ge 1GB){return ('{0:N2} GB' -f ($Bytes/1GB))}
    if($Bytes -ge 1MB){return ('{0:N1} MB' -f ($Bytes/1MB))}
    return ('{0:N0} KB' -f ($Bytes/1KB))
}
function Get-TrendProperty($Object,[string]$Name){if($null -ne $Object -and $Object -isnot [string] -and $Object.PSObject.Properties[$Name]){return $Object.$Name};return $null}
function Test-TrendHasProperty($Object,[string]$Name){return ($null -ne $Object -and $Object -isnot [string] -and $null -ne $Object.PSObject.Properties[$Name])}

function ConvertTo-TrendBytes($Value){
    # A JSON number that is a whole number >= 0 and fits Int64. Strings, booleans and fractions are not byte counts.
    if($null -eq $Value){return $null}
    if($Value -is [int] -or $Value -is [long]){if([int64]$Value -ge 0){return [int64]$Value};return $null}
    if($Value -is [decimal] -or $Value -is [double]){
        $d=[decimal]0;try{$d=[decimal]$Value}catch{return $null}
        if($d -lt 0 -or $d -ne [decimal]::Truncate($d) -or $d -gt [decimal][int64]::MaxValue){return $null};return [int64]$d
    }
    return $null
}
function ConvertTo-TrendTimeUtc($Value){
    # An ISO 8601 timestamp with an explicit offset or Z (both writers use .ToString('o')). Anything else is ambiguous.
    if($Value -is [datetime]){if($Value.Kind -eq [DateTimeKind]::Unspecified){return $null};return $Value.ToUniversalTime()}
    if($Value -isnot [string]){return $null}
    $s=$Value.Trim();if($s -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})$'){return $null}
    $parsed=[DateTimeOffset]::MinValue
    if(-not [DateTimeOffset]::TryParse($s,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$parsed)){return $null}
    return $parsed.UtcDateTime
}
function Test-TrendDriveIsC($Drive){
    # Records do not normally name their drive (both writers only measure C:). If one does, it must be C:.
    foreach($name in @('Name','DeviceID','DriveLetter','Letter','Root','Drive')){
        if(Test-TrendHasProperty $Drive $name){$v=([string]$Drive.$name).Trim().TrimEnd('\').TrimEnd(':');if($v -ne 'C'){return $false}}
    }
    return $true
}
function New-TrendReading([datetime]$TimeUtc,[int64]$Free,$Capacity,[string]$Source,[string]$Origin){[pscustomobject]@{TimeUtc=$TimeUtc;FreeBytes=$Free;CapacityBytes=$Capacity;Source=$Source;Origin=$Origin}}

function Test-TrendRecord($TimeValue,$FreeValue,$CapacityValue,[datetime]$NowUtc,[ref]$Reason){
    # Shared validation. Returns @{Time;Free;Capacity} or $null with a reason.
    $time=ConvertTo-TrendTimeUtc $TimeValue;if($null -eq $time){$Reason.Value='missing or unreadable time';return $null}
    if($time -gt $NowUtc){$Reason.Value='time in the future';return $null}
    $free=ConvertTo-TrendBytes $FreeValue;if($null -eq $free){$Reason.Value='missing, negative or non-numeric free space';return $null}
    $capacity=ConvertTo-TrendBytes $CapacityValue;if($null -eq $capacity -or $capacity -le 0){$Reason.Value='missing or invalid drive size';return $null}
    if($free -gt $capacity){$Reason.Value='free space larger than the drive';return $null}
    return @{Time=$time;Free=$free;Capacity=$capacity}
}

function ConvertFrom-TrendSnapshot([string]$Name,[string]$Text,[datetime]$NowUtc){
    # One full-scan snapshot file -> one reading, or a skip reason.
    if($Name -notmatch $script:TrendSnapshotPattern){return [pscustomobject]@{Reading=$null;Reason='unexpected file name'}}
    $doc=$null;try{$doc=$Text|ConvertFrom-Json}catch{return [pscustomobject]@{Reading=$null;Reason='malformed JSON'}}
    $drive=Get-TrendProperty $doc 'Drive'
    if($null -eq $drive -or $drive -is [string] -or $drive -is [array]){return [pscustomobject]@{Reading=$null;Reason='no drive measurement'}}
    if(-not(Test-TrendDriveIsC $drive)){return [pscustomobject]@{Reading=$null;Reason='not drive C:'}}
    $reason='';$v=Test-TrendRecord (Get-TrendProperty $doc 'ScannedAt') (Get-TrendProperty $drive 'Free') (Get-TrendProperty $drive 'Capacity') $NowUtc ([ref]$reason)
    if(-not $v){return [pscustomobject]@{Reading=$null;Reason=$reason}}
    return [pscustomobject]@{Reading=(New-TrendReading $v.Time $v.Free $v.Capacity 'Full scan' $Name);Reason=''}
}

function ConvertFrom-TrendQuietState([string]$Text,[datetime]$NowUtc){
    # Quiet-State.json -> readings from Current, Previous and every History entry, plus skip reasons.
    # History entries store no drive size; they are checked against the size recorded by the same file's latest valid
    # check (Current, else Previous). Without one, they cannot be checked and are skipped.
    $readings=[Collections.Generic.List[object]]::new();$skips=[Collections.Generic.List[string]]::new()
    $doc=$null;try{$doc=$Text|ConvertFrom-Json}catch{$skips.Add('malformed JSON');return [pscustomobject]@{Readings=@();Skips=$skips.ToArray()}}
    if($null -eq $doc -or $doc -is [string] -or $doc -is [array]){$skips.Add('unknown file layout');return [pscustomobject]@{Readings=@();Skips=$skips.ToArray()}}
    $capacity=$null
    foreach($part in @('Current','Previous')){
        $check=Get-TrendProperty $doc $part;if($null -eq $check){continue}
        $drive=Get-TrendProperty $check 'Drive'
        if($null -eq $drive -or $drive -is [string] -or $drive -is [array]){$skips.Add('no drive measurement');continue}
        if(-not(Test-TrendDriveIsC $drive)){$skips.Add('not drive C:');continue}
        $reason='';$v=Test-TrendRecord (Get-TrendProperty $check 'CheckedAtUtc') (Get-TrendProperty $drive 'Free') (Get-TrendProperty $drive 'Capacity') $NowUtc ([ref]$reason)
        if(-not $v){$skips.Add($reason);continue}
        if($null -eq $capacity){$capacity=$v.Capacity}
        $readings.Add((New-TrendReading $v.Time $v.Free $v.Capacity 'Watched-folder check' "Quiet-State.json $part"))
    }
    $history=Get-TrendProperty $doc 'History'
    if($null -ne $history){
        $i=0
        foreach($entry in @($history)){
            $i++
            if(-not(Test-TrendHasProperty $entry 'When') -or -not(Test-TrendHasProperty $entry 'Free') -or -not(Test-TrendHasProperty $entry 'AlertCount')){$skips.Add('missing fields');continue}
            if($null -eq $capacity){$skips.Add('no drive size recorded to check against');continue}
            $reason='';$v=Test-TrendRecord $entry.When $entry.Free $capacity $NowUtc ([ref]$reason)
            if(-not $v){$skips.Add($reason);continue}
            $readings.Add((New-TrendReading $v.Time $v.Free $null 'Watched-folder check' "Quiet-State.json History[$i]"))
        }
    }
    return [pscustomobject]@{Readings=$readings.ToArray();Skips=$skips.ToArray()}
}

function Read-FreeSpaceHistory {
    # Read-only collection of saved readings from one History folder. Opens files for reading only; never writes.
    # Links are not followed: a snapshot or state file that is a reparse point is skipped.
    # Skips = records read and found unreliable. NotRead = files not read at all (read limit, link, in use): they are
    # reported separately because nothing is known about them.
    # Snapshots never change once written, so a parsed result is kept in memory per file (path + length + last-write
    # time) and Today does not re-parse every snapshot each time it opens. Quiet-State.json is always read fresh.
    param([Parameter(Mandatory)][string]$HistoryDirectory,[datetime]$NowUtc=[datetime]::UtcNow,[ValidateRange(1,100000)][int]$MaxSnapshotFiles=$script:TrendMaxSnapshotFiles)
    $readings=[Collections.Generic.List[object]]::new();$skips=[Collections.Generic.List[string]]::new();$notRead=[Collections.Generic.List[string]]::new()
    if(-not [IO.Directory]::Exists($HistoryDirectory)){return [pscustomobject]@{Readings=@();Skips=@();NotRead=@()}}
    $files=@([IO.Directory]::GetFiles($HistoryDirectory,'Snapshot-*.json')|Where-Object{[IO.Path]::GetFileName($_) -match $script:TrendSnapshotPattern}|Sort-Object -Descending)
    if($files.Count -gt $MaxSnapshotFiles){for($i=$MaxSnapshotFiles;$i -lt $files.Count;$i++){$notRead.Add('older snapshot beyond the read limit')};$files=@($files|Select-Object -First $MaxSnapshotFiles)}
    $cache=@{}
    foreach($file in $files){
        try{
            $info=New-Object IO.FileInfo $file
            if(($info.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0){$notRead.Add('linked file not followed');continue}
            $key=$info.FullName.ToUpperInvariant()+'|'+$info.Length+'|'+$info.LastWriteTimeUtc.Ticks
            $r=if($script:TrendSnapshotCache.ContainsKey($key)){$script:TrendSnapshotCache[$key]}else{ConvertFrom-TrendSnapshot $info.Name ([IO.File]::ReadAllText($file)) $NowUtc}
            # A reading is re-checked against this call's clock; a future-dated rejection is never kept (it may become valid).
            if($r.Reason -ne 'time in the future'){$cache[$key]=$r}
            if($r.Reading -and $r.Reading.TimeUtc -gt $NowUtc){$skips.Add('time in the future')}elseif($r.Reading){$readings.Add($r.Reading)}else{$skips.Add($r.Reason)}
        }catch{$notRead.Add('file could not be read')}
    }
    $script:TrendSnapshotCache=$cache   # only files seen in the latest read are kept
    $quiet=Join-Path $HistoryDirectory 'Quiet-State.json'
    if([IO.File]::Exists($quiet)){
        try{
            if(([IO.File]::GetAttributes($quiet) -band [IO.FileAttributes]::ReparsePoint) -ne 0){$notRead.Add('linked file not followed')}
            else{$q=ConvertFrom-TrendQuietState ([IO.File]::ReadAllText($quiet)) $NowUtc;foreach($r in @($q.Readings)){$readings.Add($r)};foreach($s in @($q.Skips)){$skips.Add($s)}}
        }catch{$notRead.Add('file could not be read')}
    }
    return [pscustomobject]@{Readings=$readings.ToArray();Skips=$skips.ToArray();NotRead=$notRead.ToArray()}
}

function Format-TrendDuration([TimeSpan]$Span){
    # Whole days from one day up (rounded half away from zero), whole hours below a day, minutes below an hour.
    if($Span.TotalDays -ge 1){$n=[int][math]::Round($Span.TotalDays,[MidpointRounding]::AwayFromZero);return "$n day$(if($n -ne 1){'s'})"}
    if($Span.TotalHours -ge 1){$n=[int][math]::Round($Span.TotalHours,[MidpointRounding]::AwayFromZero);return "$n hour$(if($n -ne 1){'s'})"}
    $n=[int][math]::Round($Span.TotalMinutes,[MidpointRounding]::AwayFromZero);if($n -lt 1){return 'less than a minute'};return "$n minute$(if($n -ne 1){'s'})"
}
function Format-TrendTime([datetime]$TimeUtc,[TimeZoneInfo]$TimeZone){return [TimeZoneInfo]::ConvertTimeFromUtc([datetime]::SpecifyKind($TimeUtc,[DateTimeKind]::Utc),$TimeZone).ToString('yyyy-MM-dd HH:mm',[Globalization.CultureInfo]::InvariantCulture)}

function Get-FreeSpaceTrend {
    # Pure: readings (from Read-FreeSpaceHistory or tests) -> the trend shown on Today.
    # Ordering: by time. Same-time readings (same UTC second) count once: a full scan is kept over a check, then the
    # first one given. Change = last - first (bytes, signed). Gap = consecutive readings more than GapDays apart.
    # States: Empty (no valid reading), Single (one), Normal (two or more, no gap), Gaps (two or more with a gap).
    param([object[]]$Readings=@(),[object[]]$Skips=@(),[object[]]$NotRead=@(),[double]$GapDays=$script:TrendGapDays,[TimeZoneInfo]$TimeZone=[TimeZoneInfo]::Local)
    $valid=@($Readings|Where-Object{$null -ne $_})
    $indexed=for($i=0;$i -lt $valid.Count;$i++){[pscustomobject]@{R=$valid[$i];Key=$valid[$i].TimeUtc.Ticks-($valid[$i].TimeUtc.Ticks%[TimeSpan]::TicksPerSecond);Order=$i;Rank=$(if($script:TrendSourceOrder.ContainsKey($valid[$i].Source)){$script:TrendSourceOrder[$valid[$i].Source]}else{9})}}
    # Sort-Object is not stable in PS 5.1, so the original index is an explicit tie-breaker.
    $sorted=if($valid.Count){@($indexed|Sort-Object Key,Rank,Order)}else{@()}
    $unique=[Collections.Generic.List[object]]::new();$duplicates=0;$lastKey=[int64]-1
    foreach($x in $sorted){if($x.Key -eq $lastKey){$duplicates++;continue};$unique.Add($x.R);$lastKey=$x.Key}
    $list=$unique.ToArray();$skipCount=@($Skips).Count;$notReadCount=@($NotRead).Count
    $reasons=[ordered]@{};foreach($s in @($Skips)){$k=[string]$s;if($reasons.Contains($k)){$reasons[$k]++}else{$reasons[$k]=1}};$notReasons=[ordered]@{};foreach($s in @($NotRead)){$k=[string]$s;if($notReasons.Contains($k)){$notReasons[$k]++}else{$notReasons[$k]=1}}
    $gaps=[Collections.Generic.List[object]]::new()
    for($i=1;$i -lt $list.Count;$i++){$span=$list[$i].TimeUtc-$list[$i-1].TimeUtc;if($span.TotalDays -gt $GapDays){$gaps.Add([pscustomobject]@{FromUtc=$list[$i-1].TimeUtc;ToUtc=$list[$i].TimeUtc;Span=$span;AfterIndex=($i-1)})}}
    $longest=if($gaps.Count){@($gaps|Sort-Object @{Expression={$_.Span.Ticks};Descending=$true},@{Expression={$_.AfterIndex}})[0]}else{$null}
    $state=if($list.Count -eq 0){'Empty'}elseif($list.Count -eq 1){'Single'}elseif($gaps.Count){'Gaps'}else{'Normal'}
    $first=if($list.Count){$list[0]}else{$null};$last=if($list.Count){$list[$list.Count-1]}else{$null}
    $change=if($list.Count -ge 2){[int64]($last.FreeBytes-$first.FreeBytes)}else{$null}
    $period=if($list.Count -ge 2){$last.TimeUtc-$first.TimeUtc}else{$null}
    $direction=if($null -eq $change){''}elseif($change -lt 0){'Fell'}elseif($change -gt 0){'Rose'}else{'Unchanged'}
    $sourceText=@{'Full scan'='full scan';'Watched-folder check'='watched-folder check'}
    # Display text (local time unless a time zone is given).
    $headline='';$periodText='';$valuesText='';$lastText='';$gapText='';$skipText=''
    switch($state){
        'Empty'{$headline='No saved C: measurements yet';$periodText='Run Scan C: drive or Check watched locations. Each one saves a C: free-space reading, and the trend appears from the second reading.'}
        'Single'{$headline="One measurement so far: $(Format-TrendSize $first.FreeBytes) free";$periodText="Measured $(Format-TrendTime $first.TimeUtc $TimeZone). A change needs a second measurement."}
        default{
            $headline=switch($direction){'Fell'{"Free space fell by $(Format-TrendSize (-$change))"}'Rose'{"Free space rose by $(Format-TrendSize $change)"}default{'Free space did not change'}}
            $periodText="Over $(Format-TrendDuration $period): $(Format-TrendTime $first.TimeUtc $TimeZone) to $(Format-TrendTime $last.TimeUtc $TimeZone), $($list.Count) measurements"
            $valuesText="$(Format-TrendSize $first.FreeBytes) free at the first measurement, $(Format-TrendSize $last.FreeBytes) free at the last."
        }
    }
    # One-line summary for the WHAT CHANGED tile, from the same readings, so Today tells one story.
    $shortText=switch($state){'Empty'{'No saved C: measurements yet.'}'Single'{'One measurement so far. A change needs a second one.'}default{"$headline over $(Format-TrendDuration $period), since $(Format-TrendTime $first.TimeUtc $TimeZone)."}}
    if($last){$lastText="Last measurement: $(Format-TrendTime $last.TimeUtc $TimeZone) (local time), $($sourceText[$last.Source])."}
    if($gaps.Count){$gapText="$($gaps.Count) gap$(if($gaps.Count -ne 1){'s'}) of more than $GapDays days without measurements (longest $(Format-TrendDuration $longest.Span), $(Format-TrendTime $longest.FromUtc $TimeZone) to $(Format-TrendTime $longest.ToUtc $TimeZone)). The change compares the first and last measurements only; nothing is assumed in between."}
    if($skipCount){$skipText="$skipCount saved record$(if($skipCount -ne 1){'s were'}else{' was'}) skipped because $(if($skipCount -ne 1){'they do'}else{'it does'})n't reliably describe C: free space."}
    if($notReadCount){$skipText=($skipText+" $notReadCount saved file$(if($notReadCount -ne 1){'s were'}else{' was'}) not read ($(@($notReasons.Keys) -join '; ')).").Trim()}
    return [pscustomobject]@{State=$state;Readings=$list;ReadingCount=$list.Count;DuplicateCount=$duplicates;SkippedCount=$skipCount;SkippedReasons=$reasons;NotReadCount=$notReadCount;NotReadReasons=$notReasons
        First=$first;Last=$last;ChangeBytes=$change;Direction=$direction;Period=$period;Gaps=$gaps.ToArray();GapCount=$gaps.Count;LongestGap=$longest;GapDays=$GapDays
        Headline=$headline;PeriodText=$periodText;ValuesText=$valuesText;LastText=$lastText;GapText=$gapText;SkippedText=$skipText;ShortText=$shortText
        Note='From saved full scans and watched-folder checks only; the live C: AVAILABLE value is not included. Times are local. Free space also changes with Windows updates, downloads and other apps.'}
}

function Get-FreeSpaceTrendFromHistory {
    param([Parameter(Mandatory)][string]$HistoryDirectory,[datetime]$NowUtc=[datetime]::UtcNow,[TimeZoneInfo]$TimeZone=[TimeZoneInfo]::Local)
    $h=Read-FreeSpaceHistory -HistoryDirectory $HistoryDirectory -NowUtc $NowUtc
    return Get-FreeSpaceTrend -Readings @($h.Readings) -Skips @($h.Skips) -NotRead @($h.NotRead) -TimeZone $TimeZone
}

function Get-FreeSpaceTrendSegments {
    # Pure chart geometry: x by time, y by free bytes (higher = more free). Each segment is a run of readings with no
    # gap between them; the chart draws a line only inside a segment, so a gap is visibly broken, never bridged.
    param($Trend,[double]$Width=360,[double]$Height=90,[double]$Pad=6)
    $list=@($Trend.Readings);if(-not $list.Count){return @()}
    $t0=$list[0].TimeUtc.Ticks;$t1=$list[$list.Count-1].TimeUtc.Ticks
    $min=($list|Measure-Object FreeBytes -Minimum).Minimum;$max=($list|Measure-Object FreeBytes -Maximum).Maximum
    $breaks=@{};foreach($g in @($Trend.Gaps)){$breaks[[int]$g.AfterIndex]=$true}
    $segments=[Collections.Generic.List[object]]::new();$current=[Collections.Generic.List[object]]::new()
    for($i=0;$i -lt $list.Count;$i++){
        $x=if($t1 -gt $t0){$Pad+($Width-2*$Pad)*($list[$i].TimeUtc.Ticks-$t0)/($t1-$t0)}else{$Width/2}
        $y=if($max -gt $min){$Pad+($Height-2*$Pad)*($max-$list[$i].FreeBytes)/($max-$min)}else{$Height/2}
        $current.Add([pscustomobject]@{X=[math]::Round($x,2);Y=[math]::Round($y,2);Index=$i})
        if($breaks.ContainsKey($i)){$segments.Add($current.ToArray());$current=[Collections.Generic.List[object]]::new()}
    }
    $segments.Add($current.ToArray())
    # Callers wrap the result in @(): each element is one segment (an array of points).
    return $segments.ToArray()
}

Export-ModuleMember -Function Format-TrendTime,Format-TrendSize,ConvertTo-TrendBytes,ConvertTo-TrendTimeUtc,ConvertFrom-TrendSnapshot,ConvertFrom-TrendQuietState,Read-FreeSpaceHistory,Format-TrendDuration,Get-FreeSpaceTrend,Get-FreeSpaceTrendFromHistory,Get-FreeSpaceTrendSegments
