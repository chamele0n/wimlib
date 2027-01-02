#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Slipstreams ordered MSU/CAB packages into a Windows installation ISO.
.DESCRIPTION
    Copies a source ISO, services selected install.wim indexes offline, saves
    package inventories, and creates a dual BIOS/UEFI UDF ISO with Oscdimg.
    The source ISO and packages are never modified. A failed run preserves its
    working directory and logs. The script does not service boot.wim, WinRE,
    or Windows Setup Dynamic Update packages.

    Supply only OS-applicable x64 (for Server 2019) MSU/CAB packages. Order
    packages using unique numeric filename prefixes (01-, 02-, ...) or
    -PackageOrder. The script does not infer servicing prerequisites.

    Build progress counts completed operations, not elapsed time. A DISM
    operation can take several minutes. Use -Verbose for timings, log paths,
    Robocopy output and additional diagnostic details.
.EXAMPLE
    .\New-PatchedWindowsIso.ps1 -RebuildOnly -SourceIso D:\Patched.iso -OutputIso D:\Smaller.iso -CleanupComponentStore -CompactWim
.PARAMETER ParallelServicing
    Patch each edition in a private WIM, then merge in source order.
    Keep the iso scripts together. See SERVICING.md before testing.
.PARAMETER AdaptiveScheduling
    Sample the host before launching each job. Defaults on in parallel mode.
.PARAMETER ResumeFrom
    Trusted previous run directory containing completed edition jobs.
.PARAMETER CleanupComponentStore
    Run offline DISM /StartComponentCleanup without /ResetBase. Patch mode
    cleans only serviced editions after packages are applied. RebuildOnly and
    IndexOnly clean all retained editions without adding any packages.
    Pending package actions or WinSxS\pending.xml skip cleanup for that index.
    See Logs\Index-*\CleanupStatus.txt. Other DISM failures stop publication.
    Use -CompactWim to export the result and reclaim unused WIM resources.
.EXAMPLE
    .\New-PatchedWindowsIso.ps1 -RebuildOnly -CompactWim -SourceIso D:\Patched.iso -OutputIso D:\Compact.iso
.PARAMETER WimlibV7Path
    Path to your trusted V8.5 wimlib-imagex.exe. Uses wimlib to export selected
    editions before DISM servicing and enables final install.wim
    compaction with experimental GPU LZX. Plain -CompactWim uses DISM.
    See Logs/WimCompression.csv and V8.5-export.err in the run directory.
.PARAMETER V7Quality
    Short (default), Paired or Legacy. Batch 64, slots 3, queue 8, work 4.
.PARAMETER V7Threads
    Export thread count, default 12.
.PARAMETER V7Layout
    Compact (default), Dense or experimental Tile (Short only).
.PARAMETER V7Backend
    OpenCL (default) or CUDA with the optional plugin.
.PARAMETER V7Verify
    With -WimlibV7Path verify source and candidate WIMs using Auto (default),
    CPU, Resident or CrossCheck. GPU verification requires V8.5 OpenCL.
.PARAMETER PipelineIntegrity
    Overlap integrity table reads and digest jobs. Defaults to enabled.
.PARAMETER V7ParallelDecode
    Try four CPU lanes for full 32 KiB LZX resources.
.PARAMETER V7Device
    GPU device name substring, default 'Auto'.
.PARAMETER ForceV7Output
    Use a verified V8.5 export even when it is equal or larger in size.
    Does not bypass validation or overwrite an existing ISO.
.PARAMETER CompactWim
    Export all retained editions after servicing to a fresh install.wim with
    maximum WIM compression. Requires additional temporary workspace for one
    WIM. Keep the staged original if the new file is not smaller. Does not
    remove packages, reset the component store, or convert the WIM to ESD.
.EXAMPLE
    .\New-PatchedWindowsIso.ps1 -RebuildOnly -SourceIso D:\Server2019-Patched.iso -OutputIso D:\Server2019-UEFI.iso -UefiNoPrompt
.EXAMPLE
    .\New-PatchedWindowsIso.ps1 -RebuildOnly -MediaPath D:\IsoServicing\Run\Media -OutputIso D:\Server2019-UEFI.iso -UefiNoPrompt
.PARAMETER RebuildOnly
    Restage an existing ISO or a complete, previously serviced Media folder.
    Retains all editions without adding packages. Cleanup mounts the WIM only when requested.
    Requires Oscdimg. Use a completed build, not an interrupted workspace.
.PARAMETER UefiNoPrompt
    Select the source efisys_noprompt.bin for Gen 2. BIOS is unchanged.
    Eject the DVD or restore disk-first boot before Setup restarts.
.PARAMETER UefiNoPromptPath
    Explicit path to a matching x64 efisys_noprompt.bin if absent on the ISO.
    Use only a trusted boot image compatible with the VM's Secure Boot keys.
.EXAMPLE
    .\New-PatchedWindowsIso.ps1 -SourceIso D:\Server.iso -PatchFolder D:\Patches -OutputIso D:\Patched.iso -Verbose
.EXAMPLE
    .\New-PatchedWindowsIso.ps1 -SourceIso 'D:\ISO\Server2019.iso' `
        -PatchFolder 'D:\Patches\Server2019' `
        -OutputIso 'D:\ISO\Server2019-Patched.iso' `
        -ImageIndex 2 -ExpectedRollupBuild 9625
.EXAMPLE
    .\New-PatchedWindowsIso.ps1 -SourceIso 'D:\ISO\Server2019.iso' `
        -PatchFolder 'D:\Patches\Server2019' `
        -PackageOrder @('windows10.0-kb5005112-x64.msu',
                        'windows10.0-kb5062557-x64.msu',
                        'windows10.0-kb5143582-x64.msu') `
        -OutputIso 'D:\ISO\Server2019-Patched.iso'
.EXAMPLE
    .\New-PatchedWindowsIso.ps1 -SourceIso D:\Server.iso -PatchFolder D:\Patches -OutputIso D:\Reduced.iso -KeepIndex 2,4
    Keeps and patches source indexes 2 and 4, now output indexes 1 and 2.
.EXAMPLE
    .\New-PatchedWindowsIso.ps1 -SourceIso D:\Server.iso -PatchFolder D:\Patches -OutputIso D:\Reduced.iso -RemoveIndex 1,3 -ImageIndex 4
    Removes source indexes 1 and 3 and patches only source index 4.
    Use either keep or remove. Source order is preserved. Review unattended
    Setup files that select editions by index against Logs\IndexMap.csv.
    Per-index log folders use output numbers.
.EXAMPLE
    .\New-PatchedWindowsIso.ps1 -SourceIso D:\Server.iso -ListIndexes
    Returns image objects without creating a workspace or requiring Oscdimg.
.EXAMPLE
    .\New-PatchedWindowsIso.ps1 -SourceIso D:\Server.iso -IndexOnly -KeepIndex 2,4 -OutputIso D:\Desktop.iso
    Rebuilds the ISO without applying packages. -RemoveIndex is also supported.
.PARAMETER BootTrustPolicy
    Require (default for patching) needs a nonempty boot.stl from a serviced
    image or -BootTrustListPath. Warn allows a missing candidate with a warning.
    Preserve (default for IndexOnly and RebuildOnly) keeps the original media file, if any.
    With IndexOnly and RebuildOnly, Require accepts a nonempty original file or an override.
    Overrides must match the target Windows version and architecture. The
    script checks file presence and copy integrity, not OS compatibility.
.PARAMETER SpaceReserveGB
    Extra GiB to leave free per volume, default 2. Before copying, estimate
    each media copy as source ISO size plus package bytes per serviced index.
    Budget an extra 1 GiB for export only or 8 GiB plus twice the package
    bytes for servicing. Actual DISM expansion can vary. Before ISO creation,
    check again using the sum of staged file sizes plus 128 MiB for metadata.
.NOTES
    Run in elevated 64-bit Windows PowerShell 5.1 on a healthy Windows host.
    Install Windows ADK Deployment Tools (oscdimg.exe) first.
    Use a local, writable NTFS work directory with ample free space.
    Test the resulting ISO and complete first-boot servicing in a disposable VM.
#>

