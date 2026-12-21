# Read-only GitLab / external adapters. Never accept clone URLs or credentials from the feed.
function Get-ReviewAdapterEndpoint {
    param($Repository)
    $git=[uri]$Repository.url
    if($git.Scheme -ne 'https' -or $git.UserInfo -or $git.Query -or $git.Fragment){throw 'Use a clean HTTPS Git URL.'}
    if($Repository.provider -eq 'gitlab'){
        $project=[uri]::EscapeDataString([uri]::UnescapeDataString(($git.AbsolutePath.Trim('/') -replace '\.git$','')))
        return "https://$($git.Authority)/api/v4/projects/$project"
    }
    $api=[uri]$Repository.reviewApiUrl
    if($api.Scheme -ne 'https' -or $api.UserInfo -or $api.Query -or $api.Fragment){throw 'Invalid review feed URL.'}
    $api.AbsoluteUri
}

function Invoke-ReviewAdapterRead {
    param($Repository,$Profile,[string]$Suffix)
    $endpoint=(Get-ReviewAdapterEndpoint $Repository)+$Suffix
    $headers=@{Accept='application/json'}
    if($Profile.mode -eq 'environment'){
        $token=[Environment]::GetEnvironmentVariable($Profile.environmentVariable)
        if(-not $token){throw 'Missing review API credential.'}
        if($Repository.provider -eq 'gitlab'){$headers['PRIVATE-TOKEN']=$token}else{$headers.Authorization="Bearer $token"}
    }elseif($Profile.mode -ne 'none'){throw 'Invalid review adapter credential mode.'}
    try{Invoke-RestMethod -Uri $endpoint -Headers $headers -Method Get -TimeoutSec 30 -MaximumRedirection 0 -ErrorAction Stop}
    catch{throw "Failed to read $($Repository.provider) reviews for $($Repository.id). Verify API access."}
}

function Get-ReviewAdapterPage {
    param($Repository,$Profile,[int]$Page,[int]$Number,[string]$Branch)
    $reviewer=[uri]::EscapeDataString($Repository.reviewer)
    if($Repository.provider -eq 'gitlab'){
        if($Number){$query="/merge_requests/$Number"}
        elseif($Branch){$query="/merge_requests?scope=all&source_branch=$([uri]::EscapeDataString($Branch))&per_page=100&page=$Page"}
        else{$query="/merge_requests?scope=all&state=opened&reviewer_username=$reviewer&per_page=100&page=$Page"}
        $data=Invoke-ReviewAdapterRead $Repository $Profile $query
        foreach($row in $data){
            $status=switch($row.state){'opened'{'open'} 'merged'{'merged'} 'closed'{'closed'} default{throw 'Unexpected merge request state.'}}
            [pscustomobject]@{
                id=$row.iid;title=$row.title;url=$row.web_url;author=$row.author.username;status=$status
                reviewers=@($row.reviewers|ForEach-Object {$_.username});sourceBranch=$row.source_branch;targetBranch=$row.target_branch
                sourceCommit=$row.sha;createdAtUtc=$row.created_at;fork=($row.source_project_id -ne $row.target_project_id)
            }
        }
    }else{
        $query="?repositoryId=$([uri]::EscapeDataString($Repository.id))&page=$Page&perPage=100"
        if($Number){$query+="&pullRequestId=$Number"}elseif($Branch){$query+="&branch=$([uri]::EscapeDataString($Branch))"}else{$query+="&reviewer=$reviewer"}
        $data=Invoke-ReviewAdapterRead $Repository $Profile $query
        if($data.repositoryId -cne $Repository.id){throw 'Review feed repository mismatch.'}
        foreach($row in $data.pullRequests){$row}
    }
}

