# Windows PowerShell only. Uses text fixtures, no WIMs or Hyper-V.
$ErrorActionPreference='Stop'
Set-StrictMode -Version 3
$runRoot=(New-Item -ItemType Directory -Path "$env:TEMP\Recapture test $([guid]::NewGuid())").FullName
$indexLog=(New-Item -ItemType Directory -Path "$runRoot\Logs").FullName
$program="$runRoot\fixture.exe"
Add-Type -OutputType ConsoleApplication -OutputAssembly $program -TypeDefinition @"
using System;
using System.IO;
class Fixture {
  static int Main(string[] a){
    string r=Environment.GetEnvironmentVariable("WIMLIB_CAPTURE_READERS");
    string w=Environment.GetEnvironmentVariable("WIMLIB_APPLY_WORKERS");
    if(r!=(a[0]=="capture"?"8":null)||w!=(a[0]=="apply"?"4":null))return 9;
    if(Environment.GetEnvironmentVariable("WIMLIB_IO_ADAPTIVE")=="1"){
      if(a[0]=="capture" && (Array.IndexOf(a,"--adaptive-workers")<0 ||
         Environment.GetEnvironmentVariable("WIMLIB_CAPTURE_MIB")!="128" ||
         Environment.GetEnvironmentVariable("WIMLIB_READY_CAPTURE")!="1" ||
         Environment.GetEnvironmentVariable("WIMLIB_ASYNC_CAPTURE")!="1" ||
         Environment.GetEnvironmentVariable("WIMLIB_GPU_SLOTS")!="5"))return 12;
      if(a[0]=="apply" && (Environment.GetEnvironmentVariable("WIMLIB_WIM_READERS")!="8" ||
         Environment.GetEnvironmentVariable("WIMLIB_PIPE_APPLY")!="1" ||
         Environment.GetEnvironmentVariable("WIMLIB_RANGE_KIB")!="1024" ||
         Environment.GetEnvironmentVariable("WIMLIB_GPU_APPLY")!="1" ||
         Environment.GetEnvironmentVariable("WIMLIB_FILE_GROUPS")!=null))return 13;
    }else if(a[0]=="capture" && Path.GetFileName(a[2])=="install.wim")return 14;
    switch(a[0]){
    case "info":
      string ix=Path.GetFileName(a[1])=="input"?"2":"1";
      File.WriteAllText(a[2].Substring("--extract-xml=".Length),"<WIM><IMAGE INDEX='"+ix+"'><NAME>Internal SKU</NAME><DISPLAYNAME>Test edition</DISPLAYNAME><FLAGS>ServerStandard</FLAGS></IMAGE></WIM>");
      break;
    case "apply":
      Directory.CreateDirectory(Path.Combine(a[3],"Windows","System32","config"));
      File.WriteAllText(Path.Combine(a[3],"Windows","System32","config","SYSTEM"),"fixture");break;
    case "capture":
      if(a[3]!="Internal SKU"||Array.IndexOf(a,"--image-property=DISPLAYNAME=Test edition")<0||Array.IndexOf(a,"--image-property=FLAGS=ServerStandard")<0||Array.IndexOf(a,"--gpu")<0)return 2;
      File.WriteAllText(a[2],"test");
      Console.Error.WriteLine("v7 worker=1 eligible=33 gpu=33 cpu=0 failed=0 v7 completed chunks=33");break;
    case "verify":return File.ReadAllText(a[1])=="test"?0:4;
    default:return 3;
    }
    return 0;
  }
}
"@
function Write-Step($Message){Write-Host $Message}
function Start-BuildStep($Message){Write-Host $Message}
$label='Test'
$job=@{Name='Test edition';Source='input';SourceIndex=2;Service=$false;Mode='ApplyCapture';Exe=$program;Capture=@{Readers=8;ApplyWorkers=4;Device='Auto';Engine='GPU'}}
$wimPath="$runRoot\result.wim"
Set-Content "$runRoot\grant.json" '{"Engine":"GPU","Threads":4}'
. "$PSScriptRoot\..\iso\EditionMetrics.ps1"
$editionClock=[Diagnostics.Stopwatch]::StartNew()
. "$PSScriptRoot\..\iso\Run-Recapture.ps1"
if(!(Test-Path "$runRoot\capture.done") -or (Get-Content $wimPath) -ne 'test'){throw 'Recapture failed'}
if(Test-EditionLabel 'Other edition' $properties){throw 'Accepted wrong edition'}
'Applied directory capture fixture passed.'
$testRoot="$runRoot\Scripts"
[void](New-Item -ItemType Directory -Path $testRoot)
foreach($name in 'EditionMetrics','EditionPolicy','EditionScheduler','CaptureQueue','AppliedEdition','Run-Recapture'){
    Copy-Item -LiteralPath "$PSScriptRoot\..\iso\$name.ps1" -Destination $testRoot
}
foreach($name in 'Test-EditionRoundTrip','EditionWorker'){
    $code=(Get-Content "$PSScriptRoot\..\iso\$name.ps1" -Raw).Replace('#Requires -RunAsAdministrator','').Replace('Import-Module Dism','function Get-WindowsImage($Index) { if($Index){@{ImageName="detail";ImageSize=1}}else{[pscustomobject]@{ImageName="Test edition"; ImageIndex=2}} }').Replace('$bytes 2GB','1 0')
    Set-Content "$testRoot\$name.ps1" $code
}
Add-Content "$testRoot\EditionPolicy.ps1" 'function Get-EditionSample { @{CPU=20;RAM=40;Disk=3;GPU=5} }'
Set-Content "$runRoot\input" 'test'
& "$testRoot\Test-EditionRoundTrip.ps1" -MetadataOnly -SourceWim "$runRoot\input" -Exe $program -WorkRoot "$runRoot\RoundTrip"
& "$testRoot\Test-EditionRoundTrip.ps1" -SourceWim "$runRoot\input" -Exe $program -CaptureEngine GPU -CaptureReaders 8 -ApplyWorkers 4 -Adaptive -PipelineApply -GpuApply -ReadyCapture -AsyncCapture -RangeKiB 1024 -CaptureBufferMiB 128 -GpuLanes 5 -DiscardOutputWim -WorkRoot "$runRoot\RoundTrip"
'Parent/worker grant and verification passed.'
