#Requires -Version 7.4
[CmdletBinding()]
param([string]$OutputRoot=[IO.Path]::GetTempPath())
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$root=Split-Path -Parent $PSScriptRoot
$run=Join-Path $OutputRoot ('portable-'+[guid]::NewGuid().ToString('N').Substring(0,8))
[void][IO.Directory]::CreateDirectory($run)
$scriptDir=Join-Path $root 'scripts'
Import-Module (Join-Path $scriptDir 'AgentEcosystem.psm1') -Force
$create=Join-Path $scriptDir 'New-AgentProfile.ps1'
$check=Join-Path $scriptDir 'Test-RunnerConfiguration.ps1'
$invoke=Join-Path $scriptDir 'Invoke-AgentAdapter.ps1'
$example=Get-Content (Join-Path $root 'config/agents.json') -Raw|ConvertFrom-Json
$index=Get-Content (Join-Path $root 'docs/roles-and-skills.md') -Raw
foreach($role in $example.agents){
    $section=@($index -split '(?m)^## '|Where-Object {($_ -split '\r?\n')[0].Replace(' ','_') -eq $role.id})
    if($section.Count -ne 1){throw "Missing or duplicate role index entry for $($role.id)."}
    foreach($entry in @($role.promptPaths)+@($role.skillPaths)){
        $relative=$entry.Replace('${REPO_ROOT}/','')
        if(-not $section[0].Contains("(../$relative)") -or -not (Test-Path -LiteralPath (Join-Path $root $relative) -PathType Leaf)){
            throw "Missing role input or documentation link for $($role.id) / $relative"
        }
    }
}
if($example.providerRouting.defaultProvider -ne 'auto' -or $example.providerRouting.limitFallback.enabled -or
   @($example.agents|Where-Object provider -ne 'auto').Count -or $example.runtime.stateRoot -match 'codex'){throw 'Template has a provider binding.'}
$noSeedInput=Join-Path $run 'empty-import.local.json'
$example.knowledge.seedSources=@()
$example|ConvertTo-Json -Depth 100|Set-Content -LiteralPath $noSeedInput
$noSeedProfile=Join-Path $run 'no-seed.local.json'
$adapter=Join-Path $PSScriptRoot 'fixtures/prepare-only.cjs'
$null=& $create -Provider adapter -AdapterPath $adapter -AdapterSha256 (Get-FileHash -LiteralPath $adapter).Hash -Model synthetic -SourcePath $noSeedInput -Destination $noSeedProfile -Storage folders
$emptyConfig=Get-EcosystemConfig -ConfigPath $noSeedProfile
if(@($emptyConfig.knowledge.seedSources).Count){throw 'An empty knowledge library received unexpected imports.'}
$prepare=Join-Path $scriptDir 'Test-SetupProjects.ps1'
foreach($count in 1,3){
    $caseRoot=Join-Path $run "scope-$count"
    $null=New-Item -ItemType Directory -Path $caseRoot
    $scope=Get-Content $noSeedProfile -Raw|ConvertFrom-Json
    $scope.projects=@($scope.projects|Where-Object enabled|Select-Object -First $count)
    $scope.repositories=@($scope.repositories|Where-Object id -in $scope.projects.repositoryIds)
    $scope.pipeline.repositories=@($scope.pipeline.repositories|Where-Object repositoryId -in $scope.repositories.id)
    $casePath=Join-Path $caseRoot 'profile.json'
    $scope|ConvertTo-Json -Depth 100|Set-Content $casePath
    $hash=(Get-FileHash $casePath).Hash
    $tested=& $prepare -ConfigPath $casePath -OutputRoot $caseRoot
    if($tested.Temporary -or $tested.Projects.Count -ne $count -or (Compare-Object $scope.projects.id $tested.Projects.ProjectId) -or
       (Get-FileHash $casePath).Hash -ne $hash){throw 'Project count, identity or source profile changed during setup.'}
}
foreach($provider in 'claude','copilot','codex'){
    $destination=Join-Path $run "$provider.local.json"
    $null=& $create -Provider $provider -Destination $destination -Model synthetic -TierModels @{critical='large'}
    $profile=Get-EcosystemConfig -ConfigPath $destination
    if($profile.projects.Count -or $profile.repositories.Count -or $profile.taskSources.Count -or
       $profile.knowledge.seedSources.Count -or $profile.pipeline.enabled -or $profile.review.monitorEnabled -or
       $profile.knowledge.wiki.enabled -or $profile.health.automaticRecovery.enabled){throw 'An unbound installation imported sample data or enabled automation.'}
    $state=& $check -Config $profile
    if($state.Selected.Count -ne 1 -or $state.Selected[0] -ne $provider -or $profile.providerRouting.limitFallback.enabled -or
       $profile.providerRouting.providers.$provider.models.critical.model -ne 'large' -or @($profile.agents|Where-Object provider -ne $provider).Count){throw "Profile binding failed $provider"}
    if($provider -ne 'codex' -and ($profile.providerRouting.providers.PSObject.Properties['codex'] -or $profile.runtime.agentInstallRoot -match 'CODEX_HOME')){throw 'Wrong client was selected.'}
    $rejected=$false
    try{$null=& $create -Provider $provider -Destination $destination -Model overwrite}catch{$rejected=$true}
    if(-not $rejected){throw 'Existing profile overwritten.'}
}
$fallback=Join-Path $scriptDir 'Set-ProviderFallback.ps1'
$private=Join-Path $run 'claude.local.json'
$baseline=(Get-FileHash $private).Hash
$off=& $fallback -ConfigPath $private
if($off.Enabled -or $off.Written){throw 'Fresh profile opted in to fallback.'}
$preview=& $fallback -ConfigPath $private -Provider codex -Model spare -WhatIf
if(-not $preview.Enabled -or $preview.Written -or (Get-FileHash $private).Hash -ne $baseline){throw 'Unsafe fallback preview.'}
foreach($invalid in @(@{Provider='adapter'},@{Provider='codex'},@{Provider='claude';Model='overwrite'})){
    $rejected=$false
    try{$null=& $fallback -ConfigPath $private @invalid}catch{$rejected=$true}
    if(-not $rejected -or (Get-FileHash $private).Hash -ne $baseline){throw 'Unconfirmed runner or tier was accepted.'}
}
$on=& $fallback -ConfigPath $private -Provider codex -Model spare
$active=Get-EcosystemConfig -ConfigPath $private
$selection=& $check -Config $active
if(-not $on.Written -or $on.Provider -ne 'codex' -or ($selection.Selected -join ',') -ne 'claude,codex' -or
    $active.providerRouting.providers.codex.models.routine.model -ne 'spare' -or
    $active.providerRouting.providers.claude.models.critical.model -ne 'large' -or
    @($active.agents|Where-Object provider -ne 'claude').Count){throw 'Fallback changed assignments or failed to select the second runner.'}
