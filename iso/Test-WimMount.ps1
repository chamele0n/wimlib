#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding(DefaultParameterSetName='Wim')]
param(
    [Parameter(Mandatory,ParameterSetName='Wim')][string]$SourceWim,
    [Parameter(Mandatory,ParameterSetName='Iso')][string]$SourceIso,
    [ValidateRange(1,65535)][int[]]$Index=@(2),
    [ValidateSet('Mount','OptimizedMount')][string[]]$Mode=@('Mount','OptimizedMount'),
    [ValidateSet('Discard','Save')][string[]]$Close=@('Discard'),
    [ValidateRange(1,10)][int]$Iterations=1,
    [switch]$Inventory,
    [switch]$KeepWim,
    [string]$WorkRoot="$env:SystemDrive\WimTest\MountTests"
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version 3
Import-Module Dism
$owned=$false
$root=(New-Item -ItemType Directory -Path (Join-Path $WorkRoot ([guid]::NewGuid().ToString('N')))).FullName
Write-Host "Mount benchmark results in $root"
function Seconds($Clock){[math]::Round($Clock.Elapsed.TotalSeconds,3)}
try {
    if($SourceIso){
        $iso=(Get-Item -LiteralPath $SourceIso).FullName
        $disk=Get-DiskImage -ImagePath $iso
        if(!$disk.Attached){
            $disk=Mount-DiskImage -ImagePath $iso -PassThru
            $owned=$true
        }
        $vol=@($disk|Get-Volume|Where-Object DriveLetter)
        if($vol.Count -ne 1){throw 'Expected one mounted ISO drive letter.'}
        $SourceWim="$($vol[0].DriveLetter):\sources\install.wim"
    }
    $source=(Get-Item -LiteralPath $SourceWim).FullName
    $rows=@()
    $number=0
    foreach($id in $Index){
        $image=Get-WindowsImage -ImagePath $source -Index $id
        foreach($action in $Close){
            for($round=1;$round -le $Iterations;$round++){
                $order=$Mode.Clone()
                if(!($round%2)){[array]::Reverse($order)}
                foreach($method in $order){
                    $number++
                    $dir=(New-Item -ItemType Directory -Path "$root\$number").FullName
                    $mount=(New-Item -ItemType Directory -Path "$dir\Mount").FullName
                    $scratch=(New-Item -ItemType Directory -Path "$dir\Scratch").FullName
                    $wim="$dir\trial.wim"
                    $mounted=$false
                    Write-Host "Trial $number | index $id | $method | $action | exporting fresh private WIM"
                    $watch=[Diagnostics.Stopwatch]::StartNew()
                    Export-WindowsImage -SourceImagePath $source -SourceIndex $id -DestinationImagePath $wim -CheckIntegrity -ScratchDirectory $scratch -LogPath "$dir\Export.log"|Out-Null
                    $export=Seconds $watch
                    try {
                        Write-Host 'Mounting...'
                        $watch.Restart()
                        Mount-WindowsImage -ImagePath $wim -Index 1 -Path $mount -CheckIntegrity -Optimize:($method -eq 'OptimizedMount') -ScratchDirectory $scratch -LogPath "$dir\Mount.log"|Out-Null
                        $mounted=$true
                        $open=Seconds $watch
                        $inv=0
                        if($Inventory){
                            $watch.Restart()
                            Get-WindowsPackage -Path $mount -ScratchDirectory $scratch -LogPath "$dir\Inventory.log"|Out-Null
                            $inv=Seconds $watch
                        }
                        Write-Host "Mounted in $open s. Dismounting ($action)..."
                        $opts=if($action -eq 'Save'){@{Save=$true;CheckIntegrity=$true}}else{@{Discard=$true}}
                        $watch.Restart()
                        Dismount-WindowsImage -Path $mount @opts -ScratchDirectory $scratch -LogPath "$dir\Close.log"|Out-Null
                        $mounted=$false
                        $end=Seconds $watch
                        $row=[pscustomobject]@{Trial=$number;Index=$id;Edition=$image.ImageName;Mode=$method;Close=$action;ExportSec=$export;MountSec=$open;InventorySec=$inv;DismountSec=$end;MountCloseSec=[math]::Round($open+$end,3);TotalExclExportSec=[math]::Round($open+$inv+$end,3)}
                        $row|Export-Csv "$root\Trials.csv" -Append -NoTypeInformation -Encoding UTF8
                        $rows+=$row
                        if(!$KeepWim){Remove-Item -LiteralPath $wim -Force}
                    }finally{
                        if($mounted){Dismount-WindowsImage -Path $mount -Discard -ScratchDirectory $scratch -LogPath "$dir\Discard.log"|Out-Null}
                    }
                }
            }
        }
    }
    $rows|Format-Table Trial,Index,Mode,Close,ExportSec,MountSec,InventorySec,DismountSec,MountCloseSec -AutoSize
}finally{
    if($owned){Dismount-DiskImage -ImagePath $iso|Out-Null}
}
