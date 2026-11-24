#requires -Version 5.1
# Today results model (Modules\ScanResults.psm1). Expected values are written out by hand from each case's input rows;
# none is computed with the code under test. The last section uses a disposable folder to confirm that a cleanup root
# reached through a junction is not eligible (Modules\CleanupPolicy.psm1), so it can never reach the Today list.
param([string]$TestDirectory=(Join-Path $env:TEMP ('cdsa-scanresults-'+[guid]::NewGuid().ToString('N'))))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Modules\ScanResults.psm1') -Force
$script:passed=0
function Assert([bool]$Condition,[string]$Message){if(-not $Condition){throw "FAILED: $Message"};$script:passed++;Write-Host "ok - $Message"}
function Row([string]$Path,$Bytes,[string]$Eligible='No',[string]$Source='Recursive largest folder'){[pscustomobject]@{Path=$Path;Bytes=$Bytes;CleanupEligible=$Eligible;Source=$Source;Category='Large folder';Safety=$(if($Eligible -eq 'Yes'){'Safe to clean'}else{'Review first'})}}
$MB=1048576

# 1. Ranking, overlap labels, drive root, readable names.
$rows=@(
    (Row 'C:\' (500*$MB) 'No' 'Exhaustive C: folder tree'),
    (Row 'C:\Users' (300*$MB) 'No' 'C: top-level area'),
    (Row 'C:\Users\Ann\AppData\Local' (200*$MB) 'No' 'Local AppData'),
    (Row 'C:\Windows' (250*$MB) 'No' 'C: top-level area'),
    (Row 'C:\$Recycle.Bin' (120*$MB) 'No' 'C: top-level area'),
    (Row 'C:\Users\Ann\AppData\Local\Temp' (90*$MB) 'Yes' 'User temporary files'),
    (Row 'C:\Program Files' (100*$MB) 'No' 'C: top-level area')
)
$s=Get-ScanResultsSummary -Rows $rows -TopCount 5
$top=@($s.TopSpace)
Assert ($top.Count -eq 5) 'Top list holds exactly TopCount rows'
Assert ((@($top|ForEach-Object Path) -join '|') -eq 'C:\Users|C:\Windows|C:\Users\Ann\AppData\Local|C:\$Recycle.Bin|C:\Program Files') 'Largest first; the drive root itself is not an answer'
Assert ((@($top|ForEach-Object Rank) -join ',') -eq '1,2,3,4,5') 'Ranks are 1..5'
Assert ($top[2].InsideNote -eq 'Part of Users above - not extra space' -and -not $top[0].InsideNote -and -not $top[1].InsideNote) 'A row inside a listed row says so; others do not'
Assert ((Get-ScanResultName (Row 'C:\Users\Ann\AppData\Roaming\Code\Cache' 1)) -eq 'Code / Cache' -and (Get-ScanResultName (Row 'C:\Data' 1)) -eq 'Data') 'Generic folder names are shown with their parent (not for top-level folders)'
Assert ($top[0].Name -eq 'Users' -and $top[2].Name -eq 'Local AppData' -and $top[3].Name -eq 'Recycle Bin') 'Readable names: folder name for generic sources, the scan label for named areas, Recycle Bin'
# Expected strings use the machine's number format, like the reports (a comma decimal separator on de-DE).
Assert ($top[0].Size -eq ('{0:N1} MB' -f 300) -and (Format-ScanResultSize (3*1GB)) -eq ('{0:N2} GB' -f 3) -and (Format-ScanResultSize 2048) -eq ('{0:N0} KB' -f 2)) 'Sizes use the report format (300.0 MB, 3.00 GB, 2 KB)'

# 2. Cleanup estimate: nested eligible locations are counted once; look-alike siblings are not nested.
$rows=@(
    (Row 'C:\X\Temp' (10*$MB) 'Yes'),(Row 'C:\X\Temp\sub' (4*$MB) 'Yes'),(Row 'c:\x\temp\' (10*$MB) 'Yes'),
    (Row 'C:\X\Temp2' (3*$MB) 'Yes'),(Row 'C:/X/Cache' (2*$MB) 'Yes'),(Row 'C:\X\NotEligible' (50*$MB) 'No')
)
$s=Get-ScanResultsSummary -Rows $rows -CleanupCount 2
Assert ($s.CleanupEstimateBytes -eq 15*$MB) 'Estimate = Temp 10 + Temp2 3 + Cache 2 MB; the nested Temp\sub and the duplicate are not added'
Assert ($s.CleanupLocationCount -eq 3 -and $s.NestedCleanupCount -eq 1) '3 outer locations, 1 nested location'
Assert ((@($s.CleanupOptions|ForEach-Object Path) -join '|') -eq 'C:\X\Temp|C:\X\Temp2') 'Options are ranked and limited to CleanupCount; the nested one is not listed'
Assert ($s.CleanupHiddenCount -eq 1) 'One more location exists beyond the shown options'
Assert ($s.CleanupEstimateText -eq ('Up to {0:N1} MB in 3 locations' -f 15)) "Estimate label: '$($s.CleanupEstimateText)'"
Assert (@($s.CleanupOptions|Where-Object{$_.Path -like '*NotEligible*'}).Count -eq 0) 'A row the policy marked not eligible is never offered, whatever its size'
Assert ((Test-ScanResultInside 'C:\X\Temp2' 'C:\X\Temp') -eq $false -and (Test-ScanResultInside 'C:\X\Temp\a' 'C:\X\Temp\') -and (Test-ScanResultInside 'C:\X\Temp\a' 'C:\') -and -not (Test-ScanResultInside 'C:\X' 'C:\X')) 'Containment is by whole folder names'

# 3. Rows the policy marked eligible but without a readable size are not estimated or ranked.
$rows=@((Row 'C:\A' 'n/a' 'Yes'),(Row 'C:\B' '' 'Yes'),(Row 'C:\C' (-5) 'Yes'),(Row 'C:\D' (1*$MB) 'Yes'),[pscustomobject]@{Path='C:\E';CleanupEligible='Yes'},$null,[pscustomobject]@{Bytes=5})
$s=Get-ScanResultsSummary -Rows $rows
Assert ($s.CleanupEstimateBytes -eq 1*$MB -and @($s.CleanupOptions).Count -eq 1 -and @($s.TopSpace).Count -eq 1) 'Unreadable, negative or missing sizes and malformed rows are ignored'

# 4. Empty scan, partial coverage, ties keep the scan's order.
$s=Get-ScanResultsSummary -Rows @() -AccessIssues 0
Assert (@($s.TopSpace).Count -eq 0 -and @($s.CleanupOptions).Count -eq 0 -and $s.CleanupEstimateBytes -eq 0 -and $s.CleanupEstimateText -eq 'Nothing to clean safely' -and -not $s.Partial -and $s.CoverageState -eq 'Full' -and $s.CoverageHeadline -eq 'Scan complete. No unreadable folders were recorded in the scanned areas.' -and $s.CoverageDetail -eq '') 'An empty scan has empty lists, no estimate and no coverage overclaim'
$s=Get-ScanResultsSummary -Rows @((Row 'C:\A' (2*$MB)),(Row 'C:\B' (2*$MB)),(Row 'C:\C' (2*$MB))) -AccessIssues 3
Assert ((@($s.TopSpace|ForEach-Object Path) -join '|') -eq 'C:\A|C:\B|C:\C') 'Equal sizes keep the order of the scan report'
Assert ($s.Partial -and $s.CoverageState -eq 'Limited' -and $s.CoverageHeadline -eq "Scan complete. Some folders couldn't be read. Results reflect the locations scanned.") 'Access issues give the calm limited-coverage headline'
Assert ($s.CoverageDetail -eq '3 folders could not be read (access denied or in use), so real sizes may be larger than shown.' -and $s.CoverageText -like "Scan complete. Some folders couldn't be read.*3 folders could not be read*") 'The skipped-folder count stays in the details'
# Review finding: an equal-size child listed before its parent (PS 5.1 Sort-Object is not stable) must not hide the overlap.
$s=Get-ScanResultsSummary -Rows @((Row 'C:\$Recycle.Bin\S-1-5-21-1' 5000000),(Row 'C:\$Recycle.Bin' 5000000 'No' 'C: top-level area'),(Row 'C:\Big' 4000000))
Assert ((@($s.TopSpace|ForEach-Object Path) -join '|') -eq 'C:\$Recycle.Bin|C:\$Recycle.Bin\S-1-5-21-1|C:\Big') 'With equal sizes the parent is ranked before its child'
Assert (-not $s.TopSpace[0].InsideNote -and $s.TopSpace[1].InsideNote -eq 'Part of Recycle Bin above - not extra space') 'The equal-size child is labelled as part of its parent'
$s=Get-ScanResultsSummary -Rows @((Row 'C:\X\Temp\sub' (4*$MB) 'Yes'),(Row 'C:\X\Temp' (4*$MB) 'Yes'))
Assert ($s.CleanupEstimateBytes -eq 4*$MB -and @($s.CleanupOptions).Count -eq 1 -and $s.CleanupOptions[0].Path -eq 'C:\X\Temp') 'An equal-size nested eligible child listed first is still counted once, under its parent'
$s=Get-ScanResultsSummary -Rows @((Row 'C:\A' (2*$MB))) -AccessIssues 1
Assert ($s.CoverageDetail -like '1 folder could not be read*') 'Singular wording for one folder'

# 5. Display paths keep the folder name visible; the full path is unchanged on the row.
$long='C:\Users\SomeoneWithALongName\AppData\Local\Packages\Microsoft.Something.Very.Long_8wekyb3d8bbwe\LocalCache'
$d=Get-ScanResultDisplayPath $long
Assert ($d -eq ('C:\'+[char]0x2026+'\Microsoft.Something.Very.Long_8wekyb3d8bbwe\LocalCache')) "Long paths keep drive and last two folders ('$d')"
Assert ((Get-ScanResultDisplayPath 'C:\Short\Path') -eq 'C:\Short\Path') 'Short paths are unchanged'
$s=Get-ScanResultsSummary -Rows @((Row $long (9*$MB) 'Yes'))
Assert ($s.TopSpace[0].Path -ceq $long -and $s.CleanupOptions[0].Path -ceq $long) 'Actions keep the exact original path'

# 6. A cleanup root reached through a junction is not eligible (policy), so Today can never offer it.
$oldLocal=$env:LOCALAPPDATA;$oldRoaming=$env:APPDATA
try{
    [void][IO.Directory]::CreateDirectory($TestDirectory)
    $real=Join-Path $TestDirectory 'RealLocal';$elsewhere=Join-Path $TestDirectory 'Elsewhere';[void][IO.Directory]::CreateDirectory((Join-Path $real 'CrashDumps'));[void][IO.Directory]::CreateDirectory($elsewhere)
    $null=& cmd.exe /c mklink /J "$(Join-Path $real 'Temp')" "$elsewhere" 2>&1
    $env:LOCALAPPDATA=$real;$env:APPDATA=Join-Path $TestDirectory 'Roaming'
    Import-Module (Join-Path $root 'Modules\CleanupPolicy.psm1') -Force
    if([IO.Directory]::Exists((Join-Path $real 'Temp'))){Assert (-not (Test-ApprovedCleanupRoot (Join-Path $real 'Temp'))) 'An approved root that is a junction is not eligible'}else{Write-Host 'KNOWN DEVIATION: expected a junction fixture vs actual none (mklink failed); junction case not covered'}
    Assert (Test-ApprovedCleanupRoot (Join-Path $real 'CrashDumps')) 'A real approved root in the fixture is eligible'
    Assert (-not (Test-ApprovedCleanupRoot (Join-Path $real 'CrashDumps\sub'))) 'A folder inside an approved root is not itself an approved root'
}finally{$env:LOCALAPPDATA=$oldLocal;$env:APPDATA=$oldRoaming;if(Test-Path -LiteralPath $TestDirectory){cmd.exe /c rmdir /s /q "$TestDirectory" 2>$null|Out-Null}}

# 7. Largest inside (scan-to-action increment 1). Expected suggestions are written out by hand from each case's rows:
#    drill into the largest row inside, while it still holds at least 25% of the listed row; equal sizes go by path order.
$rows=@(
    (Row 'C:\Users' (400*$MB) 'No' 'C: top-level area'),
    (Row 'C:\Users\Ann' (380*$MB)),
    (Row 'C:\Users\Ann\AppData' (300*$MB)),
    (Row 'C:\Users\Ann\AppData\Local' (260*$MB) 'No' 'Local AppData'),
    (Row 'C:\Users\Ann\AppData\Local\Docker' (150*$MB)),
    (Row 'C:\Users\Ann\AppData\Local\Docker\wsl' (90*$MB)),
    (Row 'C:\Users\Ann\AppData\Local\Temp' (60*$MB) 'Yes' 'User temporary files'),
    (Row 'C:\Users\Ann\Videos' (70*$MB)),
    (Row 'C:\Windows' (100*$MB) 'No' 'C: top-level area'),
    (Row 'C:\Windows\Logs' (20*$MB))
)
$s=Get-ScanResultsSummary -Rows $rows -TopCount 6
$u=@($s.TopSpace|Where-Object{$_.Path -eq 'C:\Users'})[0]
# Users 400: 25% = 100 MB. Ann 380 -> AppData 300 -> Local 260 -> Docker 150 -> wsl 90 is below 100, so stop at Docker.
Assert ($u.Inside -and $u.Inside.Path -eq 'C:\Users\Ann\AppData\Local\Docker' -and $u.Inside.Bytes -eq 150*$MB) "A broad parent leads to the most specific large descendant (actual '$(if($u.Inside){$u.Inside.Path})')"
Assert ($u.Inside.SharePercent -eq 38 -and $u.Inside.Text -eq ('Docker, {0:N1} MB (38% of Users)' -f 150)) "The suggestion names the location, its size and its share of the listed row ('$($u.Inside.Text)')"
Assert ($u.Inside.Row -and [object]::ReferenceEquals($u.Inside.Row,$rows[4])) 'The suggestion is the scan row itself (navigation uses its exact path)'
# Windows 100: 25% = 25 MB; Logs 20 is below, so no suggestion.
$w=@($s.TopSpace|Where-Object{$_.Path -eq 'C:\Windows'})[0]
Assert ($null -eq $w.Inside) 'No suggestion when no descendant reaches the threshold'
# Ann 380 (25% = 95): AppData 300 -> Local 260 -> Docker 150 -> wsl 90 < 95, stop at Docker.
$a=@($s.TopSpace|Where-Object{$_.Path -eq 'C:\Users\Ann'})[0]
Assert ($a.Inside.Path -eq 'C:\Users\Ann\AppData\Local\Docker') 'A listed row inside another gets its own suggestion'
$d=@($s.TopSpace|Where-Object{$_.Path -eq 'C:\Users\Ann\AppData\Local\Docker'})
if($d.Count){Assert ($d[0].Inside.Path -eq 'C:\Users\Ann\AppData\Local\Docker\wsl') 'Docker 150 (25% = 37.5) leads to wsl 90'}
# Eligibility relations, from the rows' own policy verdicts.
Assert ($u.EligibilityState -eq 'Contains' -and $u.EligibilityText -eq ('Not eligible itself. Contains 1 location eligible for Safe Cleanup (up to {0:N1} MB).' -f 60)) "A broad folder says how much eligible cleanup it contains ('$($u.EligibilityText)')"
Assert ($w.EligibilityState -eq 'No' -and $w.EligibilityText -like 'Not eligible for Safe Cleanup*') 'A folder with no eligible location says it is not eligible'
Assert ($u.Inside.EligibilityState -eq 'No') 'Docker (not an approved root) is not shown as eligible'
Assert (-not (Test-ScanResultInside 'C:\Users\Ann\AppData\Local\Docker' 'C:\Users\Ann\AppData\Local\Temp')) 'Docker is not inside Temp'

# Ties: equal-size siblings go by path order; an equal-size child continues the drill.
$rows=@((Row 'C:\P' (100*$MB)),(Row 'C:\P\Zeta' (40*$MB)),(Row 'C:\P\Alpha' (40*$MB)),(Row 'C:\P\Alpha\Inner' (40*$MB)),(Row 'C:\P\Zeta\Deep' (39*$MB)))
$s=Get-ScanResultsSummary -Rows $rows -TopCount 1
Assert ($s.TopSpace[0].Inside.Path -eq 'C:\P\Alpha\Inner') "Tie: Alpha before Zeta by path order, then Alpha's equal-size child (actual '$($s.TopSpace[0].Inside.Path)')"
$rows=@((Row 'C:\Q' (10*$MB)),(Row 'C:\Q\b' (5*$MB)),(Row 'c:\q\A' (5*$MB)))
$s=Get-ScanResultsSummary -Rows $rows -TopCount 1
Assert ($s.TopSpace[0].Inside.Path -ceq 'c:\q\A') 'Tie order ignores letter case and keeps the row''s exact path'
# Exactly at the threshold counts; just below does not. A "descendant" larger than its folder is never suggested.
$s=Get-ScanResultsSummary -Rows @((Row 'C:\R' (100*$MB)),(Row 'C:\R\x' (25*$MB))) -TopCount 1
Assert ($s.TopSpace[0].Inside.Path -eq 'C:\R\x') 'A descendant holding exactly 25% is suggested'
$s=Get-ScanResultsSummary -Rows @((Row 'C:\R' (100*$MB)),(Row 'C:\R\x' (25*$MB-1))) -TopCount 1
Assert ($null -eq $s.TopSpace[0].Inside) 'A descendant just below 25% is not suggested'
$s=Get-ScanResultsSummary -Rows @((Row 'C:\R' (100*$MB)),(Row 'C:\R\big' (150*$MB)),(Row 'C:\R2' (90*$MB))) -TopCount 3
Assert ($null -eq @($s.TopSpace|Where-Object{$_.Path -eq 'C:\R'})[0].Inside) 'A row larger than its parent (another measurement) is never suggested'
Assert ($null -eq @($s.TopSpace|Where-Object{$_.Path -eq 'C:\R2'})[0].Inside) 'A look-alike sibling (C:\R2 vs C:\R\...) is not inside'
$s=Get-ScanResultsSummary -Rows @((Row 'C:\S' (100*$MB)),(Row 'C:\S\n' 'n/a'),(Row 'C:\S\m' (-1)))
Assert ($null -eq $s.TopSpace[0].Inside) 'Rows without a readable size are never suggested'
# Review finding (follow-up): a row larger than ANY enclosing row between it and the listed row is never suggested.
# Users 110 MB (25% = 27.5): Foobar 30 qualifies; Foobar\Big 100 is larger than Foobar (another measurement), so the
# drill stops at Foobar (27% of Users) and never offers Big (91%).
$s=Get-ScanResultsSummary -Rows @((Row 'C:\Users' (110*$MB)),(Row 'C:\Users\Foobar' (30*$MB)),(Row 'C:\Users\Foobar\Big' (100*$MB))) -TopCount 3
$u=@($s.TopSpace|Where-Object{$_.Path -eq 'C:\Users'})[0]
Assert ($u.Inside -and $u.Inside.Path -eq 'C:\Users\Foobar' -and $u.Inside.SharePercent -eq 27) "A row larger than an enclosing row (Foobar\Big 100 inside Foobar 30) is never suggested; Users leads to Foobar (actual '$(if($u.Inside){$u.Inside.Path})')"
# Users 400 (25% = 100): Weird 500 is larger than Users (never suggested), but Weird\Real 200 fits under both, so it is.
$s=Get-ScanResultsSummary -Rows @((Row 'C:\Users' (400*$MB)),(Row 'C:\Users\Weird' (500*$MB)),(Row 'C:\Users\Weird\Real' (200*$MB)),(Row 'C:\Users\Ann' (150*$MB))) -TopCount 4
$u=@($s.TopSpace|Where-Object{$_.Path -eq 'C:\Users'})[0]
Assert ($u.Inside.Path -eq 'C:\Users\Weird\Real') "A fitting row inside an oversized row is still found (Real 200 before Ann 150; actual '$($u.Inside.Path)')"
# An unmeasured row in between is transparent: Users 100 -> X (n/a) -> X\Y 60 leads to X\Y.
$s=Get-ScanResultsSummary -Rows @((Row 'C:\Users' (100*$MB)),(Row 'C:\Users\X' 'n/a'),(Row 'C:\Users\X\Y' (60*$MB))) -TopCount 1
Assert ($s.TopSpace[0].Inside.Path -eq 'C:\Users\X\Y') 'A row below an unmeasured row is still found'

# An eligible location stays eligible, is identified in the eligible list, and is named as eligible where it is suggested.
$rows=@((Row 'C:\Users\Bo\AppData\Local' (100*$MB) 'No' 'Local AppData'),(Row 'C:\Users\Bo\AppData\Local\Temp' (70*$MB) 'Yes' 'User temporary files'),(Row 'C:\Users\Bo\AppData\Local\Temp\x' (50*$MB)),(Row 'C:\Users\Bo\AppData\Local\CrashDumps' (5*$MB) 'Yes' 'Crash dumps'))
$s=Get-ScanResultsSummary -Rows $rows -TopCount 2
$l=$s.TopSpace[0];$t=$s.TopSpace[1]
Assert ($l.Inside.Path -eq 'C:\Users\Bo\AppData\Local\Temp\x') 'Local 100 -> Temp 70 -> Temp\x 50 (both at least 25 MB)'
Assert ($l.Inside.EligibilityState -eq 'PartOf' -and $l.Inside.EligibilityText -eq 'Part of User temporary files, which is eligible for Safe Cleanup.') "A suggestion inside an eligible location says so ('$($l.Inside.EligibilityText)')"
Assert ($t.Path -eq 'C:\Users\Bo\AppData\Local\Temp' -and $t.Eligible -and $t.EligibilityState -eq 'Eligible' -and $t.EligibilityText -eq 'Eligible for Safe Cleanup: listed under Eligible for Safe Cleanup.') 'An eligible top row stays eligible and points to the eligible list'
Assert ((@($s.CleanupOptions|ForEach-Object Path) -join '|') -eq 'C:\Users\Bo\AppData\Local\Temp|C:\Users\Bo\AppData\Local\CrashDumps' -and @($s.CleanupOptions|Where-Object{$_.EligibilityText -ne 'Eligible for Safe Cleanup'}).Count -eq 0) 'The eligible list identifies both eligible locations'
Assert ($s.CleanupEstimateBytes -eq 75*$MB) 'The cleanup estimate is unchanged by the suggestions (70 + 5 MB)'
$s=Get-ScanResultsSummary -Rows @((Row 'C:\E' (100*$MB)),(Row 'C:\E\Temp' (60*$MB) 'Yes')) -TopCount 1 -CleanupCount 0
Assert ($s.TopSpace[0].Inside.EligibilityState -eq 'Eligible' -and $s.TopSpace[0].Inside.EligibilityText -eq 'Eligible for Safe Cleanup: shown on the Safe Cleanup page.') 'An eligible suggestion beyond the shown options points to the Safe Cleanup page'
# The suggestion never changes the lists themselves (same as before increment 1).
$s1=Get-ScanResultsSummary -Rows $rows -TopCount 2;$s2=Get-ScanResultsSummary -Rows $rows -TopCount 2 -InsideShare 2
Assert ((@($s1.TopSpace|ForEach-Object Path) -join '|') -eq (@($s2.TopSpace|ForEach-Object Path) -join '|') -and $null -eq $s2.TopSpace[0].Inside) 'Suggestions do not change ranking (an impossible threshold only removes them)'

# 7b. Timing guard (review finding: the first version slowed down on large scans). Two fixtures of 5,000 synthetic rows,
#     all sizes consistent. The summary with "Largest inside" must stay within a generous bound of the same summary
#     without a top list (no suggestions). Both timings are printed for each fixture.
function Assert-InsideTiming([object[]]$Rows,[string]$Label){
    Assert ($Rows.Count -eq 5000) "$Label fixture has 5,000 rows"
    $baseline=Measure-Command{$null=Get-ScanResultsSummary -Rows $Rows -TopCount 0}
    $with=Measure-Command{$script:timed=Get-ScanResultsSummary -Rows $Rows}
    Write-Host ("timing ($Label): 5,000 rows, no top list {0:N2} s; with top list and Largest inside {1:N2} s" -f $baseline.TotalSeconds,$with.TotalSeconds)
    Assert ($with.TotalSeconds -le [math]::Max(3*$baseline.TotalSeconds,$baseline.TotalSeconds+2)) ("$Label`: Largest inside adds at most a bounded cost ({0:N2} s vs {1:N2} s)" -f $with.TotalSeconds,$baseline.TotalSeconds)
    return $script:timed
}
# Broad: 50 folders, each with 9 subfolders of 10; subfolder C9 holds about 72% of each folder, and each of C9's 10
# subfolders about a tenth of C9 (about 7% of the folder, below 25%), so every listed folder leads to its own C9.
$big=[Collections.Generic.List[object]]::new()
for($i=1;$i -le 50;$i++){
    [int64]$rootSum=0
    for($j=1;$j -le 9;$j++){
        [int64]$childSum=0
        for($k=1;$k -le 10;$k++){$b=[int64](($i*100+$j*10+$k)*1024*$(if($j -eq 9){20}else{1}));$childSum+=$b;$big.Add((Row "C:\T\R$i\C$j\G$k" $b))}
        $childSum+=1024;$rootSum+=$childSum;$big.Add((Row "C:\T\R$i\C$j" $childSum))
    }
    $big.Add((Row "C:\T\R$i" ($rootSum+1024)))
}
$s=Assert-InsideTiming $big.ToArray() 'Broad'
Assert ($s.TopSpace[0].Path -eq 'C:\T\R50' -and $s.TopSpace[0].Inside.Path -eq 'C:\T\R50\C9') "Broad: R50 ranks first and leads to R50\C9 (actual '$(if($s.TopSpace[0].Inside){$s.TopSpace[0].Inside.Path})')"
Assert (@($s.TopSpace|Where-Object{$_.Inside -and $_.Inside.Path -eq ($_.Path+'\C9')}).Count -eq 5) 'Broad: every listed folder leads to its own C9'
# Deep: 50 chains of 100 nested folders (D<i>\L1\...\L99), each folder 99% of the one above. The deepest holds
# 0.99^99 (about 37%) of its chain's top, so every listed folder leads to the end of its own chain (L99).
$deep=[Collections.Generic.List[object]]::new()
for($i=1;$i -le 50;$i++){$p="C:\D$i";[double]$b=$i*1000.0*$MB;$deep.Add((Row $p ([int64]$b)));for($d=1;$d -le 99;$d++){$p="$p\L$d";$b=[math]::Floor($b*0.99);$deep.Add((Row $p ([int64]$b)))}}
$s=Assert-InsideTiming $deep.ToArray() 'Deep'
$suffix=-join (1..99|ForEach-Object{"\L$_"})
Assert ($s.TopSpace[0].Path -eq 'C:\D50' -and @($s.TopSpace|Where-Object{$_.Inside -and $_.Inside.Path -eq ((@($_.Path.Split('\'))[0..1] -join '\')+$suffix)}).Count -eq 5) 'Deep: every listed folder leads to the end of its own chain'

# 8. A junction inside the broad folder is never suggested (real link in a disposable folder; the filter is the same
#    Test-NoReparseAncestor the UI passes). The rows model a report that (wrongly) lists a path under the link.
Import-Module (Join-Path $root 'Modules\ProgramMaintenance.psm1') -Force
$junctionRoot=Join-Path $TestDirectory 'Junction'
try{
    $broad=Join-Path $junctionRoot 'Broad';$realChild=Join-Path $broad 'RealData';$target=Join-Path $junctionRoot 'Elsewhere';$link=Join-Path $broad 'LinkToElsewhere'
    [void][IO.Directory]::CreateDirectory((Join-Path $realChild 'Inner'));[void][IO.Directory]::CreateDirectory((Join-Path $target 'Deep'))
    $null=& cmd.exe /c mklink /J "$link" "$target" 2>&1
    if(([IO.File]::GetAttributes($link) -band [IO.FileAttributes]::ReparsePoint) -ne 0){
        $filter={param([string]$Path) Test-NoReparseAncestor $Path}
        $rows=@((Row $broad (100*$MB)),(Row $link (80*$MB)),(Row (Join-Path $link 'Deep') (70*$MB)),(Row $realChild (40*$MB)),(Row (Join-Path $realChild 'Inner') (30*$MB)))
        $s=Get-ScanResultsSummary -Rows $rows -TopCount 1 -PathFilter $filter
        Assert ($s.TopSpace[0].Inside.Path -eq (Join-Path $realChild 'Inner')) "The junction and the path under it are skipped; the real descendant is suggested (actual '$($s.TopSpace[0].Inside.Path)')"
        $s=Get-ScanResultsSummary -Rows @((Row $broad (100*$MB)),(Row $link (80*$MB)),(Row (Join-Path $link 'Deep') (70*$MB))) -TopCount 1 -PathFilter $filter
        Assert ($null -eq $s.TopSpace[0].Inside) 'With only link paths inside, there is no suggestion'
        $s=Get-ScanResultsSummary -Rows $rows -TopCount 1
        Assert ($s.TopSpace[0].Inside.Path -eq (Join-Path $link 'Deep')) 'Control: without the filter the model would follow the row order, so the filter is what blocks the link'
    }else{Write-Host 'KNOWN DEVIATION: expected a junction fixture vs actual none (mklink failed); junction suggestion case not covered'}
    Assert ([IO.Directory]::Exists($target) -and [IO.Directory]::Exists((Join-Path $target 'Deep'))) 'The junction target is untouched'
}finally{if(Test-Path -LiteralPath $TestDirectory){cmd.exe /c rmdir /s /q "$TestDirectory" 2>$null|Out-Null}}

# 9. Scan summary block (scan-to-action increment 3): headline, scope and measured lines from the scan's own recorded
#    Scan-Summary.json. Every expected string is written out by hand from the spec (owner's example and wording rules).
#    Times are shown in a given zone (UTC here) so the expected text does not depend on this machine's clock settings.
$D=" $([char]0x00B7) "  # the middle-dot separator (the test file has no BOM, so the character is not written literally)
$utc=[TimeZoneInfo]::Utc
function SummaryJson([hashtable]$Change=@{},[string[]]$Remove=@()){
    $o=[ordered]@{SchemaVersion=1;Completed='2026-11-24T14:32:10.1234567+00:00';Findings=12;AccessIssues=0;Scoped=$false;Depth=3;MinimumSizeMB=100;FullDriveTree=$false;CapacityBytes=[int64]256GB;FreeBytes=[int64]40GB}
    foreach($k in $Change.Keys){$o[$k]=$Change[$k]};foreach($k in $Remove){$o.Remove($k)}
    return ([pscustomobject]$o|ConvertTo-Json -Compress)
}
function SummaryView([string]$Json,[string]$State='Complete'){Get-ScanSummaryView -Summary (ConvertFrom-ScanSummaryText $Json) -State $State -TimeZone $utc}
function Assert-Lines($View,[string]$Headline,[string]$Scope,[string]$Measured,[string]$Label){
    Assert ($View.Headline -ceq $Headline) "$Label`: headline '$Headline' (actual '$($View.Headline)')"
    Assert ($View.Scope -ceq $Scope) "$Label`: scope '$Scope' (actual '$($View.Scope)')"
    Assert ($View.Measured -ceq $Measured) "$Label`: measured '$Measured' (actual '$($View.Measured)')"
}
# Complete, standard scan, nothing unreadable.
$v=SummaryView (SummaryJson)
Assert-Lines $v "Scan complete${D}No unreadable folders recorded" "Scope: Standard C: scan${D}3 levels deep${D}folders shown from 100 MB" "Measured: 24 Nov 2026, 14:32${D}no unreadable folders recorded" 'Complete'
Assert ($v.Kind -eq 'Standard' -and $v.CoverageKnown -and -not $v.Partial -and $v.TimeKnown -and -not $v.Earlier -and $v.Recorded) 'Complete: parts behind the lines (standard, coverage known, not partial, time known)'
# Partial: the owner's example, exactly.
$v=SummaryView (SummaryJson @{AccessIssues=128})
Assert-Lines $v "Scan complete${D}Some folders couldn't be read" "Scope: Standard C: scan${D}3 levels deep${D}folders shown from 100 MB" "Measured: 24 Nov 2026, 14:32${D}128 folders couldn't be read" "Partial (owner's example)"
Assert ($v.Partial -and $v.AccessIssues -eq 128) 'Partial: the known count is kept'
Assert ((SummaryView (SummaryJson @{AccessIssues=1})).Measured -ceq "Measured: 24 Nov 2026, 14:32${D}1 folder couldn't be read") 'Partial: singular wording for one folder'
Assert ((SummaryView (SummaryJson @{AccessIssues=1280})).Measured -ceq "Measured: 24 Nov 2026, 14:32${D}1,280 folders couldn't be read") 'Partial: large counts use a thousands separator'
# Exhaustive C: folder tree; one level; a different reporting threshold.
$v=SummaryView (SummaryJson @{FullDriveTree=$true;Depth=1;MinimumSizeMB=500})
Assert-Lines $v "Scan complete${D}No unreadable folders recorded" "Scope: Exhaustive C: folder tree${D}1 level deep${D}folders shown from 500 MB" "Measured: 24 Nov 2026, 14:32${D}no unreadable folders recorded" 'Exhaustive'
Assert ($v.Kind -eq 'Exhaustive') 'Exhaustive: kind'
# Limited target: the target paths are not recorded, so they are not named. Scoped wins over FullDriveTree (the engine
# ignores the full tree for a scoped scan).
$v=SummaryView (SummaryJson @{Scoped=$true;MinimumSizeMB=1;AccessIssues=2})
Assert-Lines $v "Scan complete${D}Some folders couldn't be read" "Scope: Limited to chosen folders${D}3 levels deep${D}folders shown from 1 MB" "Measured: 24 Nov 2026, 14:32${D}2 folders couldn't be read" 'Limited target'
Assert ((SummaryView (SummaryJson @{Scoped=$true;FullDriveTree=$true})).Kind -eq 'Limited') 'Limited target: Scoped wins over FullDriveTree'
# The recorded time is converted from its own offset: 14:32 at +02:00 is 12:32 UTC; the seconds are not shown.
Assert ((SummaryView (SummaryJson @{Completed='2026-11-24T14:32:59.9990000+02:00'})).Measured -ceq "Measured: 24 Nov 2026, 12:32${D}no unreadable folders recorded") 'Measured time is the recorded completion time, converted from its offset'
Assert ((SummaryView (SummaryJson @{Completed='2026-01-05T23:59:00.0000000-01:00'})).MeasuredWhen -ceq '6 Jan 2026, 00:59') 'Measured time crosses midnight correctly (day without a leading zero)'
Assert ((SummaryView (SummaryJson @{Completed='2026-11-24T14:32:10.1234567Z'})).MeasuredWhen -ceq '24 Nov 2026, 14:32') 'A UTC time written with Z is read'
# Any ISO 8601 time with an explicit offset is read, whatever its fraction digits (tester finding on PR #38). Each case
# below is the same instant, 24 Nov 2026 14:32:10 UTC (12:32:10 UTC for the +02:00 case). Expected text: written by hand
# for UTC, and, for this machine's own zone, computed with .NET from that fixed UTC instant (not with the code under test).
$inv=[Globalization.CultureInfo]::InvariantCulture
$localExpected=[DateTimeOffset]::new(2026,11,24,14,32,10,[TimeSpan]::Zero).ToLocalTime().ToString('d MMM yyyy, HH:mm',$inv)
$localExpected2=[DateTimeOffset]::new(2026,11,24,12,32,10,[TimeSpan]::Zero).ToLocalTime().ToString('d MMM yyyy, HH:mm',$inv)
foreach($case in @(
    @{Label='Z, no fraction';Completed='2026-11-24T14:32:10Z';Utc='24 Nov 2026, 14:32';Local=$localExpected},
    @{Label='+00:00, no fraction';Completed='2026-11-24T14:32:10+00:00';Utc='24 Nov 2026, 14:32';Local=$localExpected},
    @{Label='3-digit fraction, +00:00';Completed='2026-11-24T14:32:10.123+00:00';Utc='24 Nov 2026, 14:32';Local=$localExpected},
    @{Label='+02:00, no fraction';Completed='2026-11-24T14:32:10+02:00';Utc='24 Nov 2026, 12:32';Local=$localExpected2},
    @{Label='7-digit engine form';Completed='2026-11-24T14:32:10.1234567+00:00';Utc='24 Nov 2026, 14:32';Local=$localExpected}
)){
    $json=SummaryJson @{Completed=$case.Completed}
    Assert ((SummaryView $json).Measured -ceq "Measured: $($case.Utc)${D}no unreadable folders recorded") "ISO time ($($case.Label)) is read: '$($case.Utc)' in UTC"
    $v=Get-ScanSummaryView -Summary (ConvertFrom-ScanSummaryText $json)
    Assert ($v.TimeKnown -and $v.MeasuredWhen -ceq $case.Local) "ISO time ($($case.Label)) in this machine's zone is '$($case.Local)' (actual '$($v.MeasuredWhen)')"
}
foreach($noOffset in '2026-11-24T14:32:10','2026-11-24T14:32:10.123'){
    Assert ((SummaryView (SummaryJson @{Completed=$noOffset})).Measured -ceq "Measured: time unavailable${D}no unreadable folders recorded") "A time without an offset ('$noOffset') stays unavailable"
}
# Missing time: missing field, unparsable text, a number, an empty string.
foreach($case in @(@{Label='missing Completed';Json=(SummaryJson -Remove 'Completed')},@{Label='unparsable Completed';Json=(SummaryJson @{Completed='yesterday afternoon'})},@{Label='numeric Completed';Json=(SummaryJson @{Completed=20261124})},@{Label='empty Completed';Json=(SummaryJson @{Completed=''})},@{Label='Completed without an offset';Json=(SummaryJson @{Completed='2026-11-24T14:32:10.1234567'})})){
    $v=SummaryView $case.Json
    Assert-Lines $v "Scan complete${D}No unreadable folders recorded" "Scope: Standard C: scan${D}3 levels deep${D}folders shown from 100 MB" "Measured: time unavailable${D}no unreadable folders recorded" "Missing time ($($case.Label))"
    Assert (-not $v.TimeKnown -and $v.MeasuredWhen -eq '') "Missing time ($($case.Label)): no time is guessed"
}
# Missing coverage: missing field, text, negative, fractional.
foreach($case in @(@{Label='missing AccessIssues';Json=(SummaryJson -Remove 'AccessIssues')},@{Label='text AccessIssues';Json=(SummaryJson @{AccessIssues='5'})},@{Label='negative AccessIssues';Json=(SummaryJson @{AccessIssues=-1})},@{Label='fractional AccessIssues';Json=(SummaryJson @{AccessIssues=2.5})})){
    $v=SummaryView $case.Json
    Assert-Lines $v "Scan complete${D}Coverage unavailable" "Scope: Standard C: scan${D}3 levels deep${D}folders shown from 100 MB" "Measured: 24 Nov 2026, 14:32${D}coverage unavailable" "Missing coverage ($($case.Label))"
    Assert (-not $v.CoverageKnown -and -not $v.Partial) "Missing coverage ($($case.Label)): coverage is not claimed full or partial"
}
# Missing time and coverage together.
Assert ((SummaryView (SummaryJson -Remove 'Completed','AccessIssues')).Measured -ceq "Measured: time unavailable${D}coverage unavailable") 'Missing time and coverage: both said to be unavailable'
# Missing or malformed scope fields: each part says it was not recorded.
$v=SummaryView (SummaryJson -Remove 'Scoped','FullDriveTree','Depth','MinimumSizeMB')
Assert ($v.Scope -ceq "Scope: scan type not recorded${D}depth not recorded${D}reporting threshold not recorded" -and $v.Kind -eq 'Unknown') "Missing scope fields: each part not recorded (actual '$($v.Scope)')"
Assert ((SummaryView (SummaryJson @{Scoped='true'} -Remove 'FullDriveTree')).Kind -eq 'Unknown') 'A text "true" is not a recorded flag'
Assert ((SummaryView (SummaryJson -Remove 'FullDriveTree')).Kind -eq 'Unknown') 'Scoped false without FullDriveTree: scan type not recorded (never assumed standard)'
Assert ((SummaryView (SummaryJson @{Depth=0;MinimumSizeMB='100'})).Scope -ceq "Scope: Standard C: scan${D}depth not recorded${D}reporting threshold unavailable") 'Depth 0 is not a recorded value; a present but text threshold is unavailable'
Assert ((SummaryView (SummaryJson @{MinimumSizeMB=0})).Scope -ceq "Scope: Standard C: scan${D}3 levels deep${D}reporting threshold unavailable") 'A present but invalid threshold (0) is unavailable'
# Malformed or missing file: nothing is read from it.
foreach($case in @(@{Label='not JSON';Text='{not json'},@{Label='JSON array';Text='[1,2]'},@{Label='JSON number';Text='42'},@{Label='empty';Text=''},@{Label='no SchemaVersion';Text=(SummaryJson -Remove 'SchemaVersion')},@{Label='SchemaVersion 2';Text=(SummaryJson @{SchemaVersion=2})},@{Label='text SchemaVersion';Text=(SummaryJson @{SchemaVersion='1'})})){
    Assert ($null -eq (ConvertFrom-ScanSummaryText $case.Text)) "Malformed file ($($case.Label)) is not read"
}
$v=Get-ScanSummaryView -Summary $null -TimeZone $utc
Assert-Lines $v "Scan complete${D}Coverage unavailable" 'Scope: not recorded for this scan' "Measured: time unavailable${D}coverage unavailable" 'Missing or malformed file'
Assert (-not $v.Recorded -and $v.Kind -eq 'Unknown') 'Missing or malformed file: nothing recorded'
# A record with extra (future optional) fields still reads as SchemaVersion 1.
Assert ((SummaryView (SummaryJson @{FutureField='x'})).Headline -ceq "Scan complete${D}No unreadable folders recorded") 'Extra optional fields do not break SchemaVersion 1 reading'
# Earlier results: while a new scan runs, after it is cancelled or fails. Scope and measured keep the ORIGINAL record.
$json=SummaryJson @{AccessIssues=128;FullDriveTree=$true}
foreach($case in @(@{State='Running';Headline="Showing an earlier scan${D}A new scan is running"},@{State='Cancelled';Headline="Showing an earlier scan${D}The new scan was cancelled"},@{State='Failed';Headline="Showing an earlier scan${D}The new scan didn't finish"})){
    $v=SummaryView $json $case.State
    Assert-Lines $v $case.Headline "Scope: Exhaustive C: folder tree${D}3 levels deep${D}folders shown from 100 MB" "Measured: 24 Nov 2026, 14:32${D}128 folders couldn't be read" "Earlier results ($($case.State))"
    Assert ($v.Earlier -and $v.Headline -notlike 'Scan complete*') "Earlier results ($($case.State)): never labelled 'Scan complete'"
}
$v=Get-ScanSummaryView -Summary $null -State 'Failed' -TimeZone $utc
Assert-Lines $v "Showing an earlier scan${D}The new scan didn't finish" 'Scope: not recorded for this scan' "Measured: time unavailable${D}coverage unavailable" 'Earlier results without a record'
# The model does not change its input.
$record=ConvertFrom-ScanSummaryText (SummaryJson @{AccessIssues=7});$before=$record|ConvertTo-Json -Compress
[void](Get-ScanSummaryView -Summary $record -State 'Cancelled' -TimeZone $utc)
Assert (($record|ConvertTo-Json -Compress) -ceq $before) 'The summary model leaves its input record unchanged'
Write-Host "$script:passed scan results checks passed."
