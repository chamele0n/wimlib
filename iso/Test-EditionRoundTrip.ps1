#Requires -Version 5.1
#Requires -RunAsAdministrator
# Exercise the actual worker and coordinator without installing CUs or publishing an ISO.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceWim,
    [ValidateRange(1,65535)][int]$Index=2,
    [ValidateSet('ApplyCapture','VirtualDisk')][string]$Mode='ApplyCapture',
    [string]$Exe="$PSScriptRoot\..\wimlib-1.14.5-gpu-v8.3-windows-x86_64-bin\wimlib-imagex.exe",
    [string]$WorkRoot="$env:SystemDrive\WimTest\RoundTrip",
    [ValidateRange(0,16)][int]$CaptureReaders=0,
    [ValidateRange(0,8)][int]$ApplyWorkers=0,
    [ValidateSet('Auto','CPU','GPU')][string]$CaptureEngine='Auto',
    [switch]$MetadataOnly,
    [switch]$EnableBaseCache,
    [ValidateRange(16,512)][int]$VhdMaxSizeGB=64,
    [ValidateRange(1,64)][int]$Threads=20
)
$ErrorActionPreference='Stop'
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
$cfg=@{Readers=$CaptureReaders;ApplyWorkers=$ApplyWorkers;Engine=$CaptureEngine;Threads=$Threads;CpuThreads=$Threads;MaxCpu=1;MaxGpu=1;Limits=$limits;Device='Auto';Cache=[bool]$EnableBaseCache
    CachePath="$work\Bases";SizeGB=$VhdMaxSizeGB;SourceHash=$hash;Cancel="$jobs\cancel";Parent=$PID;Resume=$null}
$request=[pscustomobject]@{Source=$src.FullName;SourceIndex=$Index;Name=$sourceName;Standalone=$true;Key="test-$hash";Service=$false;Packages=@()
    Trust='Preserve';Override=$false;Revision=0;Cleanup=$false;Exe=$binary.FullName;Attempt=1;Mode=$Mode;Integrity='Strict';Capture=$cfg}
$results=Invoke-EditionQueue @($request) $jobs $limits "$runRoot\unused.csv" $bytes 2GB
$watch.Stop()
$folder=$results[$Index].Folder
Import-Csv -LiteralPath "$folder\Logs\Timings.csv"|Format-Table Operation,Seconds
Import-Csv -LiteralPath "$folder\Logs\Capture.csv"|Format-Table
foreach($op in 'Apply','Capture'){
    $log=Join-Path $folder "Logs\$op.err"
    if(Test-Path -LiteralPath $log){
        Select-String -LiteralPath $log -Pattern '\[(apply83|capture83)\]|pipelineNs=|dedupNs=' |
            ForEach-Object { Write-Host $_.Line }
    }
}
Write-Host "Total including source hash and queue $($watch.Elapsed). Retained $folder\install.wim"
