#requires -Version 5.1
# Top growing watched locations for Today (1.7, increment 2). Built only from watched-folder checks the app has saved.
#
# Source: History\Quiet-State.json. It keeps the per-location sizes of exactly two finished checks: Current and Previous
# (Current.Watches[] / Previous.Watches[]: Id, Name, Path, Bytes, Complete, Exists). Older checks keep only their free space
# (History[]), so the latest pair is the only comparable pair the app holds. A check that was stopped or failed never writes
# this file, so every saved check is a finished one.
#
# "Complete, comparable" (the rule shown in the PR and tested):
#   1. both checks have a valid time (ISO 8601 with a zone, not in the future) and Previous is strictly earlier than Current;
#   2. the location has the same normalized path in both checks (drive-letter path; case-insensitive, / and a trailing \ ignored),
#      listed once in each;
#   3. in BOTH checks it exists (Exists = true) and was measured completely (Complete = true: no entry/time budget hit, no
#      unreadable folder, no link skipped), with a whole-number byte size >= 0.
# Anything else is "not comparable" and is counted with its reason, never repaired or guessed.
# Increase = Current bytes - Previous bytes. Growth is an increase of at least 0.5 MB ($script:GrowthMinBytes = 524,288 bytes,
# binary units like Format-TrendSize; owner decision 2026-11-23). At most 3 growers are shown, largest first; equal increases are
# ordered by path (ordinal, upper-case). An increase from 1 to 524,287 bytes is a "small change": it is not called growth, not
# counted in the headline and not drawn in red, but it is still listed, in exact bytes, on its own neutral line (same order, at most 3).
# Display: an increase under 1 MB, or one whose two sizes round to the same text, is shown in exact bytes
# (and then, if the sizes round alike, so are both sizes); when the newer check is 24 hours or more old, the period line says how old.
# Sizes are logical file sizes; this module names no application (Modules\GrowthAttribution.psm1
# adds a separate, labelled inference on top of these rows and never changes them).
# Read-only: files are opened for reading only; nothing is written, moved, renamed, deleted or "repaired". Links are not followed.
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'FreeSpaceTrend.psm1')   # Format-TrendSize, ConvertTo-TrendBytes, ConvertTo-TrendTimeUtc, Format-TrendDuration

$script:GrowthShowMax=3
$script:GrowthMinBytes=[int64]524288   # 0.5 MB (1024-based): the smallest increase that is called growth (owner decision 2026-11-23)
$script:GrowthMaxWatches=500    # bounded: watches read per check

