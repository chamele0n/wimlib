# V8.1 parallel ISO servicing preview

Use elevated 64-bit Windows PowerShell 5.1, local NTFS scratch storage and the
Windows ADK Deployment Tools (Oscdimg). Keep the iso folder and WimAdaptive.ps1
together, including for sequential builds. Use trusted scripts, packages,
binaries and work directories writable only by trusted administrators.
Test on copies. Parallel DISM has only been exercised with mock workers here.

## Build on the GPU machine

Extract the complete source tree. With the existing MSYS2 CLANG64 setup run

    Set-Location "$HOME\Desktop\wimlib-v8.1"
    .\Build-Windows.ps1 -Package
    .\Test-WimRelease.ps1 -RequireGpu
    .\tests\edition-scheduler.ps1
    .\tests\edition-handoff.ps1

The scheduler test deliberately prints worker failure and missing-counter
warnings. The handoff test starts two PowerShell processes using text fixtures.

## Repeat the Server 2019 workload

Use the same unmodified source, updates, trust settings and boot options as
the baseline. The folder should contain exactly 01-KB5005112-x64.msu,
02-KB5062557-x64.msu and 03-KB5143582-x64.msu for this comparison.
This reproduces the benchmark package list. Review prerequisites separately
for other media. Leave component cleanup off for this test.

    $build = @{
        SourceIso = 'C:\temp\en-us_windows_server_2019_updated_aug_2021_x64_dvd_a6431a28.iso'
        PatchFolder = 'C:\temp\2019-ISO-SlipstreamUpdates'
        WorkRoot = 'C:\IsoAB\V81'
        KeepIndex = 2,4
        ExpectedRollupBuild = 9625
        WimlibPath = "$PWD\wimlib-1.14.5-gpu-v8.1-windows-x86_64-bin\wimlib-imagex.exe"
        V7Threads = 20
        ForceV7Output = $true
        NoProfileCache = $true
        BootTrustPolicy = 'Require'
    }
    $output = "C:\IsoAB\Server2019-81-$(Get-Date -Format yyyyMMdd-HHmmss).iso"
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

    .\iso\New-PatchedWindowsIso.ps1 @build -ParallelServicing -ResumeFrom 'C:\IsoAB\V81\<previous-run>' -OutputIso 'C:\IsoAB\resumed.iso'

Use the actual run directory containing Jobs. Only resume trusted local runs.
Completed checkpoints must match the input fingerprint, WIM digest, name,
index and any recorded inventory and trust hashes. A mismatch stops the run.
Start fresh without -ResumeFrom if the inputs change. Successful runs normally
release their own completed job WIMs. Use -KeepWorkspace to retain them.
Earlier workspaces and failed attempts remain available for diagnosis.
