#Requires -Version 5.1
# Read-only inventory. Never traverse expanded Windows images or mount points.
[CmdletBinding()]
param([string[]]$Root=@("$env:SystemDrive\WimTest","$env:SystemDrive\WimRoundTrip","$env:SystemDrive\WimMountTests","$env:SystemDrive\IsoAB",$env:TEMP))
foreach($base in $Root){
    if(!(Test-Path -LiteralPath $base -PathType Container)){continue}
    $start=Get-Item -LiteralPath $base
    if($start.Attributes -band [IO.FileAttributes]::ReparsePoint){continue}
    $todo=New-Object 'System.Collections.Generic.Stack[System.IO.DirectoryInfo]'
    $todo.Push($start)
    while($todo.Count){
        $parent=$todo.Pop()
        foreach($entry in Get-ChildItem -LiteralPath $parent.FullName -ErrorAction Continue){
            if($entry.Attributes -band [IO.FileAttributes]::ReparsePoint){continue}
            if($entry.PSIsContainer){
                if($parent.FullName -eq $env:TEMP -and $entry.Name -notmatch '^(WimGpuTest-|WimGpuCache-|WimReal-|WimRC1-|Wim8\d-)'){continue}
                if($entry.Name -notmatch '^(Mount|Tree|Applied|Windows|WinSxS|out-.+|apply-.+|Users|Program Files.*)$'){$todo.Push($entry)}
            }elseif($entry.Extension -in '.wim','.esd','.swm','.vhdx','.iso','.bin' -and $entry.Length -ge 16MB){
                [pscustomobject]@{GiB=[Math]::Round($entry.Length/1GB,3);Modified=$entry.LastWriteTime;Path=$entry.FullName}
            }
        }
    }
}
