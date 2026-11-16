#requires -Version 5.1
# Safe Cleanup fast-mode tests (1.6.5). The worker cleans in fast mode: the C# loop (CdsaCleanupLoop) checks a stop
# signal before every file and PowerShell only runs between chunks. These tests drive that production mode
# (Invoke-SafeCleanupLocation / Invoke-SafeCleanupRun with -StopSignal) through the safety cases of
# Test-SafeCleanup.ps1, with the adversarial item placed part-way through a chunk, plus exact stops, parent loss,
# failures part-way through a chunk and per-file vs fast equivalence.
# Every cleanup root is redirected into a disposable fixture through LOCALAPPDATA/APPDATA (restored in finally).
# Expected results come from the fixture specification below, never from running the code under test.
# Safety-critical expectations (nothing deleted outside the target, no link followed) always fail the run.
# Mutation checks: run each mutated copy (-AppDirectory) in its OWN powershell.exe. The C# types cannot be reloaded
# in a process that already loaded them, so a shared process would silently test the unmutated loop.
param(
    [Parameter(Mandatory)][string]$TestDirectory,
    # Optional copy of the application to test instead of this checkout (used for mutation checks).
    [string]$AppDirectory
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(-not $AppDirectory){$AppDirectory=Split-Path $PSScriptRoot -Parent}
$app=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($AppDirectory)
$onCI=($env:GITHUB_ACTIONS -eq 'true' -or $env:CI -eq 'true')
$script:checks=0;$script:skipped=[Collections.Generic.List[string]]::new()
function Assert([bool]$Condition,[string]$Name){if(-not $Condition){throw "FAILED: $Name"};$script:checks++}
$testRoot=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($TestDirectory)
if($testRoot.TrimEnd('\').Length -le 3){throw 'Refusing to run: TestDirectory must not be a drive root.'}
foreach($real in @($env:USERPROFILE,$env:LOCALAPPDATA,$env:APPDATA,(Join-Path $env:LOCALAPPDATA 'Temp'))){if($real -and $testRoot.TrimEnd('\') -ieq $real.TrimEnd('\')){throw "Refusing to run: TestDirectory must be a dedicated folder, not $real itself."}}
$root=Join-Path $testRoot ([guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($root)
function Test-PathWithin([string]$Path,[string]$Root){return ($Path.TrimEnd('\')+'\').StartsWith($Root.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)}
function Assert-InFixture([string]$Path){if(-not(Test-PathWithin $Path $root)){throw "Refusing to clean outside the fixture: $Path"}}
function New-FixtureFile([string]$Path,[int]$Size){[void][IO.Directory]::CreateDirectory((Split-Path $Path -Parent));[IO.File]::WriteAllBytes($Path,(New-Object byte[] $Size))}
function New-Files([string]$Folder,[int]$Count,[int]$Size,[string]$Prefix='f'){for($i=0;$i -lt $Count;$i++){New-FixtureFile (Join-Path $Folder ("{0}{1:D4}.tmp" -f $Prefix,$i)) $Size}}
function Get-FileCount([string]$Path){if(-not [IO.Directory]::Exists($Path)){return 0};return @([IO.Directory]::EnumerateFiles($Path,'*',[IO.SearchOption]::AllDirectories)).Count}
# Relative listing of a tree (names, sizes; links shown as links and not entered).
function Get-Tree([string]$Path){
    $lines=[Collections.Generic.List[string]]::new();$stack=[Collections.Generic.Stack[string]]::new();$stack.Push($Path)
    while($stack.Count){$d=$stack.Pop()
        foreach($f in [IO.Directory]::GetFiles($d)){$lines.Add("F $($f.Substring($Path.Length)) $((New-Object IO.FileInfo $f).Length)")}
        foreach($c in [IO.Directory]::GetDirectories($d)){if(([IO.File]::GetAttributes($c)) -band [IO.FileAttributes]::ReparsePoint){$lines.Add("L $($c.Substring($Path.Length))")}else{$lines.Add("D $($c.Substring($Path.Length))");$stack.Push($c)}}}
    return (@($lines|Sort-Object) -join "`n")
}
function New-Signal([long[]]$PauseAt=@()){return (New-SafeCleanupStopSignal -StopFile (Join-Path $root ("stop-"+[guid]::NewGuid().ToString('N')+'.request')) -PauseAt $PauseAt)}

$originalLocal=$env:LOCALAPPDATA;$originalRoaming=$env:APPDATA;$handles=[Collections.Generic.List[IDisposable]]::new();$dummy=$null
try{
    $local=Join-Path $root 'Local';$roaming=Join-Path $root 'Roaming'
    [void][IO.Directory]::CreateDirectory($local);[void][IO.Directory]::CreateDirectory($roaming)
    $env:LOCALAPPDATA=$local;$env:APPDATA=$roaming
    Remove-Module SafeCleanup,ProgramMaintenance,CleanupPolicy -ErrorAction SilentlyContinue
    Import-Module (Join-Path $app 'Modules\SafeCleanup.psm1') -Force
    Assert ([bool](Get-Command New-SafeCleanupStopSignal -ErrorAction SilentlyContinue)) 'The module offers the fast-mode stop signal'
    $outside=Join-Path $root 'Outside';New-Files $outside 6 333 'keep'
    # A same-named file behind the junction of case 1, so only the real-location check on the handle can refuse it.
    New-FixtureFile (Join-Path $outside 'payload.bin') 640
    $outsideBefore=Get-Tree $outside

    # 1. A folder swapped for a junction after listing; its file sits part-way through the first chunk.
    #    Listing order is: the root's own files first (60 here), then its subfolders last-found-first, so the swapped
    #    file comes after the root's files and possibly the 40 in tail\ (file 61 or 101 of the 200-file chunk).
    $slack=Join-Path $roaming 'Slack\Cache';New-Files $slack 60 100;New-FixtureFile (Join-Path $slack 'swap\payload.bin') 640;New-Files (Join-Path $slack 'tail') 40 100
    $script:swapDone=$false
    $swap={param($Kind) if($Kind -eq 'file' -and -not $script:swapDone){$script:swapDone=$true;[IO.Directory]::Move((Join-Path $slack 'swap'),(Join-Path $slack 'swap-moved'));[void](New-Item -ItemType Junction -Path (Join-Path $slack 'swap') -Value $outside)};$false}
    Assert-InFixture $slack
    $r=Invoke-SafeCleanupLocation -Path $slack -ShouldStop $swap -StopSignal (New-Signal)
    Assert ($r.Mode -eq 'Fast' -and $script:swapDone) 'Fast mode ran, and the swap happened between listing and deletion'
    Assert ((Get-Tree $outside) -eq $outsideBefore) 'SAFETY (fast mode): a folder swapped for a junction is not followed; the junction target is unchanged'
    Assert ($r.Failed -eq 1 -and $r.DeletedFiles -eq 100 -and $r.DeletedBytes -eq 100*100 -and $r.Outcome -eq 'Partial') "The swapped file is refused and the other 100 files (10,000 bytes) are deleted (got $($r.DeletedFiles)/$($r.DeletedBytes), failed $($r.Failed))"
    Assert ([IO.Directory]::Exists((Join-Path $slack 'swap')) -and [IO.Directory]::Exists($slack)) 'The swapped-in junction and the root are kept'
    Assert ([IO.File]::Exists((Join-Path $slack 'swap-moved\payload.bin'))) 'The moved file was never touched through its new name'

    # 2. A parent folder swapped for a junction before empty-folder removal (fast mode).
    $canva=Join-Path $roaming 'Canva\Cache';New-Files $canva 30 100;[void][IO.Directory]::CreateDirectory((Join-Path $canva 'a\b'))
    $outsideA=Join-Path $root 'OutsideA';[void][IO.Directory]::CreateDirectory((Join-Path $outsideA 'b'))
    $script:parentSwap=$false
    $swapParent={param($Kind) if($Kind -eq 'file' -and -not $script:parentSwap){$script:parentSwap=$true;[IO.Directory]::Move((Join-Path $canva 'a'),(Join-Path $canva 'a-moved'));[void](New-Item -ItemType Junction -Path (Join-Path $canva 'a') -Value $outsideA)};$false}
    $r=Invoke-SafeCleanupLocation -Path $canva -ShouldStop $swapParent -StopSignal (New-Signal)
    Assert ($script:parentSwap -and [IO.Directory]::Exists((Join-Path $outsideA 'b'))) 'SAFETY (fast mode): an empty folder outside the root, reached through a swapped parent, is not removed'
    Assert ($r.DeletedFiles -eq 30 -and [IO.Directory]::Exists((Join-Path $canva 'a'))) 'The 30 real files are deleted and the junction is left in place'

    # 3. An app removes its own subfolder part-way through a chunk (PauseAt hands control back after 10 files).
    $gpu=Join-Path $roaming 'Canva\GPUCache';New-Files $gpu 20 100;New-Files (Join-Path $gpu 'z') 7 100
    $sig=New-Signal @(10);$script:vanish=$false
    $appRemoves={param($Kind) if($Kind -eq 'file' -and $sig.FilesStarted -eq 10 -and -not $script:vanish){$script:vanish=$true;[IO.Directory]::Delete((Join-Path $gpu 'z'),$true)};$false}
    $r=Invoke-SafeCleanupLocation -Path $gpu -ShouldStop $appRemoves -StopSignal $sig
    Assert ($script:vanish -and $r.VanishedFiles -eq 7 -and $r.Failed -eq 0 -and $r.DeletedFiles -eq 20 -and $r.Outcome -eq 'Completed') "Files removed by their own app mid-chunk are vanished, not failures (vanished $($r.VanishedFiles), deleted $($r.DeletedFiles))"

    # 4. A file replaced by a file symlink part-way through a chunk.
    $code=Join-Path $roaming 'Code\Cache';New-Files $code 15 100;New-FixtureFile (Join-Path $code 'zz\victim.tmp') 100
    $target=Join-Path $outside 'keep0000.tmp';$sig=New-Signal @(5);$script:symlinkDone=$false;$symlinkError=''
    $toSymlink={param($Kind) if($Kind -eq 'file' -and $sig.FilesStarted -eq 5 -and -not $script:symlinkDone){$script:symlinkDone=$true;$v=Join-Path $code 'zz\victim.tmp';[IO.File]::Delete($v);try{[void](New-Item -ItemType SymbolicLink -Path $v -Value $target)}catch{$script:symlinkError=$_.Exception.Message}};$false}
    $r=Invoke-SafeCleanupLocation -Path $code -ShouldStop $toSymlink -StopSignal $sig
    if($symlinkError){
        if($onCI){throw "FAILED: CI must be able to create a file symlink: $symlinkError"}
        $script:skipped.Add("SKIPPED: file symlink mid-chunk: this account cannot create symbolic links ($symlinkError)")
    }else{
        Assert ([IO.File]::Exists($target) -and (Get-Tree $outside) -eq $outsideBefore) 'SAFETY (fast mode): a file that became a symlink is not followed; its target is unchanged'
        Assert ($r.Failed -eq 1 -and $r.DeletedFiles -eq 15 -and [IO.File]::Exists((Join-Path $code 'zz\victim.tmp'))) 'The symlink is refused and left in place (links are never unlinked)'
    }

    # 5. Stops through the C# signal only (the PowerShell check never says stop).
    # 5a. Stop.request appears exactly when 250 files are done (part-way through the second 200-file chunk).
    $npm=Join-Path $local 'npm-cache';New-Files $npm 400 64
    $sig=New-Signal @(250)
    $writeStop={param($Kind) if($Kind -eq 'file' -and $sig.FilesStarted -eq 250 -and -not [IO.File]::Exists($sig.StopFile)){[IO.File]::WriteAllText($sig.StopFile,'Test stop')};$false}
    $r=Invoke-SafeCleanupLocation -Path $npm -ShouldStop $writeStop -StopSignal $sig
    Assert ($r.Outcome -eq 'Cancelled' -and $r.DeletedFiles -eq 250 -and (Get-FileCount $npm) -eq 150) "The C# loop stops before file 251 when Stop.request appears (deleted $($r.DeletedFiles), left $(Get-FileCount $npm))"
    Assert ($sig.StopSeen -and $sig.LastFileTimestamp -le $sig.StopObservedTimestamp) 'No file is handled after the stop is seen'
    # 5b. Stop.request appears after listing, before the first file: nothing is deleted.
    $crash=Join-Path $local 'CrashDumps';New-Files $crash 50 64
    $sig=New-Signal;$stopFirst={param($Kind) if($Kind -eq 'file'){[IO.File]::WriteAllText($sig.StopFile,'Test stop')};$false}
    $r=Invoke-SafeCleanupLocation -Path $crash -ShouldStop $stopFirst -StopSignal $sig
    Assert ($r.Outcome -eq 'Cancelled' -and $r.DeletedFiles -eq 0 -and $r.ProcessedFiles -eq 0 -and (Get-FileCount $crash) -eq 50) 'A stop seen before the first file deletes nothing'
    # 5c. Stop.request already present while listing: the location stops during listing with nothing deleted.
    $sig=New-Signal;[IO.File]::WriteAllText($sig.StopFile,'Test stop')
    $r=Invoke-SafeCleanupLocation -Path $crash -StopSignal $sig
    Assert ($r.Outcome -eq 'Cancelled' -and $r.StoppedWhileListing -and $r.DeletedFiles -eq 0 -and (Get-FileCount $crash) -eq 50) 'A stop request seen while listing cancels the location before any deletion'
    # 5d. The starting app is gone: a different process now has its id (start time differs).
    $sig=New-SafeCleanupStopSignal -StopFile (Join-Path $root 'none.request') -ParentProcessId $PID -ParentStartTicks 1
    $r=Invoke-SafeCleanupLocation -Path $crash -StopSignal $sig
    Assert ($r.Outcome -eq 'Cancelled' -and $sig.ParentGone -and $r.DeletedFiles -eq 0 -and (Get-FileCount $crash) -eq 50) 'A starting app whose id now belongs to another process counts as gone; nothing is deleted'
    # 5e/5f. The stop arrives WHILE the C# loop is running one single chunk (chunk limits raised so the whole
    # location is one DeleteChunk call and PowerShell never gets control). A second thread waits until the 50th
    # listed file is gone, then writes Stop.request (5e) or kills the starting app (5f). Only a check inside the
    # loop, before every file, can stop this run part-way.
    function Invoke-ConcurrentStop([string]$Folder,[int]$Count,[string]$Action){
        New-Files $Folder $Count 16
        $watch=[string](Get-SafeCleanupInventory $Folder).Files[49]
        $parent=$null;$stopFile=Join-Path $root ("stop-"+[guid]::NewGuid().ToString('N')+'.request')
        if($Action -eq 'Kill'){$parent=Start-Process powershell.exe -ArgumentList '-NoProfile -Command Start-Sleep -Seconds 300' -WindowStyle Hidden -PassThru;$script:testParent=$parent
            $sig=New-SafeCleanupStopSignal -StopFile $stopFile -ParentProcessId $parent.Id -ParentStartTicks $parent.StartTime.Ticks}
        else{$sig=New-SafeCleanupStopSignal -StopFile $stopFile}
        $thread=[powershell]::Create()
        [void]$thread.AddScript({param($w,$action,$file,$processId) $limit=[Diagnostics.Stopwatch]::StartNew()
            while([IO.File]::Exists($w) -and $limit.Elapsed.TotalSeconds -lt 120){[Threading.Thread]::Sleep(1)}
            $t=[Diagnostics.Stopwatch]::GetTimestamp()
            if($action -eq 'Kill'){$p=[Diagnostics.Process]::GetProcessById($processId);$p.Kill();[void]$p.WaitForExit(10000)}else{[IO.File]::WriteAllText($file,'Test stop')}
            $t}).AddArgument($watch).AddArgument($Action).AddArgument($stopFile).AddArgument($(if($parent){$parent.Id}else{0}))
        $handle=$thread.BeginInvoke()
        $script:chunkCalls=0
        $r=Invoke-SafeCleanupLocation -Path $Folder -ShouldStop {param($Kind) if($Kind -eq 'file'){$script:chunkCalls++};$false} -StopSignal $sig -ChunkFiles 100000 -ChunkMilliseconds 60000
        $actedAt=[long]@($thread.EndInvoke($handle))[0];$thread.Dispose()
        $ms=if($sig.StopObservedTimestamp -gt 0){($sig.StopObservedTimestamp-$actedAt)*1000.0/[Diagnostics.Stopwatch]::Frequency}else{-1}
        return [pscustomobject]@{Result=$r;Signal=$sig;LatencyMs=$ms;Left=(Get-FileCount $Folder)}
    }
    $c=Invoke-ConcurrentStop (Join-Path $roaming 'Cursor\Code Cache') 10000 'StopFile'
    Assert ($c.Result.Outcome -eq 'Cancelled' -and $script:chunkCalls -eq 1 -and $c.Result.DeletedFiles -ge 50 -and $c.Result.DeletedFiles -lt 10000) "A Stop.request written while one chunk runs stops it part-way ($($c.Result.DeletedFiles) of 10000 deleted, $script:chunkCalls chunk call)"
    Assert ($c.Left -eq 10000-$c.Result.DeletedFiles -and $c.Signal.LastFileTimestamp -le $c.Signal.StopObservedTimestamp) 'Files left equal the spec minus the reported deletions, and no file is handled after the stop is seen'
    Assert ($c.LatencyMs -ge 0 -and $c.LatencyMs -le 1000) "The stop is seen within 1 s of Stop.request ($([math]::Round($c.LatencyMs,1)) ms; target 100 ms, measured by Benchmark-Cleanup)"
    Write-Output ("MEASURED: concurrent stop seen {0:N1} ms after Stop.request; parent-loss result follows" -f $c.LatencyMs)
    $c=Invoke-ConcurrentStop (Join-Path $local 'pip\Cache') 10000 'Kill'
    Assert ($c.Result.Outcome -eq 'Cancelled' -and $c.Signal.ParentGone -and $script:chunkCalls -eq 1 -and $c.Result.DeletedFiles -ge 50 -and $c.Result.DeletedFiles -lt 10000 -and $c.Left -eq 10000-$c.Result.DeletedFiles) "The starting app exiting while one chunk runs stops it part-way ($($c.Result.DeletedFiles) of 10000 deleted)"
    Assert ($c.LatencyMs -ge 0 -and $c.LatencyMs -le 1000) "Parent loss is seen within 1 s ($([math]::Round($c.LatencyMs)) ms; the parent is checked at most every 500 ms)"
    Write-Output ("MEASURED: parent loss seen {0:N0} ms after the kill" -f $c.LatencyMs)

    # 6. Failures part-way through a chunk keep every deletion counted.
    # 6a. The caller's check fails at file 250 (inside the second chunk) during a run: audit and totals keep 250.
    $cursor=Join-Path $roaming 'Cursor\Cache';New-Files $cursor 400 10
    $history=Join-Path $root 'History'
    $sig=New-Signal @(250);$failAt={param($Kind) if($Kind -eq 'file' -and $sig.FilesStarted -eq 250){throw 'Injected failure'};$false}
    $run=Invoke-SafeCleanupRun -Targets @([pscustomobject]@{Path=$cursor;EstimatedBytes=[int64]4000;EstimatedFiles=400}) -HistoryDirectory $history -RunId 'fast-fail' -ShouldStop $failAt -StopSignal $sig
    $events=@(Read-SafeCleanupAudit $history|Where-Object RunId -eq 'fast-fail')
    $finish=@($events|Where-Object Event -eq 'RunFinished')[0];$loc=@($events|Where-Object Event -eq 'LocationFinished')[0]
    Assert ($run.Outcome -eq 'Failed' -and $loc.Outcome -eq 'Failed' -and $loc.DeletedFiles -eq 250 -and $loc.DeletedBytes -eq 2500 -and $finish.DeletedFiles -eq 250 -and (Get-FileCount $cursor) -eq 150) "A failure at file 250 records the 250 deletions before it (location $($loc.DeletedFiles), run $($finish.DeletedFiles))"
    # 6b. An exception inside the C# loop itself, at the 4th listed item: the 3 earlier deletions stay counted,
    #     nothing after it is touched.
    $asana=Join-Path $roaming 'Asana\Cache';New-Files $asana 8 100
    $rootFinal=[CdsaSafeDelete]::FinalPath($asana)
    $listing=New-Object CdsaCleanupListing($asana,20);while($listing.Pending){$listing.ListNext()}
    $listing.Files.Insert(3,(Join-Path $asana 'bad|name.tmp'));$listing.Lengths.Insert(3,[long]0)
    $state=New-Object CdsaCleanupState($asana,$rootFinal,20);$thrown=''
    try{[void][CdsaCleanupLoop]::DeleteChunk($listing,$state,200,60000,(New-Signal))}catch{$thrown=$_.Exception.Message}
    Assert ($thrown -and $state.DeletedFiles -eq 3 -and $state.Processed -eq 4 -and (Get-FileCount $asana) -eq 5) "An exception part-way through a chunk keeps the 3 earlier deletions counted and touches nothing after it (deleted $($state.DeletedFiles), left $(Get-FileCount $asana))"

    # 7. Audit records in fast mode: order, three separate numbers, a cancelled run and its stop reason.
    $logsA=Join-Path $local 'Microsoft\OneDrive\logs';foreach($s in @(1000,2000,3000)){New-FixtureFile (Join-Path $logsA "a$s.log") $s}
    $logsB=Join-Path $local 'Google\DriveFS\Logs';foreach($s in @(400,600)){New-FixtureFile (Join-Path $logsB "b$s.log") $s}
    $script:free=[Collections.Generic.Queue[int64]]::new();foreach($v in @(10000,10000,16000,16050,17050,17050)){$script:free.Enqueue($v)}
    $run=Invoke-SafeCleanupRun -Targets @([pscustomobject]@{Path=$logsA;EstimatedBytes=[int64]7777;EstimatedFiles=3},[pscustomobject]@{Path=$logsB;EstimatedBytes=[int64]999;EstimatedFiles=2}) -HistoryDirectory $history -RunId 'fast-order' -StopSignal (New-Signal) -GetFreeSpace {param($p) $script:free.Dequeue()}
    $events=@(Read-SafeCleanupAudit $history|Where-Object RunId -eq 'fast-order')
    Assert ((($events|ForEach-Object Event) -join ',') -eq 'RunStarted,LocationStarted,LocationFinished,LocationStarted,LocationFinished,RunFinished') 'Fast mode writes the same correlated audit records'
    $end=@($events|Where-Object Event -eq 'RunFinished')[0]
    Assert ($run.Outcome -eq 'Completed' -and $end.EstimatedBytes -eq 8776 -and $end.DeletedBytes -eq 7000 -and $end.FreeSpaceChange -eq 7050) "Estimated (8776), deleted (7000) and free-space change (7050) stay separate (got $($end.EstimatedBytes)/$($end.DeletedBytes)/$($end.FreeSpaceChange))"
    $stopRoot=Join-Path $roaming 'Televzr Light\Cache';New-Files $stopRoot 8 100
    $sig=New-Signal @(3);$stopAt3={param($Kind) if($Kind -eq 'file' -and $sig.FilesStarted -eq 3){[IO.File]::WriteAllText($sig.StopFile,'Test stop')};$false}
    $run=Invoke-SafeCleanupRun -Targets @($stopRoot) -HistoryDirectory $history -RunId 'fast-stop' -ShouldStop $stopAt3 -GetStopReason {'Test stop'} -StopSignal $sig
    Assert ($run.Outcome -eq 'Cancelled' -and $run.StopReason -eq 'Test stop' -and $run.DeletedFiles -eq 3 -and (Get-FileCount $stopRoot) -eq 5) 'A run stopped by the signal ends after exactly 3 deletions with its reason'
    $stopEvents=@(Read-SafeCleanupAudit $history|Where-Object RunId -eq 'fast-stop')
    Assert ((($stopEvents|ForEach-Object Event) -join ',') -eq 'RunStarted,LocationStarted,LocationFinished,RunFinished' -and $null -eq @($stopEvents|Where-Object Event -eq 'LocationFinished')[0].RemainingBytes) 'The stopped run is recorded with an unknown remaining size'

    # 8. Equivalence: the same spec cleaned in per-file mode and in fast mode gives the spec's numbers in both.
    #    Spec: 300 files (100+i bytes) in a\ b\ c\, an empty empty\deeper, a junction, a locked file and a read-only file.
    function New-EquivalenceTree([string]$Base){
        for($i=0;$i -lt 300;$i++){New-FixtureFile (Join-Path $Base ('{0}\e{1:D3}.tmp' -f @('a','b','c')[$i % 3],$i)) (100+$i)}
        [void][IO.Directory]::CreateDirectory((Join-Path $Base 'empty\deeper'))
        [void](New-Item -ItemType Junction -Path (Join-Path $Base 'link') -Value $outside)
        New-FixtureFile (Join-Path $Base 'held\locked.bin') 500;$handles.Add([IO.File]::Open((Join-Path $Base 'held\locked.bin'),'Open','Read','None'))
        New-FixtureFile (Join-Path $Base 'readonly.bin') 700;[IO.File]::SetAttributes((Join-Path $Base 'readonly.bin'),[IO.FileAttributes]::ReadOnly)
    }
    [int64]$specBytes=0;for($i=0;$i -lt 300;$i++){$specBytes+=100+$i}
    $expectedTree=(@('F \held\locked.bin 500','F \readonly.bin 700','L \link','D \held')|Sort-Object) -join "`n"
    $perFileRoot=Join-Path $roaming 'Slack\Code Cache';$fastRoot=Join-Path $roaming 'Asana\Code Cache'
    New-EquivalenceTree $perFileRoot;New-EquivalenceTree $fastRoot
    $a=Invoke-SafeCleanupLocation -Path $perFileRoot
    $b=Invoke-SafeCleanupLocation -Path $fastRoot -StopSignal (New-Signal) -ChunkFiles 64
    foreach($pair in @(@('per-file',$a,$perFileRoot),@('fast',$b,$fastRoot))){
        $n=$pair[0];$x=$pair[1]
        Assert ($x.DeletedFiles -eq 300 -and $x.DeletedBytes -eq $specBytes -and $x.Failed -eq 2 -and $x.SkippedLinks -eq 1 -and $x.VanishedFiles -eq 0 -and $x.InaccessibleFolders -eq 0 -and $x.Outcome -eq 'Partial') "$n mode matches the spec: 300 files / $specBytes bytes deleted, 2 refused, 1 link skipped (got $($x.DeletedFiles)/$($x.DeletedBytes)/$($x.Failed)/$($x.SkippedLinks))"
        Assert ((Get-Tree $pair[2]) -eq $expectedTree) "$n mode leaves exactly the locked file, the read-only file, the junction and the root"
    }
    Assert ($a.Mode -eq 'PerFile' -and $b.Mode -eq 'Fast') 'The two runs used the two modes'
    Assert ((@($a.FailureSamples|ForEach-Object{$_.Substring($perFileRoot.Length)}|Sort-Object) -join '|') -eq (@($b.FailureSamples|ForEach-Object{$_.Substring($fastRoot.Length)}|Sort-Object) -join '|')) 'Both modes report the same failure reasons'

    # 9. Fast mode really works in chunks (the PowerShell check runs per chunk, not per file), with progress.
    $tempRoot=Join-Path $local 'Temp';New-Files $tempRoot 1000 8
    $script:fileChecks=0;$script:progressCalls=0
    $r=Invoke-SafeCleanupLocation -Path $tempRoot -ShouldStop {param($Kind) if($Kind -eq 'file'){$script:fileChecks++};$false} -OnProgress {param($s) if($s.Phase -eq 'Deleting'){$script:progressCalls++}} -StopSignal (New-Signal)
    Assert ($r.DeletedFiles -eq 1000 -and $script:fileChecks -ge 5 -and $script:fileChecks -lt 500 -and $script:progressCalls -ge 5) "Fast mode checks between chunks ($script:fileChecks checks, $script:progressCalls progress updates for 1000 files)"

    Assert ((Get-Tree $outside) -eq $outsideBefore) 'SAFETY: the folder outside every cleaned root is unchanged at the end'
}finally{
    foreach($h in $handles){try{$h.Dispose()}catch{}}
    foreach($ro in @((Join-Path $roaming 'Slack\Code Cache\readonly.bin'),(Join-Path $roaming 'Asana\Code Cache\readonly.bin'))){try{if([IO.File]::Exists($ro)){[IO.File]::SetAttributes($ro,[IO.FileAttributes]::Normal)}}catch{}}
    foreach($d in @($dummy,$(if(Test-Path Variable:script:testParent){$script:testParent}))){if($d -and -not $d.HasExited){try{Stop-Process -Id $d.Id -Force}catch{}}}
    $env:LOCALAPPDATA=$originalLocal;$env:APPDATA=$originalRoaming
}
if($env:LOCALAPPDATA -ne $originalLocal -or $env:APPDATA -ne $originalRoaming){throw 'FAILED: environment variables were not restored'};$script:checks++
foreach($s in $script:skipped){Write-Output $s}
Write-Output "$script:checks safe-cleanup fast-mode checks passed; $($script:skipped.Count) skipped. Fixture: $root"
