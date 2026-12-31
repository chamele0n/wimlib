# -ReuseData retains the versioned source and SHA256 even with -DiscardTestData.
# -Threads accepts a list. Source generation and hashing are shared across the list.
[CmdletBinding()]
param(
    [string]$Exe,
    [string]$V2Exe,
    [string]$V3Exe,
    [string]$V4Exe,
    [ValidateSet('Short','Paired','Legacy')][string]$Quality='Short',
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
    [ValidateRange(1,8)][int]$DecodeThreads=4,
    [ValidateRange(1,8)][int]$VerifyThreads=4,
    [ValidateSet('64','128','256')][int]$TileSize=128,
    [ValidateRange(0,100)][int]$TileThreshold=35,
    [switch]$NoProfileCache,
    [ValidateSet('Compact','Dense','Tile','Adaptive')][string]$Layout='Compact',
    [ValidateSet('OpenCL','CUDA')][string]$Backend='OpenCL',
    [switch]$FastParser,
    [switch]$PassThru,
    [switch]$ScalarParser,
    [switch]$Avx2Parser,
    [switch]$GpuRank,
    [switch]$ExploreWorkers,
    [ValidateRange(1,4)][int]$ResultBuffers=1,
    [ValidateRange(1,256)][int]$WorkChunks=4,
    [ValidateRange(1,128)][int]$QueueDepth=8,
    [switch]$InMemory,
    [switch]$PackOffsets,
    [switch]$PrefetchParser,
    [switch]$PrioritizeOutput,
    [switch]$PruneRuns,
    [switch]$GpuParse,
    [ValidateRange(1,100)][int]$Iterations=1,
    [switch]$FullValidation,
    [switch]$LongestOnly,
    [switch]$Sparse,
    [ValidateRange(1,2048)][int]$BatchChunks=64,
    [ValidateRange(1,256)][int]$V2BatchChunks,
    [ValidateRange(1,3)][int]$Buffers=3,
    [switch]$Pageable,
    [switch]$CheckLinks,
    [switch]$DisableProfiling,

    [ValidateNotNullOrEmpty()][ValidateRange(1,64)][int[]]$Threads = @(1),
    [switch]$ReuseData,
    [ValidateRange(1,16384)][int]$MiB = 8,
    [string]$WorkRoot = $env:TEMP,
    [switch]$DiscardTestData,
    [switch]$GpuFirst,
    [string]$Device = 'Auto'
)
$ErrorActionPreference='Stop'
. "$PSScriptRoot\WimAdaptive.ps1"
$policy=New-WimPolicy $PSBoundParameters ([int]@($Threads)[0]) $Device $Backend
if($policy.Enabled){
    if(!$PSBoundParameters.ContainsKey('Layout')){$Layout=$policy.Layout}
    if(!$PSBoundParameters.ContainsKey('Quality')){$Quality=$policy.Quality}
    if($MaxThreads -or !$PSBoundParameters.ContainsKey('Threads')){$Threads=$policy.Ceiling}
    Write-Host "V8.0-rc1 adaptive $($policy.Profile), ceiling $Threads. Samples every second."
}
if($Quality -contains 'Paired' -and !$PSBoundParameters.ContainsKey('Layout')){$Layout='Compact'}
if($Avx2Parser -and $ScalarParser){throw 'Choose one parser.'}
if($GpuRank -and ($Sparse -or $Backend -ne 'OpenCL' -or ($Quality -join ',') -ne 'Short' -or ($Layout -join ',') -ne 'Compact')){
    throw 'Use -GpuRank with OpenCL Short Compact.'
}
if($PackOffsets -and ($Backend -ne 'OpenCL' -or $Quality -ne 'Short' -or $Layout -ne 'Compact' -or $Sparse)){
    throw 'Use -PackOffsets with OpenCL, Short and Compact only.'
}
if (!$Exe) {
    $found=@(Get-ChildItem "$PSScriptRoot\wimlib-1.14.5-gpu-v8.0-rc1-windows-x86_64-bin\wimlib-imagex.exe" -File)
    if ($found.Count -ne 1) { throw 'Build first or pass -Exe with the path to your experimental wimlib-imagex.exe.' }
    $Exe=$found[0].FullName
}
$Exe=(Get-Item -LiteralPath $Exe).FullName
if($V2Exe){
    $V2Exe=(Get-Item -LiteralPath $V2Exe).FullName
    if($V2Exe -eq $Exe){throw 'Select separate v2 and v7 executables.'}
    if(!$V2BatchChunks){
        if($BatchChunks -gt 256){throw 'Use -V2BatchChunks 64 to compare larger v7 batches with the v2 baseline.'}
        $V2BatchChunks=$BatchChunks
    }
}
if($V3Exe){
    $V3Exe=(Get-Item -LiteralPath $V3Exe).FullName
    if($V3Exe -in @($Exe,$V2Exe)){throw 'Select separate executables for each version.'}
}
if($V4Exe){
    $V4Exe=(Get-Item -LiteralPath $V4Exe).FullName
    if($V4Exe -in @($Exe,$V2Exe,$V3Exe)){throw 'Select separate executables for each version.'}
}
if($InMemory -and ($V2Exe -or $V3Exe -or $V4Exe)){throw 'InMemory compares CPU and GPU inside V7. Use a separate capture run for older versions.'}
$base=(Get-Item -LiteralPath $WorkRoot -Force)
if (!$base.PSIsContainer -or $base.PSProvider.Name -ne 'FileSystem') {throw 'WorkRoot must be an existing local directory.'}
$drive=[IO.DriveInfo]::new([IO.Path]::GetPathRoot($base.FullName))
$Threads=@($Threads | Select-Object -Unique)
$inputBytes=[long]$MiB * 1MB + 12001
$root=Join-Path $base.FullName ('WimGpuTest-'+[guid]::NewGuid().ToString('N'))
$cacheName="WimGpuCache-v1-$MiB"
$homeDir=if ($ReuseData){Join-Path $base.FullName $cacheName}else{$root}
$sourceArg=if ($ReuseData){"..\$cacheName\source"}else{'source'}
$sourceDir=Join-Path $homeDir 'source'
$sample=Join-Path $sourceDir 'sample.bin'
$manifest=Join-Path $homeDir 'sample.json'
$existing=$ReuseData -and (Test-Path -LiteralPath $homeDir)
$variants=2+[int][bool]$V2Exe+[int][bool]$V3Exe+[int][bool]$V4Exe
$copies=if($InMemory){0}elseif ($DiscardTestData) {2} else {2*$variants*$Threads.Count*$Iterations}
function Get-TestDigest([string]$Path) {
    $hash=[Security.Cryptography.SHA256]::Create()
    $file=$null
    try {
        $file=[IO.File]::OpenRead($Path)
        $buf=New-Object byte[] (4MB)
        while(($n=$file.Read($buf,0,$buf.Length)) -gt 0){
            [void]$hash.TransformBlock($buf,0,$n,$null,0)
        }
        [void]$hash.TransformFinalBlock($buf,0,0)
        return [BitConverter]::ToString($hash.Hash).Replace('-','')
    } finally {
        if ($file) {$file.Dispose()}
        $hash.Dispose()
    }
}
if (!$existing) { $copies++ }
$needed=$copies*$inputBytes+1GB
if ($MiB -ge 4096 -and $drive.DriveFormat -eq 'FAT32') {throw 'Use a volume supporting files larger than 4 GiB.'}
if ($drive.AvailableFreeSpace -lt $needed) {throw ('Allow {0:N1} GiB free on {1} or choose a different -WorkRoot.' -f ($needed/1GB),$drive.Name)}
function Confirm-MemoryBudget {
    $workers=($Threads | Measure-Object -Maximum).Maximum
    $work=[math]::Min($WorkChunks,$BatchChunks)
    $hostBytes=[double]$workers*([math]::Max(32,($work*$QueueDepth))*65560+4MB)+$BatchChunks*$Buffers*$ResultBuffers*196868.0
    if($InMemory){$hostBytes+=2.01*$inputBytes}
    $deviceBytes=[double]$BatchChunks*$Buffers*$ResultBuffers*262404
    if($V3Exe -or $V4Exe){
        $hostBytes=[math]::Max($hostBytes,[double]$workers*$BatchChunks*$Buffers*(9*32768+4))
        $deviceBytes=[double]$workers*$BatchChunks*$Buffers*(7*32768+4)
    }
    if($V2Exe){
        $hostBytes=[math]::Max($hostBytes,[double]$workers*$V2BatchChunks*2*(11*32768+4))
    }
    Write-Host ('Largest run estimates {0:N0} MiB of host buffers and {1:N0} MiB of GPU device buffers, before driver overhead.' -f ($hostBytes/1MB),($deviceBytes/1MB))
    try {
        $free=[double](Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).FreePhysicalMemory * 1KB
    } catch {
        if($hostBytes -gt 1GB){throw 'Cannot check free RAM. Reduce batch size, buffers or threads.'}
        Write-Warning 'Free RAM unavailable. Continuing with a small buffer budget.'
        return
    }
    if($free -and $hostBytes -gt 0.6*$free){throw 'Estimated buffers exceed 60% of available host RAM. Lower -BatchChunks, -Threads or -Buffers.'}
}
Confirm-MemoryBudget
New-Item -ItemType Directory -Path $root | Out-Null
Write-Host "Test logs in $root"
if ($existing) {
    $fail="Incomplete or changed sample cache at $homeDir. Choose another -WorkRoot or move the cache aside."
    foreach($dir in $homeDir,$sourceDir){
        $item=Get-Item -LiteralPath $dir -Force
        if(!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw $fail}
    }
    $files=@(Get-ChildItem -LiteralPath $sourceDir -Force)
    if($files.Count -ne 1 -or $files[0].Name -ne 'sample.bin' -or $files[0].PSIsContainer -or
       ($files[0].Attributes -band [IO.FileAttributes]::ReparsePoint) -or !(Test-Path -LiteralPath $manifest -PathType Leaf)){throw $fail}
    $meta=Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
    if ($files[0].Length -ne $inputBytes -or $meta.Bytes -ne $inputBytes -or
        $meta.Modified -ne $files[0].LastWriteTimeUtc.Ticks.ToString() -or $meta.SHA256 -notmatch '^[0-9A-Fa-f]{64}$'){throw $fail}
    $expected=$meta.SHA256
    Write-Host "Reusing $sample and cached SHA256."
} else {
    if ($ReuseData){
        # Publish only a fully generated sample so cancellation does not poison the cache.
        $pendingCache=Join-Path $root 'pending-cache'
        New-Item -ItemType Directory -Path $pendingCache | Out-Null
        $sourceDir=Join-Path $pendingCache 'source'
        $sample=Join-Path $sourceDir 'sample.bin'
        $manifest=Join-Path $pendingCache 'sample.json'
    }
    New-Item -ItemType Directory -Path $sourceDir | Out-Null
    $rand=New-Object System.Random 12345
    $block=New-Object byte[] 32768
    $rand.NextBytes($block)
    $stream=[IO.File]::Create($sample)
    try {
        for($i=0;$i -lt 32*$MiB;$i++) {
            if($i % 2048 -eq 0) {Write-Progress -Activity 'Generating synthetic data' -Status "$($i/32) of $MiB MiB" -PercentComplete ([math]::Floor(100*$i/(32*$MiB)))}
            if($i % 4 -eq 0){$rand.NextBytes($block)}
            if($i % 4 -eq 1){[Array]::Copy($block,0,$block,8192,8192);[Array]::Copy($block,0,$block,16384,16384)}
            if($i % 4 -eq 2){[Array]::Clear($block,500,32000)}
            if($i % 4 -eq 3){$rand.NextBytes($block);[Array]::Copy($block,0,$block,16384,16384)}
            $stream.Write($block,0,$block.Length)
        }
        $stream.Write($block,0,12001)
    } finally { $stream.Dispose(); Write-Progress -Activity 'Generating synthetic data' -Completed }
    Write-Host 'Hashing source once...'
    $expected=Get-TestDigest $sample
    if ($ReuseData) {
        $info=Get-Item -LiteralPath $sample
        [pscustomobject]@{SHA256=$expected;Bytes=$info.Length;Modified=$info.LastWriteTimeUtc.Ticks.ToString()} |
            ConvertTo-Json | Set-Content -LiteralPath $manifest -Encoding ascii
        [IO.Directory]::Move($pendingCache,$homeDir)
        Write-Host "Retaining sample and SHA256 in $homeDir"
    }
}
function Invoke-WimTestStep([string]$Label,[string[]]$Options) {
    Write-Host "Running $Label..."
    # All arguments are internal, space-free tokens. Paths are passed separately.
    $p=[Diagnostics.Process]::new()
    $p.StartInfo.FileName=$runExe
    $p.StartInfo.WorkingDirectory=$root
    $p.StartInfo.UseShellExecute=$false
    $p.StartInfo.CreateNoWindow=$true
    $p.StartInfo.RedirectStandardOutput=$true
    $p.StartInfo.RedirectStandardError=$true
    $p.StartInfo.Arguments=$Options -join ' '
    if($kind -eq 'GPU-v7' -and $Options[0] -in 'gpu-memory','capture'){
        $script:runCache=Set-WimPolicy $p.StartInfo.EnvironmentVariables $policy "sample-$Layout-$Quality-$BatchChunks-$Buffers-$QueueDepth-$WorkChunks-$InMemory-$PackOffsets-$PrefetchParser-$PrioritizeOutput-$PruneRuns-$ResultBuffers-$GpuRank-$Avx2Parser-$ExploreWorkers-$GpuParse" $count
    }
    try {
        if (!$p.Start()) {throw "Failed to start $Exe"}
        $out=$p.StandardOutput.ReadToEndAsync()
        $err=$p.StandardError.ReadToEndAsync()
        # Return to PowerShell often enough to process a pipeline stop.
        while (!$p.WaitForExit(100)) { [void]$p.Id }
        $seconds=($p.ExitTime - $p.StartTime).TotalSeconds
        [IO.File]::WriteAllText("$root\$Label.out",$out.GetAwaiter().GetResult())
        [IO.File]::WriteAllText("$root\$Label.err",$err.GetAwaiter().GetResult())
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
        } finally { $p.Dispose() }
    }
}

