# V8.5 parallel ISO servicing preview

Use elevated 64-bit Windows PowerShell 5.1, local NTFS scratch storage and the
Windows ADK Deployment Tools (Oscdimg). Keep the iso folder and WimAdaptive.ps1
together, including for sequential builds. Use trusted scripts, packages,
binaries and work directories writable only by trusted administrators.
Test on copies. Parallel DISM has only been exercised with mock workers here.

## Quick mount comparison before building

From the extracted source root in elevated Windows PowerShell 5.1 run

    $iso = 'C:\temp\en-us_windows_server_2019_updated_aug_2021_x64_dvd_a6431a28.iso'
    .\iso\Test-WimMount.ps1 -SourceIso $iso -Index 2
    .\iso\Test-WimMount.ps1 -SourceIso $iso -Index 2 -Inventory -Close Save

Alternatively use -SourceWim 'E:\sources\install.wim'. No compiler, fork,
patches or Oscdimg required. Default runs normal then optimized with discard.
Use -Iterations 2 for AB/BA or -Index 2,4 to test both in sequence.
Each trial exports a fresh private WIM. Successful trials remove only that file
unless -KeepWim. See Trials.csv and DISM logs under C:\WimTest\MountTests.
Allow space for a full edition and scratch. Save without updates does not
measure the cost of committing changed files. Compare TotalExclExportSec
including inventory to identify deferred work. Neither trial builds an ISO.

## Patch options

- Use -ServicingMode OptimizedMount or -OptimizeMount to opt in.
- Keep -IntegrityPolicy Strict for reference builds. Balanced requires the
  parallel fork workflow. It saves the separate intermediate worker verify,
  retaining source and final verification, DISM checks and checkpoint hashes.
  It cannot detect all worker corruption as early as Strict.
- Patch mode writes Logs\Summary.csv, BuildSteps.csv, EditionTimings.csv and, for adaptive
  launches with a complete subsequent observation window, LaunchAccuracy.csv.
  Error is observed minus predicted percentage points. Next values are demand
  estimates that may exceed 100%. The first launch uses a baseline estimate.
- Telemetry-<run>.zip is created beside the run folder unless -NoTelemetryZip.
  It contains host paths, command lines and inventories. Review before sharing.
  Summary time excludes ZIP creation. External stopwatch time includes it.

## Build on the GPU machine

Extract the complete source tree. With the existing MSYS2 CLANG64 setup run

    Set-Location "$HOME\Desktop\wimlib-v8.5"
    .\Build-Windows.ps1 -Package
    .\Test-WimRelease.ps1 -RequireGpu
    .\tests\edition-scheduler.ps1
    .\tests\edition-handoff.ps1

The scheduler test deliberately prints worker failure and missing-counter
warnings. The handoff test starts two PowerShell processes using text fixtures.

## V8.5 filesystem comparison

Use a new source directory and elevated x64 Windows PowerShell 5.1.
Existing PerfMon registrations from V8.4 are compatible. The commands below
assume the same Server 2019 media on E and a fresh PowerShell session.

    Set-Location "$HOME\Desktop\wimlib-v8.5"
    .\Build-Windows.ps1 -Package
    .\Test-WimRelease.ps1 -RequireGpu -TestQueues

    $case85 = @{
        SourceWim = 'E:\sources\install.wim'
        Index = 2
        Threads = 20
        Mode = 'ApplyCapture'
        CaptureEngine = 'GPU'
        WimReaders = 8
        ApplyWorkers = 8
        CaptureReaders = 16
        CaptureBufferMiB = 64
        PublishCounters = $true
        DiscardOutputWim = $true
    }
    .\iso\Test-EditionRoundTrip.ps1 @case85
    .\iso\Test-EditionRoundTrip.ps1 @case85 -PipelineApply -ReadyCapture
    .\iso\Test-EditionRoundTrip.ps1 @case85 -PipelineApply -ReadyCapture -AsyncCapture
    .\iso\Test-EditionRoundTrip.ps1 @case85 -PipelineApply -ReadyCapture -AsyncCapture -GpuApply