function Get-GrowthProperty($Object,[string]$Name){if($null -ne $Object -and $Object -isnot [string] -and $Object.PSObject.Properties[$Name]){return $Object.$Name};return $null}
function Get-GrowthPathKey($Path){
    # Normalized comparison key, or $null when the value is not a usable absolute drive-letter path.
    if($Path -isnot [string]){return $null}
    $p=$Path.Trim().Replace('/','\');if($p -notmatch '^[A-Za-z]:\\[^\r\n]+$'){return $null}
    if($p -match '(^|\\)\.\.?(\\|$)'){return $null}
    $p=$p.TrimEnd('\');if($p.Length -lt 4){return $null}
    return $p.ToUpperInvariant()
}

function Format-GrowthBytes([int64]$Bytes){return ('{0:N0} byte{1}' -f $Bytes,$(if($Bytes -eq 1){''}else{'s'}))}   # exact, grouped like Format-TrendSize (current culture)
function Get-GrowthAmountTexts($G){
    # The increase is shown exactly when it is under 1 MB or when both sizes round to the same text; then, if the sizes round
    # alike, the detail also gives both exact byte counts so the two sizes visibly differ. Otherwise the rounded wording is kept.
    $a=Format-TrendSize $G.PreviousBytes;$b=Format-TrendSize $G.CurrentBytes;$same=($a -eq $b)
    $amount=if($G.Increase -lt 1MB -or $same){Format-GrowthBytes $G.Increase}else{Format-TrendSize $G.Increase}
    if($same){$a="$a ($(Format-GrowthBytes $G.PreviousBytes))";$b="$b ($(Format-GrowthBytes $G.CurrentBytes))"}
    return [pscustomobject]@{Amount=$amount;Previous=$a;Current=$b}
}

function ConvertFrom-GrowthCheck($Check,[datetime]$NowUtc){
    # One saved check -> its time and its watches keyed by normalized path. Never throws on bad data.
    $res=[pscustomobject]@{Valid=$false;TimeUtc=$null;Entries=@{};Duplicates=@{};InvalidCount=0;OverLimit=0}
    $time=ConvertTo-TrendTimeUtc (Get-GrowthProperty $Check 'CheckedAtUtc')
    if($null -eq $time -or $time -gt $NowUtc){return $res}
    $watches=Get-GrowthProperty $Check 'Watches';if($null -eq $watches -or $watches -is [string]){return $res}
    $res.Valid=$true;$res.TimeUtc=$time;$n=0
    foreach($w in @($watches)){
        $n++;if($n -gt $script:GrowthMaxWatches){$res.OverLimit++;continue}
        $key=Get-GrowthPathKey (Get-GrowthProperty $w 'Path');if($null -eq $key){$res.InvalidCount++;continue}
        if($res.Entries.ContainsKey($key)){$res.Duplicates[$key]=$true;continue}
        $bytes=ConvertTo-TrendBytes (Get-GrowthProperty $w 'Bytes');$complete=Get-GrowthProperty $w 'Complete';$exists=Get-GrowthProperty $w 'Exists'
        $name=Get-GrowthProperty $w 'Name';if($name -isnot [string] -or [string]::IsNullOrWhiteSpace($name)){$name=[IO.Path]::GetFileName(([string](Get-GrowthProperty $w 'Path')).TrimEnd('\'));if(-not $name){$name=[string](Get-GrowthProperty $w 'Path')}}
        $res.Entries[$key]=[pscustomobject]@{Key=$key;Name=([string]$name).Trim();Path=([string](Get-GrowthProperty $w 'Path')).Trim();Bytes=$bytes;Complete=$complete;Exists=$exists;Readable=($null -ne $bytes -and $complete -is [bool] -and $exists -is [bool])}
    }
    return $res
}

function Read-WatchedCheckPair {
    # Read-only: Quiet-State.json -> its Current and Previous checks (raw), plus how the read went.
    # FileState: Missing | Read | Linked (a reparse point is never followed) | Malformed | Unreadable (in use, no access).
    param([Parameter(Mandatory)][string]$HistoryDirectory)
    $none=[pscustomobject]@{FileState='Missing';Current=$null;Previous=$null}
    $file=Join-Path $HistoryDirectory 'Quiet-State.json'
    try{
        if(-not [IO.File]::Exists($file)){return $none}
        if(([IO.File]::GetAttributes($file) -band [IO.FileAttributes]::ReparsePoint) -ne 0){$none.FileState='Linked';return $none}
        $doc=$null;try{$doc=[IO.File]::ReadAllText($file)|ConvertFrom-Json}catch [IO.IOException],[UnauthorizedAccessException]{throw}catch{$none.FileState='Malformed';return $none}
        if($null -eq $doc -or $doc -is [string] -or $doc -is [array]){$none.FileState='Malformed';return $none}
        return [pscustomobject]@{FileState='Read';Current=(Get-GrowthProperty $doc 'Current');Previous=(Get-GrowthProperty $doc 'Previous')}
    }catch{$none.FileState='Unreadable';return $none}
}

function Get-TopGrowingLocations {
    # Pure: the two saved checks (raw objects from Read-WatchedCheckPair, or tests) -> what Today shows.
    # States: NoComparable (fewer than two comparable readings of any location), NoGrowth (comparable readings, none grew by
    # 0.5 MB or more; small changes may still be listed),
    # Normal (1..3 growing locations; every watched location was comparable), Partial (comparable readings exist but some
    # locations were skipped; Growers may be empty, and the headline then says so).
    param($Current,$Previous,[string]$FileState='Read',[datetime]$NowUtc=[datetime]::UtcNow,[TimeZoneInfo]$TimeZone=[TimeZoneInfo]::Local,[int]$Max=$script:GrowthShowMax)
    $cur=if($null -ne $Current){ConvertFrom-GrowthCheck $Current $NowUtc}else{$null}
    $prev=if($null -ne $Previous){ConvertFrom-GrowthCheck $Previous $NowUtc}else{$null}
    $reasons=[ordered]@{};$compared=[Collections.Generic.List[object]]::new();$why='';$skipped=0
    $skipCount=@{N=0};$addReason={param([string]$Text,[int]$By=1);if($By -le 0){return};if($reasons.Contains($Text)){$reasons[$Text]+=$By}else{$reasons[$Text]=$By};$skipCount.N+=$By}
    if($FileState -ne 'Read'){$why=switch($FileState){'Missing'{'NoChecks'}'Linked'{'Unreadable'}'Malformed'{'Unreadable'}default{'Unreadable'}}}
    elseif($null -eq $Current){$why='NoChecks'}
    elseif(-not $cur.Valid){$why='Unreadable'}
    elseif($null -eq $Previous){$why='OnlyOne'}
    elseif(-not $prev.Valid){$why='Unreadable'}
    elseif($prev.TimeUtc -ge $cur.TimeUtc){$why='OutOfOrder'}
    else{
        foreach($c in @($cur,$prev)){& $addReason 'unreadable record' $c.InvalidCount;& $addReason 'beyond the read limit' $c.OverLimit}
        $keys=@($cur.Entries.Keys)+@($prev.Entries.Keys)|Select-Object -Unique
        foreach($k in $keys){
            if($cur.Duplicates.ContainsKey($k) -or $prev.Duplicates.ContainsKey($k)){& $addReason 'path listed more than once in a check';continue}
            $a=$prev.Entries[$k];$b=$cur.Entries[$k]
            if($null -eq $a -or $null -eq $b){& $addReason 'measured in only one of the two checks';continue}
            if(-not $a.Readable -or -not $b.Readable){& $addReason 'unreadable record';continue}
            if(-not $a.Exists -or -not $b.Exists){& $addReason 'not found in one of the checks';continue}
            if(-not $a.Complete -or -not $b.Complete){& $addReason 'not measured completely in both checks';continue}
            $compared.Add([pscustomobject]@{Key=$k;Name=$b.Name;Path=$b.Path;PreviousBytes=[int64]$a.Bytes;CurrentBytes=[int64]$b.Bytes;Increase=([int64]$b.Bytes-[int64]$a.Bytes)})
        }
        if($compared.Count -eq 0){$why='NoOverlap'}
    }
    $skipped=$skipCount.N
    $growers=[Collections.Generic.List[object]]::new();$small=[Collections.Generic.List[object]]::new()
    foreach($x in $compared){if($x.Increase -ge $script:GrowthMinBytes){$growers.Add($x)}elseif($x.Increase -gt 0){$small.Add($x)}}
    $cmp=[Comparison[object]]{param($a,$b) if($a.Increase -ne $b.Increase){return $(if($a.Increase -gt $b.Increase){-1}else{1})};return [string]::CompareOrdinal($a.Key,$b.Key)}
    $growers.Sort($cmp);$small.Sort($cmp)
    $smallRows=@(foreach($s in @($small|Select-Object -First $Max)){[pscustomobject]@{Name=$s.Name;Path=$s.Path;IncreaseBytes=$s.Increase;PreviousBytes=$s.PreviousBytes;CurrentBytes=$s.CurrentBytes;AmountText="+$(Format-GrowthBytes $s.Increase)"}})
    $shown=@($growers|Select-Object -First $Max)
    $prevText=if($prev -and $prev.Valid){Format-TrendTime $prev.TimeUtc $TimeZone}else{''};$curText=if($cur -and $cur.Valid){Format-TrendTime $cur.TimeUtc $TimeZone}else{''}
    $rank=0;$rows=@(foreach($g in $shown){$rank++;$row=[pscustomobject]@{Rank=$rank;Name=$g.Name;Path=$g.Path;IncreaseBytes=$g.Increase;PreviousBytes=$g.PreviousBytes;CurrentBytes=$g.CurrentBytes
        PreviousTimeUtc=$prev.TimeUtc;CurrentTimeUtc=$cur.TimeUtc;PreviousTimeText=$prevText;CurrentTimeText=$curText
        AmountText='';IncreaseText='';DetailText=''};$t=Get-GrowthAmountTexts $g;$row.AmountText="+$($t.Amount)";$row.IncreaseText="Grew by $($t.Amount)";$row.DetailText="$($t.Previous) at $prevText, $($t.Current) at $curText";$row})
    $state=if($why){'NoComparable'}elseif($skipped -gt 0){'Partial'}elseif($growers.Count -eq 0){'NoGrowth'}else{'Normal'}
    $headline='';$detail='';$periodText='';$skipText='';$moreText='';$smallText='';$ageText='';$stale=$false
    $minText='{0:N1} MB' -f ($script:GrowthMinBytes/1MB)   # the threshold's label, from the one constant, in the current culture like the other sizes
    # Age of the newer check: the comparison can be days old although the card is opened now.
    if($cur -and $cur.Valid){$ageText=Format-TrendDuration ($NowUtc-$cur.TimeUtc);$stale=(-not $why -and ($NowUtc-$cur.TimeUtc).TotalHours -ge 24)}
    if($skipped -gt 0){$skipText="$skipped location$(if($skipped -ne 1){'s were'}else{' was'}) not compared ($(@($reasons.Keys|ForEach-Object{"$($reasons[$_]) $_"}) -join '; '))."}
    if($state -eq 'NoComparable'){
        $headline='No comparable checks yet'
        $detail=switch($why){
            'NoChecks'{'No watched-folder check is saved yet. Run Check watched locations now and again later: growth needs two complete checks of the same location.'}
            'OnlyOne'{"Only one watched-folder check is saved (from $curText). Run Check watched locations again later: growth needs two complete checks of the same location."}
            'OutOfOrder'{'The two saved checks are not in time order, so they are not compared. Run Check watched locations again.'}
            'Unreadable'{'The saved watched-folder checks could not be read reliably, so nothing is compared. Nothing was changed. Run Check watched locations again.'}
            'NoOverlap'{"No location was measured completely in both of the last two checks (from $prevText and $curText). Run Check watched locations again; growth needs two complete checks of the same location."}
        }
    }else{
        $headline=if($growers.Count -eq 0 -and $small.Count -gt 0){"No location grew by $minText or more"}elseif($growers.Count -eq 0){'No growth found'}else{"$($growers.Count) location$(if($growers.Count -ne 1){'s'}) grew$(if($growers.Count -gt $Max){"; the largest $Max shown"})"}
        $periodText="Compared the check of $prevText with the check of $curText ($(Format-TrendDuration ($cur.TimeUtc-$prev.TimeUtc)) apart), $($compared.Count) location$(if($compared.Count -ne 1){'s'}) measured completely in both."
        if($stale){$periodText+=" The newer check is from $ageText ago. Run Check watched locations for a current comparison."}
        $detail=if($growers.Count -eq 0 -and $small.Count -gt 0){"None of the $($compared.Count) comparable location$(if($compared.Count -ne 1){'s'}) is larger by $minText or more than at the earlier check."}elseif($growers.Count -eq 0){"None of the $($compared.Count) comparable location$(if($compared.Count -ne 1){'s'}) is larger than at the earlier check."}else{''}
        if($small.Count -gt 0){$smallText="Small changes under $minText, not counted as growth: $(@($smallRows|ForEach-Object{"$($_.Name) ($($_.AmountText))"}) -join '; ')$(if($small.Count -gt $Max){" and $($small.Count-$Max) more"})."}
        if($growers.Count -gt $Max){$moreText="$($growers.Count-$Max) more growing location$(if(($growers.Count-$Max) -ne 1){'s'}) not shown."}
    }
    return [pscustomobject]@{State=$state;Reason=$why;FileState=$FileState;Rows=$rows;GrowerCount=$growers.Count;SmallChanges=$smallRows;SmallChangeCount=$small.Count;SmallChangesText=$smallText;GrowthMinBytes=$script:GrowthMinBytes;ComparedCount=$compared.Count;SkippedCount=$skipped;SkippedReasons=$reasons
        PreviousTimeUtc=$(if($prev -and $prev.Valid){$prev.TimeUtc}else{$null});CurrentTimeUtc=$(if($cur -and $cur.Valid){$cur.TimeUtc}else{$null})
        CurrentAgeText=$ageText;IsStale=$stale;Headline=$headline;Detail=$detail;PeriodText=$periodText;MoreText=$moreText;SkippedText=$skipText
        Note='From the last two saved watched-folder checks (logical file sizes, local times); a larger size is not proof that something is wrong.'}
}

function Get-TopGrowingLocationsFromHistory {
    param([Parameter(Mandatory)][string]$HistoryDirectory,[datetime]$NowUtc=[datetime]::UtcNow,[TimeZoneInfo]$TimeZone=[TimeZoneInfo]::Local)
    $p=Read-WatchedCheckPair -HistoryDirectory $HistoryDirectory
    return Get-TopGrowingLocations -Current $p.Current -Previous $p.Previous -FileState $p.FileState -NowUtc $NowUtc -TimeZone $TimeZone
}

Export-ModuleMember -Function Get-GrowthPathKey,Read-WatchedCheckPair,Get-TopGrowingLocations,Get-TopGrowingLocationsFromHistory
