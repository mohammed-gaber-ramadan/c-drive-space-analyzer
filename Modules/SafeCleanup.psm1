#requires -Version 5.1
# Safe Cleanup engine: action-time validation, deletion, correlated audit and interrupted-run reporting.
# Shared by the background worker (SafeCleanup-Worker.ps1), the WPF UI and the legacy WinForms UI, so every
# destructive path applies the same checks. The UI's own validation is never trusted on its own.
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ProgramMaintenance.psm1')
Import-Module (Join-Path $PSScriptRoot 'CleanupPolicy.psm1')

$script:RefusedNotApproved='This location is not an approved safe-cleanup handler.'
$script:RefusedMissing='The selected folder no longer exists.'

function Test-IsLink([IO.FileAttributes]$Attributes){return (($Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)}

function Test-NoLinkInChain([string]$Path){
    # Every existing element from the item up to the drive root must be a real file or folder, not a link.
    # Uses one attribute read per level (fast enough to run for every file at deletion time).
    $current=$Path
    while($current -and $current.Length -gt 3){
        try{if(Test-IsLink ([IO.File]::GetAttributes($current))){return $false}}catch{return $false}
        $current=[IO.Path]::GetDirectoryName($current)
    }
    return $true
}

function Resolve-SafeCleanupTarget([string]$Path){
    # Normalizes a requested path and decides at action time whether it may be cleaned.
    $result=[pscustomobject]@{Requested=$Path;Path='';Approved=$false;Reason=''}
    try{$full=Get-LocalPath $Path}catch{$result.Reason=$script:RefusedNotApproved;return $result}
    $result.Path=$full
    if(-not(Test-ApprovedCleanupRoot $full)){$result.Reason=$script:RefusedNotApproved;return $result}
    if(-not [IO.Directory]::Exists($full)){$result.Reason=$script:RefusedMissing;return $result}
    if(-not(Test-NoLinkInChain $full)){$result.Reason=$script:RefusedNotApproved;return $result}
    $result.Approved=$true
    return $result
}

function Get-SafeCleanupTargets([string[]]$Paths){
    # Validates, normalizes and de-duplicates a selection. Duplicates and locations inside another selected
    # location are listed once (the outer location covers them).
    $index=0
    $resolved=@($Paths|Where-Object{$null -ne $_}|ForEach-Object{$r=Resolve-SafeCleanupTarget $_;$r|Add-Member -NotePropertyName Order -NotePropertyValue ($index++);$r})
    $kept=[Collections.Generic.List[object]]::new();$rejected=[Collections.Generic.List[object]]::new()
    # Shortest paths first so an outer location covers nested ones; the result keeps the user's original order.
    foreach($item in @($resolved|Where-Object Approved|Sort-Object {$_.Path.Length},Order)){
        $covered=$false
        foreach($k in $kept){if($item.Path.Equals($k.Path,[StringComparison]::OrdinalIgnoreCase) -or (Test-PathInside $item.Path $k.Path)){$covered=$true;break}}
        if($covered){$rejected.Add([pscustomobject]@{Requested=$item.Requested;Path=$item.Path;Reason='Already covered by another selected location.'})}else{$kept.Add($item)}
    }
    foreach($item in @($resolved|Where-Object{-not $_.Approved})){$rejected.Add([pscustomobject]@{Requested=$item.Requested;Path=$item.Path;Reason=$item.Reason})}
    $targets=@($kept|Sort-Object Order|ForEach-Object{[pscustomobject]@{Requested=$_.Requested;Path=$_.Path;Approved=$true;Reason=''}})
    return [pscustomobject]@{Targets=$targets;Rejected=$rejected.ToArray()}
}

function Get-SafeCleanupInventory([string]$Root,[scriptblock]$ShouldStop={$false},[int]$SampleLimit=20){
    # Read-only listing of a validated root. Links are never followed. Folders that cannot be listed are reported.
    $files=[Collections.Generic.List[object]]::new();$dirs=[Collections.Generic.List[string]]::new()
    $links=0;$inaccessible=0;$samples=[Collections.Generic.List[string]]::new();$stopped=$false
    $stack=[Collections.Generic.Stack[string]]::new();$stack.Push($Root)
    while($stack.Count){
        if(& $ShouldStop 'listing'){$stopped=$true;break}
        $dir=$stack.Pop()
        try{
            $info=New-Object IO.DirectoryInfo $dir
            foreach($file in $info.EnumerateFiles()){if(Test-IsLink $file.Attributes){$links++;continue};$files.Add([pscustomobject]@{Path=$file.FullName;Length=[int64]$file.Length})}
            foreach($child in $info.EnumerateDirectories()){if(Test-IsLink $child.Attributes){$links++;continue};$dirs.Add($child.FullName);$stack.Push($child.FullName)}
        }catch{$inaccessible++;if($samples.Count -lt $SampleLimit){$samples.Add("$dir : $($_.Exception.Message)")}}
    }
    [int64]$bytes=0;foreach($f in $files){$bytes+=$f.Length}
    return [pscustomobject]@{Root=$Root;Files=$files;Directories=$dirs;FileCount=$files.Count;Bytes=$bytes;SkippedLinks=$links;InaccessibleFolders=$inaccessible;InaccessibleSamples=$samples.ToArray();Stopped=$stopped}
}

function Measure-SafeCleanupLocation([string]$Path,[scriptblock]$ShouldStop={$false}){
    $target=Resolve-SafeCleanupTarget $Path
    if(-not $target.Approved){return [pscustomobject]@{Path=$target.Path;Requested=$Path;Approved=$false;Reason=$target.Reason;Bytes=[int64]0;Files=0;SkippedLinks=0;InaccessibleFolders=0;Stopped=$false}}
    $inventory=Get-SafeCleanupInventory $target.Path $ShouldStop
    return [pscustomobject]@{Path=$target.Path;Requested=$Path;Approved=$true;Reason='';Bytes=$inventory.Bytes;Files=$inventory.FileCount;SkippedLinks=$inventory.SkippedLinks;InaccessibleFolders=$inventory.InaccessibleFolders;Stopped=$inventory.Stopped}
}

function Invoke-SafeCleanupLocation {
    # Deletes the contents of one approved root and keeps the root itself.
    # Safe boundaries: $ShouldStop is checked before every file; returning $true stops before the next deletion.
    # Every file is re-checked at deletion time: still inside the root, and no link anywhere in its path.
    [CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[scriptblock]$ShouldStop={$false},[scriptblock]$OnProgress={param($state)},[int]$SampleLimit=20)
    $target=Resolve-SafeCleanupTarget $Path
    if(-not $target.Approved){throw $target.Reason}
    $root=$target.Path
    # Listing is read-only and runs to completion; stop requests are honoured from the first deletion onward.
    $inventory=Get-SafeCleanupInventory $root
    [int64]$deletedBytes=0;$deletedFiles=0;$failed=0;$vanished=0;$processed=0;$stopped=$false
    $failures=[Collections.Generic.List[string]]::new();$fatal=''
    $planned=$inventory.FileCount
    # An unexpected error (for example from the stop check) ends the location but keeps the counts of what
    # was already deleted, so the audit never under-reports a partial deletion.
    try{foreach($file in $inventory.Files){
        if(& $ShouldStop 'file'){$stopped=$true;break}
        $processed++
        try{
            $full=[IO.Path]::GetFullPath($file.Path)
            if(-not(Test-PathInside $full $root)){throw 'Outside the approved location.'}
            if(-not [IO.File]::Exists($full)){
                # A folder in the path may have been replaced by a link after listing; that is a refusal, not a vanish.
                if(-not(Test-NoLinkInChain ([IO.Path]::GetDirectoryName($full)))){throw 'A link appeared in the path after listing; not followed.'}
                $vanished++;continue
            }
            if(-not(Test-NoLinkInChain $full)){throw 'A link appeared in the path after listing; not followed.'}
            $length=([IO.FileInfo]$full).Length
            [IO.File]::Delete($full)
            $deletedBytes+=$length;$deletedFiles++
        }catch{$failed++;if($failures.Count -lt $SampleLimit){$failures.Add("$($file.Path) : $($_.Exception.Message)")}}
        if(($processed % 200) -eq 0){& $OnProgress ([pscustomobject]@{Path=$root;Processed=$processed;Planned=$planned;DeletedFiles=$deletedFiles;DeletedBytes=$deletedBytes;Failed=$failed})}
    }}catch{$fatal=$_.Exception.Message}
    if(-not $stopped -and -not $fatal){
        # Remove folders emptied by this cleanup, deepest first. Never the root, never a link.
        foreach($dir in @($inventory.Directories|Sort-Object Length -Descending)){
            try{if([IO.Directory]::Exists($dir) -and (Test-PathInside $dir $root) -and -not (Test-IsLink ([IO.File]::GetAttributes($dir))) -and -not [IO.Directory]::EnumerateFileSystemEntries($dir).GetEnumerator().MoveNext()){[IO.Directory]::Delete($dir,$false)}}catch{}
        }
    }
    & $OnProgress ([pscustomobject]@{Path=$root;Processed=$processed;Planned=$planned;DeletedFiles=$deletedFiles;DeletedBytes=$deletedBytes;Failed=$failed})
    $outcome=if($fatal){'Failed'}elseif($stopped){'Cancelled'}elseif($failed -gt 0 -or $inventory.InaccessibleFolders -gt 0){'Partial'}else{'Completed'}
    return [pscustomobject]@{Path=$root;Outcome=$outcome;Error=$fatal;PlannedFiles=$planned;ProcessedFiles=$processed;DeletedFiles=$deletedFiles;DeletedBytes=$deletedBytes;RemovedBytes=$deletedBytes;Failed=$failed;FailureSamples=$failures.ToArray();SkippedLinks=$inventory.SkippedLinks;InaccessibleFolders=$inventory.InaccessibleFolders;InaccessibleSamples=$inventory.InaccessibleSamples;VanishedFiles=$vanished}
}

# ---------------- Audit ----------------

function Get-SafeCleanupAuditPath([string]$HistoryDirectory){return (Join-Path $HistoryDirectory 'Cleanup-Audit.jsonl')}

function Write-SafeCleanupAudit([string]$HistoryDirectory,$Record){
    # JSONL: one compressed object per line, rotated at 5 MB keeping one previous file.
    [void][IO.Directory]::CreateDirectory($HistoryDirectory)
    $path=Get-SafeCleanupAuditPath $HistoryDirectory
    if([IO.File]::Exists($path) -and (New-Object IO.FileInfo $path).Length -ge 5MB){
        $old=Join-Path $HistoryDirectory 'Cleanup-Audit.previous.jsonl'
        if([IO.File]::Exists($old)){[IO.File]::Delete($old)}
        [IO.File]::Move($path,$old)
    }
    if(-not $Record.PSObject.Properties['When']){$Record|Add-Member -NotePropertyName When -NotePropertyValue ([datetime]::UtcNow.ToString('o'))}
    [IO.File]::AppendAllText($path,(($Record|ConvertTo-Json -Depth 6 -Compress)+[Environment]::NewLine),[Text.UTF8Encoding]::new($false))
}

function Read-SafeCleanupAudit([string]$HistoryDirectory){
    # Reads the previous and current files so a run that spans a rotation is still complete. Skips unreadable lines
    # and records from older versions (which have no Event field).
    $records=[Collections.Generic.List[object]]::new()
    foreach($name in @('Cleanup-Audit.previous.jsonl','Cleanup-Audit.jsonl')){
        $path=Join-Path $HistoryDirectory $name
        if(-not [IO.File]::Exists($path)){continue}
        foreach($line in [IO.File]::ReadAllLines($path)){
            if([string]::IsNullOrWhiteSpace($line)){continue}
            try{$record=$line|ConvertFrom-Json;if($record.PSObject.Properties['Event'] -and $record.PSObject.Properties['RunId']){$records.Add($record)}}catch{}
        }
    }
    return $records.ToArray()
}

# ---------------- Run orchestration ----------------

function Get-DefaultFreeSpace([string]$Path){return [int64]([IO.DriveInfo][IO.Path]::GetPathRoot($Path)).AvailableFreeSpace}

function Invoke-SafeCleanupRun {
    # Cleans validated locations one at a time with correlated audit records:
    #   RunStarted -> (LocationStarted -> deletion -> LocationFinished)* -> RunFinished
    # LocationStarted is written before any deletion, so an interrupted location is always detectable.
    # Estimated bytes (from the confirmation preview), deleted bytes and the free-space change are kept separate.
    [CmdletBinding()]param(
        [Parameter(Mandatory)][object[]]$Targets,
        [Parameter(Mandatory)][string]$HistoryDirectory,
        [string]$RunId=([guid]::NewGuid().ToString('N')),
        [string]$Mode='Batch',
        [scriptblock]$ShouldStop={$false},
        [scriptblock]$GetStopReason={'Stop requested'},
        [scriptblock]$OnProgress={param($state)},
        [scriptblock]$GetFreeSpace={param($p) Get-DefaultFreeSpace $p}
    )
    $requested=@($Targets|ForEach-Object{if($_ -is [string]){[pscustomobject]@{Path=$_;EstimatedBytes=$null;EstimatedFiles=$null}}else{$_}})
    $estimates=@{};foreach($t in $requested){$key=$t.Path;try{$key=Get-LocalPath $t.Path}catch{};$estimates[$key.ToLowerInvariant()]=$t}
    $selection=Get-SafeCleanupTargets @($requested|ForEach-Object{[string]$_.Path})
    $locations=[Collections.Generic.List[object]]::new()
    $runOutcome='Completed';$stopReason='';$errorText=''
    $freeRunBefore=if($selection.Targets.Count){& $GetFreeSpace $selection.Targets[0].Path}else{$null}
    Write-SafeCleanupAudit $HistoryDirectory ([pscustomobject]@{Event='RunStarted';RunId=$RunId;Mode=$Mode;ProcessId=$PID;Locations=@($selection.Targets|ForEach-Object Path);Rejected=@($selection.Rejected|ForEach-Object{[pscustomobject]@{Requested=$_.Requested;Reason=$_.Reason}});FreeBefore=$freeRunBefore})
    try{
        $seq=0
        foreach($target in $selection.Targets){
            $seq++
            if(& $ShouldStop 'location'){$runOutcome='Cancelled';$stopReason=[string](& $GetStopReason);break}
            $estimate=$estimates[$target.Path.ToLowerInvariant()]
            $estimatedBytes=$null;$estimatedFiles=$null
            if($estimate){if($estimate.PSObject.Properties['EstimatedBytes']){$estimatedBytes=$estimate.EstimatedBytes};if($estimate.PSObject.Properties['EstimatedFiles']){$estimatedFiles=$estimate.EstimatedFiles}}
            $freeBefore=& $GetFreeSpace $target.Path
            Write-SafeCleanupAudit $HistoryDirectory ([pscustomobject]@{Event='LocationStarted';RunId=$RunId;Seq=$seq;Path=$target.Path;EstimatedBytes=$estimatedBytes;EstimatedFiles=$estimatedFiles;FreeBefore=$freeBefore})
            $location=$null;$locationError=''
            $index=$seq;$count=$selection.Targets.Count
            $progress={param($state) & $OnProgress ([pscustomobject]@{Seq=$index;Count=$count;Path=$state.Path;Processed=$state.Processed;Planned=$state.Planned;DeletedFiles=$state.DeletedFiles;DeletedBytes=$state.DeletedBytes;Failed=$state.Failed})}.GetNewClosure()
            try{$location=Invoke-SafeCleanupLocation -Path $target.Path -ShouldStop $ShouldStop -OnProgress $progress;if($location.Error){$locationError=$location.Error}}
            catch{$locationError=$_.Exception.Message}
            $after=Measure-SafeCleanupLocation $target.Path
            $freeAfter=& $GetFreeSpace $target.Path
            $record=[pscustomobject]@{Event='LocationFinished';RunId=$RunId;Seq=$seq;Path=$target.Path
                Outcome=$(if($location){$location.Outcome}elseif($locationError -in @($script:RefusedNotApproved,$script:RefusedMissing)){'Refused'}else{'Failed'})
                EstimatedBytes=$estimatedBytes;EstimatedFiles=$estimatedFiles
                DeletedFiles=$(if($location){$location.DeletedFiles}else{0});DeletedBytes=$(if($location){$location.DeletedBytes}else{[int64]0})
                FailedFiles=$(if($location){$location.Failed}else{0});FailureSamples=$(if($location){$location.FailureSamples}else{@()})
                SkippedLinks=$(if($location){$location.SkippedLinks}else{0});InaccessibleFolders=$(if($location){$location.InaccessibleFolders}else{0})
                VanishedFiles=$(if($location){$location.VanishedFiles}else{0});RemainingBytes=$after.Bytes;RemainingFiles=$after.Files
                FreeBefore=$freeBefore;FreeAfter=$freeAfter;FreeSpaceChange=$(if($null -ne $freeBefore -and $null -ne $freeAfter){[int64]$freeAfter-[int64]$freeBefore}else{$null});Error=$locationError}
            Write-SafeCleanupAudit $HistoryDirectory $record
            $locations.Add($record)
            if($record.Outcome -eq 'Failed'){throw "Cleanup of $($target.Path) failed: $locationError"}
            if($record.Outcome -eq 'Cancelled'){$runOutcome='Cancelled';$stopReason=[string](& $GetStopReason);break}
            if($record.Outcome -in @('Partial','Refused') -and $runOutcome -eq 'Completed'){$runOutcome='Partial'}
        }
        # A request that included paths refused at action time did not do everything it was asked to do.
        if($runOutcome -eq 'Completed' -and @($selection.Rejected|Where-Object{$_.Reason -notlike 'Already covered*'}).Count){$runOutcome='Partial'}
    }catch{$runOutcome='Failed';$errorText=$_.Exception.Message}
    finally{
        $freeRunAfter=if($selection.Targets.Count){& $GetFreeSpace $selection.Targets[0].Path}else{$null}
        [int64]$deleted=0;$deletedFiles=0;$failedFiles=0;foreach($l in $locations){$deleted+=[int64]$l.DeletedBytes;$deletedFiles+=[int]$l.DeletedFiles;$failedFiles+=[int]$l.FailedFiles}
        # The run estimate covers only accepted locations (refused requests are never part of the cleanup).
        $estimatedTotal=$null
        foreach($t in $selection.Targets){$e=$estimates[$t.Path.ToLowerInvariant()];if($e -and $e.PSObject.Properties['EstimatedBytes'] -and $null -ne $e.EstimatedBytes){if($null -eq $estimatedTotal){$estimatedTotal=[int64]0};$estimatedTotal+=[int64]$e.EstimatedBytes}}
        $summary=[pscustomobject]@{Event='RunFinished';RunId=$RunId;Mode=$Mode;Outcome=$runOutcome;StopReason=$stopReason;Error=$errorText
            LocationsPlanned=$selection.Targets.Count;LocationsFinished=$locations.Count;EstimatedBytes=$estimatedTotal;DeletedBytes=$deleted;DeletedFiles=$deletedFiles;FailedFiles=$failedFiles
            FreeBefore=$freeRunBefore;FreeAfter=$freeRunAfter;FreeSpaceChange=$(if($null -ne $freeRunBefore -and $null -ne $freeRunAfter){[int64]$freeRunAfter-[int64]$freeRunBefore}else{$null})}
        Write-SafeCleanupAudit $HistoryDirectory $summary
    }
    $summary|Add-Member -NotePropertyName Locations -NotePropertyValue $locations.ToArray()
    $summary|Add-Member -NotePropertyName Rejected -NotePropertyValue $selection.Rejected
    return $summary
}

# ---------------- Exclusivity and interrupted runs ----------------

function Get-SafeCleanupMutexName([string]$HistoryDirectory){
    $sha=[Security.Cryptography.SHA256]::Create()
    try{$hash=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath($HistoryDirectory).ToLowerInvariant()))).Replace('-','').Substring(0,16)}finally{$sha.Dispose()}
    return "Local\CDSA-SafeCleanup-$hash"
}

