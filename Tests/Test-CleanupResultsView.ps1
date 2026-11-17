#requires -Version 5.1
# Safe Cleanup results view (Get-SafeCleanupResultView, Get-SafeCleanupFailureCategory). Pure presentation of recorded
# run data; no files are touched. Expected values are stated from each scenario, not derived from the code:
#   - the "owner run" scenario reproduces the shape of a real 1.6.0-rc1 run (paths redacted): 515,214 files /
#     593,053,103 bytes deleted, 1,056 failures, 458 skipped links, +379,338,752 bytes free, 249.6 s.
param()
$ErrorActionPreference='Stop';Set-StrictMode -Version Latest
$app=Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $app 'Modules\SafeCleanup.psm1') -Force
$script:checks=0;function Assert([bool]$Condition,[string]$Name){if(-not $Condition){throw "FAILED: $Name"};$script:checks++}
$savedCulture=[Threading.Thread]::CurrentThread.CurrentCulture;$savedLocal=$env:LOCALAPPDATA;$savedRoaming=$env:APPDATA
try{
[Threading.Thread]::CurrentThread.CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo('en-US')
# Display paths are shortened against these (restored in finally; CI runs several scripts in one process).
$env:LOCALAPPDATA='C:\Users\U\AppData\Local';$env:APPDATA='C:\Users\U\AppData\Roaming'

# --- Failure classification: Windows error code first, English message only as a fallback for older samples ---
$cases=@(
    @('C:\T\a.tmp : Windows refused the deletion (error 32): The process cannot access the file because it is being used by another process','InUse'),
    @('C:\T\a.tmp : Windows refused the deletion (error 33): The process cannot access the file because another process has locked a portion of the file','InUse'),
    @('C:\T\a.tmp : Windows refused the deletion (error 5): Access is denied','AccessDenied'),
    @('C:\T\a.tmp : Windows refused the deletion (error 5): Zugriff verweigert','AccessDenied'),
    @('C:\T\a.tmp : Windows refused the deletion (error 32): Der Prozess kann nicht auf die Datei zugreifen','InUse'),
    @('C:\T\a.tmp : Windows refused the deletion (error 1920): The file cannot be accessed by the system','Unknown'),
    @('C:\T\a.tmp : Windows refused the deletion: The process cannot access the file because it is being used by another process','InUse'),
    @('C:\T\a.tmp : Windows refused the deletion: Access is denied','AccessDenied'),
    @('C:\T\a.tmp : Windows refused the deletion: Zugriff verweigert','Unknown'),
    @('C:\T\a.tmp : The item became a link after listing; not followed.','SafetySkip'),
    @('C:\T\a.tmp : A folder in the path was replaced by a link after listing; not followed.','SafetySkip'),
    @('C:\T\a.tmp : Its real location is outside the approved folder (a link in the path); not followed.','SafetySkip'),
    @('C:\T\a.tmp : The item changed type after listing; not deleted.','SafetySkip'),
    @('C:\T\a.tmp : Outside the approved location; not deleted.','SafetySkip'),
    @('C:\Users\x\link in name : Windows refused the deletion (error 5): Access is denied','AccessDenied'),
    @('C:\T\something odd','Unknown')
)
foreach($c in $cases){$got=Get-SafeCleanupFailureCategory $c[0];Assert ($got -eq $c[1]) "category of '$($c[0])' is $($c[1]) (got $got)"}

# --- Owner-run scenario (Partial: items remain) ---
$inUse=1..20|ForEach-Object{"C:\Users\U\AppData\Local\Temp\f$_.tmp : Windows refused the deletion: The process cannot access the file because it is being used by another process"}
$slack=@('C:\Users\U\AppData\Roaming\Slack\Cache\journal.baj : Windows refused the deletion: The process cannot access the file because it is being used by another process')+(0..3|ForEach-Object{"C:\Users\U\AppData\Roaming\Slack\Cache\data_$_ : Windows refused the deletion: Access is denied"})+@('C:\Users\U\AppData\Roaming\Slack\Cache\index : Windows refused the deletion: Access is denied')
$loc1=[pscustomobject]@{Event='LocationFinished';Seq=1;Path='C:\Users\U\AppData\Local\Temp';Outcome='Partial';DeletedFiles=514811;DeletedBytes=[int64](482.9*1MB);FailedFiles=1050;FailureSamples=$inUse;SkippedLinks=458;InaccessibleFolders=0;VanishedFiles=0;RemainingBytes=[int64](80.2*1MB);RemainingFiles=1056;FreeSpaceChange=291774464}
$loc2=[pscustomobject]@{Event='LocationFinished';Seq=2;Path='C:\Users\U\AppData\Roaming\Slack\Cache';Outcome='Partial';DeletedFiles=403;DeletedBytes=[int64](82.7*1MB);FailedFiles=6;FailureSamples=$slack;SkippedLinks=0;InaccessibleFolders=0;VanishedFiles=0;RemainingBytes=[int64](48.2*1MB);RemainingFiles=6;FreeSpaceChange=87572480}
$fin=[pscustomobject]@{Event='RunFinished';Outcome='Partial';StopReason='';Error='';DeletedFiles=515214;DeletedBytes=593053103;FailedFiles=1056;EstimatedBytes=726322348;FreeSpaceChange=379338752;When='2026-11-17T12:25:51.0000000Z'}
$started=[pscustomobject]@{Event='RunStarted';When='2026-11-17T12:21:41.3905052Z'}
$v=Get-SafeCleanupResultView -Finished $fin -Locations @($loc1,$loc2) -Started $started
Assert ($v.Kind -eq 'Remaining' -and $v.Title -eq 'Cleanup completed - some items remain' -and $v.Tone -eq 'Warning') 'a run with failures is "completed - some items remain"'
Assert ($v.DeletedFilesText -eq '515,214 files' -and $v.DeletedBytesText -eq '565.6 MB') 'deleted files and size use the run totals (515,214 / 565.6 MB)'
Assert ($v.FreeText -eq '+361.8 MB' -and $v.EstimateText -eq '692.7 MB') 'measured free-space change and the estimate are separate values'
Assert ($v.DurationText -eq '4m 10s') 'duration without DurationSeconds falls back to the audit start/finish times (249.6 s -> 4m 10s)'
Assert ($v.RemainingFilesText -eq '1,056') 'files left = the run failure total, not the sample count'
Assert (@($v.Locations).Count -eq 2 -and $v.Locations[0].Deleted -eq '514,811 files (482.9 MB)' -and $v.Locations[0].Remaining -eq '80.2 MB in 1,056 files' -and $v.Locations[0].Failed -eq '1,050' -and $v.Locations[0].Links -eq '458') 'per-location deleted, remaining, failures and links'
Assert ($v.ExampleCounts['InUse'] -eq 21 -and $v.ExampleCounts['AccessDenied'] -eq 5 -and -not $v.ExampleCounts.Contains('Unknown')) 'samples classified: 21 in use, 5 access denied'
$reasons=$v.Reasons -join ' | '
Assert ($reasons -like '*1,056 files could not be removed*' -and $reasons -like '*Recorded examples (26 of 1,056): 21 in use by another app, 5 access denied*not how many files each cause affected*') 'reasons are presented as examples, never extrapolated to totals'
Assert ($reasons -like '*458 links skipped on purpose*never followed or removed*') 'skipped links are explained as intentional'
Assert (($v.Actions -join ' ') -like '*Close the apps that use these files*' -and ($v.Actions -join ' ') -like '*never changes permissions or runs as administrator*') 'actions: close apps; protected files are left alone'
Assert (-not (($v.Actions -join ' ') -match 'force|kill|take ownership')) 'no action suggests force-closing apps or taking ownership'
Assert (@($v.RetryPaths).Count -eq 2 -and $v.RetryPaths[0] -eq 'C:\Users\U\AppData\Local\Temp') 'both locations with items left are offered for Review again, by their full paths'
Assert ($v.Locations[0].Path -eq '%LOCALAPPDATA%\Temp' -and $v.Locations[0].FullPath -eq 'C:\Users\U\AppData\Local\Temp' -and $v.Locations[1].Path -eq '%APPDATA%\Slack\Cache') 'locations are displayed with familiar folder names; the full path is kept'
$ex=@($v.Examples|Where-Object{$_.Path -eq '%APPDATA%\Slack\Cache\index'})[0]
Assert ($ex -and $ex.Detail -eq 'Access is denied' -and $ex.Label -eq 'Access denied') 'examples show a short Windows message and the cause label'
Assert (($v.Notes -join ' ') -like '*estimated 692.7 MB*' -and ($v.Notes -join ' ') -like '*shown separately from the size deleted*') 'notes explain the estimate and the free-space measurement'

# --- Completed (only skipped links; links are not remaining work) ---
$okLoc=[pscustomobject]@{Path='C:\T';Outcome='Completed';DeletedFiles=10;DeletedBytes=[int64]10240;FailedFiles=0;FailureSamples=@();SkippedLinks=2;InaccessibleFolders=0;VanishedFiles=1;RemainingBytes=[int64]0;RemainingFiles=0;DurationSeconds=1.25}
$v=Get-SafeCleanupResultView -Finished ([pscustomobject]@{Outcome='Completed';DeletedFiles=10;DeletedBytes=10240;FailedFiles=0;EstimatedBytes=10240;FreeSpaceChange=8192;DurationSeconds=1.25;When='2026-11-17T10:00:00Z'}) -Locations @($okLoc)
Assert ($v.Kind -eq 'Completed' -and $v.Title -eq 'Cleanup completed' -and $v.Tone -eq 'Good' -and $v.DurationText -eq '1s') 'completed run'
Assert (@($v.RetryPaths).Count -eq 0 -and $v.Locations[0].Result -eq 'Cleaned' -and $v.Locations[0].Time -eq '1.3 s') 'nothing left: no retry; per-location time shown'
Assert (($v.Reasons -join ' ') -like '*2 links skipped on purpose*' -and ($v.Reasons -join ' ') -like '*1 file already gone*') 'links and vanished files are explained even when completed'
Assert ($v.FreeText -eq '+8 KB') 'positive free-space change shown with a plus sign'
# Result.json can hold an empty sample list as an empty object ({}); it must not become an "unknown cause" example.
$fromJson=('{"Path":"C:\\T","Outcome":"Completed","DeletedFiles":1,"DeletedBytes":1,"FailedFiles":0,"FailureSamples":{},"InaccessibleSamples":{},"SkippedLinks":0,"InaccessibleFolders":0,"VanishedFiles":0,"RemainingBytes":0,"RemainingFiles":0}'|ConvertFrom-Json)
$v=Get-SafeCleanupResultView -Finished ([pscustomobject]@{Outcome='Completed';DeletedFiles=1;DeletedBytes=1;FailedFiles=0}) -Locations @($fromJson)
Assert (@($v.Examples).Count -eq 0 -and $v.ExampleCounts.Count -eq 0) 'an empty sample list read back as {} yields no examples'

# --- Stopped ---
$stopLoc=[pscustomobject]@{Path='C:\T';Outcome='Cancelled';DeletedFiles=200;DeletedBytes=[int64]102400;FailedFiles=0;FailureSamples=@();SkippedLinks=0;InaccessibleFolders=0;VanishedFiles=0;RemainingBytes=$null;RemainingFiles=$null}
$v=Get-SafeCleanupResultView -Finished ([pscustomobject]@{Outcome='Cancelled';StopReason='Stopped by user';DeletedFiles=200;DeletedBytes=102400;FailedFiles=0;EstimatedBytes=$null;FreeSpaceChange=$null}) -Locations @($stopLoc)
Assert ($v.Kind -eq 'Stopped' -and $v.Title -eq 'Cleanup stopped' -and $v.Headline -eq 'Stopped safely after 200 files (100 KB).') 'stopped run'
Assert ($v.Locations[0].Remaining -eq 'Not measured (stopped)' -and @($v.RetryPaths).Count -eq 1 -and $v.FreeText -eq 'Unknown' -and $v.EstimateText -eq 'Not available' -and $v.DurationText -eq 'Unknown') 'unknown values are labelled, not invented'
Assert (($v.Actions -join ' ') -like '*Stopped (Stopped by user) after the current file*nothing resumes automatically*') 'stop explanation'

# --- Failed, with unreadable folders and unknown / safety causes ---
$badLoc=[pscustomobject]@{Path='C:\T';Outcome='Failed';DeletedFiles=100;DeletedBytes=[int64]51200;FailedFiles=2;FailureSamples=@('C:\T\x : Windows refused the deletion (error 1920): The file cannot be accessed by the system','C:\T\y : The item became a link after listing; not followed.');SkippedLinks=0;InaccessibleFolders=3;InaccessibleSamples=@('C:\T\locked : Access to the path is denied.');VanishedFiles=0;RemainingBytes=[int64]4096;RemainingFiles=4}
$v=Get-SafeCleanupResultView -Finished ([pscustomobject]@{Outcome='Failed';Error='Cleanup of C:\T failed: disk error';DeletedFiles=100;DeletedBytes=51200;FailedFiles=2}) -Locations @($badLoc)
Assert ($v.Kind -eq 'Failed' -and $v.Tone -eq 'Bad' -and $v.Title -eq 'Cleanup failed') 'failed run'
Assert ($v.ExampleCounts['Unknown'] -eq 1 -and $v.ExampleCounts['SafetySkip'] -eq 1 -and @($v.Examples|Where-Object Category -eq 'Unreadable').Count -eq 1) 'unknown, safety-skip and unreadable-folder examples are kept apart'
Assert (($v.Reasons -join ' ') -like '*3 folders could not be read*') 'unreadable folders are counted from the exact total'
$acts=$v.Actions -join ' '
Assert ($acts -like '*disk error*' -and $acts -like '*skipped for safety*' -and $acts -like '*open the details folder*') 'failure actions name the error and the next steps'

# --- Interrupted (no finish record) ---
$doneLoc=[pscustomobject]@{Path='C:\A';Outcome='Completed';DeletedFiles=5;DeletedBytes=[int64]5120;FailedFiles=0;FailureSamples=@();SkippedLinks=0;InaccessibleFolders=0;VanishedFiles=0;RemainingBytes=[int64]0;RemainingFiles=0}
$v=Get-SafeCleanupResultView -Finished $null -Locations @($doneLoc) -Started ([pscustomobject]@{When='2026-11-17T09:00:00Z'}) -OpenLocations @([pscustomobject]@{Path='C:\B'})
Assert ($v.Kind -eq 'Interrupted' -and $v.Title -like 'Cleanup interrupted*' -and $v.Headline -eq 'At least 5 files (5 KB) deleted; how much was deleted in the interrupted location is unknown.' -and $v.DeletedFilesText -eq 'At least 5 files') 'interrupted run: known totals are a lower bound'
$v0=Get-SafeCleanupResultView -Finished $null -Locations @() -Started ([pscustomobject]@{When='2026-11-17T09:00:00Z'}) -OpenLocations @([pscustomobject]@{Path='C:\B'})
Assert ($v0.DeletedFilesText -eq 'Unknown' -and $v0.DeletedBytesText -eq 'unknown amount' -and $v0.Headline -eq 'How much was deleted in the interrupted location is unknown.') 'interrupted with nothing finished: deleted is Unknown, never "0 files"'
Assert (@($v.Locations|Where-Object{$_.Path -eq 'C:\B' -and $_.Deleted -eq 'Unknown'}).Count -eq 1 -and $v.FreeText -eq 'Unknown') 'the open location is Unknown'
Assert ((($v.Actions -join ' ') -like '*Nothing resumes automatically*') -and $v.FinishedText -like 'Started *') 'interrupted: nothing resumes'

# --- Review findings (rc2): Partial without failed files, locations never reached, tile after a stop, wording ---
$clean=[pscustomobject]@{Path='C:\A';Outcome='Completed';DeletedFiles=10;DeletedBytes=[int64]10240;FailedFiles=0;FailureSamples=@();SkippedLinks=0;InaccessibleFolders=0;VanishedFiles=0;RemainingBytes=[int64]0;RemainingFiles=0}
$refusedLoc=[pscustomobject]@{Path='C:\Gone';Outcome='Refused';DeletedFiles=0;DeletedBytes=[int64]0;FailedFiles=0;FailureSamples=@();SkippedLinks=0;InaccessibleFolders=0;VanishedFiles=0;RemainingBytes=$null;RemainingFiles=$null;Error='The selected folder no longer exists.'}
$v=Get-SafeCleanupResultView -Finished ([pscustomobject]@{Outcome='Partial';DeletedFiles=10;DeletedBytes=10240;FailedFiles=0}) -Locations @($clean,$refusedLoc) -Rejected @([pscustomobject]@{Requested='C:\Other';Reason='This location is not an approved safe-cleanup handler.'},[pscustomobject]@{Requested='C:\A\sub';Reason='Already covered by another selected location.'})
Assert ($v.Headline -eq '10 files deleted (10 KB); 2 locations not cleaned.') 'a Partial run without failed files says what was not cleaned, not "0 could not be removed"'
$r=$v.Reasons -join ' | '
Assert ($r -like '*Not cleaned: C:\Gone - The selected folder no longer exists.*' -and $r -like '*Not cleaned: C:\Other - This location is not an approved*' -and $r -notlike '*C:\A\sub*') 'refused and rejected locations are explained; an overlapping duplicate is not'
Assert (@($v.RetryPaths).Count -eq 0 -and (($v.Actions -join ' ') -like '*refused by the safety checks*')) 'refused locations are not offered for Review again; the action explains why'
$unread=[pscustomobject]@{Path='C:\U';Outcome='Partial';DeletedFiles=4;DeletedBytes=[int64]4096;FailedFiles=0;FailureSamples=@();SkippedLinks=0;InaccessibleFolders=1;InaccessibleSamples=@('C:\U\x : Access to the path is denied.');VanishedFiles=0;RemainingBytes=[int64]0;RemainingFiles=0}
$v=Get-SafeCleanupResultView -Finished ([pscustomobject]@{Outcome='Partial';DeletedFiles=4;DeletedBytes=4096;FailedFiles=0}) -Locations @($unread)
Assert ($v.Headline -eq '4 files deleted (4 KB); 1 folder could not be read.' -and (($v.Actions -join ' ') -like '*does not change their permissions*')) 'an unreadable folder alone is explained in the headline and actions'
# Stopped in location 1 of 3: locations 2 and 3 were never reached and must be offered again.
$stopped1=[pscustomobject]@{Path='C:\L1';Outcome='Cancelled';DeletedFiles=5;DeletedBytes=[int64]5120;FailedFiles=0;FailureSamples=@();SkippedLinks=0;InaccessibleFolders=0;VanishedFiles=0;RemainingBytes=$null;RemainingFiles=$null}
$v=Get-SafeCleanupResultView -Finished ([pscustomobject]@{Outcome='Cancelled';StopReason='Stopped by user';DeletedFiles=5;DeletedBytes=5120;FailedFiles=0}) -Locations @($stopped1) -Started ([pscustomobject]@{When='2026-11-17T10:00:00Z';Locations=@('C:\L1','C:\L2','C:\L3')})
Assert ((@($v.RetryPaths) -join ',') -eq 'C:\L1,C:\L2,C:\L3') 'after a stop, Review again covers the current location and those never reached'
Assert (@($v.Locations|Where-Object{$_.Result -eq 'Not reached' -and $_.Remaining -eq 'Not touched'}).Count -eq 2 -and (($v.Reasons -join ' ') -like '*2 locations not reached*nothing was touched there*')) 'locations never reached are listed and explained'
Assert ($v.LeftTileLabel -eq 'LEFT FOR LATER' -and $v.LeftTileValue -eq 'Not all reached') 'after a stop the tile does not claim "0 files left in place"'
# Zero-byte files left still count as something to review again; a duration from a clock change is Unknown.
$zero=[pscustomobject]@{Path='C:\Z';Outcome='Partial';DeletedFiles=1;DeletedBytes=[int64]0;FailedFiles=2;FailureSamples=@('C:\Z\a : Windows refused the deletion (error 1224): The requested operation cannot be performed on a file with a user-mapped section open.');SkippedLinks=0;InaccessibleFolders=0;VanishedFiles=0;RemainingBytes=[int64]0;RemainingFiles=2}
$v=Get-SafeCleanupResultView -Finished ([pscustomobject]@{Outcome='Partial';DeletedFiles=1;DeletedBytes=0;FailedFiles=2;StartedAt='2026-11-17T10:00:00Z';When='2026-11-17T09:00:00Z'}) -Locations @($zero)
Assert ((@($v.RetryPaths) -join ',') -eq 'C:\Z') 'zero-byte files left are still offered for Review again'
Assert ($v.ExampleCounts['InUse'] -eq 1) 'error 1224 (file mapped by another app) is classified as in use'
Assert ($v.DurationText -eq 'Unknown' -and $v.RateText -eq '' -and $v.Headline -eq '1 file deleted (0 KB); 2 files could not be removed.') 'a negative duration is Unknown and left out of the headline; singular wording'
Assert ((Split-SafeCleanupSample 'C:\T\a.tmp : Windows refused the deletion (error 5): odd : message').Reason -eq 'Windows refused the deletion (error 5): odd : message') 'a sample is split at the first separator, so a message containing " : " stays whole'
Assert ((Get-SafeCleanupFailureCategory 'C:\T\a : Windows refused the deletion: Verknuepfung gesperrt') -eq 'Unknown') 'a translated message containing "link"-like words is not mistaken for a safety skip'

Write-Output "$script:checks cleanup results-view checks passed."
}finally{[Threading.Thread]::CurrentThread.CurrentCulture=$savedCulture;$env:LOCALAPPDATA=$savedLocal;$env:APPDATA=$savedRoaming}
