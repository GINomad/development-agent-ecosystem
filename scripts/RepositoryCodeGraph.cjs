'use strict';

// Local navigation hints only. Never load a compiler, plugin or module from the checkout.
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { createHash, randomUUID } = require('node:crypto');
const hash = bytes => createHash('sha256').update(bytes).digest('hex');
const contracts = require('./CodeGraphContracts.cjs');
const snapshot = require('./CodeGraphSnapshot.cjs');
const generator = hash([__filename,require.resolve('./CodeGraphContracts.cjs'),require.resolve('./CodeGraphSnapshot.cjs')].map(f=>fs.readFileSync(f,'utf8')).join(''));
const maxFiles = 20000, maxBytes = 96 * 1024 * 1024, maxFileBytes = 512 * 1024;
const supported = /\.(?:cs|csproj|fsproj|[cm]?[jt]sx?|py|ps1|psm1)$/i;
const excluded = /(?:^|\/)(?:\.{1,2}|[.][^/]*|node_modules|packages|obj|bin|dist|build|coverage|vendor|generated|__pycache__)(?:\/|$)|\.(?:min|g|generated|designer|d)\.[^.]+$/i;
const testFile = /(?:^|\/)(?:tests?|__tests__|specs?)(?:\/|$)|(?:test|spec)s?\.[^.]+$|(?:^|\/)test[_-]/i;
const keywords = new Set('if else for while do switch case return throw foreach using new catch finally await async super base typeof nameof function constructor require import export default from get set static public private protected internal class interface var let const this true false null string object int bool void number boolean'.split(' '));
const identifier = /[A-Za-z_$][\w$]*/g;
const family = file => file.endsWith('.cs') ? 'cs' : file.endsWith('.py') ? 'py' : /\.ps(m)?1$/i.test(file) ? 'ps' : 'js';

function git(root, args) {
  return execFileSync('git', ['-C', root, ...args], {encoding:'utf8', windowsHide:true,
    timeout:15000, maxBuffer:32 * 1024 * 1024, stdio:['ignore','pipe','pipe']});
}

function safeFile(root, file) {
  if (file.length > 420 || /[\\:\x00-\x1f]/.test(file) || path.isAbsolute(file) || excluded.test(file)) return;
  const full = path.join(root, file);
  try {
    const stat = fs.lstatSync(full);
    if (!stat.isFile() || stat.size > maxFileBytes || fs.realpathSync.native(full) !== full) return;
    return stat;
  } catch { return; }
}

