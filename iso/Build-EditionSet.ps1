# Dot-sourced by New-PatchedWindowsIso. Only the coordinator appends images.
. "$PSScriptRoot\EditionScheduler.ps1"
Start-BuildStep "Preparing $($plan.Count) isolated edition jobs."
$jobsRoot=Join-Path $runRoot Jobs
[void](New-Item -ItemType Directory -Path $jobsRoot)
if($ResumeFrom){
    $ResumeFrom=(Get-Item -LiteralPath $ResumeFrom).FullName
    if(!(Test-Path -LiteralPath "$ResumeFrom\Jobs" -PathType Container)){throw 'ResumeFrom must name a previous parallel run directory.'}
}
$identity=[ordered]@{
    Version=3; Mode=$ServicingMode; Integrity=$IntegrityPolicy; WithFork=[bool]$WimlibV7Path
    Source=(Get-FileHash -LiteralPath $sourceWim).Hash
    Updates=@(foreach($pkg in $packages){(Get-FileHash -LiteralPath $pkg.FullName).Hash})
    Cleanup=[bool]$CleanupComponentStore
    Trust=$BootTrustPolicy
    Override=if($trustOverride){(Get-FileHash -LiteralPath $trustOverride.FullName).Hash}else{''}
    Expected=[int]$ExpectedRollupBuild
}
$fingerprint=Get-EditionKey ($identity|ConvertTo-Json -Compress)
$requests=@(foreach($row in $plan){
    [pscustomobject]@{
        Source=$sourceWim;SourceIndex=[int]$row.SourceIndex;Name=$row.ImageName
        Key=(Get-EditionKey "$fingerprint|$($row.SourceIndex)|$($row.Service)")
        Service=[bool]$row.Service;Packages=@($packages|ForEach-Object FullName)
        Trust=$BootTrustPolicy;Override=[bool]$trustOverride;Revision=[int]$ExpectedRollupBuild
        Cleanup=[bool]$CleanupComponentStore;Exe=$WimlibV7Path;Attempt=1;Mode=$ServicingMode;Integrity=$IntegrityPolicy
    }
})
$hostKey=Get-EditionKey "$env:COMPUTERNAME|$env:PROCESSOR_IDENTIFIER|$fingerprint"
$limits=@{
    CPU=if($MaxCpuPercent){$MaxCpuPercent}else{85}
    RAM=if($MaxRamPercent){$MaxRamPercent}else{75}
    GPU=if($MaxGpuPercent){$MaxGpuPercent}else{85}
    Disk=$MaxDiskPercent
}
Start-BuildStep "Servicing editions with up to $MaxConcurrentImages workers. Adaptive = $AdaptiveScheduling."
if($recapture){
    $hostKey=Get-EditionKey "$hostKey|$CpuCaptureThreads|$V7Threads|$V7Device"
    foreach($req in $requests){
        $cfg=@{IO85=$io85;AdaptiveIO=[bool]$Adaptive;BufferMiB=[int][Math]::Min([double]$CaptureBufferMiB,[Math]::Floor(512/[Math]::Max(1,[Math]::Min($MaxConcurrentImages,($MaxGpuCaptures+$MaxCpuCaptures)))));WimReaders=$WimReaders;Lanes=$GpuLanes;Publish=[bool]$PublishCounters;Readers=$CaptureReaders;ApplyWorkers=$ApplyWorkers;Engine=$CaptureEngine;Threads=$V7Threads;CpuThreads=$CpuCaptureThreads;MaxGpu=$MaxGpuCaptures;MaxCpu=$MaxCpuCaptures
            Limits=$limits;Device=$V7Device;Cache=[bool]$EnableBaseCache;CachePath=$BaseCachePath;SizeGB=$VhdMaxSizeGB;SourceHash=$identity.Source
            Cancel="$jobsRoot\cancel";Root=$jobsRoot;Parent=$PID;Resume=$ResumeFrom}
        $req|Add-Member NoteProperty Capture $cfg
        $req.Key=Get-EditionKey "$($req.Key)|$CaptureEngine|$CaptureReaders|85|$(($io85.Keys | Sort-Object | ForEach-Object {$io85[$_]}) -join ',')|$Adaptive|$ApplyWorkers|$WimReaders|$GpuLanes|$($cfg.BufferMiB)|$VhdMaxSizeGB|$EnableBaseCache"
    }
}
$completed=Invoke-EditionQueue $requests $jobsRoot $limits "$workParent\Edition-$hostKey.csv" $jobBudget ($SpaceReserveGB*1GB)
if($completed.Count -ne $plan.Count){throw 'Incomplete edition set.'}
if(Test-Path -LiteralPath $wimPath){throw 'Expected an empty destination for ordered consolidation.'}
foreach($row in $plan){
    $edition=$completed[[int]$row.SourceIndex]
    $directory=$edition.Folder
    $result=$edition.Result
    $cleanedCount+=[int]$result.Cleaned
    if($result.Trust){
        if($trustHash -and $trustHash -ne $result.Trust){throw 'Different boot.stl files across editions. Supply -BootTrustListPath.'}
        $trustHash=$result.Trust
        $trustCandidate=Join-Path $runRoot 'boot.stl'
        Copy-Item -LiteralPath "$directory\boot.stl" -Destination $trustCandidate -Force
    }
    $indexLog=Join-Path $logRoot "Index-$($row.OutputIndex)"
    [void](New-Item -ItemType Directory -Path $indexLog)
    foreach($log in Get-ChildItem -LiteralPath "$directory\Logs" -File){
        Copy-Item -LiteralPath $log.FullName -Destination $indexLog
    }
    $directory | Set-Content -LiteralPath "$indexLog\WorkerPath.txt"
}
foreach($row in $plan){
    $edition=$completed[[int]$row.SourceIndex]
    $single=Join-Path $edition.Folder 'install.wim'
    Start-BuildStep "Consolidating source index $($row.SourceIndex) into output index $($row.OutputIndex)."
    Assert-FreeSpace (Get-SpaceInfo $mediaRoot) (Get-Item -LiteralPath $single).Length ($SpaceReserveGB*1GB)
    if($WimlibV7Path){
        $null=Invoke-V7Process "merge-$($row.OutputIndex)" @('export',$single,'1',$wimPath,'--check') $logRoot
    }else{
        Export-WindowsImage -SourceImagePath $single -SourceIndex 1 -DestinationImagePath $wimPath -CheckIntegrity -ScratchDirectory $scratch -LogPath "$logRoot\Merge-$($row.OutputIndex).log" | Out-Null
    }
}
Assert-IndexPlan $plan @(Get-WindowsImage -ImagePath $wimPath)
