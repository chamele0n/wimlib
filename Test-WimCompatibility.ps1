#Requires -Version 5.1
# Verify standalone WIMs without extracting, mounting or changing them.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string[]]$SourceWim,
    [string]$WorkRoot=$env:TEMP,
    [switch]$PublishCounters,
    [switch]$Telemetry,
    [switch]$CrossCheck
)
$ErrorActionPreference='Stop'
$report=Join-Path $WorkRoot ('WimCompatibility-'+[guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $report)
Write-Host "Compatibility logs in $report"
$csv=Join-Path $report 'comparison.csv'
$number=0
foreach($path in $SourceWim){
    $file=Get-Item -LiteralPath $path
    if($file.PSIsContainer -or $file.Extension -ne '.wim'){throw "Expected a standalone WIM file at $path"}
    $number++
    $cases=@('CPU','Auto')
    if($CrossCheck){$cases+='CrossCheck'}
    foreach($mode in $cases){
        $folder=Join-Path $report "$number-$mode"
        [void](New-Item -ItemType Directory -Path $folder)
        $settings=@{
            SourceWim=$file.FullName
            WorkRoot=$folder
            VerifyOnly=$true
            Iterations=1
            NoProfileCache=$true
            ParallelDecode=$true
            VerifyThreads=8
            VerifyBatch=64
            OverlapVerify=$true
            LiveMetrics=$true
            PublishCounters=$PublishCounters.IsPresent
            Telemetry=$Telemetry.IsPresent
        }
        if($mode -eq 'Auto'){$settings.AutoVerify=$true;$settings.AdaptiveVerify=$true}
        if($mode -eq 'CrossCheck'){$settings.CrossCheck=$true}
        Write-Host "Checking $($file.FullName) with $mode"
        & "$PSScriptRoot\Test-RealWim.ps1" @settings | Out-Host
        $result=Get-ChildItem -LiteralPath $folder -Recurse -Filter verification.csv -File
        if(!$result){throw "No verification results in $folder"}
        Import-Csv -LiteralPath $result.FullName |
            Select-Object @{Name='Image';Expression={$file.FullName}},@{Name='Requested';Expression={$mode}},* |
            Export-Csv -LiteralPath $csv -NoTypeInformation -Append -Encoding UTF8
    }
}
Import-Csv -LiteralPath $csv | Format-Table Image,Requested,ResidentStatus,Seconds,GpuVerifiedPct,PeakQueued -AutoSize
