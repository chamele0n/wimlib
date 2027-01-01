$ErrorActionPreference='Stop'
Set-StrictMode -Version 3
. "$PSScriptRoot\..\iso\CaptureQueue.ps1"
$cfg=@{Engine='Auto';MaxCpu=1;MaxGpu=1;Limits=@{CPU=85;RAM=75;GPU=85;Disk=90};Threads=20;CpuThreads=4}
$light=@{CPU=20;RAM=40;GPU=5;Disk=10}
$gpu=@(@{Engine='GPU';Clock=[Diagnostics.Stopwatch]::StartNew()})
if((Select-CaptureEngine $cfg $light @() @{}) -ne 'GPU'){throw 'GPU preferred'}
if((Select-CaptureEngine $cfg $light $gpu @{}) -ne 'CPU'){throw 'CPU spillover'}
if((Select-CaptureEngine $cfg $light $gpu @{CPU=95;GPU=30}) -ne 'Wait'){throw 'Wait for faster GPU'}
$hot=$light.Clone();$hot.GPU=95
if((Select-CaptureEngine $cfg $hot @() @{}) -ne 'CPU'){throw 'Hot GPU'}
$hot.RAM=80
if((Select-CaptureEngine $cfg $hot @() @{}) -ne 'Wait'){throw 'RAM guard'}
if((Select-CaptureEngine $cfg $null @() @{}) -ne 'CPU'){throw 'Missing counters'}
function Write-Step($Message){Write-Host $Message}
$dir=(New-Item -ItemType Directory -Path "$env:TEMP\Granted-$([guid]::NewGuid())").FullName
$running=@{2=@{Lease=$null;Finished=$false;Path=$dir;Request=@{Capture=$cfg;SourceIndex=2}}}
$state=@{Rates=@{};Since=[Diagnostics.Stopwatch]::StartNew()}
Set-Content "$dir\capture.ready" 'test'
Update-CaptureQueue $running $state $light
if((Get-Content "$dir\grant.json" -Raw|ConvertFrom-Json).Engine -ne 'GPU'){throw 'Missing grant'}
Set-Content "$dir\capture.done" '{"Engine":"GPU","Seconds":34}'
Update-CaptureQueue $running $state $light
if(!$running[2].Finished -or $state.Rates.GPU -ne 34){throw 'Grant not released'}
'Capture admission fixture passed.'
