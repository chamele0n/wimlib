#Requires -Version 5.1
# Test a local install.wim or the sources\install.wim on a mounted ISO.
# All outputs are new files in an isolated directory. No in-place servicing.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceWim,
    [string]$Exe="$PSScriptRoot\wimlib-1.14.5-gpu-v8.0-rc1-windows-x86_64-bin\wimlib-imagex.exe",
    [string]$V6Exe,
    [ValidateSet('Paired','Short','Legacy')][string[]]$Quality=@('Short'),
    [switch]$Adaptive,
    [ValidateSet('Manual','Speed','Balanced','Quality','Background','Throughput')][string]$Profile='Manual',
    [ValidateRange(1,64)][int]$MinThreads=4,
    [ValidateRange(1,64)][int]$MaxThreads,
    [ValidateRange(2,10)][int]$TuneSeconds=10,
    [ValidateRange(2,60)][int]$MonitorInterval=10,
    [ValidateRange(2,120)][int]$SteadyInterval=15,
    [ValidateRange(1,8)][int]$MaxWorkerStep=8,
    [ValidateRange(25,150)][int]$RampPercent=100,
    [ValidateRange(1,120)][int]$MemoryCooldownSec=15,
    [switch]$DisableNvml,
    [ValidateRange(10,100)][int]$MaxCpuPercent,
    [ValidateRange(10,100)][int]$MaxGpuPercent,
    [ValidateRange(10,100)][int]$MaxRamPercent,
    [ValidateRange(10,100)][int]$MaxVramPercent,
    [ValidateRange(2,60)][int]$HighSamples=3,
    [ValidateRange(2,60)][int]$CpuHighSamples,
    [ValidateRange(2,60)][int]$GpuHighSamples,
    [ValidateRange(2,60)][int]$RamHighSamples,
    [ValidateRange(2,60)][int]$VramHighSamples,
    [ValidateRange(2,60)][int]$EmergencySamples=2,
    [ValidateRange(2,60)][int]$RecoverySamples=5,
    [ValidateRange(1,120)][int]$RecoveryCooldownSec=10,
    [ValidateRange(0,50)][int]$MinGainPercent=3,
    [ValidateRange(0,1024)][int]$ReserveRamGB=0,
    [ValidateRange(0,1024)][int]$ReserveVramGB=0,
    [ValidateRange(1,16)][int]$DecodeThreads=4,
    [switch]$AdaptiveVerify,
    [switch]$OverlapVerify,
    [switch]$GpuParse,
    [ValidateRange(1,16)][int]$VerifyThreads=4,
    [ValidateSet('64','128','256')][int]$TileSize=128,
    [ValidateRange(0,100)][int]$TileThreshold=35,
    [switch]$NoProfileCache,
    [ValidateSet('Compact','Dense','Tile','Adaptive')][string[]]$Layout=@('Compact'),
    [ValidateSet('OpenCL','CUDA')][string]$Backend='OpenCL',
    [switch]$FastParser,
    [switch]$ParallelDecode,
    [switch]$ScalarParser,
    [switch]$Avx2Parser,
    [switch]$GpuRank,
    [switch]$ExploreWorkers,
    [ValidateRange(1,4)][int]$ResultBuffers=1,
    [switch]$ReadAhead,
    [switch]$FullValidation,
    [switch]$AutoTune,
    [switch]$Telemetry,
    [switch]$PublishCounters,
    [switch]$LiveMetrics,
    [switch]$CpuOnly,
    [switch]$ResidentVerify,
    [ValidateSet(1,2,4,8)][int]$VerifyQueueDepth=8,
    [switch]$PipelineIntegrity=$true,
    [switch]$CpuVerify,
    [switch]$GpuPreset,
    [switch]$AutoVerify,
    [ValidateSet(256,512,1024)][int]$ResidentLimitKiB=256,
    [ValidateRange(10,90)][int]$VerifyDutyPercent=70,
    [switch]$CrossCheck,
    [ValidateRange(1,4)][int]$IntegrityThreads=4,
    [switch]$VerifyOnly,
    [switch]$PackOffsets,
    [switch]$PruneRuns,
    [switch]$PrefetchParser,
    [switch]$PrioritizeOutput,
    [ValidateSet(8,16,32,64,128,256)][int]$DecodeBatch=16,
    [ValidateSet(8,16,32,64,128,256)][int]$VerifyBatch=16,
    [string]$WorkRoot=$env:TEMP,
    [ValidatePattern('^(all|[1-9][0-9]*)$')][string]$Index='all',
    [ValidateRange(1,64)][int]$Threads=12,
    [ValidateRange(1,20)][int]$Iterations=1,
    [ValidateRange(1,128)][int]$QueueDepth=8,
    [ValidateRange(1,256)][int]$WorkChunks=4,
    [ValidateRange(1,2048)][int]$BatchChunks=64,
    [ValidateRange(1,3)][int]$Buffers=3,
    [string]$Device='Auto',
    [switch]$GpuFirst,
    [switch]$KeepOutputs
)
$ErrorActionPreference='Stop'
if($CpuVerify -and ($ResidentVerify -or $AutoVerify -or $CrossCheck)){throw 'CpuVerify conflicts with GPU verification.'}
if($GpuPreset){
    if(!$CpuVerify -and !$CrossCheck -and !$ResidentVerify){$AutoVerify=$true}
    if(!$CpuVerify -and !$PSBoundParameters.ContainsKey('AdaptiveVerify')){$AdaptiveVerify=$true}
    if($CpuOnly -or $Backend -ne 'OpenCL' -or $AutoTune -or $Profile -in 'Speed','Quality'){throw 'GpuPreset requires OpenCL Short Compact.'}
    $GpuRank=$true
    $GpuParse=$true
    $Quality=@('Short')
    $Layout=@('Compact')
    if(!$PSBoundParameters.ContainsKey('Threads')){$Threads=[math]::Min(20,[Environment]::ProcessorCount)}
    if(!$PSBoundParameters.ContainsKey('ParallelDecode')){$ParallelDecode=$true}
    if(!$PSBoundParameters.ContainsKey('DecodeBatch')){$DecodeBatch=64}
    if(!$PSBoundParameters.ContainsKey('VerifyBatch')){$VerifyBatch=64}
    if(!$PSBoundParameters.ContainsKey('VerifyThreads')){$VerifyThreads=8}
    if(!$PSBoundParameters.ContainsKey('OverlapVerify')){$OverlapVerify=$true}
}
if($AutoVerify -and ($CrossCheck -or $ResidentVerify)){throw 'Choose automatic selection or forced resident verification.'}
if($CrossCheck -or $AutoVerify){$ResidentVerify=$true}
if($CpuOnly -and ($ResidentVerify -or $V6Exe -or $AutoTune -or $GpuParse -or $GpuRank)){throw 'Conflicting CPU-only settings.'}
if($ResidentVerify -and $Backend -ne 'OpenCL'){throw 'Resident verification requires OpenCL.'}
function Read-VerificationStats([string]$text,[bool]$requested,$cache=$outputCache){
    $choicePath=$cache.Path
    $cachedCpu=$cache.Mode -eq 'CPU'
    $stats=[ordered]@{IntegrityThreads=$IntegrityThreads;TableCheckMs=0.0;ResidentRequested=$requested;ResidentStatus='CPU';GpuVerifiedPct=0;GpuVerifiedBytes=0L;ResidentUploadBytes=0L;ResidentDownloadBytes=0L;ResidentStreams=0L;RetryChunks=0L;Choice='CPU';CachedHint=$(if($requested){$cache.Mode}else{'None'});SampleMiB=0;HybridMiBps=0;CpuEstimateMiBps=0;ProbeCount=0;ProbeCpuMs=0;ProbeGpuMs=0;ConcurrentCpuMiB=0;GpuDecodeMs=0;GpuHashMs=0;GpuTransferMs=0;RecoveredEvents=0;MissingEvents=0;ResidentLimitKiB=$ResidentLimitKiB;VerifyDutyCap=$VerifyDutyPercent;QueueCeiling=$VerifyQueueDepth;PeakQueued=0;SubmittedBatches=0;ReorderedBatches=0;StolenMiB=0;PipelineIntegrity=[bool]$PipelineIntegrity}
    $table=[regex]::Match($text,'\[integrity\] check tableNs=(\d+)')
    if($table.Success){$stats.TableCheckMs=[math]::Round([long]$table.Groups[1].Value/1e6,3)}
    if($requested -and $cachedCpu){
        $stats.ResidentStatus='Cached CPU'
        $stats.Choice='cached-cpu'
        Write-Host 'Using the cached CPU verification choice.'
        return $stats
    }
    if($requested){
        $stats.ResidentStatus='CPU fallback'
        $counts=[regex]::Match($text,'\[resident\] streams=(\d+) verified=(\d+) crosscheck=(\d+) failed=(\d+)')
        $traffic=[regex]::Match($text,'\[resident\] batches=\d+ decoded=\d+ uploaded=(\d+) downloaded=(\d+) retried=(\d+)')
        if($counts.Success){
            $stats.ResidentStreams=[long]$counts.Groups[1].Value
            $stats.GpuVerifiedBytes=[long]$counts.Groups[2].Value
            $total=[regex]::Match($text,'\[resident\] streams=.*totalBytes=(\d+)')
            if($total.Success -and [long]$total.Groups[1].Value -gt 0){
                $stats.GpuVerifiedPct=[math]::Round(100.0*$stats.GpuVerifiedBytes/[long]$total.Groups[1].Value,2)
            }
            if($stats.GpuVerifiedBytes){
                $stats.ResidentStatus=if($counts.Groups[4].Value -eq '1'){'Device error'}elseif($counts.Groups[3].Value -eq '1'){'Crosscheck'}else{'GPU assisted'}
            }
        }
        if($traffic.Success){
            $stats.ResidentUploadBytes=[long]$traffic.Groups[1].Value
            $stats.ResidentDownloadBytes=[long]$traffic.Groups[2].Value
            $stats.RetryChunks=[long]$traffic.Groups[3].Value
        }
        $queue=[regex]::Match($text,'\[resident-queue\] peak=(\d+) submitted=(\d+) reordered=(\d+) stolenBytes=(\d+)')
        if($queue.Success){
            $stats.PeakQueued=[int]$queue.Groups[1].Value
            $stats.SubmittedBatches=[long]$queue.Groups[2].Value
            $stats.ReorderedBatches=[long]$queue.Groups[3].Value
            $stats.StolenMiB=[math]::Round([double]$queue.Groups[4].Value/1MB,2)
            Write-Host "Peak queues $($stats.PeakQueued) | submitted $($stats.SubmittedBatches) | reordered $($stats.ReorderedBatches) | CPU took $($stats.StolenMiB) MiB"
        }
        $decision=[regex]::Match($text,'\[resident-choice\] mode=(\w+) samples=(\d+) cpuNs=(\d+) gpuNs=(\d+) concurrentBytes=(\d+)')
        if($decision.Success){
            $stats.Choice=$decision.Groups[1].Value
            $stats.ProbeCount=[int]$decision.Groups[2].Value
            $stats.ProbeCpuMs=[math]::Round([double]$decision.Groups[3].Value/1e6,3)
            $stats.ProbeGpuMs=[math]::Round([double]$decision.Groups[4].Value/1e6,3)
            $stats.ConcurrentCpuMiB=[math]::Round([double]$decision.Groups[5].Value/1MB,2)
            if($AutoVerify -and $stats.Choice -eq 'cpu'){$stats.ResidentStatus='Auto CPU'}
        }
        $stages=[regex]::Match($text,'\[resident-profile\] gpuDecodeNs=(\d+) gpuHashNs=(\d+) gpuTransferNs=(\d+) missing=(\d+)(?: recovered=(\d+))?')
        if($stages.Success){
            $stats.GpuDecodeMs=[math]::Round([double]$stages.Groups[1].Value/1e6,3)
            $stats.GpuHashMs=[math]::Round([double]$stages.Groups[2].Value/1e6,3)
            $stats.GpuTransferMs=[math]::Round([double]$stages.Groups[3].Value/1e6,3)
            $stats.MissingEvents=[long]$stages.Groups[4].Value
            $stats.RecoveredEvents=[long]$stages.Groups[5].Value
        }
        $policyLog=[regex]::Match($text,'\[verify-policy\] warm=\d+ measuredBytes=(\d+)')
        if($policyLog.Success){
            $stats.SampleMiB=[math]::Round([double]$policyLog.Groups[1].Value/1MB,3)
            if($stats.ProbeGpuMs -gt 0 -and $stats.ProbeCpuMs -gt 0){
                $stats.HybridMiBps=[math]::Round(1000*$stats.SampleMiB/$stats.ProbeGpuMs,2)
                $stats.CpuEstimateMiBps=[math]::Round(1000*$stats.SampleMiB/$stats.ProbeCpuMs,2)
                Write-Host "Sampled $($stats.SampleMiB) MiB | hybrid $($stats.HybridMiBps) MiB/s | CPU estimate $($stats.CpuEstimateMiBps) MiB/s"
            }
        }
        if($stats.MissingEvents){Write-Warning "Incomplete GPU timings. Check [resident-event] in verification stderr."}
        if($choicePath -and $stats.ProbeCount -ge 3 -and $stats.RetryChunks -eq 0 -and
           $stats.ProbeCpuMs -gt 0 -and $stats.ProbeGpuMs -gt 0 -and $stats.SampleMiB -ge 16){
            $hint=if($stats.ResidentStatus -eq 'Auto CPU' -and $stats.ProbeGpuMs -gt 1.15*$stats.ProbeCpuMs){'CPU'}
                elseif($stats.Choice -eq 'hybrid' -and $stats.ResidentStatus -eq 'GPU assisted' -and $stats.ProbeCpuMs -gt 1.03*$stats.ProbeGpuMs){'Hybrid'}
            if($hint){
                try{
                    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($choicePath))
                    [IO.File]::WriteAllText($choicePath,$hint)
                }catch{Write-Verbose "Verification cache skipped. $_"}
            }
        }
        Write-Host "Choice $($stats.Choice) | GPU ms decode $($stats.GpuDecodeMs) hash $($stats.GpuHashMs) transfer $($stats.GpuTransferMs) | concurrent CPU $($stats.ConcurrentCpuMiB) MiB"
        if($stats.ResidentStatus -in 'CPU fallback','Device error'){
            Write-Warning 'Incomplete or missing resident verification. Check the verify stderr log.'
            if($CrossCheck){throw 'Cross-check requires successful GPU coverage.'}
        }
        Write-Host ("{0} | GPU verified {1:N2} MiB ($($stats.GpuVerifiedPct)%) across {2} streams | returned {3:N1} KiB | CPU retry chunks {4}" -f $stats.ResidentStatus,($stats.GpuVerifiedBytes/1MB),$stats.ResidentStreams,($stats.ResidentDownloadBytes/1KB),$stats.RetryChunks)
    }
    return $stats
}

