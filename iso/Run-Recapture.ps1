# Worker scope. Only detached, hashed servicing checkpoints can be reopened.
. "$PSScriptRoot\AppliedEdition.ps1"
$cfg=$job.Capture
$diskState=@{File=$null}
$isVhd=$job.Mode -eq 'VirtualDisk'
$properties=Get-SetupProperties $job.Source $job.SourceIndex Original
Assert-SourceEdition $job $properties
Write-EditionTiming 'SourceMetadata'
$diskFile="$runRoot\edition.vhdx"
$reused=$false
try {
    if($isVhd){
        Import-Module Hyper-V
        if($cfg.Resume){
            $prior=Get-ChildItem -Path "$($cfg.Resume)\Jobs\Index-$($job.SourceIndex)\Attempt-*\serviced.json" -File -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTimeUtc -Descending|Select-Object -First 1
            if($prior){
                $previous=$prior.DirectoryName
                $manifest=Get-Content -LiteralPath $prior.FullName -Raw|ConvertFrom-Json
                $diskFile="$previous\edition.vhdx"
                if($manifest.Key -ne $job.Key -or $manifest.Hash -ne (Get-FileHash -LiteralPath $diskFile).Hash){throw 'Serviced checkpoint mismatch'}
                $parentFile=(Get-VHD -Path $diskFile).ParentPath
                if($parentFile){
                    if((Get-Content -LiteralPath "$parentFile.sha256" -First 1) -ne (Get-FileHash -LiteralPath $parentFile).Hash){throw 'Invalid differencing parent'}
                }
                if($job.Service){
                    $csv="$previous\Logs\Packages-After.csv"
                    if($manifest.Inventory -ne (Get-FileHash -LiteralPath $csv).Hash){throw 'Invalid checkpoint inventory'}
                    Copy-Item -LiteralPath $csv -Destination $indexLog
                }
                $trustHash=$manifest.Trust
                if($trustHash){
                    if($trustHash -ne (Get-FileHash -LiteralPath "$previous\boot.stl").Hash){throw 'Invalid checkpoint boot.stl'}
                    Copy-Item -LiteralPath "$previous\boot.stl" -Destination $runRoot
                }
                $cleanedCount=$manifest.Cleaned
                $reused=$true
                Write-Step "Reusing detached serviced disk $diskFile"
                Write-EditionTiming 'ValidateCheckpoint'
            }
        }
        if(!$reused){
            Start-BuildStep "$label - preparing virtual disk"
            if($cfg.Cache){
                $baseVhd=Get-PristineParent
                $null=New-VHD -Path $diskFile -ParentPath $baseVhd -Differencing
                $mountRoot=Open-EditionVolume $diskFile
                Write-EditionTiming 'AttachChild'
            }else{
                $mountRoot=Open-EditionVolume $diskFile -Initialize
                Write-EditionTiming 'PrepareDisk'
                Expand-EditionTree $mountRoot
            }
        }
    }else{
        $mountRoot="$runRoot\Applied"
        Expand-EditionTree $mountRoot
    }
    if(!$reused){
        if(!(Test-Path -LiteralPath "$mountRoot\Windows\System32\config\SYSTEM")){throw 'Applied Windows tree missing'}
        if($job.Service){. "$PSScriptRoot\Service-Edition.ps1"}
        if($isVhd){
            Close-EditionVolume
            $inv=if($job.Service){(Get-FileHash -LiteralPath "$indexLog\Packages-After.csv").Hash}
            @{Key=$job.Key;Hash=(Get-FileHash -LiteralPath $diskFile).Hash;Inventory=$inv;Trust=$trustHash;Cleaned=$cleanedCount}|
                ConvertTo-Json|Set-Content -LiteralPath "$runRoot\serviced.tmp" -Encoding UTF8
            Move-Item -LiteralPath "$runRoot\serviced.tmp" -Destination "$runRoot\serviced.json"
            Write-EditionTiming 'CheckpointDisk'
        }
    }
    if($isVhd){
        $mountRoot=Open-EditionVolume $diskFile -ReadOnly
        Write-EditionTiming 'AttachReadOnly'
    }
    if(!(Test-Path -LiteralPath "$mountRoot\Windows\System32\config\SYSTEM")){throw 'No offline SYSTEM hive for capture'}
    Invoke-EditionCapture $mountRoot
}finally{
    Close-EditionVolume
}
