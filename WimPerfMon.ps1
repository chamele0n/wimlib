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
$script:PipelineCategory='wimlib GPU Pipeline'
$script:FsCategory='wimlib GPU Filesystem'
$script:FsCounters=[ordered]@{
    wimReaders='WIM reader slots'
    wimResources='WIM resources delivered'
    fsReaders='Capture reader target'
    bufferedKiB='Capture payload KiB'
    bufferMiB='Capture budget MiB'
    capacityStops='Capture budget stops'
    fsFiles='Capture files processed'
    applyJobs='Apply tasks queued'
    writeJobs='Async writes submitted'
}
$script:VerifyCategory='wimlib GPU Verification'
$script:VerifyCounters=[ordered]@{
    gpuDecodeMs='GPU decode ms per sample'
    gpuHashMs='GPU hash ms per sample'
    gpuTransferMs='GPU transfer ms per sample'
    concurrentCPU='Concurrent CPU MiB per second'
    residentQueue='GPU verification batches in flight'
    duty='GPU verification duty target percent'
}
$script:PipelineCounters=[ordered]@{
    resultDepth='Result depth per lane'
    resultFree='Free result slots'
    resultUsed='Occupied result slots'
    bufferWaitMs='Result wait ms per interval'
    inFlight='Batches in flight'
    batchesSec='Batches per second'
    latencyUs='Mean parser queue latency us'
    jobsSec='Parser jobs per second'
    decoderActive='Active decoders'
    decoderUse='Decoder utilization percent'
    verifyQueue='Verification queue chunks'
    externalCpu='External CPU percent'
    controller='Controller state'
    gainPct='Adaptive gain percent'
}
if($Install -and $Uninstall){throw 'Select one operation.'}
if($Install -or $Uninstall){
    foreach($category in $script:WimCategory,$script:PipelineCategory,$script:VerifyCategory,$script:FsCategory){
    $description="$category live metrics schema 1"
    $fields=if($category -eq $script:WimCategory){$script:WimCounters}elseif($category -eq $script:PipelineCategory){$script:PipelineCounters}elseif($category -eq $script:VerifyCategory){$script:VerifyCounters}else{$script:FsCounters}
    $exists=[Diagnostics.PerformanceCounterCategory]::Exists($category)
    if($exists){
        $cat=[Diagnostics.PerformanceCounterCategory]::new($category)
        if($cat.CategoryHelp -ne $description){throw 'Category ownership mismatch.'}
        if($Uninstall){[Diagnostics.PerformanceCounterCategory]::Delete($category)}
    }elseif($Install){
        $list=[Diagnostics.CounterCreationDataCollection]::new()
        foreach($name in $fields.Values){
            [void]$list.Add([Diagnostics.CounterCreationData]::new($name,$name,[Diagnostics.PerformanceCounterType]::NumberOfItems64))
        }
        [void][Diagnostics.PerformanceCounterCategory]::Create($category,$description,[Diagnostics.PerformanceCounterCategoryType]::MultiInstance,$list)
    }
    }
    return
}
function Initialize-WimPublisher {
    [Diagnostics.PerformanceCounter]::CloseSharedResources()
    if(![Diagnostics.PerformanceCounterCategory]::Exists($script:WimCategory)){
        throw 'Run .\WimPerfMon.ps1 -Install once from elevated Windows PowerShell or omit -PublishCounters.'
    }
    if(![Diagnostics.PerformanceCounterCategory]::Exists($script:PipelineCategory)){
        throw 'Run .\WimPerfMon.ps1 -Install once elevated to add wimlib GPU Pipeline.'
    }
    if(![Diagnostics.PerformanceCounterCategory]::Exists($script:VerifyCategory)){
        throw 'Run .\WimPerfMon.ps1 -Install once elevated to add wimlib GPU Verification.'
    }
    if('WimSession84' -as [type]){return}
    Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using System.Threading.Tasks;
public sealed class WimSession84 : IDisposable {
    readonly PerformanceCounter[] counters;
    readonly string[] keys;
    readonly int boundary,third,fourth;
    readonly object gate=new object();
    bool closed;
    public volatile int Samples;
    public volatile string Error;
    public WimSession84(string category,string pipeline,string verification,string filesystem,int split,int next,int last,string instance,string[] fields,string[] names) {
        boundary=split;third=next;fourth=last;
        keys=fields;
        counters=new PerformanceCounter[keys.Length];
        try {
            for(int i=0;i<keys.Length;i++){
                counters[i]=new PerformanceCounter(i<boundary?category:i<third?pipeline:i<fourth?verification:filesystem,names[i],instance,false);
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
            if(fourth<counters.Length && counters[fourth]!=null){
                try{counters[fourth].RemoveInstance();}catch(Exception e){Error=e.Message;}
            }
            if(counters[third]!=null){
                try{counters[third].RemoveInstance();}catch(Exception e){Error=e.Message;}
            }
            if(counters[boundary]!=null){
                try{counters[boundary].RemoveInstance();}catch(Exception e){Error=e.Message;}
            }
            foreach(var c in counters)if(c!=null)c.Dispose();
        }
    }
}
'@
}
function New-WimPublisher([string]$Instance){
    Initialize-WimPublisher
    $all=$script:WimCounters+$script:PipelineCounters+$script:VerifyCounters
    $last=$all.Count
    if([Diagnostics.PerformanceCounterCategory]::Exists($script:FsCategory)){$all=$all+$script:FsCounters}
    $session=[WimSession84]::new($script:WimCategory,$script:PipelineCategory,$script:VerifyCategory,$script:FsCategory,$script:WimCounters.Count,($script:WimCounters.Count+$script:PipelineCounters.Count),$last,$Instance,[string[]]@($all.Keys),[string[]]@($all.Values))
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