. "$PSScriptRoot\WimAdaptive.ps1"
$policy=New-WimPolicy $PSBoundParameters ([int]@($Threads)[0]) $Device $Backend
if($policy.Enabled){
    if(!$PSBoundParameters.ContainsKey('Layout')){$Layout=$policy.Layout}
    if(!$PSBoundParameters.ContainsKey('Quality')){$Quality=$policy.Quality}
    if($MaxThreads -or !$PSBoundParameters.ContainsKey('Threads')){$Threads=$policy.Ceiling}
    Write-Host "V8.0-rc1 adaptive $($policy.Profile), ceiling $Threads. Samples every second."
}
if($Quality -contains 'Paired' -and !$PSBoundParameters.ContainsKey('Layout')){$Layout='Compact'}
if($PublishCounters){
    $LiveMetrics=$true
    . "$PSScriptRoot\WimPerfMon.ps1"
    Initialize-WimPublisher
}
if($GpuParse -and ($Backend -ne 'OpenCL' -or ($Quality -join ',') -ne 'Short' -or ($Layout -join ',') -ne 'Compact')){throw 'Use -GpuParse with OpenCL Short Compact.'}
if($Avx2Parser -and $ScalarParser){throw 'Choose one parser.'}
if($GpuRank -and ($Backend -ne 'OpenCL' -or ($Quality -join ',') -ne 'Short' -or ($Layout -join ',') -ne 'Compact')){
    throw 'Use -GpuRank with OpenCL Short Compact.'
}
if($PackOffsets -and ($Backend -ne 'OpenCL' -or ($Quality -join ',') -ne 'Short' -or ($Layout -join ',') -ne 'Compact')){
    throw 'Use -PackOffsets with OpenCL, Short and Compact only.'
}
if($policy.Enabled -and $AutoTune){throw 'Use the fixed grid or live tuning separately.'}
if($policy.Enabled -and !$PSBoundParameters.ContainsKey('ParallelDecode')){$ParallelDecode=$true}
if($Telemetry){
    $smi=(Get-Command nvidia-smi.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
$src=Get-Item -LiteralPath $SourceWim
if($src.PSIsContainer -or $src.Extension -ne '.wim'){throw 'Supply a single, standalone .wim file.'}
function Resolve-WimProgram([string]$Path) {
    $item=Get-Item -LiteralPath $Path
    if($item -isnot [IO.FileInfo]){throw "Expected a wimlib-imagex executable at $Path"}
    return $item.FullName
}
$v7=Resolve-WimProgram $Exe
if($V6Exe){
    $V6Exe=Resolve-WimProgram $V6Exe
    if($V6Exe -eq $v7){throw 'Select separate V6 and V7 executables.'}
}
# Read once so every iteration of one invocation uses the same policy.
$sourceCache=@{Path=$null;Mode='Cold'}
$outputCache=@{Path=$null;Mode='Cold'}
if($AutoVerify -and !$NoProfileCache -and $env:LOCALAPPDATA -and ($VerifyOnly -or ($Quality.Count -eq 1 -and $Layout.Count -eq 1 -and !$AutoTune))){
    try{
        $adapters=@(Get-CimInstance Win32_VideoController -OperationTimeoutSec 2 -ErrorAction Stop |
            Sort-Object PNPDeviceID | ForEach-Object {"$($_.PNPDeviceID) $($_.DriverVersion)"})
        if(!$adapters.Count){throw 'No adapter identity'}
        $key="V8.0-rc1|$env:PROCESSOR_IDENTIFIER|$($adapters -join ',')|$Device|$($src.FullName)|$($src.Length)|$($src.LastWriteTimeUtc.Ticks)|$VerifyOnly|$Index|$Quality|$Layout|$GpuRank|$GpuParse|$VerifyThreads|$VerifyBatch|$VerifyQueueDepth|$VerifyDutyPercent|$ResidentLimitKiB|$ParallelDecode|$AdaptiveVerify|$OverlapVerify|$DisableNvml|$Profile|$MaxGpuPercent|$PipelineIntegrity|$((Get-Item -LiteralPath $v7).LastWriteTimeUtc.Ticks)"
        $key+="|$Threads|$BatchChunks|$QueueDepth|$WorkChunks|$MaxRamPercent|$MaxVramPercent|$MaxCpuPercent|$GpuHighSamples|$HighSamples|$($v7)"
        foreach($role in 'Source','Output'){
            $hash=[Security.Cryptography.SHA256]::Create()
            try{$id=[BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes("$key|$role"))).Replace('-','')}finally{$hash.Dispose()}
            $entry=if($role -eq 'Source'){$sourceCache}else{$outputCache}
            $entry.Path=Join-Path $env:LOCALAPPDATA "WimlibGPU\Profiles\verify79-$id.txt"
            if((Test-Path -LiteralPath $entry.Path -PathType Leaf) -and (Get-Item -LiteralPath $entry.Path).LastWriteTimeUtc -gt [datetime]::UtcNow.AddDays(-1)){
                $hint=[IO.File]::ReadAllText($entry.Path)
                if($hint -in 'CPU','Hybrid'){$entry.Mode=$hint}
            }
        }
    }catch{Write-Verbose "Verification cache unavailable. $_"}
}
$depth=$QueueDepth
$base=Get-Item -LiteralPath $WorkRoot
if(!$base.PSIsContainer -or $base.FullName -notmatch '^[a-z]:\\'){throw 'Choose an existing local work directory.'}
$drive=[IO.DriveInfo]::new([IO.Path]::GetPathRoot($base.FullName))
if($drive.DriveFormat -eq 'FAT32'){throw 'Choose a work volume that supports large WIMs.'}
$root=Join-Path $base.FullName ('WimReal-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
Write-Host "Logs and CSV in $root"
function Invoke-WimTestStep([string]$Label,[string[]]$Options,[ValidateNotNullOrEmpty()][string]$Program=$v7) {
    Write-Host "Running $Label..."
    # Paths are canonical filenames. Windows filenames cannot contain double quotes.
    $gpu=$Label -like 'GPU-*-export'
    $p=[Diagnostics.Process]::new()
    $p.StartInfo.FileName=$Program
    $p.StartInfo.WorkingDirectory=$root
    $p.StartInfo.UseShellExecute=$false
    $p.StartInfo.CreateNoWindow=$true
    $p.StartInfo.RedirectStandardOutput=$true
    $p.StartInfo.RedirectStandardError=$true
    $p.StartInfo.Arguments=($Options | ForEach-Object { '"'+$_+'"' }) -join ' '
    $envs=$p.StartInfo.EnvironmentVariables
    foreach($key in @($envs.Keys)){if($key -like 'WIMLIB_GPU*'){$envs.Remove($key)}}
    $envs['WIMLIB_GPU']=([int]$gpu).ToString()
    if($Device -ne 'Auto' -or $Program -eq $v7){$envs['WIMLIB_GPU_DEVICE']=$Device}
    $envs['WIMLIB_GPU_METRICS']='1'
    $phase=if($Label -like 'source*-verify'){1}elseif($Label -like '*-info'){2}elseif($Label -like '*-verify'){5}elseif($gpu){4}else{3}
    $observe=$LiveMetrics -and $Program -eq $v7
    if($session74){$session74.Begin($phase)}
    if($observe){$envs['WIMLIB_GPU_LIVE']='1'}
    $checking=$phase -in 1,5
    if($Program -eq $v7){
        $envs['WIMLIB_GPU_PIPE_INTEGRITY']="$([int][bool]$PipelineIntegrity)"
        $envs['WIMLIB_GPU_INTEGRITY_THREADS']="$IntegrityThreads"
        $cache=if($phase -eq 1){$sourceCache}else{$outputCache}
        if($ResidentVerify -and $cache.Mode -ne 'CPU' -and $checking -and ($VerifyOnly -or $Label -eq 'source-gpu-verify' -or ($Label -like 'GPU-*-verify' -and $Label -notlike 'GPU-V6-*'))){
            $envs['WIMLIB_GPU_RESIDENT']='1'
            $envs['WIMLIB_GPU_VERIFY_WARM']="$([int]($cache.Mode -eq 'Hybrid'))"
            $envs['WIMLIB_GPU_VERIFY_QUEUES']="$VerifyQueueDepth"
            $envs['WIMLIB_GPU_NVML']="$([int](!$DisableNvml))"
            $envs['WIMLIB_GPU_VERIFY_CHOOSE']="$([int][bool]$AutoVerify)"
            $envs['WIMLIB_GPU_RESIDENT_KIB']="$ResidentLimitKiB"
            $envs['WIMLIB_GPU_VERIFY_BALANCED']="$([int]($Profile -ne 'Throughput'))"
            $envs['WIMLIB_GPU_VERIFY_DUTY']="$VerifyDutyPercent"
            foreach($k in 'MAX_GPU','MAX_RAM','MAX_VRAM','GPU_SAMPLES','RAM_SAMPLES','VRAM_SAMPLES'){
                $envs["WIMLIB_GPU_$k"]=[string]$policy.Vars[$k]
            }
            if(!$MaxGpuPercent -and $Profile -eq 'Manual'){$envs['WIMLIB_GPU_MAX_GPU']='85'}
            $envs['WIMLIB_GPU_CROSSCHECK']="$([int][bool]$CrossCheck)"
        }
        if($CpuOnly -and $policy.Enabled -and $phase -eq 3){
            $script:runCache=Set-WimPolicy $envs $policy "cpu-$ParallelDecode-$DecodeBatch-$Index" $n
            $envs['WIMLIB_GPU_CPU_ADAPTIVE']='1'
            $envs['WIMLIB_GPU_EXPLORE']="$([int][bool]$ExploreWorkers)"
        }
    }
    if($checking -and $Program -eq $v7){
        $envs['WIMLIB_GPU_VERIFY_AUTO']="$([int]$AdaptiveVerify.IsPresent)"
        $envs['WIMLIB_GPU_OVERLAP']="$([int]$OverlapVerify.IsPresent)"
        $envs['WIMLIB_GPU_READ_AHEAD']="$([int]$OverlapVerify.IsPresent)"
        foreach($k in 'MAX_CPU','MAX_RAM'){$envs["WIMLIB_GPU_$k"]=[string]$policy.Vars[$k]}
    }
    if(($ParallelDecode -or ($checking -and ($OverlapVerify -or $AdaptiveVerify))) -and $Program -eq $v7 -and $Label -match '-(export|verify)$'){
        $envs['WIMLIB_GPU_PARALLEL_DECODE']='1'
        $envs['WIMLIB_GPU_DECODE_BATCH']=if($phase -in 1,5){"$VerifyBatch"}else{"$DecodeBatch"}
        $envs['WIMLIB_GPU_DECODERS']=if($Label -like '*-verify'){"$VerifyThreads"}else{"$DecodeThreads"}
    }
    if($gpu){
        if($mode -ne 'V6'){
            $script:runCache=Set-WimPolicy $envs $policy "real-$format-$choice-$BatchChunks-$Buffers-$depth-$WorkChunks-$FastParser-$ParallelDecode-$ScalarParser-$FullValidation-$ReadAhead-$Index-$PackOffsets-$PruneRuns-$PrefetchParser-$PrioritizeOutput-$DecodeBatch-$ResultBuffers-$GpuRank-$Avx2Parser-$ExploreWorkers-$GpuParse" $n
            $envs['WIMLIB_GPU_RESULTS']="$([int]$ResultBuffers)"
            $envs['WIMLIB_GPU_RANK']="$([int]$GpuRank.IsPresent)"
            $envs['WIMLIB_GPU_AVX2']="$([int]$Avx2Parser.IsPresent)"
            $envs['WIMLIB_GPU_EXPLORE']="$([int]$ExploreWorkers.IsPresent)"
            $envs['WIMLIB_GPU_PARSE']="$([int]$GpuParse.IsPresent)"
            $envs['WIMLIB_GPU_BACKEND']=$Backend
            $envs['WIMLIB_GPU_PACK15']="$([int]$PackOffsets.IsPresent)"
            $envs['WIMLIB_GPU_PRUNE']="$([int]$PruneRuns.IsPresent)"
            $envs['WIMLIB_GPU_PREFETCH']="$([int]$PrefetchParser.IsPresent)"
            $envs['WIMLIB_GPU_ORDERED']="$([int]$PrioritizeOutput.IsPresent)"
            $envs['WIMLIB_GPU_LAYOUT']=$format
            $envs['WIMLIB_GPU_FAST']="$([int]$FastParser.IsPresent)"
        }
        $envs['WIMLIB_GPU_QUALITY']=@{paired='Paired';short='Short';legacy='Legacy'}[$choice]
        $envs['WIMLIB_GPU_SCALAR']="$([int]$ScalarParser.IsPresent)"
        $envs['WIMLIB_GPU_READ_AHEAD']="$([int]$ReadAhead.IsPresent)"
        $envs['WIMLIB_GPU_FULL']="$([int]$FullValidation.IsPresent)"
    }
    $envs['WIMLIB_GPU_QUEUE']="$depth"
    $envs['WIMLIB_GPU_WORK']="$WorkChunks"
    $envs['WIMLIB_GPU_BATCH']="$BatchChunks"
    $envs['WIMLIB_GPU_SLOTS']="$Buffers"
    $monitor=$null
    try {
        if($Telemetry -and $smi -and ($checking -or $Label -like '*-export')){
            $monitor=Start-Process -WindowStyle Hidden -FilePath $smi -PassThru -ArgumentList @(
                '--query-gpu=timestamp,index,name,utilization.gpu,memory.used,power.draw',
                '--format=csv,nounits','-lms','500'
            ) -RedirectStandardOutput "$root\$Label-nvidia.csv" -RedirectStandardError "$root\$Label-nvidia.err"
        }
        if (!$p.Start()) {throw "Failed to start $Program"}
        $out=$p.StandardOutput.ReadToEndAsync()
        if($session74 -and $observe){
            $err=$session74.Read($p.StandardError)
        }else{$err=$p.StandardError.ReadToEndAsync()}
        # Return to PowerShell often enough to process a pipeline stop.
        $confirmed=$false
        while (!$p.WaitForExit(100)) {
            if($session74 -and !$confirmed -and $session74.Samples -gt 0){
                $confirmed=$true
                Write-Host "PerfMon receiving $Label samples (phase $phase)."
            }
        }
        $seconds=($p.ExitTime - $p.StartTime).TotalSeconds
        [IO.File]::WriteAllText("$root\$Label.out",$out.GetAwaiter().GetResult())
        $stderr=$err.GetAwaiter().GetResult()
        [IO.File]::WriteAllText("$root\$Label.err",$stderr)
        if($observe){
            $snapshots=@(foreach($line in $stderr.Replace([string][char]0,'') -split '\r?\n'){
                if($line -notmatch '\[live\] ms='){continue}
                $snap=[ordered]@{Step=$Label;Phase=$phase}
                foreach($pair in [regex]::Matches($line,'(\w+)=([^\s]+)')){$snap[$pair.Groups[1].Value]=$pair.Groups[2].Value}
                [pscustomobject]$snap
            })
            if($snapshots.Count){
                $snapshots | Export-Csv -LiteralPath "$root\Live.csv" -Append -NoTypeInformation -Encoding UTF8
                if($session74){Write-Host "PerfMon $Label published $($session74.Samples) samples."}
            }else{Write-Warning "No native observations for $Label. Check the V8.0-rc1 build."}
            if($session74 -and $session74.Error){Write-Warning "Counter write failed. $($session74.Error)"}
        }
        if ($p.ExitCode -ne 0){throw "$Label failed with exit $($p.ExitCode). See $root\$Label.err"}
        return $seconds
    } finally {
        # Only the native child started by this invocation is ours to stop.
        try {
            if (!$p.HasExited) {
                $p.Kill()
                [void]$p.WaitForExit(3000)
            }
        } catch [InvalidOperationException] {
            # Never started, or it exited between HasExited and Kill.
        } finally {
            $p.Dispose()
            if($monitor){
                try{
                    if(!$monitor.HasExited){$monitor.Kill();[void]$monitor.WaitForExit(3000)}
                    elseif($monitor.ExitCode){Write-Warning "NVIDIA sampling failed. See $Label-nvidia.err"}
                }catch [InvalidOperationException]{}finally{$monitor.Dispose()}
            }
        }
    }
}


function Get-MedianValue($values){
    $sorted=@($values | Sort-Object)
    $hi=[int][math]::Floor($sorted.Count/2)
    $lo=[int][math]::Floor(($sorted.Count-1)/2)
    [math]::Round(($sorted[$lo]+$sorted[$hi])/2.0,3)
}

$session74=$null
try{
if($PublishCounters){
    $instance74="wim-$PID-"+[guid]::NewGuid().ToString('N').Substring(0,6)
    $session74=New-WimPublisher $instance74
}
if($VerifyOnly){
    $timings=foreach($trial in 1..$Iterations){
        $step="source-$trial-verify"
        $elapsed=Invoke-WimTestStep $step @('verify',$src.FullName)
        $raw=[IO.File]::ReadAllText("$root\$step.err").Replace([string][char]0,'')
        $verifyRow=[ordered]@{Trial=$trial;Seconds=[math]::Round($elapsed,4);Parallel=[bool]($ParallelDecode -or $OverlapVerify -or $AdaptiveVerify);Overlap=[bool]$OverlapVerify;Adaptive=[bool]$AdaptiveVerify;Threads=$VerifyThreads;Batch=$VerifyBatch}
        foreach($key in 'read','decode','hash'){
            $ns=0L
            foreach($m in [regex]::Matches($raw,"\b$($key)Ns=(\d+)")){$ns+=[long]$m.Groups[1].Value}
            $verifyRow["$($key)Ms"]=[math]::Round($ns/1e6,3)
        }
        $stats=Read-VerificationStats $raw ([bool]$ResidentVerify) $sourceCache
        [pscustomobject]($verifyRow+$stats)
    }
    $timings | Export-Csv "$root\verification.csv" -NoTypeInformation -Encoding UTF8
    $timings | Format-Table -AutoSize
    return
}
$sourceSeconds=Invoke-WimTestStep source-verify @('verify',$src.FullName)
$gpuSourceSeconds=$sourceSeconds
$gpuSourceChoice='CPU'
if($ResidentVerify){
    $gpuSourceSeconds=Invoke-WimTestStep source-gpu-verify @('verify',$src.FullName)
    $sourceLog=[IO.File]::ReadAllText("$root\source-gpu-verify.err").Replace([string][char]0,'')
    $sourceStats=Read-VerificationStats $sourceLog $true $sourceCache
    $gpuSourceChoice=$sourceStats.Choice
    [pscustomobject]$sourceStats | Export-Csv "$root\source-verification.csv" -NoTypeInformation -Encoding UTF8
}
$null=Invoke-WimTestStep source-info @('info',$src.FullName)
$rows=@()
$configs=[ordered]@{}
$configs['CPU']=@('CPU',$Threads,$QueueDepth,'None')
if($V6Exe){$configs['V6']=@('Short',$Threads,$QueueDepth,'Dense')}
foreach($item in $Layout){
  $fmt=@{Dense='Dense';Compact='Compact';Tile='Tile';Adaptive='Adaptive'}[$item]
  foreach($q in $Quality){
    if($fmt -in 'Tile','Adaptive' -and $q -ne 'Short'){continue}
    $configs["$q-$fmt"]=@($q,$Threads,$QueueDepth,$fmt)
    if($AutoTune){
        foreach($n in @(8,12,16)){
            foreach($d in @(4,8,16)){
                if($n -eq $Threads -and $d -eq $QueueDepth){continue}
                $configs["$q-$fmt-t$n-q$d"]=@($q,$n,$d,$fmt)
            }
        }
    }
}
  }
if($CpuOnly){$configs=[ordered]@{CPU=$configs['CPU']}}
elseif(!@($configs.Keys | Where-Object {$_ -notin 'CPU','V6'}).Count){throw 'Tile and Adaptive require Short quality.'}
$order=@($configs.Keys)
Write-Host "Running $($order.Count*$Iterations) verified exports."
function Read-Total([string]$key){
    $values=[regex]::Matches($diag,"\b$key=(\d+)")
    if(!$values.Count){if($key -eq 'downloaded'){return 0};return $null}
    $sum=0L
    foreach($v in $values){$sum+=[long]$v.Groups[1].Value}
    if($key.EndsWith('Ns')){return [math]::Round($sum/1e6,3)}
    return $sum
}
if($GpuFirst){[array]::Reverse($order)}
for($i=1;$i -le $Iterations;$i++){
    for($j=0;$j -lt $order.Count;$j++){
        $mode=$order[($j+$i-1)%$order.Count]
        $choice,$n,$depth,$format=$configs[$mode]
        $runExe=if($mode -eq 'V6'){$V6Exe}else{$v7}
        $ver=if($mode -eq 'V6'){'v6'}else{'v7'}
        $estimated=[double]$n*($depth*[math]::Min($WorkChunks,$BatchChunks)*65560+4MB)+$BatchChunks*$Buffers*$ResultBuffers*196868.0
        if($estimated -gt 1GB){
            $free=[double](Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory*1KB
            if($estimated -gt 0.6*$free){throw 'Reduce queue, thread or batch settings to fit host memory.'}
        }
        if($drive.AvailableFreeSpace -lt ($src.Length+1GB)){throw 'Low work volume space. Allow at least the source size plus 1 GiB per next output. Actual sizes vary.'}
        $label=if($mode -eq 'CPU'){"CPU-$i"}else{"GPU-$mode-$i"}
        $file=Join-Path $root "$label.wim"
        if(Test-Path -LiteralPath $file){throw "Output already exists: $file"}
        $sec=Invoke-WimTestStep "$label-export" @('export',$src.FullName,$Index,$file,'--recompress','--compress=LZX:50','--chunk-size=32768',"--threads=$n",'--include-integrity') -Program $runExe
        $verifySec=Invoke-WimTestStep "$label-verify" @('verify',$file)
        $null=Invoke-WimTestStep "$label-info" @('info',$file)
        $diag=[IO.File]::ReadAllText("$root\$label-verify.err").Replace([string][char]0,'')
        $vStats=Read-VerificationStats $diag ($ResidentVerify -and $mode -notin 'CPU','V6')
        $verifyRead=Read-Total readNs
        $verifyDecode=Read-Total decodeNs
        $verifyHash=Read-Total hashNs
        $diag=[IO.File]::ReadAllText("$root\$label-export.err").Replace([string][char]0,'')
        $gpu=0L
        $cpu=0L
        $bad=$false
        $completed=0L
        foreach($m in [regex]::Matches($diag,$ver+' completed chunks=(\d+)')){$completed+=[long]$m.Groups[1].Value}
        foreach($m in [regex]::Matches($diag,$ver+' worker=\d+ eligible=(\d+) gpu=(\d+) cpu=(\d+) failed=[01]')){
            $g=[long]$m.Groups[2].Value
            $c=[long]$m.Groups[3].Value
            if(($g+$c) -ne [long]$m.Groups[1].Value){$bad=$true}
            $gpu+=$g
            $cpu+=$c
        }
        $status=if($mode -eq 'CPU'){'CPU'}elseif($bad -or $completed -ne $gpu -or !($gpu+$cpu)){'Unknown'}elseif(!$gpu){'Fallback'}elseif($cpu){'Hybrid'}else{'GPU'}
        if($status -notin 'CPU','GPU' -or $diag -match 'CPU fallback|OpenCL op='){Write-Warning "Inspect $label-export.err. Execution $status"}
        $actual=if($mode -eq 'CPU'){'CPU'}elseif($diag -match 'backend=CUDA' -and $diag -match 'CUDA unavailable'){'Mixed'}elseif($diag -match 'backend=CUDA'){'CUDA'}elseif($gpu){'OpenCL'}else{'None'}
        if($mode -notin 'CPU','V6' -and $Backend -ne $actual){Write-Warning "Requested $Backend, observed $actual"}
        $live=$policy.Enabled -and ($CpuOnly -or $mode -notin 'CPU','V6')
        if($CpuOnly -and $live){Save-WimSamples $diag $root $label $script:runCache ($status -eq 'CPU')}
        if($live -and !$CpuOnly){Save-WimSamples $diag $root $label $script:runCache ($status -eq 'GPU' -and $actual -eq $Backend)}
        $bytes=(Get-Item -LiteralPath $file).Length
        $sourceTime=if($mode -in 'CPU','V6'){$sourceSeconds}else{$gpuSourceSeconds}
        $r=[pscustomobject]@{
            SourceVerifySec=$sourceTime;SourceChoice=$(if($mode -in 'CPU','V6'){'CPU'}else{$gpuSourceChoice})
            WorkflowSec=[math]::Round($sourceTime+$sec+$verifySec,4)
            TableCreateMs=Read-Total tableNs
            VerifyReadMs=$verifyRead;VerifyDecodeMs=$verifyDecode;VerifyHashMs=$verifyHash
            ResultBuffers=$ResultBuffers;GpuRank=$GpuRank;Avx2Parser=$Avx2Parser;ExploreWorkers=$ExploreWorkers;GpuParse=$GpuParse;OverlapVerify=$OverlapVerify;AdaptiveVerify=$AdaptiveVerify
            LiveMetrics=[bool]$LiveMetrics;DecodeBatch=$DecodeBatch;VerifyBatch=$VerifyBatch
            PackOffsets=($mode -notin 'CPU','V6' -and $PackOffsets);PruneRuns=($mode -notin 'CPU','V6' -and $PruneRuns)
            PrefetchParser=($mode -notin 'CPU','V6' -and $PrefetchParser);PrioritizeOutput=($mode -notin 'CPU','V6' -and $PrioritizeOutput)
            Adaptive=$live;ProfileName=$policy.Profile;DecodeThreads=$DecodeThreads;VerifyThreads=$VerifyThreads
            TileSize=$TileSize;TileThreshold=$TileThreshold;TileChunks=Read-Total tileChunks;CompactChunks=Read-Total compactChunks
            Layout=$format;Backend=$actual;VerifySeconds=[math]::Round($verifySec,4)
            ParallelDecode=($ParallelDecode -and $runExe -eq $v7)
            FastParser=($FastParser -and $mode -notin 'CPU','V6')
            DeviceNames=(@([regex]::Matches($diag,'v[67] device=([^\r\n]+)') | ForEach-Object {$_.Groups[1].Value} | Sort-Object -Unique) -join '; ')
            Quality=$choice;ReadAhead=($ver -eq 'v7' -and $mode -ne 'CPU' -and $ReadAhead)
            Program=$runExe
            ScalarParser=($ver -eq 'v7' -and $mode -ne 'CPU' -and $ScalarParser)
            FullValidation=($ver -eq 'v7' -and $mode -ne 'CPU' -and $FullValidation)
            ReadMs=Read-Total readNs;WriteMs=Read-Total writeNs;HashMs=Read-Total hashNs
            DecodeMs=Read-Total decodeNs;DedupMs=Read-Total dedupNs;AheadBytes=Read-Total aheadBytes
            ParseMs=Read-Total parseNs;CacheMs=Read-Total cacheNs;ShortHits=Read-Total shortHits
            Alternatives=Read-Total alternatives;DownloadBytes=Read-Total downloaded
            OutputWaitMs=Read-Total outputWaitNs;IdleMs=Read-Total idleNs
            Mode=$mode;Execution=$status;Trial=$i;Seconds=[math]::Round($sec,4);Bytes=$bytes
            MiB=[math]::Round($bytes/1MB,2);Verified=$true;Threads=$n;Index=$Index
            GpuChunkPct=$(if($status -in 'GPU','Hybrid','Fallback'){[math]::Round(100*$gpu/($gpu+$cpu),2)})
            GPUChunks=$gpu;FallbackChunks=$cpu;QueueDepth=$depth;WorkChunks=$WorkChunks
            BatchChunks=$BatchChunks;Buffers=$Buffers;Source=$src.FullName;SourceBytes=$src.Length
        }
        if($ver -eq 'v7'){
            Write-Host "Read $($r.ReadMs) ms | decode $($r.DecodeMs) | hash $($r.HashMs) | write $($r.WriteMs) | short matches $($r.ShortHits) | alternatives $($r.Alternatives)"
        }
        Write-Host "$label $status $actual export $($r.Seconds)s verify $($r.VerifySeconds)s $($r.MiB) MiB"
        foreach($k in $vStats.Keys){$r | Add-Member -NotePropertyName $k -NotePropertyValue $vStats[$k]}
        $rows+=$r
        $r | Export-Csv -LiteralPath "$root\results.csv" -NoTypeInformation -Append -Encoding UTF8
        if(!$KeepOutputs){Remove-Item -LiteralPath $file -Force}
    }
}
$cpuBytes=Get-MedianValue @($rows | Where-Object Mode -eq 'CPU' | ForEach-Object {$_.Bytes})
$cpuSec=Get-MedianValue @($rows | Where-Object Mode -eq 'CPU' | ForEach-Object {$_.Seconds})
$prior=@($rows | Where-Object {$_.Mode -eq 'V6' -and $_.Execution -eq 'GPU'})
if($prior.Count -eq $Iterations){
    $v6Bytes=Get-MedianValue $prior.Bytes
    $v6Sec=Get-MedianValue $prior.Seconds
}else{
    $v6Bytes=$null
    $v6Sec=$null
    if($V6Exe){Write-Warning 'No complete GPU V6 baseline. Inspect fallback logs.'}
}
$summary=foreach($group in ($rows | Group-Object Mode,Execution,Backend)){
    $first=$group.Group[0]
    $sec=Get-MedianValue $group.Group.Seconds
    $bytes=Get-MedianValue $group.Group.Bytes
    [pscustomobject]@{
        Mode=$first.Mode;Execution=$first.Execution;Runs=$group.Count
        WorkflowSec=Get-MedianValue $group.Group.WorkflowSec
        CombinedSec=Get-MedianValue @($group.Group | ForEach-Object {$_.Seconds+$_.VerifySeconds})
        Backend=$first.Backend;VerifySec=Get-MedianValue $group.Group.VerifySeconds
        DownloadGiB=[math]::Round((Get-MedianValue $group.Group.DownloadBytes)/1GB,3)
        Seconds=$sec;GapMiB=[math]::Round(($bytes-$cpuBytes)/1MB,3)
        RecoveredPct=$(if($first.Execution -eq 'GPU' -and $v6Bytes -gt $cpuBytes){[math]::Round(100*($v6Bytes-$bytes)/($v6Bytes-$cpuBytes),2)})
        TimeVsV6Pct=$(if($v6Sec -and $first.Execution -eq 'GPU'){[math]::Round(100*($sec/$v6Sec-1),2)})
        BothGoals=$(if($v6Sec -and $first.Execution -eq 'GPU' -and $first.Mode -ne 'V6' -and $group.Count -eq $Iterations){$sec -le $v6Sec -and $bytes -le $cpuBytes})
        MedianBytes=$bytes;TimeSavedVsCpuPct=[math]::Round(100*(1-$sec/$cpuSec),2)
        Threads=$first.Threads;QueueDepth=$first.QueueDepth
    }
}
$summary | Export-Csv -LiteralPath "$root\summary.csv" -NoTypeInformation -Encoding UTF8
$summary | Format-Table Mode,Execution,Backend,Runs,Seconds,VerifySec,CombinedSec,WorkflowSec,GapMiB,DownloadGiB,TimeVsV6Pct -AutoSize
if($v6Sec){
    $best=$summary | Where-Object {$_.Execution -eq 'GPU' -and $_.Mode -ne 'V6' -and $_.Runs -eq $Iterations -and $_.Seconds -le $v6Sec} |
        Sort-Object MedianBytes,Seconds | Select-Object -First 1
    if($best){Write-Host "Smallest verified V7 output within V6 time: $($best.Mode), threads $($best.Threads), queue $($best.QueueDepth)."}
    else{Write-Host 'No fully accelerated V7 configuration matched V6 time.'}
}
}finally{
    if($session74){
        $session74.Dispose()
        if($session74.Error){Write-Warning $session74.Error}
    }
}
