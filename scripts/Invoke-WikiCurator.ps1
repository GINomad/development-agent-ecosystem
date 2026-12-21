[CmdletBinding()]
param([switch]$DueOnly,[switch]$FullRebuild,[ValidatePattern('^[a-f0-9]{32}$')][string]$ResumeFromRunId,[string]$ConfigPath,[string]$CodexHome)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(-not $ConfigPath){$ConfigPath=Join-Path (Split-Path -Parent $PSScriptRoot) 'config/agents.json'}
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'WikiGeneration.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'WikiChatArtifacts.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'WikiFeaturePipeline.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'WikiIncremental.psm1') -Force
. (Join-Path $PSScriptRoot 'McpKnowledge.ps1')

function Get-WikiTimeZone([string]$Id){
    try{return [TimeZoneInfo]::FindSystemTimeZoneById($Id)}catch{}
    if($Id-eq'Europe/Kyiv'){return [TimeZoneInfo]::FindSystemTimeZoneById('FLE Standard Time')}
    throw "Wiki time zone is unavailable: $Id"
}
function Get-WikiPeriodDate([DateTimeOffset]$Instant,[TimeZoneInfo]$Zone,[string]$DayOfWeek,[string]$LocalTime){
    $localNow=[TimeZoneInfo]::ConvertTime($Instant,$Zone)
    $targetDay=[Enum]::Parse([DayOfWeek],$DayOfWeek,$true)
    $period=$localNow.Date.AddDays(-(([int]$localNow.DayOfWeek-[int]$targetDay+7)%7))
    $cutoff=[DateTime]::ParseExact(($period.ToString('yyyy-MM-dd')+' '+$LocalTime),'yyyy-MM-dd HH:mm',[Globalization.CultureInfo]::InvariantCulture)
    if($localNow.DateTime-lt$cutoff){$period=$period.AddDays(-7)}
    return $period
}
function Get-WikiProperty($Object,[string]$Name,$Default=$null){
    if($null-ne$Object-and$Object.PSObject.Properties[$Name]){return $Object.$Name}
    return $Default
}
function Read-WikiSnapshotJson([string]$Path){
    $raw=Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    if((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')){$parsed=ConvertFrom-Json -InputObject $raw -DateKind String}else{$parsed=$raw|ConvertFrom-Json}
    if($parsed-is[array]){foreach($item in $parsed){$item}}else{$parsed}
}
function Write-WikiJson([string]$Path,$Value){
    [IO.Directory]::CreateDirectory((Split-Path -Parent $Path))|Out-Null
    Write-Utf8NoBomAtomic -Path $Path -Content ((ConvertTo-Json -InputObject $Value -Depth 80)+[Environment]::NewLine)
}
function Get-WikiSafeName([string]$Value){(($Value-replace '[^A-Za-z0-9._-]','-').Trim('-')).ToLowerInvariant()}
function Resolve-WikiSandboxShellDirectory([string]$Executable){
    if([string]::IsNullOrWhiteSpace($Executable)){return $null}
    if($env:OS-ne'Windows_NT'){throw 'knowledge.wiki.sandboxPowerShellExecutable is only supported on Windows.'}
    $item=Get-Item -LiteralPath $Executable -Force -ErrorAction Stop
    if($item.FullName-match'[\\/]WindowsApps[\\/](?:Microsoft\.PowerShell[^\\/]*[\\/]|pwsh\.exe$)'){throw 'Microsoft Store PowerShell cannot be used by the Wiki sandbox; select an unpackaged or Codex-bundled pwsh.exe.'}
    if($item.PSIsContainer-or$item.Name-ne'pwsh.exe'-or($item.Attributes-band[IO.FileAttributes]::ReparsePoint)){throw 'knowledge.wiki.sandboxPowerShellExecutable must reference a regular pwsh.exe file.'}
    return $item.DirectoryName
}
function Remove-OldWikiStaging([string]$Root){
    $absolute=[IO.Path]::GetFullPath($Root).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $pinned='';$pointerPath=Join-Path $absolute 'current.json'
    if(Test-Path -LiteralPath $pointerPath){
        $published=Read-WikiSnapshotJson $pointerPath
        if([string]$published.runId-match'^[a-f0-9]{32}$'-and-not(Test-Path -LiteralPath (Join-Path $absolute ('generations/'+[string]$published.runId+'/source-checkpoint.json')))){$pinned='.staging-'+[string]$published.runId}
    }
    $runs=@(Get-ChildItem -LiteralPath $absolute -Directory -Filter '.staging-*'|Sort-Object LastWriteTimeUtc -Descending)
    foreach($old in @($runs|Select-Object -Skip 5)){
        if($old.Name-eq$pinned){continue}
        $target=[IO.Path]::GetFullPath($old.FullName)
        if([IO.Path]::GetDirectoryName($target)-ne$absolute-or($old.Attributes-band[IO.FileAttributes]::ReparsePoint)){continue}
        Remove-Item -LiteralPath $target -Recurse -Force
    }
}

$config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$policy=$config.knowledge.wiki
if(-not[bool]$policy.enabled){return [pscustomobject]@{status='disabled'}}
$zone=Get-WikiTimeZone ([string]$policy.timeZone)
$periodDate=Get-WikiPeriodDate ([DateTimeOffset]::UtcNow) $zone ([string]$policy.dayOfWeek) ([string]$policy.localTime)
$root=Resolve-EcosystemPath -Value ([string]$policy.outputRoot) -Config $config -CodexHome $CodexHome
[IO.Directory]::CreateDirectory($root)|Out-Null
$statePath=Join-Path $root 'wiki-run.json';$receiptPath=Join-Path $root 'last-scheduled-run.json'
$runId=[guid]::NewGuid().ToString('N');$startedAt=[DateTime]::UtcNow.ToString('o');$snapshotAtUtc=''
$batchNumber=0;$batchCount=0;$reused=0;$wikiPublished=$false
try{$lock=[IO.File]::Open((Join-Path $root '.curator.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::Write,[IO.FileShare]::None)}catch{return [pscustomobject]@{status='already-running'}}
try{
    if($DueOnly){
        if(Test-Path -LiteralPath $receiptPath){
            $receipt=Read-WikiSnapshotJson $receiptPath
            if([string]$receipt.periodDate-eq$periodDate.ToString('yyyy-MM-dd')){return [pscustomobject]@{status='already-ran';periodDate=$receipt.periodDate}}
        }
        if(Test-Path -LiteralPath $statePath){
            $previous=Read-WikiSnapshotJson $statePath
            # Holding the process lock means a previous running marker is interrupted.
            if([string]$previous.status-in@('failed','running','interrupted')-and[string](Get-WikiProperty $previous 'periodDate')-eq$periodDate.ToString('yyyy-MM-dd')){
                return [pscustomobject]@{status='needs-attention';resumeFromRunId=(Get-WikiProperty $previous 'runId');error=(Get-WikiProperty $previous 'error')}
            }
        }
    }
    $projects=@($config.projects|Where-Object enabled|ForEach-Object{[ordered]@{id=[string]$_.id;name=[string]$_.name}})+@([ordered]@{id='global';name='Shared engineering'})
    $projectIds=@($projects|ForEach-Object{[string]$_.id})
    $agent=@($config.agents|Where-Object{[string]$_.id-eq[string]$policy.agentId}|Select-Object -First 1)
    if($agent.Count -ne 1){throw 'Select one Wiki Curator.'}
    $externalWiki=$agent[0].provider -ne 'codex'
    $tier=@($config.modelRouting.tiers|Where-Object id -eq 'complex'|Select-Object -First 1)
    if(-not$tier.Count){throw 'Wiki curator requires the complex model tier.'}
    $model=[string]$tier[0].model;$effort=[string]$tier[0].reasoningEffort
    $rolePath=Join-Path $PSScriptRoot '../prompts/roles/wiki-curator.md'
    $rolePrompt=Get-Content -LiteralPath $rolePath -Raw -Encoding UTF8
    $promptSha=Get-EcosystemFileSha256 -Path $rolePath
    $plannerPath=Join-Path $PSScriptRoot '../prompts/roles/wiki-feature-planner.md'
    $plannerPrompt=Get-Content -LiteralPath $plannerPath -Raw -Encoding UTF8
    $sharedSkills=@(Get-McpSharedRoleSkills -Config $config -AgentId wiki_curator -CodexHome $CodexHome)
    $analysis=@($sharedSkills|Where-Object Name -eq 'analyze-requirements')
    if($analysis.Count -ne 1 -or 'keep-task-knowledge' -notin $sharedSkills.Name){throw 'Wiki requires analysis and knowledge skills.'}
    $requirementsSkillPath=$analysis[0].Path
    $requirementsSkill=$analysis[0].Text
    $plannerSha=Get-EcosystemFileSha256 -Path $plannerPath
    $requirementsSkillSha=$analysis[0].Sha256
    if($externalWiki){
        $driver=$config.providerRouting.providers.adapter
        $model=$driver.models.complex.model
        $effort='none'
    }else{
        $cli=Resolve-CodexCliPath
        if(-not$cli){throw 'Codex CLI was not found.'}
    }
    $sandbox=[string](Get-WikiProperty $policy 'windowsSandboxImplementation' 'configured')
    if($sandbox-notin@('configured','mxc','elevated')){throw 'Unsupported Wiki Windows sandbox implementation.'}
    $useElevatedFallback=[bool](Get-WikiProperty $policy 'useElevatedFallback' $false)
    if($externalWiki -and $useElevatedFallback){throw 'An adapter cannot inherit a different runner sandbox exception.'}
    $wikiSandboxMode='workspace-write';$compatibilityPrompt='';$compatibilitySha=''
    if($useElevatedFallback){
        $fallbackPolicy=Get-WikiProperty $config.runtime 'elevatedFallback'
        if(-not[bool](Get-WikiProperty $fallbackPolicy 'enabled' $false)){throw 'Wiki elevatedFallback requires the configured host-compatible runtime policy.'}
        if([bool](Get-WikiProperty $fallbackPolicy 'requiresDashboardApproval' $true)){throw 'Wiki elevatedFallback requires an operator-approved background policy; dashboard-bound approvals cannot be bypassed.'}
        if([string](Get-WikiProperty $fallbackPolicy 'sandboxMode')-ne'danger-full-access'){throw 'Unsupported host-compatible Wiki sandbox mode.'}
        $compatibilityPath=Resolve-EcosystemPath -Value ([string]$fallbackPolicy.compatibilityPromptPath) -Config $config -CodexHome $CodexHome
        $compatibilityPrompt=Get-Content -LiteralPath $compatibilityPath -Raw -Encoding UTF8
        $compatibilitySha=Get-EcosystemFileSha256 -Path $compatibilityPath
        $wikiSandboxMode='danger-full-access'
    }
    $sandboxShellExecutable=[string](Get-WikiProperty $policy 'sandboxPowerShellExecutable' '')
    if($sandboxShellExecutable){$sandboxShellExecutable=Resolve-EcosystemPath -Value $sandboxShellExecutable -Config $config -CodexHome $CodexHome}
    $sandboxShellDirectory=Resolve-WikiSandboxShellDirectory $sandboxShellExecutable
    $staging=Join-Path $root ('.staging-'+$runId)
    $snapshotRoot=Join-Path $staging 'input';$aggregateRoot=Join-Path $staging 'output/pages'
    [IO.Directory]::CreateDirectory($aggregateRoot)|Out-Null
    [IO.Directory]::CreateDirectory((Join-Path $snapshotRoot 'contracts'))|Out-Null
    foreach($pair in @(@{source=$rolePath;name='wiki-curator.md'},@{source=$plannerPath;name='wiki-feature-planner.md'},@{source=$requirementsSkillPath;name='requirements-SKILL.md'})){Copy-Item -LiteralPath $pair.source -Destination (Join-Path $snapshotRoot ('contracts/'+$pair.name))}
    Write-WikiJson $statePath ([ordered]@{status='running';runId=$runId;startedAtUtc=$startedAt;periodDate=$periodDate.ToString('yyyy-MM-dd');resumedFromRunId=$ResumeFromRunId;currentBatch=0;batchCount=0;reusedGroups=0})
    $cacheRoot=if($ResumeFromRunId){Join-Path $root ('.staging-'+$ResumeFromRunId)}else{$null}
    if($cacheRoot-and-not(Test-Path -LiteralPath $cacheRoot -PathType Container)){throw 'Requested Wiki run has no retained staging snapshot.'}
    $savedManifestPath=if($cacheRoot){Join-Path $cacheRoot 'input/manifest.json'}else{$null}
    $legacyResume=$cacheRoot-and-not(Test-Path -LiteralPath $savedManifestPath)
    # The trusted host reads the same MCP provider as interactive agents.
    # Model stages only receive immutable, project-scoped evidence shards.
    $vaultSnapshot=Get-McpVaultSnapshot -Config $config -CodexHome $CodexHome
    $catalogAt=ConvertTo-KnowledgeTimestamp $vaultSnapshot.generatedAtUtc
    $available=@{}
    foreach($entry in $vaultSnapshot.entries){
        if([string]$entry.projectId-in$projectIds){$available[[string]$entry.id]=$entry}
    }
    $selected=@($available.Values|Sort-Object projectId,title,id)
    if($cacheRoot-and-not$legacyResume){
        $saved=Read-WikiSnapshotJson $savedManifestPath;$catalogAt=ConvertTo-KnowledgeTimestamp $saved.catalogGeneratedAtUtc
        # Freeze the original set of IDs. Later arrivals belong to the next
        # incremental scan. Never use saved JSON as an alternate knowledge store.
        $selected=@(foreach($prior in @($saved.entries)){
            $relative='records/'+(Get-WikiSafeName ([string]$prior.id))+'-v'+[int]$prior.version+'.json'
            if([string]$prior.recordPath-ne$relative){throw 'Invalid Wiki snapshot record path.'}
            $recordFile=Join-Path (Join-Path $cacheRoot 'input') $relative
            if((Get-EcosystemFileSha256 -Path $recordFile)-ne[string]$prior.recordSha256){throw 'Wiki snapshot record hash mismatch.'}
            $current=$available[[string]$prior.id]
            if(-not$current-or$current.projectId-ne$prior.projectId-or$current.version-ne$prior.version-or$current.fingerprint-ne$prior.fingerprint-or$current.status-ne$prior.status){
                throw 'Wiki resume evidence changed or was removed from Obsidian. Start a fresh incremental scan.'
            }
            $current
        })
    }
    if(-not$selected.Count){throw 'MCP returned no enabled Obsidian entries. Wiki was not replaced.'}
    $snapshotAtUtc=[DateTime]::UtcNow.ToString('o')
    $records=@{};$entries=[Collections.Generic.List[object]]::new()
    foreach($entry in $selected){
        $id=[string]$entry.id
        if($records.ContainsKey($id)){throw 'Duplicate Wiki snapshot identity.'}
        # Note layout and offsets can change when a Wiki backlink appears.
        # Keep them out of the semantic cache key for the next resume.
        $records[$id]=Read-McpVaultRecord -Snapshot $vaultSnapshot -Entry $entry | Select-Object * -ExcludeProperty noteSha256,contentOffset,contentLength
        $relative='records/'+(Get-WikiSafeName $id)+'-v'+[int]$entry.version+'.json'
        $recordFile=Join-Path $snapshotRoot $relative
        Write-WikiJson $recordFile $records[$id]
        $entries.Add([pscustomobject][ordered]@{id=$id;version=[int]$entry.version;fingerprint=[string]$entry.fingerprint;projectId=[string]$entry.projectId;title=[string]$entry.title;status=[string]$entry.status;category=[string]$entry.category;recordPath=$relative;recordSha256=(Get-EcosystemFileSha256 -Path $recordFile)})
    }
    $chatArtifacts=@()
    if($cacheRoot-and-not$legacyResume-and[string]$saved.schemaVersion-eq'3.0'){
        $artifactPath=Join-Path $cacheRoot 'input/chat-artifacts.json'
        if(-not$saved.PSObject.Properties['chatArtifactsSha256']-or(Get-EcosystemFileSha256 $artifactPath)-ne[string]$saved.chatArtifactsSha256){throw 'Saved chat artifact snapshot hash mismatch.'}
        $chatArtifacts=@(Read-WikiSnapshotJson $artifactPath)
        foreach($a in $chatArtifacts){
            $binding=@($saved.chatArtifacts|Where-Object artifactId -eq $a.artifactId);if($binding.Count-ne1-or[string]$binding[0].sha256-ne[string]$a.sha256){throw 'Saved chat artifact binding mismatch.'}
            $h=[Security.Cryptography.SHA256]::Create();try{$sha=[BitConverter]::ToString($h.ComputeHash([Text.Encoding]::UTF8.GetBytes([string]$a.text))).Replace('-','').ToLowerInvariant()}finally{$h.Dispose()};if($sha-ne[string]$a.sha256){throw 'Saved chat artifact content hash mismatch.'}
            foreach($m in @($a.media)){$r=[string]$m.relativePath;if($r-notmatch'^media/[a-f0-9]{64}\.(png|jpg|webp)$'){throw 'Saved media path invalid.'};$source=Join-Path $cacheRoot ('input/chat-artifacts/'+$r);if((Get-EcosystemFileSha256 $source).ToLowerInvariant()-ne[string]$m.sha256){throw 'Saved media hash mismatch.'};$target=Join-Path $snapshotRoot ('chat-artifacts/'+$r);[IO.Directory]::CreateDirectory((Split-Path -Parent $target))|Out-Null;Copy-Item -LiteralPath $source -Destination $target}
        }
        if($chatArtifacts.Count-ne@($saved.chatArtifacts).Count){throw 'Saved chat artifact coverage mismatch.'}
    }else{$chatArtifacts=@(Export-WikiChatArtifacts -Config $config -InputRoot $snapshotRoot -CatalogEntries @($entries) -CodexHome $CodexHome)}
    Write-WikiJson (Join-Path $snapshotRoot 'chat-artifacts.json') $chatArtifacts
    $chatSnapshotSha=Get-EcosystemFileSha256 (Join-Path $snapshotRoot 'chat-artifacts.json')
    $baseline=$null;$runMode='full';$baselineSha=''
    if($FullRebuild-and$ResumeFromRunId){throw 'FullRebuild and ResumeFromRunId are mutually exclusive.'}
    if($cacheRoot-and-not$legacyResume){
        $runMode=[string](Get-WikiProperty $saved 'runMode' 'full')
        if($runMode-eq'incremental'){
            $baselineFile=Join-Path $cacheRoot 'input/incremental-baseline.json'
            if((Get-EcosystemFileSha256 $baselineFile)-ne[string]$saved.baselineSha256){throw 'Wiki saved incremental baseline hash mismatch.'}
            $baseline=Read-WikiSnapshotJson $baselineFile;Assert-WikiBaselineFiles $baseline $root
        }elseif($runMode-ne'full'){throw 'Invalid saved Wiki run mode.'}
    }elseif(-not$FullRebuild){$baseline=Get-WikiIncrementalBaseline $root;if($baseline){$runMode='incremental'}}
    if($baseline){Write-WikiJson (Join-Path $snapshotRoot 'incremental-baseline.json') $baseline;$baselineSha=Get-EcosystemFileSha256 (Join-Path $snapshotRoot 'incremental-baseline.json')}
    $sourceCheckpoint=New-WikiSourceCheckpoint @($entries) $chatArtifacts
    $delta=if($baseline){Compare-WikiSourceCheckpoint $baseline.sources $sourceCheckpoint}else{$null}
    $incrementalPromptPath=Join-Path $PSScriptRoot '../prompts/roles/wiki-incremental-planner.md'
    $incrementalPrompt=Get-Content -LiteralPath $incrementalPromptPath -Raw -Encoding UTF8
    $writerCacheContract=$promptSha+$model+$effort+($sharedSkills.Sha256 -join '')
    $planningCacheContract=$plannerSha+$requirementsSkillSha+$model+$effort
    if($externalWiki){$planningCacheContract+=$driver.sha256;$writerCacheContract+=$driver.sha256}
    # Planning does not depend on the writer role.  Preserve an already chosen
    # namespace across every compatible resume, including a schema-3 snapshot
    # migrated from the historical composite contract.
    $compatibleSavedPlanning=$cacheRoot-and-not$legacyResume-and[string]$saved.schemaVersion-eq'3.0'-and[string]$saved.plannerPromptSha256-eq$plannerSha-and[string]$saved.requirementsSkillSha256-eq$requirementsSkillSha-and[string]$saved.model-eq$model-and[string]$saved.reasoningEffort-eq$effort
    if($compatibleSavedPlanning){
        if($saved.PSObject.Properties['planningCacheContract']-and-not[string]::IsNullOrWhiteSpace([string]$saved.planningCacheContract)){$planningCacheContract=[string]$saved.planningCacheContract}
        else{$planningCacheContract=[string]$saved.plannerPromptSha256+[string]$saved.requirementsSkillSha256+[string]$saved.promptSha256+[string]$saved.model+[string]$saved.reasoningEffort}
    }
    $catalogAgeSecondsAtSnapshot=$null;try{$catalogAgeSecondsAtSnapshot=[Math]::Max(0,[Math]::Round(([DateTimeOffset]::Parse($snapshotAtUtc).ToUniversalTime()-[DateTimeOffset]::Parse($catalogAt).ToUniversalTime()).TotalSeconds))}catch{}
    Write-WikiJson (Join-Path $snapshotRoot 'manifest.json') ([ordered]@{schemaVersion='3.0';knowledgeProvider=('mcp-'+$vaultSnapshot.storageMode);runMode=$runMode;baselineSha256=$baselineSha;runId=$runId;catalogGeneratedAtUtc=$catalogAt;snapshotAtUtc=$snapshotAtUtc;catalogAgeSecondsAtSnapshot=$catalogAgeSecondsAtSnapshot;projects=$projects;entries=@($entries);chatArtifactsSha256=$chatSnapshotSha;chatArtifacts=@($chatArtifacts|ForEach-Object{[ordered]@{artifactId=$_.artifactId;projectId=$_.projectId;threadId=$_.threadId;sha256=$_.sha256;sourceIds=$_.sourceIds;projectBinding=$_.projectBinding;media=$_.media}});model=$model;reasoningEffort=$effort;promptSha256=$promptSha;plannerPromptSha256=$plannerSha;requirementsSkillSha256=$requirementsSkillSha;planningCacheContract=$planningCacheContract;writerCacheContract=$writerCacheContract;windowsSandboxImplementation=$sandbox;sandboxPowerShellExecutable=$sandboxShellExecutable;sandboxMode=$wikiSandboxMode;executionProfile=$(if($useElevatedFallback){'host-compatible'}else{'sandboxed'});compatibilityPromptSha256=$compatibilitySha})
    $modelInvoker={param($phase,$working,$prompt)
        $wikiArguments=[Collections.Generic.List[string]]::new()
        foreach($argument in @('exec','--json','--skip-git-repo-check','--sandbox',$wikiSandboxMode,'--model',$model,'--config',('model_reasoning_effort="'+$effort+'"'))){$wikiArguments.Add($argument)}
        if($env:OS -eq 'Windows_NT' -and -not $useElevatedFallback -and $sandbox -in @('mxc','elevated')){$wikiArguments.Add('--config');$wikiArguments.Add(('windows.sandbox="'+$sandbox+'"'))}
        # The background writer receives a pinned snapshot. It must not discover
        # the user's interactive knowledge server, even on an incremental run.
        foreach($argument in @('--config','mcp_servers.ecosystem-chat.command="pwsh"','--config','mcp_servers.ecosystem-chat.enabled=false')){$wikiArguments.Add($argument)}
        $effectivePrompt=$prompt
        if($phase -in @('feature-map','feature-page')){
            $skillDir=Join-Path $working 'input/skills'
            [IO.Directory]::CreateDirectory($skillDir)|Out-Null
            foreach($skill in $sharedSkills){
                [IO.File]::WriteAllBytes((Join-Path $skillDir ($skill.Name+'.md')),$skill.Bytes)
            }
            $effectivePrompt+="`nThe host supplied role skills in input/skills. Apply their background Wiki guidance to the supplied evidence only. Keep the current phase and output contract. Do not start tasks or make interactive MCP calls."
        }
        if($useElevatedFallback){$effectivePrompt+="`n`nApproved OS-policy compatibility instructions:`n"+$compatibilityPrompt+"`nWiki scope remains documentation-only: read only supplied input evidence and write only this stage's output. Do not change knowledge records, products, ecosystem source, configuration, security controls, or unrelated files. External services and messages require separate authorization."}
        if($phase-eq'feature-map'){
            $effectivePrompt+="`n`nCURRENT EXECUTION PHASE: feature-map. The shared writer-role instructions for final pages and coverage apply only to feature-page, not to this internal mapping stage. Write and verify only output/notes.json, a valid JSON object of concise cited evidence notes, at most 64 KiB. Do not create output/pages or output/coverage.json in this phase. Read only this shard's manifest.entries and manifest.artifacts. The feature plan names the complete feature; IDs outside the current shard belong to other shards and must not be reported as unavailable, omitted, or unclassified. Preserve evidence states, chronology, contradictions, questions and exact citations in the notes. Finish only after output/notes.json exists and parses as JSON."
        }
        $previousModelPath=$env:PATH
        try{
            if($sandboxShellDirectory){$env:PATH=$sandboxShellDirectory+[IO.Path]::PathSeparator+$previousModelPath}
            $runOptions=@{Prompt=$effectivePrompt;WorkingDirectory=$working;LogPath=(Join-Path $working ($phase+'.jsonl'));GuardArtifactPath=(Join-Path $working 'execution-guard.json');MaxIdenticalFailures=[int]$config.runtime.executionGuard.maxIdenticalFailures;MaxRunMinutes=[int]$policy.maxRunMinutes;PollMilliseconds=[int]$config.runtime.executionGuard.pollMilliseconds}
            if($externalWiki){
                $execution=& (Join-Path $PSScriptRoot 'Invoke-AgentAdapter.ps1') @runOptions -Driver $driver -Kind wiki -Role $phase -Model $model
            }else{
                $execution=& (Join-Path $PSScriptRoot 'Invoke-GuardedCodex.ps1') @runOptions -FilePath $cli -Arguments @($wikiArguments)
            }
        }finally{$env:PATH=$previousModelPath}
        if([bool]$execution.guardTriggered-or[int]$execution.exitCode-ne0){throw "Wiki Curator $phase failed its execution guard."}
    }
    $previousFeatures=@();$pointerFile=Join-Path $root 'current.json'
    if(Test-Path -LiteralPath $pointerFile){$pointer=Read-WikiSnapshotJson $pointerFile;if([string]$pointer.generation-match'^generations/[a-f0-9]{32}$'){$previousPlan=Join-Path $root ([string]$pointer.generation+'/feature-plan.json');if(Test-Path -LiteralPath $previousPlan){$previousFeatures=@((Read-WikiSnapshotJson $previousPlan).features)}}}
    if($cacheRoot-and(Test-Path -LiteralPath (Join-Path $cacheRoot 'input/previous-features.json'))){$previousFeatures=@(Read-WikiSnapshotJson (Join-Path $cacheRoot 'input/previous-features.json'))}
    Write-WikiJson (Join-Path $snapshotRoot 'previous-features.json') $previousFeatures
    $progress={param($phase,$step,$total)Write-WikiJson $statePath ([ordered]@{status='running';phase=$phase;runId=$runId;startedAtUtc=$startedAt;periodDate=$periodDate.ToString('yyyy-MM-dd');resumedFromRunId=$ResumeFromRunId;currentBatch=$step;batchCount=$total;catalogEntries=$entries.Count;chatArtifactCount=$chatArtifacts.Count;runMode=$runMode;baselineRunId=$(if($baseline){$baseline.runId}else{$null});delta=$delta})}
    if($baseline){$previousFeatures=@($baseline.features)}
    if($baseline){$planningCacheContract+=(Get-EcosystemFileSha256 $incrementalPromptPath)}
    $pipeline=Invoke-WikiFeaturePipeline -Staging $staging -Entries @($entries) -Records $records -Artifacts $chatArtifacts -ProjectIds $projectIds -PlannerPrompt $plannerPrompt -CuratorPrompt $rolePrompt -RequirementsSkill $requirementsSkill -PlanningContract $planningCacheContract -WriterContract $writerCacheContract -InvokeModel $modelInvoker -CacheRoot $cacheRoot -PreviousFeatures $previousFeatures -Progress $progress -Baseline $baseline -Delta $delta -IncrementalPrompt $incrementalPrompt
    # Retain trusted in-memory bindings when a host-compatible model can access
    # the complete snapshot directory. Never publish modified evidence.
    foreach($entry in $entries){if((Get-EcosystemFileSha256 (Join-Path $snapshotRoot $entry.recordPath))-ne[string]$entry.recordSha256){throw 'Wiki snapshot record changed during generation.'}}
    if((Get-EcosystemFileSha256 (Join-Path $snapshotRoot 'chat-artifacts.json'))-ne$chatSnapshotSha){throw 'Wiki chat snapshot changed during generation.'}
    foreach($artifact in $chatArtifacts){foreach($media in @($artifact.media)){if((Get-EcosystemFileSha256 (Join-Path $snapshotRoot ('chat-artifacts/'+[string]$media.relativePath)))-ne[string]$media.sha256){throw 'Wiki media snapshot changed during generation.'}}}
    $reused=[int]$pipeline.reusedStages
    $pages=[Collections.Generic.List[object]]::new();foreach($page in $pipeline.pages){$pages.Add($page)}
    $unclassified=[Collections.Generic.List[object]]::new();foreach($item in $pipeline.unclassified){$unclassified.Add($item)}
    $batchCount=@($pipeline.features).Count;$batchNumber=$batchCount
    if(-not$pages.Count){throw 'Wiki generation contains no readable pages.'}
    $coverage=[ordered]@{catalogEntries=$entries.Count;considered=$entries.Count;documented=$entries.Count-$unclassified.Count;unclassifiedEntries=@($unclassified);chatArtifacts=$chatArtifacts.Count;documentedArtifacts=$chatArtifacts.Count-@($pipeline.artifactUnclassified).Count;unclassifiedArtifacts=@($pipeline.artifactUnclassified)}
    # A long run may overlap the next Knowledge Keeper publication. New IDs
    # are safe to defer, but every cited revision must still be available.
    $liveSnapshot=Get-McpVaultSnapshot -Config $config -CodexHome $CodexHome
    $liveCatalogGeneratedAtUtc=ConvertTo-KnowledgeTimestamp $liveSnapshot.generatedAtUtc
    $liveById=@{}
    foreach($item in $liveSnapshot.entries){$liveById[[string]$item.id]=$item}
    foreach($prior in $selected){
        $current=$liveById[[string]$prior.id]
        if(-not$current-or$current.projectId-ne$prior.projectId-or$current.version-ne$prior.version-or$current.fingerprint-ne$prior.fingerprint-or$current.status-ne$prior.status-or$current.freshness-ne$prior.freshness){
            throw 'Wiki evidence changed in Obsidian during generation. Start a fresh incremental scan.'
        }
        $resolved=Read-McpVaultRecord -Snapshot $liveSnapshot -Entry $current
        if([string]$resolved.content-cne[string]$records[[string]$prior.id].content){throw 'Wiki evidence content changed in Obsidian during generation.'}
    }
    $completedAtUtc=[DateTime]::UtcNow.ToString('o')
    $index=[ordered]@{schemaVersion='2.0';refresh=$pipeline.incrementalStats;generatedAtUtc=$completedAtUtc;runId=$runId;catalogGeneratedAtUtc=$catalogAt;snapshot=[ordered]@{knowledgeProvider=('mcp-'+$vaultSnapshot.storageMode);capturedAtUtc=$snapshotAtUtc;catalogAgeSecondsAtSnapshot=$catalogAgeSecondsAtSnapshot;catalogChangedDuringGeneration=([bool]$liveCatalogGeneratedAtUtc-and$liveCatalogGeneratedAtUtc-ne$catalogAt);liveCatalogGeneratedAtUtc=$liveCatalogGeneratedAtUtc;generationDurationSeconds=[Math]::Max(0,[Math]::Round(([DateTimeOffset]::Parse($completedAtUtc)-[DateTimeOffset]::Parse($startedAt)).TotalSeconds))};projects=$projects;pages=@($pages|ForEach-Object{[ordered]@{id=$_.id;projectId=$_.projectId;path=$_.path;title=$_.title;summary=$_.summary;category=$_.category;sourceCount=@($_.sources).Count}});coverage=$coverage;schedule=[ordered]@{dayOfWeek=$policy.dayOfWeek;localTime=$policy.localTime;timeZone=$policy.timeZone}}
    $next=Join-Path $root ('.next-'+$runId);$generation=Join-Path $root ('generations/'+$runId)
    Write-WikiJson (Join-Path $next 'index.json') $index
    Write-WikiJson (Join-Path $next 'feature-plan.json') ([ordered]@{features=@($pipeline.features);assignments=@($pipeline.assignments);artifactAssignments=@($pipeline.artifactAssignments)})
    foreach($page in $pages){
        $target=Join-Path $next ('pages/'+(Get-WikiSafeName ([string]$page.id))+'.json')
        $reuse=@($pipeline.reusedPageFiles|Where-Object id -eq $page.id)
        if($reuse.Count){if((Get-EcosystemFileSha256 $reuse[0].source)-ne[string]$reuse[0].sha256){throw 'Reused Wiki page changed before publication.'};[IO.Directory]::CreateDirectory((Split-Path -Parent $target))|Out-Null;Copy-Item -LiteralPath $reuse[0].source -Destination $target}else{Write-WikiJson $target $page}
    }
    $checkpointFiles=@(foreach($relative in @('feature-plan.json')+@($pages|ForEach-Object{'pages/'+(Get-WikiSafeName ([string]$_.id))+'.json'})){[ordered]@{path=$relative;sha256=(Get-EcosystemFileSha256 (Join-Path $next $relative))}})
    Write-WikiJson (Join-Path $next 'source-checkpoint.json') ([ordered]@{schemaVersion='1.0';sources=$sourceCheckpoint;files=$checkpointFiles})
    $index.sourceCheckpointSha256=Get-EcosystemFileSha256 (Join-Path $next 'source-checkpoint.json')
    Write-WikiJson (Join-Path $next 'index.json') $index
    foreach($media in @($pages|ForEach-Object media|Sort-Object relativePath -Unique)){
        $source=Join-Path $snapshotRoot ('chat-artifacts/'+[string]$media.relativePath);$target=Join-Path $next ([string]$media.relativePath)
        if((Get-EcosystemFileSha256 $source).ToLowerInvariant()-ne[string]$media.sha256-or(Get-Item $source).Length-ne[long]$media.bytes){throw 'Publication media binding mismatch.'}
        [IO.Directory]::CreateDirectory((Split-Path -Parent $target))|Out-Null;Copy-Item -LiteralPath $source -Destination $target
    }
    if($baseline){Assert-WikiBaselineFiles $baseline $root}
    [IO.Directory]::CreateDirectory((Split-Path -Parent $generation))|Out-Null
    Move-Item -LiteralPath $next -Destination $generation
    Write-WikiJson (Join-Path $root 'current.json') ([ordered]@{runId=$runId;generation='generations/'+$runId;publishedAtUtc=[DateTime]::UtcNow.ToString('o')})
    $completedPeriod=Get-WikiPeriodDate ([DateTimeOffset]::UtcNow) $zone ([string]$policy.dayOfWeek) ([string]$policy.localTime)
    Write-WikiJson $receiptPath ([ordered]@{periodDate=$completedPeriod.ToString('yyyy-MM-dd');runId=$runId;completedAtUtc=[DateTime]::UtcNow.ToString('o')})
    Write-WikiJson $statePath ([ordered]@{status='succeeded';runId=$runId;startedAtUtc=$startedAt;completedAtUtc=[DateTime]::UtcNow.ToString('o');periodDate=$completedPeriod.ToString('yyyy-MM-dd');resumedFromRunId=$ResumeFromRunId;reusedGroups=$reused;refresh=$pipeline.incrementalStats;pages=$pages.Count;catalogEntries=$entries.Count;coverage=$coverage;snapshot=$index.snapshot})
    # The generation is committed. A failed vault sync remains visible in
    # export metrics and the scheduler retries it without running the model.
    $wikiPublished=$true
    & (Join-Path $PSScriptRoot 'Export-ObsidianVault.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome -IfChanged | Out-Null
    [pscustomobject]@{status='succeeded';runId=$runId;pages=$pages.Count;catalogEntries=$entries.Count;reusedGroups=$reused;refresh=$pipeline.incrementalStats;coverage=$coverage;snapshot=$index.snapshot;outputRoot=$generation}
}catch{
    if($wikiPublished){throw}
    Write-WikiJson $statePath ([ordered]@{status='failed';runId=$runId;startedAtUtc=$startedAt;failedAtUtc=[DateTime]::UtcNow.ToString('o');periodDate=$periodDate.ToString('yyyy-MM-dd');resumedFromRunId=$ResumeFromRunId;currentBatch=$batchNumber;batchCount=$batchCount;reusedGroups=$reused;error=$_.Exception.Message})
    throw
}finally{
    try{Remove-OldWikiStaging $root}catch{Write-Warning ('Wiki staging cleanup failed: '+$_.Exception.Message)}
    if($lock){$lock.Dispose()}
}
