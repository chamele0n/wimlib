#Requires -Version 5.1
[CmdletBinding()]
param([string]$Instance,[ValidateSet('Overview','Pipeline','Throughput','Buffers','Adaptive','Filesystem','Verification')][string]$View='Overview')
$ErrorActionPreference='Stop'
. "$PSScriptRoot\WimPerfMon.ps1"
if([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA'){throw 'Run in Windows PowerShell with -STA.'}
$names=@([Diagnostics.PerformanceCounterCategory]::new($script:WimCategory).GetInstanceNames())
if(!$Instance -and $names.Count -eq 1){$Instance=$names[0]}
if(!$Instance -or $Instance -notin $names){throw "Specify -Instance during a published run. Available instances $names"}
Add-Type -AssemblyName System.Windows.Forms
if(!('WimChart74b' -as [type])){
    Add-Type -ReferencedAssemblies System.Windows.Forms,System.Drawing -TypeDefinition @'
using System.Windows.Forms;
using System.Runtime.InteropServices;
// ISysmon.h, ICounterItem. Keep native vtable order through get_ScaleFactor.
[ComImport, Guid("771A9520-EE28-11CE-941E-008029004347")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IWimCounterItem74b {
    double GetValue();
    void SetColor(uint color);
    uint GetColor();
    void SetWidth(int width);
    int GetWidth();
    void SetStyle(int style);
    int GetStyle();
    void SetScale(int exponent);
    int GetScale();
}
public class WimChart74b : AxHost {
    public WimChart74b():base("C4D2D8E0-D1DD-11CE-940F-008029004347") {}
    public object MonitorObject(){return GetOcx();}
    public static int ApplyScale(object item,int exponent){
        var counter=(IWimCounterItem74b)item;
        counter.SetScale(exponent);
        return counter.GetScale();
    }
}
'@
}
$form=[Windows.Forms.Form]::new()
try{
    $form.Text="wimlib GPU - $Instance - $View"
    $form.Width=1150
    $form.Height=780
    $chart=[WimChart74b]::new()
    $chart.Dock='Fill'
    $form.Controls.Add($chart)
    $form.Show()
    $monitor=$chart.MonitorObject()
    $keys=switch($View){
        'Filesystem' {$script:FsCounters.Keys}
        'Buffers' {'resultDepth','resultFree','resultUsed','bufferWaitMs','inFlight','batchesSec','latencyUs','jobsSec'}
        'Verification' {'gpu','ram','vram','duty','residentQueue','gpuDecodeMs','gpuHashMs','gpuTransferMs','concurrentCPU','verify'}
        'Adaptive' {'workers','externalCpu','controller','gainPct','decoderActive','decoderUse','verifyQueue'}
        'Pipeline' {'active','workers','workerUse','parserBusy','parserIdle','feedIdle','outputWait','waitGpu','held'}
        'Throughput' {'MiBps','decompress','verify','upload','download','read','write'}
        default {'phase','cpu','processCpu','gpu','ram','vram','workers','MiBps','verify'}
    }
    foreach($key in $keys){
        $path=if($script:FsCounters.Contains($key)){
            "\$script:FsCategory($Instance)\$($script:FsCounters[$key])"
        }elseif($script:VerifyCounters.Contains($key)){
            "\$script:VerifyCategory($Instance)\$($script:VerifyCounters[$key])"
        }elseif($script:PipelineCounters.Contains($key)){
            "\$script:PipelineCategory($Instance)\$($script:PipelineCounters[$key])"
        }else{"\$script:WimCategory($Instance)\$($script:WimCounters[$key])"}
        $item=$monitor.Counters.Add($path)
        $scale=if($key -in 'download','read','write','latencyUs','jobsSec','bufferWaitMs'){-2}elseif($key -in 'MiBps','decompress','verify','upload','gpuDecodeMs','gpuHashMs','gpuTransferMs','concurrentCPU'){-1}else{0}
        try{
            $actual=[WimChart74b]::ApplyScale($item,$scale)
            if($actual -ne $scale){Write-Warning "$path returned scale exponent $actual instead of $scale."}
        }catch{
            Write-Warning "Keeping the current scale for $path. $($_.Exception.GetBaseException().Message)"
        }
    }
    [Windows.Forms.Application]::Run($form)
}finally{$form.Dispose()}
