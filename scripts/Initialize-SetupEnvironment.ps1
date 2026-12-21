#Requires -Version 5.1
# Works before pwsh and Node are installed. Preview unless -InstallMissing was selected.
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9 ._-]{0,62}$')][string]$Client='auto',
    [ValidateSet('codex','claude','copilot','gemini','adapter')][string[]]$Providers=@(),
    [switch]$Standalone,[switch]$Wiki,[switch]$Review,[switch]$ChatKnowledge,
    [switch]$GitHub,[switch]$Azure,[switch]$InstallMissing
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$detected=@()
if($env:CODEX_THREAD_ID -or $env:CODEX_CI){$detected+='codex'}
if($env:CLAUDECODE -or $env:CLAUDE_CODE_ENTRYPOINT){$detected+='claude'}
if($env:GEMINI_CLI -or $env:GEMINI_CLI_VERSION){$detected+='gemini'}
if($env:COPILOT_CLI -or $env:COPILOT_CLI_SESSION_ID){$detected+='copilot'}
if($Client -eq 'auto'){
    if($detected.Count -ne 1){
        if($InstallMissing){throw 'Confirm the calling assistant with -Client before installing packages.'}
        return [pscustomobject]@{Client='unknown';Candidates=$detected;NeedsClient=$true;Ready=$false;Packages=@()}
    }
    $Client=$detected[0]
}
$selected=@($Providers)
if(-not $Standalone -and -not $selected.Count){
    if($Client -in @('codex','claude','copilot')){$selected+=@($Client)}else{$selected+=@('adapter')}
}
if(($Wiki -or $Review) -and 'codex' -notin $selected){$selected+=@('adapter')}
if($ChatKnowledge -and $Client -eq 'codex'){$selected+='codex'}
if($Standalone -and $Client -in @('codex','claude','gemini','copilot')){$selected+=$Client}

$components=[ordered]@{pwsh='Microsoft.PowerShell'}
if(-not $Standalone){
    $components.git='Git.Git'
    $components.node='OpenJS.NodeJS.LTS'
    $components.rg='BurntSushi.ripgrep.MSVC'
}
if($GitHub){$components.gh='GitHub.cli'}
if($Azure){$components.az='Microsoft.AzureCLI'}
if('codex' -in $selected -or 'gemini' -in $selected -or $Client -notin @('claude','copilot') -or 'adapter' -in $selected){$components.node='OpenJS.NodeJS.LTS'}
if('claude' -in $selected){$components.claude='Anthropic.ClaudeCode'}
if('copilot' -in $selected){$components.copilot='GitHub.Copilot'}
if('gemini' -in $selected){$components.gemini='@google/gemini-cli'}
if('codex' -in $selected){$components.codex='@openai/codex'}
function Find-SetupExecutable([string]$Name){
    $candidate=Get-Command ($Name+'.exe'),($Name+'.cmd'),$Name -CommandType Application -ErrorAction SilentlyContinue|Select-Object -First 1
    if($candidate){return $candidate.Source}
    if($Name -eq 'pwsh' -and (Test-Path -LiteralPath "$env:ProgramFiles\PowerShell\7\pwsh.exe")){return "$env:ProgramFiles\PowerShell\7\pwsh.exe"}
    if($Name -eq 'codex'){
        foreach($extensions in '.vscode\extensions','.vscode-insiders\extensions'){
            $bin=Get-ChildItem (Join-Path $env:USERPROFILE "$extensions\openai.chatgpt-*-win32-*\bin\*\codex.exe") -File -ErrorAction SilentlyContinue|Sort-Object LastWriteTimeUtc -Descending|Select-Object -First 1
            if($bin){return $bin.FullName}
        }
    }
}
function Test-SetupExecutable([string]$Name){
    $file=Find-SetupExecutable $Name
    if(-not $file){return $false}
    if($Name -eq 'node'){
        $version=& $file --version
        return ($LASTEXITCODE -eq 0 -and $version -match '^v(\d+)' -and [int]$Matches[1] -ge 22)
    }
    if($Name -eq 'pwsh'){
        $version=& $file -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()'
        return ($LASTEXITCODE -eq 0 -and [version]$version -ge [version]'7.4')
    }
    return $true
}
function Update-SetupPath {
    $env:Path=(@($env:Path,[Environment]::GetEnvironmentVariable('Path','Machine'),[Environment]::GetEnvironmentVariable('Path','User')) -join ';')
}
$packages=foreach($key in $components.Keys){
    $id=$components[$key]
    $present=Test-SetupExecutable $key
    $state=if($present){'available'}else{'missing'}
    if(-not $present -and $InstallMissing -and $PSCmdlet.ShouldProcess($id,'Install the selected missing dependency')){
        if($env:OS -ne 'Windows_NT'){throw 'Automatic package installation requires Windows.'}
        if($id.StartsWith('@')){
            $npm=Find-SetupExecutable npm
            if(-not $npm -or -not (Test-SetupExecutable node)){throw 'Node.js 22+ and npm are required. Refresh the terminal and retry.'}
            & $npm install --global $id | Out-Host
        }else{
            $manager=Find-SetupExecutable winget
            if(-not $manager){throw 'Install Windows App Installer and repeat the dependency preview.'}
            & $manager install --id $id --exact --source winget --disable-interactivity | Out-Host
        }
        $code=$LASTEXITCODE
        Update-SetupPath
        if(-not (Test-SetupExecutable $key)){throw "Installation of $id failed or needs a new terminal ($code). Check the package manager and retry."}
        $state='installed'
    }
    [pscustomobject]@{Executable=$key;Package=$id;Status=$state}
}
if($Azure){
    $az=Find-SetupExecutable az
    $extension=$false
    if($az){
        $list=@(& $az extension list --query '[].name' -o tsv --only-show-errors)
        $extension=($LASTEXITCODE -eq 0 -and 'azure-devops' -in $list)
        if(-not $extension -and $InstallMissing -and $PSCmdlet.ShouldProcess('azure-devops','Install the Azure CLI extension')){
            & $az extension add --name azure-devops --only-show-errors | Out-Host
            if($LASTEXITCODE){throw 'Azure CLI extension installation failed.'}
            $extension='azure-devops' -in @(& $az extension list --query '[].name' -o tsv --only-show-errors)
        }
    }
    $packages=@($packages)+@([pscustomobject]@{Executable='az devops';Package='azure-devops';Status=if($extension){'available'}else{'missing'}})
}
[pscustomobject]@{Client=$Client;NeedsClient=$false;RequiredRunners=@($selected|Sort-Object -Unique);RequiresAdapter=('adapter' -in $selected);Ready=(@($packages|Where-Object Status -eq 'missing').Count -eq 0);Packages=@($packages)}
