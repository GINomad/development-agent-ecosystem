'use strict';
// Compile a private reading edition. The source generation and its incremental
// baseline stay immutable, even when two historical project names share a guide.
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
require('../dashboard/wiki-markdown.js');
const {parseFlowchart} = globalThis.WikiMarkdown;
const digest = value => crypto.createHash('sha256').update(value).digest('hex');
const unique = values => [...new Set(values)];
class GuideValidationError extends Error {}
function check(test, why) { if (!test) throw new GuideValidationError(why); }
function key(id) {
  check(typeof id === 'string' && /^[a-z0-9_-]{1,140}$/.test(id), 'Invalid guide identity');
  return id;
}
function read(file, hash) {
  check(!fs.lstatSync(file).isSymbolicLink(), 'Linked input is not allowed');
  const bytes = fs.readFileSync(file);
  if (hash) check(digest(bytes) === hash.toLowerCase(), 'Guide input digest mismatch: ' + path.basename(file));
  return JSON.parse(bytes.toString('utf8').replace(/^\uFEFF/, ''));
}
function write(file, value) {
  const data = JSON.stringify(value);
  fs.writeFileSync(file, data, {flag:'wx'});
  return digest(data);
}
function union(members, field, id, hash) {
  const result = new Map();
  for (const page of members) for (const item of page[field] || []) {
    const prior = result.get(item[id]);
    check(item[id] && (!prior || (prior[hash] === item[hash] && prior.version === item.version)), 'Conflicting guide binding');
    result.set(item[id], item);
  }
  return [...result.values()];
}
const chartPattern = /^\x60\x60\x60mermaid[ \t]*\r?\n([\s\S]*?)^\x60\x60\x60[ \t]*$/gm;
function charts(markdown) { return [...markdown.matchAll(chartPattern)].map(m => m[1]); }
function validateLead(text, sources, artifacts, requireFlow) {
  check(!/<[a-z!/]|\]\s*\(|!\[|\[\[|^\s*---\s*$/im.test(text), 'Guide introductions must be local plain Markdown');
  const refs = [...text.matchAll(/\[(kn-[a-z0-9_-]+) v(\d+)\]|\[(chat-[a-f0-9]+) sha256:([a-f0-9]{12,64})\]/g)];
  const current = refs.every(([,id,v,art,sha]) => id
    ? sources.some(s => s.id === id && Number(s.version) === Number(v))
    : artifacts.some(a => a.artifactId === art && a.sha256.startsWith(sha)));
  check(refs.length && refs.length === (text.match(/\[(?:kn-|chat-)/g) || []).length, 'Guide needs exact references');
  const flows = charts(text);
  check(!requireFlow || (flows.length && /^1\. /m.test(text)), 'Workflow needs numbered steps and a diagram');
  check(flows.length === (text.match(/^\x60\x60\x60mermaid/gm) || []).length, 'Unclosed diagram');
  for (const chart of flows) check(parseFlowchart(chart)?.edges.length, 'Unsupported guide diagram');
  return current;
}
function splitPage(page, curated) {
  const body = page.markdown.replace(/\r/g,'').replace(/^# [^\n]+\n/,'').split(/^## Sources\s*$/im)[0].trim();
  const sections = body.split(/(?=^## [^#])/m);
  const primary = [], details = [];
  for (const section of sections) {
    const title = section.split('\n',1)[0].replace(/^## /,'');
    const history = /^(?:Tech\/|evidence|open.questions|decision history|chronology|historical|superseded|proposed|verification|delivery|supporting visual|how to read|sources|implementation history)/i.test(title);
    if (curated || history) details.push(section);
    else primary.push(section);
  }
  if (!curated && !primary.length) primary.push(details.shift());
  const clean = parts => parts.join('\n').trim().replace(/^## Business\/[^\n—]+(?:—\s*(.+))?$/gm, (_,t) => '## ' + (t || 'How it works'));
  return {body:clean(primary), detail:clean(details)};
}
function compile(index, pages, plan, areas = []) {
  const projects = new Map(index.projects.map(p => [key(p.id),p.name]));
  const aliases = new Map();
  for (const group of plan.projects || []) {
    if (!projects.has(group.id)) continue;
    projects.set(group.id,group.name);
    for (const alias of group.aliases) {
      if (!projects.has(alias)) continue;
      check(alias !== group.id && !aliases.has(alias) && !aliases.has(group.id),'Ambiguous project alias');
      aliases.set(key(alias),group.id);
    }
  }
  const canonical = id => aliases.get(id) || id;
  const byId = new Map(pages.map(p => [key(p.id),p]));
  check(byId.size === pages.length,'Duplicate input page');
  const used = new Set(), output = [], redirects = {};
  function add(rule, members) {
    const main = members[0], projectId = canonical(main.projectId);
    check(projects.has(projectId),'Unknown guide project');
    for (const p of members) {
      check(!used.has(p.id) && canonical(p.projectId) === projectId,'Duplicate member or unrelated project: ' + p.id);
      used.add(p.id);
    }
    const category = rule.category || main.category || 'Business';
    if (areas.length && !areas.includes(category.split('/')[1])) return;
    const sources = union(members,'sources','id','fingerprint');
    const artifacts = union(members,'artifacts','artifactId','sha256');
    const media = union(members,'media','relativePath','sha256');
    const title = rule.title || main.title;
    check(!/[\r\n[\]<>]/.test(title) && !/[\r\n[\]<>\\]/.test(category),'Invalid guide label');
    const id = key(main.id);
    const lead = rule.lead || '';
    // A changed or removed citation invalidates editorial copy, never the source.
    const accepted = lead && validateLead(lead,sources,artifacts,rule.workflow);
    // A freshly validated single-page guide takes precedence over migration copy.
    const current = accepted && !(members.length === 1 && main.documentKind);
    const updates = current ? members.filter(p=>p.documentKind).map(p=>splitPage(p,false).body) : [];
    const chapters = members.map(p => ({id:p.id,title:p.title, ...splitPage(p,!!current)}));
    const content = chapters.map(c => c.body && ((members.length>1 ? '## '+c.title+'\n\n' : '')+c.body)).filter(Boolean);
    const markdown = '# '+title+'\n\n'+(current ? [lead,...updates].join('\n\n') : content.join('\n\n'));
    const tags = unique(rule.tags || category.split('/').filter(t => !['Business','Tech'].includes(t))).slice(0,3);
    check(tags.every(t => typeof t === 'string' && /^[\p{L}\d _.-]{1,60}$/u.test(t)),'Invalid guide tag');
    const oldIds = members.slice(1).map(p=>p.id);
    for (const old of oldIds) redirects[old]=id;
    const aliases = unique([...members.map(p=>p.title),...(rule.aliases || [])]).filter(t=>t!==title);
    const summary = current ? rule.summary || main.summary : main.summary;
    const sourceProjects = unique(members.map(p=>p.projectId));
    const info = {id,projectId,category,title,path:category+'/'+title,summary,aliases,tags,oldIds,sourceProjects,sourceCount:sources.length,curated:!!current};
    output.push({...info,markdown,requiresReview:!!lead && !accepted,chapters:chapters.filter(c=>c.detail).map(({id,title,detail})=>({id,title,detail})),
      sources,artifacts,artifactIds:artifacts.map(a=>a.artifactId),media,related:[]});
  }
  for (const rule of plan.guides || []) {
    const members = rule.members.map(id=>byId.get(key(id))).filter(Boolean);
    if (members.length) add(rule,members);
  }
  for (const page of pages) if (!used.has(page.id)) add({},[page]);
  check(output.length && used.size===pages.length,'No guides or incomplete coverage');
  for (const item of output) {
    item.related = output.filter(p=>p.id!==item.id && p.projectId===item.projectId && p.category===item.category)
      .map(({id,title})=>({id,title}));
  }
  const directory = [...projects].filter(([id])=>!aliases.has(id)).map(([id,name])=>({id,name,aliases:[...aliases].filter(([,target])=>target===id).map(([a])=>a)}));
  return {projects:directory,redirects,output};
}
function build(root, planFile, preview, areas=[]) {
  const pointer = read(path.join(root,'current.json'));
  check(/^[a-f0-9]{32}$/.test(pointer.runId),'Bad Wiki run ID');
  check(preview || !areas.length,'A partial edition can only be previewed');
  const run = pointer.runId, gen = path.join(root,'generations',run);
  const index = read(path.join(gen,'index.json'));
  check(index.runId===run && /^[a-f0-9]{64}$/i.test(index.sourceCheckpointSha256),'Bad source generation');
  const checkpoint = read(path.join(gen,'source-checkpoint.json'),index.sourceCheckpointSha256);
  const hashes = new Map(checkpoint.files.map(f=>[f.path,f.sha256]));
  const plan = read(planFile);
  check(plan.version===1,'Unknown guide plan version');
  const base = preview || path.join(root,'guides');
  fs.mkdirSync(base,{recursive:true});
  check(!fs.lstatSync(base).isSymbolicLink(),'Invalid edition directory');
  const edition = digest(JSON.stringify([run,index.sourceCheckpointSha256,plan,areas,digest(fs.readFileSync(__filename)),digest(fs.readFileSync(require.resolve('../dashboard/wiki-markdown.js')))]));
  const destination = path.join(base,edition);
  const pointerFile = path.join(base,'current.json');
  if (fs.existsSync(pointerFile) && read(pointerFile).edition===edition) {
    const cached = read(path.join(destination,'index.json'),read(pointerFile).indexHash);
    for (const p of cached.pages) read(path.join(destination,'pages',key(p.id)+'.json'),p.sha256);
    return {run,edition,pages:cached.pages.length,cached:true};
  }
  const inputs = index.pages.map(summary=>{
    const file = 'pages/'+key(summary.id)+'.json';
    check(hashes.has(file),'Unbound guide input');
    const doc = read(path.join(gen,file),hashes.get(file));
    check(doc.id===summary.id && doc.projectId===summary.projectId,'Page identity mismatch');
    return doc;
  });
  const result = compile(index,inputs,plan,areas);
  const temp = fs.mkdtempSync(path.join(base,'.candidate-'));
  fs.mkdirSync(path.join(temp,'pages'));
  const directory = result.output.map(doc=>{
    const {markdown,chapters,artifacts,artifactIds,media,sources,related,...info}=doc;
    return {...info,sha256:write(path.join(temp,'pages',doc.id+'.json'),doc)};
  });
  const manifest = {run,edition,sourceCheckpointSha256:index.sourceCheckpointSha256,projects:result.projects,redirects:result.redirects,pages:directory};
  const indexHash = write(path.join(temp,'index.json'),manifest);
  if (fs.existsSync(destination)) {
    read(path.join(destination,'index.json'),indexHash);
    for (const p of directory) read(path.join(destination,'pages',p.id+'.json'),p.sha256);
    fs.rmSync(temp,{recursive:true});
  } else fs.renameSync(temp,destination);
  check(read(path.join(root,'current.json')).runId===run,'Wiki changed during guide build');
  const pending = path.join(base,'.pending-'+crypto.randomUUID());
  write(pending,{run,edition,indexHash});
  fs.renameSync(pending,pointerFile);
  return {run,edition,pages:directory.length,redirects:Object.keys(result.redirects).length,review:directory.filter(p=>p.requiresReview).length};
}
function validateActions(flow, citation) {
  let next = 1, total = 0, subsection = false, fence = null;
  for (const line of flow.split(/\r?\n/)) {
    if (fence) {
      if (fence.test(line)) fence = null;
      continue;
    }
    const opening = /^ {0,3}(`{3,}|~{3,})/.exec(line);
    if (opening) {
      fence = new RegExp('^ {0,3}' + opening[1][0] + '{' + opening[1].length + ',}\\s*$');
      continue;
    }
    if (/^#{3,6}\s+\S/.test(line)) subsection = true;
    const action = /^(\d+)\. /.exec(line);
    if (!action) continue;
    // A subflow may restart at one or continue the preceding list.
    if (subsection && action[1] === '1') next = 1;
    check(action[1] === String(next), 'Unexpected action number in User flow');
    check(citation.test(line), 'Every numbered action needs evidence');
    subsection = false;
    next++;
    total++;
  }
  check(total >= 2, 'User flow needs at least two numbered actions');
}
function validateDocument(doc,category) {
  const {markdown,documentKind:kind}=doc;
  check(['form','workflow','reference','scope'].includes(kind),'Missing or invalid documentKind');
  check(/^## Sources\s*$/m.test(markdown),'Missing source section');
  const body=markdown.split(/^## Sources\s*$/m)[0];
  const citation=/\[(?:kn-[\w-]+ v\d+|chat-[a-f0-9]+ sha256:[a-f0-9]{12,64})\]/;
  check(citation.test(body),'Missing evidence in reading text');
  check(kind!=='reference' || /^Tech(?:\/|$)/i.test(category),'Business guides need a workflow, a form or explicit gaps');
  if (kind==='scope') {
    const gap=body.split(/^## Open questions\s*$/im)[1]?.split(/^## /m)[0] || '';
    check(gap.includes('?') && citation.test(gap),'Scope note needs cited unresolved questions');
  }
  if (kind==='reference') {
    check(/^## Boundaries\s*$/im.test(body),'Reference needs boundaries');
    check(charts(body).length || /^\|.+\|\r?\n\|[ :|-]+\|/m.test(body),'Reference needs a map or table');
  }
  if (kind==='form' || kind==='workflow') {
    const flow=body.split(/^## User flow\s*$/im)[1]?.split(/^## /m)[0] || '';
    validateActions(flow, citation);
    check(charts(flow).length,'Missing flowchart in User flow');
    check(/^## Exceptions\s*$/im.test(body),'Workflow needs exceptions or explicitly unknown cases');
    if(kind==='form'){
      const fields=body.split(/^## Fields\s*$/im)[1]?.split(/^## /m)[0] || '';
      const rows=fields.trim().split(/\r?\n/).filter(t=>t.startsWith('|'));
      check(rows.length>=3 && /^\|[ :|-]+\|$/.test(rows[1]) && rows.slice(2).every(t=>citation.test(t)), 'Form needs a cited fields table');
    }
  }
  lint(markdown);
}
function lint(markdown) {
  const flows = charts(markdown);
  if (/^## User flow\s*$/im.test(markdown)) {
    const section = markdown.split(/^## User flow\s*$/im)[1].split(/^## /m)[0];
    check(/^1\. .+\[(?:kn-|chat-)/m.test(section) && charts(section).length,'Missing cited steps or flowchart');
  }
  check(flows.length === (markdown.match(/^(?:\x60{3}|~~~)mermaid/gm)||[]).length, 'Unclosed Mermaid block');
  for (const flow of flows) check(parseFlowchart(flow)?.edges.length,'Unrenderable diagram');
}
if (require.main===module && process.argv[2]==='--lint') {
  try {
    validateDocument(read(process.argv[3]),process.argv[4]);
  } catch (error) {
    // Expose only fixed validation messages, never input text or host paths.
    console.log(error instanceof GuideValidationError ? error.message : 'Unreadable guide input');
    process.exitCode = 1;
  }
} else if (require.main===module) {
  const [root,plan,preview,...areas]=process.argv.slice(2);
  console.log(JSON.stringify(build(root,plan,preview,areas)));
}
module.exports={compile,build,validateLead,charts,lint,validateDocument};
