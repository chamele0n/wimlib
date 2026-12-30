#Requires -Version 5.1
[CmdletBinding()]
param([ValidateRange(5,600)][int]$Seconds=60)
$ErrorActionPreference='Stop'
. "$PSScriptRoot\WimPerfMon.ps1"
$name="probe-$PID"
$id='WimProbe-'+[guid]::NewGuid().ToString('N')
$pipe=$client=$writer=$reader=$task=$counter=$session=$null
try{
    $session=New-WimPublisher $name
    $pipe=[IO.Pipes.NamedPipeServerStream]::new($id,[IO.Pipes.PipeDirection]::In,1,[IO.Pipes.PipeTransmissionMode]::Byte,[IO.Pipes.PipeOptions]::Asynchronous)
    $client=[IO.Pipes.NamedPipeClientStream]::new('.',$id,[IO.Pipes.PipeDirection]::Out)
    $wait=$pipe.WaitForConnectionAsync()
    $client.Connect(3000)
    [void]$wait.GetAwaiter().GetResult()
    $writer=[IO.StreamWriter]::new($client)
    $writer.AutoFlush=$true
    $reader=[IO.StreamReader]::new($pipe)
    $session.Begin(3)
    $task=$session.Read($reader)
    $counter=[Diagnostics.PerformanceCounter]::new($script:WimCategory,'Worker target',$name,$true)
    for($i=1;$i -le $Seconds;$i++){
        $workers=4+($i%17)
        $writer.WriteLine("[live] ms=$i cpu=70 gpu=15 ram=40 vram=6 workers=$workers allocated=20 active=4 chunks=$i MiBps=300 compress=300 resultDepth=2 resultUsed=3 jobsSec=512 duty=60 gpuDecodeMs=50 residentQueue=1")
        Start-Sleep -Seconds 1
        if($session.Error){throw $session.Error}
        if($counter.RawValue -ne $workers){throw "Expected $workers, read $($counter.RawValue)"}
        if($i -eq 1 -or $i%10 -eq 0){
            $s=(Get-Counter "\$script:WimCategory($name)\Worker target").CounterSamples[0]
            if($s.Status -notin 0,1 -or $s.CookedValue -ne $workers){throw 'PDH mismatch'}
            $d=(Get-Counter "\$script:PipelineCategory($name)\Result depth per lane").CounterSamples[0]
            if($d.Status -notin 0,1 -or $d.CookedValue -ne 2){throw 'Pipeline counter mismatch'}
            $v=(Get-Counter "\$script:VerifyCategory($name)\GPU verification duty target percent").CounterSamples[0]
            if($v.Status -notin 0,1 -or $v.CookedValue -ne 60){throw 'Verification counter mismatch'}
            Write-Host "Sample $i / $Seconds  .NET and PDH matched $workers"
        }
    }
    $writer.Dispose()
    [void]$task.GetAwaiter().GetResult()
    if($session.Samples -ne $Seconds){throw 'Missing samples'}
    Write-Host "Passed $Seconds synthetic updates."
}finally{
    if($writer){$writer.Dispose()}
    if($client){$client.Dispose()}
    if($reader){$reader.Dispose()}
    if($pipe){$pipe.Dispose()}
    if($counter){$counter.Dispose()}
    if($session){$session.Dispose()}
}
