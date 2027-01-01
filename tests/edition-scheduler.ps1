#Requires -Version 5.1
# No real mounts, ISO, hardware counters or administrator rights required.
$ErrorActionPreference='Stop'
Set-StrictMode -Version 3
$ProgressPreference='SilentlyContinue'
. "$PSScriptRoot\..\iso\EditionScheduler.ps1"
function Assert-EditionTest($Condition,$Message){if(!$Condition){throw $Message}}
$low=@{CPU=10;RAM=20;Disk=5;GPU=1}
$limits=@{CPU=85;RAM=75;Disk=90;GPU=85}
foreach($resource in $limits.Keys){
    $load=$low.Clone()
    $load[$resource]=65
    $p=Get-EditionProjection $load $low @{} $limits 1
    Assert-EditionTest (!$p.Allow) "Missed predicted pressure on $resource"
}
Assert-EditionTest (Get-EditionProjection $low $low @{} $limits 1).Allow 'Could not admit small job'
$logRoot=(New-Item -ItemType Directory -Path (Join-Path $env:TEMP ("EditionTest-"+[guid]::NewGuid()))).FullName
$runRoot=$logRoot
$cache="$logRoot\profile.csv"
Save-EditionHistory $cache @{mounting=$low}
Assert-EditionTest ((Get-EditionHistory $cache).mounting.CPU -eq 10) 'History round trip'
$MaxConcurrentImages=2;$AdaptiveScheduling=$false;$NoProfileCache=$true
$ResumeFrom=$null;$EditionRetries=1;$ObservationSeconds=5;$HighSamples=3
function Write-Step($Message){$script:events+=$Message}
function Start-Sleep([int]$Seconds){}
function Get-SpaceInfo($p){@{Free=500GB}}
function Get-EditionSample {if(!$script:missing){$low}}
function Start-EditionProcess($Request,$Folder){
    [void](New-Item -ItemType Directory -Path "$Folder\Logs")
    $id=$Request.SourceIndex
    $script:starts+=$id
    $code=if($id -eq 4 -and $Request.Attempt -eq 1 -and $script:fail){1}else{0}
    Set-Content -LiteralPath "$Folder\install.wim" -Value $id
    @{Key=$Request.Key;Index=$id;Name=$Request.Name;Trust=$null;Digest=(Get-FileHash "$Folder\install.wim").Hash}|ConvertTo-Json|Set-Content "$Folder\complete.json"
    $p=[pscustomobject]@{ExitCode=$code;Ticks=$(if($id -eq 2){4}else{1})}
    $p|Add-Member ScriptProperty HasExited {$this.Ticks--;return $this.Ticks -le 0}
    $p|Add-Member ScriptMethod WaitForExit {}
    $p|Add-Member ScriptMethod Dispose {}
    $p
}
function Test-EditionRun($dir){
    $script:events=@();$script:starts=@()
    $requests=@(foreach($id in 2,4){[pscustomobject]@{SourceIndex=$id;Name="Edition $id";Service=$false;Key="key$id";Attempt=1}})
    Invoke-EditionQueue $requests "$logRoot\$dir\Jobs" $limits $cache 1GB 2GB
}
$missing=$false;$fail=$false
$done=Test-EditionRun 'parallel'
Assert-EditionTest ($done.Count -eq 2 -and $events[2] -like '*4 complete*') 'Expected out-of-order completion'
$fail=$true
$done=Test-EditionRun 'retry'
Assert-EditionTest (($starts -join ',') -eq '2,4,4' -and $done.Count -eq 2) 'Failed retry'
$fail=$false;$missing=$true;$AdaptiveScheduling=$true
$done=Test-EditionRun 'serial'
Assert-EditionTest ($events[1] -like '*2 complete*') 'Missing counter fallback'
$missing=$false
$done=Test-EditionRun 'monitored'
Assert-EditionTest ($done.Count -eq 2 -and (Test-Path "$logRoot\Scheduler.csv")) 'Adaptive admission'
$ResumeFrom="$logRoot\parallel"
$done=Test-EditionRun 'resume'
Assert-EditionTest ($starts.Count -eq 0 -and $done.Count -eq 2) 'Resume started new workers'
Set-Content "$ResumeFrom\Jobs\Index-2\Attempt-1\install.wim" 'damaged'
try{$done=Test-EditionRun 'corrupt';throw 'Corruption accepted'}catch{if($_.Exception.Message -notlike 'Damaged checkpoint*'){throw}}
"Predictive admission, history, out-of-order completion, retry, serial fallback and resume passed. Logs $logRoot"
