#Requires -Version 5.1
[CmdletBinding()]
param([switch]$Install,[switch]$Uninstall)
$script:WimCategory='wimlib GPU'
$script:WimCounters=[ordered]@{
    phase='Current phase'
    cpu='CPU percent'
    gpu='GPU percent'
    ram='RAM percent'
    vram='VRAM pressure percent'
    privateMiB='Process private MiB'
    processCpu='Process CPU percent'
    read='Disk read MiB per second'
    write='Disk write MiB per second'
    workers='Worker target'
    allocated='CPU workers allocated'
    active='CPU workers active'
    workerUse='CPU worker utilization percent'
    parserBusy='Parser busy percent'
    workerIdle='CPU worker idle percent'
    parserIdle='Parser idle percent'
    lanes='Dispatch lanes'
    batch='GPU batch chunks'
    decode='Decoder threads'
    cpuQueue='CPU queue depth'
    gpuQueue='GPU dispatch queue depth'
    chunks='CPU chunks completed'
    assisted='GPU assisted chunks'
    cpuOnly='CPU only chunks'
    fallback='CPU fallback chunks'
    fallbackPct='GPU fallback percent'
    chunksSec='CPU chunks per second'
    compress='CPU compression MiB per second'
    decompress='CPU decompression MiB per second'
    verify='Verification MiB per second'
    upload='Upload MiB per second'
    download='Download MiB per second'
    feedIdle='Dispatch idle percent'
    outputWait='Ordered wait percent'
    waitGpu='CPU waiting for GPU percent'
    held='GPU lanes waiting for CPU percent'
    MiBps='Completed MiB per second'
}
if($Install -and $Uninstall){throw 'Select one operation.'}
if($Install -or $Uninstall){
    $description='wimlib GPU live metrics schema 1'
    $exists=[Diagnostics.PerformanceCounterCategory]::Exists($script:WimCategory)
    if($exists){
        $cat=[Diagnostics.PerformanceCounterCategory]::new($script:WimCategory)
        if($cat.CategoryHelp -ne $description){throw 'Category ownership mismatch.'}
        if($Uninstall){[Diagnostics.PerformanceCounterCategory]::Delete($script:WimCategory)}
    }elseif($Install){
        $list=[Diagnostics.CounterCreationDataCollection]::new()
        foreach($name in $script:WimCounters.Values){
            [void]$list.Add([Diagnostics.CounterCreationData]::new($name,$name,[Diagnostics.PerformanceCounterType]::NumberOfItems64))
        }
        [void][Diagnostics.PerformanceCounterCategory]::Create($script:WimCategory,$description,[Diagnostics.PerformanceCounterCategoryType]::MultiInstance,$list)
    }
    return
}
function Initialize-WimPublisher {
    [Diagnostics.PerformanceCounter]::CloseSharedResources()
    if(![Diagnostics.PerformanceCounterCategory]::Exists($script:WimCategory)){
        throw 'Run .\WimPerfMon.ps1 -Install once from elevated Windows PowerShell or omit -PublishCounters.'
    }
    if('WimSession74' -as [type]){return}
    Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using System.Threading.Tasks;
public sealed class WimSession74 : IDisposable {
    readonly PerformanceCounter[] counters;
    readonly string[] keys;
    readonly object gate=new object();
    bool closed;
    public volatile int Samples;
    public volatile string Error;
    public WimSession74(string category,string instance,string[] fields,string[] names) {
        keys=fields;
        counters=new PerformanceCounter[keys.Length];
        try {
            for(int i=0;i<keys.Length;i++){
                counters[i]=new PerformanceCounter(category,names[i],instance,false);
                counters[i].RawValue=0;
            }
        } catch { Dispose(); throw; }
    }
    public void Begin(int phase){
        lock(gate){
            Samples=0;
            try {foreach(var c in counters)c.RawValue=0; counters[0].RawValue=phase;}
            catch(Exception e){Error=e.Message;}
        }
    }
    public async Task<string> Read(StreamReader reader){
        var log=new StringBuilder();
        string line;
        while((line=await reader.ReadLineAsync().ConfigureAwait(false))!=null){
            log.AppendLine(line);
            if(Error!=null)continue;
            string text=line.Replace("\0","");
            int start=text.IndexOf("[live] ms=",StringComparison.Ordinal);
            if(start<0)continue;
            lock(gate){
                if(closed)continue;
                try {
                    bool sampled=false;
                    foreach(string pair in text.Substring(start).Split(' ')){
                        int pos=pair.IndexOf('=');
                        if(pos<1)continue;
                        int i=Array.IndexOf(keys,pair.Substring(0,pos));
                        double value;
                        if(i<0 || !double.TryParse(pair.Substring(pos+1),NumberStyles.Float,CultureInfo.InvariantCulture,out value))continue;
                        counters[i].RawValue=(long)Math.Round(value);
                        if(keys[i]=="cpu")sampled=true;
                    }
                    if(sampled)Samples++;
                } catch(Exception e){Error=e.Message;log.AppendLine("[publish-error] "+Error);}
            }
        }
        return log.ToString();
    }
    public void Dispose(){
        lock(gate){
            if(closed)return;
            closed=true;
            if(counters.Length>0 && counters[0]!=null){
                try{counters[0].RemoveInstance();}catch(Exception e){Error=e.Message;}
            }
            foreach(var c in counters)if(c!=null)c.Dispose();
        }
    }
}
'@
}
function New-WimPublisher([string]$Instance){
    Initialize-WimPublisher
    $session=[WimSession74]::new($script:WimCategory,$Instance,[string[]]@($script:WimCounters.Keys),[string[]]@($script:WimCounters.Values))
    try{
        $path="\$script:WimCategory($Instance)\Worker target"
        Write-Host "PerfMon $path"
        for($attempt=1;$attempt -le 5;$attempt++){
            try{
                $sample=(Get-Counter -Counter $path -ErrorAction Stop).CounterSamples[0]
                if($sample.Status -in 0,1 -and $sample.CookedValue -eq 0){
                    Write-Host 'PDH confirmed the instance. Open Add Counters now.'
                    return $session
                }
                $reason="PDH status $($sample.Status)"
            }catch{$reason=$_.Exception.Message}
            Start-Sleep -Milliseconds 500
        }
        throw "PerfMon preflight failed. $reason"
    }catch{$session.Dispose();throw}
}
