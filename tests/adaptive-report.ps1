#Requires -Version 5.1
# Run with PowerShell. Only synthetic logs are needed.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot\..\WimAdaptive.ps1"
$root=Join-Path $env:TEMP ("WimPolicyTest-"+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($root)
$history=[pscustomobject]@{File="$root\cache.json";Key='test'}
$lines=@(
    foreach($i in 1..10){
        "[adaptive] tick=$i action=stable MiBps=300.0 rejected=19 externalCpu=4 workerCost=3.25 gpu=18.0 previous=18 workers=18 lanes=3 decode=4 batch=64 pipeline=1 gpuSource=PDH"
    }
    '[adaptive] tick=1 action=stable MiBps=30.0 gpu=-1.0 previous=1 workers=1 lanes=3 decode=4 batch=32 pipeline=2 gpuSource=unknown'
    '[adaptive] tick=1 action=stable MiBps=30.0 gpu=-1.0 previous=1 workers=1 lanes=3 decode=4 batch=32 pipeline=3 gpuSource=unknown'
)
Save-WimSamples ($lines -join [Environment]::NewLine) $root 'mock' $history $false
if(Test-Path $history.File){throw 'Unverified input changed tuning history'}
Save-WimSamples ($lines -join [Environment]::NewLine) $root 'verified' $history $true
$r=@(Import-Csv "$root\Adaptive-Pipelines.csv")
$best=Get-Content $history.File -Raw | ConvertFrom-Json
if($r.Count -ne 6 -or $r[0].MeanMiBps -ne 300 -or $r[0].Workers -ne 18 -or
   $r[2].Main -ne 'False' -or $best.Rejected -ne 19 -or $best.Cost -ne 325 -or $best.Workers -ne 18 -or $best.Batch -ne 64){
    throw "Pipeline or cache regression. See $root"
}
Write-Host "Pipeline summary and cache tests passed. Logs in $root"