[CmdletBinding(DefaultParameterSetName='Patch')]
param(
    [switch]$PipelineApply,
    [switch]$FileGroups,
    [switch]$GpuApply,
    [switch]$ReadyCapture,
    [switch]$AsyncCapture,
    [switch]$FixedReaders,
    [switch]$AdaptiveApply,
    [switch]$AdaptiveReaders,
    [switch]$AdaptiveCompression,
    [ValidateSet(256,512,1024,2048,4096)][int]$RangeKiB=256,
    [ValidateRange(0,64)][int]$CaptureReaders=0,
    [ValidateRange(0,24)][int]$ApplyWorkers=0,
    [ValidateRange(32,512)][int]$CaptureBufferMiB=64,
    [ValidateRange(0,16)][int]$WimReaders=0,
    [ValidateRange(1,8)][int]$GpuLanes=3,
    [switch]$PublishCounters,
    [ValidateSet('GPU','CPU','Auto')][string]$CaptureEngine='Auto',
    [ValidateRange(1,4)][int]$MaxGpuCaptures=1,
    [ValidateRange(1,8)][int]$MaxCpuCaptures=1,
    [ValidateRange(1,64)][int]$CpuCaptureThreads=4,
    [ValidateRange(16,512)][int]$VhdMaxSizeGB=64,
    [switch]$EnableBaseCache,
    [Alias('UseDifferencingDisk')][switch]$Differencing,
    [string]$BaseCachePath,
    [switch]$RecompressAfterCapture,
    [ValidateSet('Mount','OptimizedMount','ApplyCapture','VirtualDisk')][string]$ServicingMode='Mount',
    [switch]$OptimizeMount,
    [ValidateSet('Strict','Balanced')][string]$IntegrityPolicy='Strict',
    [switch]$NoTelemetryZip,
    [Parameter(ParameterSetName='Patch')][switch]$ParallelServicing,
    [Parameter(ParameterSetName='Patch')][switch]$AdaptiveScheduling=$true,
    [Parameter(ParameterSetName='Patch')][ValidateRange(1,16)][int]$MaxConcurrentImages=2,
    [Parameter(ParameterSetName='Patch')][ValidateRange(10,100)][int]$MaxDiskPercent=90,
    [Parameter(ParameterSetName='Patch')][ValidateRange(5,60)][int]$ObservationSeconds=5,
    [Parameter(ParameterSetName='Patch')][ValidateRange(0,3)][int]$EditionRetries=1,
    [Parameter(ParameterSetName='Patch')][ValidateNotNullOrEmpty()][string]$ResumeFrom,
    [Parameter(Mandatory, ParameterSetName='Patch', Position=0)]
    [Parameter(Mandatory, ParameterSetName='List', Position=0)]
    [Parameter(Mandatory, ParameterSetName='Filter', Position=0)]
    [Parameter(Mandatory, ParameterSetName='Rebuild', Position=0)]
    [ValidateNotNullOrEmpty()]
    [string]$SourceIso,

    [Parameter(Mandatory, ParameterSetName='Folder')]
    [ValidateNotNullOrEmpty()]
    [string]$MediaPath,

    [Parameter(Mandatory, ParameterSetName='Rebuild')]
    [Parameter(Mandatory, ParameterSetName='Folder')]
    [switch]$RebuildOnly,

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [switch]$CompactWim,

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [Alias('WimlibPath')][ValidateNotNullOrEmpty()][string]$WimlibV7Path,

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [ValidateSet('Short','Paired','Legacy')][string]$V7Quality = 'Short',

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [ValidateRange(1,64)][int]$V7Threads = [math]::Min(20,[Environment]::ProcessorCount),

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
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
    [ValidateRange(1,8)][int]$VerifyThreads=8,
    [Alias('WimVerify')][ValidateSet('Auto','CPU','Resident','CrossCheck')][string]$V7Verify='Auto',
    [ValidateSet(1,2,4,8)][int]$VerifyQueueDepth=8,
    [ValidateRange(10,90)][int]$VerifyDutyPercent=70,
    [switch]$PipelineIntegrity=$true,
    [ValidateSet('64','128','256')][int]$TileSize=128,
    [ValidateRange(0,100)][int]$TileThreshold=35,
    [switch]$NoProfileCache,
    [ValidateSet('Compact','Dense','Tile','Adaptive')][string]$V7Layout = 'Compact',

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [ValidateSet('OpenCL','CUDA')][string]$V7Backend = 'OpenCL',

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [switch]$V7ParallelDecode=$true,

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [ValidateNotNullOrEmpty()][string]$V7Device = 'Auto',

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [switch]$ForceV7Output,

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [Alias('ComponentCleanup','StartComponentCleanup')]
    [switch]$CleanupComponentStore,

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [switch]$UefiNoPrompt,

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [ValidateNotNullOrEmpty()]
    [string]$UefiNoPromptPath,

    [Parameter(Mandatory, ParameterSetName='List')]
    [switch]$ListIndexes,

    [Parameter(Mandatory, ParameterSetName='Filter')]
    [switch]$IndexOnly,

    [Parameter(Mandatory, ParameterSetName='Patch', Position=1)]
    [ValidateNotNullOrEmpty()]
    [string]$PatchFolder,

    [Parameter(Mandatory, ParameterSetName='Patch', Position=2)]
    [Parameter(Mandatory, ParameterSetName='Filter', Position=1)]
    [Parameter(Mandatory, ParameterSetName='Rebuild', Position=1)]
    [Parameter(Mandatory, ParameterSetName='Folder', Position=1)]
    [ValidateNotNullOrEmpty()]
    [string]$OutputIso,

    [Parameter(ParameterSetName='Patch')]
    # All index arguments refer to the original source. Default: patch all retained.
    [ValidateNotNullOrEmpty()]
    [ValidateRange(1, 65535)]
    [int[]]$ImageIndex,

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [ValidateNotNullOrEmpty()]
    [ValidateRange(1, 65535)]
    [int[]]$KeepIndex,

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [ValidateNotNullOrEmpty()]
    [ValidateRange(1, 65535)]
    [int[]]$RemoveIndex,

    # Optional exact filenames, in installation order; must list all packages.
    [Parameter(ParameterSetName='Patch')]
    [string[]]$PackageOrder = @(),

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [ValidateNotNullOrEmpty()]
    [string]$WorkRoot = (Join-Path $env:SystemDrive 'WimTest\IsoServicing'),

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [string]$OscdimgPath,

    # Optional final cumulative update revision, e.g. 9625 for build 17763.9625.
    [Parameter(ParameterSetName='Patch')]
    [ValidateRange(1, 65535)]
    [int]$ExpectedRollupBuild,

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    # Optional known-good boot.stl matching the target OS and architecture.
    [string]$BootTrustListPath,

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [ValidateSet('Require','Warn','Preserve')]
    [string]$BootTrustPolicy,

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [ValidateRange(0, 65535)]
    [int]$SpaceReserveGB = 2,

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    [ValidatePattern('^[A-Za-z0-9_-]{1,32}$')]
    [string]$VolumeLabel = 'WINDOWS_PATCHED',

    [Parameter(ParameterSetName='Patch')]
    [Parameter(ParameterSetName='Filter')]
    [Parameter(ParameterSetName='Rebuild')]
    [Parameter(ParameterSetName='Folder')]
    # Keep media files as well as logs after success.
    [switch]$KeepWorkspace
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
foreach($control85 in 'AdaptiveApply','AdaptiveReaders','AdaptiveCompression'){
    if($Adaptive -and !$PSBoundParameters.ContainsKey($control85)){Set-Variable -Name $control85 -Value $true}
}
if($FixedReaders -and $AdaptiveReaders){throw 'Choose either -FixedReaders or -AdaptiveReaders. With -Adaptive specify -AdaptiveReaders:$false for fixed starts.'}
if($AdaptiveReaders -or $ReadyCapture -or $AsyncCapture -or $FixedReaders){
    if(!$PSBoundParameters.ContainsKey('CaptureReaders')){$CaptureReaders=16}
    if(!$CaptureReaders){throw 'Capture queue options require a positive CaptureReaders value.'}
}
if($AdaptiveApply -or $PipelineApply -or $FileGroups -or $GpuApply){
    if(!$PSBoundParameters.ContainsKey('ApplyWorkers')){$ApplyWorkers=8}
    if($ApplyWorkers -lt 2){throw 'Apply queue options require at least two ApplyWorkers.'}
    if(!$PSBoundParameters.ContainsKey('WimReaders')){$WimReaders=8}
}
if($AdaptiveReaders -and !$PSBoundParameters.ContainsKey('CaptureBufferMiB')){$CaptureBufferMiB=128}
$io85=@{
    Pipe=[bool]$PipelineApply;Groups=[bool]$FileGroups;Gpu=[bool]$GpuApply;Range=$RangeKiB
    Ready=[bool]$ReadyCapture;Async=[bool]$AsyncCapture;Fixed=[bool]$FixedReaders
    ApplyTune=[bool]$AdaptiveApply;ReaderTune=[bool]$AdaptiveReaders;CompressTune=[bool]$AdaptiveCompression
}

function Write-Step {
    param([string]$Message)
    Write-Host ('[{0:yyyy-MM-dd HH:mm:ss}] {1}' -f (Get-Date), $Message)
}

function Complete-BuildStep {
    $seconds=[math]::Round($build.Timer.Elapsed.TotalSeconds,3)
    Write-Verbose ("Step {0} took {1:N1} seconds." -f $build.Step,$seconds)
    try{
        [pscustomobject]@{Step=$build.Step;Task=$build.Task;Seconds=$seconds;EndUTC=[datetime]::UtcNow.ToString('o')} |
            Export-Csv -LiteralPath "$logRoot\BuildSteps.csv" -Append -NoTypeInformation -Encoding UTF8
    }catch{Write-Warning "Step timing unavailable. $_"}
}
function Start-BuildStep {
    param([string]$Message)
    if ($build.Step) {
        Complete-BuildStep
    }
    $build.Task=$Message
    $build.Timer.Restart()
    $build.Step++
    $status = "Step $($build.Step)/$($build.Total) - $Message"
    Write-Step $status
    $percent = [math]::Floor(100.0 * ($build.Step - 1) / $build.Total)
    Write-Progress -Id 710 -Activity 'Building Windows ISO' -Status $status -PercentComplete $percent
}

function Get-IsoDigest {
    param([string]$Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    $stream = $null
    try {
        $stream = [IO.File]::OpenRead($Path)
        $buffer = New-Object byte[] (4MB)
        $previous = -1
        while (($read = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            [void]$sha.TransformBlock($buffer, 0, $read, $null, 0)
            $percent = [int][math]::Floor(100.0 * $stream.Position / $stream.Length)
            if ($percent -ne $previous) {
                Write-Progress -Id 711 -ParentId 710 -Activity 'Calculating SHA256' -Status "$percent% read" -PercentComplete $percent
                $previous = $percent
            }
        }
        [void]$sha.TransformFinalBlock($buffer, 0, 0)
        [BitConverter]::ToString($sha.Hash).Replace('-', '')
    }
    finally {
        if ($stream) { $stream.Dispose() }
        $sha.Dispose()
        Write-Progress -Id 711 -ParentId 710 -Activity 'Calculating SHA256' -Completed
    }
}

function Find-Oscdimg {
    param([string]$ExplicitPath)

    if ($ExplicitPath) {
        $item = Get-Item -LiteralPath $ExplicitPath -ErrorAction Stop
        if ($item.PSIsContainer -or $item.Name -ine 'oscdimg.exe') {
            throw 'OscdimgPath must identify oscdimg.exe.'
        }
        return $item.FullName
    }

    $command = Get-Command 'oscdimg.exe' -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($command) {
        return $command.Source
    }

    $programFiles = @(${env:ProgramFiles(x86)}, $env:ProgramFiles) |
        Where-Object { $_ } | Select-Object -Unique

    foreach ($root in $programFiles) {
        foreach ($architecture in @('amd64', 'x86')) {
            $candidate = Join-Path $root (
                'Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\{0}\Oscdimg\oscdimg.exe' -f $architecture
            )
            if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                return $candidate
            }
        }
    }
    throw 'oscdimg.exe not found. Install Windows ADK Deployment Tools or supply -OscdimgPath.'
}

function Get-OrderedPackages {
    param(
        [string]$Folder,
        [string[]]$Order
    )

    $files = @(Get-ChildItem -LiteralPath $Folder -File |
        Where-Object { $_.Extension -in @('.msu', '.cab') })

    if ($files.Count -eq 0) {
        throw "No MSU or CAB packages found directly in $Folder."
    }

    if ($Order -and $Order.Count -gt 0) {
        if ($Order.Count -ne $files.Count) {
            throw '-PackageOrder must list every MSU/CAB file in the folder exactly once.'
        }

        $seen = @{}
        foreach ($name in $Order) {
            if ($seen.ContainsKey($name)) {
                throw "Duplicate package in -PackageOrder: $name"
            }

            $match = @($files | Where-Object { $_.Name -ieq $name })
            if ($match.Count -ne 1) {
                throw "Package not found in patch folder: $name"
            }

            $seen[$name] = $true
            $match[0]
        }
        return
    }

    if ($files.Count -eq 1) {
        return $files[0]
    }

    $numbered = foreach ($file in $files) {
        if ($file.Name -notmatch '^(\d{1,9})[-_]') {
            throw "Cannot determine package order for $($file.Name). Use numbered prefixes or -PackageOrder."
        }
        [PSCustomObject]@{
            Sequence = [int]$Matches[1]
            File     = $file
        }
    }

    if (@($numbered | Group-Object Sequence | Where-Object Count -gt 1).Count -gt 0) {
        throw 'Package numeric prefixes must be unique.'
    }

    $numbered | Sort-Object Sequence | ForEach-Object { $_.File }
}

function New-IndexPlan {
    param($Images, [int[]]$Keep, [int[]]$Remove, [int[]]$Service)
    if ($Keep -and $Remove) { throw 'Choose either -KeepIndex or -RemoveIndex.' }
    $ids = @($Images | ForEach-Object { [int]$_.ImageIndex })
    foreach ($id in (@($Keep) + @($Remove) + @($Service))) {
        if ($null -ne $id -and $id -notin $ids) { throw "Source WIM index $id does not exist." }
    }
    $retained = @($Images | Where-Object {
        (-not $Keep -or $_.ImageIndex -in $Keep) -and $_.ImageIndex -notin $Remove
    } | Sort-Object { [int]$_.ImageIndex })
    if (!$retained.Count) { throw 'At least one image must remain.' }
    foreach ($id in $Service) {
        if ($id -notin $retained.ImageIndex) { throw "Cannot patch excluded source index $id." }
    }
    $n = 0
    foreach ($img in $retained) {
        $n++
        [pscustomobject]@{
            SourceIndex = [int]$img.ImageIndex
            OutputIndex = $n
            ImageName = $img.ImageName
            Service = (-not $Service -or $img.ImageIndex -in $Service)
        }
    }
}

function Assert-IndexPlan {
    param($Plan, $Actual)
    if ($Actual.Count -ne $Plan.Count) { throw 'Unexpected WIM image count.' }
    foreach ($row in $Plan) {
        $found = @($Actual | Where-Object { $_.ImageIndex -eq $row.OutputIndex })
        if ($found.Count -ne 1 -or $found[0].ImageName -cne $row.ImageName) {
            throw "Unexpected WIM image at output index $($row.OutputIndex)."
        }
    }
}

function Get-SpaceInfo {
    param([string]$Directory)
    $path = $Directory.TrimEnd('\') + '\'
    try {
        $v = @(Get-Volume -FilePath $path -ErrorAction Stop)
        if ($v.Count -ne 1 -or !$v[0].UniqueId -or $null -eq $v[0].SizeRemaining) {
            throw 'Volume identity or free space unavailable.'
        }
        [pscustomobject]@{ Id=$v[0].UniqueId; Free=[long]$v[0].SizeRemaining; Folder=$Directory }
    }
    catch {
        # Storage may not enumerate a mapped drive or UNC share.
        $fs = New-Object -ComObject Scripting.FileSystemObject
        $drive = $fs.GetDrive($fs.GetDriveName($path))
        if ($drive.DriveType -ne 3) { throw "Cannot check free space for $Directory. $_" }
        $share = $drive.ShareName
        if (!$share) { $share = $fs.GetDriveName($path) }
        [pscustomobject]@{ Id=$share.TrimEnd('\'); Free=[long]$drive.AvailableSpace; Folder=$Directory }
    }
}

function Assert-FreeSpace {
    param($Volume, [long]$Bytes, [long]$Reserve)
    $needed = $Bytes + $Reserve
    $message = '{0} needs an estimated {1:N2} GiB including reserve. Available space is {2:N2} GiB.' -f $Volume.Folder, ($needed/1GB), ($Volume.Free/1GB)
    if ($Volume.Free -lt $needed) { throw "Insufficient disk space. $message" }
    Write-Step $message
}

function Invoke-V7Process {
    param([string]$Label, [string[]]$Options, [string]$Logs, [switch]$Accelerate)
    $base = Join-Path $Logs "V8.5-$Label"
    $p = [Diagnostics.Process]::new()
    $started = $false
    try {
        $si = $p.StartInfo
        $si.FileName = $WimlibV7Path
        $si.WorkingDirectory = Split-Path -LiteralPath $WimlibV7Path
        # Arguments are fixed options and Windows file names, never directory paths.
        $si.Arguments = ($Options | ForEach-Object { '"' + $_ + '"' }) -join ' '
        $si.UseShellExecute = $false
        $si.CreateNoWindow = $true
        $si.RedirectStandardOutput = $true
        $si.RedirectStandardError = $true
        $vars = $si.EnvironmentVariables
        foreach ($key in @($vars.Keys)) {
            if ($key -like 'WIMLIB_GPU*') { $vars.Remove($key) }
        }
        $vars['WIMLIB_GPU'] = '0'
        $vars['WIMLIB_GPU_PIPE_INTEGRITY']="$([int][bool]$PipelineIntegrity)"
        $vars['WIMLIB_GPU_INTEGRITY_THREADS']='4'
        $vars['WIMLIB_GPU_DECODE_BATCH']='64'
        if($Options[0] -eq 'verify'){
            $vars['WIMLIB_GPU_METRICS']='1'
            $vars['WIMLIB_GPU_DEVICE']=$V7Device
            $vars['WIMLIB_GPU_READ_AHEAD']="$([int][bool]$V7ParallelDecode)"
            $vars['WIMLIB_GPU_OVERLAP']="$([int][bool]$V7ParallelDecode)"
            $vars['WIMLIB_GPU_VERIFY_AUTO']="$([int][bool]$V7ParallelDecode)"
            if($V7Verify -ne 'CPU'){
                $vars['WIMLIB_GPU_RESIDENT']='1'
                $vars['WIMLIB_GPU_VERIFY_CHOOSE']="$([int]($V7Verify -eq 'Auto'))"
                $vars['WIMLIB_GPU_CROSSCHECK']="$([int]($V7Verify -eq 'CrossCheck'))"
                $vars['WIMLIB_GPU_VERIFY_QUEUES']="$VerifyQueueDepth"
                $vars['WIMLIB_GPU_VERIFY_DUTY']="$VerifyDutyPercent"
                $vars['WIMLIB_GPU_NVML']="$([int](!$DisableNvml))"
            }
            foreach($k in 'MAX_CPU','MAX_GPU','MAX_RAM','MAX_VRAM','GPU_SAMPLES','RAM_SAMPLES','VRAM_SAMPLES'){
                $vars["WIMLIB_GPU_$k"]=[string]$policy.Vars[$k]
            }
            if(!$MaxGpuPercent -and $Profile -eq 'Manual'){$vars['WIMLIB_GPU_MAX_GPU']='85'}
        }
        if($V7ParallelDecode){
            $vars['WIMLIB_GPU_PARALLEL_DECODE']='1'
            $vars['WIMLIB_GPU_DECODERS']=if($Accelerate){"$DecodeThreads"}else{"$VerifyThreads"}
        }
        if ($Accelerate) {
            $script:runCache=Set-WimPolicy $vars $policy "iso-$V7Layout-$V7Quality" $V7Threads
            if($V7Layout -eq 'Compact' -and $V7Quality -eq 'Short' -and $V7Backend -eq 'OpenCL'){
                $vars['WIMLIB_GPU_RANK']='1'
                $vars['WIMLIB_GPU_PARSE']='1'
            }
            $vars['WIMLIB_GPU_LAYOUT']=$V7Layout
            $vars['WIMLIB_GPU_BACKEND']=$V7Backend
            $vars['WIMLIB_GPU'] = '1'
            $vars['WIMLIB_GPU_DEVICE'] = $V7Device
            $vars['WIMLIB_GPU_QUALITY'] = $V7Quality
            $vars['WIMLIB_GPU_METRICS'] = '1'
            $vars['WIMLIB_GPU_BATCH'] = '64'
            $vars['WIMLIB_GPU_SLOTS'] = '3'
            $vars['WIMLIB_GPU_QUEUE'] = '8'
            $vars['WIMLIB_GPU_WORK'] = '4'
        }
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $started = $p.Start()
        if (!$started) { throw "Cannot start $WimlibV7Path" }
        $stdout = $p.StandardOutput.ReadToEndAsync()
        $stderr = $p.StandardError.ReadToEndAsync()
        while (!$p.WaitForExit(250)) { Start-Sleep -Milliseconds 1 }
        $timer.Stop()
        [IO.File]::WriteAllText("$base.out", $stdout.Result)
        $diag = $stderr.Result.Replace([string][char]0,'')
        [IO.File]::WriteAllText("$base.err", $diag)
        if ($p.ExitCode -ne 0) { throw "V8.5 $Label failed (exit $($p.ExitCode)). See $base.err" }
        if($Options[0] -eq 'verify'){
            $choice=if($diag -match '\[resident-choice\] mode=(\w+)'){$Matches[1]}else{'CPU'}
            if($V7Verify -eq 'CrossCheck' -and $choice -ne 'crosscheck'){throw "GPU cross-check unconfirmed. See $base.err"}
            if($V7Verify -ne 'CPU' -and $choice -in 'CPU','fallback','unavailable'){
                Write-Step "V8.5 $Label finished with CPU verification. See $base.err for details."
            }
            [pscustomobject]@{Step=$Label;Requested=$V7Verify;Choice=$choice;Seconds=[math]::Round($timer.Elapsed.TotalSeconds,3)} |
                Export-Csv -LiteralPath (Join-Path $Logs 'WimVerification.csv') -Append -NoTypeInformation -Encoding UTF8
        }
        [pscustomobject]@{ Seconds = $timer.Elapsed.TotalSeconds; Diagnostics = $diag }
    }
    finally {
        if ($started -and !$p.HasExited) { $p.Kill(); $p.WaitForExit() }
        $p.Dispose()
    }
}

function Get-V7Coverage {
    param([string]$Diagnostics)
    $gpu = $cpu = $completed = 0L
    $bad = $false
    foreach ($m in [regex]::Matches($Diagnostics,'v7 completed chunks=(\d+)')) {
        $completed += [long]$m.Groups[1].Value
    }
    foreach ($m in [regex]::Matches($Diagnostics,'v7 worker=\d+ eligible=(\d+) gpu=(\d+) cpu=(\d+) failed=([01])')) {
        $g = [long]$m.Groups[2].Value
        $c = [long]$m.Groups[3].Value
        if (($g+$c) -ne [long]$m.Groups[1].Value) { $bad = $true }
        $gpu += $g
        $cpu += $c
    }
    if ($bad -or $gpu -ne $completed -or !($gpu+$cpu)) {
        throw 'Cannot confirm V8.5 chunk counts. Check the V8.5 build and V8.5-export.err.'
    }
    $mode = if (!$gpu) { 'Fallback' } elseif ($cpu) { 'Hybrid' } else { 'GPU' }
    if ($mode -ne 'GPU' -or $Diagnostics -match 'CPU fallback|OpenCL op=|failed=1') {
        Write-Warning "V8.5 execution $mode. Review V8.5-export.err for fallback or OpenCL errors."
    }
    [pscustomobject]@{ Mode=$mode; GPU=$gpu; CPU=$cpu }
}

function Compress-StagedWim {
    param($Wim, $Plan, $ScratchPath, $Logs, [long]$Reserve)
    $beforeBytes = (Get-Item -LiteralPath $Wim).Length
    Assert-FreeSpace (Get-SpaceInfo $ScratchPath) ($beforeBytes + 512MB) $Reserve
    $candidate = Join-Path $ScratchPath ('compact-' + [guid]::NewGuid().ToString('N') + '.wim')
    $stats = [ordered]@{
        Engine='DISM'; Execution='CPU'; Quality='Max'; Threads=$null; DeviceFilter=$null
        GpuChunks=$null; CpuFallbackChunks=$null; ExportSeconds=$null; VerifySeconds=$null
        BeforeBytes=$beforeBytes; CandidateBytes=$null; Selected=$false
    }
    if ($WimlibV7Path) {
        Start-BuildStep "Recompressing all retained indexes with V8.5 $V7Quality ($V7Threads threads)."
        $result = Invoke-V7Process export @('export',$Wim,'all',$candidate,'--recompress',
            '--compress=LZX:50','--chunk-size=32768',"--threads=$V7Threads",'--include-integrity') $Logs -Accelerate
        $coverage = Get-V7Coverage $result.Diagnostics
        $stats.Engine = 'wimlib-V8.5'
        $stats.Layout=$V7Layout
        $stats.Adaptive=$policy.Enabled
        $stats.ProfileName=$policy.Profile
        $stats.ParallelDecode=$V7ParallelDecode.IsPresent
        $stats.Backend=if(!$coverage.GPU){'CPU'}elseif($result.Diagnostics -match 'backend=CUDA' -and $result.Diagnostics -match 'CUDA unavailable'){'Mixed'}elseif($result.Diagnostics -match 'backend=CUDA'){'CUDA'}else{'OpenCL'}
        if($stats.Backend -ne $V7Backend){Write-Warning "Requested $V7Backend, observed $($stats.Backend)"}
        $stats.Execution = $coverage.Mode
        $stats.Quality = $V7Quality
        $stats.Threads = $V7Threads
        $stats.DeviceFilter = $V7Device
        $stats.GpuChunks = $coverage.GPU
        $stats.CpuFallbackChunks = $coverage.CPU
        $stats.ExportSeconds = [math]::Round($result.Seconds,3)
        Write-Step "V8.5 $($coverage.Mode) - GPU chunks $($coverage.GPU), CPU fallback chunks $($coverage.CPU)."
        Start-BuildStep 'Verifying the exported WIM with wimlib and checking indexes with DISM.'
        $check = Invoke-V7Process verify @('verify',$candidate) $Logs
        $stats.VerifySeconds = [math]::Round($check.Seconds,3)
        Write-Step "V8.5 verification took $($stats.VerifySeconds) seconds."
    }
    else {
        $timer = [Diagnostics.Stopwatch]::StartNew()
        foreach ($row in $Plan) {
            $id = $row.OutputIndex
            Start-BuildStep "Compacting index $id of $($Plan.Count) - $($row.ImageName)"
            $options = @{
                SourceImagePath = $Wim
                SourceIndex = $id
                DestinationImagePath = $candidate
                CheckIntegrity = $true
                ScratchDirectory = $ScratchPath
                LogPath = Join-Path $Logs "Compact-$id.log"
            }
            # DISM accepts CompressionType only when creating a new destination.
            if ($id -eq 1) { $options.CompressionType = 'Max' }
            Export-WindowsImage @options | Out-Host
        }
        $stats.ExportSeconds = [math]::Round($timer.Elapsed.TotalSeconds,3)
    }
    Assert-IndexPlan $Plan @(Get-WindowsImage -ImagePath $candidate)
    $afterBytes = (Get-Item -LiteralPath $candidate).Length
    if ($afterBytes -le 0) { throw 'Empty WIM export.' }
    if($WimlibV7Path -and $policy.Enabled){
        Save-WimSamples $result.Diagnostics $Logs 'V8.5-export' $script:runCache ($coverage.Mode -eq 'GPU' -and $stats.Backend -eq $V7Backend)
    }
    $stats.CandidateBytes = $afterBytes
    $stats.Selected = ($afterBytes -lt $beforeBytes) -or ($WimlibV7Path -and $ForceV7Output)
    if ($stats.Selected) {
        Move-Item -LiteralPath $candidate -Destination $Wim -Force
    }
    else {
        Remove-Item -LiteralPath $candidate -Force
        Write-Step 'Export did not reduce install.wim. Keeping the staged original.'
        if ($WimlibV7Path) {
            Write-Step 'Verifying the retained original with V7.'
            $null = Invoke-V7Process retained @('verify',$Wim) $Logs
        }
    }
    $report = Join-Path $Logs 'WimCompression.csv'
    [pscustomobject]$stats | Export-Csv -LiteralPath $report -NoTypeInformation -Encoding UTF8
    Write-Step ('{0} export {1:N3} s. Original {2:N2} MiB, candidate {3:N2} MiB. Candidate selected = {4}.' -f
        $stats.Engine,$stats.ExportSeconds,($beforeBytes/1MB),($afterBytes/1MB),$stats.Selected)
    Write-Step "Compression report: $report"
}

function Test-BuildSpace {
    param($WorkVolume, $OutputVolume, [long]$SourceBytes, [long]$PackageBytes, [int]$Count, [long]$Reserve, [switch]$Compact,[long]$ExtraWork=0)
    $mediaBytes = $SourceBytes + $PackageBytes * $Count
    $scratchBytes = if ($Count) { 8GB + 2L * $PackageBytes } else { 1GB }
    $workBytes = $mediaBytes + $scratchBytes + $ExtraWork
    $outputBytes = $mediaBytes + 128MB
    # The temporary WIM is gone before the output ISO is created.
    if ($Compact -and $WorkVolume.Id -ne $OutputVolume.Id) { $workBytes += $mediaBytes + 512MB }
    if ($WorkVolume.Id -eq $OutputVolume.Id) {
        Assert-FreeSpace $WorkVolume ($workBytes + $outputBytes) $Reserve
    }
    else {
        Assert-FreeSpace $WorkVolume $workBytes $Reserve
        Assert-FreeSpace $OutputVolume $outputBytes $Reserve
    }
}

function Resolve-MediaTrust {
    param($Policy, $Candidate, $MediaPath, [bool]$FilterOnly)
    if ($Candidate) {
        Copy-Item -LiteralPath $Candidate -Destination $MediaPath -Force
        Write-Step "Copied boot.stl from $Candidate."
        return $Candidate
    }
    $original = Test-Path -LiteralPath $MediaPath -PathType Leaf
    if ($original) { $original = (Get-Item -LiteralPath $MediaPath -Force).Length -gt 0 }
    if ($Policy -eq 'Require' -and !($FilterOnly -and $original)) {
        throw 'No qualifying boot.stl. Supply a matching file with -BootTrustListPath.'
    }
    if ($Policy -eq 'Warn' -and !($FilterOnly -and $original)) {
        Write-Warning 'No updated boot.stl available. Original media retained. Check Secure Boot compatibility.'
    }
    if ($original) { return $MediaPath }
}

function Assert-BootCatalog {
    # Oscdimg layout requested below: default x86 entry, final EFI section.
    param([string]$Iso, [string]$BiosImage, [string]$EfiImage)
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Iso))
    try {
        $reader.BaseStream.Position = 17 * 2048
        $record = $reader.ReadBytes(2048)
        if ($record.Length -ne 2048 -or $record[0] -ne 0 -or
            [Text.Encoding]::ASCII.GetString($record,1,5) -ne 'CD001' -or
            [Text.Encoding]::ASCII.GetString($record,7,23) -ne 'EL TORITO SPECIFICATION') {
            throw 'Missing El Torito boot record.'
        }
        $reader.BaseStream.Position = 2048L * [BitConverter]::ToUInt32($record,71)
        $cat = $reader.ReadBytes(128)
        if ($cat.Length -ne 128) { throw 'Truncated El Torito catalog.' }
        $sum = 0
        for ($j=0; $j -lt 32; $j+=2) { $sum += [BitConverter]::ToUInt16($cat,$j) }
        if (($sum -band 65535) -ne 0 -or $cat[0] -ne 1 -or $cat[1] -ne 0 -or
            $cat[30] -ne 85 -or $cat[31] -ne 170 -or $cat[64] -ne 0x91 -or
            $cat[65] -ne 0xEF -or [BitConverter]::ToUInt16($cat,66) -ne 1) {
            throw 'Invalid BIOS/EFI boot catalog or checksum.'
        }
        foreach ($offset in 32,96) {
            $file = if ($offset -eq 32) { $BiosImage } else { $EfiImage }
            $lba = [BitConverter]::ToUInt32($cat,$offset+8)
            if ($cat[$offset] -ne 0x88 -or $cat[$offset+1] -ne 0 -or !$lba) {
                throw "Missing bootable no-emulation entry for $file."
            }
            $reader.BaseStream.Position = 2048L * $lba
            $expected = Get-Item -LiteralPath $file -Force
            if ($expected.Length -le 0 -or $expected.Length -gt 64MB) { throw "Unexpected boot image size for $file." }
            $bytes = $reader.ReadBytes([int]$expected.Length)
            $mem = [IO.MemoryStream]::new($bytes)
            try { $hash = (Get-FileHash -InputStream $mem -Algorithm SHA256).Hash }
            finally { $mem.Dispose() }
            if ($hash -ne (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash) {
                throw "Boot catalog points to the wrong data for $file."
            }
            Write-Step "Verified $($expected.Name) in El Torito catalog at sector $lba."
        }
    }
    finally { $reader.Dispose() }
}

if (-not [Environment]::Is64BitProcess) {
    throw 'Run this script from 64-bit Windows PowerShell.'
}

Import-Module Dism -ErrorAction Stop
Import-Module Storage -ErrorAction Stop
. "$PSScriptRoot\EditionMetrics.ps1"
if($OptimizeMount -and $PSBoundParameters.ContainsKey('ServicingMode')){throw 'Select one servicing mode.'}
$recapture=$ServicingMode -in 'ApplyCapture','VirtualDisk'
if($Differencing){$EnableBaseCache=$true}
if(($EnableBaseCache -or $BaseCachePath) -and $ServicingMode -ne 'VirtualDisk'){throw 'Base caching requires VirtualDisk.'}
if($BaseCachePath -and !$EnableBaseCache){throw 'Use -EnableBaseCache for a custom cache directory.'}
if($recapture){
    if(!$ParallelServicing -or !$WimlibV7Path){throw 'Recapture requires -ParallelServicing and -WimlibPath. Use -MaxConcurrentImages 1 for one worker.'}
    if($V7Backend -ne 'OpenCL'){throw 'Recapture supports OpenCL or CPU only.'}
    if($ServicingMode -eq 'VirtualDisk'){Import-Module Hyper-V -ErrorAction Stop}
}
if($OptimizeMount){$ServicingMode='OptimizedMount'}
if($IntegrityPolicy -eq 'Balanced' -and (!$ParallelServicing -or !$WimlibV7Path)){throw 'Balanced requires parallel servicing with the fork for final verification.'}
if(!$ParallelServicing -and ($PSBoundParameters.Keys -match '^(AdaptiveScheduling|MaxConcurrentImages|MaxDiskPercent|ObservationSeconds|EditionRetries|ResumeFrom)$')){
    throw 'Edition scheduling options require -ParallelServicing.'
}
if($ParallelServicing -and $PSVersionTable.PSEdition -ne 'Desktop'){throw 'Use Windows PowerShell 5.1 for parallel servicing.'}

if ($WimlibV7Path) {
    . "$PSScriptRoot\..\WimAdaptive.ps1"
    if($V7Backend -eq 'CUDA'){
        if($PSBoundParameters.ContainsKey('V7Verify') -and $V7Verify -ne 'CPU'){throw 'V8.5 GPU verification requires OpenCL.'}
        $V7Verify='CPU'
    }
    $policy=New-WimPolicy $PSBoundParameters $V7Threads $V7Device $V7Backend
    if($policy.Enabled){
        $V7Threads=$policy.Ceiling
        if(!$PSBoundParameters.ContainsKey('V7Quality')){$V7Quality=$policy.Quality}
        if(!$PSBoundParameters.ContainsKey('V7Layout') -and $V7Quality -eq 'Short'){$V7Layout=$policy.Layout}
        if(!$PSBoundParameters.ContainsKey('V7ParallelDecode')){$V7ParallelDecode=$true}
    }
    if ($PSBoundParameters.ContainsKey('CompactWim') -and !$CompactWim) { throw 'V8.5 requires compaction.' }
    if($V7Layout -in 'Tile','Adaptive' -and $V7Quality -ne 'Short'){throw 'Tile requires Short quality.'}
    $V7Layout=@{Compact='Compact';Dense='Dense';Tile='Tile';Adaptive='Adaptive'}[$V7Layout]
    $CompactWim = $true
    $v7File = Get-Item -LiteralPath $WimlibV7Path -ErrorAction Stop
    if ($v7File -isnot [IO.FileInfo] -or $v7File.Extension -ne '.exe') { throw 'Specify the V8.5 executable file.' }
    $WimlibV7Path = $v7File.FullName
    $V7Quality = @{Short='Short'; Paired='Paired'; Legacy='Legacy'}[$V7Quality]
}
elseif ($Adaptive -or $Profile -ne 'Manual'){throw 'Adaptive ISO export requires -WimlibV7Path.'}
elseif ($PSBoundParameters.Keys -match '^(V7Quality|V7Device|V7Threads|V7Layout|V7Backend|V7ParallelDecode|V7Verify|VerifyQueueDepth|VerifyDutyPercent|PipelineIntegrity|ForceV7Output)$') {
    throw 'V8.5 options require -WimlibV7Path.'
}

$skipPackages = $IndexOnly -or $RebuildOnly
if ($PSCmdlet.ParameterSetName -in 'Folder','Rebuild' -and !$RebuildOnly) { throw 'Specify -RebuildOnly.' }
if ($UefiNoPromptPath -and !$UefiNoPrompt) { throw 'Use -UefiNoPrompt with -UefiNoPromptPath.' }
$efiRelative = if ($UefiNoPrompt) { 'efi\microsoft\boot\efisys_noprompt.bin' } else { 'efi\microsoft\boot\efisys.bin' }
$efiOverride = $null
if ($UefiNoPromptPath) {
    $efiOverride = Get-Item -LiteralPath $UefiNoPromptPath -Force
    if ($efiOverride.PSIsContainer -or $efiOverride.Name -notin 'efisys_noprompt.bin','efisys_noprompt_EX.bin' -or !$efiOverride.Length) {
        throw 'Expected a matching nonempty efisys_noprompt.bin or efisys_noprompt_EX.bin.'
    }
}
if ($MediaPath) {
    $source = Get-Item -LiteralPath $MediaPath -Force
    if (!$source.PSIsContainer) { throw 'MediaPath must be a directory.' }
    $isoRoot = $source.FullName
    if (!(Test-Path -LiteralPath (Join-Path $isoRoot 'sources\install.wim') -PathType Leaf)) { throw 'Select the Media directory containing sources\install.wim.' }
}
else {
    $source = Get-Item -LiteralPath $SourceIso
    if ($source.PSIsContainer -or $source.Extension -ine '.iso') {
        throw 'SourceIso must be an existing ISO file.'
    }
}

if (($PSCmdlet.ParameterSetName -eq 'List' -and !$ListIndexes) -or
    ($PSCmdlet.ParameterSetName -eq 'Filter' -and !$IndexOnly)) {
    throw 'Omit disabled mode switches.'
}
if (!$ListIndexes) {
    if ($KeepIndex -and $RemoveIndex) { throw 'Choose either -KeepIndex or -RemoveIndex.' }
    if ($IndexOnly -and !$KeepIndex -and !$RemoveIndex) { throw '-IndexOnly needs -KeepIndex or -RemoveIndex.' }
    if (!$BootTrustPolicy) {
        $BootTrustPolicy = if ($skipPackages -and !$BootTrustListPath) { 'Preserve' } else { 'Require' }
    }
    if ($BootTrustPolicy -eq 'Preserve' -and $BootTrustListPath) {
        throw 'Cannot combine -BootTrustListPath with Preserve.'
    }
    $packages = @()
    if (!$skipPackages) {
        $patchDirectory = Get-Item -LiteralPath $PatchFolder
        if (-not $patchDirectory.PSIsContainer) {
            throw 'PatchFolder must be an existing directory.'
        }
        $packages = @(Get-OrderedPackages -Folder $patchDirectory.FullName -Order @($PackageOrder | Where-Object { $_ }))
    }
    $output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputIso)
    if ([IO.Path]::GetExtension($output) -ine '.iso') {
        throw 'OutputIso must end in .iso.'
    }
    if (Test-Path -LiteralPath $output) {
        throw "Output already exists; refusing to overwrite: $output"
    }

    $oscdimg = Find-Oscdimg -ExplicitPath $OscdimgPath
    $trustOverride = $null
    if ($BootTrustListPath) {
        $trustOverride = Get-Item -LiteralPath $BootTrustListPath
        if ($trustOverride.PSIsContainer -or $trustOverride.Name -ine 'boot.stl' -or $trustOverride.Length -eq 0) {
            throw 'BootTrustListPath must identify a nonempty boot.stl file.'
        }
    }

    $outputParent = Split-Path -Parent $output
    $workParent = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($WorkRoot)
    if ($MediaPath) {
        $prefix = $isoRoot.TrimEnd('\') + '\'
        foreach ($target in $output,$workParent) {
            if (($target.TrimEnd('\') + '\').StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) {
                throw 'Keep WorkRoot and OutputIso outside the input Media folder.'
            }
        }
    }
    New-Item -Path $outputParent -ItemType Directory -Force | Out-Null
    New-Item -Path $workParent -ItemType Directory -Force | Out-Null

    $runId = '{0:yyyyMMdd-HHmmss}-{1}' -f (Get-Date), ([Guid]::NewGuid().ToString('N').Substring(0, 8))
    $runRoot = Join-Path $workParent $runId
    $mediaRoot = Join-Path $runRoot 'Media'
    $mountRoot = Join-Path $runRoot 'Mount'
    $scratch = Join-Path $runRoot 'Scratch'
    $logRoot = Join-Path $runRoot 'Logs'
    $partialIso = Join-Path $outputParent ('.' + [IO.Path]::GetFileNameWithoutExtension($output) + '.' + $runId + '.partial.iso')

    New-Item -Path $runRoot -ItemType Directory | Out-Null
    foreach ($directory in @($mediaRoot, $mountRoot, $scratch, $logRoot)) {
        New-Item -Path $directory -ItemType Directory | Out-Null
    }

}
$isoMountedByScript = $false
$wimMounted = $false
$succeeded = $false
$transcriptStarted = $false
$trustCandidate = $null
$trustHash = $null

$build = @{ Step=0; Total=0; Timer=[Diagnostics.Stopwatch]::new() }
$elapsed = [Diagnostics.Stopwatch]::StartNew()
try {
    if (!$ListIndexes) {
        Start-Transcript -Path (Join-Path $logRoot 'Run.log') | Out-Null
        $transcriptStarted = $true
        if ($WimlibV7Path) {
            Write-Step "V8.5 executable: $WimlibV7Path. Device filter: $V7Device. Batch 64, slots 3, queue 8, work 4."
            $null = Invoke-V7Process version @('--version') $logRoot
        }

        Write-Step "Run directory: $runRoot"
        Write-Step "Source media: $($source.FullName)"
        Write-Step "Oscdimg: $oscdimg"

        Write-Step "Boot trust policy: $BootTrustPolicy"
        if (!$skipPackages) {
            $packages | Select-Object Name, Length, FullName |
                Export-Csv -LiteralPath (Join-Path $logRoot 'PackageOrder.csv') -NoTypeInformation
            for ($i = 0; $i -lt $packages.Count; $i++) {
                Write-Step ('Package {0}/{1}: {2}' -f ($i + 1), $packages.Count, $packages[$i].Name)
            }
        }
    }
    Write-Verbose "Inspecting source media $($source.FullName)"
    Write-Progress -Id 710 -Activity 'Reading Windows ISO' -Status 'Checking source images'
    if (!$MediaPath) {
        Write-Step 'Mounting source ISO.'
        $diskImage = Get-DiskImage -ImagePath $source.FullName
        if (-not $diskImage.Attached) {
            $diskImage = Mount-DiskImage -ImagePath $source.FullName -PassThru
            $isoMountedByScript = $true
        }
    
        $volume = @()
        for ($attempt = 0; $attempt -lt 30; $attempt++) {
            $volume = @($diskImage | Get-Volume | Where-Object DriveLetter)
            if ($volume.Count -gt 0) { break }
            Start-Sleep -Seconds 1
        }
        if ($volume.Count -ne 1) {
            throw 'Could not identify a single mounted ISO drive letter.'
        }
        $isoRoot = '{0}:\' -f $volume[0].DriveLetter
        $sourceBytes = $source.Length
    }
    else {
        $sourceBytes = (Get-ChildItem -LiteralPath $isoRoot -File -Recurse -Force | Measure-Object Length -Sum).Sum
    }

    $sourceWim = Join-Path $isoRoot 'sources\install.wim'
    if (!(Test-Path -LiteralPath $sourceWim -PathType Leaf)) { throw 'Source requires sources\install.wim.' }
    $images = @(Get-WindowsImage -ImagePath $sourceWim)
    if (!$images.Count) { throw 'No images found in install.wim.' }
    if ($ListIndexes) {
        $images | Select-Object ImageIndex, ImageName, ImageDescription, ImageSize
        return
    }
    if($WimlibV7Path){
        Write-Step "Verifying the source WIM with V8.5 ($V7Verify)."
        $null=Invoke-V7Process source-verify @('verify',$sourceWim) $logRoot
    }
    if (!$efiOverride -and !(Test-Path -LiteralPath (Join-Path $isoRoot $efiRelative) -PathType Leaf)) {
        if ($UefiNoPrompt) { throw "Missing $efiRelative. Supply -UefiNoPromptPath from matching trusted x64 deployment media or ADK." }
        throw "Missing $efiRelative."
    }
    Write-Step "UEFI boot image: $efiRelative"
    if ($UefiNoPrompt) { Write-Warning 'Gen 2 will boot directly to Setup. Restore disk-first boot or eject the DVD before Setup restarts.' }
    Write-Progress -Id 710 -Activity 'Building Windows ISO' -Status 'Checking image selection and available disk space'
    $plan = @(New-IndexPlan -Images $images -Keep $KeepIndex -Remove $RemoveIndex -Service $ImageIndex)
    if ($skipPackages -and !$CleanupComponentStore) { foreach ($row in $plan) { $row.Service = $false } }
    $plan | Format-Table -AutoSize | Out-Host
    $plan | Export-Csv -LiteralPath (Join-Path $logRoot 'IndexMap.csv') -Encoding UTF8 -NoTypeInformation
    $selected = @($plan | Where-Object Service | ForEach-Object { $_.OutputIndex })
    $reduce = $plan.Count -lt $images.Count
    [long]$packageBytes = 0
    foreach ($pkg in $packages) { $packageBytes += $pkg.Length }
    Test-BuildSpace (Get-SpaceInfo $workParent) (Get-SpaceInfo $outputParent) `
        $sourceBytes $packageBytes $selected.Count ($SpaceReserveGB * 1GB) -Compact:$CompactWim
    $copyOptions = @('/E','/XJ','/COPY:DAT','/DCOPY:DAT','/A-:R','/R:2','/W:2','/NP')
    if ($ParallelServicing) {
        $jobBudget=(Get-Item -LiteralPath $sourceWim).Length+2L*$packageBytes+4GB
        if($recapture){
            $drive=[IO.DriveInfo]::new([IO.Path]::GetPathRoot($workParent))
            if($drive.DriveFormat -ne 'NTFS' -or $drive.DriveType -ne 'Fixed'){throw 'Recapture requires local fixed NTFS storage.'}
            [long]$largest=0
            foreach($row in $plan){
                $details=Get-WindowsImage -ImagePath $sourceWim -Index $row.SourceIndex
                $largest=[math]::Max($largest,[long]$details.ImageSize)
            }
            $expanded=$largest+2L*$packageBytes+6GB
            if($ServicingMode -eq 'VirtualDisk' -and $VhdMaxSizeGB*1GB -lt $expanded){throw 'Increase -VhdMaxSizeGB for expanded image and updates.'}
            $jobBudget+=$expanded
            if($EnableBaseCache){
                if(!$BaseCachePath){$BaseCachePath=Join-Path $workParent 'Bases'}
                $BaseCachePath=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($BaseCachePath)
                [void](New-Item -ItemType Directory -Path $BaseCachePath -Force)
                Assert-FreeSpace (Get-SpaceInfo $BaseCachePath) ($plan.Count*($largest+2GB)) ($SpaceReserveGB*1GB)
                if((Get-SpaceInfo $BaseCachePath).Id -eq (Get-SpaceInfo $workParent).Id){$jobBudget+=$largest+2GB}
            }
        }
        $extra=$plan.Count*$jobBudget+([math]::Min($plan.Count,$MaxConcurrentImages)*4GB)
        Test-BuildSpace (Get-SpaceInfo $workParent) (Get-SpaceInfo $outputParent) $sourceBytes $packageBytes $selected.Count ($SpaceReserveGB*1GB) -Compact:$CompactWim -ExtraWork $extra
    }
    if ($reduce -or $ParallelServicing) {
        $copyOptions += @('/XF', $sourceWim)
        Write-Warning 'Check unattended Setup index references against IndexMap.csv.'
    }
    # Copy, check staged WIM, check committed WIM, create, verify, hash, publish.
    $build.Total = 7 + $selected.Count * (2 + $packages.Count)
    if ($reduce) { $build.Total += $plan.Count }
    if ($WimlibV7Path) { $build.Total += 2 } elseif ($CompactWim) { $build.Total += $plan.Count }
    $cleanedCount = 0
    if ($CleanupComponentStore) { $build.Total += $selected.Count }
    if ($ParallelServicing) {
        $build.Total=9+$plan.Count
        if($recapture -and !$RecompressAfterCapture){$build.Total++}
        elseif($WimlibV7Path){$build.Total+=2}elseif($CompactWim){$build.Total+=$plan.Count}
    }
    Write-Verbose "Planned $($build.Total) steps for $($plan.Count) retained images and $($selected.Count) images to service."
    Start-BuildStep "Copying $isoRoot to the working directory."
    $robocopyLog = Join-Path $logRoot 'Robocopy.log'
    Write-Verbose "Robocopy log: $robocopyLog"
    if ($VerbosePreference -eq 'Continue') {
        $copyOptions = @($copyOptions | Where-Object { $_ -ne '/NP' }) + '/TEE'
    }
    & robocopy.exe $isoRoot $mediaRoot @copyOptions "/LOG:$robocopyLog" | Out-Host
    $copyCode = $LASTEXITCODE
    if ($copyCode -ge 8) {
        throw "Robocopy failed with exit code $copyCode. Review $robocopyLog."
    }

    $wimPath = Join-Path $mediaRoot 'sources\install.wim'
    if ($ParallelServicing) {
        . "$PSScriptRoot\Build-EditionSet.ps1"
    } elseif ($reduce) {
        if (Test-Path -LiteralPath $wimPath) { throw 'Expected a new destination WIM for export.' }
        foreach ($row in $plan) {
            Start-BuildStep "Exporting source index $($row.SourceIndex) as $($row.OutputIndex)."
            if ($WimlibV7Path) {
                # Append in plan order. Reuse compressed resources before servicing.
                $selection = Invoke-V7Process "select-$($row.SourceIndex)" @(
                    'export',$sourceWim,"$($row.SourceIndex)",$wimPath,'--check'
                ) $logRoot
                Write-Step ('V8.5 index export took {0:N3} seconds.' -f $selection.Seconds)
            }
            else {
                Export-WindowsImage -SourceImagePath $sourceWim -SourceIndex $row.SourceIndex `
                    -DestinationImagePath $wimPath -CheckIntegrity -ScratchDirectory $scratch `
                    -LogPath (Join-Path $logRoot "Export-$($row.SourceIndex).log") | Out-Host
            }
        }
    }
    if ($isoMountedByScript) {
        Dismount-DiskImage -ImagePath $source.FullName | Out-Null
        $isoMountedByScript = $false
    }

    if (-not (Test-Path -LiteralPath $wimPath -PathType Leaf)) {
        throw 'Source must contain sources\install.wim. ESD and split SWM images are not supported.'
    }

    Start-BuildStep 'Checking staged media and image indexes.'
    if ($efiOverride) {
        Write-Step "Staging UEFI image from $($efiOverride.FullName)"
        Copy-Item -LiteralPath $efiOverride.FullName -Destination (Join-Path $mediaRoot $efiRelative) -Force
    }
    foreach ($required in @('setup.exe', 'boot\etfsboot.com', $efiRelative, 'sources\boot.wim')) {
        if (-not (Test-Path -LiteralPath (Join-Path $mediaRoot $required) -PathType Leaf)) {
            throw "Required installation media file missing: $required"
        }
    }

    Assert-IndexPlan $plan @(Get-WindowsImage -ImagePath $wimPath)
    if ($skipPackages) { Write-Step 'Skipping package installation.' }; if ($selected.Count) { Write-Step "Selected output indexes: $($selected -join ', ')" }

    $indexNumber = 0
    if (!$ParallelServicing) { foreach ($index in $selected) {
        $indexLog = Join-Path $logRoot "Index-$index"
        New-Item -Path $indexLog -ItemType Directory | Out-Null

        $indexNumber++
        $label = "Image $indexNumber/$($selected.Count) (output index $index)"
        Write-Verbose "$label logs: $indexLog"
        . "$PSScriptRoot\Service-Edition.ps1"
    }}

    if ($CleanupComponentStore) {
        Write-Step "Component cleanup completed on $cleanedCount of $($selected.Count) selected images."
    }

    # Refresh the outer media trust list if a candidate exists. This does not
    # update the embedded PE boot image or guarantee Secure Boot compatibility.
    if ($trustOverride) { $trustCandidate = $trustOverride.FullName }
    $mediaTrust = Join-Path $mediaRoot 'efi\microsoft\boot\boot.stl'
    $trustCandidate = Resolve-MediaTrust $BootTrustPolicy $trustCandidate $mediaTrust $skipPackages

    if($recapture -and !$RecompressAfterCapture){
        Start-BuildStep 'Verifying consolidated WIM without a second compression pass.'
        $null=Invoke-V7Process verify @('verify',$wimPath) $logRoot
    }elseif ($CompactWim) {
        Compress-StagedWim $wimPath $plan $scratch $logRoot ($SpaceReserveGB * 1GB)
    }
    Start-BuildStep 'Checking the committed WIM index list.'
    $finalImages = @(Get-WindowsImage -ImagePath $wimPath)
    Assert-IndexPlan $plan $finalImages
    $finalImages | Select-Object ImageIndex, ImageName |
        Export-Csv -LiteralPath (Join-Path $logRoot 'FinalWimIndexes.csv') -NoTypeInformation

    # Microsoft requires a boot-order list for an ISO over 4.5 GB. Use it for
    # all builds and list only files that actually exist on the source media.
    $orderFile = Join-Path $runRoot 'BootOrder.txt'
    $orderPaths = @(
        'bootmgr', 'bootmgr.efi', 'boot\bcd', 'boot\boot.sdi',
        'boot\bootfix.bin', 'boot\bootsect.exe', 'boot\etfsboot.com',
        'boot\memtest.efi', 'boot\memtest.exe', 'boot\en-us\bootsect.exe.mui',
        'boot\fonts\chs_boot.ttf', 'boot\fonts\cht_boot.ttf',
        'boot\fonts\jpn_boot.ttf', 'boot\fonts\kor_boot.ttf',
        'boot\fonts\wgl4_boot.ttf', 'efi\boot\bootx64.efi',
        'efi\microsoft\boot\bcd', $efiRelative,
        'efi\microsoft\boot\boot.stl', 'sources\boot.wim'
    ) | Where-Object { Test-Path -LiteralPath (Join-Path $mediaRoot $_) -PathType Leaf }

    Set-Content -LiteralPath $orderFile -Value $orderPaths -Encoding Ascii

    $stagedBytes = (Get-ChildItem -LiteralPath $mediaRoot -Recurse -Force -File |
        Measure-Object -Property Length -Sum).Sum
    Assert-FreeSpace (Get-SpaceInfo $outputParent) ([long]$stagedBytes + 128MB) ($SpaceReserveGB * 1GB)
    Start-BuildStep 'Creating BIOS/UEFI bootable ISO.'
    # Relative boot image paths avoid ambiguity when the work path has spaces.
    $isoArguments = @(
        '-h', '-m', '-o', '-u2', '-udfver102',
        "-l$VolumeLabel",
        '-yo..\BootOrder.txt',
        "-bootdata:2#p0,e,bboot\etfsboot.com#pEF,e,b$efiRelative",
        $mediaRoot, $partialIso
    )

    Push-Location -LiteralPath $mediaRoot
    try {
        Write-Verbose "Oscdimg arguments: $($isoArguments -join ' ')"
        & $oscdimg @isoArguments | Tee-Object -FilePath (Join-Path $logRoot 'Oscdimg.log') | Out-Host
        $isoCode = $LASTEXITCODE
    }
    finally {
        Pop-Location
    }

    if ($isoCode -ne 0) { throw "Oscdimg failed with exit code $isoCode." }
    if (-not (Test-Path -LiteralPath $partialIso -PathType Leaf)) {
        throw 'Oscdimg did not create the ISO.'
    }
    if ((Get-Item -LiteralPath $partialIso).Length -le 0) {
        throw 'Oscdimg produced an empty ISO.'
    }

    # Verify the new ISO can mount and contains the expected WIM before publishing.
    Start-BuildStep 'Verifying the generated ISO, boot files and WIM indexes.'
    Assert-BootCatalog $partialIso (Join-Path $mediaRoot 'boot\etfsboot.com') (Join-Path $mediaRoot $efiRelative)
    $verifyAttached = $false
    try {
        $verifyDisk = Mount-DiskImage -ImagePath $partialIso -PassThru
        $verifyAttached = $true
        $verifyVolume = @()
        for ($attempt = 0; $attempt -lt 30; $attempt++) {
            $verifyVolume = @($verifyDisk | Get-Volume | Where-Object DriveLetter)
            if ($verifyVolume.Count -gt 0) { break }
            Start-Sleep -Seconds 1
        }
        if ($verifyVolume.Count -ne 1) { throw 'Could not mount the generated ISO for verification.' }

        $verifyRoot = '{0}:\' -f $verifyVolume[0].DriveLetter
        $verifyWim = Join-Path $verifyRoot 'sources\install.wim'
        if ((Get-Item -LiteralPath $verifyWim).Length -ne (Get-Item -LiteralPath $wimPath).Length) {
            throw 'Generated ISO WIM file size differs from the serviced WIM.'
        }
        Assert-IndexPlan $plan @(Get-WindowsImage -ImagePath $verifyWim)
        foreach ($file in @('setup.exe','bootmgr','boot\bcd','efi\boot\bootx64.efi',
            'efi\microsoft\boot\bcd','sources\boot.wim','boot\boot.sdi')) {
            $item = Get-Item -LiteralPath (Join-Path $verifyRoot $file) -Force
            if ($item.PSIsContainer -or $item.Length -eq 0) { throw "Invalid media file: $file" }
        }
        if ($trustCandidate) {
            $onDisc = Join-Path $verifyRoot 'efi\microsoft\boot\boot.stl'
            if ((Get-FileHash -LiteralPath $onDisc).Hash -ne (Get-FileHash -LiteralPath $trustCandidate).Hash) {
                throw 'Published boot.stl would differ from the selected trust list.'
            }
        }
    }
    finally {
        if ($verifyAttached) { Dismount-DiskImage -ImagePath $partialIso | Out-Null }
    }

    Start-BuildStep 'Calculating the ISO SHA256 checksum.'
    $size = (Get-Item -LiteralPath $partialIso).Length
    if ($CompactWim -and !$MediaPath) {
        Write-Step ('Source ISO {0:N2} GiB. New ISO {1:N2} GiB.' -f ($sourceBytes/1GB), ($size/1GB))
    }
    $isoHash = [pscustomobject]@{ Algorithm = 'SHA256'; Hash = (Get-IsoDigest $partialIso); Path = $output }

    Start-BuildStep 'Saving the checksum and publishing the ISO.'
    $isoHash | Export-Csv -LiteralPath (Join-Path $logRoot 'ISO-SHA256.csv') -NoTypeInformation -Encoding UTF8
    [IO.File]::Move($partialIso, $output)
    $succeeded = $true
    $isoHash | Format-List | Out-Host
    Complete-BuildStep
    Write-Step ("Completed {0} steps in {1}." -f $build.Step, $elapsed.Elapsed.ToString('hh\:mm\:ss'))
    Write-Step "Created $output"
    Write-Step ('ISO size: {0:N2} GB' -f ($size / 1GB))
    Write-Step "Logs: $logRoot"
    if (!$skipPackages -or $cleanedCount) { Write-Warning 'Offline updates can require first boot to finalize. Test Setup, boot, and OS revision in a disposable VM before production use.' }
}
finally {
    Write-Progress -Id 710 -Activity 'Windows ISO' -Completed
    if ($wimMounted) {
        Write-Warning 'Discarding changes to the currently mounted WIM index.'
        try {
            Dismount-WindowsImage -Path $mountRoot -Discard `
                -ScratchDirectory $scratch -LogPath (Join-Path $logRoot 'Discard.log') |
                Out-Host
            $wimMounted = $false
        }
        catch {
            Write-Warning "Could not discard the mounted WIM. Do not delete $mountRoot until it is manually dismounted. $_"
        }
    }

    if ($isoMountedByScript) {
        try { Dismount-DiskImage -ImagePath $source.FullName | Out-Null }
        catch { Write-Warning "Could not dismount the source ISO: $_" }
    }

    if ($transcriptStarted) { Stop-Transcript | Out-Null }

    if (!$ListIndexes -and $succeeded -and -not $KeepWorkspace -and -not $wimMounted) {
        if($ParallelServicing){
            # Only release successful private WIMs created by this invocation.
            foreach($row in $plan){
                $owned=$completed[[int]$row.SourceIndex].Folder
                if($owned.StartsWith($jobsRoot+'\',[StringComparison]::OrdinalIgnoreCase)){
                    if($ServicingMode -eq 'VirtualDisk' -and (Test-Path -LiteralPath "$owned\edition.vhdx")){
                        $ownedDisk=Get-VHD -Path "$owned\edition.vhdx" -ErrorAction SilentlyContinue
                        if($ownedDisk -and !$ownedDisk.Attached){Remove-Item -LiteralPath "$owned\edition.vhdx" -Force -ErrorAction Continue}
                    }
                    Remove-Item -LiteralPath (Join-Path $owned 'install.wim') -Force -ErrorAction Continue
                }
            }
        }
        # Preserve diagnostic logs and remove only this run's temporary files.
        foreach ($directory in @($mediaRoot, $mountRoot, $scratch)) {
            try { Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction Stop }
            catch { Write-Warning "Unable to remove temporary directory: $directory. $_" }
        }
    }
    elseif (!$ListIndexes) {
        Write-Warning "Workspace retained at $runRoot."
        if (Test-Path -LiteralPath $partialIso -PathType Leaf) {
            Write-Warning "Unpublished ISO retained for diagnosis: $partialIso"
        }
    }
    if($PSCmdlet.ParameterSetName -eq 'Patch'){
        try{Save-EditionReport}catch{Write-Warning "Could not finalize telemetry. Original logs retained. $_"}
    }
}
