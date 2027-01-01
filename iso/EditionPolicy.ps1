# Resource readings are percentages of the host. Missing required data
# disables overlap. CPU and disk are intentionally system-wide.
function Get-EditionSample {
    try {
        $os=Get-CimInstance Win32_OperatingSystem -OperationTimeoutSec 4 -Verbose:$false
        $p=Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -OperationTimeoutSec 4 -Verbose:$false
        $disks=@(Get-CimInstance Win32_PerfFormattedData_PerfDisk_PhysicalDisk -OperationTimeoutSec 4 -Verbose:$false |
            Where-Object {$_.Name -ne '_Total' -and $null -ne $_.PercentIdleTime})
        if(!$disks.Count -or $null -eq $p.PercentProcessorTime -or !$os.TotalVisibleMemorySize -or $null -eq $os.FreePhysicalMemory){return}
        $idle=($disks|Measure-Object PercentIdleTime -Minimum).Minimum
        $engines=@(Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -OperationTimeoutSec 4 -Verbose:$false)
        if(!$engines.Count){return}
        $gpu=0
        $busy=@{}
        foreach($e in $engines){
            $k=$e.Name -replace '^pid_\d+_',''
            $busy[$k]+=[double]$e.UtilizationPercentage
            $gpu=[math]::Max([double]$gpu,[double]$busy[$k])
        }
        @{CPU=[double]$p.PercentProcessorTime;RAM=100.0*(1-$os.FreePhysicalMemory/$os.TotalVisibleMemorySize)
          Disk=[math]::Max(0.0,100.0-$idle);GPU=[math]::Min(100.0,[double]$gpu)}
    }catch{Write-Verbose "Resource probe unavailable. $_"}
}
function Get-EditionMean($Samples) {
    $avg=@{}
    foreach($k in 'CPU','RAM','Disk','GPU'){
        $sum=0.0
        foreach($s in $Samples){$sum+=$s[$k]}
        $avg[$k]=[math]::Round($sum/$Samples.Count,2)
    }
    $avg
}
function Get-EditionProjection($Load,$Baseline,$Learned,$Limits,[int]$Active){
    # Reserve for the mount, servicing and commit stages even if the
    # preceding export was cheap. Never take credit for negative deltas.
    $floor=@{CPU=8;RAM=6;Disk=10;GPU=1}
    $next=@{}
    $cost=@{}
    $blocked=@()
    foreach($k in $floor.Keys){
        $delta=if($Active){[math]::Max(0.0,($Load[$k]-$Baseline[$k])/$Active)}else{0.0}
        $cost[$k]=[math]::Round([math]::Max([double]$floor[$k],[math]::Max([double]$Learned[$k],$delta)),2)
        $next[$k]=[math]::Round($Load[$k]+$cost[$k],2)
        if($Load[$k] -ge $Limits[$k] -or ($Active -and $next[$k] -gt $Limits[$k])){$blocked+=$k}
    }
    [pscustomobject]@{Allow=(!$blocked.Count);Blocked=($blocked -join '+');Next=$next;Cost=$cost}
}
function Get-EditionStatus([string]$Path){
    try {
        $stream=[IO.File]::Open("$Path\stage.txt",'Open','Read',[IO.FileShare]'ReadWrite, Delete')
        try {
            $reader=[IO.StreamReader]::new($stream)
            try { $line=$reader.ReadLine() } finally { $reader.Dispose() }
        } finally { $stream.Dispose() }
    } catch [IO.IOException] { return 'starting' }
    if(!$line){return 'starting'}
    return $line
}
function Get-EditionStage([string]$Path){
    $line=Get-EditionStatus $Path
    if($line -eq 'starting'){return $line}
    if($line -match 'package (\d+)/'){return "package-$($Matches[1])"}
    if($line -match ' - (\w+)'){return $Matches[1]}
    'other'
}
function Get-EditionHistory($File){
    $history=@{}
    if(Test-Path -LiteralPath $File){
        try {
            $f=Get-Item -LiteralPath $File
            if($f.Length -lt 64KB -and $f.LastWriteTimeUtc -gt [datetime]::UtcNow.AddDays(-30)){
                foreach($row in Import-Csv -LiteralPath $File){
                    $entry=@{}
                    foreach($k in 'CPU','RAM','Disk','GPU'){
                        $v=[double]$row.$k
                        if(!($v -ge 0 -and $v -le 100)){throw 'Invalid history'}
                        $entry[$k]=$v
                    }
                    $history[$row.Stage]=$entry
                }
            }
        }catch{Write-Warning 'Ignoring invalid scheduling history.';return @{}}
    }
    $history
}
function Save-EditionHistory($File,$History){
    if(!$History.Count){return}
    try {
        $rows=foreach($k in $History.Keys){
            $v=$History[$k]
            [pscustomobject]@{Stage=$k;CPU=$v.CPU;RAM=$v.RAM;Disk=$v.Disk;GPU=$v.GPU}
        }
        $rows | Export-Csv -LiteralPath $File -NoTypeInformation -Encoding UTF8
    }catch{Write-Warning "Could not save scheduler profile. $_"}
}
