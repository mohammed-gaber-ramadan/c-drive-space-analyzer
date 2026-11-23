# Today "Top growing locations" self-test (-TodayGrowthSelfTest -SelfTestTarget <absolute disposable folder>). Runs inside the
# real WPF host. For each state it writes a disposable History folder (Quiet-State.json) from the manifest below, points the
# card at it, opens Today through the real Today navigation button, and checks what the card shows against the manifest:
# headline, the rows (location, path, increase with units, both measurement times), the "more" and "skipped" lines, and
# that the other Today cards are untouched. Every file in the state folder (History and any fixture folders) must have an identical
# SHA-256, length and last-write time before and after. Screenshots: <SelfTestTarget>\TodayGrowth-<id>\Screenshots\Today-Growth-<State>.png
# Likely app (1.7, increment 3): the AttribA and AttribB states give the card a program list (seam $script:todayGrowthPrograms), real
# disposable app-data folders and one real junction, and check per row the label, the evidence line, that Open folder opens exactly the
# shown folder and is not offered for a link, and that the measured numbers are the ones in the manifest. The other states have no
# inventory: no label is shown and the card says so.
# Expected values come from the manifest (written by hand), never from Modules\TopGrowers.psm1 or Modules\GrowthAttribution.psm1.
if(-not $SelfTestTarget -or -not [IO.Path]::IsPathRooted($SelfTestTarget)){throw 'The Today growth self-test requires an absolute -SelfTestTarget folder.'}
$script:grt=[pscustomobject]@{Phase='Start';Checks=0;Base=(Join-Path ([IO.Path]::GetFullPath($SelfTestTarget)) ('TodayGrowth-'+[guid]::NewGuid().ToString('N').Substring(0,12)));Log=[Collections.Generic.List[string]]::new()}
$script:grt|Add-Member Shots (Join-Path $script:grt.Base 'Screenshots');[void][IO.Directory]::CreateDirectory($script:grt.Shots)
$GBg=[int64]1073741824
$grtHalf='{0:N1} MB' -f 0.5   # the 0.5 MB growth threshold (owner decision 2026-11-23), written in the current culture like the card's other sizes
# Whole minutes, so every time in the manifest displays exactly. Previous check 50 h before now, Current 2 h before now (48 h apart = "2 days";
# the newer check is under 24 h old, so the period line has no age sentence). The MixedStale and SmallOnly states set their own hours (PrevH/CurH).
$script:grtNow=[datetime]::SpecifyKind([datetime]::UtcNow.Date.AddHours([datetime]::UtcNow.Hour).AddMinutes([datetime]::UtcNow.Minute),[DateTimeKind]::Utc)
$script:grtPrevH=50;$script:grtCurH=2

