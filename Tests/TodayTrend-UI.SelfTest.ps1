# Today free-space trend self-test (-TodayTrendSelfTest -SelfTestTarget <absolute disposable folder>). Runs inside the
# real WPF host. For each state it writes a disposable History folder from the manifest below, points the trend at it,
# opens Today through the real Today navigation button, and checks what the card shows against the manifest:
# headline (change, unit, direction), period dates, values, last-measurement time, gap and skipped lines, and the chart
# (one dot per kept reading, a line break at each gap). Every History file's SHA-256, length and last-write time must be
# identical before and after. Screenshots: <SelfTestTarget>\TodayTrend-<id>\Screenshots\Today-Trend-<State>.png
# Expected values come from the manifest (written by hand), never from Modules\FreeSpaceTrend.psm1.
if(-not $SelfTestTarget -or -not [IO.Path]::IsPathRooted($SelfTestTarget)){throw 'The Today trend self-test requires an absolute -SelfTestTarget folder.'}
$script:trt=[pscustomobject]@{Phase='Start';Checks=0;Base=(Join-Path ([IO.Path]::GetFullPath($SelfTestTarget)) ('TodayTrend-'+[guid]::NewGuid().ToString('N').Substring(0,12)));Log=[Collections.Generic.List[string]]::new()}
$script:trt|Add-Member Shots (Join-Path $script:trt.Base 'Screenshots');[void][IO.Directory]::CreateDirectory($script:trt.Shots)
$GBt=[int64]1073741824
# Whole minutes, so every time in the manifest displays exactly.
$script:trtNow=[datetime]::SpecifyKind([datetime]::UtcNow.Date.AddHours([datetime]::UtcNow.Hour).AddMinutes([datetime]::UtcNow.Minute),[DateTimeKind]::Utc)

# ---- Manifest. Each reading: hours before now (UTC), free GB, Scan (snapshot file) or Check (Quiet-State.json). -------
# Invalid records are listed separately with the reason they must be skipped. Drive size: 476.00 GB (a 512 GB disk).
$script:trtCapacity=[int64](476*$GBt)
$script:trtStates=[ordered]@{
    Empty=[pscustomobject]@{Readings=@();Invalid=@();Expect=[pscustomobject]@{State='Empty';Headline='No saved C: measurements yet';Period='';Duration='';Change=$null;Skipped=0;Gaps=0;Dots=0;Lines=0}}
    Single=[pscustomobject]@{Readings=@(@{H=0.5;GB=41.75;Kind='Check'});Invalid=@();Expect=[pscustomobject]@{State='Single';Change=$null;Skipped=0;Gaps=0;Dots=1;Lines=0}}
    Normal=[pscustomobject]@{Readings=@(@{H=336;GB=60;Kind='Scan'},@{H=240;GB=58.5;Kind='Scan'},@{H=144;GB=57;Kind='Check'},@{H=72;GB=54;Kind='Scan'},@{H=24;GB=52.25;Kind='Check'},@{H=2;GB=51;Kind='Check'});Invalid=@()
        Expect=[pscustomobject]@{State='Normal';Change=-9.0;Duration='14 days';Skipped=0;Gaps=0;Dots=6;Lines=1}}   # 60 -> 51 GB, 336-2 = 334 hours = 13.9 days
    Gaps=[pscustomobject]@{Readings=@(@{H=720;GB=70;Kind='Scan'},@{H=672;GB=69;Kind='Scan'},@{H=384;GB=66;Kind='Scan'},@{H=288;GB=65;Kind='Scan'},@{H=144;GB=64;Kind='Check'},@{H=1;GB=75.5;Kind='Check'})
        Invalid=@(@{Why='future';H=-48;GB=80},@{Why='negative';H=100;GB=-3},@{Why='wrong drive';H=200;GB=30},@{Why='malformed'})
        Expect=[pscustomobject]@{State='Gaps';Change=5.5;Duration='30 days';Skipped=4;Gaps=1;GapFromH=672;GapToH=384;GapDuration='12 days';Dots=6;Lines=2}}   # 70 -> 75.5 GB over 719 hours; one gap 672 -> 384 h (12 days)
    InvalidOnly=[pscustomobject]@{Readings=@();Invalid=@(@{Why='negative';H=10;GB=-1},@{Why='wrong drive';H=20;GB=10},@{Why='malformed'})
        Expect=[pscustomobject]@{State='Empty';Headline='No saved C: measurements yet';Change=$null;Skipped=3;Gaps=0;Dots=0;Lines=0}}
}

