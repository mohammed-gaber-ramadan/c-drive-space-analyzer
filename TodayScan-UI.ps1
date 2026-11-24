# Today scan and results (1.6.1, loaded by the WPF host after Companion-UI.ps1 and SafeCleanup-UI.ps1).
# "Scan C: drive" starts the existing read-only scan (Start-Analysis) with the saved scan settings and stays on Today.
# The results card is built from the loaded findings by Modules\ScanResults.psm1. Its actions only navigate:
#  Open folder    - opens exactly the shown path in File Explorer
#  View finding   - selects that exact row on the Findings page
#  Review cleanup - pre-selects that one location on the Safe Cleanup page; nothing is measured or deleted until the
#                   user starts the existing review, reads the confirmation and confirms (action-time checks unchanged)
# Scan-to-action increment 1: a top row can show "Largest inside", the most specific large location this same scan
# measured inside it (Get-ScanResultLargestInside), with the same Open folder / View finding navigation. Each row also
# says how it relates to Safe Cleanup (eligible, part of an eligible location, contains some, or not eligible).
Import-Module (Join-Path $PSScriptRoot 'Modules\ScanResults.psm1') -Force
# Completed marks that results are on screen (when they were loaded); it is never shown. Record is the scan's own
# Scan-Summary.json (or $null when missing/malformed): the summary block's time, scope and coverage come only from it.
$script:todayScan=[pscustomobject]@{Summary=$null;Completed=$null;Record=$null;View=$null;State='Idle'}
# Test seams (replaced only by Tests\TodayScan-UI.SelfTest.ps1).
$script:todayOpenLocation={param([string]$Path,[bool]$IsFile) if($IsFile){Start-Process explorer.exe -ArgumentList ('/select,"'+$Path+'"')}else{Start-Process explorer.exe -ArgumentList ('"'+$Path+'"')}}
$script:todayNotify={param($Message,$Title) [void][Windows.MessageBox]::Show($Message,$Title)}
# A "Largest inside" suggestion must be a real descendant: no junction, symbolic link or placeholder on its path.
$script:todayInsideFilter={param([string]$Path) Test-NoReparseAncestor $Path}

