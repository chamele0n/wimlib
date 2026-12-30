# V7.7 Windows x64 GPU experiments

Use a fresh folder without spaces. Keep each executable with its own DLLs.
These examples use Windows PowerShell 5.1 and the MSYS2 CLANG64 setup from
V6. Install the vendor's OpenCL GPU runtime. The standard build does not
require the CUDA toolkit. The executable defaults to CPU compression outside
the benchmark scripts. All experimental modes produce normal LZX streams.

## V7.7 first run

Build from a fresh folder. Run the counter installation once from an
elevated Windows PowerShell window to add the Verification category.
Existing categories are preserved.

    Set-Location "$HOME\Desktop\wimlib-v7.7"
    .\Build-Windows.ps1
    .\WimPerfMon.ps1 -Install

In a fresh Windows PowerShell session in the same directory, run

    .\Test-WimPerfMon.ps1 -Seconds 10
    $v77 = @{
        SourceWim='E:\sources\install.wim'
        Threads=20; BatchChunks=64; Buffers=3; QueueDepth=8; WorkChunks=4
        Quality='Short'; Layout='Compact'; ParallelDecode=$true
        DecodeThreads=4; DecodeBatch=64; VerifyThreads=8; VerifyBatch=64
        OverlapVerify=$true; Iterations=1; PublishCounters=$true; Telemetry=$true
    }

For CSV alone replace PublishCounters with LiveMetrics. Telemetry is optional.
Keep an original copy of the WIM. Start with read-only verification.

    .\Test-RealWim.ps1 @v77 -VerifyOnly
    .\Test-RealWim.ps1 @v77 -VerifyOnly -CrossCheck
    .\Test-RealWim.ps1 @v77 -VerifyOnly -ResidentVerify
    .\Test-RealWim.ps1 @v77 -VerifyOnly -AutoVerify

Stop on a digest error or failed cross-check. CrossCheck requires GPU
coverage and verifies every stream independently on CPU. ResidentVerify
forces an attempt on eligible resources. AutoVerify times both paths on
the same first three batches, charging preparation and outstanding pacing
to the GPU. It switches to CPU when GPU time equals or exceeds CPU time.
After a win it probes every 16 batches and switches after three consecutive
losses. Cache warmth, sampling cost and concurrent work affect this estimate.
Check full wall time before choosing a default. Probe bytes count toward
GPU coverage. Each stream contributes to completion progress once.

GPU pacing is always active for these three options, including the native
CLI. One batch is outstanding at most. The worker starts at up to 60%
duty, uses elapsed batch time to delay the next launch and can rise five
points after two healthy readings up to 80% by default. The caller checks
pressure between batches about once a second. Three consecutive high
samples on one resource lower duty by ten points down to 10%. The batch
limit shrinks below 50% and 30% duty. Default pressure thresholds are
90% busiest GPU engine, 75% physical RAM and 85% VRAM. Missing GPU
readings prevent increases. Duty controls submission time. Instantaneous
utilization can reach 100%. AdaptiveVerify separately adjusts CPU decoder
threads. Adaptive and Profile control compression.

    .\Test-RealWim.ps1 @v77 -VerifyOnly -ResidentVerify -AdaptiveVerify -MaxGpuPercent 85 -VerifyDutyPercent 70 -GpuHighSamples 3

For larger whole LZX resources, cross-check before timing. The default
limit is 256 KiB, with 512 and 1024 KiB experimental. The fixed batch
budget stays at 16 MiB. Unsupported streams and device failures go to CPU.
Digest mismatches abort verification.

    .\Test-RealWim.ps1 @v77 -VerifyOnly -CrossCheck -ResidentLimitKiB 1024
    .\Test-RealWim.ps1 @v77 -VerifyOnly -ResidentVerify -ResidentLimitKiB 1024

Open another PowerShell window while a test runs.

    .\Show-WimPerfMon.ps1 -View Verification

Check verification.csv or results.csv for selection, probe timings,
concurrent CPU volume, GPU coverage and OpenCL stage timings. MissingEvents
indicates incomplete timing data. Live.csv records per-sample stage times,
CPU throughput assigned alongside GPU batches, duty and queue occupancy.
The queue gauge can miss short batches. The CPU volume counts whole groups
assigned during dispatch, even if one side finishes early.

For final comparisons repeat the CPU baseline and the winning option three
times. Aim to beat the prior 22.8 s source check with zero errors. Keep
GPU compression within 2% of 51.93 s and size within 1% of the CPU WIM
on the same patched image. These are comparison targets on the test PC.

    $v77.Iterations=3
    .\Test-RealWim.ps1 @v77 -GpuRank -GpuParse
    .\Test-RealWim.ps1 @v77 -GpuRank -GpuParse -AutoVerify

Four integrity threads are the benchmark default. Use -IntegrityThreads 1
for the serial control. The full benchmark keeps source and CPU output
checks on CPU. The selected verifier applies to the V7.7 GPU output.
CombinedSec includes export and output verification. WorkflowSec adds
source verification once and excludes DISM and ISO creation.

### Windows command line

    $exe = ".\wimlib-1.14.5-gpu-v7.7-windows-x86_64-bin\wimlib-imagex.exe"
    & $exe verify E:\sources\install.wim --gpu-crosscheck
    & $exe verify E:\sources\install.wim --gpu-verify
    & $exe verify E:\sources\install.wim --gpu-verify-auto
    & $exe export E:\sources\install.wim all .\gpu-test.wim --recompress --compress=LZX:50 --chunk-size=32768 --gpu --adaptive-workers
    & $exe export E:\sources\install.wim all .\cpu-test.wim --recompress --compress=LZX:50 --chunk-size=32768 --cpu-only --adaptive-workers

Use new output filenames. The default remains CPU compression in a clean
environment. --gpu selects OpenCL Short Compact for eligible compression.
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

    Set-Location "$HOME\Desktop\wimlib-v7.7"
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

    $v7 = "$PWD\wimlib-1.14.5-gpu-v7.7-windows-x86_64-bin\wimlib-imagex.exe"
    .\iso\New-CompactWindowsIso.ps1 -RebuildOnly -SourceIso D:\Patched.iso -OutputIso D:\V7.iso -WimlibV7Path $v7 -ForceV7Output -Verbose
    .\iso\New-PatchedWindowsIso.ps1 -SourceIso D:\Server.iso -PatchFolder D:\CUs -OutputIso D:\Server-V7.iso -WimlibV7Path $v7 -Verbose

V7 handles selected-index export and final recompression. Plain -CompactWim
keeps DISM export. The V7 defaults are Short, Compact, Auto device and OpenCL.
Use -V7Device, -V7Backend, -V7Layout, -V7Quality, -V7Threads or -V7ParallelDecode
to override. The smaller verified WIM wins unless -ForceV7Output is supplied.
Inspect Logs\WimCompression.csv and V7-export.err. DISM handles CU installation.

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
