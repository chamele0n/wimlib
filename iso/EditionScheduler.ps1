# Loaded only in parallel patch mode. The invoking build owns the mounted ISO.
. "$PSScriptRoot\EditionPolicy.ps1"

function Get-EditionKey([string]$Text){
    $alg=[Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($alg.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text))).Replace('-','') }
    finally {$alg.Dispose()}
}
function Read-EditionResult($Folder,$Request,[switch]$Recheck){
    $r=Get-Content -LiteralPath "$Folder\complete.json" -Raw | ConvertFrom-Json
    if($r.Key -ne $Request.Key -or $r.Index -ne $Request.SourceIndex -or $r.Name -ne $Request.Name){throw "Edition checkpoint does not match $Folder"}
    if($Recheck -and $r.Digest -ne (Get-FileHash -LiteralPath "$Folder\install.wim").Hash){throw "Damaged checkpoint $Folder"}
    if($r.Trust -and $r.Trust -ne (Get-FileHash -LiteralPath "$Folder\boot.stl").Hash){throw "Invalid boot.stl in $Folder"}
    if($Request.Service){
        $csv="$Folder\Logs\Packages-After.csv"
        if($r.Inventory -ne (Get-FileHash -LiteralPath $csv).Hash){throw "Missing or changed inventory in $Folder"}
        $inv=@(Import-Csv -LiteralPath $csv)
        if(!$inv.Count){throw "Empty offline inventory in $Folder"}
        if($Request.Revision){
            $ok=@($inv | Where-Object {$_.PackageName -match ("^Package_for_RollupFix~.*~\d+\."+$Request.Revision+"\.") -and ($_.PackageState -replace '\s','') -in 'Installed','InstallPending'})
            if(!$ok.Count){throw "Expected CU absent from $Folder"}
        }
    }
    [pscustomobject]@{Folder=$Folder;Result=$r}
}
function Start-EditionProcess($Request,$Folder){
    [void](New-Item -ItemType Directory -Path $Folder)
    $Request | Export-Clixml -LiteralPath "$Folder\request.xml"
    $args81=@('-NoLogo','-NoProfile','-NonInteractive','-File',('"'+$PSScriptRoot+'\EditionWorker.ps1"'),'-JobPath',('"'+$Folder+'"'))
    $child=Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -WindowStyle Hidden -WorkingDirectory $Folder -ArgumentList $args81 -PassThru -RedirectStandardOutput "$Folder\stdout.txt" -RedirectStandardError "$Folder\stderr.txt"
    # Keep the process handle open so Windows PowerShell retains ExitCode.
    [void]$child.Handle
    return $child
}
function Invoke-EditionQueue($Requests,$JobsRoot,$Limits,$CachePath,[long]$JobBytes,[long]$Reserve){
    $hasCapture=[bool]$Requests[0].PSObject.Properties['Capture']
    if($hasCapture){
        . "$PSScriptRoot\CaptureQueue.ps1"
        $state=@{Rates=@{};Since=[Diagnostics.Stopwatch]::StartNew()}
        $rateFile="$CachePath.captures.csv"
        if(!$NoProfileCache -and (Test-Path -LiteralPath $rateFile)){
            try{
                $rateInfo=Get-Item -LiteralPath $rateFile
                if($rateInfo.Length -lt 4KB -and $rateInfo.LastWriteTimeUtc -gt [datetime]::UtcNow.AddDays(-30)){
                    foreach($record in Import-Csv -LiteralPath $rateFile){
                        if($record.Engine -in 'CPU','GPU' -and [double]$record.Seconds -gt 0 -and [double]$record.Seconds -lt 86400){
                            $state.Rates[$record.Engine]=[double]$record.Seconds
                        }
                    }
                }
            }catch{Write-Warning "Ignoring capture history. $_"}
        }
    }
    $waiting=New-Object System.Collections.Queue
    $running=@{}
    $done=@{}
    $failures=@()
    $cap=[math]::Min($MaxConcurrentImages,$Requests.Count)
    $adaptive=[bool]$AdaptiveScheduling
    $history=if($adaptive -and !$NoProfileCache){Get-EditionHistory $CachePath}else{@{}}
    $baseline=$null
    $before=$null
    $latest=0
    $pendingPrediction=$null
    $window=@()
    $hot=@{CPU=0;RAM=0;GPU=0;Disk=0}
    $lastStart=[datetime]::MinValue
    $blockedSince=$null
    $lastReport=[datetime]::MinValue
    $previousDecision=''
    $spaceHeld=$false
    if($adaptive){
        Write-Verbose "[Scheduler] Observing $ObservationSeconds samples per window. Limits CPU $($Limits.CPU)%, RAM $($Limits.RAM)%, disk $($Limits.Disk)%, GPU $($Limits.GPU)%. Log $logRoot\Scheduler.csv"
    }
    foreach($req in $Requests){
        $id=$req.SourceIndex
        if($ResumeFrom){
            $old="$ResumeFrom\Jobs\Index-$id"
            if(Test-Path -LiteralPath $old){
                foreach($attempt in Get-ChildItem -LiteralPath $old -Directory | Sort-Object LastWriteTimeUtc -Descending){
                    if(!(Test-Path -LiteralPath "$($attempt.FullName)\complete.json")){continue}
                    $done[$id]=Read-EditionResult $attempt.FullName $req -Recheck
                    Write-Step "Reusing verified source index $id from $attempt"
                    break
                }
            }
        }
        if(!$done.ContainsKey($id)){$waiting.Enqueue($req)}
    }
    try {
        while($waiting.Count -or $running.Count){
            foreach($id in @($running.Keys)){
                $item=$running[$id]
                $proc=$item.Process
                if(!$proc.HasExited){
                    $stage=Get-EditionStatus $item.Path
                    if($stage -eq 'starting' -and $item.Status){$stage=$item.Status}
                    if($stage -ne $item.Status){
                        $item.Status=$stage
                        $lastReport=[datetime]::MinValue
                        Write-Verbose "[$(Get-Date -Format HH:mm:ss)] Index $id, attempt $($item.Request.Attempt) | $stage"
                    }
                    Write-Progress -Id (8000+$id) -ParentId 710 -Activity "Source index $id, attempt $($item.Request.Attempt)" -Status $stage
                    continue
                }
                $proc.WaitForExit()
                $exitCode=$proc.ExitCode
                $proc.Dispose()
                $running.Remove($id)
                Write-Progress -Id (8000+$id) -Activity "Source index $id" -Completed
                $window=@();$latest=0;$pendingPrediction=$null
                try {
                    if($exitCode -ne 0){
                        $reason=Get-Content -LiteralPath "$($item.Path)\error.txt" -First 1 -ErrorAction SilentlyContinue
                        throw "Worker exited $exitCode. $reason Review $($item.Path)\stderr.txt"
                    }
                    $done[$id]=Read-EditionResult $item.Path $item.Request
                    Write-Step "Source index $id complete. $($done.Count) of $($Requests.Count) ready."
                } catch {
                    $cap=1
                    Write-Warning "Source index $id failed. Remaining admissions are serial. $_"
                    if($item.Request.Attempt -le $EditionRetries){
                        $item.Request.Attempt++
                        $waiting.Enqueue($item.Request)
                    }else{$failures+=$id}
                }
            }
            if(!$waiting.Count -and !$running.Count){break}
            $allow=$waiting.Count -and $running.Count -lt $cap
            if($adaptive){
                $sample=Get-EditionSample
                if(!$sample){
                    Write-Warning 'Incomplete PerfMon readings. Falling back to one edition at a time.'
                    $cap=1;$adaptive=$false;$allow=$waiting.Count -and !$running.Count
                }else{
                    foreach($k in $Limits.Keys){
                        if($sample[$k] -ge $Limits[$k]){$hot[$k]++}else{$hot[$k]=0}
                    }
                    $window=@(@($window)+@($sample) | Select-Object -Last $ObservationSeconds)
                    $allow=$allow -and $window.Count -ge $ObservationSeconds -and ([datetime]::UtcNow-$lastStart).TotalSeconds -ge $ObservationSeconds
                    if($window.Count -ge $ObservationSeconds){
                        $avg=Get-EditionMean $window
                        if(!$running.Count){$baseline=$avg}
                        $phase=if($latest -and $running.ContainsKey($latest)){Get-EditionStage $running[$latest].Path}else{'steady'}
                        if($pendingPrediction){
                            $observed=[ordered]@{Index=$latest;UTC=[datetime]::UtcNow.ToString('o');ObservedStage=$phase}
                            foreach($k in $Limits.Keys){
                                $observed["Predicted$k"]=$pendingPrediction[$k]
                                $observed["Observed$k"]=$avg[$k]
                                $observed["Error$k"]=[math]::Round($avg[$k]-$pendingPrediction[$k],2)
                            }
                            [pscustomobject]$observed|Export-Csv "$logRoot\LaunchAccuracy.csv" -Append -NoTypeInformation -Encoding UTF8
                            $pendingPrediction=$null
                        }
                        $learned=@{}
                        foreach($k in $Limits.Keys){
                            $learned[$k]=0.0
                            # Compare like phases and the incoming export, not unrelated peak costs.
                            foreach($stage in @('exporting',$phase)){
                                if($history.ContainsKey($stage)){$learned[$k]=[math]::Max($learned[$k],[double]$history[$stage][$k])}
                            }
                            if($running.Count -and $latest){
                                $jump=[math]::Max(0.0,($avg[$k]-$before[$k]))
                                $learned[$k]=[math]::Max($learned[$k],$jump)
                                if(!$history.ContainsKey($phase)){$history[$phase]=@{}}
                                $history[$phase][$k]=[math]::Round(0.8*[double]$history[$phase][$k]+0.2*$jump,2)
                            }
                        }
                        $prediction=Get-EditionProjection $avg $baseline $learned $Limits $running.Count
                        foreach($k in $Limits.Keys){
                            if($hot[$k] -ge $HighSamples){
                                $prediction.Allow=$false
                                $prediction.Blocked+=" + sustained $k"
                            }
                        }
                        $allow=$allow -and $prediction.Allow
                        $decision=if(!$waiting.Count){'All jobs dispatched'}
                            elseif($running.Count -ge $cap){'Holding at worker limit'}
                            elseif(!$prediction.Allow){"Holding for $($prediction.Blocked.TrimStart(' ','+'))"}
                            elseif(!$allow){'Observing previous launch'}
                            else{'Resource check passed'}
                        $now=[datetime]::UtcNow
                        if($decision -ne $previousDecision -or ($now-$lastReport).TotalSeconds -ge 30){
                            $previousDecision=$decision
                            $lastReport=$now
                            $details="CPU $($avg.CPU)% | RAM $($avg.RAM)% | disk $($avg.Disk)% | GPU $($avg.GPU)%"
                            if($waiting.Count -and $running.Count -and $running.Count -lt $cap){
                                $details+=" | projected with another job CPU $($prediction.Next.CPU)%, RAM $($prediction.Next.RAM)%, disk $($prediction.Next.Disk)%, GPU $($prediction.Next.GPU)%"
                            }
                            Write-Verbose "[$(Get-Date -Format HH:mm:ss)] Scheduler | active $($running.Count)/$cap | waiting $($waiting.Count) | $details | $decision"
                        }
                        [pscustomobject]@{UTC=[datetime]::UtcNow.ToString('o');Active=$running.Count;Waiting=$waiting.Count;Stage=$phase;Decision=$decision;DemandAbove100=[bool](@($prediction.Next.Values|Where-Object {$_ -gt 100}).Count);CPU=$avg.CPU;RAM=$avg.RAM;Disk=$avg.Disk;GPU=$avg.GPU;NextCPU=$prediction.Next.CPU;NextRAM=$prediction.Next.RAM;NextDisk=$prediction.Next.Disk;NextGPU=$prediction.Next.GPU;Blocked=$prediction.Blocked;Admit=$allow} |
                            Export-Csv -LiteralPath "$logRoot\Scheduler.csv" -Append -NoTypeInformation -Encoding UTF8
                        if(!$running.Count -and !$allow){
                            if(!$blockedSince){$blockedSince=[datetime]::UtcNow}
                            if(([datetime]::UtcNow-$blockedSince).TotalMinutes -ge 5){throw "Host busy for five minutes. Check $logRoot\Scheduler.csv and resume."}
                        }else{$blockedSince=$null}
                    }
                }
            }
            if($hasCapture -and $running.Count){
                $loadNow=if($adaptive){$sample}else{Get-EditionSample}
                Update-CaptureQueue $running $state $loadNow
            }
            if($allow){
                $free=(Get-SpaceInfo $JobsRoot).Free
                if($free -lt ($JobBytes+$Reserve)){
                    if(!$spaceHeld){Write-Verbose ("[Scheduler] Holding for free space. Available {0:N1} GiB, required {1:N1} GiB." -f ($free/1GB),(($JobBytes+$Reserve)/1GB))}
                    $spaceHeld=$true
                    if(!$running.Count){throw "Insufficient free space for another edition. Resume after freeing space. $JobsRoot"}
                }else{
                    $req=$waiting.Dequeue()
                    $id=$req.SourceIndex
                    $path="$JobsRoot\Index-$id\Attempt-$($req.Attempt)"
                    Write-Step "Launching index $id, attempt $($req.Attempt), active $($running.Count+1)/$cap."
                    $spaceHeld=$false
                    $running[$id]=@{Request=$req;Path=$path;Status='';Lease=$null;Finished=$false;Process=(Start-EditionProcess $req $path)}
                    if($adaptive){$pendingPrediction=$prediction.Next;$before=$avg;$latest=$id;$lastStart=[datetime]::UtcNow;$window=@()}
                }
            }
            Start-Sleep -Seconds 1
        }
    }finally{
        if($hasCapture -and $running.Count){Set-Content -LiteralPath "$JobsRoot\cancel" -Value 'cancel' -ErrorAction SilentlyContinue}
        # Never detach the source, discard another worker's mount or stop
        # a commit while outstanding workers still own resources.
        foreach($item in $running.Values){$item.Process.WaitForExit();$item.Process.Dispose()}
    }
    if($failures.Count -and $Requests[0].PSObject.Properties['Standalone'] -and $Requests[0].Standalone){
        throw "Round trip failed for index $($failures -join ', '). See $JobsRoot for worker logs. Rerun the benchmark after correcting the error."
    }
    if($failures.Count){throw "Failed source indexes $($failures -join ', '). Completed jobs retained. Use -ResumeFrom '$runRoot'."}
    if($adaptive -and !$NoProfileCache){Save-EditionHistory $CachePath $history}
    if($hasCapture -and !$NoProfileCache -and $state.Rates.Count){
        try{
            $state.Rates.GetEnumerator()|ForEach-Object {[pscustomobject]@{Engine=$_.Key;Seconds=$_.Value}} |
                Export-Csv -LiteralPath $rateFile -NoTypeInformation
        }catch{Write-Warning "Capture history unavailable. $_"}
    }
    return $done
}