Run the first pair first. The stages are timed separately. Use the third
and fourth runs to isolate completion ports and GPU decode. Keep the same
source and telemetry settings. The test retains a separate expanded Windows
tree per run even when it discards the WIM. Check free space between runs.
Do not reuse a VHDX base for an apply timing comparison.

Compare total Apply, Capture and TotalSec in each Logs\RoundTrip85.csv.
File creation and metadata work migrates into dataNs during pipelining.
Worker durations overlap. A drop in filesNs alone is insufficient evidence.
Record the printed run directories for any follow-up. A V8.3 rerun can wait
until V8.5 controls show a repeatable slowdown.

- -PipelineApply schedules complete, hash-checked, single-target unnamed
  streams up to 1 MiB. Ordinary jobs create and write with one synchronous
  handle, closes it and reopens for metadata. Use a fresh empty target.
  A collision fails deferred creation. Explicit DOS names are created serially
  before data extraction. Eligible workers reopen these files for writes and
  metadata. The precreated count is included in scheduled. Hard links,
  ADS, reparse and encrypted entries, sparse and
  compressed files and larger streams retain the established path. The final
  directory pass waits for all jobs. Up to 16 jobs share a 16 MiB payload pool.
  Progress for deferred entries counts admission during file structure setup.
- -ReadyCapture selects a completed independent file before a slow one.
  After two reader windows the oldest file has priority. Non-solid WIM resource
  order and exact output bytes can vary. Compare extracted content and verify.
- -AsyncCapture uses Windows threadpool I/O for eligible NT handles. Failed
  submissions or incomplete reads use the regular reader. Check [capture85]
  async, bypass, maxWaitNs and reads10ms / reads100ms. -FixedReaders starts
  at the requested count and retains CPU and memory pressure protection.
- -GpuApply uses the OpenCL LZX kernel for selected full 32 KiB batches,
  with feedback from the verification duty controller. Unsupported batches
  retry on CPU. Three device failures disable further attempts in that apply.
  Host digest mismatches fail extraction. Check [decode85] gpuChunks.
  CaptureEngine applies only to compression. Omit -GpuApply for CPU apply.
- -RangeKiB accepts 256 (default), 512, 1024, 2048 or 4096 on the round trip,
  full recapture builds and Test-DirectWim.ps1. Each reader owns a buffer
  of this size. Larger ranges move more work into CPU reader threads and
  can reduce GPU eligibility. Test separately with -RangeKiB 1024.
- Use -AdaptiveApply, -AdaptiveReaders or -AdaptiveCompression separately.
  -Adaptive enables all three unless explicitly overridden. -FileGroups
  separately enables parallel creation of eligible hard-link groups.
  This option stays off by default following the V8.4 slowdown.

Native child settings are WIMLIB_PIPE_APPLY, WIMLIB_FILE_GROUPS,
WIMLIB_READY_CAPTURE, WIMLIB_ASYNC_CAPTURE, WIMLIB_FIXED_READERS and
WIMLIB_RANGE_KIB. GPU apply also requires WIMLIB_GPU_APPLY,
WIMLIB_GPU_RESIDENT and WIMLIB_GPU_PARALLEL_DECODE enabled. Use the scripts
to scope these settings to the correct child. In full builds choose
ApplyCapture or VirtualDisk. DISM still installs packages. Mount mode
does not use this filesystem pipeline.

## V8.5 direct export and adaptive I/O

Use elevated Windows PowerShell 5.1. Build first, then run the release test
with -RequireGpu -TestQueues. Register the extra category once with
.\WimPerfMon.ps1 -Install. Existing categories remain in place.

    $quick = @{ SourceWim='E:\sources\install.wim'; Index=2; Threads=20 }
    foreach($n in 0,4){
        .\iso\Test-DirectWim.ps1 @quick -WimReaders $n -PublishCounters -DiscardOutputWim
    }
    .\iso\Test-EditionRoundTrip.ps1 @quick -CaptureEngine GPU -Adaptive -PublishCounters

