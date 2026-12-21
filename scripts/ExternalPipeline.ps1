# Read-only adapters. API targets are operator configuration, never taken from responses.
function Get-ExternalPipelineRuns {
    param($Definition,[string]$Provider,[string]$RepositoryId,[string]$Branch,[string]$Commit)
    $link=[uri]$Definition.url
    if($link.Scheme -ne 'https' -or $link.UserInfo -or $link.Query -or $link.Fragment){throw 'Use a clean HTTPS pipeline URL.'}
    $ref=[uri]::EscapeDataString($Branch)
    $project=$link.AbsolutePath.Trim('/')
    switch($Provider){
        'github-actions' {
            if($project -notmatch '^([\w.-]+/[\w.-]+)/actions/workflows/([\w.-]+)$'){throw 'Use a GitHub Actions workflow URL.'}
            $base=if($link.Authority -eq 'github.com'){'https://api.github.com'}else{"https://$($link.Authority)/api/v3"}
            $endpoint="$base/repos/$($Matches[1])/actions/workflows/$($Matches[2])/runs?branch=$ref&head_sha=$Commit&per_page=100"
        }
        'gitlab' {
            if($project -notmatch '^(.+/.+)/-/pipelines$'){throw 'Use a GitLab project pipelines URL.'}
            $name=[uri]::EscapeDataString([uri]::UnescapeDataString($Matches[1]))
            $endpoint="https://$($link.Authority)/api/v4/projects/$name/pipelines?ref=$ref&sha=$Commit&per_page=100"
        }
        'json-feed' {
            $api=[uri]$Definition.apiUrl
            if($api.Scheme -ne 'https' -or $api.UserInfo -or $api.Query -or $api.Fragment){throw 'Invalid CI feed URL.'}
            $endpoint="$($api.AbsoluteUri)?repositoryId=$([uri]::EscapeDataString($RepositoryId))&definitionId=$($Definition.id)&branch=$ref&commit=$Commit"
        }
        default{throw 'Unsupported pipeline adapter.'}
    }
    $headers=@{Accept='application/json'}
    if($Definition.PSObject.Properties['tokenEnvironment']){
        $token=[Environment]::GetEnvironmentVariable($Definition.tokenEnvironment)
        if(-not $token){throw "Missing CI credential for definition $($Definition.id)."}
        if($Provider -eq 'gitlab'){$headers['PRIVATE-TOKEN']=$token}else{$headers.Authorization="Bearer $token"}
    }
    try{$data=Invoke-RestMethod -Uri $endpoint -Headers $headers -Method Get -MaximumRedirection 0 -TimeoutSec 30 -ErrorAction Stop}
    catch{throw "CI read failed for $Provider definition $($Definition.id). Check the configured URL and read permissions."}
    $rows=switch($Provider){
        'github-actions' {$data.workflow_runs}
        'gitlab' {$data}
        'json-feed' {
            if($data.repositoryId -cne $RepositoryId -or [long]$data.definitionId -ne $Definition.id){throw 'CI feed returned an unrelated repository or definition.'}
            $data.runs
        }
    }
    foreach($row in @($rows)){
        if($null -eq $row){continue}
        switch($Provider){
            'github-actions' {
                $sha=$row.head_sha; $branchName=$row.head_branch; $url=$row.html_url; $created=$row.created_at
                if($row.head_repository.full_name -ine ($project -split '/actions/workflows/')[0]){continue}
                $status=if($row.status -eq 'completed'){$row.conclusion}else{$row.status}
            }
            'gitlab' {
                $sha=$row.sha; $branchName=$row.ref; $url=$row.web_url; $created=$row.created_at; $status=$row.status
            }
            'json-feed' {
                $sha=$row.commit; $branchName=$row.branch; $url=$row.url; $created=$row.createdAtUtc; $status=$row.status
            }
        }
        if($sha -ine $Commit -or $branchName -cne $Branch){continue}
        $target=[uri]$url
        if([long]$row.id -lt 1 -or $target.Scheme -ne 'https' -or $target.UserInfo -or $target.Authority -ine $link.Authority -or $target.Query -or $target.Fragment){throw 'Malformed CI run or unsafe result link.'}
        $result=switch([string]$status){
            {$_ -in @('success','succeeded')}{'succeeded'}
            {$_ -in @('cancelled','canceled')}{'canceled'}
            {$_ -in @('timed_out','timedOut')}{'timedOut'}
            {$_ -in @('queued','pending','requested','created','running','in_progress','preparing','waiting','waiting_for_resource','scheduled')}{'pending'}
            default{'failed'}
        }
        [pscustomobject]@{
            Created=([datetimeoffset]$created).UtcDateTime
            Run=[ordered]@{id=[long]$row.id;definitionId=[int]$Definition.id;definitionName=[string]$Definition.name
                url=$target.AbsoluteUri;sourceVersion=$Commit;result=$result;failedTasks=@();failedLogExcerpts=@()}
        }
    }
}