$changed=& $fallback -ConfigPath $private -Provider copilot -Model alternate
if($changed.Provider -ne 'copilot' -or (& $fallback -ConfigPath $private).Provider -ne 'copilot'){throw 'Fallback change not persisted.'}
$disabled=& $fallback -ConfigPath $private -Disable
$remaining=& $check -Config (Get-EcosystemConfig -ConfigPath $private)
if($disabled.Enabled -or -not $disabled.Written -or ($remaining.Selected -join ',') -ne 'claude'){throw 'Disabled fallback still requires extra runners.'}
$existing=& $fallback -ConfigPath $private -Provider codex
if(-not $existing.Enabled -or ($existing.Configured.Count -ne 3)){throw 'Previously configured provider did not resume.'}
$legacyPath=Join-Path $run 'legacy.local.json'
$legacySource=Join-Path $run 'with-projects.local.json'
$null=& $create -Provider codex -Model synthetic -SourcePath $noSeedInput -Destination $legacySource
$legacy=Get-Content $legacySource -Raw|ConvertFrom-Json -Depth 100
$legacy.review.PSObject.Properties.Remove('monitorEnabled')
$legacy|ConvertTo-Json -Depth 100|Set-Content -LiteralPath $legacyPath
$null=& $fallback -ConfigPath $legacyPath -Provider codex
$restored=Get-EcosystemConfig -ConfigPath $legacyPath
if(-not $restored.review.monitorEnabled -or -not $restored.providerRouting.limitFallback.enabled -or
   $restored.providerRouting.limitFallback.provider -ne 'codex'){throw 'Legacy review or fallback choice lost.'}
