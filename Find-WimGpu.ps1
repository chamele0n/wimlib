#Requires -Version 5.1
# Return a splattable device/backend pair for the fastest fully verified GPU.
[CmdletBinding()]
param([ValidateRange(1,64)][int]$Threads=4,
      [ValidateRange(8,512)][int]$MiB=64,
      [ValidateRange(1,5)][int]$Iterations=3)
$ErrorActionPreference='Stop'
$common=@{Threads=$Threads;MiB=$MiB;Iterations=$Iterations;Quality='Short'
    Layout='Compact';InMemory=$true;PassThru=$true;DiscardTestData=$true;ReuseData=$true}
function Measure-GpuChoice([string]$Device,[string]$Backend){
    $rows=@(& "$PSScriptRoot\Test-WimGpu.ps1" @common -Device $Device -Backend $Backend)
    $ok=@($rows | Where-Object {$_.Execution -eq 'GPU' -and $_.Backend -eq $Backend} | Sort-Object MiBps)
    if($ok.Count -ne $Iterations){Write-Warning "No consistent GPU result for $Device $Backend";return}
    $mid=[int][math]::Floor($Iterations/2)
    $rate=($ok[$mid].MiBps+$ok[$Iterations-1-$mid].MiBps)/2
    [pscustomobject]@{Device=$Device;Backend=$Backend;MiBps=$rate;Log=$ok[0].Log}
}
$choices=@()
$auto=Measure-GpuChoice 'Auto' 'OpenCL'
if($auto){
    $log=Get-Content -Raw -LiteralPath $auto.Log
    $names=@([regex]::Matches($log,'candidate=(.+?) OpenCL C ') | ForEach-Object {$_.Groups[1].Value} | Sort-Object -Unique)
    $auto.Device=[regex]::Match($log,'v7 device=([^\r\n]+)').Groups[1].Value.Trim()
    if(!$auto.Device){$auto.Device='Auto'}
    $choices+=$auto
    foreach($name in $names){
        if($name -ne $auto.Device){$choices+=@(Measure-GpuChoice $name 'OpenCL')}
    }
}
if(Test-Path "$PSScriptRoot\wimlib-1.14.5-gpu-v8.0-rc1-windows-x86_64-bin\wim-gpu-v8.0-rc1.dll"){
    $choices+=@(Measure-GpuChoice 'Auto' 'CUDA')
}
if(!$choices.Count){throw 'No fully accelerated, verified GPU configuration. Use the CPU baseline.'}
$choices | Sort-Object MiBps -Descending | Format-Table Device,Backend,MiBps | Out-Host
$best=$choices | Sort-Object MiBps -Descending | Select-Object -First 1
@{Device=$best.Device;Backend=$best.Backend}