# ---- Manifest. Watch: N=name, P=path, A=GB in the previous check, B=GB in the current check (null = not in that check; an [int64] value is exact bytes), PC/CC = complete there, Ex = exists in current.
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
    # Old and tiny (owner test 2026-11-23): checks 98 h and 74 h before now (24 h apart = "1 day"; the newer one is 74 h = 3.08 days old -> "3 days ago").
    # Owner decision 2026-11-23: an increase under 0.5 MB (524,288 bytes) is not growth. Mixed: Downloads grew by 2 GB (a red row);
    # OneDrive logs +1,363 bytes (54,453,957 -> 54,455,320) is a small change: no row, not counted, listed exactly on the neutral line.
    MixedStale=[pscustomobject]@{Folder=$true;Checks=2;PrevH=98;CurH=74;Watches=@((New-GrW 'Downloads' 'C:\Users\tester\Downloads' 10 12),(New-GrW 'OneDrive diagnostic logs' 'C:\Users\tester\AppData\Local\Microsoft\OneDrive\logs' ([int64]54453957) ([int64]54455320)))
        Expect=[pscustomobject]@{State='Normal';Headline='1 location grew';Detail='';More='';Skipped=0
            Small=('Small changes under {1}, not counted as growth: OneDrive diagnostic logs (+{0:N0} bytes).' -f 1363,$grtHalf)
            Period='Compared the check of PREVT with the check of CURT (1 day apart), 2 locations measured completely in both. The newer check is from 3 days ago. Run Check watched locations for a current comparison.'
            Rows=@(@{Name='Downloads';Path='C:\Users\tester\Downloads';Inc=2;A=10;B=12})}}
    # Only small changes (the owner's case, 3 days old): OneDrive logs +1,363 bytes and Temp +524,287 bytes (1,048,576 -> 1,572,863: one byte
    # under 0.5 MB); Downloads unchanged. Nothing is called growth: neutral headline, no rows, no red; both changes listed exactly, largest first.
    SmallOnly=[pscustomobject]@{Folder=$true;Checks=2;PrevH=98;CurH=74;Watches=@((New-GrW 'Downloads' 'C:\Users\tester\Downloads' 10 10),(New-GrW 'OneDrive diagnostic logs' 'C:\Users\tester\AppData\Local\Microsoft\OneDrive\logs' ([int64]54453957) ([int64]54455320)),(New-GrW 'Temp' 'C:\Users\tester\AppData\Local\Temp' ([int64]1048576) ([int64]1572863)))
        Expect=[pscustomobject]@{State='NoGrowth';Headline=('No location grew by {0} or more' -f $grtHalf);Detail=('None of the 3 comparable locations is larger by {0} or more than at the earlier check.' -f $grtHalf);More='';Skipped=0
            Small=('Small changes under {2}, not counted as growth: Temp (+{0:N0} bytes); OneDrive diagnostic logs (+{1:N0} bytes).' -f 524287,1363,$grtHalf)
            Period='Compared the check of PREVT with the check of CURT (1 day apart), 3 locations measured completely in both. The newer check is from 3 days ago. Run Check watched locations for a current comparison.'
            Rows=@()}}
    # Likely app states. {L}/{R}/{P}/{J} become real disposable folders inside the state folder: Local app data, Roaming, Programs, and a junction to a real folder.
    AttribA=[pscustomobject]@{Folder=$true;Checks=2;Attr=$true;Watches=@((New-GrW 'OneDrive diagnostic logs' '{L}\Microsoft\OneDrive\logs' 1 7),(New-GrW 'VS Code cache' '{R}\Code\Cache' 2 6),(New-GrW 'Shared tool cache' '{P}\Shared\cache' 1 4))
        Expect=[pscustomobject]@{State='Normal';Headline='3 locations grew';Detail='';More='';Skipped=0
            Rows=@(@{Name='OneDrive diagnostic logs';Path='{L}\Microsoft\OneDrive\logs';Inc=6;A=1;B=7;Kind='Attributed';Label='Likely app: Microsoft OneDrive';Evidence="This folder is inside {L}\Microsoft\OneDrive, which App storage lists as Microsoft OneDrive's data location (known application profile). Inferred from the program inventory, not proof.";Open=$true},
                   @{Name='VS Code cache';Path='{R}\Code\Cache';Inc=4;A=2;B=6;Kind='Unknown';Label='Likely app: not named';Evidence='More than one program is associated with this folder in App storage (Code, Visual Studio Code), so no single app is named.';Open=$true},
                   @{Name='Shared tool cache';Path='{P}\Shared\cache';Inc=3;A=1;B=4;Kind='Unknown';Label='Likely app: not named';Evidence='This folder is inside an installation folder registered by Shared Tool. App storage marks such folders as possibly shared, so no app is named.';Open=$true})}}
    AttribB=[pscustomobject]@{Folder=$true;Checks=2;Attr=$true;Watches=@((New-GrW 'Temp' '{L}\Temp' 1 7),(New-GrW 'Thing cache' '{L}\Packages\Vendor.Thing_abc\LocalCache' 2 6),(New-GrW 'Linked data' '{J}\Data' 1 4))
        Expect=[pscustomobject]@{State='Normal';Headline='3 locations grew';Detail='';More='';Skipped=0
            Rows=@(@{Name='Temp';Path='{L}\Temp';Inc=6;A=1;B=7;Kind='Unknown';Label='Likely app: not named';Evidence='No app is associated with this folder in App storage.';Open=$true},
                   @{Name='Thing cache';Path='{L}\Packages\Vendor.Thing_abc\LocalCache';Inc=4;A=2;B=6;Kind='Attributed';Label='Likely app: Store Thing';Evidence="This folder is inside {L}\Packages\Vendor.Thing_abc, which App storage lists as Store Thing's data location (Store package folder). Inferred from the program inventory, not proof.";Open=$true},
                   @{Name='Linked data';Path='{J}\Data';Inc=3;A=1;B=4;Kind='Unknown';Label='Likely app: not named';Evidence='This folder, or one of its parents, is a link (junction or symlink). Links are never followed, so no app is named.';Open=$false})}}
}

