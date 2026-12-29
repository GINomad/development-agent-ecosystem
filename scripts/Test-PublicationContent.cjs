'use strict';

// Read Git objects, never the unstaged version of a staged file. Keep private
// terms in memory and report only the kind of violation, even on parser errors.
const fs = require('node:fs');
const path = require('node:path');
const { createHash } = require('node:crypto');
const { spawnSync } = require('node:child_process');
const [root, mode, target, ref] = process.argv.slice(2);
const terms = new Set();
const fail = reason => { throw new Error(reason); };
function git(args, input) {
  const result = spawnSync('git', ['--no-replace-objects', '-C', root, ...args],
    { input, maxBuffer: 128 * 1024 * 1024, windowsHide: true });
  if (result.status !== 0 || result.error) fail('Git inspection failed');
  return result.stdout;
}
function decode(data) {
  if (data[0] === 0xfe && data[1] === 0xff) data = Buffer.from(data).swap16();
  return data.toString(data[0] === 0xff && data[1] === 0xfe ? 'utf16le' : 'utf8')
    .replace(/^\uFEFF/, '');
}
function add(value) {
  if (typeof value !== 'string' || !value.trim()) return;
  terms.add(value.trim().normalize('NFKC').toLowerCase());
}
function loadTerms() {
  const file = path.join(root, 'config', 'agents.local.json');
  if (fs.existsSync(file)) {
    const profile = JSON.parse(decode(fs.readFileSync(file)));
    for (const project of profile.projects || []) {
      add(project.id);
      add(project.name);
      for (const id of project.repositoryIds || []) add(id);
    }
    for (const repo of profile.repositories || []) {
      for (const value of [repo.id, repo.repository, repo.project, repo.organizationUrl,
        repo.url, repo.localWorkspace, repo.workspaceCloneSource]) add(value);
      if (repo.repository) add(repo.repository.split('/').pop().replace(/\.git$/i, ''));
      if (repo.reviewer?.includes('@')) add(repo.reviewer);
    }
    for (const source of profile.taskSources || []) {
      add(source.id);
      add(source.organization);
      add(source.project);
    }
  }
  const extra = path.join(root, 'config', 'publication.local.json');
  if (fs.existsSync(extra)) {
    const list = JSON.parse(decode(fs.readFileSync(extra)));
    if (!Array.isArray(list) || list.some(s => typeof s !== 'string' || !s.trim())) fail('Invalid private terms');
    list.forEach(add);
  }
}
const escape = s => s.replace(/[.*+?^$()|[\]\\{}]/g, '\\$&');
function compile() {
  const patterns = [...terms].map(term => term.split(/[ ._-]+/).map(escape).join('[ ._-]*'));
  return patterns.length ? new RegExp('(?:^|[^\\p{L}\\p{N}])(?:' + patterns.join('|') + ')(?![\\p{L}\\p{N}])', 'iu') : null;
}
let privateTerms;
function check(text, kind) {
  if (privateTerms && privateTerms.test(text.normalize('NFKC'))) fail('Private identifier in ' + kind);
}
function checkLabel(text) {
  check(text, 'message or ref');
  if (/(?:https?:\/\/|git@|\b[a-z]:[\\/]|(?:^|\s)[\w.+-]+@[\w.-]+\.\w+|\b(?:task|ticket|work[ -]?item|bug|incident)[ #/_-]*\d{3,}\b|\b[a-z]{2,12}-\d{3,7}\b|\b\d{7}\b)/im.test(text))
    fail('Work reference in message or ref');
}

// Only reviewed, fictional bindings are allowed. The other two digests cover
// earlier public examples, so even a machine without a local profile rejects
// reintroducing the original unsanitized Git history.
const bindings = [
  'aba5008531ce65ac296b710719ef74fed18b26849718825b4169daf3940401d1',
  '86e6069958e8e6569f38d0a9272b673fb20672361ba5b1486ed5c9adf712c7a6',
  '511b9565c3eda3eeb3e1a0f6b7cfe3840d573155749495a6269fa39ee34c19a2'
];
function checkTemplate(text, historical) {
  const c = JSON.parse(text);
  const data = JSON.stringify([c.projects, c.repositories, c.taskSources]);
  const digest = createHash('sha256').update(data).digest('hex');
  if (digest !== bindings[0] && !(historical && bindings.includes(digest))) fail('Unapproved public configuration');
  if (!historical) {
    const feeds = JSON.stringify([c.pipeline.repositories, c.knowledge.seedSources,
      c.knowledge.versionedRoots, c.knowledge.wiki.chatArtifacts.projects]);
    if (createHash('sha256').update(feeds).digest('hex') !==
        '7b6c7cc4da6954ea361ebce2794a900e3116c3a43480d227fcad193a7ba836ab')
      fail('Unapproved public configuration');
  }
}
function inspect(objects, historical, legacy = new Set()) {
  const ids = [...objects.keys()];
  for (let start = 0; start < ids.length; start += 512) {
    const batch = ids.slice(start, start + 512);
    const output = git(['cat-file', '--batch'], batch.join('\n') + '\n');
    let offset = 0;
    for (const id of batch) {
      const end = output.indexOf(10, offset);
      const [hash, type, size] = output.toString('ascii', offset, end).split(' ');
      if (hash !== id || !/^\d+$/.test(size) || end < 0) fail('Missing Git object');
      const data = output.subarray(end + 1, end + 1 + Number(size));
      offset = end + 2 + Number(size);
      if (offset > output.length || output[offset - 1] !== 10) fail('Truncated Git object');
      if (type === 'tree') continue;
      const text = decode(data);
      if (type === 'blob') {
        if (objects.get(id)) checkTemplate(text, historical);
        check(text, 'file');
      } else if (type === 'commit' || type === 'tag') {
        const message = text.slice(text.indexOf('\n\n') + 2);
        if (legacy.has(id)) check(message, 'commit or tag');
        else checkLabel(message);
        if (type === 'tag') checkLabel(text.match(/^tag (.+)$/m)?.[1] || '');
      } else fail('Unknown Git object');
    }
  }
}
function main() {
  loadTerms();
  privateTerms = compile();
  if (ref) checkLabel(ref);
  if (mode === 'message') return checkLabel(decode(fs.readFileSync(target)));
  const objects = new Map();
  function record(oid, name) {
    if (!/^[0-9a-f]{40}$/.test(oid)) fail('Invalid Git object');
    check(name, 'path');
    objects.set(oid, objects.get(oid) || name === 'config/agents.json');
  }
  if (mode === 'history') {
    const commit = git(['rev-parse', '--verify', '--end-of-options', target + '^{commit}']).toString().trim();
    if (git(['rev-parse', '--is-shallow-repository']).toString().trim() !== 'false') fail('Incomplete history');
    for (const line of git(['-c', 'core.quotePath=false', 'rev-list', '--objects', target, '--']).toString().trimEnd().split('\n')) {
      record(line.slice(0, 40), line.slice(41));
    }
    // Older merge messages contain numeric references. Only the immutable
    // pre-policy commits may keep them. Private terms are checked everywhere.
    const baseline = '7ea3c2f780881457271423e43163c27c7b082c84';
    const legacy = objects.has(baseline)
      ? new Set(git(['rev-list', baseline]).toString().trim().split('\n')) : new Set();
    inspect(objects, true, legacy);
    const template = git(['ls-tree', commit, '--', 'config/agents.json']).toString();
    if (template) checkTemplate(decode(git(['show', commit + ':config/agents.json'])), false);
  } else if (mode === 'index' || mode === 'revision') {
    const args = mode === 'index' ? ['ls-files', '-s', '-z'] : ['ls-tree', '-r', '-z', target];
    for (const row of git(args).toString().split('\0').filter(Boolean)) {
      const tab = row.indexOf('\t');
      const fields = row.slice(0, tab).split(' ');
      if (fields[0] === '160000') fail('Unreviewed submodule');
      record(fields[mode === 'index' ? 1 : 2], row.slice(tab + 1));
    }
    inspect(objects, false);
  } else fail('Invalid inspection mode');
}
try { main(); } catch (error) {
  const safe = /^(Private identifier in (message or ref|path|file|commit or tag)|Work reference in message or ref|Unapproved public configuration|Incomplete history)$/;
  console.error('Publication blocked. ' + (safe.test(error.message) ? error.message : 'Cannot verify publication inputs.'));
  process.exitCode = 1;
}
