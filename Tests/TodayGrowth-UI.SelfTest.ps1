# Today "Top growing locations" self-test (-TodayGrowthSelfTest -SelfTestTarget <absolute disposable folder>). Runs inside the
# real WPF host. For each state it writes a disposable History folder (Quiet-State.json) from the manifest below, points the
# card at it, opens Today through the real Today navigation button, and checks what the card shows against the manifest:
# headline, the rows (location, path, increase with units, both measurement times), the "more" and "skipped" lines, and
# that the other Today cards are untouched. Every History file's SHA-256, length and last-write time must be identical before
# and after. Screenshots: <SelfTestTarget>\TodayGrowth-<id>\Screenshots\Today-Growth-<State>.png
# Expected values come from the manifest (written by hand), never from Modules\TopGrowers.psm1.
if(-not $SelfTestTarget -or -not [IO.Path]::IsPathRooted($SelfTestTarget)){throw 'The Today growth self-test requires an absolute -SelfTestTarget folder.'}
$script:grt=[pscustomobject]@{Phase='Start';Checks=0;Base=(Join-Path ([IO.Path]::GetFullPath($SelfTestTarget)) ('TodayGrowth-'+[guid]::NewGuid().ToString('N').Substring(0,12)));Log=[Collections.Generic.List[string]]::new()}
$script:grt|Add-Member Shots (Join-Path $script:grt.Base 'Screenshots');[void][IO.Directory]::CreateDirectory($script:grt.Shots)
$GBg=[int64]1073741824
# Whole minutes, so every time in the manifest displays exactly. Previous check 72 h before now, Current 24 h before now (48 h apart = "2 days").
$script:grtNow=[datetime]::SpecifyKind([datetime]::UtcNow.Date.AddHours([datetime]::UtcNow.Hour).AddMinutes([datetime]::UtcNow.Minute),[DateTimeKind]::Utc)
$script:grtPrevH=72;$script:grtCurH=24

# ---- Manifest. Watch: N=name, P=path, A=GB in the previous check, B=GB in the current check (null = not in that check), PC/CC = complete there, Ex = exists in current.
function New-GrW([string]$N,[string]$P,$A,$B,[bool]$PC=$true,[bool]$CC=$true,[bool]$Ex=$true){@{N=$N;P=$P;A=$A;B=$B;PC=$PC;CC=$CC;Ex=$Ex}}
$script:grtStates=[ordered]@{
    Empty=[pscustomobject]@{Folder=$false;Checks=0;Watches=@();Expect=[pscustomobject]@{State='NoComparable';Headline='No comparable checks yet';Detail='No watched-folder check is saved yet. Run Check watched locations now and again later: growth needs two complete checks of the same location.';Rows=@();More='';Skipped=0}}
    OneCheck=[pscustomobject]@{Folder=$true;Checks=1;Watches=@((New-GrW 'Downloads' 'C:\Users\tester\Downloads' $null 12));Expect=[pscustomobject]@{State='NoComparable';Headline='No comparable checks yet';Detail='ONECHECK';Rows=@();More='';Skipped=0}}
    NoGrowth=[pscustomobject]@{Folder=$true;Checks=2;Watches=@((New-GrW 'Downloads' 'C:\Users\tester\Downloads' 12 10),(New-GrW 'Temp' 'C:\Users\tester\AppData\Local\Temp' 2 2));Expect=[pscustomobject]@{State='NoGrowth';Headline='No growth found';Detail='None of the 2 comparable locations is larger than at the earlier check.';Rows=@();More='';Skipped=0}}
    Normal=[pscustomobject]@{Folder=$true;Checks=2;Watches=@((New-GrW 'Downloads' 'C:\Users\tester\Downloads' 10 15.5),(New-GrW 'Temp' 'C:\Users\tester\AppData\Local\Temp' 2 6),(New-GrW 'npm cache' 'C:\Users\tester\AppData\Local\npm-cache' 1 5),(New-GrW 'Docker' 'C:\Users\tester\AppData\Local\Docker' 3 4),(New-GrW 'Thumbnails' 'C:\Users\tester\AppData\Local\Thumbs' 0.1 0.4),(New-GrW 'Old logs' 'C:\Users\tester\Logs' 8 6))
        Expect=[pscustomobject]@{State='Normal';Headline='5 locations grew; the largest 3 shown';Detail='';More='2 more growing locations not shown.';Skipped=0
            Rows=@(@{Name='Downloads';Path='C:\Users\tester\Downloads';Inc=5.5;A=10;B=15.5},@{Name='npm cache';Path='C:\Users\tester\AppData\Local\npm-cache';Inc=4;A=1;B=5},@{Name='Temp';Path='C:\Users\tester\AppData\Local\Temp';Inc=4;A=2;B=6})}}   # Temp ties with npm cache at +4 GB; ordered by path
    Partial=[pscustomobject]@{Folder=$true;Checks=2;Watches=@((New-GrW 'Downloads' 'C:\Users\tester\Downloads' 10 12.25),(New-GrW 'Browser cache' 'C:\Users\tester\AppData\Local\Browser' 1 40 $true $false),(New-GrW 'Mail' 'C:\Users\tester\Mail' 3 $null),(New-GrW 'Build' 'C:\Users\tester\Build' $null 7))
        Expect=[pscustomobject]@{State='Partial';Headline='1 location grew';Detail='';More='';Skipped=3
            Rows=@(@{Name='Downloads';Path='C:\Users\tester\Downloads';Inc=2.25;A=10;B=12.25})}}   # skipped: Browser cache (partial in the current check, would be +39 GB), Mail (only in the previous), Build (only in the current)
}