function Read-CaptureStats {
    param([string]$Kind,[string]$Text,[long]$ExpectedChunks)
    $gpu=0L; $batches=0L; $cpu=$null; $gpuWorkers=0; $fallbackWorkers=0
    $switched=0; $failures=0; $quality='Measured'; $execution='Unknown'
    $completed=[regex]::Matches($Text,'completed chunks=(\d+)')
    foreach($h in $completed){$gpu+=[long]$h.Groups[1].Value}
    foreach($h in [regex]::Matches($Text,'batches=(\d+)')){$batches+=[long]$h.Groups[1].Value}
    $events=[regex]::Matches($Text,'CPU fallback').Count
    $version=$Kind -replace '^GPU-',''
    $stats=[regex]::Matches($Text,$version+' worker=(\d+) eligible=(\d+) gpu=(\d+) cpu=(\d+) failed=([01])')
    $errors=@([regex]::Matches($Text,'worker=(\d+) OpenCL op=([\w.]+) code=(-?\d+)') | ForEach-Object {
        '{0}({1})' -f $_.Groups[2].Value,$_.Groups[3].Value
    } | Sort-Object -Unique)
    if($Kind -eq 'CPU'){
        $execution='CPU'; $cpu=$ExpectedChunks; $quality='Expected sample'
    } elseif ($stats.Count) {
        $seen=@{}; $sumGpu=0L; $cpu=0L; $bad=$false
        foreach($h in $stats){
            $id=$h.Groups[1].Value
            $eligible=[long]$h.Groups[2].Value
            $onGpu=[long]$h.Groups[3].Value
            $onCpu=[long]$h.Groups[4].Value
            if($seen.ContainsKey($id) -or $eligible -ne ($onGpu+$onCpu)){$bad=$true}
            $seen[$id]=$true
            if($onGpu){$gpuWorkers++}
            if($onCpu){$fallbackWorkers++}
            if($onCpu -and $onGpu){$switched++}
            $failures+=[int]$h.Groups[5].Value
            $sumGpu+=$onGpu
            $cpu+=$onCpu
        }
        if($bad -or $sumGpu -ne $gpu -or ($gpu+$cpu) -lt $ExpectedChunks -or
           ($Kind -ne 'GPU-v7' -and $events -gt $failures) -or ($gpu -and !$batches)){
            $quality='Inconsistent counters'
        } elseif ($gpu -and $cpu) {$execution='Hybrid'}
        elseif ($gpu) {$execution='GPU'}
        elseif ($cpu) {$execution='CPU fallback'}
    } else {
        $quality='Estimated from sample'
        $gpuWorkers=$completed.Count
        $fallbackWorkers=$events
        $failures=$events
        $switched=$null
        if($Kind -ne 'GPU-v2' -or $Text -match '\bv[3456]\b' -or ($gpu -and !$batches) -or $gpu -gt $ExpectedChunks){
            $quality='Missing or unexpected counters'
        } elseif ($gpu -eq $ExpectedChunks) {
            $cpu=0L; $execution='GPU'
        } elseif ($events) {
            $cpu=$ExpectedChunks-$gpu
            $execution=if($gpu){'Hybrid'}else{'CPU fallback'}
        } else { $quality='Missing or incomplete counters' }
    }
    $pct=if($execution -ne 'Unknown' -and ($gpu+$cpu) -gt 0){[math]::Round(100.0*$gpu/($gpu+$cpu),2)}else{$null}
    [pscustomobject]@{
        Execution=$execution;GpuChunks=$gpu;CpuChunks=$cpu;GpuChunkPct=$pct;Batches=$batches
        GpuWorkers=$gpuWorkers;FallbackWorkers=$fallbackWorkers;MixedWorkers=$switched
        FailedWorkers=$failures;Counters=$quality;OpenCLErrors=($errors -join ', ')
    }
}

