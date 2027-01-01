# V8.2 parallel ISO servicing preview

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

    Set-Location "$HOME\Desktop\wimlib-v8.2"
    .\Build-Windows.ps1 -Package
    .\Test-WimRelease.ps1 -RequireGpu
    .\tests\edition-scheduler.ps1
    .\tests\edition-handoff.ps1

The scheduler test deliberately prints worker failure and missing-counter
warnings. The handoff test starts two PowerShell processes using text fixtures.

## V8.2 preflight without installing updates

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
        WimlibPath = "$PWD\wimlib-1.14.5-gpu-v8.2-windows-x86_64-bin\wimlib-imagex.exe"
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