function Assert-Growth([bool]$Condition,[string]$Message){if(-not $Condition){throw "FAILED [$($script:grt.Phase)]: $Message"};$script:grt.Checks++;$script:grt.Log.Add("ok [$($script:grt.Phase)] $Message")}
function Get-GrowthTestTime([double]$Hours){return $script:grtNow.AddHours(-$Hours)}
function Format-GrowthTestLocal([datetime]$Utc){return [TimeZoneInfo]::ConvertTimeFromUtc($Utc,[TimeZoneInfo]::Local).ToString('yyyy-MM-dd HH:mm',[Globalization.CultureInfo]::InvariantCulture)}
function Format-GrowthTestSize([double]$GB){if($GB -ge 1){return ('{0:N2} GB' -f $GB)};return ('{0:N1} MB' -f ($GB*1024))}
function Expand-GrowthTokens([string]$Text,$Map){if($null -eq $Map){return $Text};foreach($k in $Map.Keys){$Text=$Text.Replace($k,$Map[$k])};return $Text}
function New-GrowthTestWatch($W,[string]$Side,$Map){
    $gb=$(if($Side -eq 'A'){$W.A}else{$W.B});if($null -eq $gb){return $null};$bytes=$(if($gb -is [int64]){$gb}else{[int64]($gb*$GBg)})
    $complete=$(if($Side -eq 'A'){$W.PC}else{$W.CC});$exists=$(if($Side -eq 'B'){$W.Ex}else{$true})
    return [ordered]@{Id=($W.N.ToLower() -replace '\W','');Name=$W.N;Kind='Folder';Path=(Expand-GrowthTokens $W.P $Map);Bytes=$bytes;Size='x';Files=1;Complete=$complete;Exists=$exists;Errors=0}
}
function Write-GrowthFixture([string]$Dir,$Spec,$Map=$null){
    [void][IO.Directory]::CreateDirectory($Dir)
    $drive=[ordered]@{Capacity=[int64](476*$GBg);Free=[int64](100*$GBg);Used=0}
    $cur=[ordered]@{CheckedAtUtc=(Get-GrowthTestTime $script:grtCurH).ToString('o');Drive=$drive;Watches=@($Spec.Watches|ForEach-Object{New-GrowthTestWatch $_ 'B' $Map}|Where-Object{$_})}
    $prev=$null;if($Spec.Checks -ge 2){$prev=[ordered]@{CheckedAtUtc=(Get-GrowthTestTime $script:grtPrevH).ToString('o');Drive=$drive;Watches=@($Spec.Watches|ForEach-Object{New-GrowthTestWatch $_ 'A' $Map}|Where-Object{$_})}}
    if($Spec.Checks -eq 1){$cur.Watches=@($Spec.Watches|ForEach-Object{New-GrowthTestWatch $_ 'B' $Map}|Where-Object{$_})}
    $doc=[ordered]@{Current=$cur;Previous=$prev;Alerts=@();ActiveKeys=@();History=@()}
    [IO.File]::WriteAllText((Join-Path $Dir 'Quiet-State.json'),(ConvertTo-Json -InputObject $doc -Depth 8),[Text.UTF8Encoding]::new($false))
}
function New-GrowthAttributionFixture([string]$Root){
    # Real disposable app-data folders, one program list and one junction (all inside the self-test folder).
    $m=@{'{L}'="$Root\Local";'{R}'="$Root\Roaming";'{P}'="$Root\Programs";'{J}'="$Root\link";'{U}'="$Root\User"}
    foreach($d in '{L}\Microsoft\OneDrive\logs','{R}\Code\Cache','{U}\.vscode','{L}\Packages\Vendor.Thing_abc\LocalCache','{L}\Temp','{P}\Shared\cache',"$Root\real\Data"){[void][IO.Directory]::CreateDirectory((Expand-GrowthTokens $d $m))}
    [IO.File]::WriteAllText("$Root\real\Data\marker.txt",'target of the junction; never read or changed by the card')
    [void](New-Item -ItemType Junction -Path $m['{J}'] -Target "$Root\real")
    $programs=@([pscustomobject]@{Id='i1';Name='Microsoft OneDrive';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},[pscustomobject]@{Id='i2';Name='Visual Studio Code';Publisher='Microsoft';InstallLocation='';Kind='Desktop'},
        [pscustomobject]@{Id='i3';Name='Code';Publisher='';InstallLocation='';Kind='Desktop'},[pscustomobject]@{Id='i4';Name='Store Thing';Publisher='Vendor';InstallLocation='';Kind='Store';PackageFamilyName='Vendor.Thing_abc'},
        [pscustomobject]@{Id='i5';Name='Shared Tool';Publisher='Vendor';InstallLocation=($m['{P}']+'\Shared');Kind='Desktop'})
    return [pscustomobject]@{Map=$m;Programs=$programs}
}
function Remove-GrowthJunction([string]$Root){$j=Join-Path $Root 'link';try{if([IO.Directory]::Exists($j) -and ([IO.File]::GetAttributes($j) -band [IO.FileAttributes]::ReparsePoint)){[IO.Directory]::Delete($j,$false)}}catch{}}   # the link only, never its target
function Get-GrowthFolderState([string]$Dir){
    # The junction (if any) is skipped by name: its target is inside the same folder and is listed once as a real folder.
    if(-not [IO.Directory]::Exists($Dir)){return '<no folder>'}
    $sha=[Security.Cryptography.SHA256]::Create()
    try{return (@([IO.Directory]::GetFiles($Dir,'*',[IO.SearchOption]::AllDirectories)|Where-Object{$_ -notlike (Join-Path $Dir 'link\*')}|Sort-Object|ForEach-Object{$f=New-Object IO.FileInfo $_;"$($f.FullName.Substring($Dir.Length))|$($f.Length)|$($f.LastWriteTimeUtc.Ticks)|"+[BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($_)))}) -join "`n")}finally{$sha.Dispose()}
}
function Save-GrowthShot([string]$Name){
    (D 'TodayGrowthCard').BringIntoView();$window.Dispatcher.Invoke([Action]{},[Windows.Threading.DispatcherPriority]::ContextIdle);$window.UpdateLayout()
    $bitmap=New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]$window.ActualWidth),([int]$window.ActualHeight),96,96,([Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($window);$encoder=New-Object Windows.Media.Imaging.PngBitmapEncoder;$encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream=[IO.File]::Create((Join-Path $script:grt.Shots ($Name+'.png')));try{$encoder.Save($stream)}finally{$stream.Dispose()}
}

function Test-GrowthState([string]$Name,$Spec){
    $script:grt.Phase=$Name;$e=$Spec.Expect
    $sroot=Join-Path $script:grt.Base $Name;$dir=Join-Path $sroot 'History';$map=$null;$fx=$null;$attr=[bool]($Spec.PSObject.Properties['Attr'] -and $Spec.Attr)
    $savedEnv=@{LOCALAPPDATA=$env:LOCALAPPDATA;APPDATA=$env:APPDATA;USERPROFILE=$env:USERPROFILE};$savedOpen=$script:todayOpenLocation;$savedNotify=$script:todayNotify;$savedH=@($script:grtPrevH,$script:grtCurH)
    try{
        if($Spec.PSObject.Properties['PrevH']){$script:grtPrevH=$Spec.PrevH;$script:grtCurH=$Spec.CurH}
        if($attr){$fx=New-GrowthAttributionFixture $sroot;$map=$fx.Map}
        if($Spec.Folder){Write-GrowthFixture $dir $Spec $map}   # Empty: the History folder does not exist at all
        $before=Get-GrowthFolderState $sroot
        $script:grtOpened=[Collections.Generic.List[string]]::new();$script:grtNotified=[Collections.Generic.List[string]]::new()
        $script:todayOpenLocation={param([string]$Path,[bool]$IsFile) $script:grtOpened.Add($Path)};$script:todayNotify={param($Message,$Title) $script:grtNotified.Add($Message)}
        if($attr){$env:LOCALAPPDATA=$map['{L}'];$env:APPDATA=$map['{R}'];$env:USERPROFILE=$map['{U}'];$script:todayGrowthPrograms=$fx.Programs}else{$script:todayGrowthPrograms=$null}
        $script:todayGrowthAssocCache=$null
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
            $x=$rows[$i-1];$xPath=Expand-GrowthTokens $x.Path $map
            Assert-Growth ($b.Visibility -eq 'Visible' -and (D "TodayGrow${i}Rank").Text -eq "$i") "Row $i is shown with rank $i"
            Assert-Growth ((D "TodayGrow${i}Name").Text -eq $x.Name -and (D "TodayGrow${i}Path").Text -eq $xPath) "Row $i location: $($x.Name), $xPath"
            $wantAmount=if($x.ContainsKey('Amount')){$x.Amount}else{"+$(Format-GrowthTestSize $x.Inc)"}
            Assert-Growth ((D "TodayGrow${i}Amount").Text -eq $wantAmount) "Row $i increase with units: '$((D "TodayGrow${i}Amount").Text)'"
            Assert-Growth ([math]::Round($x.B-$x.A,2) -eq $x.Inc) "Row $i manifest self-check: current minus previous is the increase"
            $wantDetail=if($x.ContainsKey('Detail')){$x.Detail.Replace('PREVT',$prevT).Replace('CURT',$curT)}else{"$(Format-GrowthTestSize $x.A) at $prevT, $(Format-GrowthTestSize $x.B) at $curT"}
            Assert-Growth ((D "TodayGrow${i}Detail").Text -eq $wantDetail) "Row $i shows both sizes and both measurement times: '$((D "TodayGrow${i}Detail").Text)'"
            # Likely app: separate box, never mixed into the measured texts above.
            $box=D "TodayGrow${i}AttrBox";$open=D "TodayGrow${i}Open"
            if($attr){
                $label=D "TodayGrow${i}Attr";$ev=D "TodayGrow${i}Evidence";$wantEv=Expand-GrowthTokens $x.Evidence $map
                Assert-Growth ($box.Visibility -eq 'Visible' -and $label.Text -eq $x.Label) "Row $i label: '$($label.Text)'"
                Assert-Growth ($ev.Text -eq $wantEv) "Row $i evidence: '$($ev.Text)'"
                Assert-Growth ($script:todayGrowthAttr[$i-1].Status -eq $x.Kind) "Row $i is $($x.Kind) (actual $($script:todayGrowthAttr[$i-1].Status))"
                Assert-Growth ($label.Text -notmatch 'GB|MB' -and (D "TodayGrow${i}Detail").Text -notmatch 'Likely' -and (D "TodayGrow${i}Amount").Text -notmatch 'Likely' -and (D "TodayGrow${i}Name").Text -notmatch 'Likely') "Row ${i}: the inference is in its own box and not part of the measured name, path, increase or sizes"
                if($x.Kind -eq 'Unknown'){Assert-Growth ($label.FontWeight -ne [Windows.FontWeights]::SemiBold -and $label.Text -eq 'Likely app: not named') "Row ${i}: an unattributed row names no app"}
            }else{
                Assert-Growth ($box.Visibility -eq 'Collapsed' -and (D "TodayGrow${i}Attr").Text -eq '') "Row ${i}: no program inventory, so no Likely app label"
            }
            # Open folder opens exactly the folder shown, and is not offered for a missing folder or a link.
            $wantOpen=if($attr){[bool]$x.Open}else{$false}
            Assert-Growth ($open.IsEnabled -eq $wantOpen) "Row $i Open folder is $(if($wantOpen){'enabled'}else{'not available'})"
            $script:grtOpened.Clear();$script:grtNotified.Clear();$open.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)))
            if($wantOpen){Assert-Growth ($script:grtOpened.Count -eq 1 -and $script:grtOpened[0] -eq $xPath -and $script:grtOpened[0] -eq (D "TodayGrow${i}Path").Text) "Row $i Open folder opened exactly the shown folder: $($script:grtOpened[0])"}
            else{Assert-Growth ($script:grtOpened.Count -eq 0 -and $script:grtNotified.Count -eq 1) "Row $i Open folder opened nothing (a missing folder or a link is never opened); the user was told"}
        }
        if($e.PSObject.Properties['Period']){Assert-Growth ((D 'TodayGrowthPeriod').Text -eq $e.Period.Replace('PREVT',$prevT).Replace('CURT',$curT)) "Period line gives the age of the newer check and the next step: '$((D 'TodayGrowthPeriod').Text)'"}
        elseif($rows.Count){Assert-Growth ((D 'TodayGrowthPeriod').Text -match "^Compared the check of $([regex]::Escape($prevT)) with the check of $([regex]::Escape($curT)) \(2 days apart\), \d+ locations? measured completely in both\.$") "Period line names both checks: '$((D 'TodayGrowthPeriod').Text)'"}
        elseif($e.State -eq 'NoGrowth'){Assert-Growth ((D 'TodayGrowthPeriod').Text -like "Compared the check of $prevT with the check of $curT (2 days apart), 2 locations measured completely in both.") "Period line: '$((D 'TodayGrowthPeriod').Text)'"}
        else{Assert-Growth ((D 'TodayGrowthPeriod').Visibility -eq 'Collapsed') 'No period line when there is no pair of checks'}
        $more=D 'TodayGrowthMore';if($e.More){Assert-Growth ($more.Visibility -eq 'Visible' -and $more.Text -eq $e.More) "More line: '$($more.Text)'"}else{Assert-Growth ($more.Visibility -eq 'Collapsed') 'No more line'}
        # Small changes under 0.5 MB (owner decision 2026-11-23): their own neutral line, never red; growth wording (red headline) only for real growers.
        $sm=D 'TodayGrowthSmall';$wantSmall=if($e.PSObject.Properties['Small']){$e.Small}else{''}
        if($wantSmall){Assert-Growth ($sm.Visibility -eq 'Visible' -and $sm.Text -eq $wantSmall -and $sm.Text -notmatch 'grew' -and $sm.Foreground.ToString() -eq '#FF33445C') "Small-change line, neutral colour: '$($sm.Text)'"}else{Assert-Growth ($sm.Visibility -eq 'Collapsed') 'No small-change line'}
        $hc=(D 'TodayGrowthHeadline').Foreground.ToString();$wantHc=if($rows.Count){'#FFB42318'}else{'#FF172033'}
        Assert-Growth ($hc -eq $wantHc) "Headline colour is $(if($rows.Count){'red (growth)'}else{'neutral'}) (actual $hc)"
        $sk=D 'TodayGrowthSkipped'
        if($e.Skipped){Assert-Growth ($sk.Visibility -eq 'Visible' -and $sk.Text -like "$($e.Skipped) locations were not compared (*).") "Skipped count shown: '$($sk.Text)'"}else{Assert-Growth ($sk.Visibility -eq 'Collapsed') 'No skipped line'}
        Assert-Growth ((D 'TodayGrowthNote').Text -like '*not proof*' -and (D 'TodayGrowthNote').Text -notlike '*application*') 'The measured-growth note says growth is not proof and names no application'
        $an=D 'TodayGrowthAttrNote'
        if(-not $rows.Count){Assert-Growth ($an.Visibility -eq 'Collapsed' -and $an.Text -eq '') 'No growing rows (or no comparable checks): no attribution text at all'}
        elseif($attr){Assert-Growth ($an.Visibility -eq 'Visible' -and $an.Text -like 'Likely app labels are inferred from*taken from the program list.*not measured and not proof of cause*exactly one program*') "Attribution note labels the inference: '$($an.Text)'"}
        else{Assert-Growth ($an.Visibility -eq 'Visible' -and $an.Text -eq 'No application is named: no program inventory is available yet. Run the program inventory on the Programs page, then return here.') "No inventory: the card says no application is named: '$($an.Text)'"}
        Assert-Growth (-not ((@((D 'TodayGrowthCard').Child.Children|ForEach-Object{if($_ -is [Windows.Controls.TextBlock]){$_.Text}})) -join ' ' -match 'caused|culprit')) 'The card makes no claim about what caused growth'
        # The other Today cards are not affected by this card.
        Assert-Growth ((D 'TodayResultsPanel').Visibility -eq 'Collapsed' -and (D 'TodayScanDrive').IsEnabled -and (D 'TodayTrendCard').Visibility -eq 'Visible' -and (D 'TodayTrendHeadline').Text) 'Scan C: drive, its results card and the free-space trend are unchanged'
        Save-GrowthShot ("Today-Growth-$Name")
        $after=Get-GrowthFolderState $sroot
        Assert-Growth ($before -eq $after) "History and fixture files unchanged (SHA-256, length, last-write time; nothing added or removed)$(if(-not $Spec.Folder){': the missing folder was not created'})"
        if($attr){Assert-Growth ((Get-Content -LiteralPath "$sroot\real\Data\marker.txt" -Raw) -eq 'target of the junction; never read or changed by the card') 'The junction target is untouched'}
    }finally{
        $script:grtPrevH=$savedH[0];$script:grtCurH=$savedH[1];$env:LOCALAPPDATA=$savedEnv.LOCALAPPDATA;$env:APPDATA=$savedEnv.APPDATA;$env:USERPROFILE=$savedEnv.USERPROFILE;$script:todayOpenLocation=$savedOpen;$script:todayNotify=$savedNotify;$script:todayGrowthPrograms=$null;$script:todayGrowthAssocCache=$null
        Remove-GrowthJunction $sroot
    }
}