// Skip comments and literals. Preserve line numbers and relative module specifiers only.
function extract(file, text) {
  const language = family(file);
  const defs = [], refs = [], imports = [], seen = new Set();
  const comments = language === 'py' || language === 'ps'
    ? /#[^\n]*|"""[\s\S]*?"""|'''[\s\S]*?'''|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'/g
    : /\/\/[^\n]*|\/\*[\s\S]*?\*\/|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|\x60(?:\\.|[^\x60\\])*\x60/g;
  const clean = text.replace(comments, (s, offset) => {
    if (language === 'js' && /^['"]\.\.?\//.test(s) && s.length < 260 &&
        /(?:\bfrom|\bimport|\brequire)\s*\(?\s*$/.test(text.slice(Math.max(0,offset-100),offset))) {
      imports.push([s.slice(1,-1), offset]);
    }
    return s.replace(/[^\n]/g, ' ');
  });
  const lines = clean.split('\n');
  let offset = 0, index = 0, partial = false;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i], lineNo = i + 1;
    offset += line.length + 1;
    while (index < imports.length && imports[index][1] < offset) imports[index++][1] = lineNo;
    if (line.length > 3000) { partial = true; continue; }
    const declared = new Set();
    function define(name, kind) {
      if (!name || keywords.has(name) || name.length > 120 || declared.has(name)) return;
      declared.add(name);
      defs.push([name,lineNo,kind]);
    }
    if (language === 'ps') {
      define(line.match(/^\s*function\s+(?:\w+:)?([\w-]+)/i)?.[1], 'function');
    } else {
      for (const match of line.matchAll(/\b(class|interface|enum|struct|record|function|def|type)\s+(?:class\s+|struct\s+)?([A-Za-z_$][\w$]*)/g)) define(match[2], match[1]);
      if (language === 'js') {
        for (const match of line.matchAll(/\b(?:const|let|var)\s+([\w$]+)(?:\s*:[^=;]+)?\s*=\s*(?:async\s*)?(?:function\b|(?:\([^)]*\)|[\w$]+)\s*=>)/g)) define(match[1], 'function');
      }
      if (language === 'cs' || language === 'js') {
        const method = language === 'cs'
          ? /(?:^|[;{}])\s*(?:(?:public|private|internal|protected|static|async|override|virtual|sealed|abstract|partial|new|extern)\s+)*[\w.<>?,[\]]+\s+([A-Za-z_]\w*)(?:<[^>]+>)?\s*\(/
          : /(?:^|[;{}])\s*(?:(?:private|public|protected|static|async|override|readonly)\s+)*([\w$]+)\s*\([^)]*\)\s*(?::[^;{]+)?\s*\{/;
        const m = method.exec(line);
        if (m && !/\b(return|throw|new|await)\s+/.test(m[0])) define(m[1], 'method');
      }
    }
    for (const token of line.matchAll(language === 'ps' ? /\b[\w]+-[\w-]+\b/g : identifier)) {
      const name = token[0];
      if (name.length < 2 || name.length > 120 || declared.has(name) || keywords.has(name) || seen.has(name)) continue;
      const call = language === 'ps' || /^\s*(?:<[^>]+>)?\s*\(/.test(line.slice(token.index+name.length,token.index+name.length+100));
      if (!call && !/^[A-Z]/.test(name)) continue;
      seen.add(name);
      refs.push([name,lineNo,call ? 'call' : 'reference']);
    }
    if (defs.length >= 400 || refs.length >= 800) { partial = true; break; }
  }
  return {defs, refs, imports:imports.slice(0,200), partial:partial || imports.length > 200};
}

function connect(files) {
  const targets = new Map(), paths = new Set(files.map(f => f.path));
  const symbolKey = (file, name) => family(file)+':'+(family(file)==='ps' ? name.toLowerCase() : name);
  for (const file of files) for (const [name] of file.defs) {
    const key = symbolKey(file.path,name);
    if (!targets.has(key)) targets.set(key,new Set());
    targets.get(key).add(file.path);
  }
  const edges = [];
  let ambiguous = 0;
  for (const file of files) {
    const imported = new Set();
    for (const [relative,line] of file.imports) {
      const base = path.posix.join(path.posix.dirname(file.path),relative);
      const candidates = [base, ...['.ts','.tsx','.js','.jsx','.mjs','.cjs'].flatMap(ext =>
        [base.replace(/\.js$/,'')+ext, base+'/index'+ext])];
      const to = candidates.find(p => paths.has(p));
      if (to && to !== file.path && !imported.has(to)) {
        imported.add(to);
        edges.push({from:file.path,to,line,kind:'import'});
      }
    }
    for (const [name,line,kind] of file.refs) {
      const options = targets.get(symbolKey(file.path,name));
      if (!options) continue;
      const choices = options.size === 1 ? [...options] : [...imported].filter(p => options.has(p));
      if (choices.length !== 1) { ambiguous++; continue; }
      if (choices[0] !== file.path) edges.push({from:file.path,to:choices[0],line,kind,symbol:name});
    }
  }
  return {edges, ambiguous};
}

function loadIndex(root, cache, map, projectId, peer) {
  const binding = {generator, projectId, repositoryId:map.repositoryId, revision:map.revision, sourceFingerprint:map.sourceFingerprint};
  let previous;
  try {
    const record = JSON.parse(fs.readFileSync(cache,'utf8'));
    if (record.sha256 === hash(JSON.stringify(record.graph)) && record.graph.generator === generator &&
        record.graph.projectId === projectId && record.graph.repositoryId === map.repositoryId) previous = record.graph;
  } catch { /* Missing or incomplete cache. */ }
  if (previous && previous.sourceFingerprint === map.sourceFingerprint && previous.revision === map.revision) {
    return {graph:previous,reused:true,digest:hash(JSON.stringify(previous))};
  }
  const old = new Map((previous?.files || []).map(f => [f.path,f]));
  const rejected = new Set();
  const files = [];
  let bytes = 0, skipped = 0, partial = false, parsed = 0, facts = 0;
  const allowed = name => supported.test(name) && !excluded.test(name) && name.length<=420 && !/[\\:\x00-\x1f]/.test(name) && !path.isAbsolute(name);
  const tree = peer && snapshot.tree(peer,allowed,80000);
  const nodes = peer ? snapshot.blobs(peer,tree.slice(0,maxFiles),old,maxFileBytes,maxBytes) : map.nodes;
  for (const node of nodes) {
    if (!peer && (node.kind !== 'file' || !allowed(node.path))) continue;
    if (files.length >= maxFiles || bytes >= maxBytes || facts >= 400000) { partial = true; break; }
    if (!peer && !safeFile(root,node.path)) { skipped++; continue; }
    const buffer = peer ? node.buffer : fs.readFileSync(path.join(root,node.path));
    bytes += node.size ?? buffer.length;
    const digest = node.prior?.digest ?? hash(buffer), prior = old.get(node.path);
    let file = prior;
    if (!prior || prior.digest !== digest) {
      const source = snapshot.decodeSource(buffer);
      if (source===null) { skipped++; rejected.add(node.path); continue; }
      const facts = /\.[cf]sproj$/i.test(node.path)
        ? {defs:[],refs:[],imports:[],nuget:contracts.nuget(node.path,source)}
        : {...extract(node.path,source),http:contracts.http(node.path,source)};
      file = {path:node.path,oid:node.oid,digest,test:testFile.test(node.path),...facts};
      parsed++;
    }
    partial ||= file.partial;
    facts += file.defs.length + file.refs.length + file.imports.length;
    files.push(file);
  }
  const {edges,ambiguous} = connect(files);
  if (peer && files.length < tree.length) {
    // Keep eligible paths searchable beyond the analysis budget. These entries
    // have no inferred calls. Read their pinned source before drawing conclusions.
    const extracted = new Set(files.map(f=>f.path));
    for (const node of tree) {
      if (node.size>maxFileBytes || extracted.has(node.path) || rejected.has(node.path)) continue;
      files.push({path:node.path,oid:node.oid,pathOnly:true,defs:[],test:testFile.test(node.path)});
    }
    partial=true;
  }
  const graph = {...binding,files,edges,ambiguous,partial:!!(partial || skipped > 0 || peer?.partial),skipped};
  const digest = hash(JSON.stringify(graph));
  const temp = cache+'.'+randomUUID()+'.tmp';
  fs.mkdirSync(path.dirname(cache),{recursive:true});
  try {
    fs.writeFileSync(temp, JSON.stringify({sha256:digest,graph}), {flag:'wx'});
    fs.renameSync(temp,cache);
  } finally { fs.rmSync(temp,{force:true}); }
  return {graph,reused:false,parsed,digest};
}

function findSeeds(files, query, changed, limit, automatic) {
  const exact = query.toLowerCase().replaceAll('\\','/');
  const words = automatic ? [...new Set(exact.match(/[a-z_][a-z0-9_-]{3,}/g) || [])]
    .filter(word => !keywords.has(word) && !/^(?:test|tests|update|change|task|feature|https|azure|work|items|review|data|code|files|main|build)$/.test(word)).slice(0,40) : [];
  const matches = [];
  for (const file of files) {
    const name = file.path.toLowerCase();
    const contracts = [file.nuget?.provides,...(file.nuget?.packages || []).map(p => p.name),
      ...(file.http?.clients || []).map(p => p.verb+' '+p.route),...(file.http?.endpoints || []).map(p => p.verb+' '+p.route)].filter(Boolean);
    let score = changed.has(file.path) ? 100 : 0, symbol, line;
    if (exact && !automatic) score = name === exact ? 95 : name.includes(exact) ? 50 : score;
    if (!automatic && exact && contracts.some(value => value.toLowerCase().includes(exact))) score = Math.max(score,85);
    if (automatic && contracts.some(value => words.some(word => value.toLowerCase().includes(word)))) score = Math.max(score,65);
    if (automatic && words.some(w => name.includes(w))) score = Math.max(score,25);
    for (const [candidate,num] of file.defs) {
      const lower = candidate.toLowerCase();
      const rank = automatic ? (words.includes(lower) ? 80 : 0)
        : !exact ? 0 : lower === exact ? 90 : lower.includes(exact) ? 60 : 0;
      if (rank > score) { score = rank; symbol = candidate; line = num; }
    }
    if (score) matches.push({path:file.path,score,symbol,line,reason:file.pathOnly?'path-only':undefined});
  }
  matches.sort((a,b) => b.score-a.score || a.path.localeCompare(b.path,'en'));
  return {matches:matches.slice(0,limit).map(({score,...m}) => m),truncated:matches.length > limit};
}

function queryGraph(graph, request, changed) {
  const {mode,query,limit,depth} = request;
  const {files,edges,partial,skipped,ambiguous} = graph;
  const result = {status:partial?'partial':'indexed',files:files.length,
    symbols:files.reduce((n,f) => n+f.defs.length,0),edges:edges.length,skipped,ambiguous,
    matches:[],dependencies:[],dependents:[],tests:[],truncated:false};
  if (mode === 'status') return result;
  const candidates = request.prefix ? files.filter(f => f.path.startsWith(request.prefix)) : files;
  Object.assign(result, findSeeds(candidates,query,changed,limit,mode === 'preview'));
  // An intake can be just a work item number. Give agents a starting point
  // even when there are no edits and the task contains no source identifiers.
  if (result.matches.length < limit && mode === 'preview' && request.prefix) {
    const anchors = new Set();
    for (const edge of edges) {
      if (edge.kind !== 'nuget' && edge.kind !== 'http') continue;
      const local = edge.from.startsWith(request.prefix);
      if (local === edge.to.startsWith(request.prefix)) continue;
      const anchor = local ? edge.from : edge.to;
      if (!result.matches.some(m=>m.path===anchor)) anchors.add(anchor);
      if (anchors.size + result.matches.length > limit) { result.truncated = true; break; }
    }
    result.matches.push(...[...anchors].slice(0,limit-result.matches.length).map(path => ({path,reason:'project-contract'})));
  }
  if (!result.matches.length || mode === 'search') return result;
  const seeds = new Set(result.matches.map(m => m.path));
  const tests = new Set(files.filter(f => f.test).map(f => f.path));
  const affected = new Set([...seeds].filter(p => tests.has(p)));
  for (const reverse of mode === 'impact' ? [true] : [true,false]) {
    const output = reverse ? result.dependents : result.dependencies;
    let frontier = seeds;
    const visited = new Set(seeds);
    for (let distance = 1; distance <= depth && frontier.size; distance++) {
      const next = new Set();
      for (const edge of edges) {
        const [from,to] = reverse ? [edge.to,edge.from] : [edge.from,edge.to];
        if (!frontier.has(from)) continue;
        // A package or route query can match BOTH ends. Report their direct link
        // even though neither endpoint needs to be added to the next frontier.
        if (visited.has(to)) {
          if (distance !== 1 || !seeds.has(to)) continue;
        } else {
          visited.add(to);
          next.add(to);
        }
        if (reverse && tests.has(to)) affected.add(to);
        if (output.length < limit) output.push({...edge,distance,confidence:edge.confidence || (edge.kind === 'import' ? 'relative-import' : 'inferred')});
        else result.truncated = true;
      }
      frontier = next;
    }
  }
  result.tests = [...affected].slice(0,limit);
  result.truncated ||= affected.size > limit;
  return result;
}

function readRepository(request) {
  const {workspace,mapPath,cache,repositoryId,sourceFingerprint,baseSha,mode,query} = request;
  const root = fs.realpathSync.native(workspace);
  const map = JSON.parse(fs.readFileSync(mapPath,'utf8').replace(/^\uFEFF/,''));
  if (map.repositoryId !== repositoryId || map.sourceFingerprint !== sourceFingerprint ||
      git(root,['rev-parse','HEAD']).trim() !== map.revision) throw Error('Map revision mismatch');
  const changed = new Set();
  if (mode === 'preview' || (mode === 'impact' && !query)) {
    if (!/^[a-f0-9]{40,64}$/.test(baseSha)) throw Error('Missing workspace base');
    for (const args of [['diff','--no-ext-diff','--no-renames','--name-only','-z',baseSha,'--'],
                        ['ls-files','--others','--exclude-standard','-z']]) {
      for (const file of git(root,args).split('\0')) if (file) changed.add(file);
    }
  }
  const {graph,reused,parsed,digest} = loadIndex(root, cache, map, request.projectId);
  return {graph,changed,meta:{repositoryId,revision:map.revision,sourceFingerprint,digest,readOnly:false,status:graph.partial?'partial':'indexed',reused,parsed:parsed ?? 0}};
}

function readPeer(peer,projectId) {
  const {repositoryId,revision,ref,cache}=peer;
  if (!revision) throw Error('Base ref not available');
  const sourceFingerprint=hash(JSON.stringify([projectId,repositoryId,ref,revision]));
  const {graph,digest}=loadIndex(null,cache,{repositoryId,revision,sourceFingerprint},projectId,peer);
  return {graph,changed:[],meta:{repositoryId,revision,ref,sourceFingerprint,readOnly:true,status:graph.partial?'partial':'indexed',digest}};
}

function pinnedGraph(source,projectId) {
  const {cache,gitDir,...meta}=source;
  const {graph}=JSON.parse(fs.readFileSync(cache,'utf8'));
  if (hash(JSON.stringify(graph))!==source.digest || graph.projectId!==projectId ||
      graph.repositoryId!==source.repositoryId || graph.revision!==source.revision ||
      graph.sourceFingerprint!==source.sourceFingerprint || graph.generator!==generator) throw Error('Graph snapshot changed');
  return {graph,changed:[],meta};
}

// Keep lexical links within a checkout. Only explicit package contracts and
// method/route candidates can join two assigned repositories in memory.
function run(request) {
  const {projectId,repositories} = request;
  const available = [], missing = [];
  if (request.pinned) {
    if (request.mode==='source') {
      const source=repositories.find(r=>r.readOnly && request.query.startsWith(r.repositoryId+'/'));
      if (!source) throw Error('No matching peer');
      const file=pinnedGraph(source,projectId).graph.files.find(f=>source.repositoryId+'/'+f.path===request.query);
      if (!file?.oid) throw Error('Unindexed source');
      return snapshot.excerpt(source,file,request.startLine,request.maxLines);
    }
    for (const repo of repositories) available.push(pinnedGraph(repo,projectId));
  } else {
    for (const repo of repositories) available.push(readRepository({...repo,mode:request.mode,query:request.query,projectId}));
    const deadline=Date.now()+60000;
    for (const peer of request.peers || []) {
      try {
        if (Date.now()>deadline) throw Error('Read budget exceeded');
        available.push(readPeer(peer,projectId));
      } catch {
        missing.push({repositoryId:peer.repositoryId,readOnly:true,status:'unavailable'});
      }
    }
  }
  const multi = available.length > 1;
  const joined = {files:[],edges:[],ambiguous:0,skipped:0,partial:false};
  const changes = new Set(), sources = [];
  for (const {graph,changed,meta} of available) {
    const prefix = multi ? meta.repositoryId+'/' : '';
    for (const file of graph.files) joined.files.push({path:prefix+file.path,defs:file.defs,test:file.test,http:file.http,nuget:file.nuget,pathOnly:file.pathOnly});
    for (const edge of graph.edges) joined.edges.push({...edge,from:prefix+edge.from,to:prefix+edge.to});
    for (const file of changed) changes.add(prefix+file);
    joined.ambiguous += graph.ambiguous;
    joined.skipped += graph.skipped;
    joined.partial ||= graph.partial;
    sources.push(meta);
  }
  joined.ambiguous += contracts.linkContracts(joined.files,joined.edges);
  // Keep the contract visible before local links consume a short preview.
  const isContract = edge => edge.kind === 'nuget' || edge.kind === 'http';
  joined.edges = [...joined.edges.filter(isContract),...joined.edges.filter(edge => !isContract(edge))];
  if (request.mode==='contracts') {
    const assigned = new Set(sources.filter(s=>!s.readOnly).map(s=>s.repositoryId));
    const offset=request.offset || 0, filter=request.query.toLowerCase();
    const matches=multi ? joined.edges.filter(edge=>{
      if (!isContract(edge)) return false;
      const from=edge.from.split('/')[0], to=edge.to.split('/')[0];
      return from!==to && (assigned.has(from) || assigned.has(to)) &&
        (!filter || [edge.from,edge.to,edge.symbol].some(v=>v.toLowerCase().includes(filter)));
    }) : [];
    const end=offset+request.limit;
    return {projectId,contracts:matches.slice(offset,end),total:matches.length,truncated:end<matches.length,
      nextOffset:end<matches.length?end:null,partial:joined.partial,sources};
  }
  if (request.mode === 'preview') {
    const previews = sources.filter(source=>!source.readOnly).map(source => {
      const prefix = multi ? source.repositoryId+'/' : '';
      return {repositoryId:source.repositoryId,...queryGraph(joined,{...request,prefix},changes)};
    });
    const snapshots=sources.map(({parsed,reused,...source})=>source);
    return {projectId,sources:[...snapshots,...missing],previews};
  }
  return {projectId,sources:[...sources,...missing],...(multi ? {} : sources[0]),...queryGraph(joined,request,changes)};
}

if (require.main === module) {
  try {
    const input = JSON.parse(fs.readFileSync(0,'utf8').replace(/^\uFEFF/,''));
    process.stdout.write(JSON.stringify(run(input)));
  } catch {
    process.stderr.write('Code graph unavailable. Check workspace revision, input limits and cache permissions.\n');
    process.exitCode = 1;
  }
}
