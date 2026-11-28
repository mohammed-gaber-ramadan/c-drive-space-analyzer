#requires -Version 5.1
# Safe Cleanup results: which apps are using the files left in place (Modules\InUseCheck.psm1, worker -Mode InUseCheck).
# Expected results come from each scenario's own definition (the fixture's held files and helper process IDs, and the
# wording rules in the brief), never from running the code under test.
#   Part A  pure view model: supported attribution, Windows service, unknown (none reported / error), partial (file cap
#           and time budget), lookup unavailable, a batch-only result that must not be attributed per file, overlap.
#   Part B  re-validation before any check: outside the location, behind a junction, gone, not in use, not approved.
#   Part C  real Windows Restart Manager: two helper powershell.exe processes, each holding a DIFFERENT disposable file
#           open with FileShare.None. Each file must be attributed to its own helper (PID match) and a file nobody holds
#           must get no attribution. A two-file batch query shows why batch results are never used per file.
#   Part D  the worker's InUseCheck mode end to end (Result.json in, InUse-Check.json out), and its bounds.
# Only this test's own helper processes are stopped, in finally. LOCALAPPDATA/APPDATA point into the fixture and are
# restored in finally (CI runs several scripts in one process).
param([Parameter(Mandatory)][string]$TestDirectory)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$app=Split-Path $PSScriptRoot -Parent
$script:checks=0;function Assert([bool]$Condition,[string]$Name){if(-not $Condition){throw "FAILED: $Name"};$script:checks++}
$testRoot=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($TestDirectory)
if($testRoot.TrimEnd('\').Length -le 3){throw 'Refusing to run: TestDirectory must not be a drive root.'}
$root=Join-Path $testRoot ([guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($root)
$savedLocal=$env:LOCALAPPDATA;$savedRoaming=$env:APPDATA;$savedCulture=[Threading.Thread]::CurrentThread.CurrentCulture
$helpers=[Collections.Generic.List[Diagnostics.Process]]::new()
try{
[Threading.Thread]::CurrentThread.CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo('en-US')
Import-Module (Join-Path $app 'Modules\InUseCheck.psm1') -Force
Import-Module (Join-Path $app 'Modules\SafeCleanup.psm1')

# ---------------- Part A: pure view model ----------------
$now=[datetime]::UtcNow.ToString('o');$hhmm=([datetime]::Parse($now,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind)).ToLocalTime().ToString('HH:mm')
function New-Holder([string]$Name,[int]$ProcessId,[int]$Type=1,[string]$Service=''){[pscustomobject]@{AppName=$Name;ServiceName=$Service;ProcessId=$ProcessId;StartTime=$null;AppType=$Type}}
function New-File([string]$Path,[int64]$Bytes,[string]$Status,[object[]]$Holders=@(),[int]$Code=0){[pscustomobject]@{Path=$Path;Bytes=$Bytes;Status=$Status;Error=$Code;Holders=$Holders}}
function New-Check([object[]]$Files,[int]$Recorded,[hashtable]$Extra=@{}){
    $c=[ordered]@{SchemaVersion=1;Kind='PerFile';Outcome='Completed';CheckedAt=$now;ElapsedSeconds=0.2;FileCap=50;TimeBudgetSeconds=5;RecordedFailedFiles=$Recorded;RecordedSamples=$Recorded;RecordedInUse=$Recorded
        Eligible=$Files.Count;Checked=$Files.Count;NotCheckedCap=0;NotCheckedTime=0;StoppedByTime=$false;NotRevalidated=@();Files=$Files;Batches=@()}
    foreach($k in $Extra.Keys){$c[$k]=$Extra[$k]}
    # Round-trip through JSON, as the app reads it from InUse-Check.json.
    return ([pscustomobject]$c|ConvertTo-Json -Depth 8|ConvertFrom-Json)
}
# A1 supported attribution: 2 files held by one app, 1 by another (each file confirmed in its own session).
$sync=New-Holder 'Contoso Sync' 100;$browser=New-Holder 'Fabrikam Browser' 200
$v=Get-InUseCheckView -Check (New-Check @((New-File 'C:\T\a' 1MB 'Attributed' @($sync)),(New-File 'C:\T\b' 1MB 'Attributed' @($sync)),(New-File 'C:\T\c' 512KB 'Attributed' @($browser))) 3)
Assert ($v.State -eq 'Done' -and $v.Status -eq 'Windows identified 2 apps using files that were left in place.') 'A1: status names the number of apps identified'
Assert ($v.Lines[0] -eq 'Windows reported that Contoso Sync is using 2 files checked here (2.0 MB). Close Contoso Sync normally, then choose Review again.') "A1: friendly name, per-file count, size and one practical step (got '$($v.Lines[0])')"
Assert ($v.Lines[1] -eq 'Windows reported that Fabrikam Browser is using 1 file checked here (512 KB). Close Fabrikam Browser normally, then choose Review again.') 'A1: second app with its own count'
Assert ($v.Coverage -eq "Checked 3 of 3 recorded in-use files at $hhmm.") "A1: full coverage with the check time (got '$($v.Coverage)')"
Assert ($v.Note -like 'This is what Windows Restart Manager reported*not proof*never closes, signals or stops other programs.') 'A1: evidence note (reported, not proof; never closes apps)'
Assert (@($v.Attributed).Count -eq 2 -and $v.Attributed[0].Files -eq 2 -and $v.Attributed[0].Bytes -eq 2MB -and (@($v.Attributed[0].ProcessIds) -join ',') -eq '100') 'A1: per-app counts and sizes come only from per-file results'
# A2 Windows service and system component: never told to close; restart wording.
$v=Get-InUseCheckView -Check (New-Check @((New-File 'C:\T\s' 4KB 'Attributed' @(New-Holder 'Windows Search' 300 3 'WSearch')),(New-File 'C:\T\k' 4KB 'Attributed' @(New-Holder 'System' 4 1000))) 2)
$all=$v.Lines -join ' | '
Assert ($all -like '*Windows Search, a Windows service, is using 1 file checked here (4 KB). In use by Windows; these usually clear after a restart.*' -and $all -like '*System, a program Windows treats as critical, is using 1 file*usually clear after a restart.*') 'A2: services and critical processes get the restart wording'
Assert ($all -notmatch 'Close Windows Search|Close System') 'A2: the app never tells the user to close a Windows service or component'
# A2b File Explorer: close its windows, never the shell.
$v=Get-InUseCheckView -Check (New-Check @(New-File 'C:\T\e' 1KB 'Attributed' @(New-Holder 'Windows Explorer' 400 4)) 1)
Assert ($v.Lines[0] -like '*Windows Explorer is using 1 file*Close the File Explorer windows that show these folders, then choose Review again.') 'A2b: Explorer gets a "close its windows" step'
# A3 unknown: none reported, access denied, other error. Plain wording, no guess.
$v=Get-InUseCheckView -Check (New-Check @((New-File 'C:\T\n1' 1 'NoneReported'),(New-File 'C:\T\n2' 1 'NoneReported'),(New-File 'C:\T\d' 1 'Error' @() 5),(New-File 'C:\T\x' 1 'Error' @() 87)) 4)
$all=$v.Lines -join ' | '
Assert ($v.Status -eq 'Windows did not identify an app for the files checked.' -and @($v.Attributed).Count -eq 0) 'A3: no app is claimed when Windows names none'
Assert ($all -like '*Windows did not report any app for 2 files checked here. They may have been released since the cleanup*' -and $all -like '*could not identify the app for 1 file (access denied). The app does not guess.*' -and $all -like '*1 file (Windows error 87)*') 'A3: none-reported and error cases are said plainly'
# A4 partial: file cap.
$files=1..50|ForEach-Object{New-File "C:\T\p$_" 1KB 'Attributed' @($sync)}
$v=Get-InUseCheckView -Check (New-Check $files 312 @{Outcome='Partial';Eligible=312;NotCheckedCap=262;RecordedSamples=312;RecordedFailedFiles=312})
Assert ($v.Coverage -eq "Checked 50 of 312 recorded in-use files at $hhmm. 262 files not checked: the check stops after 50 files.") "A4: file-cap coverage is labelled (got '$($v.Coverage)')"
# A5 partial: time budget.
$files=1..30|ForEach-Object{New-File "C:\T\t$_" 1KB 'NoneReported'}
$v=Get-InUseCheckView -Check (New-Check $files 50 @{Outcome='Partial';Eligible=50;NotCheckedTime=20;StoppedByTime=$true})
Assert ($v.Coverage -eq "Checked 30 of 50 recorded in-use files at $hhmm. Check stopped after 5 seconds; 20 files not checked.") "A5: time-budget coverage is labelled (got '$($v.Coverage)')"
# A6 sample note: only recorded examples (up to 20 per location) can be checked.
$v=Get-InUseCheckView -Check (New-Check @(New-File 'C:\T\a' 1 'NoneReported') 21 @{RecordedSamples=26;RecordedFailedFiles=1056})
Assert ($v.Coverage -like '*Only the recorded examples were checked (up to 20 are kept per location); the other 1,030 files left in place were not checked.') 'A6: unrecorded files left in place are said to be unchecked'
# A7 lookup unavailable / unreadable / newer schema / checking.
$v=Get-InUseCheckView -Unavailable 'it did not finish within 30 seconds'
Assert ($v.State -eq 'Unavailable' -and $v.Status -eq 'App check unavailable: it did not finish within 30 seconds. The totals above are unchanged; you can still choose Review again.') 'A7: timeout is shown as "app check unavailable"'
Assert ((Get-InUseCheckView -Check $null).State -eq 'Unavailable' -and (Get-InUseCheckView -Check ([pscustomobject]@{Files=@()})).State -eq 'Unavailable') 'A7: a missing or schema-less result is unavailable'
Assert ((Get-InUseCheckView -Check ([pscustomobject]@{SchemaVersion=2})).Status -like '*newer version*') 'A7: a newer schema is not misread'
Assert ((Get-InUseCheckView -Checking).State -eq 'Checking') 'A7: checking state'
# A8 batch-only result: never attributed per file, never counted.
$v=Get-InUseCheckView -Check (New-Check @() 3 @{Kind='Batch';Checked=0;Batches=@([pscustomobject]@{Paths=@('C:\T\a','C:\T\b','C:\T\c');Holders=@($sync,$browser)})})
$all=$v.Lines -join ' | '
Assert ($all -eq 'For a group of 3 files checked together, Windows reported that one of these apps may be using some of them: Contoso Sync, Fabrikam Browser. It did not say which app uses which file.') "A8: batch result is worded as 'may be using some' (got '$all')"
Assert (@($v.Attributed).Count -eq 0 -and $all -notmatch 'is using \d' -and $all -notmatch 'Close ') 'A8: no per-app counts, sizes or close steps from a batch result'
# A9 one file held by two apps: counted for each, overlap said.
$v=Get-InUseCheckView -Check (New-Check @((New-File 'C:\T\o' 1KB 'Attributed' @($sync,$browser)),(New-File 'C:\T\p' 1KB 'Attributed' @($sync))) 2)
Assert ($v.Attributed[0].Name -eq 'Contoso Sync' -and $v.Attributed[0].Files -eq 2 -and $v.Attributed[1].Files -eq 1 -and ($v.Lines -join ' ') -like '*1 file is used by more than one app at once, so the counts above overlap.*') 'A9: overlap is stated'
# A10 two processes of the same app are one app; an unnamed process is not guessed.
$v=Get-InUseCheckView -Check (New-Check @((New-File 'C:\T\q' 1KB 'Attributed' @(New-Holder 'Fabrikam Browser' 201)),(New-File 'C:\T\r' 1KB 'Attributed' @(New-Holder 'Fabrikam Browser' 202)),(New-File 'C:\T\u' 1KB 'Attributed' @(New-Holder '' 777 5))) 3)
Assert ($v.Attributed[0].Files -eq 2 -and (@($v.Attributed[0].ProcessIds) -join ',') -eq '201,202' -and $v.Lines[0] -like 'Windows reported that Fabrikam Browser (2 processes) is using 2 files*Close Fabrikam Browser normally*') 'A10: same app across processes is one app, with its process count'
Assert ($v.Lines[1] -eq 'Windows reported that a program Windows did not name (process 777) is using 1 file checked here (1 KB). Windows did not say what kind of program this is, so the app suggests no step; these often clear after a restart.') "A10: unnamed program labelled, not guessed, and never told to close (got '$($v.Lines[1])')"
# A12 (review): one file held by two processes of the SAME app is not an overlap between apps.
$v=Get-InUseCheckView -Check (New-Check @(New-File 'C:\T\e1' 1KB 'Attributed' @((New-Holder 'Microsoft Edge' 501),(New-Holder 'Microsoft Edge' 502))) 1)
Assert (@($v.Attributed).Count -eq 1 -and ($v.Lines -join ' ') -notlike '*more than one app*') 'A12: two processes of one app on one file are not called an overlap'
# A13 (review): unknown kind (0) and critical (1000) never get a close step or a "part of Windows" claim.
$v=Get-InUseCheckView -Check (New-Check @((New-File 'C:\T\u0' 1KB 'Attributed' @(New-Holder 'MsMpEng.exe' 601 0)),(New-File 'C:\T\c1' 1KB 'Attributed' @(New-Holder 'Contoso Agent' 602 1000))) 2)
$all=$v.Lines -join ' | '
Assert ($all -like '*MsMpEng.exe is using 1 file*did not say what kind of program this is, so the app suggests no step*' -and $all -like '*Contoso Agent, a program Windows treats as critical, is using 1 file*does not suggest closing it*') "A13: unknown and critical holders are described without a close step (got '$all')"
Assert ($all -notmatch 'Close MsMpEng|Close Contoso Agent|part of Windows') 'A13: no close step and no "part of Windows" claim for them'
# A11 nothing recorded in use; not-revalidated reasons.
Assert ((Get-InUseCheckView -Check (New-Check @() 0 @{Outcome='NoCandidates'})).Status -like 'No file in this run was recorded as in use*') 'A11: no in-use files'
$v=Get-InUseCheckView -Check (New-Check @() 3 @{Checked=0;NotRevalidated=@([pscustomobject]@{Path='a';Reason='Gone'},[pscustomobject]@{Path='b';Reason='Link'},[pscustomobject]@{Path='c';Reason='Outside'})})
$all=$v.Lines -join ' | '
Assert ($all -like '*1 file not checked: it no longer exists.*' -and $all -like '*1 file not checked: a link is in its path, and links are never followed.*' -and $all -like '*1 file not checked: it is outside the cleaned location.*' -and $v.Status -eq 'No file could be checked.') 'A11: files that failed re-validation are listed as not checked'
# A14 owner case 1: a stopped check never reads as still running; partial results keep honest coverage.
$v=Get-InUseCheckView -Stopped
Assert ($v.State -eq 'Stopped' -and $v.Status -eq 'The app check was stopped before it finished; Windows did not report which apps use these files. The totals above are unchanged; you can still choose Review again.') 'A14: stopped with nothing checked'
$v=Get-InUseCheckView -Check (New-Check @(New-File 'C:\T\s1' 1KB 'Attributed' @($sync)) 3 @{Complete=$false;NotReached=2;Eligible=3}) -Stopped
Assert ($v.State -eq 'Stopped' -and $v.Lines[0] -like 'Windows reported that Contoso Sync is using 1 file checked here*' -and $v.Coverage -eq "Checked 1 of 3 recorded in-use files at $hhmm. The app check was stopped before it finished; 2 files not checked.") "A14: partial results are kept with honest coverage (got '$($v.Coverage)')"
$v=Get-InUseCheckView -Check (New-Check @(New-File 'C:\T\s1' 1KB 'NoneReported') 1 @{Complete=$false;NotReached=0}) -Stopped -StoppedWhy 'it did not finish within 30 seconds'
Assert ($v.Coverage -like '*The app check was stopped before it finished (it did not finish within 30 seconds); these results cover only the files it had already checked.') 'A14: everything checked before the stop is said honestly, with the reason'
Assert ((Get-InUseCheckView -Check (New-Check @() 1 @{Complete=$false;NotReached=1;Checked=0})).State -eq 'Stopped') 'A14: a snapshot marked incomplete is shown as stopped even without the switch'
foreach($s in @($v.Status,$v.Note,$all)){Assert ($s -notmatch '(?i)\b(kill|force|terminate|end task)\b') 'A: no wording suggests killing or forcing anything'}

# ---------------- Part B/C: real files, re-validation and real Restart Manager ----------------
$env:LOCALAPPDATA=Join-Path $root 'Local';$env:APPDATA=Join-Path $root 'Roaming'
$temp=Join-Path $env:LOCALAPPDATA 'Temp';[void][IO.Directory]::CreateDirectory($temp)
$outside=Join-Path $root 'Outside';[void][IO.Directory]::CreateDirectory($outside)
$held1=Join-Path $temp 'held-one.tmp';$held2=Join-Path $temp 'sub\held-two.tmp';$free=Join-Path $temp 'free.tmp';$denied=Join-Path $temp 'denied.tmp'
[void][IO.Directory]::CreateDirectory((Join-Path $temp 'sub'))
foreach($f in $held1,$free,$denied){[IO.File]::WriteAllBytes($f,(New-Object byte[] 1000))};[IO.File]::WriteAllBytes($held2,(New-Object byte[] 3000))
$outsideFile=Join-Path $outside 'held-outside.tmp';[IO.File]::WriteAllBytes($outsideFile,(New-Object byte[] 10))
$junction=Join-Path $temp 'link';[void](& cmd.exe /c mklink /J "$junction" "$outside");Assert ([IO.Directory]::Exists($junction)) 'fixture junction created'
$viaJunction=Join-Path $junction 'held-outside.tmp'
$sample={param($p,$code=32) "$p : Windows refused the deletion (error $code): The process cannot access the file because it is being used by another process"}
$result=[pscustomobject]@{RunId='fixture';Outcome='Partial';Locations=@([pscustomobject]@{Path=$temp;Outcome='Partial';FailedFiles=8
    FailureSamples=@((& $sample $held1),(& $sample $held2),(& $sample $free),(& $sample $viaJunction),(& $sample $outsideFile),(& $sample (Join-Path $temp 'gone.tmp')),"$denied : Windows refused the deletion (error 5): Access is denied",(& $sample $held1))})}
# B: re-validation (no Restart Manager call yet).
$sel=Get-InUseCheckCandidates $result
$cand=@($sel.Candidates|ForEach-Object Path)
Assert ($sel.RecordedInUse -eq 6 -and $sel.RecordedSamples -eq 8 -and $sel.RecordedFailedFiles -eq 8) 'B: distinct in-use files counted from the run record (6: 7 in-use samples, one recorded twice; the access-denied one is not in use)'
# Review finding: a literal %NAME% in a recorded file name is not expanded (the cleanup deletes by the literal name).
$literal=Join-Path $temp '%USERNAME%.tmp';[IO.File]::WriteAllBytes($literal,(New-Object byte[] 7))
$s3=Get-InUseCheckCandidates ([pscustomobject]@{Locations=@([pscustomobject]@{Path=$temp;Outcome='Partial';FailedFiles=1;FailureSamples=@(& $sample $literal)})})
Assert (@($s3.Candidates).Count -eq 1 -and $s3.Candidates[0].Path -eq $literal -and $s3.Candidates[0].Bytes -eq 7) 'B: a file literally named %USERNAME%.tmp is checked by its literal name'
[IO.File]::Delete($literal)
Assert ($cand.Count -eq 3 -and $held1 -in $cand -and $held2 -in $cand -and $free -in $cand) "B: exactly the 3 existing in-root files are eligible (got $($cand -join ', '))"
$reasons=@($sel.NotRevalidated|ForEach-Object{"$([IO.Path]::GetFileName($_.Path))=$($_.Reason)"}|Sort-Object) -join ','
Assert ($reasons -eq 'gone.tmp=Gone,held-outside.tmp=Link,held-outside.tmp=Outside') "B: junction, outside and gone files are refused before any check (got $reasons)"
Assert ((@($sel.Candidates|Where-Object Path -eq $held2)[0]).Bytes -eq 3000) 'B: size read from file metadata'
$notApproved=[pscustomobject]@{Locations=@([pscustomobject]@{Path=$outside;Outcome='Partial';FailedFiles=1;FailureSamples=@(& $sample $outsideFile)})}
$s2=Get-InUseCheckCandidates $notApproved
Assert (@($s2.Candidates).Count -eq 0 -and $s2.NotRevalidated[0].Reason -eq 'NotApproved') 'B: a location that is not an approved Safe Cleanup root is never checked'
# Every Restart Manager binding is a query; none can shut down or restart anything.
$source=[IO.File]::ReadAllText((Join-Path $app 'Modules\InUseCheck.psm1'))
$bound=@([regex]::Matches($source,'static extern int (\w+)')|ForEach-Object{$_.Groups[1].Value}|Sort-Object) -join ','
Assert ($bound -eq 'RmEndSession,RmGetList,RmRegisterResources,RmStartSession') "C: only Restart Manager query functions are bound (got $bound)"
Assert ($source -notmatch 'Stop-Process|\.Kill\(|TerminateProcess|CloseMainWindow') 'C: the module never stops or signals a process'

# C: two helpers, each holding a DIFFERENT file with FileShare.None.
function Start-Holder([string]$Path){
    $ready=$Path+'.ready'
    $cmd="`$s=[IO.File]::Open('$Path','Open','ReadWrite','None');[IO.File]::WriteAllText('$ready','1');Start-Sleep -Seconds 120"
    $p=Start-Process powershell.exe -ArgumentList @('-NoProfile','-NonInteractive','-Command',$cmd) -WindowStyle Hidden -PassThru
    $helpers.Add($p)
    $wait=[Diagnostics.Stopwatch]::StartNew();while(-not [IO.File]::Exists($ready) -and $wait.Elapsed.TotalSeconds -lt 30 -and -not $p.HasExited){Start-Sleep -Milliseconds 100}
    if(-not [IO.File]::Exists($ready)){throw "Helper for $Path did not start."}
    return $p
}
$p1=Start-Holder $held1;$p2=Start-Holder $held2
# The .ready markers are not part of the run record; remove them so the fixture stays as defined.
foreach($f in "$held1.ready","$held2.ready"){[IO.File]::Delete($f)}
$check=Invoke-InUseCheck -Result $result
$byPath=@{};foreach($f in $check.Files){$byPath[$f.Path]=$f}
$pids={param($f) @($f.Holders|ForEach-Object ProcessId|Sort-Object -Unique) -join ','}
Assert ($check.Checked -eq 3 -and $check.Outcome -eq 'Completed' -and -not $check.StoppedByTime) 'C: all 3 eligible files checked'
Assert ($byPath[$held1].Status -eq 'Attributed' -and (& $pids $byPath[$held1]) -eq "$($p1.Id)") "C: held-one.tmp is attributed to helper 1 only (PID $($p1.Id); got $(& $pids $byPath[$held1]))"
Assert ($byPath[$held2].Status -eq 'Attributed' -and (& $pids $byPath[$held2]) -eq "$($p2.Id)") "C: held-two.tmp is attributed to helper 2 only (PID $($p2.Id); got $(& $pids $byPath[$held2]))"
Assert ($byPath[$free].Status -eq 'NoneReported' -and @($byPath[$free].Holders).Count -eq 0) 'C: a file nobody holds gets no attribution'
Assert (@($byPath[$held1].Holders)[0].AppName -and $null -ne @($byPath[$held1].Holders)[0].StartTime) 'C: Windows supplied a friendly name and process start time'
$name=@($byPath[$held1].Holders)[0].AppName
$v=Get-InUseCheckView -Check ($check|ConvertTo-Json -Depth 8|ConvertFrom-Json)
Assert ($v.Attributed.Count -eq 1 -and $v.Attributed[0].Files -eq 2 -and (@($v.Attributed[0].ProcessIds|Sort-Object) -join ',') -eq (@($p1.Id,$p2.Id)|Sort-Object) -join ',') 'C: both helpers share one friendly name, so the app has 2 confirmed files from 2 processes'
Assert ($v.Lines[0] -eq "Windows reported that $name (2 processes) is using 2 files checked here ($(Format-SafeCleanupSize 4000)). Close $name normally, then choose Review again." -and ($v.Lines -join ' ') -like '*did not report any app for 1 file*' -and ($v.Lines -join ' ') -like '*1 file not checked: it no longer exists.*') 'C: real result wording'
# Batch: one session for both files lists both helpers, but cannot say which holds which.
$batch=Invoke-RestartManagerQuery @($held1,$held2)
Assert ((@($batch.Holders|ForEach-Object ProcessId|Sort-Object -Unique) -join ',') -eq ((@($p1.Id,$p2.Id)|Sort-Object) -join ',')) 'C: a two-file batch lists both helpers together (no per-file mapping), which is why the app queries one file per session'
$v=Get-InUseCheckView -Check (New-Check @() 2 @{Checked=0;Batches=@([pscustomobject]@{Paths=@($held1,$held2);Holders=$batch.Holders})})
Assert (@($v.Attributed).Count -eq 0 -and ($v.Lines -join ' ') -like '*may be using some of them*') 'C: the real batch result is never turned into per-file counts'
# Tester finding (PR #39): a file that changes between candidate selection and its own query is checked again just
# before the query, excluded and never queried. Fixture: race\gone.tmp is deleted, and the folder race\swap is replaced
# by a junction to an outside folder holding a file of the same name, after selection and before each file's query.
$race=Join-Path $temp 'race';$swap=Join-Path $race 'swap';[void][IO.Directory]::CreateDirectory($swap)
$raceGone=Join-Path $race 'gone.tmp';$raceSwap=Join-Path $swap 'held.tmp';$raceOk=Join-Path $race 'ok.tmp'
foreach($f in $raceGone,$raceSwap,$raceOk){[IO.File]::WriteAllBytes($f,(New-Object byte[] 5))}
$swapTarget=Join-Path $outside 'swapped';[void][IO.Directory]::CreateDirectory($swapTarget);[IO.File]::WriteAllBytes((Join-Path $swapTarget 'held.tmp'),(New-Object byte[] 9))
$raceResult=[pscustomobject]@{Locations=@([pscustomobject]@{Path=$temp;Outcome='Partial';FailedFiles=3;FailureSamples=@((& $sample $raceGone),(& $sample $raceSwap),(& $sample $raceOk))})}
$raceSel=Get-InUseCheckCandidates $raceResult
Assert (@($raceSel.Candidates).Count -eq 3) 'C/race: all 3 files pass the first check at selection'
$script:queried=[Collections.Generic.List[string]]::new()
$mutate={param($Path)
    if($Path -eq $raceGone){[IO.File]::Delete($raceGone)}
    if($Path -eq $raceSwap){[IO.Directory]::Move($swap,(Join-Path $race 'swap-moved'));[void](& cmd.exe /c mklink /J "$swap" "$swapTarget");if(-not [IO.Directory]::Exists($swap)){throw 'race junction not created'}}
}
$c=Invoke-InUseCheck -Result $raceResult -BeforeRecheck $mutate -Query {param($Path) $script:queried.Add($Path);Invoke-RestartManagerQuery @($Path)}
Assert (($script:queried -join ',') -eq $raceOk) "C/race: only the unchanged file is queried (queried: $($script:queried -join ', '))"
$atQuery=@($c.NotRevalidated|Where-Object{$_.PSObject.Properties['AtQuery'] -and $_.AtQuery}|ForEach-Object{"$([IO.Path]::GetFileName($_.Path))=$($_.Reason)"}|Sort-Object) -join ','
Assert ($atQuery -eq 'gone.tmp=Gone,held.tmp=Link') "C/race: the deleted file is excluded as Gone and the file behind the new junction as Link (got $atQuery)"
Assert ($c.Checked -eq 1 -and $c.Eligible -eq 3 -and $c.RecordedInUse -eq 3) 'C/race: checked 1 of 3; the two excluded files are not counted as checked'
$v=Get-InUseCheckView -Check ($c|ConvertTo-Json -Depth 8|ConvertFrom-Json)
Assert ($v.Coverage -like 'Checked 1 of 3 recorded in-use files*' -and ($v.Lines -join ' ') -like '*1 file not checked: it no longer exists.*' -and ($v.Lines -join ' ') -like '*1 file not checked: a link is in its path, and links are never followed.*') 'C/race: the panel counts both as not checked, with their reasons'
[IO.Directory]::Delete($swap)  # removes the junction only; the outside file stays
Assert ([IO.File]::Exists((Join-Path $swapTarget 'held.tmp'))) 'C/race: the file behind the junction is untouched'

# Owner case 2 (PR #39): a file that disappears between its existence check and its later checks (link chain,
# attributes) counts as not checked (Gone), and the other files continue. The test-only hook deletes vanish-a.tmp right
# after its existence check, and vanish-b.tmp right after its link-chain check (just before the attribute read).
$vdir=Join-Path $temp 'vanish';[void][IO.Directory]::CreateDirectory($vdir)
$va=Join-Path $vdir 'vanish-a.tmp';$vb=Join-Path $vdir 'vanish-b.tmp';$vc=Join-Path $vdir 'stays.tmp'
foreach($f in $va,$vb,$vc){[IO.File]::WriteAllBytes($f,(New-Object byte[] 4))}
$vResult=[pscustomobject]@{Locations=@([pscustomobject]@{Path=$temp;Outcome='Partial';FailedFiles=3;FailureSamples=@((& $sample $va),(& $sample $vb),(& $sample $vc))})}
$vHook={param($Stage,$Path) if(($Stage -eq 'Exists' -and $Path -eq $va) -or ($Stage -eq 'LinkChain' -and $Path -eq $vb)){[IO.File]::Delete($Path)}}
$script:vQueried=[Collections.Generic.List[string]]::new();$vError=''
try{$c=Invoke-InUseCheck -Result $vResult -RecheckHook $vHook -Query {param($Path) $script:vQueried.Add($Path);Invoke-RestartManagerQuery @($Path)}}catch{$vError=$_.Exception.Message;$c=$null}
Assert (-not $vError) "C/vanish: a file disappearing mid-check does not abort the whole check (error: $vError)"
$vGone=@($c.NotRevalidated|Where-Object{$_.PSObject.Properties['AtQuery'] -and $_.AtQuery}|ForEach-Object{"$([IO.Path]::GetFileName($_.Path))=$($_.Reason)"}|Sort-Object) -join ','
Assert ($vGone -eq 'vanish-a.tmp=Gone,vanish-b.tmp=Gone') "C/vanish: both vanished files count as not checked, Gone (got $vGone)"
Assert (($script:vQueried -join ',') -eq $vc -and $c.Checked -eq 1 -and $c.RecordedInUse -eq 3) 'C/vanish: the remaining file is still checked (1 of 3)'

# Bounds with real files: file cap and time budget (the query seam only adds delay; it still asks Windows).
$c=Invoke-InUseCheck -Result $result -FileCap 1
Assert ($c.Checked -eq 1 -and $c.NotCheckedCap -eq 2 -and $c.Outcome -eq 'Partial') 'C: file cap 1 checks 1 file and labels 2 unchecked'
$slow={param($Path) Start-Sleep -Milliseconds 700;Invoke-RestartManagerQuery @($Path)}
$c=Invoke-InUseCheck -Result $result -TimeBudgetSeconds 1 -Query $slow
# The budget includes selection and the re-check before each query, so how many files fit depends on machine load (1 or 2 of 3);
# what must hold is that the check stops early and labels every file it did not reach.
Assert ($c.StoppedByTime -and $c.Checked -ge 1 -and $c.Checked -le 2 -and ($c.Checked+$c.NotCheckedTime) -eq 3 -and $c.Outcome -eq 'Partial') "C: a 1 s budget with 0.7 s per file stops early and labels the rest (checked $($c.Checked), not checked $($c.NotCheckedTime))"

# ---------------- Part D: the worker's InUseCheck mode ----------------
$out=Join-Path $root 'Worker';[void][IO.Directory]::CreateDirectory($out)
$resultFile=Join-Path $out 'Result.json';[IO.File]::WriteAllText($resultFile,($result|ConvertTo-Json -Depth 8))
$request=Join-Path $out 'Request.json';[IO.File]::WriteAllText($request,(ConvertTo-Json ([pscustomobject]@{ResultFile=$resultFile;FileCap=50;TimeBudgetSeconds=5})))
$hist=Join-Path $root 'History'
$worker=Join-Path $app 'SafeCleanup-Worker.ps1'
$run={param($Out,[string]$Extra='') $o=Join-Path $root $Out;[void][IO.Directory]::CreateDirectory($o)
    $p=Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$worker`" -Mode InUseCheck -RequestFile `"$request`" -OutputDirectory `"$o`" -HistoryDirectory `"$hist`" $Extra" -WindowStyle Hidden -PassThru
    [void]$p.Handle;if(-not $p.WaitForExit(60000)){Stop-Process -Id $p.Id -Force;throw 'worker timed out'};return [pscustomobject]@{Exit=$p.ExitCode;Out=$o}}
$filesBefore=@(Get-ChildItem -LiteralPath $temp -Recurse -Force|ForEach-Object{"$($_.FullName)|$(if($_.PSIsContainer){''}else{$_.Length})"}|Sort-Object) -join ';'
$w=& $run 'W1'
$checkFile=Join-Path $w.Out 'InUse-Check.json'
Assert ($w.Exit -eq 0 -and [IO.File]::Exists($checkFile)) 'D: worker writes InUse-Check.json'
$wc=[IO.File]::ReadAllText($checkFile)|ConvertFrom-Json;$wb=@{};foreach($f in $wc.Files){$wb[$f.Path]=$f}
Assert ($wc.SchemaVersion -eq 1 -and (& $pids $wb[$held1]) -eq "$($p1.Id)" -and (& $pids $wb[$held2]) -eq "$($p2.Id)" -and $wb[$free].Status -eq 'NoneReported') 'D: the worker attributes each file to its own helper and nothing to the free file'
Assert (-not [IO.File]::Exists((Join-Path $hist 'Cleanup-Audit.jsonl'))) 'D: the check writes no cleanup audit record'
$filesAfter=@(Get-ChildItem -LiteralPath $temp -Recurse -Force|ForEach-Object{"$($_.FullName)|$(if($_.PSIsContainer){''}else{$_.Length})"}|Sort-Object) -join ';'
Assert ($filesAfter -eq $filesBefore -and -not $p1.HasExited -and -not $p2.HasExited) 'D: read-only: every fixture file is unchanged and both helpers are still running'
$w=& $run 'W2' '-TestInUseFail'
Assert ($w.Exit -ne 0 -and -not [IO.File]::Exists((Join-Path $w.Out 'InUse-Check.json')) -and (Get-InUseCheckView -Unavailable 'the check stopped before it finished').State -eq 'Unavailable') 'D: a failing check leaves no result, which the app shows as unavailable'
$fixture=Join-Path $root 'canned.json';[IO.File]::WriteAllText($fixture,((New-Check @() 2 @{Checked=0})|ConvertTo-Json -Depth 6))
$w=& $run 'W3' "-TestInUseFixture `"$fixture`""
Assert ($w.Exit -eq 0 -and ([IO.File]::ReadAllText((Join-Path $w.Out 'InUse-Check.json'))|ConvertFrom-Json).RecordedInUse -eq 2) 'D: test seam writes the canned result (used by the UI self-test)'
# Owner case 1: a check stopped part-way keeps what it already found. The worker holds after its first file; the test
# stops its own worker and reads the partial results it saved.
$o=Join-Path $root 'W5';[void][IO.Directory]::CreateDirectory($o)
$wp=Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$worker`" -Mode InUseCheck -RequestFile `"$request`" -OutputDirectory `"$o`" -HistoryDirectory `"$hist`" -TestInUseHoldAfterFiles 1" -WindowStyle Hidden -PassThru
[void]$wp.Handle;$helpers.Add($wp)
$partialFile=Join-Path $o 'InUse-Check-Partial.json';$wait=[Diagnostics.Stopwatch]::StartNew()
while(-not [IO.File]::Exists($partialFile) -and $wait.Elapsed.TotalSeconds -lt 30 -and -not $wp.HasExited){Start-Sleep -Milliseconds 100}
Assert ([IO.File]::Exists($partialFile) -and -not $wp.HasExited) 'D/stop: the worker saved partial results and is still running'
Stop-Process -Id $wp.Id -Force;[void]$wp.WaitForExit(10000)
$pc=[IO.File]::ReadAllText($partialFile)|ConvertFrom-Json
Assert (-not [IO.File]::Exists((Join-Path $o 'InUse-Check.json')) -and $pc.Complete -eq $false -and $pc.Checked -eq 1 -and $pc.NotReached -eq 2 -and $pc.Eligible -eq 3) "D/stop: the partial result covers 1 of 3 eligible files (checked $($pc.Checked), not reached $($pc.NotReached))"
$first=@($pc.Files)[0]
Assert ($first.Path -eq $held1 -and (& $pids $first) -eq "$($p1.Id)") 'D/stop: the file checked before the stop keeps its attribution (helper 1)'
$v=Get-InUseCheckView -Check $pc -Stopped
Assert ($v.State -eq 'Stopped' -and $v.Coverage -like 'Checked 1 of 6 recorded in-use files at*The app check was stopped before it finished; 2 files not checked.' -and $v.Lines[0] -like "Windows reported that $name is using 1 file checked here*") "D/stop: the stopped view shows what was found, with honest coverage (got '$($v.Coverage)')"

# The check takes no cleanup lock: it runs while a Safe Cleanup run holds the mutex.
$mutex=New-Object Threading.Mutex($false,(Get-SafeCleanupMutexName $hist));[void]$mutex.WaitOne(0)
try{$w=& $run 'W4';Assert ($w.Exit -eq 0 -and [IO.File]::Exists((Join-Path $w.Out 'InUse-Check.json'))) 'D: the read-only check does not wait for or take the cleanup lock'}finally{$mutex.ReleaseMutex();$mutex.Dispose()}

Write-Output "$script:checks in-use app check tests passed. Helpers: $($p1.Id), $($p2.Id) ('$name')."
}finally{
    foreach($p in $helpers){try{if(-not $p.HasExited){Stop-Process -Id $p.Id -Force}}catch{}}
    $env:LOCALAPPDATA=$savedLocal;$env:APPDATA=$savedRoaming;[Threading.Thread]::CurrentThread.CurrentCulture=$savedCulture
    foreach($j in @((Join-Path $root 'Local\Temp\link'),(Join-Path $root 'Local\Temp\race\swap'))){try{if([IO.Directory]::Exists($j) -and ([IO.File]::GetAttributes($j) -band [IO.FileAttributes]::ReparsePoint)){[IO.Directory]::Delete($j)}}catch{}}
}