function Test-SafeCleanupRunning([string]$HistoryDirectory){
    # True while a cleanup worker for this history folder holds the run mutex.
    $mutex=New-Object Threading.Mutex($false,(Get-SafeCleanupMutexName $HistoryDirectory))
    try{
        $acquired=$false
        try{$acquired=$mutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$acquired=$true}
        if($acquired){$mutex.ReleaseMutex();return $false}
        return $true
    }finally{$mutex.Dispose()}
}

function Get-SafeCleanupRunSummaries([string]$HistoryDirectory){
    $records=@(Read-SafeCleanupAudit $HistoryDirectory)
    $runs=[ordered]@{}
    foreach($r in $records){if(-not $runs.Contains($r.RunId)){$runs[$r.RunId]=[Collections.Generic.List[object]]::new()};$runs[$r.RunId].Add($r)}
    foreach($id in $runs.Keys){
        $events=$runs[$id]
        $started=@($events|Where-Object Event -eq 'RunStarted')|Select-Object -First 1
        if(-not $started){continue}
        $finished=@($events|Where-Object Event -eq 'RunFinished')|Select-Object -First 1
        $locationStarts=@($events|Where-Object Event -eq 'LocationStarted')
        $locationEnds=@($events|Where-Object Event -eq 'LocationFinished')
        $open=@($locationStarts|Where-Object{$s=$_;-not @($locationEnds|Where-Object{$_.Seq -eq $s.Seq}).Count})
        [pscustomobject]@{RunId=$id;Started=$started;Finished=$finished;LocationsStarted=$locationStarts;LocationsFinished=$locationEnds;OpenLocations=$open
            Interrupted=(@($events|Where-Object Event -eq 'RunInterrupted').Count -gt 0);Reported=(@($events|Where-Object Event -eq 'RunReported').Count -gt 0)}
    }
}

