'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { spawnSync } = require('node:child_process');

test('publication checks inspect staged content, messages, refs and removed history', t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'publication-'));
  const root = path.join(dir, 'repo');
  const remote = path.join(dir, 'remote.git');
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const source = path.join(__dirname, '..');
  fs.mkdirSync(root);
  const run = (exe, args, blocked = false) => {
    const result = spawnSync(exe, args, { cwd: root, encoding: 'utf8', windowsHide: true,
      env: { ...process.env, GIT_ALLOW_PROTOCOL: 'file', GIT_CONFIG_GLOBAL: path.join(dir, 'gitconfig') } });
    assert.ifError(result.error);
    const output = result.stdout + result.stderr;
    if (blocked) {
      assert.notEqual(result.status, 0);
      assert.match(output, /Publication blocked/);
      assert.doesNotMatch(output, /fixture-orchard|violet-harbor|fixture-journal/i);
    } else assert.equal(result.status, 0, output);
  };
  const git = (...args) => run('git', args);
  const deny = (...args) => run('git', args, true);
  const write = (file, text) => fs.writeFileSync(path.join(root, file), text);
  git('init', '--quiet', '-b', 'main');
  git('init', '--quiet', '--bare', remote);
  git('config', 'user.name', 'Example');
  git('config', 'user.email', 'fixture@example.invalid');
  git('config', 'core.hooksPath', '.githooks');
  git('remote', 'add', 'origin', remote);
  fs.mkdirSync(path.join(root, 'config'));
  fs.mkdirSync(path.join(root, 'scripts'));
  fs.cpSync(path.join(source, '.githooks'), path.join(root, '.githooks'), { recursive: true });
  for (const file of ['Test-PublicationBoundary.ps1', 'Test-PublicationContent.cjs', 'Test-PushPublicationBoundary.ps1'])
    fs.copyFileSync(path.join(source, 'scripts', file), path.join(root, 'scripts', file));
  write('config/agents.local.json', JSON.stringify({ projects: [{ id: 'fixture-orchard' }],
    repositories: [{ repository: 'example/fixture-journal' }] }));
  write('config/publication.local.json', JSON.stringify(['violet-harbor']));
  write('note.md', 'Generic example');
  git('add', 'note.md');
  git('commit', '-qm', 'Document a generic example');
  git('push', '-q', 'origin', 'main');
  write('note.md', 'FIXTURE_ORCHARD');
  git('add', 'note.md');
  write('note.md', 'Safe worktree version');
  deny('commit', '-qm', 'Update the example');
  git('add', 'note.md');
  deny('commit', '-qm', 'Update the example', '-m', 'Violet Harbor');
  deny('commit', '-qm', 'Fix a ticket-12345');
  git('commit', '-qm', 'Use the revised example');
  write('config/agents.json', JSON.stringify({ projects: [{ id: 'unsanctioned' }] }));
  git('add', 'config/agents.json');
  deny('commit', '-qm', 'Replace public bindings');
  git('rm', '-qf', 'config/agents.json');
  deny('push', '-q', 'origin', 'HEAD:refs/heads/fixture-orchard');
  // Simulate a commit imported from a machine without the hooks installed.
  write('note.md', 'fixture-journal');
  git('add', 'note.md');
  git('-c', 'core.hooksPath=unused', 'commit', '-qm', 'Imported example');
  git('rm', '-q', 'note.md');
  git('commit', '-qm', 'Remove example');
  deny('push', '-q', 'origin', 'main');
});
