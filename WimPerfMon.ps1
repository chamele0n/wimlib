#Requires -Version 5.1
# Registration is a separate administrator operation.
[CmdletBinding()]
param([switch]$Install,[switch]$Uninstall)
$script:WimCategory='wimlib GPU 7.3'
$script:WimCounters=[ordered]@{
    MiBps='Completed MiB per second'
    workers='Worker target'
    batch='GPU batch chunks'
    lanes='Dispatch lanes'
    decode='Decoder threads'
    cpu='CPU percent'
    gpu='GPU percent'
    ram='RAM percent'
    vram='VRAM pressure percent'
    parserIdle='Parser idle percent'
    feedIdle='Dispatch idle percent'
    outputWait='Ordered wait percent'
}
if($Install -and $Uninstall){throw 'Select one operation.'}
if($Install -or $Uninstall){
    $exists=[Diagnostics.PerformanceCounterCategory]::Exists($script:WimCategory)
    $description='Live adaptive wimlib GPU 7.3 export metrics'
    if($Uninstall){
        if($exists){
            $cat=[Diagnostics.PerformanceCounterCategory]::new($script:WimCategory)
            if($cat.CategoryHelp -ne $description){throw 'Category ownership mismatch.'}
            [Diagnostics.PerformanceCounterCategory]::Delete($script:WimCategory)
        }
    }elseif(!$exists){
        $list=[Diagnostics.CounterCreationDataCollection]::new()
        foreach($name in $script:WimCounters.Values){
            [void]$list.Add([Diagnostics.CounterCreationData]::new($name,$name,[Diagnostics.PerformanceCounterType]::NumberOfItems64))
        }
        [void][Diagnostics.PerformanceCounterCategory]::Create($script:WimCategory,$description,[Diagnostics.PerformanceCounterCategoryType]::MultiInstance,$list)
    }
    return
}
function Initialize-WimPublisher {
    if(![Diagnostics.PerformanceCounterCategory]::Exists($script:WimCategory)){
        throw 'Run .\WimPerfMon.ps1 -Install once from elevated Windows PowerShell or omit -PublishCounters.'
    }
    if('WimCounters73' -as [type]){return}
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Diagnostics;
using System.Globalization;
using System.Text;
using System.Threading.Tasks;
public static class WimCounters73 {
    public static async Task<string> Read(StreamReader reader,string category,string instance,string[] keys,string[] names) {
        var log=new StringBuilder();
        var counters=new PerformanceCounter[keys.Length];
        bool enabled=true;
        try {
            string line;
            while((line=await reader.ReadLineAsync().ConfigureAwait(false))!=null) {
                log.AppendLine(line);
                if(!enabled || !line.StartsWith("[adaptive] tick=")) continue;
                try {
                    foreach(var pair in line.Split(' ')){
                        int pos=pair.IndexOf('=');
                        if(pos<1) continue;
                        int i=Array.IndexOf(keys,pair.Substring(0,pos));
                        double val;
                        if(i<0 || !double.TryParse(pair.Substring(pos+1),NumberStyles.Float,CultureInfo.InvariantCulture,out val)) continue;
                        if(counters[i]==null) counters[i]=new PerformanceCounter(category,names[i],instance,false);
                        counters[i].RawValue=(long)Math.Round(val);
                    }
                } catch(Exception ex) {
                    enabled=false;
                    log.AppendLine("[publish-error] "+ex.Message);
                }
            }
        } finally {
            bool removed=false;
            foreach(var counter in counters) if(counter!=null){
                try { if(!removed){counter.RemoveInstance();removed=true;} }
                catch(Exception ex){ log.AppendLine("[publish-error] "+ex.Message); }
                finally { counter.Dispose(); }
            }
        }
        return log.ToString();
    }
}
'@
}
