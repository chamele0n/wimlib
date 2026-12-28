# Shared by Windows benchmark and ISO entry points. Keep all settings
# local to the child process. Manual mode does not start PDH.
function New-WimPolicy($Bound,[int]$Limit,[string]$Filter,[string]$Engine) {
    $mode=$Profile
    if($Adaptive -and !$Bound.ContainsKey('Profile')){$mode='Balanced'}
    if($Adaptive -and $mode -eq 'Manual'){throw 'Choose -Adaptive or -Profile Manual.'}
    $enabled=$mode -ne 'Manual'
    if(!$enabled -and ($Bound.Keys -match '^(MaxThreads|MinThreads|Max(Cpu|Gpu|Ram|Vram)Percent|.*HighSamples|TuneSeconds|MonitorInterval|SteadyInterval|MemoryCooldownSec|MaxWorkerStep|RampPercent|DisableNvml|EmergencySamples|RecoverySamples|RecoveryCooldownSec|MinGainPercent|Reserve(Ram|Vram)GB)$')){
        throw 'Resource controls require -Adaptive or a non-manual profile.'
    }
    $caps=switch($mode){
        'Speed' {95,95,80,90}
        'Throughput' {95,95,75,85}
        'Background' {50,60,65,70}
        default {85,90,75,85}
    }
    $threads=$Limit
    if($enabled){
        if($MaxThreads){$threads=$MaxThreads}
        elseif(!$Bound.ContainsKey('Threads') -and !$Bound.ContainsKey('V7Threads')){
            $threads=[math]::Min(64,[Environment]::ProcessorCount)
        }
        if($Bound.ContainsKey('MinThreads') -and $MinThreads -gt $threads){throw 'MinThreads exceeds worker ceiling.'}
    }
    $vars=@{
        ADAPTIVE=[int]$enabled; MIN_THREADS=[math]::Min($MinThreads,$threads);MAX_THREADS=$threads
        MAX_STEP=$MaxWorkerStep;AGGRESSION=$RampPercent;STEADY=$SteadyInterval
        MEM_COOLDOWN=$MemoryCooldownSec;NVML=[int](!$DisableNvml);WARM_BATCH=0
        TUNE_SECONDS=$TuneSeconds;MONITOR_INTERVAL=$MonitorInterval;GAIN=$MinGainPercent
        EMERGENCY_SAMPLES=$EmergencySamples;RECOVERY_SAMPLES=$RecoverySamples;COOLDOWN=$RecoveryCooldownSec
        RESERVE_RAM=$ReserveRamGB*1024;RESERVE_VRAM=$ReserveVramGB*1024
        TILE_SIZE=$TileSize;TILE_THRESHOLD=$TileThreshold;DECODERS=$DecodeThreads;WARM=0
    }
    $i=0
    foreach($k in 'CPU','GPU','RAM','VRAM'){
        $p="Max$($k)Percent"
        $v="$($k)HighSamples"
        $vars["MAX_$k"]=if($Bound.ContainsKey($p)){$Bound[$p]}else{$caps[$i]}
        $vars["$($k)_SAMPLES"]=if($Bound.ContainsKey($v)){$Bound[$v]}else{$HighSamples}
        $i++
    }
    $fmt=if($mode -eq 'Speed'){'Tile'}else{'Compact'}
    $q=if($mode -eq 'Quality'){'Paired'}else{'Short'}
    $key=$null
    if($enabled -and !$NoProfileCache -and $env:LOCALAPPDATA){
        try {
            $adapters=@(Get-CimInstance Win32_VideoController -OperationTimeoutSec 2 -ErrorAction Stop |
                Sort-Object PNPDeviceID | ForEach-Object {"$($_.PNPDeviceID) $($_.DriverVersion)"})
            $key="V7.2|$env:PROCESSOR_IDENTIFIER|$([Environment]::ProcessorCount)|$($adapters -join ',')|$Engine|$Filter|$mode|$threads|$TileSize|$TileThreshold|$DecodeThreads"
        } catch {Write-Verbose "Profile cache disabled. $($_.Exception.Message)"}
    }
    [pscustomobject]@{Enabled=$enabled;Profile=$mode;Ceiling=$threads;Vars=$vars;CacheKey=$key;Quality=$q;Layout=$fmt}
}
function Set-WimPolicy($EnvMap,$Policy,[string]$Variant,[int]$Ceiling){
    foreach($k in $Policy.Vars.Keys){$EnvMap["WIMLIB_GPU_$k"]=[string]$Policy.Vars[$k]}
    $EnvMap['WIMLIB_GPU_MAX_THREADS']="$Ceiling"
    $EnvMap['WIMLIB_GPU_MIN_THREADS']=[string][math]::Min($Ceiling,[int]$Policy.Vars.MIN_THREADS)
    if($Policy.Enabled){
        # Read the OS rolling CPU sample before launching this child. If
        # unavailable the controller will learn from its own deltas.
        $EnvMap['WIMLIB_GPU_BASELINE']='-1'
        try{
            $base=Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -OperationTimeoutSec 2 -ErrorAction Stop
            if($null -ne $base -and $null -ne $base.PercentProcessorTime){
                $EnvMap['WIMLIB_GPU_BASELINE']=[string][int]$base.PercentProcessorTime
            }
        }catch{Write-Verbose 'CPU baseline unavailable. Starting at the minimum.'}
    }
    if(!$Policy.CacheKey){return}
    $controls=($Policy.Vars.Keys | Sort-Object | ForEach-Object {"$_=$($Policy.Vars[$_])"}) -join ','
    $identity="$($Policy.CacheKey)|$Variant|$Ceiling|$controls"
    $hash=[Security.Cryptography.SHA256]::Create()
    try{$id=[BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($identity))).Replace('-','')}finally{$hash.Dispose()}
    $file=Join-Path $env:LOCALAPPDATA "WimlibGPU\Profiles\$id.json"
    if(Test-Path -LiteralPath $file){
        try{
            $old=Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -ErrorAction Stop
            if((Get-Item -LiteralPath $file).LastWriteTimeUtc -gt [datetime]::UtcNow.AddDays(-30) -and $old.Key -eq $identity -and $old.Workers -ge $Policy.Vars.MIN_THREADS -and $old.Workers -le $Ceiling){
                $EnvMap['WIMLIB_GPU_WARM']=[string][int]$old.Workers
                if($old.Batch -gt 0){$EnvMap['WIMLIB_GPU_WARM_BATCH']=[string][int]$old.Batch}
            }
        }catch{Write-Verbose 'Ignoring unreadable tuning history.'}
    }
    [pscustomobject]@{File=$file;Key=$identity}
}

