#Requires -Version 7.0
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path -Parent $PSScriptRoot
$chain = Get-Content -LiteralPath (Join-Path $root 'scripts/Continue-AgentChain.ps1') -Raw
$tokens = $null; $errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($chain, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw 'Continuation script does not parse.' }
$function = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-PendingCommentOwner' }, $true)
if (-not $function) { throw 'Pending owner selector missing.' }
$source = $function.Extent.Text.Replace("`$pendingInput = & (Join-Path `$PSScriptRoot 'Get-AgentCommentBatch.ps1') -TaskId `$TaskId -AgentId `$candidateId -ConfigPath `$ConfigPath -CodexHome `$CodexHome", '`$pendingInput = [pscustomobject]@{count = [int]($candidateId -in $mockPending)}'.Replace('`$', '$'))
if ($source -eq $function.Extent.Text) { throw 'Could not isolate comment batch for the synthetic test.' }
. ([scriptblock]::Create($source))
$config = Get-Content -LiteralPath (Join-Path $root 'config/agents.json') -Raw | ConvertFrom-Json
$agentSequence = @($config.workflow.orchestration.executionModes.'local-poc-delivery'.agentSequence)
$mockPending = @('developer','reviewer','review_verifier','knowledge_keeper')
foreach ($health in @($false,$true)) {
    $selected = if ($health) { Get-PendingCommentOwner -ExcludeAgentId health_check -IncludeOutOfSequence } else { Get-PendingCommentOwner -ExcludeAgentId health_check }
    if ($selected -ne 'developer') { throw "Delivery predecessor not selected (health=$health): $selected" }
}
$mockPending = @('knowledge_keeper')
if ((Get-PendingCommentOwner -ExcludeAgentId health_check) -ne 'knowledge_keeper') { throw 'Terminal role was not selected after predecessors.' }
$agentSequence = @('developer')
if ((Get-PendingCommentOwner -ExcludeAgentId health_check -IncludeOutOfSequence) -ne 'knowledge_keeper') { throw 'Out-of-mode input lost its Orchestrator handoff.' }
if ($chain -notmatch "(?s)Test-PendingHealthRoute.*?nextAgentId = 'health_check'.*?Get-PendingCommentOwner" -or
    $chain -notmatch '(?s)chainConfig.stopStatuses.*?Status=''waiting''.*?Get-PendingCommentOwner' -or
    $chain -notmatch '(?s)if \(\$nextAgentStatus -eq ''failed''\).*?NextAgentId = \$nextAgentId.*?if \(\$PrepareOnly\)') { throw 'Health, human or failed-role guard changed.' }
foreach ($file in @('Start-DevelopmentWorkflow.ps1','Start-TaskOwner.ps1')) {
    $text = Get-Content -LiteralPath (Join-Path $root "scripts/$file") -Raw
    $null = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw "$file does not parse." }
}
Write-Output 'PASS: pending delivery order on both entry paths; terminal, out-of-mode, health and human guards; host script syntax.'
