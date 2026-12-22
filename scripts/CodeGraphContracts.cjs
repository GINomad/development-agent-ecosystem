'use strict';

// Parse declarations as data only. Do not evaluate MSBuild, load packages or contact services.
const path = require('node:path').posix;
const lineAt = (text, offset) => text.slice(0,offset).split('\n').length;
const validId = /^[a-z0-9][a-z0-9_.-]{0,150}$/i;
function nuget(file, text) {
  const xml = text.replace(/<!--[\s\S]*?-->/g, m => m.replace(/[^\n]/g,' '));
  const tag = name => xml.match(new RegExp('<'+name+'\\b[^>]*>\\s*([^<>\\s]+)\\s*</'+name+'>','i'))?.[1];
  const id = tag('PackageId') || tag('AssemblyName') || path.parse(file).name;
  const provides = validId.test(id) && tag('IsPackable')?.toLowerCase() !== 'false' ? id : null;
  const packages = [];
  for (const match of xml.matchAll(/<PackageReference\b([^>]{1,1500})>/gi)) {
    const name = match[1].match(/\bInclude\s*=\s*["']([^"']+)["']/i)?.[1];
    const version = match[1].match(/\bVersion\s*=\s*["']([a-z0-9_.+-]+)["']/i)?.[1];
    if (validId.test(name || '')) packages.push({name,version,line:lineAt(xml,match.index)});
    if (packages.length >= 400) break;
  }
  return {provides,packages,explicit:!!tag('PackageId')};
}

function normalize(raw, controller) {
  if (!raw || raw.length > 240) return;
  const route = raw.replace(/^https?:\/\/[^/]+/i,'').replace(/\[controller\]/ig,controller)
    .replace(/\$?\{[^{}]+\}/g,'{}').split(/[?#]/)[0].replace(/^\/+|\/+$/g,'').toLowerCase();
  if (!/^[\w./{}-]+$/.test(route) || !route.includes('/') || route.includes('..')) return;
  return route;
}

function http(file, text) {
  const endpoints = [], clients = [];
  const controller = path.parse(file).name.replace(/Controller$/,'');
  let prefix = '', block = false;
  const lines = text.split('\n');
  for (let i=0; i<lines.length && endpoints.length+clients.length < 200; i++) {
    let line = lines[i].trim();
    if (block) {
      if (!line.includes('*/')) continue;
      line = line.slice(line.indexOf('*/')+2).trim();
      block = false;
    }
    if (line.startsWith('/*')) { block = !line.includes('*/'); continue; }
    if (line.startsWith('//') || line.length > 3000) continue;
    const route = line.match(/^\[Route\(\s*"([^"]+)"\s*\)\]/i);
    if (route) prefix = route[1];
    const add = (list,verb,raw) => {
      const url = normalize(raw,controller);
      if (url) list.push({verb:verb.toUpperCase(),route:url,line:i+1});
    };
    const attribute = line.match(/^\[Http(Get|Post|Put|Delete|Patch)(?:\(\s*"([^"]*)"\s*\))?\]/i);
    if (attribute) {
      const suffix = attribute[2] || '';
      add(endpoints,attribute[1],suffix.startsWith('/') ? suffix : prefix+'/'+suffix);
    }
    const server = line.match(/\.Map(Get|Post|Put|Delete|Patch)\s*\(\s*"([^"]+)"/i);
    if (server) add(endpoints,server[1],server[2]);
    const client = line.match(/\.(get|put|post|patch|delete)(?:(?:FromJson|AsJson|String)?Async)?(?:<[^;()]*>)?\s*\(\s*\$?["'\x60]([^"'\x60]+)["'\x60]/i);
    if (client) add(clients,client[1],client[2]);
    const fetch = line.match(/\bfetch\s*\(\s*["'\x60]([^"'\x60]+)["'\x60]\s*(.*)/);
    if (fetch) {
      const verb = fetch[2].match(/\bmethod\s*:\s*["'](get|post|put|patch|delete)["']/i)?.[1];
      if (verb || fetch[2].startsWith(')')) add(clients,verb || 'GET',fetch[1]);
    }
  }
  return {endpoints,clients};
}

function linkContracts(files, edges) {
  const packages = new Map(), routes = new Map(), owners = new Map();
  let ambiguous = 0;
  function put(map,key,item) {
    if (!map.has(key)) map.set(key,[]);
    map.get(key).push(item);
  }
  for (const file of files) {
    if (file.nuget) {
      put(owners,path.dirname(file.path),file.path);
      if (file.nuget.provides) put(packages,file.nuget.provides.toLowerCase(),file);
    }
    for (const endpoint of file.http?.endpoints || []) {
      put(routes,endpoint.verb+' '+endpoint.route,{path:file.path,line:endpoint.line});
    }
  }
  for (const file of files) {
    if (/\.cs$/i.test(file.path)) {
      let dir = path.dirname(file.path);
      while (!owners.has(dir) && dir !== '.' && dir !== '/') dir = path.dirname(dir);
      const project = owners.get(dir);
      if (project?.length === 1) edges.push({from:project[0],to:file.path,kind:'project-file',line:1,confidence:'directory-inference'});
    }
    for (const ref of file.nuget?.packages || []) {
      const candidates = packages.get(ref.name.toLowerCase()) || [];
      if (candidates.length > 1) { ambiguous++; continue; }
      const provider = candidates[0];
      if (provider && provider.path !== file.path) edges.push({from:file.path,to:provider.path,line:ref.line,
        kind:'nuget',symbol:ref.name,version:ref.version,confidence:provider.nuget.explicit?'package-id':'inferred-package-id'});
    }
    for (const client of file.http?.clients || []) {
      const key = client.verb+' '+client.route;
      const candidates = routes.get(key) || [];
      if (candidates.length > 1) { ambiguous++; continue; }
      const target = candidates[0];
      if (target && target.path !== file.path) edges.push({from:file.path,to:target.path,line:client.line,
        targetLine:target.line,kind:'http',symbol:key,confidence:'route-candidate'});
    }
  }
  return ambiguous;
}
module.exports = {nuget,http,linkContracts};
