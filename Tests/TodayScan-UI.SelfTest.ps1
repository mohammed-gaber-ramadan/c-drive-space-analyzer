# Today scan journey self-test (-TodayScanSelfTest -SelfTestTarget <absolute disposable folder>). Runs inside the real
# WPF host and drives Today -> Scan C: drive -> results -> every action through the same buttons a user clicks.
# The scan engine runs for real against a generated fixture (-TargetPaths, as -SelfTest does). Every approved cleanup
# root is redirected into the fixture (LOCALAPPDATA/APPDATA for this process and its workers), so real caches are never
# measured or touched. Expected sizes, rankings and cleanup options come from the fixture specification below, never
# from the code under test.
# Phases: saved defaults -> cancel -> full results + every action -> decline the cleanup confirmation -> engine failure
#         (earlier results kept) -> no eligible cleanup -> partial coverage (an unreadable folder).
# After every phase the fixture's files (length + last-write time, links not followed) must be unchanged.
# Scan summary block (scan-to-action increment 3): headline / scope / measured lines are checked against each scan's own
# Scan-Summary.json (time formatted here, independently), for complete, partial, earlier results (running, cancelled,
# failed), a missing or malformed record, a standard and an exhaustive record, and the post-cleanup reset (PR #37).
if(-not $SelfTestTarget -or -not [IO.Path]::IsPathRooted($SelfTestTarget)){throw 'The Today scan self-test requires an absolute -SelfTestTarget folder.'}
$script:tst=[pscustomobject]@{Phase='Start';Checks=0;Base='';Main='';Partial='';Shots='';Opened=[Collections.Generic.List[object]]::new();Confirms=[Collections.Generic.List[string]]::new();Notes=[Collections.Generic.List[string]]::new();Manifest=$null;PhaseStarted=[datetime]::UtcNow;Denied='';DenyRule=$null;Log=[Collections.Generic.List[string]]::new();OriginalEngine=$enginePath;States=@{}}
$script:tst.Base=Join-Path ([IO.Path]::GetFullPath($SelfTestTarget)) ('TodayScan-'+[guid]::NewGuid().ToString('N').Substring(0,12))
$script:tst.Main=Join-Path $script:tst.Base 'Main';$script:tst.Partial=Join-Path $script:tst.Base 'Partial';$script:tst.Shots=Join-Path $script:tst.Base 'Screenshots'
[void][IO.Directory]::CreateDirectory($script:tst.Shots)

# ---- Fixture specification (sizes in bytes, each in parentheses: 'a',2*$MB would repeat the array; every folder total is distinct so rankings are unambiguous) ----------
$MB=1048576
$script:fixtureFiles=@(
    @('Main\Data\Videos\Raw\clip1.bin',(12*$MB)),@('Main\Data\Videos\intro.bin',(9*$MB)),@('Main\Data\Projects\plan.bin',(5*$MB)),
    @('Main\Data\SomeApp\Cache\blob.bin',([int64](3.5*$MB))),@('Main\Data\SomeApp\settings.bin',([int64](0.25*$MB))),
    @('Main\Local\Temp\a.tmp',(4*$MB)),@('Main\Local\Temp\sub\b.tmp',(2*$MB)),@('Main\Local\CrashDumps\app.dmp',(3*$MB)),
    @('Main\Roaming\npm-cache\pkg.tgz',([int64](2.5*$MB))),@('Main\Roaming\Code\Cache\data_1',([int64](1.25*$MB))),@('Main\Roaming\Code\User\settings.json',([int64](0.5*$MB))),
    @('Partial\note.bin',(1*$MB)),@('Partial\Readable\keep.bin',(3*$MB)),@('Partial\Locked\secret.bin',(2*$MB))
)
# Main\Data\SomeApp\Cache is named "Cache" but is not an approved root: it must never be offered for cleanup.
# Main\Data\LinkToVideos is a junction to Main\Data\Videos: it must not be followed or counted twice.
# Partial\Locked is made unreadable for the current user: the scan must report partial coverage.
$script:approvedInFixture=@('Main\Local\Temp','Main\Local\CrashDumps','Main\Roaming\npm-cache','Main\Roaming\Code\Cache')
$script:unreadable=@('Partial\Locked')

