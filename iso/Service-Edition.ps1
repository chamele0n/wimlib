# Shared by sequential servicing and isolated edition workers. Dot-source in the mount owner's scope.
function Invoke-OfflineComponentCleanup {
    param([string]$MountPath, [string]$ScratchPath, [string]$Logs, [array]$Packages)
    $status = Join-Path $Logs 'CleanupStatus.txt'
    $pending = @($Packages | Where-Object {
        ([string]$_.PackageState -replace '\s','') -match 'Pending$'
    })
    if ($pending.Count -or (Test-Path -LiteralPath (Join-Path $MountPath 'Windows\WinSxS\pending.xml') -PathType Leaf)) {
        $reason = 'Skipped component cleanup because servicing actions are pending.'
        Set-Content -LiteralPath $status -Value $reason -Encoding UTF8
        Write-Warning "$reason See $status"
        return $false
    }

    $log = Join-Path $Logs 'ComponentCleanup.log'
    Write-Verbose "Offline DISM cleanup log: $log"
    $arguments = @("/Image:$MountPath", '/Cleanup-Image', '/StartComponentCleanup',
        '/NoRestart', "/ScratchDir:$ScratchPath", "/LogPath:$log")
    & "$env:SystemRoot\System32\dism.exe" @arguments | Out-Host
    $code = $LASTEXITCODE
    if ($code -notin 0,3010) {
        $reason = "Component cleanup failed with exit code $code. See $log."
        Set-Content -LiteralPath $status -Value $reason -Encoding UTF8
        throw $reason
    }
    if ($code -eq 3010) { Write-Warning 'DISM reports that a restart is required to finish cleanup.' }
    Set-Content -LiteralPath $status -Value "Component cleanup completed. DISM exit code $code." -Encoding UTF8
    return $true
}

. "$PSScriptRoot\EditionMetrics.ps1"
$editionClock=[Diagnostics.Stopwatch]::StartNew()
if($ServicingMode -in 'Mount','OptimizedMount'){
Start-BuildStep "$label - mounting WIM."
Mount-WindowsImage -Optimize:($ServicingMode -eq 'OptimizedMount') -ImagePath $wimPath -Index $index -Path $mountRoot `
    -CheckIntegrity -ScratchDirectory $scratch -LogPath (Join-Path $indexLog 'Mount.log') |
    Out-Host
$wimMounted = $true
Write-EditionTiming 'Mount'
}

Get-WindowsPackage -Path $mountRoot -ScratchDirectory $scratch `
    -LogPath (Join-Path $indexLog 'Before.log') |
    Select-Object PackageName, PackageState, ReleaseType, InstallTime |
    Export-Csv -LiteralPath (Join-Path $indexLog 'Packages-Before.csv') -NoTypeInformation

Write-EditionTiming 'InventoryBefore'
for ($i = 0; $i -lt $packages.Count; $i++) {
    $package = $packages[$i]
    $packageLog = Join-Path $indexLog ('{0:D3}-{1}.log' -f ($i + 1), $package.BaseName)
    Write-Verbose "Package log: $packageLog"
    Start-BuildStep "$label - package $($i + 1)/$($packages.Count) - $($package.Name)"

    try {
        # Applicability checks remain enabled. Do not skip pending work:
        # offline servicing legitimately leaves some packages pending.
        Add-WindowsPackage -Path $mountRoot -PackagePath $package.FullName `
            -ScratchDirectory $scratch -LogPath $packageLog -NoRestart -ErrorAction Stop |
            Format-List | Out-Host
    }
    catch {
        throw "Package $($package.Name) failed on index $index. Review $packageLog. $($_.Exception.Message)"
    }
    Write-EditionTiming "Package $($package.Name)"
}

$didClean = $false
if ($CleanupComponentStore) {
    Start-BuildStep "$label - checking and cleaning the offline component store."
    $currentPackages = @(Get-WindowsPackage -Path $mountRoot -ScratchDirectory $scratch `
        -LogPath (Join-Path $indexLog 'BeforeCleanup.log'))
    $didClean = Invoke-OfflineComponentCleanup $mountRoot $scratch $indexLog $currentPackages
    Write-EditionTiming 'Cleanup'
    if ($didClean) { $cleanedCount++ }
}

$inventory = @(Get-WindowsPackage -Path $mountRoot -ScratchDirectory $scratch `
    -LogPath (Join-Path $indexLog 'After.log'))

$inventory | Select-Object PackageName, PackageState, ReleaseType, InstallTime |
    Export-Csv -LiteralPath (Join-Path $indexLog 'Packages-After.csv') -NoTypeInformation

Write-EditionTiming 'InventoryAfter'
$rollups = @($inventory | Where-Object { $_.PackageName -like 'Package_for_RollupFix~*' })
$rollups | Select-Object PackageName, PackageState | Format-Table -AutoSize | Out-Host

if ($ExpectedRollupBuild) {
    $pattern = '~\d+\.' + $ExpectedRollupBuild + '\.'
    $expected = @($rollups | Where-Object {
        $_.PackageName -match $pattern -and
        ([string]$_.PackageState -replace '\s', '') -in @('Installed', 'InstallPending')
    })
    if ($expected.Count -eq 0) {
        throw "Expected rollup revision $ExpectedRollupBuild is not Installed or InstallPending on index $index."
    }
    Write-Step "Verified rollup revision $ExpectedRollupBuild in offline package inventory."
}

# A matching trust-list file may be available in the serviced image.
# Instead of assuming differing files are interchangeable, require an
# explicit trust list if multiple selected indexes disagree.
$imageTrust = Join-Path $mountRoot 'Windows\Boot\EFI\boot.stl'
if ($BootTrustPolicy -ne 'Preserve' -and -not $trustOverride -and (Test-Path -LiteralPath $imageTrust -PathType Leaf)) {
    if ((Get-Item -LiteralPath $imageTrust).Length -gt 0) {
        $hash = (Get-FileHash -LiteralPath $imageTrust -Algorithm SHA256).Hash
        if ($trustHash -and $trustHash -ne $hash) {
            throw 'Selected WIM indexes contain different boot.stl files. Supply a matching -BootTrustListPath.'
        }
        $trustCandidate = Join-Path $runRoot 'boot.stl'
        Copy-Item -LiteralPath $imageTrust -Destination $trustCandidate -Force
        $trustHash = $hash
    }
}

Write-EditionTiming 'CheckRollupAndTrust'
if($ServicingMode -in 'VirtualDisk','ApplyCapture'){
    Write-Step 'Offline package servicing complete.'
}elseif ($skipPackages -and !$didClean) {
    Start-BuildStep "$label - closing unchanged image."
    Dismount-WindowsImage -Path $mountRoot -Discard -ScratchDirectory $scratch `
        -LogPath (Join-Path $indexLog 'Unchanged.log') | Out-Host
    $wimMounted = $false
    Write-EditionTiming 'Discard'
} else {
Start-BuildStep "$label - committing changes."
Dismount-WindowsImage -Path $mountRoot -Save -CheckIntegrity `
    -ScratchDirectory $scratch -LogPath (Join-Path $indexLog 'Commit.log') |
    Out-Host
$wimMounted = $false
Write-EditionTiming 'Commit'
}
