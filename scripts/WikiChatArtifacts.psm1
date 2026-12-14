Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'

function Get-ChatProperty($Object,[string]$Name,$Default=$null) { if($null-ne$Object-and$Object.PSObject.Properties[$Name]){$Object.$Name}else{$Default} }
function Get-ChatHash([string]$Text) { $h=[Security.Cryptography.SHA256]::Create();try{([BitConverter]::ToString($h.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)))).Replace('-','').ToLowerInvariant()}finally{$h.Dispose()} }
function Test-ChatContained([string]$Path,[string]$Root) { $p=[IO.Path]::GetFullPath($Path);$r=[IO.Path]::GetFullPath($Root).TrimEnd('\','/');$p-eq$r-or$p.StartsWith($r+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase) }
function Assert-ChatPlainPath([string]$Path) {
    $item=Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    while($item){if($item.Attributes-band[IO.FileAttributes]::ReparsePoint){throw 'Chat artifact path contains a reparse point.'};$parent=Split-Path -Parent $item.FullName;if(-not$parent-or$parent-eq$item.FullName){break};$item=Get-Item -LiteralPath $parent -Force}
}

# Read published messages and local artifacts only. Developer instructions, tool calls,
# tool output, hidden reasoning and credential/configuration files are never inputs.
function Export-WikiChatArtifacts {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Config,[Parameter(Mandatory)][string]$InputRoot,[Parameter(Mandatory)][object[]]$CatalogEntries,[string]$CodexHome)
    if(-not$CodexHome){$CodexHome=Join-Path $env:USERPROFILE '.codex'}
    $policy=Get-ChatProperty $Config.knowledge.wiki 'chatArtifacts'
    if(-not$policy-or-not[bool](Get-ChatProperty $policy 'enabled' $false)){return @()}
    $root=Join-Path $InputRoot 'chat-artifacts';[IO.Directory]::CreateDirectory((Join-Path $root 'media'))|Out-Null
    Assert-ChatPlainPath $root
    $bindings=@(Get-ChatProperty $policy 'projects' @());$items=[Collections.Generic.List[object]]::new();$excluded=[Collections.Generic.List[object]]::new();$seen=@{};$matchedSessionCount=0
    $maxFileBytes=524288;$maxMediaBytes=8388608;$maxThreadBytes=2097152
    $sessions=@();foreach($folder in @('sessions','archived_sessions')){$sessionRoot=Join-Path $CodexHome $folder;if(Test-Path -LiteralPath $sessionRoot){$sessions+=@(Get-ChildItem -LiteralPath $sessionRoot -Filter '*.jsonl*' -File -Recurse|Where-Object{$_.Name-match'\.jsonl(\.zst)?$'})}}
    $archives=@($sessions|Where-Object{$_.Name.EndsWith('.zst')});if($archives.Count){
        foreach($archive in $archives){Assert-ChatPlainPath $archive.FullName}
        $archiveRoot=Join-Path $root 'archive-sessions';$scanFile=Join-Path $root 'archive-scan.json'
        [IO.Directory]::CreateDirectory($archiveRoot)|Out-Null;Assert-ChatPlainPath $archiveRoot
        [IO.File]::WriteAllText($scanFile,(@{archives=@($archives.FullName);projects=$bindings;outputRoot=$archiveRoot;maxArchiveCount=(Get-ChatProperty $policy 'maxArchiveCount' 10000);maxDecodedBytes=(Get-ChatProperty $policy 'maxArchiveDecodedBytes' 16GB);maxPublishedBytes=(Get-ChatProperty $policy 'maxArchivePublishedBytes' 128MB)}|ConvertTo-Json -Depth 20),[Text.UTF8Encoding]::new($false))
        $scanResult=& node (Join-Path $PSScriptRoot 'Read-WikiChatArchive.cjs') --scan $scanFile
        if($LASTEXITCODE-ne0){throw 'Local chat archive decoding failed; refusing incomplete evidence.'}
        $sessions=@($sessions|Where-Object{-not$_.Name.EndsWith('.zst')})+@(Get-ChildItem -LiteralPath $archiveRoot -Filter '*.jsonl' -File)
    }
    foreach($session in $sessions){
        Assert-ChatPlainPath $session.FullName
        if($session.Length-gt128MB){$excluded.Add(@{name=$session.Name;reason='session-size-limit';bytes=$session.Length});continue}
        if($session.Name.EndsWith('.zst')){
            $decoded=@(& node (Join-Path $PSScriptRoot 'Read-WikiChatArchive.cjs') $session.FullName)
            if($LASTEXITCODE-ne0){throw 'Local chat archive decoding failed; refusing incomplete evidence.'}
            $reader=[IO.StringReader]::new(($decoded-join"`n"))
        }else{$stream=[IO.File]::Open($session.FullName,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite-bor[IO.FileShare]::Delete));$reader=[IO.StreamReader]::new($stream,[Text.Encoding]::UTF8)}
        try{$first=$reader.ReadLine();if(-not$first){continue};try{$meta=($first|ConvertFrom-Json).payload}catch{continue}
            $thread=[string](Get-ChatProperty $meta 'id' (Get-ChatProperty $meta 'session_id' ''));$cwd=[string](Get-ChatProperty $meta 'cwd' '')
            if($thread-notmatch'^[a-f0-9-]{36}$'-or-not$cwd){continue}
            $threadSource=[string](Get-ChatProperty $meta 'thread_source' 'user');$origin=Get-ChatProperty $meta 'source'
            if($threadSource-ne'user'-or($origin-and$origin.PSObject.Properties['subagent'])-or($origin-is[string]-and$origin-match'guardian|subagent')){continue}
            $matched=@($bindings|Where-Object{($thread-in@(Get-ChatProperty $_ 'threadIds' @()))-or @(@(Get-ChatProperty $_ 'workspaceRoots' @())|Where-Object{Test-ChatContained $cwd ([string]$_)}).Count})
            if(-not$matched.Count){continue};$matchedSessionCount++
            $finals=[Collections.Generic.List[object]]::new();$paths=[Collections.Generic.List[string]]::new();$threadBytes=0
            while($null-ne($line=$reader.ReadLine())){if($line.Length-gt4MB){$excluded.Add(@{threadId=$thread;reason='message-line-size-limit'});continue};try{$event=$line|ConvertFrom-Json}catch{continue}
                if([string](Get-ChatProperty $event 'type')-ne'response_item'){continue};$payload=$event.payload
                if([string](Get-ChatProperty $payload 'type')-ne'message'-or[string](Get-ChatProperty $payload 'role')-ne'assistant'-or[string](Get-ChatProperty $payload 'phase')-ne'final_answer'){continue}
                $text=(@(Get-ChatProperty $payload 'content' @())|Where-Object{[string](Get-ChatProperty $_ 'type')-eq'output_text'}|ForEach-Object{[string]$_.text})-join"`n"
                if(-not$text){continue};$size=[Text.Encoding]::UTF8.GetByteCount($text);$threadBytes+=$size
                if($size-gt$maxFileBytes-or$threadBytes-gt$maxThreadBytes){$excluded.Add(@{threadId=$thread;reason='published-message-size-limit';sha256=(Get-ChatHash $text)});continue}
                $finals.Add(@{text=$text;capturedAt=[string](Get-ChatProperty $event 'timestamp' '');identity='final:'+(Get-ChatHash $text)})
                foreach($link in [regex]::Matches($text,'\]\(<?([^\r\n)<>]+)>?\)')){$value=$link.Groups[1].Value -replace '^file:///','';if($value-match'^(?:[A-Za-z]:[/\\]|/)' -and $value-notmatch'^https?:'){$paths.Add(($value-replace ':\d+$',''))}elseif($value-notmatch'^[a-z]+:|^#'){$paths.Add((Join-Path $cwd $value))}}
            }
            foreach($binding in $matched){
                $project=[string]$binding.projectId;if($project-notin@($CatalogEntries|ForEach-Object projectId|Sort-Object -Unique)){continue}
                $sourceRefs=@($CatalogEntries|Where-Object{[string]$_.projectId-eq$project-and([string](Get-ChatProperty $_ 'title' '')-match[regex]::Escape($thread))}|ForEach-Object{@{id=$_.id;version=$_.version;fingerprint=$_.fingerprint}})
                $fileCandidates=[Collections.Generic.List[string]]::new();foreach($path in $paths){$fileCandidates.Add($path)}
                # Only this chat's designated output directories, never arbitrary repo files.
                foreach($name in @('outputs','output','artifacts')){$dir=Join-Path $cwd $name;if(Test-Path -LiteralPath $dir){
                    $queue=[Collections.Generic.Queue[object]]::new();$queue.Enqueue(@{path=$dir;depth=0})
                    while($queue.Count){$next=$queue.Dequeue();Assert-ChatPlainPath $next.path;foreach($child in @(Get-ChildItem -LiteralPath $next.path -Force)){if($child.Attributes-band[IO.FileAttributes]::ReparsePoint){continue};if($child.PSIsContainer){if($next.depth-lt3-and$child.Name-notmatch'profile|node_modules|\.git|test|tmp'){$queue.Enqueue(@{path=$child.FullName;depth=$next.depth+1})}}elseif($child.Extension-in@('.md','.txt','.mmd','.png','.jpg','.jpeg','.webp')){$fileCandidates.Add($child.FullName)}}}
                }}
                $visualRoot=Join-Path $CodexHome 'visualizations';if(Test-Path $visualRoot){foreach($dir in @(Get-ChildItem -Path (Join-Path $visualRoot ('*\*\*\'+$thread)) -Directory -ErrorAction SilentlyContinue)){foreach($file in @(Get-ChildItem -LiteralPath $dir.FullName -File)){$fileCandidates.Add($file.FullName)}}}
                $evidence=[Collections.Generic.List[object]]::new();foreach($final in $finals){$evidence.Add($final)}
                $fileCount=0
                foreach($path in @($fileCandidates|Sort-Object -Unique)){
                    try{if(-not(Test-Path -LiteralPath $path -PathType Leaf)){continue};$absolute=[IO.Path]::GetFullPath($path)}catch [ArgumentException]{continue}
                    $isOutput=@('outputs','output','artifacts')|Where-Object{Test-ChatContained $absolute (Join-Path $cwd $_)}
                    $isVisual=(Test-ChatContained $absolute $visualRoot)-and$absolute-match[regex]::Escape($thread)
                    if(-not$isOutput-and-not$isVisual){continue};Assert-ChatPlainPath $absolute
                    $file=Get-Item -LiteralPath $absolute;$ext=$file.Extension.ToLowerInvariant()
                    if($ext-notin@('.md','.txt','.mmd','.html','.png','.jpg','.jpeg','.webp')){continue}
                    if(++$fileCount-gt200){$excluded.Add(@{threadId=$thread;reason='artifact-count-limit';name=$file.Name});continue}
                    $media=@();$text=''
                    if($ext-in@('.png','.jpg','.jpeg','.webp')){
                        if($file.Length-gt$maxMediaBytes){$excluded.Add(@{threadId=$thread;reason='media-size-limit';name=$file.Name});continue}
                        $bytes=[IO.File]::ReadAllBytes($absolute);$mime=if($ext-eq'.png'-and$bytes.Length-ge8-and[BitConverter]::ToString($bytes[0..7])-eq'89-50-4E-47-0D-0A-1A-0A'){'image/png'}elseif($ext-in@('.jpg','.jpeg')-and$bytes.Length-ge3-and$bytes[0]-eq255-and$bytes[1]-eq216-and$bytes[2]-eq255){'image/jpeg'}elseif($ext-eq'.webp'-and$bytes.Length-ge12-and[Text.Encoding]::ASCII.GetString($bytes,0,4)-eq'RIFF'-and[Text.Encoding]::ASCII.GetString($bytes,8,4)-eq'WEBP'){'image/webp'}else{throw 'Chat screenshot MIME signature mismatch.'}
                        $hash=(Get-FileHash -LiteralPath $absolute -Algorithm SHA256).Hash.ToLowerInvariant();$suffix=if($mime-eq'image/jpeg'){'.jpg'}else{$ext};$relative='media/'+$hash+$suffix;[IO.File]::WriteAllBytes((Join-Path $root $relative),$bytes)
                        $media=@(@{sha256=$hash;mimeType=$mime;bytes=$bytes.Length;relativePath=$relative;caption=$file.BaseName});$text='Screenshot artifact: '+$file.Name+'. Context: '+$cwd
                    }else{
                        if($file.Length-gt$maxFileBytes){$excluded.Add(@{threadId=$thread;reason='text-size-limit';name=$file.Name});continue};$text=[IO.File]::ReadAllText($absolute)
                        if($ext-eq'.html'){$text=[regex]::Replace($text,'(?is)<(script|style)\b[^>]*>.*?</\1>',' ');$text=[Net.WebUtility]::HtmlDecode(([regex]::Replace($text,'<[^>]+>',' ')));$text='Text extracted from visualization '+$file.Name+"`n"+$text}
                    }
                    $evidence.Add(@{identity=$absolute;text=$text;capturedAt=$file.LastWriteTimeUtc.ToString('o');media=$media;title=$file.Name})
                }
                foreach($item in $evidence){$hash=Get-ChatHash ([string]$item.text);$id='chat-'+(Get-ChatHash ($project+'|'+$thread+'|'+$item.identity)).Substring(0,24);if($seen.ContainsKey($id)){continue};$seen[$id]=$true
                    $artifact=[ordered]@{artifactId=$id;projectId=$project;threadId=$thread;title=[string](Get-ChatProperty ([pscustomobject]$item) 'title' ('Published chat answer '+$thread));capturedAt=$item.capturedAt;sha256=$hash;text=$item.text;sourceIds=$sourceRefs;projectBinding=@{threadId=$thread;workspace=$cwd;kind='configured-project-chat-scope'};media=@(Get-ChatProperty ([pscustomobject]$item) 'media' @())}
                    [IO.File]::WriteAllText((Join-Path $root ($id+'.json')),($artifact|ConvertTo-Json -Depth 20),[Text.UTF8Encoding]::new($false));$items.Add([pscustomobject]$artifact)
                }
            }
        }finally{$reader.Dispose()}
    }
    [IO.File]::WriteAllText((Join-Path $root 'exclusions.json'),(ConvertTo-Json -InputObject @($excluded) -Depth 10),[Text.UTF8Encoding]::new($false))
    $diagnostics=[ordered]@{capturedAtUtc=[DateTime]::UtcNow.ToString('o');configuredProjectBindings=$bindings.Count;discoveredSessionFiles=$sessions.Count;matchedSessionFiles=$matchedSessionCount;publishedArtifacts=$items.Count;excludedArtifacts=$excluded.Count;exclusionsPath='exclusions.json'}
    [IO.File]::WriteAllText((Join-Path $root 'diagnostics.json'),($diagnostics|ConvertTo-Json -Depth 10),[Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $root 'artifact-index.json'),(ConvertTo-Json -InputObject @($items|Select-Object artifactId,projectId,threadId,title,sha256) -Depth 10),[Text.UTF8Encoding]::new($false))
    @($items)
}
Export-ModuleMember -Function Export-WikiChatArtifacts
