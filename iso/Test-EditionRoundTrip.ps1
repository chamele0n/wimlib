#Requires -Version 5.1
#Requires -RunAsAdministrator
# Exercise the actual worker and coordinator without installing CUs or publishing an ISO.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceWim,
    [ValidateRange(1,65535)][int]$Index=2,
    [ValidateSet('ApplyCapture','VirtualDisk')][string]$Mode='ApplyCapture',
    [string]$Exe="$PSScriptRoot\..\wimlib-1.14.5-gpu-v8.5-windows-x86_64-bin\wimlib-imagex.exe",
    [string]$WorkRoot="$env:SystemDrive\WimTest\RoundTrip",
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
    [switch]$Adaptive,
    [switch]$DiscardOutputWim,
    [ValidateSet('Auto','CPU','GPU')][string]$CaptureEngine='Auto',
    [switch]$MetadataOnly,
    [switch]$EnableBaseCache,
    [ValidateRange(16,512)][int]$VhdMaxSizeGB=64,
    [ValidateRange(1,64)][int]$Threads=20
)
$ErrorActionPreference='Stop'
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
Set-StrictMode -Version 3
if($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess){throw 'Use elevated x64 Windows PowerShell 5.1'}
if($Mode -eq 'VirtualDisk'){Import-Module Hyper-V}else{if($EnableBaseCache){throw 'Cache requires VirtualDisk'}}
Import-Module Dism
. "$PSScriptRoot\EditionScheduler.ps1"
function Write-Step($Message){Write-Host $Message}
function Get-SpaceInfo($p){@{Free=([IO.DriveInfo]::new([IO.Path]::GetPathRoot($p))).AvailableFreeSpace}}
$src=Get-Item -LiteralPath $SourceWim
$binary=Get-Item -LiteralPath $Exe
$image=Get-WindowsImage -ImagePath $src.FullName -Index $Index
$listed=@(Get-WindowsImage -ImagePath $src.FullName|Where-Object {$_.ImageIndex -eq $Index})
if($listed.Count -ne 1){throw "Expected one DISM entry for source index $Index"}
$sourceName=$listed[0].ImageName
Write-Host "Source index $Index | DISM list [$sourceName] | DISM detail [$($image.ImageName)]"
$work=(New-Item -ItemType Directory -Path $WorkRoot -Force).FullName
$vol=[IO.DriveInfo]::new([IO.Path]::GetPathRoot($work))
if($vol.DriveType -ne 'Fixed' -or $vol.DriveFormat -ne 'NTFS'){throw 'Use local fixed NTFS storage'}
$bytes=2L*[long]$image.ImageSize+4GB
if($EnableBaseCache){$bytes+=[long]$image.ImageSize}
if($Mode -eq 'VirtualDisk' -and $VhdMaxSizeGB*1GB -lt ([long]$image.ImageSize+2GB)){throw 'VHD capacity too small'}
$runRoot=(New-Item -ItemType Directory -Path "$work\$([guid]::NewGuid())").FullName
$logRoot=(New-Item -ItemType Directory -Path "$runRoot\Logs").FullName
$jobs=(New-Item -ItemType Directory -Path "$runRoot\Jobs").FullName
Write-Host "Retaining test files in $runRoot"
if($EnableBaseCache){[void](New-Item -ItemType Directory -Path "$work\Bases" -Force)}
$AdaptiveScheduling=$false
$MaxConcurrentImages=1
$EditionRetries=0
$NoProfileCache=$true
$ResumeFrom=$null
$limits=@{CPU=85;RAM=75;Disk=90;GPU=85}
$watch=[Diagnostics.Stopwatch]::StartNew()
if($MetadataOnly){
    . "$PSScriptRoot\AppliedEdition.ps1"
    $indexLog=$logRoot
    $cfg=@{Device='Auto'}
    $job=@{Name=$sourceName;SourceIndex=$Index;Exe=$binary.FullName}
    $fields=Get-SetupProperties $src.FullName $Index Original
    Assert-SourceEdition $job $fields
    Write-Host 'Source metadata passed. No image applied.'
    return
}
$hash=(Get-FileHash -LiteralPath $src.FullName).Hash
$cfg=@{IO85=$io85;AdaptiveIO=[bool]$Adaptive;BufferMiB=$CaptureBufferMiB;WimReaders=$WimReaders;Lanes=$GpuLanes;Publish=[bool]$PublishCounters;Readers=$CaptureReaders;ApplyWorkers=$ApplyWorkers;Engine=$CaptureEngine;Threads=$Threads;CpuThreads=$Threads;MaxCpu=1;MaxGpu=1;Limits=$limits;Device='Auto';Cache=[bool]$EnableBaseCache
    CachePath="$work\Bases";SizeGB=$VhdMaxSizeGB;SourceHash=$hash;Cancel="$jobs\cancel";Parent=$PID;Resume=$null}
