# Windows x64 GPU fork 8.4

Start with [V8.4 direct export and adaptive I/O](SERVICING.md#v84-direct-export-and-adaptive-io). For historical context see the [RC1 release checks](RC1.md). The later historical sections
record experiments from earlier releases. Use the RC1 sequence below for
current defaults.

Use a fresh folder without spaces. Keep each executable with its own DLLs.
These examples use Windows PowerShell 5.1 and the MSYS2 CLANG64 setup from
V6. Install the vendor's OpenCL GPU runtime. The standard build does not
require the CUDA toolkit. The executable defaults to CPU compression outside
the benchmark scripts. All experimental modes produce normal LZX streams.

## RC1 benchmark

Extract the source ZIP and run Windows PowerShell on the test PC. Existing
PerfMon registrations can stay. Omit PublishCounters if unregistered.

    Set-Location "$HOME\Desktop\wimlib-v8.4"
    .\Build-Windows.ps1
    .\Test-WimRelease.ps1 -RequireGpu
    $case = @{
        SourceWim = 'E:\sources\install.wim'
        Threads = 20
        GpuPreset = $true
        NoProfileCache = $true
        Telemetry = $true
        PublishCounters = $true
        Iterations = 1
    }
    .\Test-RealWim.ps1 @case -VerifyOnly -CrossCheck
    .\Test-RealWim.ps1 @case -VerifyOnly -CpuVerify
    .\Test-RealWim.ps1 @case -VerifyOnly -ResidentVerify
    .\Test-RealWim.ps1 @case -VerifyOnly
    $case.Iterations = 3
    .\Test-RealWim.ps1 @case

Stop on a failed cross-check or digest mismatch. Check the reported GPU
coverage, CPU retries, selected policy and pressure events. The preset uses
Short Compact with ranking and parsing, parallel decode, overlapped verification
and automatic CPU or hybrid verification. Use -CpuVerify to retain acceleration
for export alone. The Windows integrity pipeline defaults to four workers.
Use -PipelineIntegrity:$false for grouped processing or -IntegrityThreads 1
for serial processing.

The full comparison runs a CPU source check and a separate accelerated-policy
source check. See source-verification.csv. Each WorkflowSec charges the
corresponding source check once plus export and output verification. It
excludes metadata commands, servicing and ISO creation. Total benchmark
wall time includes both checks and all trials.

Automatic selection measures concurrent completion across sampled groups
and estimates CPU time using CPU work plus replay of sampled GPU resources.
The estimate can differ from a complete CPU pass. Compare against -CpuVerify.
Queue depth starts at one on cold runs and can grow to eight. CPU and GPU
pressure responses are independent. The GPU duty setting controls pacing
and cannot guarantee an instantaneous utilization ceiling.

To check warm starts, run twice with the same image and settings.

    $case.Remove('NoProfileCache')
    $case.Iterations = 1
    .\Test-RealWim.ps1 @case
    .\Test-RealWim.ps1 @case

The benchmark remembers clear decisions for 24 hours by machine, driver,
build, source identity, settings and verification role. A hybrid hint can
start at depth two when memory permits. Every run still checks the data.

### Other Windows images

Supply existing standalone WIMs. This read-only test reports CPU and automatic
verification results in comparison.csv. Optional -CrossCheck requires GPU
coverage and is intended for supported images.

    .\Test-WimCompatibility.ps1 -SourceWim 'C:\WimTest\Original.wim','E:\sources\install.wim' -Telemetry -PublishCounters

### Windows commands outside the benchmark

    $exe = ".\wimlib-1.14.5-gpu-v8.4-windows-x86_64-bin\wimlib-imagex.exe"
    & $exe verify E:\sources\install.wim --gpu
    & $exe verify E:\sources\install.wim --cpu-only
    & $exe export E:\sources\install.wim all .\new-test.wim --recompress --compress=LZX:50 --chunk-size=32768 --gpu --adaptive-workers
    if ($LASTEXITCODE -eq 0) { & $exe verify .\new-test.wim --gpu }

Choose a fresh output path. On verify, --gpu selects automatic verification,
--gpu-verify requests resident processing and --gpu-crosscheck compares with
CPU. On export, --gpu controls compression. Verify the output separately.

## V7.8 first run (historical defaults)

Use a fresh directory on the Windows test computer. The three V7.7
PerfMon categories are unchanged. If they were already registered, skip
installation. Otherwise run .\WimPerfMon.ps1 -Install once elevated or
replace PublishCounters below with LiveMetrics for CSV only.

    Set-Location "$HOME\Desktop\wimlib-v8.4"
    .\Build-Windows.ps1
    $v78 = @{
        SourceWim='E:\sources\install.wim'
        Threads=20; BatchChunks=64; Buffers=3; QueueDepth=8; WorkChunks=4
        Quality='Short'; Layout='Compact'; ParallelDecode=$true
        DecodeThreads=4; DecodeBatch=64; VerifyThreads=8; VerifyBatch=64
        OverlapVerify=$true; Iterations=1; PublishCounters=$true; Telemetry=$true
        NoProfileCache=$true
    }

### Read-only checks

Keep a known-good original. Run each command separately and stop on errors.
The first pair isolates the integrity-table pipeline. A source with no
integrity table cannot measure that optimization. CrossCheck requires GPU
coverage and independently verifies every stream on CPU. Stop on any
mismatch. ResidentVerify requests GPU work even when CPU would be quicker.

    .\Test-RealWim.ps1 @v78 -VerifyOnly
    .\Test-RealWim.ps1 @v78 -VerifyOnly -PipelineIntegrity
    .\Test-RealWim.ps1 @v78 -VerifyOnly -CrossCheck -VerifyQueueDepth 4
    .\Test-RealWim.ps1 @v78 -VerifyOnly -ResidentVerify -VerifyQueueDepth 1
    .\Test-RealWim.ps1 @v78 -VerifyOnly -ResidentVerify -VerifyQueueDepth 4
    .\Test-RealWim.ps1 @v78 -VerifyOnly -AutoVerify

For an optional pressure test use the same 256 KiB resource cap.

    .\Test-RealWim.ps1 @v78 -VerifyOnly -ResidentVerify -VerifyQueueDepth 8 -AdaptiveVerify -MaxGpuPercent 85 -VerifyDutyPercent 70 -GpuHighSamples 3

Compare verification.csv, Live.csv, source-1-verify.err and NVIDIA samples.
Use the same workload and repeat interesting comparisons three times.
In another Windows PowerShell session during verification, run

    .\Show-WimPerfMon.ps1 -View Verification

### Reading the results

- VerifyQueueDepth is a ceiling of 1, 2, 4 (default) or 8. QueueDepth
  controls compression. The verifier starts at one queue and a 60% duty
  target or a lower user ceiling. Two healthy readings can double depth
  and add five duty points up to the cap. Each extra queue costs about
  16 MiB host and 32 MiB device buffers plus driver overhead. Depth can
  be limited by available hardware or allocation failures.
- The default pressure thresholds are 90% GPU, 75% RAM and 85% VRAM.
  Three consecutive high readings of one resource halve depth and cut
  duty by ten points. Recovery waits three controller samples. On an
  identified NVIDIA GPU, NVML can additionally trigger a reduction after
  two consecutive groups of four readings each contain at least three
  readings at 95% or above. Sampling is best effort between jobs, about
  one second for PDH and half a second for NVML. -DisableNvml disables
  the extra signal. Instantaneous GPU load can reach 100%. Check
  [resident-control] for depth, duty, nvml (-1 means missing) and saturated.
- PeakQueued measures outstanding jobs. ReorderedBatches counts retirements
  behind a later sequence number. Zero is valid if jobs finish in order.
  StolenMiB counts unsubmitted GPU candidates moved to CPU when it runs
  out of independent work. ConcurrentCpuMiB counts assigned CPU work while
  GPU jobs are outstanding. OpenCL event durations can overlap. Compare
  wall times rather than adding kernel timings.
- All eligible streams are grouped by decoded size. The default limit
  stays at 256 KiB. Larger limits remain experimental. Failed device work
  and unsupported chunks return to CPU. A wrong digest aborts verification.
- AutoVerify compares the same first three batches on CPU and GPU one at
  a time. It can choose CPU before ramp-up. After a win it checks every
  16 batches and stops GPU dispatch after three consecutive losses.
  This conservative policy can miss a multi-queue win. Use forced tests
  to measure queue scaling. Without NoProfileCache a verified CPU choice
  with over 15% probe advantage can be reused for 24 hours on a matching
  machine, driver, input and configuration. A cache hit still verifies
  the entire WIM on CPU. CrossCheck and forced tests bypass this cache.
- AdaptiveVerify controls CPU decoder threads separately. Adaptive and
  Profile apply to compression. PipelineIntegrity overlaps caller reads
  with concurrent integrity jobs and consumes digests in table order.
  It applies to verification and fresh table creation. Four integrity
  threads remain the benchmark default. One thread uses the serial path.

### End-to-end confirmation

    $v78.Iterations=3
    .\Test-RealWim.ps1 @v78 -GpuPreset
    .\Test-RealWim.ps1 @v78 -GpuPreset -PipelineIntegrity

GpuPreset selects Short Compact with GPU ranking and parsing. CPU
verification is the default. With AutoVerify or ResidentVerify, only V7.8
GPU outputs use the selected verifier in the full benchmark. CombinedSec
covers export and output verification. WorkflowSec adds source verification
once and excludes DISM and ISO mastering. The previous patched WIM benchmark
recorded 51.61 s export and 98.187 s workflow with CPU verification.
Aim to improve workflow time without sacrificing verification or increasing
the size gap above 1%. The native CLI and benchmark have separate thread
and I/O settings. The following Windows flags do not launch a benchmark.

### Windows command line

    $exe = ".\wimlib-1.14.5-gpu-v8.4-windows-x86_64-bin\wimlib-imagex.exe"
    & $exe verify E:\sources\install.wim --gpu-crosscheck
    & $exe verify E:\sources\install.wim --gpu-verify
    & $exe verify E:\sources\install.wim --gpu-verify-auto
    & $exe export E:\sources\install.wim all .\gpu-test.wim --recompress --compress=LZX:50 --chunk-size=32768 --gpu --adaptive-workers
    & $exe export E:\sources\install.wim all .\cpu-test.wim --recompress --compress=LZX:50 --chunk-size=32768 --cpu-only --adaptive-workers

Use new output filenames. The default remains CPU compression in a clean
environment. --gpu selects OpenCL Short Compact with ranking and parsing for eligible compression.
It does not force recompression or enable the experimental verifier.
--cpu-only disables GPU compression and resident verification. Place the
new options after the command and before any -- operand separator.
--adaptive-workers is independent of GPU selection. The PowerShell
benchmark sets equivalent process-local controls and exposes more tuning
options. Windows package installation and cleanup stay with DISM.

## V7.5 test sequence

Use the build instructions below. Before publishing, run the following once
from elevated Windows PowerShell in this folder. It keeps the existing
**wimlib GPU** category and registers **wimlib GPU Pipeline** alongside it.

    .\WimPerfMon.ps1 -Install

In a fresh Windows PowerShell window in the same folder run the probe, then
the small validation tests. Keep the build and all DLLs together.

    .\Test-WimPerfMon.ps1 -Seconds 15
    $smoke = @{
        MiB=16; Threads=4; Quality='Short'; Layout='Compact'; Backend='OpenCL'
        CheckLinks=$true; FullValidation=$true; DiscardTestData=$true
    }
    .\Test-WimGpu.ps1 @smoke -ResultBuffers 2 -Avx2Parser -PackOffsets
    .\Test-WimGpu.ps1 @smoke -ResultBuffers 2 -GpuRank -GpuParse

Confirm OpenCL coverage, valid links and matching extracted bytes. Use
a new splat for this sequence. It already includes both monitoring switches.
Keep the first run at one slot per lane. V7.5 also changes decoder work reuse,
so retain the V7.4 binary for historical comparisons.

    $v75 = @{
        SourceWim='E:\sources\install.wim'; Threads=20; BatchChunks=64
        Buffers=3; QueueDepth=8; WorkChunks=4; Quality='Short'; Layout='Compact'
        Backend='OpenCL'; ParallelDecode=$true; Iterations=1
        DecodeThreads=4; DecodeBatch=64; VerifyThreads=8; VerifyBatch=64
        Telemetry=$true; PublishCounters=$true
    }
    # Three repeats for a comparison with the V7.4 median.
    $v75.Iterations=3
    .\Test-RealWim.ps1 @v75 -ResultBuffers 1
    $v75.Iterations=1
    foreach ($slots in 2,3) {
        .\Test-RealWim.ps1 @v75 -ResultBuffers $slots
    }
    .\Test-RealWim.ps1 @v75 -Avx2Parser
    .\Test-RealWim.ps1 @v75 -GpuRank
    .\Test-RealWim.ps1 @v75 -GpuRank -GpuParse
    .\Test-RealWim.ps1 @v75 -Profile Balanced -MinThreads 12 -NoProfileCache -ResultBuffers 3
    .\Test-RealWim.ps1 @v75 -Profile Balanced -MinThreads 12 -NoProfileCache -ResultBuffers 3 -ExploreWorkers

The patched WIM V7.4 reference with these decoder settings took 58.7485 s
median export and 86.8992 s median export plus verification in three runs.
The file was 7634.41 MiB. Keep individual timings and check for slow runs.
Archive the specific WimReal directory printed for each invocation.

ResultBuffers is the per-lane limit from 1 to 4. Buffers still controls the
number of dispatch lanes. Extra slots consume host and device memory. Fixed
dispatch fills slots as needed. Adaptive mode starts at one and tests growth
after startup when blocked on parser borrowers. Compare bufferWaitMs, jobsSec,
latencyUs, bytes and elapsed time. Use the smallest depth that helps across
three repeats. Avx2Parser falls back on unsupported CPUs. GpuRank and GpuParse
are experimental OpenCL Short Compact options that may change output size.
The CPU always makes the final LZX coding decisions.

ExploreWorkers permits a single extra worker near the normal growth cutoff
after five safe samples. Sustained overload still reduces workers. External
CPU is estimated from total CPU minus process CPU. The controller pauses
growth under sustained contention. Rejected worker counts can be deferred
for 60 seconds on the next matching verified warm start.

Test verification separately. Start with the baseline, then vary one option.
The final 16-thread run is a ceiling test. Repeat winners with Iterations=3.

    $verify75=$v75.Clone()
    $verify75.Remove('VerifyThreads')
    $verify75.Remove('VerifyBatch')
    foreach ($width in 64,128,256) {
        .\Test-RealWim.ps1 @verify75 -VerifyOnly -VerifyBatch $width -VerifyThreads 8
    }
    .\Test-RealWim.ps1 @verify75 -VerifyOnly -VerifyBatch 128 -VerifyThreads 8 -OverlapVerify
    .\Test-RealWim.ps1 @verify75 -VerifyOnly -VerifyBatch 128 -VerifyThreads 8 -OverlapVerify -AdaptiveVerify
    .\Test-RealWim.ps1 @verify75 -VerifyOnly -VerifyBatch 128 -VerifyThreads 16 -OverlapVerify -AdaptiveVerify

OverlapVerify enables read-ahead and two decoded buffers on eligible LZX
resources. Consumption stays in order. Decode timing can include time spent
checking the preceding batch. AdaptiveVerify samples system CPU and RAM at
eligible batch boundaries about once per second. It starts with up to four
workers, needs two healthy intervals to grow, compares three intervals to
the prior rate and backs off after three hot samples. Both switches imply
parallel verification. Neither changes the export decoder setting.

In a second window, use Show-WimPerfMon.ps1 -View Buffers or -View Adaptive.
The extra counters use the same instance as the original group. Controller
states are 0 inactive, 1 monitoring, 2 trial, 3 pressure or cooldown,
4 contention and 5 adaptive verification. Gain is the last evaluated change
in percent. Wait time sums across lanes per interval. Gauge values can miss
short bursts. Use Live.csv for unscaled values. Compare actual combined
times and verified bytes before adopting any configuration.

## Build and smoke test

    Set-Location "$HOME\Desktop\wimlib-v8.4"
    .\Build-Windows.ps1
    .\Test-WimGpu.ps1 -MiB 16 -Threads 4 -Quality Short -Layout Compact -FullValidation -CheckLinks -DiscardTestData
    .\Test-WimGpu.ps1 -MiB 16 -Threads 4 -Quality Paired -Layout Compact -FullValidation -CheckLinks -DiscardTestData
    .\Test-WimGpu.ps1 -MiB 16 -Threads 4 -Quality Short -Layout Tile -FullValidation -CheckLinks -DiscardTestData

On a new MSYS2 installation use -InstallPrerequisites once. Rebuilding recreates
the versioned output directory, so rebuild the optional plugin afterwards.
Expect GPU coverage, verified predecessor links and a matching extracted
SHA-256. Keep full validation on during initial testing. In Compact and Tile
it checks every returned offset and its three-byte prefix. The host obtains
the remaining length directly from matching bytes. A successful verification
alone does not prove GPU execution. Review the reported backend and coverage.

## Test adaptive scaling on Windows

Keep WimAdaptive.ps1 beside the benchmark scripts and the iso subdirectory.
Use a fresh build. First exercise the mixed layout with full validation.

    .\Test-WimGpu.ps1 -MiB 16 -Threads 4 -Layout Adaptive -Quality Short -FullValidation -CheckLinks -DiscardTestData

Use a long export to evaluate the controller. Run the fixed and cold adaptive
cases with identical compression settings. Both runs include a CPU baseline
and verification. Compare the two GPU export times, sizes and combined times.

    $case = @{
        SourceWim = 'E:\sources\install.wim'
        Threads = 20
        BatchChunks = 64
        Buffers = 3
        QueueDepth = 8
        WorkChunks = 4
        Quality = 'Short'
        Layout = 'Compact'
        ParallelDecode = $true
        Iterations = 1
    }
    .\Test-RealWim.ps1 @case
    .\Test-RealWim.ps1 @case -Adaptive -MinThreads 4 -NoProfileCache -Telemetry
    .\Test-RealWim.ps1 @case -Profile Throughput -NoProfileCache -Telemetry

If verified, repeat with three iterations. Omit -NoProfileCache to try warm
starts. Look in %LOCALAPPDATA%\WimlibGPU\Profiles for per-configuration JSON.
Only eligible verified runs with enough steady samples can update the cache.
A warm run may start above the minimum. The machine-wide readings include
other processes. Use the same background load for comparisons.

| Profile | Default quality / layout | CPU | GPU | RAM | VRAM |
| --- | --- | ---: | ---: | ---: | ---: |
| Balanced | Short Compact | 85% | 90% | 75% | 85% |
| Background | Short Compact | 50% | 60% | 65% | 70% |
| Quality | Paired Compact | 85% | 90% | 75% | 85% |
| Speed | Short Tile | 95% | 95% | 80% | 90% |
| Throughput | Short Compact | 95% | 95% | 75% | 85% |

- -Adaptive selects Balanced. A non-manual -Profile also enables tuning.
  Explicit layout and quality override profile choices. Manual is the default.
  The fixed -AutoTune sweep cannot be combined with live tuning.
- -MaxThreads overrides -Threads as the ceiling. Without either, adaptive
  mode uses the logical processor count up to 64. -MinThreads defaults to 4.
  Thread and buffer capacity can be allocated before scaling starts.
- Sample system pressure every second. Default performance trials are due
  every 2 seconds for the first 10 seconds, every 10 seconds for the next
  minute and every 15 seconds afterwards. Adjust -TuneSeconds (startup
  duration), -MonitorInterval and -SteadyInterval. Protection runs during
  probes and cooldown. A trial or stall can defer the next increase.
- -MaxWorkerStep 8 and -RampPercent 100 control predicted growth. The latter
  scales the headroom estimate from 25 to 150 percent. CPU load limits
  startup increases to 8, 6, 4, 2 or 1 workers as utilization rises. The
  later phases cap jumps at 4 and 2. Missing CPU or RAM blocks expansion.
  The controller takes three 50 ms native CPU samples before parallel
  work starts and updates the worker cost as load changes. This sampling
  time counts toward export time. Cold runs start at the worker minimum.
- Cold GPU dispatch starts at 64 chunks or the configured ceiling if
  smaller. Work units larger than 64 set the minimum feasible batch.
  CPU and GPU may grow in the same startup interval. Pressure checks
  can reduce either independently. Later probes change one resource
  at a time. They skip a settling sample and compare five-sample
  throughput medians. The default -MinGainPercent is 3 with a minimum
  noise margin of one point. A transfer regression adds two points.
  Two losing windows trigger rollback. A result inside the margin
  restores the previous setting without marking the trial as a loss.
- Run the fixed case and the cold case first. For a cache comparison,
  use $case.Iterations = 3 and omit -NoProfileCache. Check warmRequest
  and previous in the first main sample. A requested cached count may
  be reduced or skipped under load. History is versioned independently
  of V7.3. It retains up to eight verified worker and batch pairs and
  excludes provisional, changing and settling samples.
- -HighSamples 3 requires consecutive high samples on the same sensor.
  Override with -CpuHighSamples, -GpuHighSamples, -RamHighSamples or
  -VramHighSamples. Adjust thresholds with -MaxCpuPercent, -MaxGpuPercent,
  -MaxRamPercent and -MaxVramPercent. Optional -ReserveRamGB and
  -ReserveVramGB add free-space floors. These are soft targets.
- CPU pressure reduces parser workers. The decoder has its own sustained
  busy-time check. GPU pressure reduces dispatch lanes then batch size.
  RAM pressure retires idle buffers. Two emergency samples at 85% RAM or
  95% VRAM trigger larger reductions. Use -EmergencySamples to change this
  count. Physical memory allocation failures can trigger immediate action.
- -RecoveryCooldownSec defaults to 10 and -MemoryCooldownSec to 15.
  Recovery requires -RecoverySamples 5 healthy readings, with another
  opportunity every five healthy samples. CPU and GPU growth require five
  percentage points of headroom, RAM and VRAM ten. Only shared pressure
  constrains multiple controllers.
- Adaptive-Telemetry.csv includes all samples. Adaptive-Decisions.csv is
  written when events occur. Adaptive-Pipelines.csv summarizes each
  pipeline. The main pipeline has the largest sum of sampled throughput.
  Only its steady samples can seed the cache. Cached settings expire
  after 30 days. A warm start restores the verified worker and batch pair
  and estimated CPU cost per worker. Baseline CPU below 10, 25, 40 or 60
  percent permits 100, 90, 75 or 50 percent of the learned count,
  respectively. At higher load or low memory it starts at the configured
  minimum. The CPU limit can impose a stricter threshold. At full restore
  the controller defers growth trials for the startup window. Pressure
  checks continue every second.
- Inspect gpuSource and memorySource. PDH matches the selected adapter
  and takes its busiest engine. Missing data is -1. On NVIDIA, two missed
  readings enable an optional NVML fallback from System32 when a unique
  model name matches. The driver library requires no toolkit. -DisableNvml
  isolates PDH. Unknown GPU utilization inhibits GPU expansion. DXGI budget
  pressure can still reduce dispatch concurrency. -Telemetry records
  independent nvidia-smi samples when installed. Custom counters require
  explicit registration. Search export stderr for [adaptive] counter and nvml entries.
- Parallel decoding defaults on for adaptive real WIM runs. -DecodeThreads
  and -VerifyThreads accept 1 through 16 and default to 4. Verification uses
  its own decoder count, fixed unless -AdaptiveVerify is enabled. Do not infer hardware load from GPU coverage.
- Test -Layout Adaptive separately. This changes the set of matches and may
  change output size. It chooses Tile for chunks with sufficiently frequent
  repeated samples (-TileThreshold 35) across at least three of four regions, otherwise Compact with selective
  alternate matches. Tile and Adaptive require Short. Use -TileSize 64, 128
  or 256. For ISO builds pass -Adaptive with -WimlibV7Path and optionally
  -V7Layout Adaptive. DISM servicing remains independent of tuning.

## Optional live PerfMon counters

Use 64-bit Windows PowerShell 5.1. Test-RealWim.ps1 accepts -LiveMetrics
for CSV alone, or -PublishCounters for CSV and a persistent PerfMon
instance. Both work with fixed CPU, fixed GPU, adaptive GPU and verification.
The separate -Telemetry switch collects NVIDIA data during exports and verification. Supply
each switch only once, including any settings already in your splat.

The categories are **wimlib GPU**, **wimlib GPU Pipeline** and **wimlib GPU Verification**. V7.3 registration can stay installed.
Register the new schema once in elevated Windows PowerShell.

    .\WimPerfMon.ps1 -Install

In a fresh PowerShell session test actual counter writes and both .NET
and PDH readback for a synthetic stream. The probe needs no WIM or GPU.

    .\Test-WimPerfMon.ps1 -Seconds 60

While the probe or benchmark runs, add its instance in perfmon.exe or
open the preset in another Windows PowerShell window.

    .\Show-WimPerfMon.ps1 -View Overview
    .\Show-WimPerfMon.ps1 -View Pipeline
    .\Show-WimPerfMon.ps1 -View Throughput

Use -Instance with the printed name if several are running. The optional
viewer hosts Windows System Monitor (Sysmon.ocx) in an STA window. On
restricted desktops, use perfmon.exe directly. Rates are in MiB/s.
The preset scales transfers from the GPU and disk rates by 0.01 and
other throughput by 0.1. The underlying counters report whole units.
[System Monitor control](https://learn.microsoft.com/en-us/windows/win32/sysmon/using-system-monitor)
and [scale factors](https://learn.microsoft.com/en-us/windows/win32/sysmon/counteritem-scalefactor)
describe the Windows interfaces.

Use the $case from the first example. These tests leave the source intact.

    .\Test-RealWim.ps1 @case -PublishCounters
    .\Test-RealWim.ps1 @case -Profile Balanced -MinThreads 12 -NoProfileCache -PublishCounters
    $case.Iterations = 3
    .\Test-RealWim.ps1 @case -Profile Balanced -MinThreads 12 -PublishCounters

The script checks instance visibility before opening the WIM. One instance
lasts until script exit. Current phase is 1 for source verification, 2 for
info, 3 for CPU export, 4 for GPU-requested export and 5 for output
verification. Stage counters reset at each child launch. Allow a second
for the first sample. A brief info call may finish before PDH has a rate.
Unavailable readings use -1. The separate V6 comparison executable cannot
emit these samples. Look for "PerfMon receiving" and check Live.csv after
each step. The final row per child (final=1) can cover a short interval.
Exclude it from rate comparisons and use it for cumulative totals. The ms
column is the Windows monotonic millisecond clock. Log files retain the
native samples even if a counter write fails.

- System CPU, RAM, disk read/write and the busiest GPU engine are system
  measurements. Process CPU is normalized across logical processors.
  Private memory is in MiB. During CPU work the sampler chooses the hardware
  adapter with most dedicated memory. A GPU pipeline supplies the device
  identity for subsequent samples. Check [live-device] in the corresponding
  .err file. VRAM pressure uses the larger of dedicated usage and the
  process DXGI budget percentage when available. UMA uses the budget.
- CPU chunks completed counts LZX compression calls of at least 64 bytes,
  including GPU-assisted work. CPU only includes eligible fallback plus
  unassisted work. Fallback percentage uses eligible chunks. Counters
  accumulate within a child, including secondary pipelines. Samples can
  straddle an update. Check totals against the final worker log.
- Active workers are executing a compression message. Allocated includes
  parked workers. Utilization and worker idle divide busy time by allocated
  capacity. Parser busy measures the LZX parsing interval. Parser idle
  measures enabled workers waiting on the ready queue. CPU queue depth
  counts ready messages and GPU queue depth counts pending dispatch batches.
  Worker target, lanes, batch and decoder count describe pipeline settings.
  Decoder threads reflects the latest decode call. Completed throughput
  measures ordered output in uncompressed bytes. Compression throughput
  measures LZX input. Decompression includes stored blocks in parallel groups.
  Verification measures data delivered to stream verification.
- CPU waiting for GPU measures time dispatchers spend waiting for result
  readiness. GPU lanes waiting for CPU measures time a staging slot is held
  by parsers. Dispatch idle measures queue starvation. These are host-side
  wait fractions, not device utilization. Upload and download count submitted
  transfer bytes. On integrated devices some transfers may share memory.
  Timings and point-in-time gauges can fluctuate at transitions.
- To remove both categories, including the shared V7.4 category, close publishers and run the following
  from an elevated prompt.

    .\WimPerfMon.ps1 -Uninstall

## V7.5 performance comparisons

Start with validation and the fixed baseline. Change one setting at a time.
No performance gain is assumed. Reuse the same WIM, keep telemetry settings
constant, confirm GPU execution and verification, then repeat promising
settings three times. Compare median export, verification, combined time,
download GiB and output bytes. For pure timings repeat without monitoring.

    .\Test-WimGpu.ps1 -MiB 16 -Threads 4 -Quality Short -Layout Compact -PackOffsets -FullValidation -CheckLinks -DiscardTestData
    $case.Iterations = 1
    .\Test-RealWim.ps1 @case -PublishCounters
    .\Test-RealWim.ps1 @case -PublishCounters -PackOffsets
    .\Test-RealWim.ps1 @case -PublishCounters -PrefetchParser
    .\Test-RealWim.ps1 @case -PublishCounters -PrioritizeOutput
    .\Test-RealWim.ps1 @case -PublishCounters -PruneRuns

PackOffsets packs sixteen 15-bit offsets into fifteen 16-bit words on
OpenCL Short Compact. This saves 6.25% on that plane and adds CPU unpacking.
PrefetchParser requests data ahead of the current match-cache pointer.
PrioritizeOutput lets older ready messages bypass later ones in the parser
queue without changing output order. PruneRuns is an experimental heuristic
for repeated anchors and can change size. Use it separately.

Calibrate parallel decoding without exporting any images. The following
commands verify the original WIM in full. Compare verification.csv times.
VerifyBatch and DecodeBatch independently select 8, 16 (default), 32, 64,
128 or 256 chunks. They require parallel decoding. Larger batches use more memory.
The last partial chunk always follows the original path. VerifyReadMs,
VerifyDecodeMs and VerifyHashMs in results.csv cover instrumented stream
processing only. Stages can overlap.

    foreach ($batch in 16,32,64) {
        .\Test-RealWim.ps1 @case -VerifyOnly -VerifyBatch $batch -PublishCounters
    }
    .\Test-RealWim.ps1 @case -DecodeBatch 32 -VerifyBatch 32 -PublishCounters

## Devices and optional CUDA

OpenCL Auto checks available GPU devices for compiler support, OpenCL C
1.2 or later, little endian data, work groups of 128 and local memory.
It prefers discrete memory and uses compute units times clock as a heuristic.
It also checks allocation and global memory limits before allocating.
Use -Device 'Intel' or -Device '5070 Ti' to force a case-sensitive substring.
Driver compilation or queue errors can cause CPU fallback. Capture the .err
logs for diagnosis. Intel, AMD and NVIDIA hardware need individual tests.

For the optional NVIDIA path, run this in an x64 Visual Studio Developer
PowerShell with nvcc and cl.exe available. Use a CUDA toolkit supporting
your card's target architecture. The 5070 Ti example targets sm_120.

    .\Build-Cuda.ps1 -Architecture 120
    .\Test-WimGpu.ps1 -Backend CUDA -MiB 16 -Threads 4 -CheckLinks -FullValidation -DiscardTestData

The plugin is loaded only beside libwim when explicitly requested. The build
translates a small, fixed subset of the shared kernels into a generated CUDA
header. Rebuild both components after changing GPU code. Each CUDA lane uses
pinned staging and an independent stream. OpenCL event timers do not measure
CUDA kernels. CUDA initialization failure tries OpenCL. A dispatch failure
can fall back to CPU. Sparse mode uses OpenCL only.

For a short verified, in-memory comparison of detected OpenCL devices and
the CUDA plugin if present, run the following. This reuses a cached sample
and returns a PowerShell hashtable. Compare the winner on real WIMs too.
The fastest GPU in this test may still be slower than CPU.

    $pick = .\Find-WimGpu.ps1 -Threads 4 -MiB 64 -Iterations 3
    $pick
    .\Test-WimGpu.ps1 @pick -MiB 16 -Threads 4 -CheckLinks -DiscardTestData

## Compare the patched WIM

    $v6 = "$HOME\Desktop\wimlib-v6\wimlib-1.14.5-gpu-v6-windows-x86_64-bin\wimlib-imagex.exe"
    $test = @{
        SourceWim = 'E:\sources\install.wim'
        V6Exe = $v6
        Threads = 12
        BatchChunks = 64
        Buffers = 3
        QueueDepth = 8
        WorkChunks = 4
        Iterations = 1
    }
    .\Test-RealWim.ps1 @test -Layout Dense,Compact,Tile -Quality Short

This runs CPU, V6 Short and three V7 exports. The source and every output
are verified. All exports use LZX:50 and 32 KiB chunks. Timings include
startup. The output WIMs are removed after verification unless -KeepOutputs
is supplied. Use a fast local -WorkRoot with free space for the temporary
WIMs. Keep results.csv, summary.csv and the export logs. V6 defaults to
the 5070 Ti when no filter is passed. Omit V6Exe on a machine without V6.

- Dense retains the V6 representation. Compact transfers offsets and
  reconstructs lengths on the CPU. Short uses 65536 result bytes per full
  chunk there, versus 98560 for Dense. Paired uses 131072 versus 164096.
- Tile uses a GPU cost estimate to select nonoverlapping starts within
  tiles (128 bytes by default). It returns 32768 bytes per chunk. Short only. This changes
  which matches are available and can increase WIM size. Host LZX parsing
  and Huffman output remain necessary.
- -FastParser optionally skips intermediate explicit match lengths when
  an edge loses and a long alternative remains. Compare output size too.
- -ParallelDecode enables four CPU lanes for complete groups of 16 independent
  LZX chunks in qualifying full resources. Other reads and partial tails
  use the original decoder. The script applies this to V7 CPU and V7 GPU
  exports and to verification with the V7 executable. It leaves the V6
  export unchanged. Do not combine all changes on the first test.
- -AutoTune sweeps thread and queue settings. -Telemetry adds NVIDIA data when nvidia-smi is available.
  -ReadAhead and -ScalarParser remain available. GPU chunk coverage
  measures eligible chunks, not hardware utilization.

    .\Test-RealWim.ps1 @test -Layout Compact -Quality Short,Paired -ParallelDecode
    .\Test-RealWim.ps1 @test -Layout Compact -Quality Short -FastParser
    .\Test-RealWim.ps1 @test -Layout Compact -Quality Short -Backend CUDA

Set $test.Iterations to 3 for a rotating comparison of promising modes.
For a final check, verify retained outputs independently with stock wimlib
or V6, then test Windows Setup in a disposable VM.

## Windows ISO experiments

Run the scripts in iso from elevated Windows PowerShell with ADK Deployment
Tools and trusted input. Use a new output filename for each run.

    $v7 = "$PWD\wimlib-1.14.5-gpu-v8.4-windows-x86_64-bin\wimlib-imagex.exe"
    .\iso\New-CompactWindowsIso.ps1 -RebuildOnly -SourceIso D:\Patched.iso -OutputIso D:\V7.iso -WimlibV7Path $v7 -ForceV7Output -Verbose
    .\iso\New-PatchedWindowsIso.ps1 -SourceIso D:\Server.iso -PatchFolder D:\CUs -OutputIso D:\Server-V7.iso -WimlibV7Path $v7 -Verbose

V7 handles selected-index export and final recompression. Plain -CompactWim
keeps DISM export. The V7 defaults are Short, Compact, Auto device and OpenCL.
Use -V7Device, -V7Backend, -V7Layout, -V7Quality, -V7Threads or -V7ParallelDecode
to override. The smaller verified WIM wins unless -ForceV7Output is supplied.
RC1 enables parallel decode by default and uses ranking and parsing for
OpenCL Short Compact. With -WimlibV7Path the scripts check the source,
candidate and retained WIM. Choose -V7Verify Auto (default), CPU, Resident
or CrossCheck. Use CPU verification with CUDA. Include the extra source
check in elapsed time estimates. Inspect Logs\WimVerification.csv,
Logs\WimCompression.csv and V7-export.err. DISM handles CU installation.

## Separate recapture experiment

    .\iso\Test-Recapture.ps1 -SourceWim E:\sources\install.wim -Index 1 -WorkRoot D:\WimLab

Start without packages. Optionally pass -PackagePath with an ordered list
of applicable MSU/CAB files. Use an existing local NTFS folder on a disposable
host. This single-index test applies the image, optionally services the tree
with DISM, captures a fresh archive and checks selected metadata. It retains
the entire tree and TestOnly.wim. Plan space accordingly. This test does
not recreate all original XML, Setup flags, cross-edition deduplication or
boot media. Never substitute TestOnly.wim into an installation ISO.

## Implementation references

The fork uses original changes to wimlib. Design references include the
[sliced GPU parser](https://github.com/Lasimeri/gpu-compressor/blob/main/zstd_compress.cu),
[Zstandard cost search](https://github.com/facebook/zstd/blob/dev/lib/compress/zstd_opt.c)
and [libdeflate](https://github.com/ebiggers/libdeflate/blob/master/lib/deflate_compress.c).
The upstream licence files and Khronos header licence are included.
See [CHANGELOG.md](CHANGELOG.md) for the prototype history.
