# Parent is the only writer of capture grants. Workers close the lease by
# publishing capture.done or exiting. Each capture writes a private WIM.
function Select-CaptureEngine($Config,$Load,$Leases,$Rates){
    $allowed=@()
    $gpu=@($Leases|Where-Object Engine -eq 'GPU')
    $cpu=@($Leases|Where-Object Engine -eq 'CPU')
    $limits=$Config.Limits
    if(!$Load){
        if($Leases.Count){return 'Wait'}
        if($Config.Engine -eq 'GPU'){return 'GPU'}
        return 'CPU'
    }
    if($Load.RAM -ge $limits.RAM -or $Load.CPU -ge $limits.CPU -or $Load.Disk -ge $limits.Disk){return 'Wait'}
    if($Leases.Count -and ($Load.RAM+6 -gt $limits.RAM -or $Load.Disk+10 -gt $limits.Disk -or $Load.CPU+12 -gt $limits.CPU)){return 'Wait'}
    if($Config.Engine -ne 'CPU' -and $gpu.Count -lt $Config.MaxGpu -and $Load.GPU -lt $limits.GPU){
        $allowed+='GPU'
    }
    if($Config.Engine -ne 'GPU' -and $cpu.Count -lt $Config.MaxCpu){$allowed+='CPU'}
    if(!$allowed.Count){return 'Wait'}
    if($Rates.ContainsKey('GPU') -and $Rates.ContainsKey('CPU')){
        if($allowed.Count -eq 2 -and $Rates.CPU -lt $Rates.GPU){return 'CPU'}
        if($Config.Engine -eq 'Auto' -and $allowed[0] -eq 'CPU' -and $gpu.Count -and $Load.GPU -lt $limits.GPU){
            $remaining=($gpu|ForEach-Object {$Rates.GPU-$_.Clock.Elapsed.TotalSeconds}|Measure-Object -Minimum).Minimum
            if($remaining -gt 0 -and $remaining+$Rates.GPU -lt $Rates.CPU){return 'Wait'}
        }
    }
    $allowed[0]
}
function Update-CaptureQueue($Running,$State,$Load){
    $leases=@()
    $ready=@()
    foreach($item in $Running.Values){
        if($item.Lease){
            if(Test-Path -LiteralPath "$($item.Path)\capture.done"){
                $done=Get-Content -LiteralPath "$($item.Path)\capture.done" -Raw|ConvertFrom-Json
                if($done.Engine -in 'GPU','CPU'){$State.Rates[$done.Engine]=[double]$done.Seconds}
                $item.Lease=$null
                $item.Finished=$true
            }else{$leases+=$item.Lease}
        }elseif(!$item.Finished -and (Test-Path -LiteralPath "$($item.Path)\capture.ready")){
            $ready+=$item
        }
    }
    if(!$ready.Count){return}
    if($leases.Count -and $State.Since.Elapsed.TotalSeconds -lt 6){return}
    $next=$ready|Sort-Object { (Get-Item -LiteralPath "$($_.Path)\capture.ready").LastWriteTimeUtc }|Select-Object -First 1
    $cfg=$next.Request.Capture
    $engine=Select-CaptureEngine $cfg $Load $leases $State.Rates
    $record=[ordered]@{UTC=[datetime]::UtcNow.ToString('o');Source=$next.Request.SourceIndex;Decision=$engine;OtherCaptures=$leases.Count;GpuEstimate=$State.Rates['GPU'];CpuEstimate=$State.Rates['CPU']}
    foreach($key in 'CPU','GPU','Disk','RAM'){if($Load){$record[$key]=$Load[$key]}}
    [pscustomobject]$record|Export-Csv "$($next.Path)\CaptureDecisions.csv" -Append -NoTypeInformation -Force
    if($engine -eq 'Wait'){return}
    $threads=if($engine -eq 'CPU'){$cfg.CpuThreads}else{$cfg.Threads}
    Write-Step "Index $($next.Request.SourceIndex) granted $engine capture with $threads threads. Other captures active $($leases.Count)."
    $next.Lease=@{Engine=$engine;Clock=[Diagnostics.Stopwatch]::StartNew()}
    $State.Since.Restart()
    @{Engine=$engine;Threads=$threads}|ConvertTo-Json|Set-Content -LiteralPath "$($next.Path)\grant.tmp" -Encoding UTF8
    Move-Item -LiteralPath "$($next.Path)\grant.tmp" -Destination "$($next.Path)\grant.json"
}