function Assert-Trend([bool]$Condition,[string]$Message){if(-not $Condition){throw "FAILED [$($script:trt.Phase)]: $Message"};$script:trt.Checks++;$script:trt.Log.Add("ok [$($script:trt.Phase)] $Message")}
function Get-TrendTestTime([double]$Hours){return $script:trtNow.AddHours(-$Hours)}
function Format-TrendTestLocal([datetime]$Utc,[string]$Format='yyyy-MM-dd HH:mm'){return [TimeZoneInfo]::ConvertTimeFromUtc($Utc,[TimeZoneInfo]::Local).ToString($Format,[Globalization.CultureInfo]::InvariantCulture)}
function Write-TrendFixture([string]$Dir,$Spec){
    [void][IO.Directory]::CreateDirectory($Dir);$i=0
    foreach($r in @($Spec.Readings|Where-Object{$_.Kind -eq 'Scan'})){
        $at=Get-TrendTestTime $r.H;$i++
        $body=[ordered]@{Version='1.6.1';ScannedAt=$at.ToString('o');Drive=@{Capacity=$script:trtCapacity;Used=$script:trtCapacity-[int64]($r.GB*$GBt);Free=[int64]($r.GB*$GBt)};Findings=@();Recoverable=0;Anomalies=@()}
        [IO.File]::WriteAllText((Join-Path $Dir ('Snapshot-'+$at.ToString('yyyyMMdd-HHmmss')+'.json')),($body|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($true))
    }
    $checks=@($Spec.Readings|Where-Object{$_.Kind -eq 'Check'}|Sort-Object{-$_.H})
    if($checks.Count){
        $state=foreach($c in $checks){[ordered]@{CheckedAtUtc=(Get-TrendTestTime $c.H).ToString('o');Drive=[ordered]@{Capacity=$script:trtCapacity;Free=[int64]($c.GB*$GBt);Used=0};Watches=@()}}
        $state=@($state);$history=@($checks|ForEach-Object{[ordered]@{When=(Get-TrendTestTime $_.H).ToString('o');Free=[int64]($_.GB*$GBt);AlertCount=0}})
        $doc=[ordered]@{Current=$state[$state.Count-1];Previous=$(if($state.Count -ge 2){$state[$state.Count-2]}else{$null});Alerts=@();ActiveKeys=@();History=$history}
        [IO.File]::WriteAllText((Join-Path $Dir 'Quiet-State.json'),(ConvertTo-Json -InputObject $doc -Depth 8),[Text.UTF8Encoding]::new($false))
    }
    $n=0
    foreach($bad in @($Spec.Invalid)){
        $n++;$name='Snapshot-20200101-0000{0:00}.json' -f $n
        if($bad.Why -eq 'malformed'){[IO.File]::WriteAllText((Join-Path $Dir $name),'{"ScannedAt":"2026-11-01T00:00:00Z","Drive":{"Free":');continue}
        $drive=@{Capacity=$script:trtCapacity;Free=[int64]($bad.GB*$GBt)};if($bad.Why -eq 'wrong drive'){$drive['Name']='D:'}
        [IO.File]::WriteAllText((Join-Path $Dir $name),([ordered]@{ScannedAt=(Get-TrendTestTime $bad.H).ToString('o');Drive=$drive}|ConvertTo-Json -Depth 4))
    }
}
function Get-TrendFolderState([string]$Dir){
    if(-not [IO.Directory]::Exists($Dir)){return '<no folder>'}
    $sha=[Security.Cryptography.SHA256]::Create()
    try{return (@([IO.Directory]::GetFiles($Dir,'*',[IO.SearchOption]::AllDirectories)|Sort-Object|ForEach-Object{$f=New-Object IO.FileInfo $_;"$($f.Name)|$($f.Length)|$($f.LastWriteTimeUtc.Ticks)|"+[BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($_)))}) -join "`n")}finally{$sha.Dispose()}
}
function Save-TrendShot([string]$Name){
    (D 'TodayTrendCard').BringIntoView();$window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ContextIdle);$window.UpdateLayout()
    $bitmap=New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$window.ActualWidth),([int]$window.ActualHeight),96,96,([Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($window);$encoder=New-Object Windows.Media.Imaging.PngBitmapEncoder;$encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[IO.File]::Create((Join-Path $script:trt.Shots ($Name+'.png')));try{$encoder.Save($stream)}finally{$stream.Dispose()}
}
function Format-TrendTestSize([double]$GB){if($GB -ge 1){return ('{0:N2} GB' -f $GB)};return ('{0:N1} MB' -f ($GB*1024))}

function Test-TrendState([string]$Name,$Spec){
    $script:trt.Phase=$Name;$e=$Spec.Expect
    $dir=Join-Path $script:trt.Base "$Name\History"
    if($Name -ne 'Empty'){Write-TrendFixture $dir $Spec}   # Empty: the History folder does not exist at all
    $before=Get-TrendFolderState $dir
    $script:todayTrendHistory=$dir
    Show-Page 0 'Full storage analysis';(C 'NavToday').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)));$window.UpdateLayout()
    Assert-Trend ($mainTabs.SelectedIndex -eq 7) 'The Today button opens Today'
    $t=$script:todayTrend
    Assert-Trend ($null -ne $t -and $t.State -eq $e.State) "Trend state is $($e.State) (actual $(if($t){$t.State}))"
    $valid=@($Spec.Readings|Sort-Object{-$_.H})
    $head=(D 'TodayTrendHeadline').Text;$period=(D 'TodayTrendPeriod').Text;$values=(D 'TodayTrendValues');$last=(D 'TodayTrendLast');$gaps=(D 'TodayTrendGaps');$skipped=(D 'TodayTrendSkipped')
    switch($e.State){
        'Empty'{
            Assert-Trend ($head -eq $e.Headline -and $period -like 'Run Scan C: drive or Check watched locations.*') "Empty headline and next step shown ('$head')"
            Assert-Trend ($values.Visibility -eq 'Collapsed' -and $last.Visibility -eq 'Collapsed' -and $gaps.Visibility -eq 'Collapsed' -and (D 'TodayTrendChartPanel').Visibility -eq 'Collapsed') 'Empty: no values, no last time, no gap line and no chart'
        }
        'Single'{
            $r=$valid[0];$at=Format-TrendTestLocal (Get-TrendTestTime $r.H)
            Assert-Trend ($head -eq "One measurement so far: $(Format-TrendTestSize $r.GB) free") "Single headline: '$head'"
            Assert-Trend ($period -eq "Measured $at. A change needs a second measurement.") "Single says when it was measured and that a change needs a second reading: '$period'"
            Assert-Trend ($last.Visibility -eq 'Visible' -and $last.Text -eq "Last measurement: $at (local time), watched-folder check.") "Last measurement: '$($last.Text)'"
        }
        default{
            $first=$valid[0];$lastR=$valid[$valid.Count-1];$from=Format-TrendTestLocal (Get-TrendTestTime $first.H);$to=Format-TrendTestLocal (Get-TrendTestTime $lastR.H)
            Assert-Trend ([math]::Round($lastR.GB-$first.GB,2) -eq $e.Change) 'Manifest self-check: last minus first is the expected change'
            Assert-Trend ($t.ChangeBytes -eq [int64]($e.Change*$GBt)) "Change in bytes is $([int64]($e.Change*$GBt)) (actual $($t.ChangeBytes))"
            $word=if($e.Change -lt 0){'fell'}else{'rose'}
            Assert-Trend ($head -eq "Free space $word by $(Format-TrendTestSize ([math]::Abs($e.Change)))") "Headline shows direction, amount and unit: '$head'"
            Assert-Trend ($period -eq "Over $($e.Duration): $from to $to, $($valid.Count) measurements") "Period shows its length, both dates and the number of measurements: '$period'"
            Assert-Trend ($values.Text -eq "$(Format-TrendTestSize $first.GB) free at the first measurement, $(Format-TrendTestSize $lastR.GB) free at the last.") "Values: '$($values.Text)'"
            $kind=if($lastR.Kind -eq 'Scan'){'full scan'}else{'watched-folder check'}
            Assert-Trend ($last.Text -eq "Last measurement: $to (local time), $kind.") "Last measurement: '$($last.Text)'"
            Assert-Trend ((D 'TodayTrendAxisStart').Text -eq (Format-TrendTestLocal (Get-TrendTestTime $first.H) 'yyyy-MM-dd') -and (D 'TodayTrendAxisEnd').Text -eq (Format-TrendTestLocal (Get-TrendTestTime $lastR.H) 'yyyy-MM-dd')) 'Chart axis shows the first and last dates'
        }
    }
    if($e.Gaps){
        $gf=Format-TrendTestLocal (Get-TrendTestTime $e.GapFromH);$gt=Format-TrendTestLocal (Get-TrendTestTime $e.GapToH)
        Assert-Trend ($gaps.Visibility -eq 'Visible' -and $gaps.Text -eq "1 gap of more than 7 days without measurements (longest $($e.GapDuration), $gf to $gt). The change compares the first and last measurements only; nothing is assumed in between.") "Gap is labelled with its dates: '$($gaps.Text)'"
        Assert-Trend ((D 'TodayTrendLegend').Text -like '*The line breaks where there is a gap of more than 7 days.') 'Legend explains the broken line'
    }else{Assert-Trend ($gaps.Visibility -eq 'Collapsed') 'No gap line when there is no gap'}
    if($e.Skipped){Assert-Trend ($skipped.Visibility -eq 'Visible' -and $skipped.Text -eq "$($e.Skipped) saved records were skipped because they don't reliably describe C: free space.") "Skipped count shown: '$($skipped.Text)'"}
    else{Assert-Trend ($skipped.Visibility -eq 'Collapsed') 'No skipped line when nothing was skipped'}
    $tile=(D 'TodayChange').Text
    $expectTile=switch($e.State){'Empty'{'No saved C: measurements yet.'}'Single'{'One measurement so far. A change needs a second one.'}default{"Free space $(if($e.Change -lt 0){'fell'}else{'rose'}) by $(Format-TrendTestSize ([math]::Abs($e.Change))) over $($e.Duration), since $(Format-TrendTestLocal (Get-TrendTestTime $valid[0].H))."}}
    Assert-Trend ($tile -eq $expectTile) "WHAT CHANGED tile tells the same story as the trend: '$tile'"
    $children=@((D 'TodayTrendChart').Children)
    $dots=@($children|Where-Object{$_ -is [Windows.Shapes.Ellipse]}).Count;$lines=@($children|Where-Object{$_ -is [Windows.Shapes.Polyline]}).Count
    Assert-Trend ($dots -eq $e.Dots -and $lines -eq $e.Lines) "Chart: $($e.Dots) dots (one per measurement) and $($e.Lines) line(s) (actual $dots, $lines)"
    # The scan results card is not affected by the trend.
    Assert-Trend ((D 'TodayResultsPanel').Visibility -eq 'Collapsed' -and (D 'TodayScanDrive').IsEnabled) 'Scan C: drive and its (empty) results card are unchanged'
    Save-TrendShot ("Today-Trend-$Name")
    $after=Get-TrendFolderState $dir
    Assert-Trend ($before -eq $after) "History files unchanged (SHA-256, length, last-write time; nothing added or removed)$(if($Name -eq 'Empty'){': the missing folder was not created'})"
}

