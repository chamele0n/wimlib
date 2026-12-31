#Requires -Version 5.1
#Requires -RunAsAdministrator
# Read-only Windows x64 setup media checks before booting a disposable VM.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Iso,
    [string]$Exe="$PSScriptRoot\..\wimlib-1.14.5-gpu-v8.0-rc1-windows-x86_64-bin\wimlib-imagex.exe",
    [int]$ExpectedIndexes=0,
    [switch]$CrossCheck
)
$ErrorActionPreference='Stop'
$file=Get-Item -LiteralPath $Iso
if($file.PSIsContainer -or $file.Extension -ne '.iso'){throw 'Expected an ISO file.'}
$Exe=(Get-Item -LiteralPath $Exe).FullName
$disk=Get-DiskImage -ImagePath $file.FullName
$mountedHere=$false
try {
    if(!$disk.Attached){
        $disk=Mount-DiskImage -ImagePath $file.FullName -Access ReadOnly -PassThru
        $mountedHere=$true
    }
    $vol=@($disk | Get-Volume | Where-Object DriveLetter)
    if($vol.Count -ne 1){throw 'Expected one mounted ISO drive letter.'}
    $root="$($vol[0].DriveLetter):\"
    foreach($item in 'setup.exe','bootmgr','boot\bcd','efi\boot\bootx64.efi','sources\boot.wim','sources\install.wim'){
        if(!(Get-Item -LiteralPath (Join-Path $root $item)).Length){throw "Empty media file $item"}
    }
    foreach($name in 'boot','install'){
        $path=Join-Path $root "sources\$name.wim"
        $images=@(Get-WindowsImage -ImagePath $path)
        if(!$images.Count){throw "No indexes in $path"}
        if($name -eq 'install' -and $ExpectedIndexes -gt 0 -and $images.Count -ne $ExpectedIndexes){throw "Unexpected install index count $($images.Count)"}
        $images | Format-Table ImageIndex,ImageName,ImageSize
        & $Exe verify $path --cpu-only
        if($LASTEXITCODE){throw "CPU verification failed on $path"}
        if($name -eq 'install' -and $CrossCheck){
            & $Exe verify $path --gpu-crosscheck
            if($LASTEXITCODE){throw 'Install WIM GPU cross-check failed or lacked coverage.'}
        }
    }
    Write-Host 'Media checks passed. VM boot and installation remain separate checks.'
} finally {
    if($mountedHere){Dismount-DiskImage -ImagePath $file.FullName | Out-Null}
}