function Save-WimSamples([string]$Text,[string]$Root,[string]$Label,$Cache,[bool]$Verified) {
    $sequence=0
    $rows=@(foreach($line in ($Text -split '\r?\n')){
        if(!$line.StartsWith('[adaptive] tick=')){continue}
        $r=[ordered]@{Run=$Label;Pipeline=0;Main=$false;gpuSource='unknown';batch=0;previous=0}
        foreach($m in [regex]::Matches($line,'(\w+)=([^\s]+)')){$r[$m.Groups[1].Value]=$m.Groups[2].Value}
        if($r.tick -eq '1'){$sequence++}
        if(!$r.Pipeline){$r.Pipeline=$sequence}
        [pscustomobject]$r
    })
    if(!$rows.Count){Write-Warning "No adaptive samples for $Label. Check version, GPU availability and duration.";return}
    # The last pipeline may be a small single-thread metadata job.
    $groups=@($rows | Group-Object Pipeline | Sort-Object {($_.Group | ForEach-Object {[double]$_.MiBps} | Measure-Object -Sum).Sum} -Descending)
    $main=@($groups[0].Group)
    foreach($row in $main){$row.Main=$true}
    $rows | Export-Csv -NoTypeInformation -Encoding UTF8 -Append -LiteralPath "$Root\Adaptive-Telemetry.csv"
    $events=@($rows | Where-Object action -notin 'sample','hold','pending','stable')
    if($events.Count){$events | Export-Csv -NoTypeInformation -Encoding UTF8 -Append -LiteralPath "$Root\Adaptive-Decisions.csv"}
    $pipelines=foreach($group in $groups){
        $last=$group.Group[-1]
        $rates=@($group.Group | ForEach-Object {[double]$_.MiBps})
        $gpu=@($group.Group | ForEach-Object {[double]$_.gpu} | Where-Object {$_ -ge 0})
        $gpuAvg=if($gpu.Count){[math]::Round(($gpu | Measure-Object -Average).Average,1)}else{'N/A'}
        [pscustomobject]@{Run=$Label;Pipeline=$last.Pipeline;Main=$last.Main;Samples=$rates.Count
            MeanMiBps=[math]::Round(($rates|Measure-Object -Average).Average,2)
            GPU=$gpuAvg;GpuSamples=$gpu.Count;Sources=(($group.Group.gpuSource|Sort-Object -Unique) -join '+')
            Workers=$last.workers;Lanes=$last.lanes;Decode=$last.decode;Batch=$last.batch}
    }
    $pipelines | Export-Csv -NoTypeInformation -Encoding UTF8 -Append -LiteralPath "$Root\Adaptive-Pipelines.csv"
    $p=@($pipelines)[0]
    Write-Host ("Adaptive {0} | main {1}/{2} samples | {3:N1} MiB/s mean | GPU {4} ({5}) | final workers {6}, lanes {7}, decode {8}, batch {9}" -f $Label,$main.Count,$rows.Count,$p.MeanMiBps,$p.GPU,$p.Sources,$p.Workers,$p.Lanes,$p.Decode,$p.Batch)
    if(!$p.GpuSamples){Write-Warning 'No valid GPU reading. Inspect [adaptive] counter and nvml lines in the export log.'}
    if(!$Cache -or !$Verified){return}
    $valid=@($main | Where-Object { [double]$_.MiBps -gt 0 -and $_.action -in 'stable','hold','accepted' -and $_.previous -eq $_.workers })
    if($valid.Count -lt 8){return}
    try{
        $best=$valid | Group-Object workers,batch | Where-Object Count -ge 3 | ForEach-Object {
            $rates=@($_.Group | ForEach-Object {[double]$_.MiBps} | Sort-Object)
            $mid=[int][math]::Floor($rates.Count/2)
            [pscustomobject]@{Workers=[int]$_.Group[0].workers;Batch=[int]$_.Group[0].batch
                Rate=($rates[$mid]+$rates[($rates.Count-1-$mid)])/2}
        } | Sort-Object Rate -Descending | Select-Object -First 1
        if($best){
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Cache.File))
            [pscustomobject]@{Key=$Cache.Key;Workers=$best.Workers;Batch=$best.Batch;MiBps=$best.Rate} |
                ConvertTo-Json | Set-Content -Encoding UTF8 -LiteralPath $Cache.File
        }
    }catch{Write-Warning "Tuning cache skipped. $($_.Exception.Message)"}
}