The first pair uses the same existing export path, LZX level 50 and OpenCL.
Zero selects the ordinary input path. Check Queued and Logs\Direct.err.
Use -Engine CPU for a CPU control or -CompressionLevel 35 through 100 to
vary LZX effort. Verification runs independently on CPU. ExportSec includes
publisher setup when enabled. No mount, expanded tree, CU installation or
ISO creation occurs during direct export. It copies only the selected index.
Compare the round trip separately against the V8.3 settings below.

WIMLIB_WIM_READERS enables up to 16 Windows file handles. The bounded queue
defaults to 256 KiB of payload per reader. Eligible raw and 32 KiB LZX
resources are read and decoded by CPU tasks. Use [input84] workerNs for
those tasks. Main-thread readNs and decodeNs exclude their work. The caller hashes and delivers
data in order to extraction or compression. Larger resources drain the queue
and retain normal processing. Solid, recovery, pipable and mixed-source lists
use the standard reader. There is no GPU DMA or CAB servicing in this path.

For ApplyCapture or VirtualDisk, -Adaptive enables adaptive apply concurrency
and capture reader, payload and compressor tuning. Default ceilings with
this switch are 8 apply workers, 8 WIM readers, 16 capture readers,
128 MiB capture payload and 3 GPU lanes. Override with
-ApplyWorkers, -WimReaders, -CaptureReaders, -CaptureBufferMiB (32 to 512)
and -GpuLanes (1 to 8). Explicit zero disables the corresponding reader or
apply queue. The full ISO workflow divides a 512 MiB payload ceiling across
possible simultaneous captures. Other compressor and driver allocations are
additional. The scheduler for concurrent editions remains separate.

The adaptive buffer starts at up to 64 MiB. Repeated budget stalls with
ordered wait and headroom permit growth. Three consecutive high RAM samples
at 75 percent halve the budget. Existing requests finish. Trials that lose
over ten percent of the smoothed processing rate roll back after three windows.
For native tools use WIMLIB_IO_ADAPTIVE=1, WIMLIB_CAPTURE_MIB and
WIMLIB_GPU_SLOTS alongside reader limits and --adaptive-workers.

Use .\Show-WimPerfMon.ps1 -View Filesystem during an active phase. Each
child gets a separate instance. Apply is phase 6. Inspect [input84], [scan84],
[capture84] and linkedGroups in the logs. Keep a verified output for boot
testing. -DiscardOutputWim deletes only the new standalone output WIM after
verification. Expanded trees, VHDX files, logs and old test runs stay intact.

    .\iso\Get-WimTestArtifacts.ps1 | Sort-Object GiB -Descending | Select-Object -First 30

This inventory skips reparse points and expanded trees. It may include
source media and parent disks. It never deletes files.

### Fork references

