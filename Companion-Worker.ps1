#requires -Version 5.1
param([ValidateSet('QuickCheck','AppStorage')][string]$Mode='QuickCheck',[Parameter(Mandatory)][string]$OutputDirectory,[string]$ProgramFile,[string]$HistoryDirectory)
$ErrorActionPreference='Stop';Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'Modules\StorageCompanion.psm1') -Force
if(-not $HistoryDirectory){$HistoryDirectory=Join-Path $PSScriptRoot 'History'}
[void][IO.Directory]::CreateDirectory($OutputDirectory)
function Status([string]$Message){try{[IO.File]::WriteAllText((Join-Path $OutputDirectory 'Status.json'),([pscustomobject]@{Message=$Message;Updated=[datetime]::UtcNow.ToString('o')}|ConvertTo-Json -Compress))}catch{}}
try{
    if($Mode -eq 'QuickCheck'){
        $result=Invoke-QuietCheck -HistoryDirectory $HistoryDirectory -Progress {param($text) Status $text}
        Write-CompanionJson (Join-Path $OutputDirectory 'Result.json') $result
    }else{
        if(-not $ProgramFile){throw 'No program was selected.'}
        $program=Get-Content -Raw -LiteralPath $ProgramFile|ConvertFrom-Json
        $result=Get-ApplicationStorage $program -Progress {param($text) Status $text}
        Write-CompanionJson (Join-Path $OutputDirectory 'Result.json') $result
        $result.Rows|Export-Csv -NoTypeInformation -Encoding UTF8 -LiteralPath (Join-Path $OutputDirectory 'Application-Storage.csv')
        $body='<h1>Application storage details</h1><p>'+[Net.WebUtility]::HtmlEncode($result.Name)+'</p><p>'+[Net.WebUtility]::HtmlEncode($result.Notes)+'</p>'
        $body+=($result.Rows|Select-Object Category,Size,Path,Coverage,Evidence|ConvertTo-Html -Fragment|Out-String)
        ConvertTo-Html -Title 'Application storage details' -Body $body -Head '<style>body{font-family:Segoe UI;margin:30px}td,th{padding:10px;border:1px solid #ddd;text-align:left}table{border-collapse:collapse}</style>'|Set-Content -LiteralPath (Join-Path $OutputDirectory 'Application-Storage.html') -Encoding UTF8
    }
    Status 'Completed.';exit 0
}catch{
    [IO.File]::WriteAllText((Join-Path $OutputDirectory 'Failure.txt'),($_.Exception.ToString()+"`n"+$_.ScriptStackTrace));exit 1
}