function Assert-Today([bool]$Condition,[string]$Message){if(-not $Condition){throw "FAILED [$($script:tst.Phase)]: $Message"};$script:tst.Checks++;$script:tst.Log.Add("ok [$($script:tst.Phase)] $Message")}
function Save-TodayShot([string]$Name){
    $window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ContextIdle);$window.UpdateLayout()
    $bitmap=New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$window.ActualWidth),([int]$window.ActualHeight),96,96,([Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($window);$encoder=New-Object Windows.Media.Imaging.PngBitmapEncoder;$encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[IO.File]::Create((Join-Path $script:tst.Shots ($Name+'.png')));try{$encoder.Save($stream)}finally{$stream.Dispose()}
}
function Invoke-TodayTestButton($Button){Assert-Today ($Button.IsEnabled) "Button '$($Button.Content)' is enabled before it is clicked";$Button.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))}
function Get-ExpectedTotals([string]$ScanRoot){
    # Folder totals from the specification: every file adds its size to each folder between it and the scan root.
    $totals=@{};$rootFull=Join-Path $script:tst.Base $ScanRoot
    foreach($f in $script:fixtureFiles){
        $rel=[string]$f[0];if(-not $rel.StartsWith($ScanRoot+'\',[StringComparison]::OrdinalIgnoreCase)){continue}
        if(@($script:unreadable|Where-Object{$rel.StartsWith($_+'\',[StringComparison]::OrdinalIgnoreCase)}).Count){continue}
        $dir=[IO.Path]::GetDirectoryName((Join-Path $script:tst.Base $rel))
        while($true){$totals[$dir]=[int64]$(if($totals.ContainsKey($dir)){$totals[$dir]}else{0})+[int64]$f[1];if($dir -ieq $rootFull){break};$dir=[IO.Path]::GetDirectoryName($dir)}
    }
    return $totals
}
function Get-ExpectedTop([string]$ScanRoot,[int]$Depth,[int64]$MinimumBytes,[int]$Count=5){
    # The scan reports its root plus every folder up to $Depth levels below it that reaches the minimum size.
    $rootFull=Join-Path $script:tst.Base $ScanRoot;$rootDepth=$rootFull.Split('\').Count
    $totals=Get-ExpectedTotals $ScanRoot
    return @($totals.GetEnumerator()|Where-Object{$_.Value -ge $MinimumBytes -and ($_.Key.Split('\').Count-$rootDepth) -le $Depth}|Sort-Object Value -Descending|Select-Object -First $Count|ForEach-Object{[pscustomobject]@{Path=$_.Key;Bytes=[int64]$_.Value}})
}
function Get-TodayManifest([string]$Root){
    # Every file's length and last-write time; links are recorded, never followed.
    $m=@{};$stack=New-Object Collections.Stack;$stack.Push((New-Object IO.DirectoryInfo $Root))
    while($stack.Count){$d=$stack.Pop();foreach($f in $d.GetFiles()){$m[$f.FullName]="$($f.Length)|$($f.LastWriteTimeUtc.Ticks)"};foreach($s in $d.GetDirectories()){if(($s.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0){$stack.Push($s)}else{$m[$s.FullName+'\<link>']='link'}}}
    return $m
}
function Assert-FixtureUnchanged([string]$When){
    $now=Get-TodayManifest $script:tst.Main;$was=$script:tst.Manifest
    $diff=@($was.Keys|Where-Object{-not $now.ContainsKey($_) -or $now[$_] -ne $was[$_]})+@($now.Keys|Where-Object{-not $was.ContainsKey($_)})
    Assert-Today ($diff.Count -eq 0) "No fixture file was deleted or changed $When ($($was.Count) entries compared$(if($diff.Count){'; changed: '+($diff -join ', ')}))"
}
function Get-RowButtons([string]$ListName){
    # The real buttons generated by the Today item template, each with its Tag (action) and DataContext (the row).
    Show-Page 7 'Today';$window.UpdateLayout()
    $found=[Collections.Generic.List[object]]::new();$stack=New-Object Collections.Stack;$stack.Push((D $ListName))
    while($stack.Count){$n=$stack.Pop();if($n -is [Windows.Controls.Button]){$found.Add($n)};$c=[Windows.Media.VisualTreeHelper]::GetChildrenCount($n);for($i=$c-1;$i -ge 0;$i--){$stack.Push([Windows.Media.VisualTreeHelper]::GetChild($n,$i))}}
    return $found.ToArray()
}
function Get-RowButton([string]$ListName,$Item,[string]$Tag){$b=@(Get-RowButtons $ListName|Where-Object{[object]::ReferenceEquals($_.DataContext,$Item) -and [string]$_.Tag -eq $Tag});Assert-Today ($b.Count -eq 1) "$ListName row '$($Item.Name)' has exactly one '$Tag' button";return $b[0]}
function Read-ScanSummaryFile{$p=Join-Path $script:scanFolder 'Scan-Summary.json';Assert-Today ([IO.File]::Exists($p)) 'The scan wrote Scan-Summary.json in its own report folder';return ([IO.File]::ReadAllText($p)|ConvertFrom-Json)}
$script:dot=" $([char]0x00B7) "  # the summary separator (this file has no BOM, so the character is not written literally)
function Get-ExpectedWhen([string]$Completed){
    # The recorded completion time (ISO 8601 with offset) in this machine's local time, formatted from the spec ("24 Nov 2026, 14:32").
    return [DateTimeOffset]::Parse($Completed,[Globalization.CultureInfo]::InvariantCulture).ToLocalTime().ToString('d MMM yyyy, HH:mm',[Globalization.CultureInfo]::InvariantCulture)
}
function Get-SummaryBlock{return [pscustomobject]@{Headline=(D 'TodayScanCoverage').Text;Scope=$(if((D 'TodayScanCoverageDetail').Visibility -eq 'Visible'){(D 'TodayScanCoverageDetail').Text}else{''});Measured=(D 'TodayScanWhen').Text;Color=(D 'TodayScanCoverage').Foreground.ToString()}}
function Assert-SummaryBlock([string]$Headline,[string]$Scope,[string]$Measured,[string]$Label){
    $b=Get-SummaryBlock
    Assert-Today ((D 'TodayResultsPanel').Visibility -eq 'Visible') "$Label`: the summary block is visible"
    Assert-Today ($b.Headline -ceq $Headline) "$Label`: headline '$Headline' (actual '$($b.Headline)')"
    Assert-Today ($b.Scope -ceq $Scope) "$Label`: scope '$Scope' (actual '$($b.Scope)')"
    Assert-Today ($b.Measured -ceq $Measured) "$Label`: measured '$Measured' (actual '$($b.Measured)')"
}
function Save-SummaryShot([string]$Name){Show-Page 7 'Today';$window.UpdateLayout();(D 'TodayScanStatus').BringIntoView();Save-TodayShot $Name}
function Assert-TopList([object[]]$Expected,[string]$Label){
    $top=@($script:todayScan.Summary.TopSpace)
    Assert-Today ($top.Count -eq $Expected.Count) "$Label shows $($Expected.Count) largest areas (actual $($top.Count))"
    for($i=0;$i -lt $Expected.Count;$i++){
        Assert-Today ($top[$i].Path -ieq $Expected[$i].Path -and $top[$i].Bytes -eq $Expected[$i].Bytes) "$Label rank $($i+1) is $($Expected[$i].Path) at $($Expected[$i].Bytes) bytes (actual $($top[$i].Path) at $($top[$i].Bytes))"
        Assert-Today ($top[$i].Name -and $top[$i].Name -notmatch '\\') "$Label rank $($i+1) has a readable name ('$($top[$i].Name)')"
    }
    Assert-Today (@((D 'TodayTopSpace').ItemsSource).Count -eq $Expected.Count) "$Label is bound to the visible list"
}
function Assert-TodayInside([object[]]$Top,[string]$Label){
    # "Largest inside" for each listed fixture folder, written out from the specification (see the Main phase comment).
    $expected=@{'Main'='Main\Data\Videos\Raw';'Main\Data'='Main\Data\Videos\Raw';'Main\Data\Videos'='Main\Data\Videos\Raw';'Main\Data\Videos\Raw'='';'Main\Local'='Main\Local\Temp'}
    foreach($item in @($Top)){
        $rel=$item.Path.Substring($script:tst.Base.Length).TrimStart('\')
        Assert-Today ($expected.ContainsKey($rel)) "$Label`: listed folder $rel is one the specification expects"
        $want=$expected[$rel]
        if($want){Assert-Today ($item.Inside -and $item.Inside.Path -ieq (Join-Path $script:tst.Base $want) -and $item.Inside.Bytes -eq (Get-ExpectedTotals 'Main')[(Join-Path $script:tst.Base $want)] -and $item.Inside.Name -and -not $item.Inside.Name.Contains('\') -and $item.Inside.Text -like "$($item.Inside.Name), *% of $($item.Name))") "$Label`: largest inside $rel is $want (actual '$(if($item.Inside){$item.Inside.Path})')"}
        else{Assert-Today ($null -eq $item.Inside) "$Label`: $rel has no folder inside that reaches 25% of it"}
    }
}
function Start-TodayTestScan([string]$Target,[string]$NextPhase){
    $script:SelfTestTarget=$Target  # Start-Analysis scans only this folder in self-tests (-TargetPaths)
    Show-Page 7 'Today';Invoke-TodayTestButton (D 'TodayScanDrive')
    Assert-Today ($mainTabs.SelectedIndex -eq 7) 'The one-click scan keeps the user on Today'
    $script:tst.Phase=$NextPhase;$script:tst.PhaseStarted=[datetime]::UtcNow
}
function Save-TodayStateLook([string]$Name){
    # What the user sees for one scan outcome: status line (text pattern + colour) and coverage headline + details.
    $status=(D 'TodayScanStatus').Text -replace '\d\d:\d\d','HH:mm'
    $coverage=if((D 'TodayResultsPanel').Visibility -eq 'Visible'){(D 'TodayScanCoverage').Text+' | '+$(if((D 'TodayScanCoverageDetail').Visibility -eq 'Visible'){(D 'TodayScanCoverageDetail').Text -replace '^\d+','N'}else{''})}else{'(no results shown)'}
    $script:tst.States[$Name]="$status | $((D 'TodayScanStatus').Foreground) | $coverage"
    $script:tst.Log.Add("look [$Name] $($script:tst.States[$Name])")
}
function Assert-TodayStatesDistinct{
    # Complete + full coverage, complete + limited coverage, and failed / cancelled must each look different.
    foreach($n in 'CompleteFull','CompleteLimited','Failed','Cancelled','CancelledEarlier'){Assert-Today ($script:tst.States.ContainsKey($n)) "The $n state was captured"}
    $looks=@('CompleteFull','CompleteLimited','Failed','Cancelled','CancelledEarlier'|ForEach-Object{$script:tst.States[$_]})
    Assert-Today (@($looks|Select-Object -Unique).Count -eq 5) 'Complete-full, complete-limited, failed, cancelled and cancelled-with-earlier-results each render differently'
    Assert-Today ($script:tst.States['Failed'] -like '*#FFB42318*' -and $script:tst.States['CompleteLimited'] -like '*#FF18864B*' -and $script:tst.States['CompleteLimited'] -notlike '*#FFB42318*') 'Limited coverage is styled as complete, never as failed'
}
function Test-ScanFinished{return (-not $script:activity.Active -and $script:activity.Kind -eq 'Scan' -and -not (Test-AnyOperationActive))}
function Complete-TodaySelfTest([string]$Outcome,[string]$Detail=''){
    $todayTestTimer.Stop()
    if($script:tst.DenyRule){try{$acl=Get-Acl -LiteralPath $script:tst.Denied;[void]$acl.RemoveAccessRule($script:tst.DenyRule);Set-Acl -LiteralPath $script:tst.Denied -AclObject $acl;$script:tst.DenyRule=$null}catch{$script:tst.Notes.Add('Could not restore the fixture ACL: '+$_.Exception.Message)}}
    foreach($name in @($script:tst.OriginalEnv.Keys)){Set-Item -Path "Env:$name" -Value $script:tst.OriginalEnv[$name]}
    $text="$Outcome`r`nChecks: $($script:tst.Checks)`r`n$Detail`r`nOpened locations:`r`n"+(($script:tst.Opened|ForEach-Object{"  $($_.Path) (file: $($_.IsFile))"}) -join "`r`n")+"`r`nNotes:`r`n"+($script:tst.Notes -join "`r`n")+"`r`n`r`n"+($script:tst.Log -join "`r`n")
    [IO.File]::WriteAllText((Join-Path $script:tst.Base 'SelfTest-Result.txt'),$text)
    Write-Host "$Outcome - $($script:tst.Checks) checks. Evidence: $($script:tst.Base)"
    $window.Tag=$(if($Outcome -eq 'PASS'){'PASS'}else{'FAIL'});$window.Close()
}

# ---- Build the fixture before the window shows -----------------------------------------------------------------
foreach($f in $script:fixtureFiles){if(@($f).Count -ne 2 -or [int64]$f[1] -lt 1MB/4){throw "Fixture spec error: $($f -join ',')"};$p=Join-Path $script:tst.Base $f[0];[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($p));$fs=[IO.File]::Create($p);try{$fs.SetLength([int64]$f[1])}finally{$fs.Dispose()};if((New-Object IO.FileInfo $p).Length -ne [int64]$f[1]){throw "Fixture file $p was not created at its specified size."}}
$link=Join-Path $script:tst.Main 'Data\LinkToVideos';$null=& cmd.exe /c mklink /J "$link" "$(Join-Path $script:tst.Main 'Data\Videos')" 2>&1
if(-not [IO.Directory]::Exists($link)){$script:tst.Notes.Add('KNOWN DEVIATION: the junction fixture could not be created, so link handling is not covered in this run.')}
# USERPROFILE too: the engine adds a known area (such as the profile's AppData\Local) when it contains the scan target,
# so a fixture under %TEMP% would otherwise bring the real AppData into a (read-only) test scan.
$script:tst|Add-Member -NotePropertyName OriginalEnv -NotePropertyValue @{LOCALAPPDATA=$env:LOCALAPPDATA;APPDATA=$env:APPDATA;USERPROFILE=$env:USERPROFILE}
$env:LOCALAPPDATA=Join-Path $script:tst.Main 'Local';$env:APPDATA=Join-Path $script:tst.Main 'Roaming';$env:USERPROFILE=Join-Path $script:tst.Base 'Profile'
$script:tst.Manifest=Get-TodayManifest $script:tst.Main
$script:todayOpenLocation={param([string]$Path,[bool]$IsFile) $script:tst.Opened.Add([pscustomobject]@{Path=$Path;IsFile=$IsFile})}
$script:todayNotify={param($Message,$Title) $script:tst.Notes.Add("Notice [$Title]: $Message")}
$script:cleanupNotify={param($Message,$Title) $script:tst.Notes.Add("Cleanup notice [$Title]: $Message")}
$script:cleanupConfirm={param($Message,$Title) $script:tst.Confirms.Add([string]$Message);$false}  # the user declines
$script:cleanupCloseConfirm={param($Message) $true}

$todayTestTimer=New-Object Windows.Threading.DispatcherTimer;$todayTestTimer.Interval=[TimeSpan]::FromMilliseconds(250)
$todayTestTimer.Add_Tick({
    try{
        if(([datetime]::UtcNow-$script:tst.PhaseStarted).TotalSeconds -gt 120){throw "Timed out in phase $($script:tst.Phase)."}
        switch($script:tst.Phase){
        'Main'{
            if(-not (Test-ScanFinished)){return}
            Assert-Today ($script:activity.State -eq 'Complete') 'The full fixture scan completed'
            Assert-Today ($mainTabs.SelectedIndex -eq 7 -and (D 'TodayResultsPanel').Visibility -eq 'Visible') 'Results appear on Today after the scan'
            Assert-Today ((D 'TodayScanStatus').Text -like 'Scan finished at *Nothing was deleted or changed.') 'Today says the scan finished and nothing changed'
            $s=Read-ScanSummaryFile
            Assert-Today ([int]$s.Depth -eq 3 -and [int]$s.MinimumSizeMB -eq 1 -and -not $s.FullDriveTree) "The one-click scan used the saved settings (3 levels, 1 MB), not the unsaved Full analysis fields (actual $($s.Depth), $($s.MinimumSizeMB) MB)"
            # Self-test scans are scoped to the fixture (-TargetPaths), so the record says Scoped; the paths are not recorded.
            Assert-Today ([int64]$s.AccessIssues -eq 0 -and [bool]$s.Scoped) 'The record shows a limited target with nothing unreadable'
            $d=$script:dot;$script:tst|Add-Member -Force -NotePropertyName MainWhen -NotePropertyValue (Get-ExpectedWhen ([string]$s.Completed))
            Assert-SummaryBlock "Scan complete${d}No unreadable folders recorded" "Scope: Limited to chosen folders${d}3 levels deep${d}folders shown from 1 MB" "Measured: $($script:tst.MainWhen)${d}no unreadable folders recorded" 'Complete scan'
            Assert-Today ((Get-SummaryBlock).Color -eq '#FF33445C') 'Complete scan: calm (non-warning) headline colour'
            Save-SummaryShot 'Summary-1-Complete'
            # Measured is the recorded time, not the time the results were loaded: rewrite this scan's record to a known
            # earlier time and reload the same results.
            $recordPath=Join-Path $script:scanFolder 'Scan-Summary.json';$recordText=[IO.File]::ReadAllText($recordPath)
            try{
                $o=$recordText|ConvertFrom-Json;$o.Completed='2026-11-20T09:05:00.0000000+00:00';[IO.File]::WriteAllText($recordPath,($o|ConvertTo-Json -Compress))
                Update-TodayScanResults
                Assert-SummaryBlock "Scan complete${d}No unreadable folders recorded" "Scope: Limited to chosen folders${d}3 levels deep${d}folders shown from 1 MB" "Measured: $(Get-ExpectedWhen '2026-11-20T09:05:00+00:00')${d}no unreadable folders recorded" 'Recorded time (rewritten to 20 Nov 2026 09:05 UTC)'
                # A missing record: nothing is guessed, and the results stay.
                [IO.File]::Delete($recordPath);Update-TodayScanResults
                Assert-SummaryBlock "Scan complete${d}Coverage unavailable" 'Scope: not recorded for this scan' "Measured: time unavailable${d}coverage unavailable" 'Missing Scan-Summary.json'
                Assert-Today ((Get-SummaryBlock).Color -eq '#FF8A5A00' -and @($script:todayScan.Summary.TopSpace).Count -gt 0) 'Missing record: amber headline, results kept'
                Save-SummaryShot 'Summary-2-MissingRecord'
                # A malformed record reads the same as a missing one.
                [IO.File]::WriteAllText($recordPath,'{"SchemaVersion":1,"Completed":');Update-TodayScanResults
                Assert-SummaryBlock "Scan complete${d}Coverage unavailable" 'Scope: not recorded for this scan' "Measured: time unavailable${d}coverage unavailable" 'Malformed Scan-Summary.json'
                # Standard and exhaustive records (hand-written, as the engine writes them without -TargetPaths).
                [IO.File]::WriteAllText($recordPath,'{"SchemaVersion":1,"Completed":"2026-11-24T14:32:00.0000000+00:00","Findings":40,"AccessIssues":128,"Scoped":false,"Depth":3,"MinimumSizeMB":100,"FullDriveTree":false,"CapacityBytes":1,"FreeBytes":1}');Update-TodayScanResults
                Assert-SummaryBlock "Scan complete${d}Some folders couldn't be read" "Scope: Standard C: scan${d}3 levels deep${d}folders shown from 100 MB" "Measured: $(Get-ExpectedWhen '2026-11-24T14:32:00+00:00')${d}128 folders couldn't be read" "Standard record (owner's example)"
                Save-SummaryShot 'Summary-3-StandardRecord'
                [IO.File]::WriteAllText($recordPath,'{"SchemaVersion":1,"Completed":"2026-11-24T14:32:00.0000000+00:00","Findings":40,"AccessIssues":0,"Scoped":false,"Depth":2,"MinimumSizeMB":250,"FullDriveTree":true,"CapacityBytes":1,"FreeBytes":1}');Update-TodayScanResults
                Assert-SummaryBlock "Scan complete${d}No unreadable folders recorded" "Scope: Exhaustive C: folder tree${d}2 levels deep${d}folders shown from 250 MB" "Measured: $(Get-ExpectedWhen '2026-11-24T14:32:00+00:00')${d}no unreadable folders recorded" 'Exhaustive record'
                Assert-Today ((D 'TodayCleanupEstimate').Text -like 'Up to*') 'Reloading with another record keeps the result lists'
            }finally{[IO.File]::WriteAllText($recordPath,$recordText);Update-TodayScanResults}
            Assert-SummaryBlock "Scan complete${d}No unreadable folders recorded" "Scope: Limited to chosen folders${d}3 levels deep${d}folders shown from 1 MB" "Measured: $($script:tst.MainWhen)${d}no unreadable folders recorded" 'Record restored'
            Save-TodayStateLook 'CompleteFull'
            # The free-space trend is refreshed from the snapshot this scan saved (same C: reading as its Scan-Summary.json).
            Assert-Today ($script:todayTrend -and $script:todayTrend.Last -and $script:todayTrend.Last.Source -eq 'Full scan' -and $script:todayTrend.Last.FreeBytes -eq [int64]$s.FreeBytes -and (D 'TodayTrendLast').Text -like 'Last measurement: *full scan.') "After the scan, the free-space trend shows its saved reading ($([int64]$s.FreeBytes) bytes free)"
            Assert-TopList (Get-ExpectedTop 'Main' 3 $MB) 'What uses the most space'
            $top=@($script:todayScan.Summary.TopSpace)
            Assert-Today (-not $top[0].InsideNote -and $top[1].InsideNote -like 'Part of*') 'A folder inside a larger listed folder is labelled, so sizes are not read as additive'
            Assert-Today (@($script:allRows|Where-Object{[string]$_.Path -like '*LinkToVideos*'}).Count -eq 0) 'The junction is not reported (links are not followed)'
            $options=@($script:todayScan.Summary.CleanupOptions)
            $expected=@($script:approvedInFixture|ForEach-Object{[pscustomobject]@{Path=(Join-Path $script:tst.Base $_);Bytes=(Get-ExpectedTotals 'Main')[(Join-Path $script:tst.Base $_)]}}|Sort-Object Bytes -Descending)
            Assert-Today ($options.Count -eq $expected.Count) "Safe cleanup options list exactly the $($expected.Count) approved fixture roots (actual $($options.Count))"
            [int64]$sum=0;for($i=0;$i -lt $expected.Count;$i++){$sum+=$expected[$i].Bytes;Assert-Today ($options[$i].Path -ieq $expected[$i].Path -and $options[$i].Bytes -eq $expected[$i].Bytes) "Cleanup option $($i+1) is $($expected[$i].Path) at $($expected[$i].Bytes) bytes (actual $($options[$i].Path) at $($options[$i].Bytes))"}
            Assert-Today ($script:todayScan.Summary.CleanupEstimateBytes -eq $sum -and $sum -eq [int64](12.75*$MB)) "The cleanup estimate is the specification total ($sum bytes)"
            Assert-Today ((D 'TodayCleanupEstimate').Text -eq ('Up to {0:N1} MB in 4 locations' -f 12.75)) "The estimate is labelled as an upper estimate ('$((D 'TodayCleanupEstimate').Text)')"
            Assert-Today ((D 'TodayCleanupNote').Text -like 'Estimate:*Nothing is deleted until you review and confirm.*') 'The estimate explains what it is and that nothing is deleted yet'
            Assert-Today (@($options|Where-Object{$_.Path -like '*SomeApp*' -or $_.Path -like '*\Temp\sub'}).Count -eq 0) 'A folder merely named Cache, and a folder inside an approved root, are not offered'
            # Scan-to-action increment 1: "Largest inside" (expected from the specification: drill into the largest folder
            # inside while it holds at least 25% of the listed folder). Main 43 MB (25% = 10.75): Data 29.75 -> Videos 21
            # -> Raw 12 -> Raw. Data 29.75 and Videos 21 also lead to Raw. Raw has nothing inside. Local 9 (25% = 2.25):
            # Temp 6, then Temp\sub 2 is below 2.25, so Temp (an approved root, eligible).
            Assert-TodayInside $top 'Main'
            $main=@($top|Where-Object{$_.Path -ieq $script:tst.Main})[0]
            Assert-Today ($main.EligibilityState -eq 'Contains' -and $main.EligibilityText -eq ('Not eligible itself. Contains 4 locations eligible for Safe Cleanup (up to {0:N1} MB).' -f 12.75)) "The broad folder says how much eligible cleanup it contains ('$($main.EligibilityText)')"
            $local=@($top|Where-Object{$_.Path -ieq (Join-Path $script:tst.Main 'Local')})[0]
            Assert-Today ($local.Inside.EligibilityState -eq 'Eligible' -and $local.Inside.EligibilityText -eq 'Eligible for Safe Cleanup: listed under Eligible for Safe Cleanup.' -and @($options|Where-Object{$_.Path -ieq $local.Inside.Path}).Count -eq 1) 'An eligible "largest inside" says so and is the same location as in the eligible list'
            Assert-Today (@($options|Where-Object{$_.EligibilityText -ne 'Eligible for Safe Cleanup'}).Count -eq 0) 'Every row of the eligible list is marked eligible'
            Assert-Today (@($top|Where-Object{$_.Path -ieq (Join-Path $script:tst.Main 'Data')})[0].EligibilityState -eq 'No') 'A folder containing only a look-alike "Cache" is not eligible and contains no eligible location'
            Save-TodayShot 'Today-Results'
            (D 'TodayTopSpace').BringIntoView();Save-TodayShot 'Today-LargestInside'
            # Every action, through the real template buttons.
            foreach($item in $top){
                $before=$script:tst.Opened.Count;Invoke-TodayTestButton (Get-RowButton 'TodayTopSpace' $item 'OpenFolder')
                Assert-Today ($script:tst.Opened.Count -eq $before+1 -and $script:tst.Opened[$before].Path -ceq $item.Path -and -not $script:tst.Opened[$before].IsFile) "Open folder opens exactly $($item.Path)"
                Invoke-TodayTestButton (Get-RowButton 'TodayTopSpace' $item 'ViewFinding')
                Assert-Today ($mainTabs.SelectedIndex -eq 1 -and $findingsGrid.SelectedItem -and [string]$findingsGrid.SelectedItem.Path -ceq $item.Path) "View finding selects exactly $($item.Path) on Findings"
                if($item.Rank -eq 2){Save-TodayShot 'Findings-From-Today'}
                if(-not $item.Inside){continue}
                # Largest inside: the same navigation, on the suggested descendant's own scan row.
                $inside=$item.Inside;$before=$script:tst.Opened.Count;Invoke-TodayTestButton (Get-RowButton 'TodayTopSpace' $inside 'OpenFolder')
                Assert-Today ($script:tst.Opened.Count -eq $before+1 -and $script:tst.Opened[$before].Path -ceq $inside.Path -and -not $script:tst.Opened[$before].IsFile) "Largest inside of $($item.Name): Open folder opens exactly $($inside.Path)"
                Invoke-TodayTestButton (Get-RowButton 'TodayTopSpace' $inside 'ViewFinding')
                Assert-Today ($mainTabs.SelectedIndex -eq 1 -and $findingsGrid.SelectedItem -and [object]::ReferenceEquals($findingsGrid.SelectedItem,$inside.Row)) "Largest inside of $($item.Name): View finding selects exactly that scan row ($($inside.Path))"
                if($item.Rank -eq 1){Save-TodayShot 'Findings-From-LargestInside'}
            }
            Assert-Today (@(Get-RowButtons 'TodayTopSpace'|Where-Object{[string]$_.Tag -eq 'ReviewCleanup'}).Count -eq 0) 'Top space consumers offer no Review cleanup button (navigation only)'
            # A junction is never suggested. The engine never reports paths through links (asserted above), so a row for
            # the real junction Main\Data\LinkToVideos is added to the loaded findings: 25 MB would make it Data's (and
            # Main's) largest inside if it were followed. The UI's link check must skip it; then the real rows are restored.
            $link=Join-Path $script:tst.Main 'Data\LinkToVideos'
            if([IO.Directory]::Exists($link)){
                $realRows=$script:allRows
                try{
                    $script:allRows=@($realRows)+@([pscustomobject]@{Selected=$false;Size='25 MB';Bytes=[string](25*$MB);PercentOfC='';Safety='Review first';Source='Recursive largest folder';Category='Large folder';Path=$link;Recommendation='';CleanupEligible='No'})
                    Update-TodayScanResults
                    Assert-Today (@($script:todayScan.Summary.TopSpace|Where-Object{$_.Inside -and $_.Inside.Path -like '*LinkToVideos*'}).Count -eq 0) 'A junction row inside the broad folder is never suggested as largest inside'
                    Assert-TodayInside @($script:todayScan.Summary.TopSpace|Where-Object{$_.Path -notlike '*LinkToVideos*'}) 'Main (with a junction row added)'
                }finally{$script:allRows=$realRows;Update-TodayScanResults}
            }
            Assert-TodayInside @($script:todayScan.Summary.TopSpace) 'Main (restored)'
            $top=@($script:todayScan.Summary.TopSpace);$options=@($script:todayScan.Summary.CleanupOptions)
            @($script:safeRows)[-1].Selected=$true  # a stale tick elsewhere must not ride along
            foreach($item in $options){
                $before=$script:tst.Opened.Count;Invoke-TodayTestButton (Get-RowButton 'TodayCleanupOptions' $item 'OpenFolder')
                Assert-Today ($script:tst.Opened.Count -eq $before+1 -and $script:tst.Opened[$before].Path -ceq $item.Path) "Open folder opens exactly $($item.Path)"
                Invoke-TodayTestButton (Get-RowButton 'TodayCleanupOptions' $item 'ReviewCleanup')
                $selected=@($script:safeRows|Where-Object Selected)
                Assert-Today ($mainTabs.SelectedIndex -eq 2 -and $selected.Count -eq 1 -and [string]$selected[0].Path -ceq $item.Path) "Review cleanup pre-selects only $($item.Path)"
                Assert-Today (-not $script:cleanupProcess -and -not $script:cleanupBusy -and $script:tst.Confirms.Count -eq 0) 'Review cleanup starts nothing by itself'
                Assert-Today ((C 'CleanupSummary').Text -like 'Selected from Today:*Nothing has been deleted*') 'Safe Cleanup says the item came from Today and nothing was deleted'
            }
            Assert-FixtureUnchanged 'by scanning and by every Today action'
            # Through the existing review: the read-only preview runs, the confirmation is shown, the user declines.
            Invoke-TodayTestButton (Get-RowButton 'TodayCleanupOptions' $options[0] 'ReviewCleanup');Save-TodayShot 'SafeCleanup-Preselected'
            Invoke-TodayTestButton (C 'CleanSelected')
            $script:tst.Phase='Confirm';$script:tst.PhaseStarted=[datetime]::UtcNow
        }
        'Confirm'{
            if($script:cleanupBusy -or (Test-AnyOperationActive)){return}
            Assert-Today ($script:tst.Confirms.Count -eq 1) 'The existing Safe Cleanup confirmation was shown once'
            $message=$script:tst.Confirms[0];$first=@($script:todayScan.Summary.CleanupOptions)[0].Path
            Assert-Today ($message.Contains($first) -and @(@($script:todayScan.Summary.CleanupOptions)|Select-Object -Skip 1|Where-Object{$message.Contains($_.Path)}).Count -eq 0) 'The confirmation lists only the location chosen on Today'
            Assert-Today ($script:activity.State -eq 'Cancelled' -and (C 'ActivityMessage').Text -like '*not confirmed. Nothing was deleted.*') 'Declining the confirmation deletes nothing'
            Assert-FixtureUnchanged 'after declining the cleanup confirmation'
            Assert-Today ((D 'TodayCleanupEstimate').Text -like 'Up to*' -and (D 'TodayResultsPanel').Visibility -eq 'Visible') 'A declined review keeps Today scan results'
            $d=$script:dot;$earlierScope="Scope: Limited to chosen folders${d}3 levels deep${d}folders shown from 1 MB";$earlierMeasured="Measured: $($script:tst.MainWhen)${d}no unreadable folders recorded"
            Start-TodayTestScan $script:tst.Main 'Confirm'
            Assert-SummaryBlock "Showing an earlier scan${d}A new scan is running" $earlierScope $earlierMeasured 'Earlier results while a new scan runs'
            Save-SummaryShot 'Summary-4-Earlier-Running'
            Invoke-TodayTestButton (C 'CancelActivity')
            Assert-Today ($script:activity.State -eq 'Cancelled' -and (D 'TodayScanStatus').Foreground.ToString() -eq '#FF526277' -and (D 'TodayScanStatus').Text -like "Scan cancelled at *The results below are from the earlier scan measured $($script:tst.MainWhen).") 'Cancelling with earlier results: grey status naming the earlier scan by its recorded time'
            Assert-SummaryBlock "Showing an earlier scan${d}The new scan was cancelled" $earlierScope $earlierMeasured 'Earlier results after a cancelled scan'
            Assert-Today ((D 'TodayScanCoverage').Text -notlike '*Scan complete*') 'Cancelling with earlier results never says "Scan complete"'
            Save-SummaryShot 'Summary-5-Earlier-Cancelled'
            Save-TodayStateLook 'CancelledEarlier'
            # Engine failure: the earlier results stay, clearly labelled.
            $failure=Join-Path $script:tst.Base 'Failing-Engine.ps1';[IO.File]::WriteAllText($failure,'exit 3');$script:enginePath=$failure
            Start-TodayTestScan $script:tst.Main 'Failed'
        }
        'Failed'{
            if(-not (Test-ScanFinished)){return}
            $script:enginePath=$script:tst.OriginalEngine
            Assert-Today ($script:activity.State -eq 'Failed' -and (D 'TodayScanStatus').Text -like 'The scan did not finish*Nothing was changed.*earlier scan measured*') 'A failed scan says so and labels the results as from the earlier scan'
            Assert-Today ((D 'TodayResultsPanel').Visibility -eq 'Visible' -and @($script:todayScan.Summary.CleanupOptions).Count -eq 4) 'Earlier results stay available after a failed scan'
            Assert-Today ((D 'TodayScanStatus').Foreground.ToString() -eq '#FFB42318') 'A failed scan has its own (red) styling'
            $d=$script:dot
            Assert-SummaryBlock "Showing an earlier scan${d}The new scan didn't finish" "Scope: Limited to chosen folders${d}3 levels deep${d}folders shown from 1 MB" "Measured: $($script:tst.MainWhen)${d}no unreadable folders recorded" 'Earlier results after a failed scan'
            Assert-Today ((D 'TodayScanStatus').Text -like "*The results below are from the earlier scan measured $($script:tst.MainWhen).") 'A failed scan names the earlier scan by its recorded time'
            Save-TodayStateLook 'Failed';Save-TodayShot 'Today-Failed';Save-SummaryShot 'Summary-6-Earlier-Failed'
            # Simulate confirmed cleanup of two test-owned Temp files with an independently known result.
            $removed=@('Main\Local\Temp\a.tmp','Main\Local\Temp\sub\b.tmp')
            foreach($rel in $removed){
                $path=Join-Path $script:tst.Base $rel
                [IO.File]::Delete($path)
                $script:tst.Manifest.Remove($path)
            }
            $script:fixtureFiles=@($script:fixtureFiles|Where-Object{$_[0] -notin $removed})
            $when=[datetimeoffset]'2026-11-24T12:34:00+00:00'
            $cleanupView=Get-SafeCleanupResultView -Finished ([pscustomobject]@{Outcome='Completed';When=$when.ToString('o');DeletedFiles=2;DeletedBytes=(6*$MB)}) -Locations @()
            $findingsBefore=$findingsGrid.ItemsSource
            Update-SafeCleanupRows $cleanupView
            Show-SafeCleanupResults $cleanupView
            Assert-Today ((D 'TodayResultsPanel').Visibility -eq 'Collapsed' -and $null -eq $script:todayScan.Summary -and $null -eq $script:todayScan.Completed) 'Today clears and hides its pre-cleanup scan results'
            Assert-Today ([object]::ReferenceEquals($findingsBefore,$findingsGrid.ItemsSource)) 'Resetting Today leaves the separate findings data available'
            Show-Page 2 'Safe Cleanup';Invoke-TodayTestButton (C 'NavToday')
            Assert-Today ($mainTabs.SelectedIndex -eq 7 -and $script:todayScan.State -eq 'Idle' -and -not (Test-AnyOperationActive) -and (D 'TodayScanDrive').IsEnabled) 'Returning to Today keeps it ready for a manual scan without starting one'
            Assert-Today ((D 'TodayLastCleanup').Visibility -eq 'Visible' -and (D 'TodayLastCleanupWhen').Text -eq ('Finished '+$when.LocalDateTime.ToString('yyyy-MM-dd HH:mm')) -and (D 'TodayLastCleanupText').Text -match '2 files deleted \(6(?:[.,]0+)? MB\)') 'Today shows the cleanup date, measured deletion count and size'
            Assert-Today ($null -eq $script:todayScan.Record -and $null -eq $script:todayScan.View -and (D 'TodayScanStatus').Text -eq 'Scan C: drive when you want current results.') 'After cleanup the summary record is cleared and Today invites a manual scan'
            Save-TodayShot 'Today-AfterCleanup';Save-SummaryShot 'Summary-7-AfterCleanup'
            Invoke-TodayTestButton (D 'TodayViewCleanupResult')
            Assert-Today ($mainTabs.SelectedIndex -eq 2 -and (CR 'ResultsCard').Visibility -eq 'Visible' -and -not (Test-AnyOperationActive)) 'View cleanup results opens the existing report without starting work'
            Invoke-TodayTestButton (C 'NavToday')
            Assert-Today (-not (Test-AnyOperationActive) -and (D 'TodayResultsPanel').Visibility -eq 'Collapsed') 'Repeated visits also remain idle and hide the earlier results'
            Start-TodayTestScan $script:tst.Main 'Refreshed'
        }
        'Refreshed'{
            if(-not (Test-ScanFinished)){return}
            Assert-Today ($script:activity.State -eq 'Complete' -and $mainTabs.SelectedIndex -eq 7 -and (D 'TodayResultsPanel').Visibility -eq 'Visible') 'A completed manual scan restores fresh results on Today'
            Assert-TopList (Get-ExpectedTop 'Main' 3 $MB) 'Manually refreshed Top space consumers'
            $s=Read-ScanSummaryFile;$d=$script:dot
            Assert-SummaryBlock "Scan complete${d}No unreadable folders recorded" "Scope: Limited to chosen folders${d}3 levels deep${d}folders shown from 1 MB" "Measured: $(Get-ExpectedWhen ([string]$s.Completed))${d}no unreadable folders recorded" 'After the manual scan following cleanup'
            $options=@($script:todayScan.Summary.CleanupOptions)
            Assert-Today ($options.Count -eq 3 -and @($options|Where-Object Path -EQ (Join-Path $script:tst.Main 'Local\Temp')).Count -eq 0) 'The manual scan drops the cleaned Temp row and preserves the other cleanup options'
            Assert-FixtureUnchanged 'after the manual scan'
            $partialView=Get-SafeCleanupResultView -Finished ([pscustomobject]@{Outcome='Partial';When='2026-11-24T12:35:00+00:00';DeletedFiles=0;DeletedBytes=0;FailedFiles=1}) -Locations @()
            Update-SafeCleanupRows $partialView
            Assert-Today ((D 'TodayResultsPanel').Visibility -eq 'Collapsed' -and (D 'TodayLastCleanupText').Text -like '*some items remain*0 files deleted*') 'A reported partial cleanup with no deletions also clears Today and shows its actual outcome'
            $script:SelfTestTarget=Join-Path $script:tst.Main 'Data';(C 'MinSizeText').Text='1';(C 'DepthCombo').SelectedIndex=2
            Show-Page 0 'Full storage analysis';Invoke-TodayTestButton (C 'StartScan')
            Assert-Today ($mainTabs.SelectedIndex -eq 0) 'A scan started from Full storage analysis stays on that page'
            $script:tst.Phase='NoCleanup';$script:tst.PhaseStarted=[datetime]::UtcNow
        }
        'NoCleanup'{
            if(-not (Test-ScanFinished)){return}
            Assert-Today ($script:activity.State -eq 'Complete' -and $mainTabs.SelectedIndex -eq 0) 'The scan without cleanup candidates completed on Full storage analysis'
            Assert-Today ((D 'TodayScanStatus').Text -like 'Scan finished at*') 'Today was updated by the scan started from Full storage analysis'
            Assert-TopList (Get-ExpectedTop 'Main\Data' 3 $MB) 'No-cleanup scan: What uses the most space'
            Assert-Today (@($script:todayScan.Summary.CleanupOptions).Count -eq 0 -and $script:todayScan.Summary.CleanupEstimateBytes -eq 0) 'No cleanup option and no estimate when nothing is eligible'
            Assert-Today ((D 'TodayCleanupEstimate').Text -eq 'Nothing to clean safely' -and (D 'TodayCleanupEmpty').Visibility -eq 'Visible' -and (D 'TodayCleanupEmpty').Text -like '*minimum folder size (1 MB)*') 'The empty state explains why there is nothing to clean'
            Assert-Today (@($script:safeRows).Count -eq 0 -and -not (C 'CleanSelected').IsEnabled) 'Safe Cleanup has nothing selectable'
            Invoke-TodayTestButton (C 'NavToday')
            Assert-Today (-not (Test-AnyOperationActive)) 'Returning to Today after the manual scan stays idle'
            Save-TodayShot 'Today-NoCleanup'
            Assert-FixtureUnchanged 'after the no-cleanup scan'
            # Partial coverage: one folder is unreadable for the current user (deny list/read on a test-owned folder).
            $script:tst.Denied=Join-Path $script:tst.Partial 'Locked'
            $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User
            $script:tst.DenyRule=New-Object Security.AccessControl.FileSystemAccessRule($sid,[Security.AccessControl.FileSystemRights]::ReadData,[Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit',[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Deny)
            $acl=Get-Acl -LiteralPath $script:tst.Denied;$acl.AddAccessRule($script:tst.DenyRule);Set-Acl -LiteralPath $script:tst.Denied -AclObject $acl
            Start-TodayTestScan $script:tst.Partial 'Partial'
        }
        'Partial'{
            if(-not (Test-ScanFinished)){return}
            Assert-Today ($script:activity.State -eq 'Complete') 'The partial-coverage scan completed'
            $s=Read-ScanSummaryFile
            Assert-Today ([int64]$s.AccessIssues -ge 1 -and $script:todayScan.Summary.Partial) "The unreadable folder is counted as an access issue ($($s.AccessIssues))"
            $d=$script:dot;$n=[int64]$s.AccessIssues
            Assert-SummaryBlock "Scan complete${d}Some folders couldn't be read" "Scope: Limited to chosen folders${d}3 levels deep${d}folders shown from 1 MB" "Measured: $(Get-ExpectedWhen ([string]$s.Completed))${d}$n folder$(if($n -ne 1){'s'}) couldn't be read" 'Partial coverage'
            Assert-Today ((Get-SummaryBlock).Color -eq '#FF33445C') 'Complete scan with limited coverage: calm, non-warning headline'
            Assert-Today ((D 'TodayScanStatus').Text -like 'Scan finished at*' -and (D 'TodayScanStatus').Foreground.ToString() -eq '#FF18864B') 'A completed scan with limited coverage is still reported as complete, not failed'
            Save-TodayStateLook 'CompleteLimited'
            Assert-TodayStatesDistinct
            Assert-TopList (Get-ExpectedTop 'Partial' 3 $MB) 'Partial scan: What uses the most space (readable part)'
            Save-TodayShot 'Today-Partial';Save-SummaryShot 'Summary-8-Partial'
            Assert-FixtureUnchanged 'after all scans'
            Complete-TodaySelfTest 'PASS'
        }
        }
    }catch{
        $todayTestTimer.Stop();$timer.Stop();if($script:scanProcess -and -not $script:scanProcess.HasExited){Stop-Process -Id $script:scanProcess.Id -Force};$script:scanProcess=$null
        Write-UiError ($_.Exception.ToString()+$_.ScriptStackTrace);try{Save-TodayShot ('Failure-'+$script:tst.Phase)}catch{}
        Complete-TodaySelfTest 'FAIL' ($_.Exception.Message+"`r`n"+$_.ScriptStackTrace)
    }
})
$script:todaySelfTestStart={
    try{
        Assert-Today ($mainTabs.SelectedIndex -eq 7) 'The app opens on Today'
        Assert-Today ((D 'TodayScanDrive').IsEnabled -and (D 'TodayScanDrive').Content -eq 'Scan C: drive') 'Today shows an enabled Scan C: drive button'
        Assert-Today ((D 'TodayResultsPanel').Visibility -eq 'Collapsed') 'No results are shown before a scan'
        Assert-Today ((D 'TodayScanDefaults').Text -like '*at least 100 MB, 3 levels deep*') "Today names the shipped scan defaults ('$((D 'TodayScanDefaults').Text)')"
        Save-TodayShot 'Today-Start'
        # The owner's saved settings drive the one-click scan (through the real Settings page Save).
        $script:settingsFields['DefaultMinimumSizeMB'].Box.Text='1';$script:settingsFields['DefaultScanDepth'].Box.Text='3'
        Assert-Today (Save-SettingsPage) 'Scan settings saved through the Settings page'
        Assert-Today ((D 'TodayScanDefaults').Text -like '*at least 1 MB, 3 levels deep*') 'Today shows the newly saved scan settings'
        # Unsaved one-off edits on Full storage analysis must not leak into the one-click scan.
        (C 'MinSizeText').Text='999';(C 'DepthCombo').SelectedIndex=0
        # Cancel: start, then cancel from the pinned activity panel before the engine finishes.
        Start-TodayTestScan $script:tst.Main 'Cancel'
        Assert-Today ((C 'ActivityPanel').Visibility -eq 'Visible' -and (C 'CancelActivity').IsEnabled -and (C 'CancelActivity').Content -eq 'Cancel scan') 'Progress and Cancel are shown while the scan runs'
        Assert-Today (-not (D 'TodayScanDrive').IsEnabled -and -not (C 'StartScanTop').IsEnabled) 'No second scan can start while one runs'
        Assert-Today ((D 'TodayScanStatus').Text -like 'Scanning C: (read-only)*') 'Today says a read-only scan is running'
        Save-TodayShot 'Today-Scanning'
        Invoke-TodayTestButton (C 'CancelActivity')
        Assert-Today ($null -eq $script:scanProcess -and $script:activity.State -eq 'Cancelled') 'Cancel stops the scan'
        Assert-Today ((D 'TodayScanStatus').Text -like 'Scan cancelled at *Nothing was changed.' -and (D 'TodayResultsPanel').Visibility -eq 'Collapsed') 'Today reports the cancellation and shows no results'
        Assert-Today ((D 'TodayScanDrive').IsEnabled) 'The scan button is available again after cancelling'
        Assert-Today ((D 'TodayScanStatus').Foreground.ToString() -eq '#FF526277') 'A cancelled scan has its own (neutral) styling'
        Save-TodayStateLook 'Cancelled';Save-TodayShot 'Today-Cancelled'
        Assert-FixtureUnchanged 'after a cancelled scan'
        Start-TodayTestScan $script:tst.Main 'Main'
        $todayTestTimer.Start()
    }catch{Write-UiError ($_.Exception.ToString()+$_.ScriptStackTrace);if($script:scanProcess -and -not $script:scanProcess.HasExited){Stop-Process -Id $script:scanProcess.Id -Force};$script:scanProcess=$null;Complete-TodaySelfTest 'FAIL' ($_.Exception.Message+"`r`n"+$_.ScriptStackTrace)}
}
# Start once loaded and idle (also works while the Windows session is locked; screenshots render off-screen).
$window.Add_Loaded({[void]$window.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle,[Action]{& $script:todaySelfTestStart})})
$window.Add_Closed({$todayTestTimer.Stop()})