function Test-GrowthOpenAfterLock {
    # Bug #31: Set-ScanningState $false re-enabled every companion control, including Open folder buttons that are not available
    # (missing folder or link). Row 1 is a real disposable folder, row 2 a folder that does not exist. While an operation holds the
    # lock both are disabled; after it is released row 1 is enabled again and row 2 stays not available, with its tooltip.
    $script:grt.Phase='OpenAfterLock'
    $sroot=Join-Path $script:grt.Base 'OpenAfterLock';$real=Join-Path $sroot 'Real\Downloads';$missing=Join-Path $sroot 'Missing\Logs';[void][IO.Directory]::CreateDirectory($real)
    Write-GrowthFixture (Join-Path $sroot 'History') ([pscustomobject]@{Checks=2;Watches=@((New-GrW 'Real folder' '{E}' 1 3),(New-GrW 'Missing folder' '{M}' 1 2))}) @{'{E}'=$real;'{M}'=$missing}
    $before=Get-GrowthFolderState $sroot;$na='Not available: the folder was not found or is a link (links are not followed).'
    $script:todayGrowthPrograms=$null;$script:todayGrowthAssocCache=$null;$script:todayGrowthHistory=Join-Path $sroot 'History';$script:todayTrendHistory=$script:todayGrowthHistory
    (C 'NavToday').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)));$window.UpdateLayout()
    Assert-Growth ((D 'TodayGrow1Path').Text -eq $real -and (D 'TodayGrow2Path').Text -eq $missing -and -not [IO.Directory]::Exists($missing)) 'Row 1 is the real folder, row 2 the missing folder'
    Assert-Growth ((D 'TodayGrow1Open').IsEnabled -and -not (D 'TodayGrow2Open').IsEnabled -and (D 'TodayGrow2Open').ToolTip -eq $na) 'Before any operation: row 1 Open folder enabled, row 2 not available'
    Set-ScanningState $true
    Assert-Growth (-not (D 'TodayGrow1Open').IsEnabled -and -not (D 'TodayGrow2Open').IsEnabled) 'While an operation holds the lock both Open folder buttons are disabled'
    Set-ScanningState $false;$window.UpdateLayout()
    Assert-Growth ((D 'TodayGrow1Open').IsEnabled -and (D 'TodayGrow1Open').ToolTip -eq "Open $real in File Explorer") 'After the lock is released the real folder''s Open folder is enabled again'
    Assert-Growth (-not (D 'TodayGrow2Open').IsEnabled -and (D 'TodayGrow2Open').ToolTip -eq $na) "After the lock is released the missing folder's Open folder stays not available, with its tooltip (IsEnabled $((D 'TodayGrow2Open').IsEnabled))"
    Save-GrowthShot 'Today-Growth-OpenAfterLock'
    Assert-Growth ($before -eq (Get-GrowthFolderState $sroot) -and -not [IO.Directory]::Exists($missing)) 'History and fixture files unchanged; the missing folder was not created'
}

