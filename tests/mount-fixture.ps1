# No DISM or real WIM access. Validate the benchmark against text fixtures.
$ErrorActionPreference='Stop'
$root=(New-Item -ItemType Directory -Path "$env:TEMP\MountFixture-$([guid]::NewGuid())").FullName
$inputFile="$root\input.txt"
Set-Content $inputFile 'original'
$script:events=@()
function Get-WindowsImage { @{ImageName='test'} }
function Export-WindowsImage($DestinationImagePath){Set-Content $DestinationImagePath 'private'}
function Mount-WindowsImage($ImagePath,[switch]$Optimize){
    if((Get-Content $ImagePath) -ne 'private'){throw 'Mounted original'}
    $script:events+="mount-$([bool]$Optimize)"
}
function Get-WindowsPackage {$script:events+='inventory'}
function Dismount-WindowsImage([switch]$Discard,[switch]$Save){
    if($Discard -eq $Save){throw 'Invalid close mode'}
    $script:events+="save-$([bool]$Save)"
}
$code=(Get-Content "$PSScriptRoot\..\iso\Test-WimMount.ps1" -Raw).Replace('#Requires -RunAsAdministrator','').Replace('Import-Module Dism','')
& ([scriptblock]::Create($code)) -SourceWim $inputFile -Close Discard,Save -Inventory -Iterations 2 -WorkRoot $root
$csv=Import-Csv -LiteralPath (Get-ChildItem $root -Filter Trials.csv -Recurse).FullName
if($csv.Count -ne 8 -or ($script:events -join ' ') -notlike 'mount-False inventory save-False mount-True inventory save-False mount-True*save-True' -or (Get-Content $inputFile) -ne 'original'){throw "Unexpected sequence $script:events"}
'Mount benchmark fixture passed.'
