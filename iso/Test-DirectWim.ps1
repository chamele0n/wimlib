#Requires -Version 5.1
# Read one image from a regular WIM into a newly recompressed WIM.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceWim,
    [ValidateRange(1,65535)][int]$Index=2,
    [ValidateSet(256,512,1024,2048,4096)][int]$RangeKiB=256,
    [ValidateRange(0,16)][int]$WimReaders=4,
    [ValidateRange(1,64)][int]$Threads=20,
    [ValidateRange(1,8)][int]$GpuLanes=3,
    [ValidateRange(35,100)][int]$CompressionLevel=50,
    [ValidateSet('GPU','CPU')][string]$Engine='GPU',
    [switch]$Adaptive,[switch]$PublishCounters,[switch]$DiscardOutputWim,
    [string]$WorkRoot="$env:SystemDrive\WimTest\Direct",
    [string]$Exe="$PSScriptRoot\..\wimlib-1.14.5-gpu-v8.5-windows-x86_64-bin\wimlib-imagex.exe"
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version 3
. "$PSScriptRoot\AppliedEdition.ps1"
$job=@{Exe=(Get-Item -LiteralPath $Exe).FullName}
$cfg=@{IO85=@{Range=$RangeKiB};Device='Auto';AdaptiveIO=[bool]$Adaptive;Publish=[bool]$PublishCounters;WimReaders=$WimReaders;Lanes=$GpuLanes}
[void](New-Item -ItemType Directory -Force -Path $WorkRoot)
$src=(Get-Item -LiteralPath $SourceWim).FullName
$runRoot=(New-Item -ItemType Directory -Path (Join-Path $WorkRoot ([guid]::NewGuid().ToString()))).FullName
$indexLog=(New-Item -ItemType Directory -Path "$runRoot\Logs").FullName
Write-Host "Direct export logs $indexLog"
$out="$runRoot\install.wim"
$before=Get-SetupProperties $src $Index Original
if(!$before['NAME']){throw 'Missing source image name'}
$flag=if($Engine -eq 'GPU'){'--gpu'}else{'--cpu-only'}
Write-Host "Exporting index $Index with $Engine and $WimReaders range readers"
$options=@('export',$src,"$Index",$out,'--recompress',"--compress=LZX:$CompressionLevel",'--chunk-size=32768',"--threads=$Threads",'--include-integrity',$flag)
if($Adaptive){$options+='--adaptive-workers'}
$timer=[Diagnostics.Stopwatch]::StartNew()
$diag=Invoke-ImageTool Direct $options
$export=$timer.Elapsed.TotalSeconds
Write-Host 'Verifying exported WIM'
$timer.Restart()
$null=Invoke-ImageTool Verify @('verify',$out,'--cpu-only')
$verify=$timer.Elapsed.TotalSeconds
$after=Get-SetupProperties $out 1 Captured
foreach($k in $before.Keys){if($before[$k] -cne $after[$k]){throw "Image metadata mismatch $k"}}
$queued=0L
foreach($m in [regex]::Matches($diag,'\[input84\] readers=\d+ queued=(\d+)')){$queued+=[long]$m.Groups[1].Value}
$gpu=0L
$cpu=0L
foreach($m in [regex]::Matches($diag,'eligible=\d+ gpu=(\d+) cpu=(\d+)')){
    $gpu+=[long]$m.Groups[1].Value
    $cpu+=[long]$m.Groups[2].Value
}
if($Engine -eq 'GPU' -and (!$gpu -or $cpu -or $diag -match 'CPU fallback| failed=1')){throw 'Full GPU execution unconfirmed. See Direct.err'}
if($WimReaders -and !$queued){Write-Warning 'No eligible resources queued. The standard path ran.'}
$row=[pscustomobject]@{Index=$Index;Name=$before['NAME'];Engine=$Engine;Level=$CompressionLevel;Threads=$Threads;WimReaders=$WimReaders;RangeKiB=$RangeKiB;Queued=$queued;GpuChunks=$gpu;ExportSec=[Math]::Round($export,3);VerifySec=[Math]::Round($verify,3);Bytes=(Get-Item -LiteralPath $out).Length}
$row|Export-Csv -LiteralPath "$indexLog\Direct.csv" -NoTypeInformation
$row
if($DiscardOutputWim){Remove-Item -LiteralPath $out}else{Write-Host "Retained $out"}