function Read-StageTimes([string]$Text) {
    $times=@{}
    foreach($field in 'timed','uploadNs','linksNs','searchNs','downloadNs','prepNs','waitNs','validateNs','cacheNs','parseNs','encodeNs','uploaded','downloaded','usedMatches','candidates','shortHits','alternatives','pipelineNs','idleNs','busyNs','feedNs','heldNs','outputWaitNs','jobs','reordered','noBuffer','lanes','pool','work','parsers'){
        $values=[regex]::Matches($Text,"\b$field=(\d+)")
        if($values.Count){
            $sum=0L
            foreach($v in $values){$sum+=[long]$v.Groups[1].Value}
            $times[$field]=if($field -notlike '*Ns'){$sum}else{[math]::Round($sum/1000000.0,3)}
        }
    }
    if(!$times.timed){foreach($k in 'uploadNs','linksNs','searchNs','downloadNs'){$times[$k]=$null}}
    return $times
}

function Get-MedianValue($values){
    $sorted=@($values | Sort-Object)
    $hi=[int][math]::Floor($sorted.Count/2)
    $lo=[int][math]::Floor(($sorted.Count-1)/2)
    [math]::Round(($sorted[$lo]+$sorted[$hi])/2.0,3)
}
$Quality=@{paired='Paired';short='Short';legacy='Legacy'}[$Quality]
if($Sparse -and $Quality -eq 'Paired'){Write-Warning 'Sparse uses Short mode.';$Quality='Short'}
$Layout=@{Compact='Compact';Dense='Dense';Tile='Tile';Adaptive='Adaptive'}[$Layout]
if($Layout -in 'Tile','Adaptive' -and ($Quality -ne 'Short' -or $Sparse)){throw 'Tile requires Short and is incompatible with Sparse.'}
if($Sparse){$Layout='Dense'}
$v7env=@{WIMLIB_GPU_RESULTS="$([int]$ResultBuffers)";WIMLIB_GPU_RANK="$([int]$GpuRank.IsPresent)";WIMLIB_GPU_AVX2="$([int]$Avx2Parser.IsPresent)";WIMLIB_GPU_EXPLORE="$([int]$ExploreWorkers.IsPresent)";WIMLIB_GPU_PACK15="$([int]$PackOffsets.IsPresent)";WIMLIB_GPU_PREFETCH="$([int]$PrefetchParser.IsPresent)";WIMLIB_GPU_ORDERED="$([int]$PrioritizeOutput.IsPresent)";WIMLIB_GPU_LAYOUT=$Layout;WIMLIB_GPU_BACKEND=$Backend;WIMLIB_GPU_FAST="$([int]$FastParser.IsPresent)";WIMLIB_GPU_PARALLEL_DECODE='0';WIMLIB_GPU_QUALITY=$Quality;WIMLIB_GPU_SCALAR="$([int]$ScalarParser.IsPresent)";WIMLIB_GPU_READ_AHEAD='0';WIMLIB_GPU_WORK="$WorkChunks";WIMLIB_GPU_QUEUE="$QueueDepth";WIMLIB_GPU_PRUNE="$([int]$PruneRuns.IsPresent)";WIMLIB_GPU_PARSE="$([int]$GpuParse.IsPresent)"}
$saved=@{}
foreach($k in $v7env.Keys){$saved[$k]=[Environment]::GetEnvironmentVariable($k)}
$oldSparse=$env:WIMLIB_GPU_SPARSE
$oldFull=$env:WIMLIB_GPU_FULL
$oldLongest=$env:WIMLIB_GPU_LONGEST
$oldMetrics=$env:WIMLIB_GPU_METRICS
$oldCheck=$env:WIMLIB_GPU_CHECK_LINKS
$oldSlots=$env:WIMLIB_GPU_SLOTS
$oldPage=$env:WIMLIB_GPU_PAGEABLE
$oldProfile=$env:WIMLIB_GPU_NO_PROFILE
$oldBatch=$env:WIMLIB_GPU_BATCH
$oldGpu=$env:WIMLIB_GPU
$oldDev=$env:WIMLIB_GPU_DEVICE
try {
    foreach($k in $v7env.Keys){[Environment]::SetEnvironmentVariable($k,$v7env[$k])}
    $env:WIMLIB_GPU_SPARSE=([int]$Sparse.IsPresent).ToString()
    $env:WIMLIB_GPU_FULL=([int]$FullValidation.IsPresent).ToString()
    $env:WIMLIB_GPU_LONGEST=([int]$LongestOnly.IsPresent).ToString()
    $env:WIMLIB_GPU_METRICS=([int](!$DisableProfiling)).ToString()
    if($InMemory){Write-Host 'In-memory loop only. Verification compares every decoded byte after timing.'}
    $env:WIMLIB_GPU_DEVICE=$Device
    $env:WIMLIB_GPU_CHECK_LINKS=([int]$CheckLinks.IsPresent).ToString()
    $env:WIMLIB_GPU_SLOTS="$Buffers"
    $env:WIMLIB_GPU_PAGEABLE=([int]$Pageable.IsPresent).ToString()
    $env:WIMLIB_GPU_NO_PROFILE=([int]$DisableProfiling.IsPresent).ToString()
    $order=@('CPU')
    if($V2Exe){$order+='GPU-v2'}
    if($V3Exe){$order+='GPU-v3'}
    if($V4Exe){$order+='GPU-v4'}
    $order+='GPU-v7'
    if ($GpuFirst){[array]::Reverse($order)}
    $csv=Join-Path $root 'results.csv'
    $results=foreach($count in $Threads) {
      for($trial=1;$trial -le $Iterations;$trial++) {
       for($pos=0;$pos -lt $order.Count;$pos++) {
        $kind=$order[($pos+$trial-1)%$order.Count]
        $mode="$kind-$count"
        if($Iterations -gt 1){$mode+="-run$trial"}
        $runExe=if ($kind -eq 'GPU-v2'){$V2Exe}elseif($kind -eq 'GPU-v3'){$V3Exe}elseif($kind -eq 'GPU-v4'){$V4Exe}else{$Exe}
        $limit=if(($kind -in 'GPU-v3','GPU-v4','GPU-v7')){$BatchChunks}elseif($kind -eq 'GPU-v2'){$V2BatchChunks}else{0}
        $env:WIMLIB_GPU_BATCH="$limit"
        $env:WIMLIB_GPU=if($kind -ne 'CPU'){'1'}else{'0'}
        if($InMemory){
            $seconds=Invoke-WimTestStep $mode @('gpu-memory',"$sourceArg\sample.bin","$count")
        } else {
        $seconds=Invoke-WimTestStep $mode @('capture',$sourceArg,"$mode.wim",'Sample','--compress=LZX:50','--chunk-size=32768',"--threads=$count",'--no-acls','--check')
        }
        if($seconds -le 0){throw "No measurable elapsed time for $mode"}
        $diagnostic=[IO.File]::ReadAllText("$root\$mode.err").Replace([string][char]0,'')
        $actualBackend=if($kind -eq 'CPU'){'CPU'}elseif($diagnostic -match 'backend=CUDA' -and $diagnostic -match 'CUDA unavailable'){'Mixed'}elseif($diagnostic -match 'backend=CUDA'){'CUDA'}elseif($diagnostic -match 'device='){'OpenCL'}else{'None'}
        if($kind -eq 'GPU-v7'){Write-Host "Backend $actualBackend, layout $Layout"}
        $fallbackEvents=[regex]::Matches($diagnostic,'CPU fallback').Count
        $stats=Read-CaptureStats $kind $diagnostic ([long][math]::Ceiling($inputBytes/32768.0))
        if($stats.Execution -in 'Hybrid','CPU fallback','Unknown' -or $stats.FailedWorkers -or $stats.OpenCLErrors -or $fallbackEvents) {
            Write-Warning "$mode reported $($stats.Execution). $($stats.OpenCLErrors) See $root\$mode.err"
        }
        if($kind -ne 'CPU' -and $stats.GpuChunks -and $limit -gt 1 -and $MiB -ge 3 -and $stats.Batches -ge $stats.GpuChunks){
            Write-Warning "$mode did not show effective batching. See $root\$mode.err"
        }
        $env:WIMLIB_GPU='0'
        $wall=$seconds
        if($InMemory){
            if($diagnostic -notmatch 'memoryNs=(\d+) sourceBytes=(\d+) packedBytes=(\d+) verified=1'){throw "Missing memory verification for $mode"}
            $seconds=[double]$Matches[1]/1e9
            $bytes=[long]$Matches[3]
            if([long]$Matches[2] -ne $inputBytes -or $seconds -le 0 -or $bytes -le 0){throw "Invalid memory counters for $mode"}
        } else {
        $null=Invoke-WimTestStep "$mode-verify" @('verify',"$mode.wim")
        New-Item -ItemType Directory -Path "$root\$mode-files" | Out-Null
        $null=Invoke-WimTestStep "$mode-apply" @('apply',"$mode.wim",'1',"$mode-files",'--no-acls')
        if((Get-TestDigest "$root\$mode-files\sample.bin") -ne $expected){throw "Incorrect $mode round trip"}
        $bytes=(Get-Item -LiteralPath "$root\$mode.wim").Length
        }
        $checks=[regex]::Matches($diagnostic,'links verified bytes=').Count
        if($CheckLinks -and ($kind -in 'GPU-v3','GPU-v4','GPU-v7')){
            $active=if($kind -eq 'GPU-v7'){[regex]::Matches($diagnostic,'active dispatcher=').Count}else{$stats.GpuWorkers}
            if($diagnostic -match 'link mismatch' -or $checks -ne $active -or !$checks) {
                throw "GPU link self-check failed or unavailable. Inspect $root\$mode.err"
            }
            Write-Host "GPU predecessor checks passed on $checks active GPU queues."
        }
        if($kind -eq 'GPU-v7' -and $policy.Enabled){
            Save-WimSamples $diagnostic $root $mode $script:runCache ($stats.Execution -eq 'GPU' -and $actualBackend -eq $Backend)
        }
        $t=Read-StageTimes $diagnostic
        if(($kind -in 'GPU-v3','GPU-v4','GPU-v7') -and $stats.GpuChunks -and $null -ne $t.prepNs){
            if(!$DisableProfiling -and $actualBackend -eq 'OpenCL' -and $t.timed -ne $stats.Batches){Write-Warning 'Device profile incomplete. See capture diagnostics.'}
            Write-Host "Summed worker ms | prepare $($t.prepNs) | wait $($t.waitNs) | precheck $($t.validateNs)"
            if($t.timed){Write-Host "Summed device ms | upload $($t.uploadNs) | links $($t.linksNs) | search $($t.searchNs) | download $($t.downloadNs)"}
        }
        $usedPct=if($t.candidates -and $stats.Execution -eq 'GPU'){
            [math]::Round(100.0*$t.usedMatches/$t.candidates,3)
        }
        if($null -ne $t.cacheNs){
            Write-Host "Worker ms | cache $($t.cacheNs) | parse $($t.parseNs) | Huffman and output $($t.encodeNs)"
        }
        if($null -ne $t.uploaded){
            $available=if($kind -eq 'GPU-v7' -and $Layout -eq 'Compact'){'not counted'}else{$t.candidates}
            Write-Host "Bytes | uploaded $($t.uploaded) | downloaded $($t.downloaded) | GPU matches cached $($t.usedMatches) | candidates $available"
        }
        if($null -ne $t.pipelineNs){
            Write-Host "Pipeline ms $($t.pipelineNs) | ordered output wait $($t.outputWaitNs) | parser idle sum $($t.idleNs) | parser busy sum $($t.busyNs)"
            Write-Host "Queue | jobs $($t.jobs) | out of order $($t.reordered) | input buffer misses $($t.noBuffer) | dispatcher idle ms $($t.feedNs) | held ms $($t.heldNs)"
        }
        $row=[pscustomobject]@{
            Adaptive=($kind -eq 'GPU-v7' -and $policy.Enabled);ProfileName=$policy.Profile;TileSize=$TileSize
            ResultBuffers=$ResultBuffers;GpuRank=$GpuRank;Avx2Parser=$Avx2Parser;ExploreWorkers=$ExploreWorkers
            PackOffsets=($kind -eq 'GPU-v7' -and $PackOffsets);PrefetchParser=($kind -eq 'GPU-v7' -and $PrefetchParser)
            PrioritizeOutput=($kind -eq 'GPU-v7' -and $PrioritizeOutput)
            Backend=$actualBackend;Layout=$(if($kind -eq 'GPU-v7'){$Layout});FastParser=$FastParser.IsPresent
            Quality=$(if($kind -eq 'GPU-v7'){$Quality});ScalarParser=$ScalarParser.IsPresent
            ShortHits=$t.shortHits;Alternatives=$t.alternatives
            Test=$(if($InMemory){'Memory'}else{'Capture'});ProcessSeconds=$wall
            PipelineMs=$t.pipelineNs;OutputWaitMs=$t.outputWaitNs;ParserIdleMs=$t.idleNs;ParserBusyMs=$t.busyNs
            DispatcherIdleMs=$t.feedNs;DispatcherHeldMs=$t.heldNs;Jobs=$t.jobs;Reordered=$t.reordered;BufferMisses=$t.noBuffer
            FallbackEvents=$fallbackEvents;Dispatchers=$t.lanes;PoolMessages=$t.pool;ActualWorkChunks=$t.work;Parsers=$t.parsers
            WorkChunks=$WorkChunks;QueueDepth=$QueueDepth
            PruneRuns=($kind -eq 'GPU-v7' -and $PruneRuns);GpuParse=($kind -eq 'GPU-v7' -and $GpuParse)
            Iteration=$trial;Position=($pos+1)
            MatchCacheMs=$t.cacheNs;ParseMs=$t.parseNs;HuffmanOutputMs=$t.encodeNs
            UploadedBytes=$t.uploaded;DownloadedBytes=$t.downloaded
            GpuCandidates=$t.candidates;CachedMatches=$t.usedMatches;CachedMatchPct=$usedPct
            Validation=$(if(($kind -in 'GPU-v4','GPU-v7') -and !$FullValidation){'Selective'}elseif($kind -ne 'CPU'){'Full'})
            Sparse=$(if($kind -in 'GPU-v4','GPU-v7'){$Sparse.IsPresent})
            Scored=$(if($kind -in 'GPU-v4','GPU-v7'){!$LongestOnly -and ($kind -ne 'GPU-v7' -or $Quality -ne 'Paired')})
            CompressionRatio=[math]::Round($inputBytes/$bytes,5)
            Mode=$kind;Threads=$count;Seconds=[math]::Round($seconds,4)
            MiBps=[math]::Round($inputBytes/1MB/$seconds,2)
            Bytes=$bytes
            Execution=$stats.Execution;GpuChunkPct=$stats.GpuChunkPct;GpuChunks=$stats.GpuChunks
            CpuChunks=$stats.CpuChunks;Batches=$stats.Batches;SHA256=$(if(!$InMemory){'Match'});Verification=$(if($InMemory){'Byte comparison'}else{'SHA256'})
            GpuWorkers=$stats.GpuWorkers;FallbackWorkers=$stats.FallbackWorkers
            MixedWorkers=$stats.MixedWorkers;FailedWorkers=$stats.FailedWorkers
            Counters=$stats.Counters;OpenCLErrors=$stats.OpenCLErrors;Log="$root\$mode.err"
            InputSHA256=$expected;InputBytes=$inputBytes;Program=$runExe
            BatchLimit=$limit;Buffers=$(if(($kind -in 'GPU-v3','GPU-v4','GPU-v7')){$Buffers}elseif($kind -eq 'GPU-v2'){2}else{0})
            Staging=$(if(($kind -in 'GPU-v3','GPU-v4','GPU-v7') -and !$Pageable){'Mapped'}elseif($kind -ne 'CPU'){'Pageable'})
            LinkChecks=$checks;TimedBatches=$t.timed;UploadMs=$t.uploadNs;BuildLinksMs=$t.linksNs;SearchMs=$t.searchNs
            DownloadMs=$t.downloadNs;PrepareMs=$t.prepNs;WaitMs=$t.waitNs;ValidateMs=$t.validateNs
        }
        $pctLabel=if($null -eq $stats.GpuChunkPct){"unknown"}else{"$($stats.GpuChunkPct)%"}
        Write-Host ("{0} {1}  {2} MiB/s  GPU chunks {3}  GPU workers {4}  CPU fallback workers {5}  {6} matched" -f
            $mode,$stats.Execution,$row.MiBps,$pctLabel,$stats.GpuWorkers,$stats.FallbackWorkers,$row.Verification)
        $row | Export-Csv -LiteralPath $csv -NoTypeInformation -Append -Encoding UTF8
        $row
        if ($DiscardTestData -and !$InMemory) {
            Remove-Item -LiteralPath "$root\$mode-files\sample.bin","$root\$mode.wim" -Force
        }
    }
    }

    }
    $summary=foreach($group in ($results | Group-Object Threads,Mode,Execution)){
        $rows=@($group.Group)
        $first=$rows[0]
        $cpu=@($results | Where-Object {$_.Threads -eq $first.Threads -and $_.Mode -eq 'CPU'})
        $median=Get-MedianValue ($rows | ForEach-Object {$_.MiBps})
        $baseline=Get-MedianValue ($cpu | ForEach-Object {$_.MiBps})
        $size=Get-MedianValue ($rows | ForEach-Object {$_.Bytes})
        $cpuSize=Get-MedianValue ($cpu | ForEach-Object {$_.Bytes})
        [pscustomobject]@{
            Test=$first.Test;Mode=$first.Mode;Threads=$first.Threads;Execution=$first.Execution;Runs=$rows.Count
            MedianMiBps=$median;VsCpuPct=$(if($baseline){[math]::Round(100*($median/$baseline-1),2)})
            MedianBytes=$size;DeltaBytesVsCpu=($size-$cpuSize)
            Ratio=[math]::Round($inputBytes/$size,4)
            MedianSeconds=Get-MedianValue ($rows | ForEach-Object {$_.Seconds})
            GpuChunkPct=$(if($first.Execution -ne 'Unknown'){Get-MedianValue ($rows | ForEach-Object {$_.GpuChunkPct})})
        }
    }
    $summary | Export-Csv -LiteralPath "$root\summary.csv" -NoTypeInformation -Encoding UTF8
    if($PassThru){$results}else{
        $summary | Format-Table Mode,Threads,Execution,Runs,MedianMiBps,VsCpuPct,DeltaBytesVsCpu,Ratio,GpuChunkPct -AutoSize
    }
    if ($DiscardTestData -and !$ReuseData) {Remove-Item -LiteralPath $sample -Force}
    if($InMemory){Write-Host "Compression loop only. Every chunk checked against source bytes. CSV in $root"}else{
    Write-Host "Capture times include program and driver startup. Verification and extraction are separate. CSV in $root"
    }
} finally {
    foreach($k in $saved.Keys){[Environment]::SetEnvironmentVariable($k,$saved[$k])}
    $env:WIMLIB_GPU_SPARSE=$oldSparse
    $env:WIMLIB_GPU_FULL=$oldFull
    $env:WIMLIB_GPU_LONGEST=$oldLongest
    $env:WIMLIB_GPU_METRICS=$oldMetrics
    $env:WIMLIB_GPU_CHECK_LINKS=$oldCheck
    $env:WIMLIB_GPU_SLOTS=$oldSlots
    $env:WIMLIB_GPU_PAGEABLE=$oldPage
    $env:WIMLIB_GPU_NO_PROFILE=$oldProfile
    $env:WIMLIB_GPU_BATCH=$oldBatch
    $env:WIMLIB_GPU=$oldGpu
    $env:WIMLIB_GPU_DEVICE=$oldDev
}
