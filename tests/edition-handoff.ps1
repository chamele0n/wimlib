#Requires -Version 5.1
# Exercise real process boundaries using text fixtures only.
$ErrorActionPreference='Stop'
Set-StrictMode -Version 3
$ProgressPreference='SilentlyContinue'
$runRoot=(New-Item -ItemType Directory -Path "$env:TEMP\Edition handoff $([guid]::NewGuid())").FullName
$logRoot="$runRoot\Logs"
$workParent=$mediaRoot=$scratch=$runRoot
[void](New-Item -ItemType Directory -Path $logRoot)
$src="$PSScriptRoot\..\iso"
foreach($name in 'Build-EditionSet','EditionMetrics','EditionPolicy','EditionScheduler','Service-Edition'){
    Copy-Item -LiteralPath "$src\$name.ps1" -Destination $runRoot
}
$mock={
    $PSModuleAutoLoadingPreference='All'
    function Export-WindowsImage($SourceImagePath,$SourceIndex,$DestinationImagePath){
        Set-Content -LiteralPath $DestinationImagePath -Value $SourceIndex
    }
    function Get-WindowsImage($ImagePath){@{ImageName="Edition $(Get-Content -LiteralPath $ImagePath)"}}
    function Get-WindowsPackage {
        [pscustomobject]@{PackageName='Package_for_RollupFix~test~17763.9625.1.1';PackageState='Installed'}
    }
    function Mount-WindowsImage {}
    function Dismount-WindowsImage {}
    function Add-WindowsPackage($PackagePath){Add-Content "$runRoot\order.txt" (Split-Path $PackagePath -Leaf)}
}
$worker=(Get-Content -LiteralPath "$src\EditionWorker.ps1" -Raw).Replace('#Requires -RunAsAdministrator','').Replace('Import-Module Dism',$mock.ToString())
if($worker -match 'Import-Module Dism' -or $worker -notmatch 'function Export-WindowsImage'){throw 'Missing fixture'}
Set-Content -LiteralPath "$runRoot\EditionWorker.ps1" -Value $worker
function Write-Step($Message){Write-Host $Message}
function Start-BuildStep($Message){Write-Host $Message}
function Get-SpaceInfo($Path){@{Free=500GB}}
function Assert-FreeSpace {}
function Export-WindowsImage($SourceImagePath,$SourceIndex,$DestinationImagePath){
    Add-Content -LiteralPath $DestinationImagePath -Value (Get-Content -LiteralPath $SourceImagePath)
}
function Get-WindowsImage($ImagePath){Get-Content -LiteralPath $ImagePath}
function Assert-IndexPlan($Plan,$Images){if(($Images -join ',') -ne '2,4'){throw 'Merge order'}}
$plan=@(foreach($id in 2,4){
    [pscustomobject]@{SourceIndex=$id;ImageName="Edition $id";Service=$true;OutputIndex=$id/2}
})
$sourceWim="$runRoot\source.txt"
Set-Content $sourceWim 'fixture'
$wimPath="$runRoot\combined.txt"
$packages=@(foreach($i in 1,2){Set-Content "$runRoot\$i.txt" $i;Get-Item "$runRoot\$i.txt"})
$ServicingMode='OptimizedMount'
$recapture=$false
$IntegrityPolicy='Strict'
$CleanupComponentStore=$false
$ExpectedRollupBuild=9625
$BootTrustPolicy='Preserve'
$trustOverride=$trustHash=$ResumeFrom=$null
$cleanedCount=$EditionRetries=$MaxCpuPercent=$MaxRamPercent=$MaxGpuPercent=0
$WimlibV7Path=''
$MaxDiskPercent=90
$SpaceReserveGB=$MaxConcurrentImages=2
$jobBudget=1GB
$AdaptiveScheduling=$false
$NoProfileCache=$true
. "$runRoot\Build-EditionSet.ps1"
foreach($entry in $completed.Values){
    if(((Get-Content "$($entry.Folder)\order.txt") -join ',') -ne '1.txt,2.txt'){throw 'Package order'}
}
Write-Host 'Edition handoff and ordered merge passed.'
& {
    . $mock
    $mountRoot=$indexLog=$runRoot
    $index=1
    $label='Sequential fixture'
    $skipPackages=$false
    . "$runRoot\Service-Edition.ps1"
    if($wimMounted -or ((Get-Content "$runRoot\order.txt") -join ',') -ne '1.txt,2.txt'){
        throw 'Sequential servicing did not close the image or lost package order'
    }
    Write-Host 'Sequential service fixture passed.'
}
