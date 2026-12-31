#Requires -Version 5.1
# Run in an x64 Visual Studio Developer PowerShell with CUDA toolkit installed.
[CmdletBinding()]
param([ValidatePattern('^[0-9]{2,3}$')][string]$Architecture='120',[switch]$GenerateOnly)
$ErrorActionPreference='Stop'
$source=Get-Content -Raw -LiteralPath "$PSScriptRoot\src\lzx_gpu.c"
$start=$source.IndexOf('static const char kernel_src[] =')
$stop=$source.IndexOf('static int flag(',$start)
$lines=[regex]::Matches($source.Substring($start,$stop-$start),'(?m)^"([^"]*)\\n";?\r?$')
if($lines.Count -lt 100){throw 'Could not extract GPU kernels'}
$body=($lines | ForEach-Object {$_.Groups[1].Value}) -join [Environment]::NewLine
$body=$body.Replace('volatile __local uint *','uint *').Replace('__local ','__shared__ ').Replace('__global ','').Replace('__kernel void','__global__ void')
$body=$body.Replace('get_group_id(0)','blockIdx.x').Replace('get_global_id(0)','(blockIdx.x*blockDim.x+threadIdx.x)').Replace('get_local_size(0)','blockDim.x').Replace('get_local_id(0)','threadIdx.x').Replace('get_global_size(0)','(gridDim.x*blockDim.x)')
$body=$body.Replace('barrier(CLK_LOCAL_MEM_FENCE)','__syncthreads()').Replace('atomic_xchg','atomicExch').Replace('atomic_add','atomicAdd').Replace('atomic_inc((uint *)&hits)','atomicAdd(&hits,1u)').Replace('clz(','__clz(')
if($body -match 'atomic_|__local|__kernel|get_(group|local|global)|CLK_LOCAL'){throw 'Unsupported kernel construct'}
$dir=Join-Path $PSScriptRoot 'cuda-build'
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$body | Set-Content "$dir\lzx_kernels.cuh" -Encoding Ascii
if($GenerateOnly){return}
$bin=Join-Path $PSScriptRoot 'wimlib-1.14.5-gpu-v8.0-rc1-windows-x86_64-bin'
if(!(Test-Path "$bin\wimlib-imagex.exe")){throw 'Run Build-Windows.ps1 first.'}
$null=Get-Command nvcc.exe,cl.exe -ErrorAction Stop
Push-Location $dir
try{
    & nvcc.exe --shared --cudart static -std=c++17 -O3 "-arch=sm_$Architecture" -I . "$PSScriptRoot\src\lzx_cuda.cu" -o "$dir\wim-gpu-v8.0-rc1.dll"
    if($LASTEXITCODE){throw "nvcc failed with code $LASTEXITCODE"}
    Copy-Item -LiteralPath "$dir\wim-gpu-v8.0-rc1.dll" -Destination $bin -Force
} finally {Pop-Location}