function Assert-Growth([bool]$Condition,[string]$Message){if(-not $Condition){throw "FAILED [$($script:grt.Phase)]: $Message"};$script:grt.Checks++;$script:grt.Log.Add("ok [$($script:grt.Phase)] $Message")}
function Get-GrowthTestTime([double]$Hours){return $script:grtNow.AddHours(-$Hours)}
function Format-GrowthTestLocal([datetime]$Utc){return [TimeZoneInfo]::ConvertTimeFromUtc($Utc,[TimeZoneInfo]::Local).ToString('yyyy-MM-dd HH:mm',[Globalization.CultureInfo]::InvariantCulture)}
function Format-GrowthTestSize([double]$GB){if($GB -ge 1){return ('{0:N2} GB' -f $GB)};return ('{0:N1} MB' -f ($GB*1024))}
function New-GrowthTestWatch($W,[string]$Side){
    $gb=$(if($Side -eq 'A'){$W.A}else{$W.B});if($null -eq $gb){return $null}
    $complete=$(if($Side -eq 'A'){$W.PC}else{$W.CC});$exists=$(if($Side -eq 'B'){$W.Ex}else{$true})
    return [ordered]@{Id=($W.N.ToLower() -replace '\W','');Name=$W.N;Kind='Folder';Path=$W.P;Bytes=[int64]($gb*$GBg);Size='x';Files=1;Complete=$complete;Exists=$exists;Errors=0}
}
function Write-GrowthFixture([string]$Dir,$Spec){
    [void][IO.Directory]::CreateDirectory($Dir)
    $drive=[ordered]@{Capacity=[int64](476*$GBg);Free=[int64](100*$GBg);Used=0}
    $cur=[ordered]@{CheckedAtUtc=(Get-GrowthTestTime $script:grtCurH).ToString('o');Drive=$drive;Watches=@($Spec.Watches|ForEach-Object{New-GrowthTestWatch $_ 'B'}|Where-Object{$_})}
    $prev=$null;if($Spec.Checks -ge 2){$prev=[ordered]@{CheckedAtUtc=(Get-GrowthTestTime $script:grtPrevH).ToString('o');Drive=$drive;Watches=@($Spec.Watches|ForEach-Object{New-GrowthTestWatch $_ 'A'}|Where-Object{$_})}}
    if($Spec.Checks -eq 1){$cur.Watches=@($Spec.Watches|ForEach-Object{New-GrowthTestWatch $_ 'B'}|Where-Object{$_})}
    $doc=[ordered]@{Current=$cur;Previous=$prev;Alerts=@();ActiveKeys=@();History=@()}
    [IO.File]::WriteAllText((Join-Path $Dir 'Quiet-State.json'),(ConvertTo-Json -InputObject $doc -Depth 8),[Text.UTF8Encoding]::new($false))
}
function Get-GrowthFolderState([string]$Dir){
    if(-not [IO.Directory]::Exists($Dir)){return '<no folder>'}
    $sha=[Security.Cryptography.SHA256]::Create()
    try{return (@([IO.Directory]::GetFiles($Dir,'*',[IO.SearchOption]::AllDirectories)|Sort-Object|ForEach-Object{$f=New-Object IO.FileInfo $_;"$($f.Name)|$($f.Length)|$($f.LastWriteTimeUtc.Ticks)|"+[BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($_)))}) -join "`n")}finally{$sha.Dispose()}
}
function Save-GrowthShot([string]$Name){
    (D 'TodayGrowthCard').BringIntoView();$window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ContextIdle);$window.UpdateLayout()
    $bitmap=New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$window.ActualWidth),([int]$window.ActualHeight),96,96,([Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($window);$encoder=New-Object Windows.Media.Imaging.PngBitmapEncoder;$encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[IO.File]::Create((Join-Path $script:grt.Shots ($Name+'.png')));try{$encoder.Save($stream)}finally{$stream.Dispose()}
}

function Test-GrowthState([string]$Name,$Spec){
    $script:grt.Phase=$Name;$e=$Spec.Expect
    $dir=Join-Path $script:grt.Base "$Name\History"
    if($Spec.Folder){Write-GrowthFixture $dir $Spec}   # Empty: the History folder does not exist at all
    $before=Get-GrowthFolderState $dir
    $script:todayGrowthHistory=$dir;$script:todayTrendHistory=$dir
    Show-Page 0 'Full storage analysis';(C 'NavToday').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)));$window.UpdateLayout()
    Assert-Growth ($mainTabs.SelectedIndex -eq 7) 'The Today button opens Today'
    $g=$script:todayGrowth
    Assert-Growth ($null -ne $g -and $g.State -eq $e.State) "Card state is $($e.State) (actual $(if($g){$g.State}))"
    $prevT=Format-GrowthTestLocal (Get-GrowthTestTime $script:grtPrevH);$curT=Format-GrowthTestLocal (Get-GrowthTestTime $script:grtCurH)
    Assert-Growth ((D 'TodayGrowthHeadline').Text -eq $e.Headline) "Headline: '$((D 'TodayGrowthHeadline').Text)'"
    $detailExpected=if($e.Detail -eq 'ONECHECK'){"Only one watched-folder check is saved (from $curT). Run Check watched locations again later: growth needs two complete checks of the same location."}else{$e.Detail}
    $detail=D 'TodayGrowthDetail'
    if($detailExpected){Assert-Growth ($detail.Visibility -eq 'Visible' -and $detail.Text -eq $detailExpected) "Detail: '$($detail.Text)'"}else{Assert-Growth ($detail.Visibility -eq 'Collapsed') 'No detail line'}
    $rows=@($e.Rows)
    Assert-Growth ((D 'TodayGrowthRows').Visibility -eq $(if($rows.Count){'Visible'}else{'Collapsed'})) "Rows area is $(if($rows.Count){'shown'}else{'hidden'})"
    foreach($i in 1..3){
        $b=D "TodayGrow$i"
        if($i -gt $rows.Count){Assert-Growth ($b.Visibility -eq 'Collapsed') "Row $i is not shown";continue}
        $x=$rows[$i-1]
        Assert-Growth ($b.Visibility -eq 'Visible' -and (D "TodayGrow${i}Rank").Text -eq "$i") "Row $i is shown with rank $i"
        Assert-Growth ((D "TodayGrow${i}Name").Text -eq $x.Name -and (D "TodayGrow${i}Path").Text -eq $x.Path) "Row $i location: $($x.Name), $($x.Path)"
        Assert-Growth ((D "TodayGrow${i}Amount").Text -eq "+$(Format-GrowthTestSize $x.Inc)") "Row $i increase with units: '$((D "TodayGrow${i}Amount").Text)'"
        Assert-Growth ([math]::Round($x.B-$x.A,2) -eq $x.Inc) "Row $i manifest self-check: current minus previous is the increase"
        Assert-Growth ((D "TodayGrow${i}Detail").Text -eq "$(Format-GrowthTestSize $x.A) at $prevT, $(Format-GrowthTestSize $x.B) at $curT") "Row $i shows both sizes and both measurement times: '$((D "TodayGrow${i}Detail").Text)'"
    }
    if($rows.Count){Assert-Growth ((D 'TodayGrowthPeriod').Text -match "^Compared the check of $([regex]::Escape($prevT)) with the check of $([regex]::Escape($curT)) \(2 days apart\), \d+ locations? measured completely in both\.$") "Period line names both checks: '$((D 'TodayGrowthPeriod').Text)'"}
    elseif($e.State -eq 'NoGrowth'){Assert-Growth ((D 'TodayGrowthPeriod').Text -like "Compared the check of $prevT with the check of $curT (2 days apart), 2 locations measured completely in both.") "Period line: '$((D 'TodayGrowthPeriod').Text)'"}
    else{Assert-Growth ((D 'TodayGrowthPeriod').Visibility -eq 'Collapsed') 'No period line when there is no pair of checks'}
    $more=D 'TodayGrowthMore';if($e.More){Assert-Growth ($more.Visibility -eq 'Visible' -and $more.Text -eq $e.More) "More line: '$($more.Text)'"}else{Assert-Growth ($more.Visibility -eq 'Collapsed') 'No more line'}
    $sk=D 'TodayGrowthSkipped'
    if($e.Skipped){Assert-Growth ($sk.Visibility -eq 'Visible' -and $sk.Text -like "$($e.Skipped) locations were not compared (*).") "Skipped count shown: '$($sk.Text)'"}else{Assert-Growth ($sk.Visibility -eq 'Collapsed') 'No skipped line'}
    Assert-Growth ((D 'TodayGrowthNote').Text -like '*not proof*' -and (D 'TodayGrowthNote').Text -like '*application*not shown yet*') 'The note says growth is not proof and no application is named'
    Assert-Growth (-not ((@((D 'TodayGrowthCard').Child.Children|ForEach-Object{if($_ -is [Windows.Controls.TextBlock]){$_.Text}})) -join ' ' -match 'caused|culprit')) 'The card makes no claim about what caused growth'
    # The other Today cards are not affected by this card.
    Assert-Growth ((D 'TodayResultsPanel').Visibility -eq 'Collapsed' -and (D 'TodayScanDrive').IsEnabled -and (D 'TodayTrendCard').Visibility -eq 'Visible' -and (D 'TodayTrendHeadline').Text) 'Scan C: drive, its results card and the free-space trend are unchanged'
    Save-GrowthShot ("Today-Growth-$Name")
    $after=Get-GrowthFolderState $dir
    Assert-Growth ($before -eq $after) "History files unchanged (SHA-256, length, last-write time; nothing added or removed)$(if(-not $Spec.Folder){': the missing folder was not created'})"
}