function Get-TodayScanOptions {
    # The one-click scan always uses the saved settings, never unsaved edits on the Full storage analysis page.
    return [pscustomobject]@{Depth=[int]$script:SharedSettings.DefaultScanDepth;MinimumSizeMB=[int]$script:SharedSettings.DefaultMinimumSizeMB;FullDriveTree=$false}
}
function Update-TodayScanDefaults {
    $o=Get-TodayScanOptions
    (D 'TodayScanDefaults').Text="Uses your saved scan settings: folders of at least $($o.MinimumSizeMB) MB, $($o.Depth) level$(if($o.Depth -ne 1){'s'}) deep inside your user folders. Change them in Settings, or use Advanced scan options for a one-off scan."
}
function Set-TodayScanStatus([string]$State,[string]$Message=''){
    # Called by the scan flow (C-Drive-Space-Analyzer-UI.ps1) for every scan, whichever page started it.
    $script:todayScan.State=$State;$now=(Get-Date).ToString('HH:mm')
    # Earlier results are named by their recorded measurement time, never by when they were loaded.
    $earlierView=if($script:todayScan.Completed){Get-ScanSummaryView -Summary $script:todayScan.Record}else{$null}
    $earlier=if(-not $earlierView){''}elseif($earlierView.TimeKnown){" The results below are from the earlier scan measured $($earlierView.MeasuredWhen)."}else{' The results below are from an earlier scan (its time is unavailable).'}
    (D 'TodayScanStatus').Text=switch($State){
        'Running'{'Scanning C: (read-only). Progress and Cancel are shown at the top of the window.'}
        'Complete'{"Scan finished at $now. Nothing was deleted or changed."}
        'Cancelled'{"Scan cancelled at $now. Nothing was changed.$earlier"}
        'Failed'{"The scan did not finish$(if($Message){': '+$Message.Trim().TrimEnd('.')}). Nothing was changed. You can try again, or use Advanced scan options.$earlier"}
        default{''}
    }
    # Each outcome looks different: complete (green), cancelled (neutral grey), failed (red), running (default).
    (D 'TodayScanStatus').Foreground=switch($State){'Complete'{'#18864B'}'Cancelled'{'#526277'}'Failed'{'#B42318'}default{'#33445C'}}
    (D 'TodayScanStatus').FontWeight=$(if($State -eq 'Failed'){'SemiBold'}else{'Normal'})
    # Earlier results stay visible while a new scan runs and after it fails or is cancelled; the summary block must not
    # read as the new scan's. It keeps the earlier scan's recorded time, scope and coverage under an "earlier" headline.
    if($State -in 'Running','Failed','Cancelled' -and $script:todayScan.Completed){Show-TodayScanSummary $State}
}
function Show-TodayScanSummary([string]$State){
    # The three-line summary block above the result lists (Get-ScanSummaryView, Modules\ScanResults.psm1).
    $v=Get-ScanSummaryView -Summary $script:todayScan.Record -State $State;$script:todayScan.View=$v
    (D 'TodayScanCoverage').Text=$v.Headline;(D 'TodayScanCoverage').Foreground=$(if($v.CoverageKnown){'#33445C'}else{'#8A5A00'})
    (D 'TodayScanCoverageDetail').Text=$v.Scope;(D 'TodayScanCoverageDetail').Visibility='Visible'
    (D 'TodayScanWhen').Text=$v.Measured
}
function Read-TodayScanSummaryFile([string]$Folder){
    # The scan's own Scan-Summary.json (SchemaVersion 1); a missing, unreadable or malformed file gives $null.
    if(-not $Folder){return $null};$path=Join-Path $Folder 'Scan-Summary.json'
    if(-not [IO.File]::Exists($path)){return $null}
    try{return (ConvertFrom-ScanSummaryText ([IO.File]::ReadAllText($path)))}catch{return $null}
}
function Set-TodayCleanupOutcome($View) {
    # Invalidate only Today's scan display. Findings and the cleanup report keep their own data.
    (D 'TodayResultsPanel').Visibility='Collapsed'
    $script:todayScan.Summary=$null;$script:todayScan.Completed=$null;$script:todayScan.Record=$null;$script:todayScan.View=$null
    (D 'TodayTopSpace').ItemsSource=@();(D 'TodayCleanupOptions').ItemsSource=@()
    Set-TodayScanStatus 'Idle'
    (D 'TodayScanStatus').Text='Scan C: drive when you want current results.'
    (D 'TodayLastCleanupWhen').Text=$View.FinishedText
    (D 'TodayLastCleanupText').Text="$($View.Title). $($View.Headline)"
    (D 'TodayLastCleanup').Visibility='Visible'
}
function Update-TodayScanResults {
    # Rebuilds both lists from the findings that Load-ScanResults just loaded ($script:allRows, CleanupEligible set by
    # the existing eligibility rule). Nothing here measures the file system; it reads only the scan's summary file and
    # the link attributes of a suggested "Largest inside" path and its parents.
    $file=Read-TodayScanSummaryFile $script:scanFolder;$recorded=Get-ScanSummaryView -Summary $file
    $issues=if($recorded.CoverageKnown){[int64]$recorded.AccessIssues}else{[int64]0}
    # Largest inside (scan-to-action increment 1) uses only these rows. The link-ancestor check (read-only attributes of
    # the path and its parents, Test-NoReparseAncestor) keeps a location reached through a junction or link out of it.
    $summary=Get-ScanResultsSummary -Rows @($script:allRows) -AccessIssues $issues -PathFilter $script:todayInsideFilter
    $script:todayScan.Summary=$summary;$script:todayScan.Completed=Get-Date;$script:todayScan.Record=$file
    # If drawing fails half-way, the lists may already mix this scan with the earlier one: show neither, so a later
    # "Failed" status cannot label this scan's partly drawn results as the earlier scan.
    try{Show-TodayScanResultLists $summary $recorded}catch{(D 'TodayResultsPanel').Visibility='Collapsed';$script:todayScan.Summary=$null;$script:todayScan.Completed=$null;$script:todayScan.Record=$null;$script:todayScan.View=$null;throw}
}
function Show-TodayScanResultLists($summary,$recorded){
    $top=@($summary.TopSpace);$options=@($summary.CleanupOptions)
    (D 'TodayTopSpace').ItemsSource=$top;(D 'TodayTopEmpty').Visibility=$(if($top.Count){'Collapsed'}else{'Visible'})
    $partial=if($summary.Partial -or -not $recorded.CoverageKnown){' Some folders may not have been read, so a larger folder could be missing.'}else{''}
    (D 'TodayTopNote').Text="Largest areas measured by this scan. A folder includes the folders inside it, so these sizes overlap and are never added together. 'Largest inside' is the biggest folder this scan measured inside a listed one, down to your scan depth; it is a place to look next, not a cleanup recommendation.$partial"
    (D 'TodayCleanupOptions').ItemsSource=$options
    (D 'TodayCleanupEstimate').Text=$summary.CleanupEstimateText
    (D 'TodayCleanupEstimate').Foreground=$(if($options.Count){'#18864B'}else{'#33445C'})
    $more=if($summary.CleanupHiddenCount){" $($summary.CleanupHiddenCount) more on the Safe Cleanup page."}else{''}
    (D 'TodayCleanupNote').Text=$(if($options.Count){"Estimate: sizes measured during this scan, only for locations the Safe Cleanup policy recognizes (temporary files, caches, crash dumps and some app logs). A location inside another is counted once. In-use files are skipped, so the space actually freed is shown after cleanup. Nothing is deleted until you review and confirm.$more"}else{''})
    (D 'TodayCleanupNote').Visibility=$(if($options.Count){'Visible'}else{'Collapsed'})
    # The reporting threshold this scan recorded, never the current settings.
    $threshold=if($null -ne $recorded.MinimumSizeMB){"this scan's minimum folder size ($($recorded.MinimumSizeMB) MB)"}else{"this scan's minimum folder size (not recorded)"}
    (D 'TodayCleanupEmpty').Text="No location the Safe Cleanup policy recognizes was found at or above $threshold, so there is nothing to clean safely right now. The items under 'Top space consumers' need your own decision: open the folder or view the finding first."
    (D 'TodayCleanupEmpty').Visibility=$(if($options.Count){'Collapsed'}else{'Visible'})
    # Summary block: headline, scope and measured lines from this scan's own record (time, scope, coverage).
    Show-TodayScanSummary 'Complete'
    (D 'TodayResultsPanel').Visibility='Visible'
}
function Find-TodayScanRow([object[]]$Rows,[string]$Path){
    $key=ConvertTo-ScanResultKey $Path
    foreach($row in @($Rows)){if($row -and (ConvertTo-ScanResultKey ([string]$row.Path)) -eq $key){return $row}}
    return $null
}
function Invoke-TodayResultAction([string]$Action,$Item){
    if(-not $Item -or (Test-AnyOperationActive)){return}
    $path=[string]$Item.Path
    switch($Action){
        'OpenFolder'{
            if([IO.Directory]::Exists($path)){& $script:todayOpenLocation $path $false}
            elseif([IO.File]::Exists($path)){& $script:todayOpenLocation $path $true}
            else{& $script:todayNotify "This location no longer exists:`n$path`n`nRun a new scan to refresh the results." 'Open folder'}
        }
        'ViewFinding'{
            $row=Find-TodayScanRow $script:allRows $path
            if(-not $row){& $script:todayNotify "This location is not in the current findings:`n$path" 'View finding';return}
            (C 'SearchBox').Text=''  # the search filter could hide the row
            Show-Page 1 'Findings'
            $findingsGrid.SelectedItem=$row;$findingsGrid.UpdateLayout();$findingsGrid.ScrollIntoView($row);[void]$findingsGrid.Focus()
        }
        'ReviewCleanup'{
            # Pre-selection only. The user starts the existing review (read-only preview, confirmation, action-time
            # checks) with "Review and clean selected", and can tick more items or clear the selection first.
            $row=Find-TodayScanRow $script:safeRows $path
            if(-not $row){& $script:todayNotify "This location is not in the current Safe Cleanup list:`n$path`n`nRun a new scan to refresh the results." 'Review cleanup';return}
            Hide-SafeCleanupResults
            foreach($r in @($script:safeRows)){$r.Selected=$false};$row.Selected=$true
            [void]$cleanupGrid.CommitEdit([Windows.Controls.DataGridEditingUnit]::Cell,$true);[void]$cleanupGrid.CommitEdit([Windows.Controls.DataGridEditingUnit]::Row,$true)
            $cleanupGrid.Items.Refresh();Show-Page 2 'Safe Cleanup'
            $cleanupGrid.SelectedItem=$row;$cleanupGrid.UpdateLayout();$cleanupGrid.ScrollIntoView($row)
            (C 'CleanupSummary').Text="Selected from Today: $($Item.Name) ($($Item.Size) when scanned). Nothing has been deleted. 'Review and clean selected' shows exactly what would be removed before you confirm."
        }
    }
}
$todayResultClick=[Windows.RoutedEventHandler]{param($sender,$e)
    $button=$e.OriginalSource
    if($button -is [Windows.Controls.Button] -and $button.Tag){$e.Handled=$true;try{Invoke-TodayResultAction ([string]$button.Tag) $button.DataContext}catch{Write-UiError ($_.Exception.ToString()+$_.ScriptStackTrace);& $script:todayNotify $_.Exception.Message 'Action failed'}}
}
foreach($name in 'TodayTopSpace','TodayCleanupOptions'){(D $name).AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent,$todayResultClick)}
(D 'TodayScanDrive').Add_Click({Start-Analysis 'Today'})
(D 'TodayAdvancedScan').Add_Click({Show-Page 0 'Full storage analysis'})
(D 'TodayAllFindings').Add_Click({(C 'SearchBox').Text='';Show-Page 1 'Findings'})
(D 'TodayAllCleanup').Add_Click({Show-Page 2 'Safe Cleanup'})
(D 'TodayViewCleanupResult').Add_Click({
    if($script:cleanupLastView -and -not (Test-AnyOperationActive)){
        Show-SafeCleanupResults $script:cleanupLastView
        Show-Page 2 'Safe Cleanup'
    }
})
Update-TodayScanDefaults