function Format-SafeCleanupSize([int64]$Bytes){
    $sign=if($Bytes -lt 0){'-'}else{''};$value=[math]::Abs([double]$Bytes)
    if($value -ge 1GB){return ('{0}{1:N2} GB' -f $sign,($value/1GB))};if($value -ge 1MB){return ('{0}{1:N1} MB' -f $sign,($value/1MB))};return ('{0}{1:N0} KB' -f $sign,($value/1KB))
}

function Get-SafeCleanupRunReport($Summary){
    # Plain-language report that separates known results from unknown quantities.
    $lines=[Collections.Generic.List[string]]::new()
    [int64]$deleted=0;$files=0;foreach($l in $Summary.LocationsFinished){$deleted+=[int64]$l.DeletedBytes;$files+=[int]$l.DeletedFiles}
    $when=[string]$Summary.Started.When;$parsed=[datetime]::MinValue
    if([datetime]::TryParse($when,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind,[ref]$parsed)){$when=$parsed.ToLocalTime().ToString('yyyy-MM-dd HH:mm')}
    if($Summary.Finished){
        $reason=if($Summary.Finished.StopReason){" ($($Summary.Finished.StopReason))"}else{''}
        $lines.Add("Safe Cleanup started $when ended while the app was not showing it: $($Summary.Finished.Outcome)$reason.")
        $lines.Add("Known: $files file(s) deleted ($(Format-SafeCleanupSize $deleted)) across $(@($Summary.LocationsFinished).Count) location(s).")
    }else{
        $lines.Add("Safe Cleanup started $when was interrupted before it could record its result (the app or computer may have stopped). Nothing resumes automatically.")
        foreach($open in $Summary.OpenLocations){$lines.Add("Unknown: how much of $($open.Path) was deleted; it was in progress when the run stopped.")}
        if(@($Summary.LocationsFinished).Count){$lines.Add("Known from finished locations: $files file(s) deleted ($(Format-SafeCleanupSize $deleted)) across $(@($Summary.LocationsFinished).Count) location(s).")}else{$lines.Add('No location finished before the interruption.')}
        $notStarted=@($Summary.Started.Locations).Count-@($Summary.LocationsStarted).Count
        if($notStarted -gt 0){$lines.Add("Not started: $notStarted location(s); nothing was removed there.")}
        $lines.Add('Run a new analysis and review before cleaning again.');return ($lines -join ' ')
    }
    $lines.Add('Nothing resumes automatically. Run a new analysis and review before cleaning again.')
    return ($lines -join ' ')
}

