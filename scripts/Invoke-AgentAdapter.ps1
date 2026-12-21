[CmdletBinding()]
param(
    [Parameter(Mandatory)]$Driver,
    [Parameter(Mandatory)][ValidateSet('probe','role','wiki','review','health')][string]$Kind,
    [string]$Model,[string]$Role,[string]$Prompt,[string]$WorkingDirectory,
    [string]$LogPath,[string]$GuardArtifactPath,[string]$FinalResponsePath,
    [string]$Session,[string[]]$Directories=@(),[object[]]$Servers=@(),[switch]$ReadOnly,
    [string[]]$Capabilities=@(),[string]$OutputSchema,
    [int]$MaxRunMinutes=120,[int]$MaxIdenticalFailures=3,[int]$PollMilliseconds=500,
    [scriptblock]$HeartbeatAction,[int]$HeartbeatIntervalSeconds=30,
    [int]$MaxTransportFailures=3,[int]$TransportNoProgressSeconds=300
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$node=(Get-Command node.exe -CommandType Application -ErrorAction Stop|Select-Object -First 1).Source
$path=[string]$Driver.command
if($path -notmatch '^[a-z]:\\.+\.cjs$' -or $Driver.sha256 -cnotmatch '^[a-f0-9]{64}$' -or
   (Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint -or
   (Get-FileHash -LiteralPath $path).Hash -ne $Driver.sha256){throw 'Review the registered local adapter and its SHA-256.'}
$id=[guid]::NewGuid().ToString('N')
$needs=@($Capabilities)
if($Kind -ne 'probe'){
    if(-not $Model -or $Model -eq 'choose-at-setup' -or -not $Prompt -or -not $Role -or -not $WorkingDirectory -or -not $LogPath -or -not $GuardArtifactPath){throw 'Incomplete adapter request.'}
    $needs+=@($Kind,$(if($ReadOnly){'read-only'}else{'workspace-write'}))
    if($Kind -eq 'review'){$needs+='no-tools'}
    if($Kind -eq 'wiki'){$needs+='snapshot-only'}
    if($Session){$needs+='task-mcp'}
    if($Servers.Count){$needs+='server-allowlist'}
    if($Kind -ne 'role' -and ($Session -or $Servers.Count)){throw 'Only managed tasks may use an interactive tool session.'}
}
$probe=$Kind -eq 'probe'
if($probe){
    $WorkingDirectory=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) "agent-check-$id")).FullName
    $LogPath=Join-Path $WorkingDirectory 'check.jsonl'
    $GuardArtifactPath=Join-Path $WorkingDirectory 'guard.json'
    $MaxRunMinutes=1
}
try{
    $request=[ordered]@{
        protocol=1;id=$id;kind=$Kind;role=$Role;model=$Model;prompt=$Prompt;workingDirectory=$WorkingDirectory
        readOnly=[bool]$ReadOnly;directories=@($Directories);servers=@($Servers);session=$Session
        required=@($needs|Sort-Object -Unique);outputSchema=$OutputSchema;timeoutMinutes=$MaxRunMinutes
        driver=@{file=$path;sha256=$Driver.sha256}
    }
    $options=@{
        Provider='adapter';FilePath=$node;Arguments=@((Join-Path $PSScriptRoot 'Run-AgentAdapter.cjs'))
        Prompt=($request|ConvertTo-Json -Depth 35 -Compress);WorkingDirectory=$WorkingDirectory;LogPath=$LogPath
        GuardArtifactPath=$GuardArtifactPath;MaxRunMinutes=$MaxRunMinutes;MaxIdenticalFailures=$MaxIdenticalFailures
        PollMilliseconds=$PollMilliseconds;HeartbeatIntervalSeconds=$HeartbeatIntervalSeconds
        MaxTransportFailures=$MaxTransportFailures;TransportNoProgressSeconds=$TransportNoProgressSeconds
    }
    if($HeartbeatAction){$options.HeartbeatAction=$HeartbeatAction}
    $result=& (Join-Path $PSScriptRoot 'Invoke-GuardedCodex.ps1') @options
    if($result.guardTriggered -or $result.exitCode -ne 0){throw 'Agent adapter failed. Check its capabilities and execution guard.'}
    $line=Get-Content -LiteralPath $LogPath -Encoding UTF8 -Tail 1
    $event=$line|ConvertFrom-Json
    if($event.type -cne 'ecosystem.completed' -or $event.id -cne $id -or [string]::IsNullOrWhiteSpace($event.text)){throw 'Adapter returned no matching completion.'}
    if($probe){return ($event.text|ConvertFrom-Json)}
    if($FinalResponsePath){
        if($Kind -eq 'health'){
            if(-not $OutputSchema -or -not (Test-Json -Json $event.text -SchemaFile $OutputSchema)){throw 'Invalid health result.'}
        }
        if((Test-Path -LiteralPath $FinalResponsePath) -and ((Get-Item -LiteralPath $FinalResponsePath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Invalid output path.'}
        [IO.File]::WriteAllText($FinalResponsePath,[string]$event.text,[Text.UTF8Encoding]::new($false))
    }
    $result
}finally{
    if($probe){
        $test=Get-Item -LiteralPath $WorkingDirectory -Force
        if($test.Name -ne "agent-check-$id" -or $test.Parent.FullName -ne [IO.Path]::GetTempPath().TrimEnd('\','/') -or ($test.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Unexpected adapter test directory.'}
        Remove-Item -LiteralPath $test.FullName -Force -Recurse
    }
}