$script:growthSelfTestStart={
    $outcome='FAIL';$detail=''
    try{
        $script:grt.Phase='Start'
        Assert-Growth ($mainTabs.SelectedIndex -eq 7) 'The app opens on Today'
        Assert-Growth ($script:todayGrowthHistory -eq $script:DataPaths.History) 'By default the card reads the data folder History (where checks save their state)'
        foreach($name in $script:grtStates.Keys){Test-GrowthState $name $script:grtStates[$name]}
        Test-GrowthOpenAfterLock
        # A card that cannot be computed must only affect itself.
        $script:grt.Phase='Fault';$script:todayGrowthHistory=''
        (C 'NavToday').RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent)));$window.UpdateLayout()
        Assert-Growth ((D 'TodayGrowthHeadline').Text -eq 'Growing locations could not be shown' -and (D 'TodayGrowthRows').Visibility -eq 'Collapsed' -and (D 'TodayGrowthNote').Text -eq '' -and (D 'TodayGrowthAttrNote').Visibility -eq 'Collapsed' -and $mainTabs.SelectedIndex -eq 7 -and (D 'TodayFree').Text -and (D 'TodayTrendHeadline').Text) 'A failure shows a plain message on this card only; the rest of Today (including the trend) still loads'
        Save-GrowthShot 'Today-Growth-Fault'
        $outcome='PASS'
    }catch{$detail=$_.Exception.Message+"`r`n"+$_.ScriptStackTrace;try{Write-UiError $detail;Save-GrowthShot ('Failure-'+$script:grt.Phase)}catch{}}
    [IO.File]::WriteAllText((Join-Path $script:grt.Base 'SelfTest-Result.txt'),"$outcome`r`nChecks: $($script:grt.Checks)`r`n$detail`r`n`r`n"+($script:grt.Log -join "`r`n"))
    Write-Host "$outcome - $($script:grt.Checks) checks. Evidence: $($script:grt.Base)"
    $window.Tag=$outcome;$window.Close()
}
$window.Add_Loaded({[void]$window.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle,[Action]{& $script:growthSelfTestStart})})
