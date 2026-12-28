# V7.2 Windows x64 GPU experiments

Use a fresh folder without spaces. Keep each executable with its own DLLs.
These examples use Windows PowerShell 5.1 and the MSYS2 CLANG64 setup from
V6. Install the vendor's OpenCL GPU runtime. The standard build does not
require the CUDA toolkit. The executable defaults to CPU compression outside
the benchmark scripts. All experimental modes produce normal LZX streams.

## Build and smoke test

    Set-Location "$HOME\Desktop\wimlib-v7.2"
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
  The controller estimates cost from the prelaunch Windows CPU sample
  and subsequent load changes. A cold run starts at the minimum.
- The active GPU batch starts at up to 32 chunks (at least one work unit).
  -BatchChunks sets the allocation ceiling. Try 128 after comparing 64.
  GPU load controls batch growth. A starved dispatcher holds its batch.
  Each two-sample throughput trial can reverse its own change if improvement
  is below -MinGainPercent 3. A GPU transfer regression raises the required
  improvement by two points. Probe one resource at a time for attribution.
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
  after 30 days. Warm runs can start at 75% of the learned worker count
  if baseline CPU and physical memory have headroom.
- Inspect gpuSource and memorySource. PDH matches the selected adapter
  and takes its busiest engine. Missing data is -1. On NVIDIA, two missed
  readings enable an optional NVML fallback from System32 when a unique
  model name matches. The driver library requires no toolkit. -DisableNvml
  isolates PDH. Unknown GPU utilization inhibits GPU expansion. DXGI budget
  pressure can still reduce dispatch concurrency. -Telemetry records
  independent nvidia-smi samples when installed. No custom counters are
  registered. Search export stderr for [adaptive] counter and nvml entries.
- Parallel decoding defaults on for adaptive real WIM runs. -DecodeThreads
  and -VerifyThreads accept 1 through 8 and default to 4. Verification uses
  its own fixed decoder count. Do not infer hardware load from GPU coverage.
- Test -Layout Adaptive separately. This changes the set of matches and may
  change output size. It chooses Tile for chunks with sufficiently frequent
  repeated samples (-TileThreshold 35), otherwise Compact with selective
  alternate matches. Tile and Adaptive require Short. Use -TileSize 64, 128
  or 256. For ISO builds pass -Adaptive with -WimlibV7Path and optionally
  -V7Layout Adaptive. DISM servicing remains independent of tuning.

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

    $v7 = "$PWD\wimlib-1.14.5-gpu-v7.2-windows-x86_64-bin\wimlib-imagex.exe"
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