$request=[pscustomobject]@{Source=$src.FullName;SourceIndex=$Index;Name=$sourceName;Standalone=$true;Key="test-$hash";Service=$false;Packages=@()
    Trust='Preserve';Override=$false;Revision=0;Cleanup=$false;Exe=$binary.FullName;Attempt=1;Mode=$Mode;Integrity='Strict';Capture=$cfg}
$results=Invoke-EditionQueue @($request) $jobs $limits "$runRoot\unused.csv" $bytes 2GB
$watch.Stop()
$folder=$results[$Index].Folder
$durations=Import-Csv -LiteralPath "$folder\Logs\Timings.csv"
$durations|Format-Table Operation,Seconds
$summary=[ordered]@{Run=$runRoot;Index=$Index;SourceSHA256=$hash;Mode=$Mode;Threads=$Threads;CaptureReaders=$CaptureReaders;ApplyWorkers=$ApplyWorkers;WimReaders=$WimReaders;BufferMiB=$CaptureBufferMiB;GpuLanes=$GpuLanes;Counters=[bool]$PublishCounters;TotalSec=[Math]::Round($watch.Elapsed.TotalSeconds,3)}
foreach($key in $io85.Keys){$summary[$key]=$io85[$key]}
foreach($row in $durations){$summary["$($row.Operation)Sec"]=$row.Seconds}
foreach($op in 'Apply','Capture'){
    $log=Join-Path $folder "Logs\$op.err"
    if(!(Test-Path -LiteralPath $log)){continue}
    foreach($line in [IO.File]::ReadLines($log)){
        if($line -notmatch '^\[(pipe85|decode85|capture85|input84|capture83|scan84|apply83)\]'){continue}
        $prefix=$Matches[1]
        foreach($m in [regex]::Matches($line,'(\w+)=(\d+)')){
            $key=$prefix+'_'+$m.Groups[1].Value
            if($prefix -eq 'apply83' -and $key -match '_(phase|queued|serial|linkedGroups|finalWorkers|status)$'){continue}
            $summary[$key]=$m.Groups[2].Value
        }
    }
}
if($PipelineApply -and (!$summary['pipe85_finished'] -or $summary['pipe85_finished'] -eq '0')){Write-Warning 'No pipelined file completions recorded. Check for cached apply or ineligible files.'}
if($GpuApply -and (!$summary['decode85_gpuChunks'] -or $summary['decode85_gpuChunks'] -eq '0')){Write-Warning 'GPU decode unconfirmed. Do not count this as GPU apply.'}
if($AsyncCapture -and (!$summary['capture85_async'] -or $summary['capture85_async'] -eq '0')){Write-Warning 'No completion-port reads recorded.'}
[pscustomobject]$summary | Export-Csv -LiteralPath "$folder\Logs\RoundTrip85.csv" -NoTypeInformation
Import-Csv -LiteralPath "$folder\Logs\Capture.csv"|Format-Table
foreach($op in 'Apply','Capture'){
    $log=Join-Path $folder "Logs\$op.err"
    if(Test-Path -LiteralPath $log){
        Select-String -LiteralPath $log -Pattern '\[(apply83|capture83|input84|scan84|capture84|apply84|pipe85|capture85|decode85)\]|pipelineNs=|dedupNs=' |
            ForEach-Object { Write-Host $_.Line }
    }
}
Write-Host "Total including source hash and queue $($watch.Elapsed). Logs $folder\Logs"
if($DiscardOutputWim){
    $target=Get-Item -LiteralPath "$folder\install.wim"
    if($target.FullName -ine "$jobs\Index-$Index\Attempt-1\install.wim" -or ($target.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Unexpected output path'}
    Remove-Item -LiteralPath $target.FullName -ErrorAction Stop
}else{Write-Host "Retained $folder\install.wim"}
