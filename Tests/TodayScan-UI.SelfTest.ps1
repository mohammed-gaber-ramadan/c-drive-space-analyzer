# Today scan journey self-test (-TodayScanSelfTest -SelfTestTarget <absolute disposable folder>). Runs inside the real
# WPF host and drives Today -> Scan C: drive -> results -> every action through the same buttons a user clicks.
# The scan engine runs for real against a generated fixture (-TargetPaths, as -SelfTest does). Every approved cleanup
# root is redirected into the fixture (LOCALAPPDATA/APPDATA for this process and its workers), so real caches are never
# measured or touched. Expected sizes, rankings and cleanup options come from the fixture specification below, never
# from the code under test.
# Phases: saved defaults -> cancel -> full results + every action -> decline the cleanup confirmation -> engine failure
#         (earlier results kept) -> no eligible cleanup -> partial coverage (an unreadable folder).
# After every phase the fixture's files (length + last-write time, links not followed) must be unchanged.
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
            Assert-Today ([int64]$s.AccessIssues -eq 0 -and (D 'TodayScanCoverage').Text -eq 'Scan complete. No unreadable folders were recorded in the scanned areas.') 'Complete scan with full coverage: calm headline'
            Assert-Today ((D 'TodayScanCoverageDetail').Text -notlike '*could not be read*') 'No skipped-folder count when nothing was skipped'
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
            Assert-Today ((D 'TodayCleanupEstimate').Text -like 'Up to*') 'A declined review does not mark Today out of date'
            Update-SafeCleanupRows ([pscustomobject]@{Locations=@()})  # the hook a finished Safe Cleanup run calls
            Assert-Today ((D 'TodayCleanupEstimate').Text -like 'Measured before the cleanup at *' -and (D 'TodayCleanupNote').Text -like '*out of date*Scan again*') 'After a cleanup run, Today marks its cleanup sizes as out of date'
            # Review finding (follow-up): Top space consumers (sizes, Largest inside, eligibility notes) are marked too.
            Assert-Today ((D 'TodayTopStale').Visibility -eq 'Visible' -and (D 'TodayTopStaleTitle').Text -like 'Out of date: a Safe Cleanup run finished at *, after this scan.' -and (D 'TodayTopStaleNote').Text -like "*sizes, the 'Largest inside' folders and the eligibility notes*Scan again*") 'After a cleanup run, Top space consumers is marked out of date too'
            Assert-Today (@($script:todayScan.Summary.TopSpace|Where-Object{$_.Inside}).Count -ge 1 -and (D 'TodayTopSpace').Visibility -eq 'Visible') 'The earlier results stay visible under the out-of-date notice (wording only, nothing re-measured)'
            Assert-FixtureUnchanged 'after marking Today out of date'
            Show-Page 7 'Today';(D 'TodayTopStale').BringIntoView();Save-TodayShot 'Today-OutOfDate'
            Show-Page 2 'Safe Cleanup';Invoke-TodayTestButton (C 'NavToday')
            Assert-Today (-not (Test-AnyOperationActive)) 'Returning to Today after a run with no reported removals does not scan'
            # A reported removal refreshes exactly on return. Cancel keeps the earlier results labelled.
            Update-SafeCleanupRows ([pscustomobject]@{Locations=@();DeletedFiles=1})
            Show-Page 2 'Safe Cleanup'
            Assert-Today (-not (Test-AnyOperationActive)) 'Safe Cleanup remains idle until the user returns to Today'
            Invoke-TodayTestButton (C 'NavToday')
            Assert-Today ($script:todayScan.State -eq 'Running' -and $mainTabs.SelectedIndex -eq 7) 'Returning to Today after confirmed removals starts its read-only scan'
            Assert-Today ((D 'TodayScanCoverage').Text -like 'Showing the earlier scan from *. No unreadable folders were recorded*') 'While a new scan runs, the earlier coverage line names the earlier scan'
            Invoke-TodayTestButton (C 'CancelActivity')
            Assert-Today ($script:activity.State -eq 'Cancelled' -and (D 'TodayScanStatus').Foreground.ToString() -eq '#FF526277' -and (D 'TodayScanStatus').Text -like 'Scan cancelled at *earlier scan at*') 'Cancelling with earlier results: grey status that points to the earlier scan'
            Assert-Today ((D 'TodayScanCoverage').Text -like 'Showing the earlier scan from *' -and (D 'TodayScanCoverage').Text -notlike '*Scan complete*' -and (D 'TodayResultsPanel').Visibility -eq 'Visible') 'Cancelling with earlier results keeps them, labelled as earlier, never "Scan complete"'
            Assert-Today ((D 'TodayTopStale').Visibility -eq 'Visible') 'Cancelling an automatic refresh keeps the cleanup-stale warning'
            Show-Page 2 'Safe Cleanup';Invoke-TodayTestButton (C 'NavToday')
            Assert-Today (-not (Test-AnyOperationActive)) 'After cancelling, returning to Today does not retry automatically'
            Save-TodayStateLook 'CancelledEarlier'
            # Engine failure: the earlier results stay, clearly labelled.
            $failure=Join-Path $script:tst.Base 'Failing-Engine.ps1';[IO.File]::WriteAllText($failure,'exit 3');$script:enginePath=$failure
            Update-SafeCleanupRows ([pscustomobject]@{Locations=@();DeletedFiles=2})
            Show-Page 2 'Safe Cleanup';Invoke-TodayTestButton (C 'NavToday')
            $script:tst.Phase='Failed';$script:tst.PhaseStarted=[datetime]::UtcNow
        }
        'Failed'{
            if(-not (Test-ScanFinished)){return}
            $script:enginePath=$script:tst.OriginalEngine
            Assert-Today ($script:activity.State -eq 'Failed' -and (D 'TodayScanStatus').Text -like 'The scan did not finish*Nothing was changed.*earlier scan at*') 'A failed scan says so and labels the results as from the earlier scan'
            Assert-Today ((D 'TodayTopStale').Visibility -eq 'Visible') 'A failed scan keeps the out-of-date notice on the earlier results'
            Assert-Today ((D 'TodayResultsPanel').Visibility -eq 'Visible' -and @($script:todayScan.Summary.CleanupOptions).Count -eq 4) 'Earlier results stay available after a failed scan'
            Assert-Today ((D 'TodayScanStatus').Foreground.ToString() -eq '#FFB42318') 'A failed scan has its own (red) styling'
            Assert-Today ((D 'TodayScanCoverage').Text -like 'Showing the earlier scan from *. No unreadable folders were recorded*' -and (D 'TodayScanCoverage').Text -notlike '*Scan complete*') 'After a failed scan the coverage line names the earlier scan, never "Scan complete"'
            Save-TodayStateLook 'Failed';Save-TodayShot 'Today-Failed'
            Show-Page 2 'Safe Cleanup';Invoke-TodayTestButton (C 'NavToday')
            Assert-Today (-not (Test-AnyOperationActive)) 'After a failed refresh, returning to Today does not start another one'
            # Simulate confirmed cleanup of the two test-owned Temp files, then scan the same fixture again.
            $removed=@('Main\Local\Temp\a.tmp','Main\Local\Temp\sub\b.tmp')
            foreach($rel in $removed){
                $path=Join-Path $script:tst.Base $rel
                [IO.File]::Delete($path)
                $script:tst.Manifest.Remove($path)
            }
            $script:fixtureFiles=@($script:fixtureFiles|Where-Object{$_[0] -notin $removed})
            Update-SafeCleanupRows ([pscustomobject]@{Locations=@();DeletedFiles=$removed.Count})
            Show-Page 2 'Safe Cleanup';Invoke-TodayTestButton (C 'NavToday')
            $script:tst.Phase='Refreshed';$script:tst.PhaseStarted=[datetime]::UtcNow
        }
        'Refreshed'{
            if(-not (Test-ScanFinished)){return}
            Assert-Today ($script:activity.State -eq 'Complete' -and $mainTabs.SelectedIndex -eq 7) 'Automatic refresh completes on Today'
            Assert-Today ((D 'TodayTopStale').Visibility -eq 'Collapsed') 'Only a completed refresh clears the stale warning'
            Assert-TopList (Get-ExpectedTop 'Main' 3 $MB) 'Automatically refreshed Top space consumers'
            $options=@($script:todayScan.Summary.CleanupOptions)
            Assert-Today ($options.Count -eq 3 -and @($options|Where-Object Path -EQ (Join-Path $script:tst.Main 'Local\Temp')).Count -eq 0) 'Automatic refresh drops the cleaned Temp row and preserves the other cleanup options'
            Assert-FixtureUnchanged 'after the automatic refresh'
            # This manual scan uses Full storage analysis options and satisfies another pending refresh.
            Update-SafeCleanupRows ([pscustomobject]@{Locations=@();DeletedFiles=1})
            $script:SelfTestTarget=Join-Path $script:tst.Main 'Data';(C 'MinSizeText').Text='1';(C 'DepthCombo').SelectedIndex=2
            Show-Page 0 'Full storage analysis';Invoke-TodayTestButton (C 'StartScan')
            Assert-Today ($mainTabs.SelectedIndex -eq 0) 'A scan started from Full storage analysis stays on that page'
            $script:tst.Phase='NoCleanup';$script:tst.PhaseStarted=[datetime]::UtcNow
        }
        'NoCleanup'{
            if(-not (Test-ScanFinished)){return}
            Assert-Today ($script:activity.State -eq 'Complete' -and $mainTabs.SelectedIndex -eq 0) 'The scan without cleanup candidates completed on Full storage analysis'
            Assert-Today ((D 'TodayScanStatus').Text -like 'Scan finished at*') 'Today was updated by the scan started from Full storage analysis'
            Assert-Today ((D 'TodayTopStale').Visibility -eq 'Collapsed') 'A new completed scan clears the out-of-date notice on Top space consumers'
            Assert-TopList (Get-ExpectedTop 'Main\Data' 3 $MB) 'No-cleanup scan: What uses the most space'
            Assert-Today (@($script:todayScan.Summary.CleanupOptions).Count -eq 0 -and $script:todayScan.Summary.CleanupEstimateBytes -eq 0) 'No cleanup option and no estimate when nothing is eligible'
            Assert-Today ((D 'TodayCleanupEstimate').Text -eq 'Nothing to clean safely' -and (D 'TodayCleanupEmpty').Visibility -eq 'Visible' -and (D 'TodayCleanupEmpty').Text -like '*minimum folder size (1 MB)*') 'The empty state explains why there is nothing to clean'
            Assert-Today (@($script:safeRows).Count -eq 0 -and -not (C 'CleanSelected').IsEnabled) 'Safe Cleanup has nothing selectable'
            Invoke-TodayTestButton (C 'NavToday')
            Assert-Today (-not (Test-AnyOperationActive)) 'A completed manual scan clears the pending automatic refresh'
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
            Assert-Today ((D 'TodayScanCoverage').Text -eq "Scan complete. Some folders couldn't be read. Results reflect the locations scanned." -and (D 'TodayScanCoverage').Foreground.ToString() -eq '#FF33445C') 'Complete scan with limited coverage: calm, non-warning headline'
            Assert-Today ((D 'TodayScanCoverageDetail').Visibility -eq 'Visible' -and (D 'TodayScanCoverageDetail').Text -like "$([int64]$s.AccessIssues) folder* could not be read (access denied or in use)*") 'The skipped-folder count stays visible in the details line'
            Assert-Today ((D 'TodayScanStatus').Text -like 'Scan finished at*' -and (D 'TodayScanStatus').Foreground.ToString() -eq '#FF18864B') 'A completed scan with limited coverage is still reported as complete, not failed'
            Save-TodayStateLook 'CompleteLimited'
            Assert-TodayStatesDistinct
            Assert-TopList (Get-ExpectedTop 'Partial' 3 $MB) 'Partial scan: What uses the most space (readable part)'
            Save-TodayShot 'Today-Partial'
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