$script:trendSelfTestStart={
    $outcome='FAIL';$detail=''
    try{
        $script:trt.Phase='Start'
        Assert-Trend ($mainTabs.SelectedIndex -eq 7) 'The app opens on Today'
        Assert-Trend ($script:todayTrendHistory -eq $script:DataPaths.History) 'By default the trend reads the data folder History (where scans and checks save)'
        foreach($name in $script:trtStates.Keys){Test-TrendState $name $script:trtStates[$name]}
        # A trend that cannot be computed must only affect its own card.
        $script:trt.Phase='Fault';$script:todayTrendHistory=''   # no folder given: the trend cannot be computed
        (C 'NavToday').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)));$window.UpdateLayout()
        Assert-Trend ((D 'TodayTrendHeadline').Text -eq 'The free-space trend could not be shown' -and (D 'TodayTrendChartPanel').Visibility -eq 'Collapsed' -and (D 'TodayChange').Text -eq 'Not available: the free-space trend could not be shown.' -and $mainTabs.SelectedIndex -eq 7 -and (D 'TodayFree').Text) 'A failure shows a plain message on the trend card only; the rest of Today still loads'
        $outcome='PASS'
    }catch{$detail=$_.Exception.Message+"`r`n"+$_.ScriptStackTrace;try{Write-UiError $detail;Save-TrendShot ('Failure-'+$script:trt.Phase)}catch{}}
    [IO.File]::WriteAllText((Join-Path $script:trt.Base 'SelfTest-Result.txt'),"$outcome`r`nChecks: $($script:trt.Checks)`r`n$detail`r`n`r`n"+($script:trt.Log -join "`r`n"))
    Write-Host "$outcome - $($script:trt.Checks) checks. Evidence: $($script:trt.Base)"
    $window.Tag=$outcome;$window.Close()
}
$window.Add_Loaded({[void]$window.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle,[Action]{& $script:trendSelfTestStart})})
