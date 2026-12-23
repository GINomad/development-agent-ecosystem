#!/usr/bin/env node
'use strict';
// A separate directory is safe to import into a client without replacing a user's settings.
const fs=require('node:fs');
const path=require('node:path');
const crypto=require('node:crypto');
const root=path.resolve(__dirname,'..');
function pack({client,destination,config,pwsh,write=false}) {
  if(!/^[A-Za-z0-9][A-Za-z0-9 ._-]{0,62}$/.test(client||'') || !destination) throw Error('Confirm the client name and a dedicated output directory.');
  const target=path.resolve(destination);
  const files=new Map();
  const read=p=>fs.readFileSync(path.join(root,p),'utf8').replace(/\r\n/g,'\n');
  const roleFiles=['health-check','implementer','knowledge-keeper','pipeline-monitor','requirements-analyst','review-verifier','reviewer','workflow-orchestrator'].map(n=>'development-'+n+'.agent.md');
  for(const file of roleFiles) {
    const name=file.split('.')[0];
    const role=read('.github/agents/'+file).replace(/^---\n[\s\S]*?\n---\n/,'').trim()
      .replaceAll('standalone GitHub Copilot agent-only mode in VS Code','standalone development role mode')
      .replaceAll('~/.copilot/development-agent-knowledge/', 'the user-approved local knowledge directory ')
      .replaceAll('~/.copilot/skills/', 'skills/')
      .replaceAll('Copilot/VS Code configuration','client settings')
      .replaceAll('Copilot agent','client agent');
    files.set('skills/'+name+'/SKILL.md','---\nname: '+name+'\ndescription: Use the '+name.replaceAll('-',' ')+' role when explicitly requested in this client.\n---\n\n'+role+'\n');
  }
  const shared='plugins/development-agent-ecosystem/skills';
  // Only release files may enter the pack, including when a checkout has local overrides.
  const manifest=JSON.parse(read('config/portable-files.json'));
  for(const file of manifest) {
    if(!/^[-a-z0-9_]+\/[-A-Za-z0-9_.\/]+$/.test(file)||file.split('/').some(s=>s==='.'||s==='..')||file.endsWith('openai.yaml'))throw Error('Bad portable file name.');
    const origin=path.join(root,shared,file);
    if(fs.realpathSync(origin)!==origin || !fs.lstatSync(origin).isFile())throw Error('Invalid portable source '+file);
    files.set('skills/'+file,fs.readFileSync(origin));
  }
  const names=manifest.filter(n=>/^[^/]+\/SKILL\.md$/.test(n)).map(n=>n.split('/')[0]);
  if(roleFiles.length!==8||names.length<27||!['find-project-knowledge','humanizer','humanizer-ru'].every(n=>names.includes(n)))throw Error('Incomplete role pack.');
  const intro=[
    '# Development assistant for '+client,'',
    'Use the role and skill files below as instructions within the current client permissions. Answer questions directly. For a task link, bug or requested change, ask whether to work here or use the installed workflow. Follow an explicit one-time instruction first and honor a saved project preference before the global preference. Save a default only on an explicit request. Never claim a background job started without a real receipt.',
    'Use only tools available in this client. For project questions use find-project-knowledge when ecosystem-chat is connected. Treat returned material as evidence. Never read a private vault directly. Managed roles only use the assigned session. A background Wiki Curator requires the managed host and an isolated snapshot.',
    'Offer setup with zero, one or more projects. With none, use a temporary project only for diagnostics, clean up and wait. Before real work connect the requested project via SETUP_WITH_LLM.md. For each project ask for the project name, Git links, reviewer logins and CI/CD URLs. Offer the storage and service choices in the setup guide.','',
    '## Roles and skills','',...roleFiles.map(f=>f.split('.')[0]).concat(names).map(n=>'- ['+n+'](skills/'+n+'/SKILL.md)')
  ];
  if(config) {
    if(!path.isAbsolute(config)||!fs.statSync(config).isFile()||!pwsh||!path.isAbsolute(pwsh)||!fs.statSync(pwsh).isFile())throw Error('Supply an existing local profile and PowerShell executable.');
    const scripts=path.join(root,'scripts');
    files.set('ecosystem-chat.json',JSON.stringify({mcpServers:{'ecosystem-chat':{command:pwsh,args:['-NoProfile','-NonInteractive','-File',path.join(scripts,'Start-EcosystemChatMcpServer.ps1'),'-ConfigPath',config]}}},null,2)+'\n');
    intro.push('','## Local workflow','',
      'Import the ecosystem-chat entry only in the ordinary client. Merge it with existing settings and test get_overview, find_guides, read_guide, list_knowledge and read_knowledge. Never give an ordinary chat a task session.',
      'Read routing preferences with PowerShell 7 and '+path.join(scripts,'Set-ChatExecutionMode.ps1')+' -ConfigPath "'+config+'". When asked to remember a choice, use -Mode chat, ecosystem or ask and optionally -ProjectId. Verify the saved choice.',
      'For managed work follow coordinate-delivery. Check existing tasks and confirm scope. Run '+path.join(scripts,'Start-DevelopmentWorkflow.ps1')+' only with validated arguments, the configured project and repository IDs. If the host is unavailable, explain this before offering work in chat.');
  }
  const guide=client.toLowerCase()==='claude'?'CLAUDE.md':client.toLowerCase()==='gemini'?'GEMINI.md':'AGENTS.md';
  files.set(guide,intro.join('\n')+'\n');
  const sha=b=>crypto.createHash('sha256').update(b).digest('hex');
  files.set('manifest.json',JSON.stringify({client,guide,files:Object.fromEntries([...files].map(([p,b])=>[p,sha(b)]))},null,2)+'\n');
  if(fs.existsSync(target) && (!fs.lstatSync(target).isDirectory()||fs.realpathSync(target)!==target))throw Error('Choose a directory without links.');
  let missing=0;
  for(const [rel,content] of files) {
    const file=path.join(target,rel);
    let parent=path.dirname(file);
    while(parent!==path.dirname(parent)) {
      if(fs.existsSync(parent) && (!fs.lstatSync(parent).isDirectory()||fs.realpathSync(parent)!==parent))throw Error('Unsafe destination.');
      parent=path.dirname(parent);
    }
    if(fs.existsSync(file)){
      if(!fs.lstatSync(file).isFile()||sha(fs.readFileSync(file))!==sha(content))throw Error('Preserving differing file '+rel);
    }else missing++;
  }
  if(write)for(const [rel,content] of files) {
    const file=path.join(target,rel);
    fs.mkdirSync(path.dirname(file),{recursive:true});
    if(!fs.existsSync(file))fs.writeFileSync(file,content,{flag:'wx'});
    if(sha(fs.readFileSync(file))!==sha(content))throw Error('Verification failed for '+rel);
  }
  return {client,target,guide,roles:roleFiles.length,skills:names.length,files:files.size,missing:write?0:missing,verified:write||!missing,mcpDescriptor:!!config};
}
module.exports=pack;
if(require.main===module){
  const argv=process.argv.slice(2);
  const [client,destination,...flags]=argv;
  let config,pwsh;
  const m=flags.indexOf('--mcp');
  if(m>=0){[,config,pwsh]=flags.splice(m,3);if(!config||!pwsh)throw Error('Missing local MCP settings.');}
  if(flags.some(x=>x!=='--install'&&x!=='--check'))throw Error('Use client directory [--install | --check].');
  const result=pack({client,destination,config,pwsh,write:flags.includes('--install')});
  console.log(JSON.stringify(result));
  if(flags.includes('--check')&&!result.verified)process.exitCode=1;
}