$script:growthSelfTestStart={
    $outcome='FAIL';$detail=''
    try{
        $script:grt.Phase='Start'
        Assert-Growth ($mainTabs.SelectedIndex -eq 7) 'The app opens on Today'
        Assert-Growth ($script:todayGrowthHistory -eq $script:DataPaths.History) 'By default the card reads the data folder History (where checks save their state)'
        foreach($name in $script:grtStates.Keys){Test-GrowthState $name $script:grtStates[$name]}
        # A card that cannot be computed must only affect itself.
        $script:grt.Phase='Fault';$script:todayGrowthHistory=''
        (C 'NavToday').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)));$window.UpdateLayout()
        Assert-Growth ((D 'TodayGrowthHeadline').Text -eq 'Growing locations could not be shown' -and (D 'TodayGrowthRows').Visibility -eq 'Collapsed' -and (D 'TodayGrowthNote').Text -eq '' -and $mainTabs.SelectedIndex -eq 7 -and (D 'TodayFree').Text -and (D 'TodayTrendHeadline').Text) 'A failure shows a plain message on this card only; the rest of Today (including the trend) still loads'
        Save-GrowthShot 'Today-Growth-Fault'
        $outcome='PASS'
    }catch{$detail=$_.Exception.Message+"`r`n"+$_.ScriptStackTrace;try{Write-UiError $detail;Save-GrowthShot ('Failure-'+$script:grt.Phase)}catch{}}
    [IO.File]::WriteAllText((Join-Path $script:grt.Base 'SelfTest-Result.txt'),"$outcome`r`nChecks: $($script:grt.Checks)`r`n$detail`r`n`r`n"+($script:grt.Log -join "`r`n"))
    Write-Host "$outcome - $($script:grt.Checks) checks. Evidence: $($script:grt.Base)"
    $window.Tag=$outcome;$window.Close()
}
$window.Add_Loaded({[void]$window.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle,[Action]{& $script:growthSelfTestStart})})