$null=& $fallback -ConfigPath $legacyPath -Disable
if((& $fallback -ConfigPath $legacyPath).Enabled){throw 'Cannot turn off fallback on legacy profile.'}
$legacy=Get-Content (Join-Path $run 'claude.local.json') -Raw|ConvertFrom-Json -Depth 100
$legacy.review.PSObject.Properties.Remove('monitorEnabled')
$rejected=$false
try{$null=& $check -Config $legacy}catch{$rejected=$_.Exception.Message -like 'Select a compatible adapter*'}
if(-not $rejected){throw 'Missing legacy Review Monitor switch silently disabled the driver requirement.'}
$driver=Join-Path $run 'client.cjs'
[IO.File]::WriteAllText($driver,@'
module.exports={
 protocol:1,capabilities:['role','task-mcp','server-allowlist','workspace-write','read-only','review','no-tools','wiki','snapshot-only','health'],
 async run(r){
   if(r.kind==='review'&&(!r.readOnly||r.servers.length||r.session))throw Error();
   if(r.kind==='wiki'&&(!r.required.includes('snapshot-only')||r.session||r.directories.length))throw Error();
   if(r.kind==='role'&&(!r.required.includes('task-mcp')||r.session!=='bound-test'))throw Error();
   return {id:r.id,status:'completed',text:'done '+r.kind+' '+r.model};
 }
};
'@)
$profilePath=Join-Path $run 'custom.local.json'
$null=& $create -Provider adapter -Model local-model -AdapterPath $driver -AdapterSha256 (Get-FileHash $driver).Hash -Wiki -Review -Recovery -Storage folders -SourcePath $noSeedInput -Destination $profilePath
$custom=Get-Content -LiteralPath $profilePath -Raw|ConvertFrom-Json
$custom.runtime.stateRoot=Join-Path $run 'state'
$custom|ConvertTo-Json -Depth 100|Set-Content -LiteralPath $profilePath
$cfg=Get-EcosystemConfig -ConfigPath $profilePath
$null=& $check -Config $cfg
$task='synthetic'
[void][IO.Directory]::CreateDirectory((Join-Path $custom.runtime.stateRoot "tasks/$task"))
$route=& (Join-Path $scriptDir 'Resolve-AgentProviderRoute.ps1') -ConfigPath $profilePath -TaskId $task -AgentId developer -Tier standard
if($route.provider -ne 'adapter' -or $route.command -ne $driver -or $route.model -ne 'local-model'){throw 'Task route mismatch.'}
foreach($kind in 'role','review','wiki','health'){
    $options=@{Driver=$cfg.providerRouting.providers.adapter;Kind=$kind;Role='fixture';Prompt='Check only the supplied synthetic context.'
        WorkingDirectory=$run;Model=$route.model;LogPath=(Join-Path $run "$kind.jsonl");GuardArtifactPath=(Join-Path $run "$kind.guard.json")}
    if($kind -eq 'role'){$options.Session='bound-test'}
    if($kind -eq 'review'){$options.ReadOnly=$true}
    if($kind -ne 'health'){$options.FinalResponsePath=Join-Path $run "$kind.md"}
    $result=& $invoke @options
    if($result.exitCode -ne 0 -or ($kind -ne 'health' -and (Get-Content $options.FinalResponsePath -Raw) -ne "done $kind local-model")){throw "Failed $kind"}
}
$bad=$false
try{$null=& $invoke -Kind probe -Driver $cfg.providerRouting.providers.adapter -Capabilities @('not-implemented')}catch{$bad=$true}
if(-not $bad){throw 'Missing capability was accepted.'}
Add-Content -LiteralPath $driver -Value ' '
$bad=$false
try{$null=& $check -Config $cfg}catch{$bad=$true}
if(-not $bad){throw 'Changed driver was accepted.'}
$tool=Join-Path $scriptDir 'Install-PortableAgent.cjs'
foreach($client in 'gemini','Example client'){
    $dest=Join-Path $run $client
    $argsList=@($client,$dest,'--mcp',$profilePath,(Join-Path $PSHOME 'pwsh.exe'))
    foreach($action in '--install','--check'){
        $pack=& node $tool @argsList $action|ConvertFrom-Json
        if($LASTEXITCODE -or -not $pack.verified -or $pack.roles -ne 8 -or $pack.skills -ne 27 -or -not $pack.mcpDescriptor){throw 'Portable pack failed'}
    }
    $descriptor=Get-Content (Join-Path $dest 'ecosystem-chat.json') -Raw|ConvertFrom-Json
    if($descriptor.mcpServers.'ecosystem-chat'.args[-1] -ne $profilePath){throw 'Descriptor points to the wrong profile.'}
    $guide=Join-Path $dest $pack.guide
    if ((Get-Content $guide -Raw) -notmatch 'Invoke-TaskControl') { throw 'Missing portable control interface.' }
    # A previous managed version may be upgraded. A local edit must survive.
    $manifestPath=Join-Path $dest 'manifest.json'
    $manifest=Get-Content $manifestPath -Raw|ConvertFrom-Json
    [IO.File]::WriteAllText($guide,'Earlier managed instructions')
    $manifest.files.($pack.guide)=(Get-FileHash $guide).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText($manifestPath,($manifest|ConvertTo-Json -Depth 6))
    $null=& node $tool @argsList --install --upgrade
    if ($LASTEXITCODE -or (Get-Content $guide -Raw) -notmatch 'Invoke-TaskControl') { throw 'Profile upgrade failed.' }
    [IO.File]::WriteAllText($guide,'Private operator edits')
    $null=& node $tool @argsList --install --upgrade 2>&1
    if (!$LASTEXITCODE -or (Get-Content $guide -Raw) -ne 'Private operator edits') { throw 'Local changes lost.' }
}
$null=& node $tool text (Join-Path $run 'text') --install --host $profilePath (Join-Path $PSHOME 'pwsh.exe')
if ($LASTEXITCODE -or (Test-Path (Join-Path $run 'text/ecosystem-chat.json'))) { throw 'Host-only installation changed MCP access.' }
[pscustomobject]@{Passed=$true;Profiles=4;Kinds=4;ClientPackages=2}