function Get-UnreportedSafeCleanupRuns([string]$HistoryDirectory){
    # Runs whose outcome the user has not been shown. Returns nothing while a cleanup is still running.
    if(Test-SafeCleanupRunning $HistoryDirectory){return @()}
    return @(Get-SafeCleanupRunSummaries $HistoryDirectory|Where-Object{-not $_.Reported})
}

function Complete-SafeCleanupRunReport([string]$HistoryDirectory,$Summary,[string]$Reason){
    # Records that the run was reported (and, if it never finished, that it was interrupted). Never resumes deletion.
    if(-not $Summary.Finished -and -not $Summary.Interrupted){
        [int64]$deleted=0;foreach($l in $Summary.LocationsFinished){$deleted+=[int64]$l.DeletedBytes}
        Write-SafeCleanupAudit $HistoryDirectory ([pscustomobject]@{Event='RunInterrupted';RunId=$Summary.RunId;Reason=$Reason;KnownDeletedBytes=$deleted;OpenLocations=@($Summary.OpenLocations|ForEach-Object Path);UnknownNote='Deletion inside open locations is unknown.'})
    }
    Write-SafeCleanupAudit $HistoryDirectory ([pscustomobject]@{Event='RunReported';RunId=$Summary.RunId})
}

Export-ModuleMember -Function Test-NoLinkInChain,Resolve-SafeCleanupTarget,Get-SafeCleanupTargets,Get-SafeCleanupInventory,Measure-SafeCleanupLocation,Invoke-SafeCleanupLocation,Write-SafeCleanupAudit,Read-SafeCleanupAudit,Invoke-SafeCleanupRun,Get-SafeCleanupMutexName,Test-SafeCleanupRunning,Get-SafeCleanupRunSummaries,Format-SafeCleanupSize,Get-SafeCleanupRunReport,Get-UnreportedSafeCleanupRuns,Complete-SafeCleanupRunReport,Get-SafeCleanupAuditPath
