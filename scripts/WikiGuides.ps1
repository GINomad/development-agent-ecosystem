function Get-WikiGuides([string]$Root,$Index) {
    $base=Join-Path $Root 'guides'
    $pointer=Join-Path $base 'current.json'
    if(-not (Test-Path -LiteralPath $pointer -PathType Leaf)){return}
    $ref=Get-Content -LiteralPath $pointer -Raw -Encoding UTF8 | ConvertFrom-Json
    if($ref.run -cne $Index.runId){return}
    if($ref.edition -cnotmatch '^[a-f0-9]{64}$'){throw 'Invalid guide edition.'}
    $dir=Join-Path $base $ref.edition
    $manifest=Join-Path $dir 'index.json'
    foreach($part in @($base,$dir,(Join-Path $dir 'pages'),$manifest)){
        if((Get-Item -LiteralPath $part -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Linked guide location.'}
    }
    if((Get-FileHash -LiteralPath $manifest).Hash -ne $ref.indexHash){throw 'Invalid guide manifest.'}
    $guides=Get-Content -LiteralPath $manifest -Raw -Encoding UTF8 | ConvertFrom-Json
    if($guides.run -cne $Index.runId -or $guides.edition -cne $ref.edition -or $guides.sourceCheckpointSha256 -ne $Index.sourceCheckpointSha256){throw 'Guide source mismatch.'}
    $guides | Add-Member -NotePropertyName directory -NotePropertyValue $dir
    return $guides
}

function Read-WikiGuide($Guides,$Item) {
    if($Item.id -cnotmatch '^[a-z0-9_-]+$'){throw 'Invalid guide ID.'}
    $path=Join-Path $Guides.directory ("pages/"+$Item.id+'.json')
    if((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Linked guide page.'}
    if((Get-FileHash -LiteralPath $path).Hash -ne $Item.sha256){throw 'Guide page hash mismatch.'}
    $doc=Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    if($doc.id -cne $Item.id -or $doc.projectId -cne $Item.projectId){throw 'Guide identity mismatch.'}
    return $doc
}