- [jkj range I/O](https://github.com/jkj/wimlib/blob/ab1085a2b64832b5695f5ca9412cd24d6c8aa678/include/wimlib.h) informed the private reader design.
- [jclab-joseph](https://github.com/jclab-joseph/wimlib/commit/9a1e35d5a24d6550779d903d5509138906aa8ec7) identified MinGW wildcard expansion.
- [cruz-jordan](https://github.com/cruz-jordan/wimlib/blob/2a0c0d7ad70ed730f782a86103e9ff569211dcb6/README.FORK.md) inspired exposing compression effort and checking image XML.
- [elasota CAB work](https://github.com/elasota/wimlib/commit/d697387942f31104607d6b546b0e635706b9ed37) informed E8 boundary tests. Independent WIM blocks retain the existing signed translation logic and dictionary reset.

## V8.3 baseline settings in V8.5

Use fresh output on a trusted local NTFS volume. After building, run these
in elevated 64-bit Windows PowerShell. Use the same unmodified source as
the previous benchmark. No patches or ISO creation are required.

    .\Test-WimRelease.ps1 -RequireGpu -TestQueues
    $quick = @{
        SourceWim = 'E:\sources\install.wim'
        Index = 2
        CaptureEngine = 'GPU'
        Threads = 20
        WorkRoot = 'C:\WimTest\RoundTrip'
    }
    .\iso\Test-EditionRoundTrip.ps1 @quick -Mode ApplyCapture -CaptureReaders 8 -ApplyWorkers 4

For a control, omit both numeric options. For attribution, run with just one
option. Repeat with -Mode VirtualDisk without a base cache to include apply.
Use -CaptureEngine CPU in the splat to test CPU compression independently.
Each run retains a tree or VHDX and WIM. Avoid simultaneous benchmarks.

Both options are experimental and also available on New-PatchedWindowsIso
for ApplyCapture and VirtualDisk. Use a quiescent source and an empty target.
Zero selects the existing path. Native child environment equivalents are
WIMLIB_CAPTURE_READERS and WIMLIB_APPLY_WORKERS. The PowerShell worker also
enables parallel LZX decode for the apply child when ApplyWorkers is nonzero.
Apply uses CPU and filesystem workers unless -GpuApply is specified.

- CaptureReaders (1-64) caps concurrent read/hash requests per capture.
  Start at up to four. Grow by two after two one-second windows with over
  5% ordered read wait, CPU below 85% and RAM below 70%. Halve after three
  consecutive readings at 75% RAM or 90% CPU. Sample at ordered completions.
  By default 64 MiB of queued input per capture, excluding compressor memory.
  Streams over 8 MiB, EFS, snapshots and allocation failures use normal
  reads. No new queue for solid, pipable or mixed WIM inputs. Compression
  can still reread incompressible streams when rewriting them uncompressed.
- ApplyWorkers (2-24) caps creation and metadata jobs per batch. Keep hard
  links, explicit short-name creation, reparse points and encrypted entries
  ordered. Serialize siblings during creation and apply directory metadata
  in reverse order. Up to four copied writes can overlap decoding for
  ordinary single-target streams of at least 256 KiB. Drain before close.
- Inspect Logs\Apply.err and Logs\Capture.err for [apply83] and [capture83].
  Worker timings are sums. Compare Timings.csv wall times and orderedReadWaitNs.
  dedupNs now covers the coordinator lookup plus any serial prehash work.
  A smaller dedupNs alone does not prove a faster build. Check actual queue
  coverage, WIM verification, edition identity and boot before deployment.

## V8.5 preflight without installing updates

After building, use a mounted source ISO or a local original WIM. Confirm
the source index. Run one trial at a time. These retain the applied tree or
disk and WIM for inspection. Use trusted, disposable local NTFS work folders.

    .\tests\capture-policy.ps1
    .\tests\recapture-fixture.ps1
    $quick = @{ SourceWim='E:\sources\install.wim'; Index=2; CaptureEngine='GPU' }
    .\iso\Test-EditionRoundTrip.ps1 @quick -Mode ApplyCapture
    .\iso\Test-EditionRoundTrip.ps1 @quick -Mode VirtualDisk
    .\iso\Test-EditionRoundTrip.ps1 @quick -Mode VirtualDisk -EnableBaseCache
    .\iso\Test-EditionRoundTrip.ps1 @quick -Mode VirtualDisk -EnableBaseCache

The two cache runs compare cold preparation to reuse with the same work root.
Check Timings.csv, Capture.csv, Capture.err, Verify.log, Original.xml and
Captured.xml in the worker Logs. This measures preparation and capture without
the CU workload. Do not treat it as Setup or updated image validation.

VirtualDisk requires the Hyper-V PowerShell and Storage modules, working
VHDX support and a free drive letter per worker. Only a newly created, attached,
identity-checked RAW virtual disk is initialized. Windows assigns a letter to
the NTFS partition. Each edition uses its own Applied subdirectory. The default
64 GiB virtual capacity is a maximum. The dynamic file grows during apply.
There is no artificial initial allocation or filler file.

## Repeat the Server 2019 workload

Use the same unmodified source, updates, trust settings and boot options as
the baseline. The folder should contain exactly 01-KB5005112-x64.msu,
02-KB5062557-x64.msu and 03-KB5143582-x64.msu for this comparison.
This reproduces the benchmark package list. Review prerequisites separately
for other media. Leave component cleanup off for this test.

    $build = @{
        SourceIso = 'C:\temp\en-us_windows_server_2019_updated_aug_2021_x64_dvd_a6431a28.iso'
        PatchFolder = 'C:\temp\2019-ISO-SlipstreamUpdates'
        WorkRoot = 'C:\WimTest\IsoServicing'
        KeepIndex = 2,4
        ExpectedRollupBuild = 9625
        WimlibPath = "$PWD\wimlib-1.14.5-gpu-v8.5-windows-x86_64-bin\wimlib-imagex.exe"
        V7Threads = 20
        ForceV7Output = $true
        NoProfileCache = $true
        BootTrustPolicy = 'Require'
    }
    $output = "C:\WimTest\Server2019-81-$(Get-Date -Format yyyyMMdd-HHmmss).iso"
    $timer = [Diagnostics.Stopwatch]::StartNew()
    .\iso\New-PatchedWindowsIso.ps1 @build -OutputIso $output -ParallelServicing -MaxConcurrentImages 2 -Verbose
    $timer.Stop()
    $timer.Elapsed

Use the source root for these commands. In the packaged binary directory set
WimlibPath to "$PWD\wimlib-imagex.exe". Omit WimlibPath, ForceV7Output and
V7Threads for a DISM-only build. The historical V7 option names are retained.
The scheduler is independent of adaptive GPU compression.

Compare total time against 01:24:04 for RC1 and 01:26:30 for stock on this PC.
For a fresh control repeat with a new output filename and omit both
-ParallelServicing and -MaxConcurrentImages. To isolate overhead, keep
-ParallelServicing and set -MaxConcurrentImages 1. Time the full script each
time. A single comparison includes background activity and disk cache effects.

## Alternative full builds

Use the same $build above after testing the baseline. Use a different output for
every invocation. These options affect the isolated patch pipeline only.

    $build.Remove('ForceV7Output')
    $build.Remove('NoProfileCache')
    $jobs = @{ ParallelServicing=$true; MaxConcurrentImages=2; CaptureEngine='Auto' }
    .\iso\New-PatchedWindowsIso.ps1 @build @jobs -ServicingMode ApplyCapture -OutputIso C:\WimTest\Directory.iso -Verbose
    .\iso\New-PatchedWindowsIso.ps1 @build @jobs -ServicingMode VirtualDisk -EnableBaseCache -OutputIso C:\WimTest\Disk.iso -Verbose

- ApplyCapture leaves the expanded directory under each attempt, even on
  success. Use disposable storage. Avoid recursive cleanup through reparse
  points. VirtualDisk releases its own successful disk after ISO publication
  unless -KeepWorkspace. Failure retains diagnostic files and detached disks.
- -EnableBaseCache (or -UseDifferencingDisk) creates a pristine parent per
  source digest, index and capacity in WorkRoot\Bases or -BaseCachePath. Never
  move or modify a parent while children exist. Each job uses a fresh child.
  There is no monthly chain of superseded CU states. To reuse quick-test bases
  specify the same -BaseCachePath, e.g. C:\WimTest\RoundTrip\Bases.
- Before capture, the VHDX is detached and hashed. -ResumeFrom can reopen
  a matching serviced disk read-only when a previous capture failed. Use
  the same trusted inputs and engine settings. An automatic retry starts fresh.
- Auto prefers OpenCL with CPU spillover. Default -MaxGpuCaptures 1,
  -MaxCpuCaptures 1 and -CpuCaptureThreads 4. GPU uses V7Threads. The parent
  waits at least six seconds between overlapping grants and checks live load.
  It can use recent CPU and GPU times to wait for a faster slot. This heuristic
  has no calibrated slowdown model. NoProfileCache disables persistent history.
  Missing readings serialize captures and Auto uses CPU. GPU requires confirmed
  coverage. CPU forces CPU capture only. Source and final verification have
  their own -WimVerify policy. A waiting worker times out after 30 minutes.
- Recapture uses the fork's OpenCL Short/Compact preset for --gpu. Existing
  compression profile and quality overrides only apply to optional final
  -RecompressAfterCapture. Without that switch, the coordinator verifies the
  merged WIM directly. Inspect Capture.csv per edition instead of WimCompression.csv.
- Before trusting media, compare original and captured metadata, permissions,
  links, package states and installed editions. Verify both BIOS and UEFI in
  disposable VMs. Keep Strict for these tests.

## Inspect the result

- In the reported run directory check Logs\Scheduler.csv for Active equal
  to 2 and Jobs\Index-*\Attempt-*\steps.log for overlapping package and
  commit times. NextCPU, NextRAM, NextDisk and NextGPU are predicted percentages.
- Check Logs\IndexMap.csv and FinalWimIndexes.csv for Standard then Datacenter.
  Compare Logs\Index-*\Packages-After.csv and inspect WimCompression.csv,
  WimVerification.csv and ISO-SHA256.csv. Check actual GPU execution and fallback.
- Boot both editions in disposable VMs and confirm the installed revision
  after reboot. Test both BIOS and UEFI before using the ISO for deployment.

## How jobs run

Each worker exports one retained source index as image 1 into its own WIM.
Only selected images receive packages, serially in the specified order.
Each attempt has a private mount, scratch directory, package inventory and logs.
DISM handles package installation and commit. With the fork supplied, each
worker verifies its committed WIM on CPU. The parent waits for all results,
checks trust agreement, appends in source order to a shared WIM and checks
the index map. Final GPU recompression and ISO validation run once.

Adaptive admission is on by default. The coordinator samples system CPU,
physical RAM, busiest physical disk and busiest GPU engine via CIM. It waits
for five readings at least one second apart before starting and again after
each launch. Change this with -ObservationSeconds. The first worker requires
current load below the limits. Further launches also require projected room
using observed increases, average per-worker cost, minimum reserves and
learned stage costs. Defaults are CPU 85%, RAM 75%, disk 90% and GPU 85%.
Override with -MaxCpuPercent, -MaxRamPercent, -MaxDiskPercent and -MaxGpuPercent.
A rolling average or three consecutive high samples can hold the next launch.
Jobs already in progress drain normally. A later CU can exceed the limits.
With no active jobs, five minutes of continuous blocking stops the build.
Missing counters restrict new jobs to serial execution. Fixed concurrency
uses -AdaptiveScheduling:$false and still checks free space.

Omit -NoProfileCache to reuse up to 30 days of successful scheduling history
for matching host and input settings under WorkRoot. Budget space for every
single-edition WIM until publication, concurrent scratch, merged WIM, candidate
and ISO. Estimates cannot guarantee free space during servicing or retries.

## Recovery

One fresh retry per failed edition is enabled by default. Set -EditionRetries 0
to disable. A failure limits future launches to one. Review stderr.txt,
error.txt and Logs under the failed attempt. Check outstanding mounts before
removing any files. Do not remove a workspace or detach the source while
workers are active. After a failure, keep the original inputs unchanged and run

    .\iso\New-PatchedWindowsIso.ps1 @build -ParallelServicing -ResumeFrom 'C:\WimTest\IsoServicing\<previous-run>' -OutputIso 'C:\WimTest\resumed.iso'

Use the actual run directory containing Jobs. Only resume trusted local runs.
Completed checkpoints must match the input fingerprint, WIM digest, name,
index and any recorded inventory and trust hashes. A mismatch stops the run.
Start fresh without -ResumeFrom if the inputs change. Successful runs normally
release their own completed job WIMs. Use -KeepWorkspace to retain them.
Earlier workspaces and failed attempts remain available for diagnosis.
