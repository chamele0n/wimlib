#Requires -Version 5.1
#Requires -RunAsAdministrator
# Experimental timing only. Use trusted installation media on a disposable
# test host. Retains extracted files and WIM for inspection. Never builds an ISO.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceWim,
    [Parameter(Mandatory)][ValidateRange(1,65535)][int]$Index,
    [Parameter(Mandatory)][string]$WorkRoot,
    [string[]]$PackagePath=@(),
    [string]$Exe="$PSScriptRoot\..\wimlib-1.14.5-gpu-v8.0-rc1-windows-x86_64-bin\wimlib-imagex.exe",
    [ValidateRange(1,64)][int]$Threads=12,
    [string]$Device='Auto',
    [ValidateSet('OpenCL','CUDA')][string]$Backend='OpenCL'
)
$ErrorActionPreference='Stop'
Import-Module Dism
$src=Get-Item -LiteralPath $SourceWim
$program=Get-Item -LiteralPath $Exe
$base=Get-Item -LiteralPath $WorkRoot
if($src.Extension -ne '.wim' -or !$base.PSIsContainer -or $base.FullName -notmatch '^[a-z]:\\'){throw 'Use a WIM and an existing local NTFS work folder.'}
$image=Get-WindowsImage -ImagePath $src.FullName -Index $Index
$packages=@(foreach($path in $PackagePath){
    $item=Get-Item -LiteralPath $path
    if($item.PSIsContainer -or $item.Extension -notin '.msu','.cab'){throw "Invalid package $path"}
    $item
})
$drive=[IO.DriveInfo]::new([IO.Path]::GetPathRoot($base.FullName))
$estimate=[long]$image.ImageSize+$src.Length+10GB
foreach($p in $packages){$estimate+=3*$p.Length}
if($drive.DriveFormat -ne 'NTFS' -or $drive.AvailableFreeSpace -lt $estimate){throw "Need NTFS and approximately $estimate free bytes."}
$root=(New-Item -ItemType Directory -Path (Join-Path $base.FullName ('Recapture-'+[guid]::NewGuid()))).FullName
$tree=(New-Item -ItemType Directory -Path "$root\Applied").FullName
$out="$root\TestOnly.wim"
Write-Host "Retaining all files in $root"
function Invoke-RecaptureStep([string]$Name,[string[]]$Options){
    Write-Host "Running $Name"
    $p=[Diagnostics.Process]::new()
    $si=$p.StartInfo
    $si.FileName=$program.FullName
    $si.WorkingDirectory=$root
    $si.UseShellExecute=$false
    $si.RedirectStandardOutput=$si.RedirectStandardError=$true
    $si.Arguments=($Options | ForEach-Object {
        if($_.Contains('"')){throw 'Unsupported quote in argument'}
        '"'+$_+'"'
    }) -join ' '
    $envs=$si.EnvironmentVariables
    foreach($key in @($envs.Keys)){if($key -like 'WIMLIB_GPU*'){$envs.Remove($key)}}
    if($Name -eq 'capture'){
        $envs['WIMLIB_GPU']='1'
        $envs['WIMLIB_GPU_BACKEND']=$Backend
        $envs['WIMLIB_GPU_DEVICE']=$Device
        $envs['WIMLIB_GPU_QUALITY']='Short'
        $envs['WIMLIB_GPU_LAYOUT']='Compact'
        $envs['WIMLIB_GPU_METRICS']='1'
    }
    $started=$false
    try{
        $started=$p.Start()
        $stdout=$p.StandardOutput.ReadToEndAsync()
        $stderr=$p.StandardError.ReadToEndAsync()
        while(!$p.WaitForExit(200)){[void]$p.Id}
        [IO.File]::WriteAllText("$root\$Name.out",$stdout.Result)
        $diag=$stderr.Result.Replace([string][char]0,'')
        [IO.File]::WriteAllText("$root\$Name.err",$diag)
        if($p.ExitCode){throw "$Name failed. See $root\$Name.err"}
        if($Name -eq 'capture' -and ($diag -notmatch 'v7 completed chunks=[1-9]' -or $diag -match 'CPU fallback| cpu=[1-9]| failed=1')){
            Write-Warning 'Full GPU execution unconfirmed. Review capture.err.'
        }
        ($p.ExitTime-$p.StartTime).TotalSeconds
    } finally {
        if($started -and !$p.HasExited){$p.Kill();$p.WaitForExit()}
        $p.Dispose()
    }
}
$sourceVerify=Invoke-RecaptureStep source @('verify',$src.FullName)
$apply=Invoke-RecaptureStep apply @('apply',$src.FullName,"$Index",$tree,'--strict-acls')
$timer=[Diagnostics.Stopwatch]::StartNew()
foreach($package in $packages){
    Add-WindowsPackage -Path $tree -PackagePath $package.FullName -NoRestart -ErrorAction Stop | Out-Host
}
$timer.Stop()
Get-WindowsPackage -Path $tree | Export-Csv "$root\Packages.csv" -NoTypeInformation
$capture=Invoke-RecaptureStep capture @('capture',$tree,$out,$image.ImageName,'--strict-acls','--compress=LZX:50','--chunk-size=32768',"--threads=$Threads",'--include-integrity')
$verify=Invoke-RecaptureStep verify @('verify',$out)
$after=Get-WindowsImage -ImagePath $out -Index 1
@($image,$after) | Select-Object ImageName,EditionId,InstallationType,Architecture,Version,Languages | Export-Clixml "$root\Metadata.xml"
foreach($key in 'ImageName','EditionId','InstallationType','Architecture'){
    if($image.$key -ne $after.$key){throw "Metadata mismatch for $key. See Metadata.xml"}
}
$row=[pscustomobject]@{SourceIndex=$Index;SourceVerifySec=$sourceVerify;ApplySec=$apply;ServicingSec=$timer.Elapsed.TotalSeconds
    CaptureSec=$capture;VerifySec=$verify;Bytes=(Get-Item -LiteralPath $out).Length;Output=$out}
$row | Export-Csv "$root\Timings.csv" -NoTypeInformation
$row
