# wimlib GPU 8.0 RC1 for Windows x64

This fork is based on wimlib 1.14.5. RC1 is a test build. Preserve your
original media. No real Windows installation or NVIDIA benchmark has yet
been reported for this candidate.

## Build and validate

Extract the entire source archive. Use Windows PowerShell 5.1 and the
existing MSYS2 CLANG64 environment. On a new setup use -InstallPrerequisites
with Build-Windows.ps1. Restart after a core MSYS2 update if prompted.

    Set-Location "$HOME\Desktop\wimlib-v8.0-rc1"
    .\Build-Windows.ps1 -Package
    .\Test-WimRelease.ps1 -RequireGpu
    $exe = "$PWD\wimlib-1.14.5-gpu-v8.0-rc1-windows-x86_64-bin\wimlib-imagex.exe"
    & $exe --version

-Package runs the CPU and simulated fallback smoke tests before creating
a dated binary ZIP and SHA256 sidecar. A build without -Package produces
the executable directory only. Keep its DLLs together. Provide the matching
source and licenses alongside any shared binaries. Test the extracted binary
folder on a clean machine without MSYS2 on PATH before distribution.

Run Test-WimRelease.ps1 without -RequireGpu on an actual CPU-only host,
passing -Exe with the full extracted executable path. The script creates
8 MiB of temporary source data, captures, verifies, extracts, and compares
SHA256 for each file. It also checks a truncated WIM, conflicting flags and
an unsupported cross-check. OpenCL is disabled only in the simulated child
processes. -RequireGpu adds hardware capture and strict cross-checks. Leave
the test directory intact for diagnosis if anything fails.

## Everyday commands

    & $exe verify E:\sources\install.wim --cpu-only --adaptive-workers
    & $exe verify E:\sources\install.wim --gpu --no-gpu-cache
    & $exe verify E:\sources\install.wim --gpu
    & $exe verify E:\sources\install.wim --gpu
    & $exe export E:\sources\install.wim all .\rc1-new.wim --recompress --compress=LZX:50 --chunk-size=32768 --gpu
    if ($LASTEXITCODE -eq 0) { & $exe verify .\rc1-new.wim --cpu-only }

Use a fresh output filename for every export. CPU operation remains the
default in a clean environment. --adaptive-workers can be combined with
either compression mode. --gpu on verify selects automatic verification.
--gpu-verify requests GPU work with CPU fallback. --gpu-crosscheck requires
GPU coverage and compares eligible resources with CPU checks. A digest
mismatch fails verification. Unsupported resources stay on CPU.

The CLI keeps up to 64 small hints in %LOCALAPPDATA%\wimlib-8-rc1.
They expire after 24 hours and depend on executable and WIM metadata,
CPU, GPU, driver and tuning options. A hint affects scheduling only.
A cold or inconclusive trial may leave no hint. Look for warm=1 or
cached CPU in the next run. Cache lookup occurs after device discovery
and startup. --no-gpu-cache with verify --gpu bypasses reads and writes.
Test-RealWim.ps1 maintains its own cache controlled by -NoProfileCache.

## Release gates

1. Run the [benchmark sequence](GPU-START-HERE.md) on the patched image.
   Check RetryChunks, RecoveredEvents, MissingEvents, peak queue depth and
   workflow time. Record repeated NVIDIA saturation and any CPU fallback.
   Recovered events have real timestamps. Missing durations remain unknown.
2. Test additional available standalone images. Include unpatched Server
   2019, another Server release and Windows 11 where possible.

       .\Test-WimCompatibility.ps1 -SourceWim 'C:\WimTest\Original.wim','E:\sources\install.wim' -Telemetry

   Compare CPU and Auto. Require GPU cross-checks only for eligible images.
3. From elevated Windows PowerShell with ADK Deployment Tools, generate a
   fresh ISO. This example deliberately keeps the GPU candidate for testing.

       .\iso\New-CompactWindowsIso.ps1 -RebuildOnly -SourceIso D:\Patched.iso -OutputIso D:\RC1.iso -WimlibPath $exe -WimVerify Auto -ForceV7Output -Verbose
       .\iso\Test-WimReleaseIso.ps1 -Iso D:\RC1.iso -ExpectedIndexes 2 -CrossCheck

   Adjust the expected index count to your source. The checker supports x64
   WIM media, mounts read-only and detaches only its own mount. It checks
   setup files, DISM index enumeration, CPU verification of both WIMs and
   optional install.wim cross-check. CU servicing still uses DISM.
4. In SCVMM use disposable blank VMs. Test Gen 2 UEFI with your normal
   Secure Boot policy and Gen 1 BIOS with an IDE DVD drive. Connect the
   console before starting each VM. Confirm Setup shows the retained indexes,
   complete installation, eject the DVD, reboot from disk and check the
   installed edition and build. Record failures and keep servicing logs.

Future work includes wider GPU resource eligibility, further GPU-resident
stages and native CUDA tuning. RC1 targets the tested OpenCL design.
