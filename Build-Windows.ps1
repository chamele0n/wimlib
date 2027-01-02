#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$MsysRoot = 'C:\msys64',
    [switch]$InstallPrerequisites,
    [switch]$Package,
    [switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
if (![Environment]::Is64BitOperatingSystem) { throw 'Windows x64 is required.' }
if ($CheckOnly -and $Package) { throw 'Packaging requires a build.' }
if ($CheckOnly -and $InstallPrerequisites) { throw 'Choose either -CheckOnly or -InstallPrerequisites.' }
$bash = Join-Path $MsysRoot 'usr\bin\bash.exe'
if (!(Test-Path -LiteralPath $bash -PathType Leaf)) {
    throw "MSYS2 not found at $MsysRoot. Install from https://www.msys2.org/ or provide -MsysRoot."
}
if ($PSScriptRoot -match '\s' -or $PSScriptRoot -notmatch '^[A-Za-z]:\\') {
    throw 'Extract to a local folder without spaces, for example C:\WimTest\wimlib.'
}
foreach ($item in 'bootstrap','tools\windows-build.sh','src\lzx_gpu.c','include\CL\cl.h') {
    if (!(Test-Path -LiteralPath (Join-Path $PSScriptRoot $item) -PathType Leaf)) {
        throw "Missing $item. Extract the entire archive first."
    }
}
$previousSystem=$env:MSYSTEM
$previousDir=$env:CHERE_INVOKING
Push-Location -LiteralPath $PSScriptRoot
try {
    $env:MSYSTEM='CLANG64'
    $env:CHERE_INVOKING='1'
    $command='set -e; chmod +x bootstrap tools/*.sh; bash tools/windows-build.sh'
    if ($InstallPrerequisites) { $command+=' --install-prerequisites' }
    if ($CheckOnly) { $command='set -e; for t in autoreconf automake git libtoolize make pkgconf clang strip; do command -v $t; done; echo Toolchain-found' }
    & $bash --login -c $command
    if ($LASTEXITCODE -ne 0) { throw "Build or preflight failed (exit $LASTEXITCODE). If MSYS2 updated core packages, reopen PowerShell and repeat setup." }
    if ($CheckOnly) { return }
    $outDir=Join-Path $PSScriptRoot 'wimlib-1.14.5-gpu-v8.4-windows-x86_64-bin'
    $exe=Join-Path $outDir 'wimlib-imagex.exe'
    if (!(Test-Path -LiteralPath $exe) -or !(Get-ChildItem -LiteralPath $outDir -Filter 'libwim*.dll' -File)) {
        throw 'Executable or DLL missing from build output.'
    }
    & $exe --version
    if ($LASTEXITCODE -ne 0) { throw 'The built executable could not start.' }
    Write-Host "Built $exe"
    if ($Package) {
        & "$PSScriptRoot\Test-WimRelease.ps1" -Exe $exe
        $archive="$outDir-$(Get-Date -Format yyyyMMdd-HHmmss).zip"
        Copy-Item -LiteralPath "$PSScriptRoot\CHANGELOG.md","$PSScriptRoot\RC1.md","$PSScriptRoot\GPU-START-HERE.md" -Destination $outDir
        Copy-Item -LiteralPath "$PSScriptRoot\SERVICING.md","$PSScriptRoot\WimAdaptive.ps1","$PSScriptRoot\WimPerfMon.ps1","$PSScriptRoot\Show-WimPerfMon.ps1" -Destination $outDir
        [void](New-Item -ItemType Directory -Path "$outDir\iso" -Force)
        Copy-Item -Path "$PSScriptRoot\iso\*.ps1" -Destination "$outDir\iso" -Force
        Compress-Archive -LiteralPath $outDir -DestinationPath $archive -CompressionLevel Optimal
        $sha=(Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash
        "$sha  $(Split-Path -Leaf $archive)" | Set-Content -LiteralPath "$archive.sha256" -Encoding ASCII
        Write-Host "Packaged $archive with SHA256 $sha"
        Write-Host 'Keep the corresponding source ZIP with the binaries for distribution.'
    }
    Write-Host 'Keep the output folder together. Run .\Test-WimGpu.ps1 on the GPU PC.'
}
finally {
    $env:MSYSTEM=$previousSystem
    $env:CHERE_INVOKING=$previousDir
    Pop-Location
}
