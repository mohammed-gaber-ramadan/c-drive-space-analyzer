#requires -Version 5.1
# Today results model (1.6.1): turns one completed scan's findings into two short ranked lists.
# Pure and read-only: it never touches the file system, never decides cleanup eligibility (the rows carry the verdict
# from Test-KnownSafeCleanupPath, Modules\CleanupPolicy.psm1) and never deletes anything. Safe Cleanup re-validates
# every location at action time through its own review and confirmation.
Set-StrictMode -Version Latest

function Format-ScanResultSize([int64]$Bytes){
    # Same format as the scan reports (Format-Size in C-Drive-Space-Analyzer.ps1).
    if($Bytes -ge 1GB){return ('{0:N2} GB' -f ($Bytes/1GB))}
    if($Bytes -ge 1MB){return ('{0:N1} MB' -f ($Bytes/1MB))}
    return ('{0:N0} KB' -f ($Bytes/1KB))
}

function ConvertTo-ScanResultKey([string]$Path){
    # Comparison key only (case-insensitive, no trailing separator, forward slashes treated as separators).
    # It is never used to open or act on a path; actions use the row's own Path unchanged.
    if([string]::IsNullOrWhiteSpace($Path)){return ''}
    $p=$Path.Trim().Replace('/','\')
    if($p.Length -gt 3){$p=$p.TrimEnd('\')}
    return $p.ToUpperInvariant()
}

function Test-ScanResultInside([string]$Child,[string]$Parent){
    # True when Child is strictly inside Parent. "C:\Temp2" is not inside "C:\Temp".
    $c=ConvertTo-ScanResultKey $Child;$p=ConvertTo-ScanResultKey $Parent
    if(-not $c -or -not $p -or $c -eq $p){return $false}
    $prefix=if($p.EndsWith('\')){$p}else{$p+'\'}
    return $c.StartsWith($prefix,[StringComparison]::Ordinal)
}

function Get-ScanResultName($Row){
    # Readable name: the scan's own descriptive source label when it names the location, else the folder name.
    $generic=@('C: top-level area','Recursive largest folder','Exhaustive C: folder tree')
    $source=[string]$(if($Row.PSObject.Properties['Source']){$Row.Source}else{''})
    $path=[string]$Row.Path
    $leaf=try{[IO.Path]::GetFileName($path.TrimEnd('\'))}catch{''}
    if(-not $leaf){$leaf=$path}
    if($leaf -ieq '$Recycle.Bin'){return 'Recycle Bin'}
    if($source -and $source -notin $generic){return $source}
    # A generic folder name ("Cache", "Logs") says little on its own, so it is shown with its parent: "Code / Cache".
    if($leaf -in @('Cache','Caches','Code Cache','GPUCache','Logs','Temp','Data','User Data') -and $path.TrimEnd('\').Split('\').Count -ge 3){
        $parent=try{[IO.Path]::GetFileName([IO.Path]::GetDirectoryName($path.TrimEnd('\')))}catch{''}
        if($parent){return "$parent / $leaf"}
    }
    return $leaf
}

function Get-ScanResultDisplayPath([string]$Path,[int]$MaxLength=64){
    # Display only: keeps the drive and the last two folders, so the folder name is never the part that is cut off.
    if(-not $Path -or $Path.Length -le $MaxLength){return $Path}
    $parts=@($Path.TrimEnd('\').Split('\')|Where-Object{$_});$dots=[string][char]0x2026
    if($parts.Count -lt 4){return $Path}
    $short=$parts[0]+'\'+$dots+'\'+$parts[-2]+'\'+$parts[-1]
    if($short.Length -gt $MaxLength){$short=$dots+'\'+$parts[-1]}
    return $short
}

function Get-ScanResultBytes($Row){
    # Bytes come from the scan report's Bytes column. A row without a readable value ranks last and is never estimated.
    if(-not $Row.PSObject.Properties['Bytes']){return [int64]-1}
    $value=[int64]0
    if([int64]::TryParse([string]$Row.Bytes,[ref]$value) -and $value -ge 0){return $value}
    return [int64]-1
}

function Get-ScanResultParentKey([string]$Key){
    # The comparison key of the folder that contains Key ('' at a drive root or share root). Text only, no file system.
    $i=$Key.LastIndexOf('\');if($i -lt 0){return ''}
    $parent=if($i -le 2){$Key.Substring(0,[math]::Min($Key.Length,$i+1))}else{$Key.Substring(0,$i)}
    if($parent -eq $Key){return ''};return $parent
}

function New-ScanResultTree([object[]]$Entries=@()){
    # Built once per summary: for every measured row (Bytes > 0), the rows whose nearest enclosing row it is. Unmeasured
    # rows are transparent (their rows hang from the next measured row up). Text and hashtable work only, linear in the
    # rows; a child list is put in suggestion order the first time a drill step visits it (Find-ScanResultInsideStep).
    $byKey=@{};foreach($e in @($Entries)){if($e -and $e.Bytes -gt 0 -and $e.Key -and -not $byKey.ContainsKey($e.Key)){$byKey[$e.Key]=$e}}
    $children=@{}
    foreach($e in @($byKey.Values)){
        $k=Get-ScanResultParentKey $e.Key
        while($k -and -not $byKey.ContainsKey($k)){$k=Get-ScanResultParentKey $k}
        if($k){if(-not $children.ContainsKey($k)){$children[$k]=[Collections.Generic.List[object]]::new()};$children[$k].Add($e)}
    }
    return $children
}

function Compare-ScanResultOrder($A,$B){
    # Suggestion order: larger first, then alphabetical path order ignoring case (as Sort-Object orders the keys).
    if($A.Bytes -ne $B.Bytes){if($A.Bytes -gt $B.Bytes){return -1};return 1}
    return [string]::Compare($A.Key,$B.Key,[StringComparison]::CurrentCultureIgnoreCase)
}

function Find-ScanResultInsideStep($Node,[int64]$Bound,[int64]$Minimum,[hashtable]$Tree,[scriptblock]$PathFilter){
    # One drill step: the largest row inside Node that is not larger than Bound (the size of every enclosing row up to
    # the listed row) and reaches Minimum. A row larger than an enclosing row is never suggested, but the rows inside it
    # still are when they fit. Children are in suggestion order, so the first fitting child ends the search.
    if(-not $Tree.ContainsKey($Node.Key)){return $null}
    $list=$Tree[$Node.Key]
    # Suggestion order (larger first, then alphabetical path order ignoring case), sorted once, on first visit.
    if($list -is [Collections.Generic.List[object]]){$list=[object[]]@($list|Sort-Object @{e={$_.Bytes};Descending=$true},@{e={$_.Key};Descending=$false});$Tree[$Node.Key]=$list}
    $best=$null
    foreach($c in $list){
        $tooLarge=($c.Bytes -gt $Bound)
        if(-not $tooLarge -and $c.Bytes -lt $Minimum){break}
        if($PathFilter -and -not [bool](& $PathFilter ([string]$c.Row.Path))){continue}  # a link: nothing inside it either
        $candidate=if($tooLarge){Find-ScanResultInsideStep $c $Bound $Minimum $Tree $PathFilter}else{$c}
        if($candidate -and (-not $best -or (Compare-ScanResultOrder $candidate $best) -lt 0)){$best=$candidate}
        if(-not $tooLarge){break}
    }
    return $best
}

function Get-ScanResultLargestInside {
    # Scan-to-action increment 1: the most specific large location the SAME scan already measured inside one listed row.
    # It uses only the scan's rows: no file system reads of its own and no new measurement. Drill-down from the row:
    # step into the largest row strictly inside the current one, as long as that row still holds at least MinimumShare
    # of the listed row's size; stop when no row inside qualifies. Equal sizes: alphabetical path order (ignoring
    # case) decides (a parent before its equal-size child, so the drill continues into the child). A row larger than
    # any enclosing row between it and the listed row comes from a different measurement and is never suggested.
    # PathFilter (optional, supplied by the UI as the link-ancestor check) rejects a candidate and everything inside
    # it, so a location reached through a junction or symbolic link is never suggested; the next largest real
    # descendant is tried instead. Tree (New-ScanResultTree) is built once per summary; without it, it is built here.
    param($Entry,[object[]]$Entries=@(),[double]$MinimumShare=0.25,[scriptblock]$PathFilter=$null,[hashtable]$Tree=$null)
    if($null -eq $Entry -or $Entry.Bytes -le 0){return $null}
    if($null -eq $Tree){$Tree=New-ScanResultTree $Entries}
    $minimum=[int64][math]::Ceiling($Entry.Bytes*$MinimumShare);if($minimum -lt 1){$minimum=1}
    $current=$Entry;$chosen=$null
    while($true){
        $next=Find-ScanResultInsideStep $current $current.Bytes $minimum $Tree $PathFilter
        if(-not $next){break}
        $current=$next;$chosen=$next
    }
    return $chosen
}

function Get-ScanResultEligibility([string]$Path,[bool]$Eligible,[object[]]$Outer=@(),[object[]]$Shown=@()){
    # How one location relates to Safe Cleanup, from the policy verdict the rows already carry (never decided here).
    # Outer: the outermost eligible entries; Shown: the options listed on Today. State: Eligible, PartOf, Contains, No.
    $parent=$null;foreach($o in @($Outer)){if(Test-ScanResultInside $Path $o.Row.Path){$parent=$o;break}}
    if($parent){return [pscustomobject]@{State='PartOf';Text="Part of $(Get-ScanResultName $parent.Row), which is eligible for Safe Cleanup."}}
    if($Eligible){
        $listed=@(@($Shown)|Where-Object{(ConvertTo-ScanResultKey $_.Path) -eq (ConvertTo-ScanResultKey $Path)}).Count -gt 0
        return [pscustomobject]@{State='Eligible';Text=$(if($listed){'Eligible for Safe Cleanup: listed under Eligible for Safe Cleanup.'}else{'Eligible for Safe Cleanup: shown on the Safe Cleanup page.'})}
    }
    $inside=@(@($Outer)|Where-Object{Test-ScanResultInside $_.Row.Path $Path})
    if($inside.Count){[int64]$sum=0;foreach($o in $inside){$sum+=$o.Bytes};return [pscustomobject]@{State='Contains';Text="Not eligible itself. Contains $($inside.Count) location$(if($inside.Count -ne 1){'s'}) eligible for Safe Cleanup (up to $(Format-ScanResultSize $sum))."}}
    return [pscustomobject]@{State='No';Text='Not eligible for Safe Cleanup: inspect it before deciding.'}
}

function Get-ScanResultsSummary {
    # Rows: the loaded scan findings (Path, Bytes, Source, Category, Safety, CleanupEligible). Returns:
    #  TopSpace       - the largest measured areas, ranked. Sizes overlap (a folder includes the folders inside it),
    #                   so they are never added together; a row inside a larger listed row says so. Each row also
    #                   carries Inside (Get-ScanResultLargestInside, or $null) and its Safe Cleanup eligibility.
    #  CleanupOptions - cleanup-eligible locations, ranked. A location inside another eligible location is not listed
    #                   separately and is counted once (inside its parent), matching Safe Cleanup's own "already
    #                   covered" rule.
    #  CleanupEstimateBytes - sum over the outermost eligible locations only (all of them, not just the shown ones).
    # PathFilter is passed to Get-ScanResultLargestInside only; InsideShare is its minimum share of the listed row.
    param([object[]]$Rows=@(),[int64]$AccessIssues=0,[int]$TopCount=5,[int]$CleanupCount=5,[double]$InsideShare=0.25,[scriptblock]$PathFilter=$null)
    $seen=@{};$valid=[Collections.Generic.List[object]]::new()
    $index=0
    foreach($row in @($Rows)){
        if($null -eq $row -or -not $row.PSObject.Properties['Path']){continue}
        $key=ConvertTo-ScanResultKey ([string]$row.Path);if(-not $key){continue}
        if($seen.ContainsKey($key)){continue};$seen[$key]=$true
        $bytes=Get-ScanResultBytes $row
        $eligible=[bool]($row.PSObject.Properties['CleanupEligible'] -and [string]$row.CleanupEligible -eq 'Yes')
        $valid.Add([pscustomobject]@{Row=$row;Key=$key;Bytes=$bytes;Eligible=$eligible;Order=$index});$index++
    }
    # Equal sizes: the shorter path first, so a parent always precedes an equal-size child (the scan's own order is
    # not reliable for ties: Sort-Object is not stable in Windows PowerShell 5.1), then the scan's order.
    $ranked=@($valid|Sort-Object @{e={$_.Bytes};Descending=$true},@{e={$_.Key.Length};Descending=$false},@{e={$_.Order};Descending=$false})

    # Safe cleanup options: outermost eligible locations only; nested eligible ones are already inside their parent.
    $eligibleRows=@($ranked|Where-Object{$_.Eligible -and $_.Bytes -ge 0})
    $outer=[Collections.Generic.List[object]]::new();$nested=0
    foreach($entry in $eligibleRows){
        $inside=$false;foreach($other in $eligibleRows){if(Test-ScanResultInside $entry.Row.Path $other.Row.Path){$inside=$true;break}}
        if($inside){$nested++}else{$outer.Add($entry)}
    }
    [int64]$estimate=0;foreach($entry in $outer){$estimate+=$entry.Bytes}
    $options=[Collections.Generic.List[object]]::new()
    foreach($entry in @($outer|Select-Object -First $CleanupCount)){
        $options.Add([pscustomobject]@{Rank=$options.Count+1;Name=(Get-ScanResultName $entry.Row);Size=(Format-ScanResultSize $entry.Bytes);Bytes=$entry.Bytes;Path=[string]$entry.Row.Path;DisplayPath=(Get-ScanResultDisplayPath ([string]$entry.Row.Path));Detail=[string]$(if($entry.Row.PSObject.Properties['Category']){$entry.Row.Category}else{''});InsideNote='';Eligible=$true;EligibilityState='Eligible';EligibilityText='Eligible for Safe Cleanup';Row=$entry.Row})
    }

    # Top space consumers: drive roots are not an answer ("C:\" contains everything), unmeasured rows are skipped.
    $top=[Collections.Generic.List[object]]::new();$tree=$null
    foreach($entry in $ranked){
        if($top.Count -ge $TopCount){break}
        if($entry.Bytes -le 0 -or $entry.Key -match '^[A-Z]:\\?$'){continue}
        $parent=$null;foreach($shown in $top){if(Test-ScanResultInside $entry.Row.Path $shown.Path){$parent=$shown;break}}
        $note=if($parent){"Part of $($parent.Name) above - not extra space"}else{''}
        $name=Get-ScanResultName $entry.Row;$eligibility=Get-ScanResultEligibility ([string]$entry.Row.Path) $entry.Eligible $outer.ToArray() $options.ToArray()
        # Largest inside: a navigation hint only. Its own eligibility comes from its row's policy verdict, like any row.
        if($null -eq $tree){$tree=New-ScanResultTree $valid.ToArray()}  # once per summary, only when a row is listed
        $inside=$null;$found=Get-ScanResultLargestInside -Entry $entry -MinimumShare $InsideShare -PathFilter $PathFilter -Tree $tree
        if($found){
            $share=[int][math]::Round(100.0*$found.Bytes/$entry.Bytes,[MidpointRounding]::AwayFromZero);$insideName=Get-ScanResultName $found.Row;$insideEligibility=Get-ScanResultEligibility ([string]$found.Row.Path) $found.Eligible $outer.ToArray() $options.ToArray()
            $inside=[pscustomobject]@{Name=$insideName;Size=(Format-ScanResultSize $found.Bytes);Bytes=$found.Bytes;Path=[string]$found.Row.Path;DisplayPath=(Get-ScanResultDisplayPath ([string]$found.Row.Path) 56);SharePercent=$share;Text="$insideName, $(Format-ScanResultSize $found.Bytes) ($share% of $name)";Eligible=$found.Eligible;EligibilityState=$insideEligibility.State;EligibilityText=$insideEligibility.Text;Row=$found.Row}
        }
        $top.Add([pscustomobject]@{Rank=$top.Count+1;Name=$name;Size=(Format-ScanResultSize $entry.Bytes);Bytes=$entry.Bytes;Path=[string]$entry.Row.Path;DisplayPath=(Get-ScanResultDisplayPath ([string]$entry.Row.Path));Detail=[string]$(if($entry.Row.PSObject.Properties['Category']){$entry.Row.Category}else{''});Safety=[string]$(if($entry.Row.PSObject.Properties['Safety']){$entry.Row.Safety}else{''});InsideNote=$note;Eligible=$entry.Eligible;EligibilityState=$eligibility.State;EligibilityText=$eligibility.Text;Inside=$inside;Row=$entry.Row})
    }
    $estimateText=if($outer.Count){"Up to $(Format-ScanResultSize $estimate) in $($outer.Count) location$(if($outer.Count -ne 1){'s'})"}else{'Nothing to clean safely'}
    # Coverage of a COMPLETED scan (1.6.1 wording): a calm headline, with the skipped-folder count in a details line.
    # Unreadable system folders are normal without administrator rights, so limited coverage is not shown as a warning;
    # failed and cancelled scans have their own wording on Today (Set-TodayScanStatus).
    $limited=($AccessIssues -gt 0)
    $headline=if($limited){"Scan complete. Some folders couldn't be read. Results reflect the locations scanned."}else{'Scan complete. No unreadable folders were recorded in the scanned areas.'}
    $detail=if($limited){"$AccessIssues folder$(if($AccessIssues -ne 1){'s'}) could not be read (access denied or in use), so real sizes may be larger than shown."}else{''}
    $coverage=if($detail){"$headline $detail"}else{$headline}
    return [pscustomobject]@{
        TopSpace=$top.ToArray();CleanupOptions=$options.ToArray()
        CleanupEstimateBytes=$estimate;CleanupEstimateText=$estimateText;CleanupLocationCount=$outer.Count;CleanupHiddenCount=[math]::Max(0,$outer.Count-$options.Count);NestedCleanupCount=$nested
        FindingCount=$valid.Count;AccessIssues=$AccessIssues;Partial=$limited;CoverageState=$(if($limited){'Limited'}else{'Full'});CoverageHeadline=$headline;CoverageDetail=$detail;CoverageText=$coverage
    }
}

# ---- Scan summary block (scan-to-action increment 3) ----------------------------------------------------------------
# Today's three lines above the result lists come only from the scan's own Scan-Summary.json (SchemaVersion 1, written
# by Write-Reports in C-Drive-Space-Analyzer.ps1), never from current settings. A missing, unreadable or malformed value
# is said to be unavailable; nothing is guessed.
function ConvertFrom-ScanSummaryText([string]$Text){
    # Returns the parsed record when it is a JSON object with SchemaVersion 1, otherwise $null (malformed or unknown).
    if([string]::IsNullOrWhiteSpace($Text)){return $null}
    try{$s=$Text|ConvertFrom-Json}catch{return $null}
    if($null -eq $s -or $s -isnot [Management.Automation.PSCustomObject] -or -not $s.PSObject.Properties['SchemaVersion']){return $null}
    $v=Get-ScanSummaryWholeNumber $s 'SchemaVersion';if($v -ne 1){return $null}
    return $s
}
function Get-ScanSummaryWholeNumber($Summary,[string]$Name){
    # A recorded whole number (JSON number without a fraction), or $null when missing or not a number. Text is not accepted.
    if($null -eq $Summary -or -not $Summary.PSObject.Properties[$Name]){return $null}
    $v=$Summary.$Name
    if($v -is [int] -or $v -is [long] -or $v -is [int16] -or $v -is [byte]){return [int64]$v}
    if(($v -is [double] -or $v -is [decimal]) -and [math]::Floor($v) -eq $v -and [math]::Abs([double]$v) -lt 9e15){return [int64]$v}
    return $null
}
function Get-ScanSummaryFlag($Summary,[string]$Name){
    # A recorded true/false value, or $null when missing or not a boolean.
    if($null -eq $Summary -or -not $Summary.PSObject.Properties[$Name] -or $Summary.$Name -isnot [bool]){return $null}
    return [bool]$Summary.$Name
}
function Get-ScanSummaryView {
    # Summary: the record from ConvertFrom-ScanSummaryText, or $null when the file is missing, unreadable or malformed.
    # State:   Complete (this scan's results were just shown), or Running / Cancelled / Failed: a NEW scan is running or
    #          did not finish, so the lines describe the EARLIER results still on screen, with their original time/scope.
    # Returns Headline / Scope / Measured (the three lines), and the parts behind them.
    param($Summary,[ValidateSet('Complete','Running','Cancelled','Failed')][string]$State='Complete',[TimeZoneInfo]$TimeZone=[TimeZoneInfo]::Local)
    $inv=[Globalization.CultureInfo]::InvariantCulture;$dot=" $([char]0x00B7) "  # middle dot (kept out of the file: no BOM)
    # Scan kind: Scoped (target folders, not recorded) wins over FullDriveTree, as in the engine ($fullTree is off for
    # scoped scans). Both recorded false is a standard scan; anything else is unknown.
    $scoped=Get-ScanSummaryFlag $Summary 'Scoped';$full=Get-ScanSummaryFlag $Summary 'FullDriveTree'
    $kind=if($scoped -eq $true){'Limited'}elseif($null -ne $scoped -and $full -eq $true){'Exhaustive'}elseif($scoped -eq $false -and $full -eq $false){'Standard'}else{'Unknown'}
    $kindText=switch($kind){'Limited'{'Limited to chosen folders'}'Exhaustive'{'Exhaustive C: folder tree'}'Standard'{'Standard C: scan'}default{'scan type not recorded'}}
    $depth=Get-ScanSummaryWholeNumber $Summary 'Depth';if($null -ne $depth -and $depth -lt 1){$depth=$null}
    $minimum=Get-ScanSummaryWholeNumber $Summary 'MinimumSizeMB';if($null -ne $minimum -and $minimum -lt 1){$minimum=$null}
    $depthText=if($null -ne $depth){"$depth level$(if($depth -ne 1){'s'}) deep"}else{'depth not recorded'}
    # The minimum size is a reporting threshold (which folders are listed), not a limit on what was measured.
    $minimumText=if($null -ne $minimum){"folders shown from $minimum MB"}elseif($Summary -and $Summary.PSObject.Properties['MinimumSizeMB']){'reporting threshold unavailable'}else{'reporting threshold not recorded'}
    $scope=if($null -eq $Summary){'Scope: not recorded for this scan'}else{"Scope: $kindText$dot$depthText$dot$minimumText"}
    # Measured: the recorded completion time (ISO 8601 with offset), shown in the given time zone. A time without an
    # offset (Z or +hh:mm) is not used: its time zone would be a guess. Seconds and 0-7 fraction digits are accepted.
    $when=$null;$completed=if($Summary -and $Summary.PSObject.Properties['Completed'] -and $Summary.Completed -is [string] -and [string]$Summary.Completed -match '(Z|[+-]\d\d:\d\d)$'){[string]$Summary.Completed}else{''}
    $parsed=[DateTimeOffset]::MinValue;[string[]]$isoFormats=@("yyyy-MM-dd'T'HH:mm:ssK","yyyy-MM-dd'T'HH:mm:ss.FFFFFFFK")
    if($completed -and [DateTimeOffset]::TryParseExact($completed,$isoFormats,$inv,[Globalization.DateTimeStyles]::None,[ref]$parsed)){$when=[TimeZoneInfo]::ConvertTime($parsed,$TimeZone).ToString('d MMM yyyy, HH:mm',$inv)}
    $issues=Get-ScanSummaryWholeNumber $Summary 'AccessIssues';if($null -ne $issues -and $issues -lt 0){$issues=$null}
    $coverage=if($null -eq $issues){'coverage unavailable'}elseif($issues -eq 0){'no unreadable folders recorded'}else{"$($issues.ToString('N0',$inv)) folder$(if($issues -ne 1){'s'}) couldn't be read"}
    $measured="Measured: $(if($when){$when}else{'time unavailable'})$dot$coverage"
    $earlier=($State -ne 'Complete')
    $headline=switch($State){
        'Running'{"Showing an earlier scan$($dot)A new scan is running"}
        'Cancelled'{"Showing an earlier scan$($dot)The new scan was cancelled"}
        'Failed'{"Showing an earlier scan$($dot)The new scan didn't finish"}
        default{"Scan complete$dot$(if($null -eq $issues){'Coverage unavailable'}elseif($issues -gt 0){"Some folders couldn't be read"}else{'No unreadable folders recorded'})"}
    }
    return [pscustomobject]@{Headline=$headline;Scope=$scope;Measured=$measured;State=$State;Earlier=$earlier;Kind=$kind;MeasuredWhen=$(if($when){$when}else{''});TimeKnown=[bool]$when;AccessIssues=$issues;CoverageKnown=($null -ne $issues);Partial=($null -ne $issues -and $issues -gt 0);Depth=$depth;MinimumSizeMB=$minimum;Recorded=($null -ne $Summary)}
}

Export-ModuleMember -Function Format-ScanResultSize,ConvertTo-ScanResultKey,Test-ScanResultInside,Get-ScanResultName,Get-ScanResultDisplayPath,Get-ScanResultBytes,New-ScanResultTree,Get-ScanResultLargestInside,Get-ScanResultEligibility,Get-ScanResultsSummary,ConvertFrom-ScanSummaryText,Get-ScanSummaryView
