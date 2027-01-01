function Write-EditionTiming([string]$Operation){
    $seconds=[math]::Round($editionClock.Elapsed.TotalSeconds,3)
    [pscustomobject]@{EndUTC=[datetime]::UtcNow.ToString('o');Operation=$Operation;Seconds=$seconds} |
        Export-Csv -LiteralPath "$indexLog\Timings.csv" -Append -NoTypeInformation -Encoding UTF8
    Write-Verbose "$Operation took $seconds seconds."
    $editionClock.Restart()
}
function Save-EditionReport {
    $all=@(foreach($dir in Get-ChildItem -LiteralPath $logRoot -Directory -Filter 'Index-*'){
        if(Test-Path -LiteralPath "$($dir.FullName)\Timings.csv"){
            Import-Csv -LiteralPath "$($dir.FullName)\Timings.csv" | Select-Object @{n='Index';e={$dir.Name}},Operation,Seconds,EndUTC
        }
    })
    if($all.Count){$all|Export-Csv "$logRoot\EditionTimings.csv" -NoTypeInformation -Encoding UTF8}
    [pscustomobject]@{Run=$runId;Success=$succeeded;ThroughCleanupSec=[math]::Round($elapsed.Elapsed.TotalSeconds,3);Mode=$ServicingMode;Parallel=[bool]$ParallelServicing;Adaptive=($ParallelServicing -and $AdaptiveScheduling);Integrity=$IntegrityPolicy;Output=$output} |
        Export-Csv "$logRoot\Summary.csv" -NoTypeInformation -Encoding UTF8
    if($NoTelemetryZip){return}
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $target="$workParent\Telemetry-$runId.zip"
    $archive=[IO.Compression.ZipFile]::Open($target,'Create')
    try {
        $items=@(Get-ChildItem -LiteralPath $logRoot -File -Recurse)
        if(Test-Path -LiteralPath "$runRoot\BootOrder.txt"){$items+=Get-Item -LiteralPath "$runRoot\BootOrder.txt"}
        foreach($attempt in Get-ChildItem -Path "$runRoot\Jobs\Index-*\Attempt-*" -Directory -ErrorAction SilentlyContinue){
            $items+=@(Get-ChildItem -LiteralPath $attempt.FullName -File|Where-Object Extension -in '.log','.txt','.json','.xml','.csv','.err','.out')
            $items+=@(Get-ChildItem -LiteralPath "$($attempt.FullName)\Logs" -File -ErrorAction SilentlyContinue)
        }
        foreach($file in $items){
            $name=$file.FullName.Substring($runRoot.Length+1).Replace('\','/')
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,$file.FullName,$name,'Fastest')
        }
    }finally{$archive.Dispose()}
    Write-Host "Telemetry archive $target"
}
