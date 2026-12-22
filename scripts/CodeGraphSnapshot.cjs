'use strict';

// Only Git objects of a host-selected base revision. No checkout, filters,
// build commands, submodule traversal, network fetch or working tree reads.
const fs = require('node:fs');
const path = require('node:path');
const {execFileSync} = require('node:child_process');
function git(source, args, input) {
  const {gitDir,revision} = source;
  if (!/^(?:[a-f0-9]{40}|[a-f0-9]{64})$/.test(revision) ||
      path.basename(gitDir) !== '.git' || fs.realpathSync.native(gitDir).toLowerCase() !== path.resolve(gitDir).toLowerCase()) {
    throw Error('Invalid snapshot location');
  }
  return execFileSync('git',['--no-replace-objects','--git-dir='+gitDir,...args],{
    input,timeout:12000,maxBuffer:40*1024*1024,windowsHide:true,stdio:['pipe','pipe','pipe']
  });
}

function tree(source, accept, limit) {
  const rows = git(source,['ls-tree','-rlz',source.revision]).toString('utf8').split('\0');
  const files = [];
  for (const row of rows) {
    const m = row.match(/^100(?:644|755) blob ([a-f0-9]+) +(\d+)\t(.+)$/);
    if (!m || !accept(m[3])) continue;
    files.push({path:m[3],oid:m[1],size:Number(m[2])});
  }
  // Keep package metadata, controllers and clients discoverable in large products.
  const rank = f => /\.[cf]sproj$/i.test(f.path) ? 0 : /(?:controllers?|endpoints?|clients?|api|routes?)\b/i.test(f.path) ? 1 : 2;
  files.sort((a,b)=>rank(a)-rank(b));
  if (files.length > limit) source.partial = true;
  return files.slice(0,limit);
}

function* blobs(source, nodes, old, fileBudget, byteBudget) {
  let total=0;
  for (let i=0; i<nodes.length;) {
    const batch = [];
    let bytes=0;
    while (i<nodes.length && batch.length<1500 && bytes<12*1024*1024) {
      const file = nodes[i++];
      if (file.size>fileBudget) { source.partial=true; continue; }
      total+=file.size;
      if (total>byteBudget) { source.partial=true; i=nodes.length; break; }
      const previous = old.get(file.path);
      if (previous?.oid===file.oid && !previous.pathOnly) { yield {...file,prior:previous}; continue; }
      batch.push(file);
      bytes+=file.size;
    }
    if (!batch.length) continue;
    const output=git(source,['cat-file','--batch'],batch.map(f=>f.oid+'\n').join(''));
    let offset=0;
    for (const file of batch) {
      const end=output.indexOf(10,offset);
      if (end<0 || output.toString('ascii',offset,end)!==file.oid+' blob '+file.size) throw Error('Git object unavailable');
      offset=end+1;
      yield {...file,buffer:output.subarray(offset,offset+file.size)};
      offset+=file.size+1;
    }
  }
}

function decodeSource(buffer) {
  const bom = buffer.length >= 2 ? buffer.readUInt16BE() : 0;
  const encoding = bom===0xfffe ? 'utf-16le' : bom===0xfeff ? 'utf-16be' : 'utf-8';
  if (encoding==='utf-8' && buffer.includes(0)) return null;
  try {
    const text = new TextDecoder(encoding,{fatal:true}).decode(buffer);
    return text.includes('\0') ? null : text;
  } catch { return null; }
}

function excerpt(source, file, startLine, maxLines) {
  // Validate exact tree membership even when the file name is cached.
  const spec = ':(literal)'+file.path;
  const row=git(source,['ls-tree','-lz',source.revision,'--',spec]).toString('utf8');
  const entry=row.match(/^100(?:644|755) blob ([a-f0-9]+) +(\d+)\t(.+)\0$/);
  if (!entry || entry[1]!==file.oid || Number(entry[2])>524288 || entry[3]!==file.path) throw Error('File is not in this revision');
  const buffer=git(source,['cat-file','blob',file.oid]);
  const textSource=decodeSource(buffer);
  if (textSource===null) throw Error('Binary or unsupported encoding');
  const lines=textSource.split(/\r?\n/);
  const text=lines.slice(startLine-1,startLine-1+maxLines).join('\n');
  return {repositoryId:source.repositoryId,revision:source.revision,readOnly:true,path:file.path,startLine,
    text:text.slice(0,8000),truncated:text.length>8000 || lines.length>startLine-1+maxLines};
}
module.exports={tree,blobs,excerpt,decodeSource};
