#Requires -Version 5.1
#Requires -RunAsAdministrator
# The parent creates a fresh working directory for each attempt.
param([Parameter(Mandatory)][string]$JobPath)
$ErrorActionPreference='Stop'
Set-StrictMode -Version 3
$runRoot=(Get-Item -LiteralPath $JobPath).FullName
$wimMounted=$false
$ProgressPreference='SilentlyContinue'
function Write-Step([string]$Message){
    Add-Content -LiteralPath "$runRoot\steps.log" -Value "$(Get-Date -Format o) $Message"
}
function Start-BuildStep([string]$Message){
    Write-Step $Message
    $stagePath="$runRoot\stage.txt"
    try {
        [IO.File]::WriteAllText("$stagePath.new",$Message,[Text.Encoding]::UTF8)
        if([IO.File]::Exists($stagePath)){
            [IO.File]::Replace("$stagePath.new",$stagePath,"$stagePath.previous")
        }else{[IO.File]::Move("$stagePath.new",$stagePath)}
    } catch [IO.IOException] { Write-Warning "Stage display delayed. $($_.Exception.Message)" }
}
try {
    . "$PSScriptRoot\EditionMetrics.ps1"
    $job=Import-Clixml -LiteralPath "$runRoot\request.xml"
    Import-Module Dism
    $mountRoot="$runRoot\Mount"
    $scratch="$runRoot\Scratch"
    $indexLog="$runRoot\Logs"
    foreach($dir in $mountRoot,$scratch,$indexLog){[void](New-Item -ItemType Directory -Path $dir)}
    $wimPath="$runRoot\install.wim"
    $label="Source $($job.SourceIndex)"
    $index=1
    $packages=@($job.Packages | ForEach-Object {Get-Item -LiteralPath $_})
    $ExpectedRollupBuild=$job.Revision
    $CleanupComponentStore=$job.Cleanup
    $skipPackages=$false
    $cleanedCount=0
    $trustOverride=$job.Override
    $BootTrustPolicy=$job.Trust
    $trustHash=$null
    $trustCandidate=$null
    $ServicingMode=$job.Mode
    $editionClock=[Diagnostics.Stopwatch]::StartNew()
    if($ServicingMode -in 'ApplyCapture','VirtualDisk'){
        . "$PSScriptRoot\Run-Recapture.ps1"
    }else{
    Start-BuildStep "$label - exporting single edition"
    Export-WindowsImage -SourceImagePath $job.Source -SourceIndex $job.SourceIndex -DestinationImagePath $wimPath -CheckIntegrity -ScratchDirectory $scratch -LogPath "$indexLog\Export.log" | Out-Null
    Write-EditionTiming 'Export'
    if($job.Service){
        . "$PSScriptRoot\Service-Edition.ps1"
    }
    }
    Start-BuildStep "$label - verifying committed edition"
    $images=@(Get-WindowsImage -ImagePath $wimPath -ScratchDirectory $scratch -LogPath "$indexLog\Info.log")
    if($images.Count -ne 1){throw 'Expected one edition after export or commit.'}
    if($ServicingMode -in 'ApplyCapture','VirtualDisk'){
        if(!(Test-EditionLabel $images[0].ImageName $properties)){throw "Unexpected recaptured edition [$($images[0].ImageName)]"}
    }elseif($images[0].ImageName -ne $job.Name){throw 'Unexpected edition after export or commit.'}
    Write-EditionTiming 'ImageInfo'
    if($job.Exe -and $job.Integrity -eq 'Strict'){
        Get-ChildItem Env:WIMLIB_GPU* | ForEach-Object {[Environment]::SetEnvironmentVariable($_.Name,$null,'Process')}
        & $job.Exe verify $wimPath --cpu-only | Out-File "$indexLog\Verify.log"
        if($LASTEXITCODE){throw "Verification failed ($LASTEXITCODE)"}
        Write-EditionTiming 'Verify'
    }
    $inventory=if($job.Service){(Get-FileHash -LiteralPath "$indexLog\Packages-After.csv").Hash}
    $result=[ordered]@{Key=$job.Key;Index=$job.SourceIndex;Name=$job.Name;Cleaned=$cleanedCount;Trust=$trustHash;Inventory=$inventory;Digest=(Get-FileHash -LiteralPath $wimPath).Hash}
    Write-EditionTiming 'CheckpointHashes'
    $result | ConvertTo-Json | Set-Content -LiteralPath "$runRoot\result.tmp" -Encoding UTF8
    Move-Item -LiteralPath "$runRoot\result.tmp" -Destination "$runRoot\complete.json"
} catch {
    $_ | Out-String | Set-Content -LiteralPath "$runRoot\error.txt"
    throw
} finally {
    if($wimMounted){
        Dismount-WindowsImage -Path $mountRoot -Discard -ScratchDirectory $scratch -LogPath "$indexLog\Discard.log" | Out-Null
    }
}
