#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Exe="$PSScriptRoot\wimlib-1.14.5-gpu-v8.0-rc1-windows-x86_64-bin\wimlib-imagex.exe",
    [string]$WorkRoot=$env:TEMP,
    [switch]$RequireGpu
)
$ErrorActionPreference='Stop'
$Exe=(Get-Item -LiteralPath $Exe).FullName
$root=(New-Item -ItemType Directory -Path (Join-Path $WorkRoot ('WimRC1-'+[guid]::NewGuid().ToString('N')))).FullName
Write-Host "Smoke test data and logs in $root"
function Invoke-ReleaseCase([string]$Name,[string[]]$Arguments,[switch]$ExpectFailure) {
    $start=New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName=$Exe
    $start.Arguments=$Arguments -join ' '
    $start.WorkingDirectory=$root
    $start.UseShellExecute=$false
    $start.RedirectStandardError=$true
    $start.RedirectStandardOutput=$true
    foreach($k in @($start.EnvironmentVariables.Keys)){
        if($k -like 'WIMLIB_GPU*'){$start.EnvironmentVariables.Remove($k)}
    }
    if($Name -notlike 'hardware-*'){$start.EnvironmentVariables['WIMLIB_GPU_DISABLE_OPENCL']='1'}
    $proc=[Diagnostics.Process]::Start($start)
    try {
        $out=$proc.StandardOutput.ReadToEndAsync()
        $err=$proc.StandardError.ReadToEndAsync()
        if(!$proc.WaitForExit(120000)){$proc.Kill();throw "$Name timed out"}
        $text=$err.Result
        [IO.File]::WriteAllText("$root\$Name.err",$text)
        [IO.File]::WriteAllText("$root\$Name.out",$out.Result)
        if($proc.ExitCode -lt 0 -or ($proc.ExitCode -ne 0) -ne $ExpectFailure.IsPresent){
            throw "$Name unexpected exit $($proc.ExitCode). See $root\$Name.err"
        }
        if($Name -like 'cpu-*' -and $text -match 'OpenCL disabled|completed chunks=[1-9]'){throw "$Name attempted OpenCL"}
        if($Name -in 'fallback-capture','fallback-verify','unsupported-check' -and $text -notmatch 'OpenCL disabled'){throw "$Name did not exercise the disabled runtime"}
        if($Name -eq 'hardware-check' -and $text -notmatch 'streams=[1-9]\d* verified=[1-9]\d* crosscheck=1 failed=0'){throw 'No confirmed GPU coverage'}
        if($Name -eq 'hardware-capture' -and $text -notmatch 'completed chunks=[1-9]'){throw 'No confirmed GPU compression'}
        Write-Host "Passed $Name"
    } finally {$proc.Dispose()}
}
$source=New-Item -ItemType Directory -Path "$root\source"
$rng=New-Object Random 800
for($i=0;$i -lt 128;$i++){
    $data=New-Object byte[] 65536
    $rng.NextBytes($data)
    for($j=1;$j -lt 8;$j++){[Array]::Copy($data,0,$data,($j*8192),8192)}
    [IO.File]::WriteAllBytes("$($source.FullName)\$i.bin",$data)
}
$cases=@('cpu','fallback')
if($RequireGpu){$cases+='hardware'}
foreach($mode in $cases){
    $flag=if($mode -eq 'cpu'){'--cpu-only'}else{'--gpu'}
    Invoke-ReleaseCase "$mode-capture" @('capture','source',"$mode.wim",'Sample','--compress=LZX:50','--chunk-size=32768','--threads=4',$flag,'--adaptive-workers')
    if($mode -eq 'hardware'){
        Invoke-ReleaseCase hardware-uncached @('verify','hardware.wim','--gpu','--no-gpu-cache')
    }
    Invoke-ReleaseCase "$mode-verify" @('verify',"$mode.wim",$flag)
    Invoke-ReleaseCase "$mode-apply" @('apply',"$mode.wim",'1',"out-$mode")
    foreach($file in Get-ChildItem -LiteralPath $source.FullName -File){
        if((Get-FileHash -LiteralPath $file.FullName).Hash -ne (Get-FileHash -LiteralPath "$root\out-$mode\$($file.Name)").Hash){throw "$mode mismatch $file"}
    }
}
Invoke-ReleaseCase unsupported-check @('verify','cpu.wim','--gpu-crosscheck') -ExpectFailure
Invoke-ReleaseCase conflicting-flags @('verify','cpu.wim','--cpu-only','--gpu') -ExpectFailure
if($RequireGpu){Invoke-ReleaseCase hardware-check @('verify','hardware.wim','--gpu-crosscheck')}
Copy-Item -LiteralPath "$root\cpu.wim" -Destination "$root\truncated.wim"
$f=[IO.File]::OpenWrite("$root\truncated.wim")
try{$f.SetLength(128)}finally{$f.Dispose()}
Invoke-ReleaseCase truncated @('verify','truncated.wim','--gpu') -ExpectFailure
Write-Host "All checks passed. Retained test files in $root"
