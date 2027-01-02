# Dot-sourced inside a private Windows PowerShell worker.
function Invoke-ImageTool([string]$Name,[string[]]$Options){
    $p=New-Object Diagnostics.Process
    $si=$p.StartInfo
    $si.FileName=$job.Exe
    $si.UseShellExecute=$false
    $si.CreateNoWindow=$true
    $si.WorkingDirectory=$runRoot
    $si.RedirectStandardOutput=$true
    $si.RedirectStandardError=$true
    $si.Arguments=($Options|ForEach-Object {
        if($_ -match '["\r\n]' -or $_.EndsWith('\')){throw "Unsupported image argument $_"}
        '"'+$_+'"'
    }) -join ' '
    foreach($k in @($si.EnvironmentVariables.Keys)){
        if($k -like 'WIMLIB_GPU*' -or $k -in 'WIMLIB_RANGE_KIB','WIMLIB_PIPE_APPLY','WIMLIB_READY_CAPTURE','WIMLIB_ASYNC_CAPTURE','WIMLIB_FIXED_READERS','WIMLIB_CAPTURE_MIB','WIMLIB_WIM_READERS','WIMLIB_FILE_GROUPS','WIMLIB_IO_ADAPTIVE','WIMLIB_APPLY_WORKERS','WIMLIB_CAPTURE_READERS'){$si.EnvironmentVariables.Remove($k)}
    }
    $si.EnvironmentVariables['WIMLIB_GPU_METRICS']='1'
    $si.EnvironmentVariables['WIMLIB_GPU_DEVICE']=$cfg.Device
    if($Name -eq 'Capture' -and $cfg.Readers){
        $si.EnvironmentVariables['WIMLIB_CAPTURE_READERS']="$($cfg.Readers)"
    }
    if($Name -eq 'Apply' -and $cfg.ApplyWorkers){
        $si.EnvironmentVariables['WIMLIB_APPLY_WORKERS']="$($cfg.ApplyWorkers)"
        $si.EnvironmentVariables['WIMLIB_GPU_PARALLEL_DECODE']='1'
        $si.EnvironmentVariables['WIMLIB_GPU_DECODERS']="$([Math]::Min(16,[int]$cfg.ApplyWorkers))"
        $si.EnvironmentVariables['WIMLIB_GPU_DECODE_BATCH']='64'
    }
    $publisher=$null
    try {
        if($cfg.PSObject.Properties['AdaptiveIO'] -or ($cfg -is [hashtable] -and $cfg.ContainsKey('AdaptiveIO'))){
            $vars=$si.EnvironmentVariables
            if($cfg -is [hashtable] -and $cfg.ContainsKey('IO85')){
                $t=$cfg.IO85
                if($Name -in 'Apply','Direct'){$vars['WIMLIB_RANGE_KIB']="$($t.Range)"}
                if($Name -eq 'Apply'){
                    if($t.ApplyTune){$vars['WIMLIB_IO_ADAPTIVE']='1'}
                    if($t.Pipe){$vars['WIMLIB_PIPE_APPLY']='1'}
                    if($t.Groups){$vars['WIMLIB_FILE_GROUPS']='1'}
                    if($t.Gpu){
                        $vars['WIMLIB_GPU_APPLY']='1'
                        $vars['WIMLIB_GPU_RESIDENT']='1'
                        $vars['WIMLIB_GPU_VERIFY_BALANCED']='1'
                        $vars['WIMLIB_GPU_MAX_GPU']='85'
                    }
                }
                if($Name -eq 'Capture'){
                    if($t.ReaderTune){$vars['WIMLIB_IO_ADAPTIVE']='1'}
                    if($t.Ready){$vars['WIMLIB_READY_CAPTURE']='1'}
                    if($t.Async){$vars['WIMLIB_ASYNC_CAPTURE']='1'}
                    if($t.Fixed){$vars['WIMLIB_FIXED_READERS']='1'}
                }
            }elseif($cfg.AdaptiveIO){$vars['WIMLIB_IO_ADAPTIVE']='1'}
            if($Name -in 'Capture','Direct'){
                if($Name -eq 'Capture'){$si.EnvironmentVariables['WIMLIB_CAPTURE_MIB']="$($cfg.BufferMiB)"}
                $si.EnvironmentVariables['WIMLIB_GPU_SLOTS']="$($cfg.Lanes)"
            }
            if($Name -in 'Apply','Direct'){$si.EnvironmentVariables['WIMLIB_WIM_READERS']="$($cfg.WimReaders)"}
            if($cfg.Publish -and $Name -in 'Capture','Apply','Direct'){
                . "$PSScriptRoot\..\WimPerfMon.ps1"
                $publisher=New-WimPublisher "wim-$PID-$Name"
                $phase=if($Name -eq 'Apply'){6}elseif($Options -contains '--gpu'){4}else{3}
                $publisher.Begin($phase)
                $si.EnvironmentVariables['WIMLIB_GPU_LIVE']='1'
            }
        }
        if(!$p.Start()){throw "Could not start $Name"}
        $stdout=$p.StandardOutput.ReadToEndAsync()
        if($publisher){$stderr=$publisher.Read($p.StandardError)}else{$stderr=$p.StandardError.ReadToEndAsync()}
        $p.WaitForExit()
        $diag=$stderr.Result.Replace([string][char]0,'')
        [IO.File]::WriteAllText("$indexLog\$Name.err",$diag)
        [IO.File]::WriteAllText("$indexLog\$Name.out",$stdout.Result)
        if($p.ExitCode){throw "$Name failed ($($p.ExitCode)). See $indexLog\$Name.err"}
        return $diag
    }finally{
        if($publisher){if($publisher.Error){Write-Warning $publisher.Error};$publisher.Dispose()}
        $p.Dispose()
    }
}
function Get-SetupProperties($File,$Id,$Tag){
    $xmlPath="$indexLog\$Tag.xml"
    $null=Invoke-ImageTool $Tag @('info',$File,"--extract-xml=$xmlPath")
    $doc=New-Object Xml.XmlDocument
    $doc.XmlResolver=$null
    $doc.Load($xmlPath)
    $nodes=$doc.SelectNodes("/WIM/IMAGE[@INDEX='$([int]$Id)']")
    if($nodes.Count -ne 1){throw "Expected one WIM metadata record for index $Id, found $($nodes.Count)"}
    $node=$nodes.Item(0)
    $values=@{}
    foreach($name in 'NAME','DESCRIPTION','FLAGS','DISPLAYNAME','DISPLAYDESCRIPTION','WINDOWS/EDITIONID','WINDOWS/ARCH','WINDOWS/INSTALLATIONTYPE','WINDOWS/LANGUAGES/DEFAULT'){
        $child=$node.SelectSingleNode($name)
        if($child -and $child.InnerText){$values[$name]=$child.InnerText}
    }
    $values
}
function Test-EditionLabel([string]$Label,$Fields){
    if([string]::IsNullOrWhiteSpace($Label)){return $false}
    foreach($key in 'NAME','DISPLAYNAME'){
        if($Fields[$key] -and $Label.Trim().Normalize() -eq $Fields[$key].Trim().Normalize()){return $true}
    }
    return $false
}
function Assert-SourceEdition($Request,$Fields){
    $id=[int]$Request.SourceIndex
    $info="Index $id | DISM [$($Request.Name)] | NAME [$($Fields['NAME'])] | DISPLAYNAME [$($Fields['DISPLAYNAME'])] | EDITIONID [$($Fields['WINDOWS/EDITIONID'])] | INSTALLATIONTYPE [$($Fields['WINDOWS/INSTALLATIONTYPE'])]"
    Write-Step $info
    if([string]::IsNullOrWhiteSpace($Fields['NAME'])){throw "Missing original NAME. $info"}
    if(!(Test-EditionLabel $Request.Name $Fields)){throw "Source edition mismatch. $info"}
}
function Open-EditionVolume([string]$File,[switch]$Initialize,[switch]$ReadOnly){
    if($Initialize){
        if(Test-Path -LiteralPath $File){throw "Refusing existing disk $File"}
        $null=New-VHD -Path $File -Dynamic -SizeBytes ([long]$cfg.SizeGB*1GB)
    }
    $beforeDisk=Get-VHD -Path $File
    if($beforeDisk.Attached){throw "Already attached $File"}
    $attached=Mount-VHD -Path $File -NoDriveLetter -ReadOnly:$ReadOnly -PassThru
    $diskState.File=$File
    $identity=Get-VHD -Path $File
    if(!$identity.Attached -or $null -eq $identity.DiskNumber -or $identity.DiskNumber -ne $attached.DiskNumber -or $identity.Path -ne $File){throw 'Cannot establish private VHD identity'}
    $disk=Get-Disk -Number $identity.DiskNumber
    if($disk.IsSystem -or $disk.IsBoot -or $disk.BusType -notin 'File Backed Virtual','15'){throw 'Unexpected backing device'}
    if($Initialize){
        if($disk.PartitionStyle -ne 'RAW' -or $ReadOnly){throw 'Expected new raw disk'}
        $disk|Initialize-Disk -PartitionStyle GPT
        $part=New-Partition -DiskNumber $disk.Number -UseMaximumSize
        $null=Format-Volume -Partition $part -FileSystem NTFS -NewFileSystemLabel WimJob -Confirm:$false
    }else{
        $parts=@(Get-Partition -DiskNumber $disk.Number|Where-Object {$_.GptType -eq '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'})
        if($parts.Count -ne 1){throw 'Expected one data partition'}
        $part=$parts[0]
    }
    $part|Add-PartitionAccessPath -AssignDriveLetter
    $vol=Get-Partition -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber|Get-Volume
    if(!$vol.DriveLetter -or $vol.FileSystemLabel -ne 'WimJob' -or $vol.FileSystem -ne 'NTFS'){throw 'Expected the private NTFS volume'}
    "$($vol.DriveLetter):\Applied"
}
function Close-EditionVolume {
    if($diskState.File){
        Dismount-VHD -Path $diskState.File -ErrorAction Stop
        $diskState.File=$null
    }
}
function Expand-EditionTree($Tree){
    Start-BuildStep "$label - applying source to NTFS"
    [void](New-Item -ItemType Directory -Path $Tree)
    $null=Invoke-ImageTool Apply @('apply',$job.Source,"$($job.SourceIndex)",$Tree,'--strict-acls')
    Write-EditionTiming 'Apply'
}
function Get-PristineParent {
    $base=Join-Path $cfg.CachePath "base-v1-$($cfg.SourceHash)-$($job.SourceIndex)-$($cfg.SizeGB).vhdx"
    if($cfg.ApplyWorkers){$base=Join-Path $cfg.CachePath "base-v83-$($cfg.ApplyWorkers)-$($cfg.SourceHash)-$($job.SourceIndex)-$($cfg.SizeGB).vhdx"}
    if($cfg -is [hashtable] -and $cfg.ContainsKey('AdaptiveIO')){$base=Join-Path $cfg.CachePath "base-v84-$($cfg.ApplyWorkers)-$($cfg.WimReaders)-$($cfg.AdaptiveIO)-$($cfg.SourceHash)-$($job.SourceIndex)-$($cfg.SizeGB).vhdx"}
    if($cfg -is [hashtable] -and $cfg.ContainsKey('IO85')){
        $t=$cfg.IO85
        $base=Join-Path $cfg.CachePath "base-v85-$($cfg.ApplyWorkers)-$($cfg.WimReaders)-$($t.Range)-$($t.Pipe)-$($t.Gpu)-$($t.Groups)-$($t.ApplyTune)-$($cfg.SourceHash)-$($job.SourceIndex)-$($cfg.SizeGB).vhdx"
    }
    $lock=[IO.File]::Open("$base.lock",'OpenOrCreate','ReadWrite','None')
    try {
        if(!(Test-Path -LiteralPath $base)){
            $temp="$base.$([guid]::NewGuid()).vhdx"
            try{
                $tree=Open-EditionVolume $temp -Initialize
                Expand-EditionTree $tree
            }finally{Close-EditionVolume}
            $hash=(Get-FileHash -LiteralPath $temp).Hash
            Move-Item -LiteralPath $temp -Destination $base
            Set-Content -LiteralPath "$base.sha256" -Value $hash -Encoding ASCII
        }elseif((Get-Content -LiteralPath "$base.sha256" -First 1) -ne (Get-FileHash -LiteralPath $base).Hash){
            throw 'Pristine parent digest mismatch. Leave existing chains intact and use another cache directory.'
        }
        Write-EditionTiming 'BaseCache'
        return $base
    }finally{$lock.Dispose()}
}
function Request-EditionCapture {
    Start-BuildStep "$label - waiting for capture grant"
    Set-Content -LiteralPath "$runRoot\capture.ready" -Value $PID
    $waitingForGrant=[Diagnostics.Stopwatch]::StartNew()
    while(!(Test-Path -LiteralPath "$runRoot\grant.json")){
        if((Test-Path -LiteralPath $cfg.Cancel) -or !(Get-Process -Id $cfg.Parent -ErrorAction SilentlyContinue) -or $waitingForGrant.Elapsed.TotalMinutes -gt 30){throw 'Capture grant cancelled or timed out.'}
        Start-Sleep -Milliseconds 500
    }
    Write-EditionTiming 'QueueWait'
    Get-Content -LiteralPath "$runRoot\grant.json" -Raw|ConvertFrom-Json
}
function Invoke-EditionCapture($Tree){
    $grant=Request-EditionCapture
    $engine=$grant.Engine
    Start-BuildStep "$label - capturing $engine"
    $flag=if($engine -eq 'GPU'){'--gpu'}else{'--cpu-only'}
    $args82=@('capture',$Tree,$wimPath,$properties['NAME'],'--strict-acls','--compress=LZX:50','--chunk-size=32768',"--threads=$($grant.Threads)",'--include-integrity',$flag)
    foreach($k in 'DESCRIPTION','FLAGS','DISPLAYNAME','DISPLAYDESCRIPTION'){
        if($properties.ContainsKey($k)){$args82+="--image-property=$k=$($properties[$k])"}
    }
    $timer=[Diagnostics.Stopwatch]::StartNew()
    if($cfg -is [hashtable] -and $(if($cfg.ContainsKey('IO85')){$cfg.IO85.CompressTune}else{$cfg['AdaptiveIO']})){$args82+='--adaptive-workers'}
    $diag=Invoke-ImageTool Capture $args82
    $seconds=$timer.Elapsed.TotalSeconds
    Write-EditionTiming "Capture $engine"
    $actual=$engine
    $gpuChunks=0L
    $cpuChunks=0L
    $reported=0L
    foreach($match in [regex]::Matches($diag,'completed chunks=(\d+)')){$gpuChunks+=[long]$match.Groups[1].Value}
    foreach($match in [regex]::Matches($diag,'eligible=(\d+) gpu=(\d+) cpu=(\d+)')){
        $reported+=[long]$match.Groups[2].Value
        $cpuChunks+=[long]$match.Groups[3].Value
    }
    if($engine -eq 'GPU' -and (!$gpuChunks -or $gpuChunks -ne $reported -or $cpuChunks -or $diag -match 'CPU fallback| failed=1')){
        if($cfg.Engine -eq 'GPU'){throw 'Strict GPU capture was not confirmed. See Capture.err'}
        $actual='FallbackOrUnconfirmed'
        Write-Warning 'Full GPU coverage unconfirmed. Review Capture.err.'
    }
    $stats=[pscustomobject]@{Engine=$actual;GpuChunks=$gpuChunks;CpuFallbackChunks=$cpuChunks;Requested=$engine;Threads=$grant.Threads;Seconds=$seconds;Bytes=(Get-Item -LiteralPath $wimPath).Length}
    $stats|Export-Csv "$indexLog\Capture.csv" -NoTypeInformation
    $stats|ConvertTo-Json|Set-Content -LiteralPath "$runRoot\capture.tmp"
    Move-Item -LiteralPath "$runRoot\capture.tmp" -Destination "$runRoot\capture.done"
    $after=Get-SetupProperties $wimPath 1 Captured
    foreach($k in $properties.Keys){if($after[$k] -cne $properties[$k]){throw "Recapture metadata mismatch $k"}}
    Write-EditionTiming 'Metadata'
}