function Get-ReadProviderPullRequests {
    param($Repository,$Profile)
    if(-not $Repository.reviewer -or $Repository.reviewer -in @('@me','local-review')){throw 'Set an explicit reviewer name.'}
    for($page=1;$page -le 100;$page++){
        $rows=@(Get-ReviewAdapterPage $Repository $Profile $page)
        foreach($row in $rows){
            if($row.status -ne 'open' -or $Repository.reviewer -notin @($row.reviewers)){continue}
            $link=[uri]$row.url
            if($link.Scheme -ne 'https' -or $link.Authority -ine ([uri]$Repository.url).Authority -or $link.UserInfo -or $link.Query -or $link.Fragment -or [int]$row.id -lt 1 -or -not $row.author){throw 'Invalid review identity or URL.'}
            if($Repository.provider -eq 'gitlab'){
                $branch=Invoke-ReviewAdapterRead $Repository $Profile ("/repository/branches/"+[uri]::EscapeDataString($row.targetBranch))
                $base=$branch.commit.id
            }else{$base=$row.targetCommit}
            if($base -notmatch '^[a-f0-9]{40}$' -or $row.sourceCommit -notmatch '^[a-f0-9]{40}$'){throw 'Expected exact source and target commits.'}
            [pscustomobject]@{
                provider=$Repository.provider;repositoryConfigId=$Repository.id;repositoryId=$Repository.id;repositoryName=$Repository.repository
                repositoryUrl=$Repository.url;cloneUrl=$Repository.url;pullRequestId=[int]$row.id;title=$row.title;url=$link.AbsoluteUri
                authorLogin=$row.author;authorDisplayName=$row.author;sourceBranch=$row.sourceBranch;targetBranch=$row.targetBranch
                sourceCommit=$row.sourceCommit;targetCommit=$base;version=$row.sourceCommit;status='open'
                comments=@(if($Repository.provider -eq 'json-feed' -and $row.PSObject.Properties['comments']){foreach($note in $row.comments){$note}})
            }
        }
        if($rows.Count -lt 100){return}
    }
    throw 'Incomplete review feed pagination.'
}

function Test-ReadProviderAccess {
    param($Repository,$Profile)
    $null=Get-ReviewAdapterPage $Repository $Profile 1
    "Read access OK: $($Repository.id)"
}

function Get-ReadProviderPullRequestStatus {
    param($Repository,$Profile,[int]$PullRequestId)
    $items=@(Get-ReviewAdapterPage $Repository $Profile 1 $PullRequestId)
    if($items.Count -ne 1 -or $items[0].id -ne $PullRequestId -or $items[0].status -notin @('open','closed','merged')){throw 'Unconfirmed review status.'}
    $items[0].status
}

function Sync-ReadProviderRepository {
    param($Repository,$Profile,$PullRequest,[string]$RepositoryPath)
    $null=Get-ReviewAdapterEndpoint $Repository
    $remote=[string]$Repository.url
    $envMap=@{GIT_TERMINAL_PROMPT='0'}
    foreach($name in @($PullRequest.sourceBranch,$PullRequest.targetBranch)){
        if(-not $name -or $name.StartsWith('-')){throw 'Invalid review branch.'}
        Invoke-AgentNative -FilePath 'git.exe' -Arguments @('check-ref-format',"refs/heads/$name") | Out-Null
    }
    if(-not (Test-Path -LiteralPath (Join-Path $RepositoryPath '.git'))){
        Invoke-AgentNative -FilePath 'git.exe' -Arguments @('clone','--no-checkout','--',$remote,$RepositoryPath) -Environment $envMap | Out-Null
    }
    $source=if($Repository.provider -eq 'gitlab'){"refs/merge-requests/$($PullRequest.pullRequestId)/head"}else{"refs/heads/$($PullRequest.sourceBranch)"}
    $head="refs/remotes/origin/pr/$($PullRequest.pullRequestId)"
    $base="refs/remotes/origin/$($PullRequest.targetBranch)"
    Invoke-AgentNative -FilePath 'git.exe' -WorkingDirectory $RepositoryPath -Arguments @('fetch','--no-tags',$remote,"+${source}:$head","+refs/heads/$($PullRequest.targetBranch):$base") -Environment $envMap|Out-Null
    foreach($pair in @(@($head,$PullRequest.sourceCommit),@($base,$PullRequest.targetCommit))){
        $sha=Invoke-AgentNative -FilePath 'git.exe' -WorkingDirectory $RepositoryPath -Arguments @('rev-parse','--verify',$pair[0])
        if(([string]$sha).Trim() -ine $pair[1]){throw 'Review revision moved during fetch. Re-run discovery.'}
    }
}
