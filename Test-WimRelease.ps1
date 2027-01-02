#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Exe="$PSScriptRoot\wimlib-1.14.5-gpu-v8.5-windows-x86_64-bin\wimlib-imagex.exe",
    [string]$WorkRoot=$env:TEMP,
    [switch]$TestQueues,
    [switch]$RequireGpu
)
$ErrorActionPreference='Stop'
$Exe=(Get-Item -LiteralPath $Exe).FullName
if($TestQueues -and !$PSBoundParameters.ContainsKey('WorkRoot')){$WorkRoot="$env:SystemDrive\WimTest\Release"}
[void](New-Item -ItemType Directory -Force -Path $WorkRoot)
$root=(New-Item -ItemType Directory -Path (Join-Path $WorkRoot ('Wim85-'+[guid]::NewGuid().ToString('N')))).FullName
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
        if($k -like 'WIMLIB_GPU*' -or $k -in 'WIMLIB_READY_CAPTURE','WIMLIB_FIXED_READERS','WIMLIB_ASYNC_CAPTURE','WIMLIB_PIPE_APPLY','WIMLIB_RANGE_KIB','WIMLIB_IO_ADAPTIVE','WIMLIB_WIM_READERS','WIMLIB_CAPTURE_MIB','WIMLIB_FILE_GROUPS','WIMLIB_CAPTURE_READERS','WIMLIB_APPLY_WORKERS'){$start.EnvironmentVariables.Remove($k)}
    }
    if($TestQueues){$start.EnvironmentVariables['WIMLIB_IO_ADAPTIVE']='1'}
    if($Name -eq 'cpu-direct'){$start.EnvironmentVariables['WIMLIB_RANGE_KIB']='1024';$start.EnvironmentVariables['WIMLIB_WIM_READERS']='4'}
    if($TestQueues -and $Name -like '*-capture'){$start.EnvironmentVariables['WIMLIB_CAPTURE_READERS']='8'
        $start.EnvironmentVariables['WIMLIB_READY_CAPTURE']='1'
        $start.EnvironmentVariables['WIMLIB_ASYNC_CAPTURE']='1'
    }
    if($TestQueues -and $Name -like '*-apply'){
        $start.EnvironmentVariables['WIMLIB_WIM_READERS']='4'
        $start.EnvironmentVariables['WIMLIB_APPLY_WORKERS']='4'
        $start.EnvironmentVariables['WIMLIB_PIPE_APPLY']='1'
        if($Name -eq 'hardware-apply'){
            $start.EnvironmentVariables['WIMLIB_GPU_APPLY']='1'
            $start.EnvironmentVariables['WIMLIB_GPU_RESIDENT']='1'
        }
        $start.EnvironmentVariables['WIMLIB_GPU_PARALLEL_DECODE']='1'
        $start.EnvironmentVariables['WIMLIB_GPU_DECODERS']='4'
        $start.EnvironmentVariables['WIMLIB_GPU_DECODE_BATCH']='64'
    }
    if($Name -notlike 'hardware-*'){$start.EnvironmentVariables['WIMLIB_GPU_DISABLE_OPENCL']='1'}
    $proc=[Diagnostics.Process]::Start($start)
    try {
        $out=$proc.StandardOutput.ReadToEndAsync()
        $err=$proc.StandardError.ReadToEndAsync()
        if(!$proc.WaitForExit(120000)){$proc.Kill();throw "$Name timed out"}
        $text=$err.Result.Replace([string][char]0,'')
        [IO.File]::WriteAllText("$root\$Name.err",$text)
        [IO.File]::WriteAllText("$root\$Name.out",$out.Result)
        if($proc.ExitCode -lt 0 -or ($proc.ExitCode -ne 0) -ne $ExpectFailure.IsPresent){
            throw "$Name unexpected exit $($proc.ExitCode). See $root\$Name.err"
        }
        if($Name -like 'cpu-*' -and $text -match 'OpenCL disabled|completed chunks=[1-9]'){throw "$Name attempted OpenCL"}
        if($Name -in 'fallback-capture','fallback-verify','unsupported-check' -and $text -notmatch 'OpenCL disabled'){throw "$Name did not exercise the disabled runtime"}
        if($Name -eq 'hardware-check' -and $text -notmatch 'streams=[1-9]\d* verified=[1-9]\d* crosscheck=1 failed=0'){throw 'No confirmed GPU coverage'}
        if($Name -eq 'hardware-capture' -and $text -notmatch 'completed chunks=[1-9]'){throw 'No confirmed GPU compression'}
        if($TestQueues -and $Name -like '*-capture' -and $text -notmatch '\[capture83\] files=[1-9]\d* .*skipped=[1-9]\d* .*peak=[2-9]'){
            throw "Missing queued capture or duplicate skip in $root\$Name.err"
        }
        if($TestQueues -and $Name -like '*-apply' -and ($text -notmatch '\[input84\] readers=\d+ queued=[1-9]' -or $text -notmatch 'asyncWrites=[1-9]' -or $text -notmatch 'phase=2 queued=[1-9]')){
            throw "Missing apply work in $root\$Name.err"
        }
        if($TestQueues -and $Name -like '*-capture' -and $text -notmatch '\[capture85\] ready=1 async=[1-9]'){throw "Async capture inactive. See $root\$Name.err"}
        if($TestQueues -and $Name -like '*-apply' -and $text -notmatch '\[pipe85\] scheduled=[1-9]\d* finished=[1-9]'){throw "Pipeline inactive. $($text -split '[\r\n]+' -match '^\[pipe85\]') See $root\$Name.err"}
        if($TestQueues -and $Name -eq 'hardware-apply' -and $text -notmatch '\[decode85\] gpuChunks=[1-9]'){throw "GPU decode unconfirmed. See $root\$Name.err"}
        if($Name -eq 'cpu-direct' -and $text -notmatch '\[input84\] readers=\d+ queued=[1-9]'){throw 'Direct reader inactive'}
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
if($TestQueues){
    # Exercise the DOS alias path on volumes with short-name creation enabled.
    [IO.File]::WriteAllText("$root\source\pipeline long filename.txt",'unique pipeline fixture')
    Copy-Item "$root\source\1.bin" "$root\source\duplicate.bin"
    [void](New-Item -ItemType Directory -Path "$root\source\nested\empty")
    [void](New-Item -ItemType HardLink -Path "$root\source\nested\link.bin" -Target "$root\source\0.bin")
    Set-Content -LiteralPath "$root\source\nested\link.bin" -Stream probe -Value 'ADS83' -Encoding ASCII -NoNewline
    [IO.File]::WriteAllBytes("$root\source\empty.bin",[byte[]]@())
    $big=New-Object byte[] (4MB+17)
    $rng.NextBytes($big)
    # Make some full chunks compressible so the LZX decoder actually runs.
    for($offset=0;$offset -lt 4MB;$offset+=32768){[Array]::Clear($big,$offset,8192)}
    foreach($len in 32767,32768,32769,65541){
        $edge=New-Object byte[] $len
        for($i=0;$i -lt $len;$i+=17){$edge[$i]=232}
        $edge[$len-1]=232
        [IO.File]::WriteAllBytes("$root\source\edge-$len.bin",$edge)
    }
    [IO.File]::WriteAllBytes("$root\source\nested\large.bin",$big)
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
    if($TestQueues){
        $dest="$root\out-$mode"
        $originalTime=(Get-Item -LiteralPath "$root\source\10.bin").LastWriteTimeUtc
        if((Get-Item -LiteralPath "$dest\10.bin").LastWriteTimeUtc -ne $originalTime){throw "$mode timestamp mismatch"}
        if(!(Test-Path "$dest\nested\empty" -PathType Container)){throw "Missing empty directory"}
        if((Get-Content -LiteralPath "$dest\nested\link.bin" -Stream probe -Raw) -cne 'ADS83'){throw "Missing stream"}
        foreach($leaf in 'link.bin','large.bin'){
            if((Get-FileHash "$root\source\nested\$leaf").Hash -ne (Get-FileHash "$dest\nested\$leaf").Hash){throw "$mode mismatch $leaf"}
        }
        Set-Content -LiteralPath "$dest\nested\link.bin" -Stream linktest -Value 'linked' -Encoding ASCII -NoNewline
        if((Get-Content -LiteralPath "$dest\0.bin" -Stream linktest -Raw) -cne 'linked'){throw "Hard link lost"}
    }
    foreach($file in Get-ChildItem -LiteralPath $source.FullName -File){
        if((Get-FileHash -LiteralPath $file.FullName).Hash -ne (Get-FileHash -LiteralPath "$root\out-$mode\$($file.Name)").Hash){throw "$mode mismatch $file"}
    }
}
if($TestQueues){
    Invoke-ReleaseCase cpu-direct @('export',('"\\?\'+$root+'\cpu.wim"'),'1','direct.wim','--recompress','--compress=LZX:50','--chunk-size=32768','--cpu-only','--threads=4')
    Invoke-ReleaseCase cpu-direct-verify @('verify','direct.wim','--cpu-only')
}
Invoke-ReleaseCase unsupported-check @('verify','cpu.wim','--gpu-crosscheck') -ExpectFailure
Invoke-ReleaseCase conflicting-flags @('verify','cpu.wim','--cpu-only','--gpu') -ExpectFailure
if($RequireGpu){Invoke-ReleaseCase hardware-check @('verify','hardware.wim','--gpu-crosscheck')}
Copy-Item -LiteralPath "$root\cpu.wim" -Destination "$root\truncated.wim"
$f=[IO.File]::OpenWrite("$root\truncated.wim")
try{$f.SetLength(128)}finally{$f.Dispose()}
Invoke-ReleaseCase truncated @('verify','truncated.wim','--gpu') -ExpectFailure
Write-Host "All checks passed. Retained test files in $root"
