'use strict';
// A driver is trusted local software selected by the operator. It must enforce
// the advertised workspace, network, tool and session policy in its child.
const fs = require('node:fs');
const {createHash} = require('node:crypto');
const path = require('node:path');
const assert = require('node:assert/strict');

async function run() {
  const request = JSON.parse(fs.readFileSync(0,'utf8').replace(/^\uFEFF/,''));
  const {file, sha256} = request.driver;
  delete request.driver;
  assert.equal(request.protocol, 1);
  assert.match(request.id,/^[a-f0-9]{32}$/);
  assert(path.isAbsolute(file) && file.endsWith('.cjs') && !fs.lstatSync(file).isSymbolicLink());
  assert.equal(createHash('sha256').update(fs.readFileSync(file)).digest('hex'), sha256);
  const driver = require(file);
  assert.equal(driver.protocol,1);
  const available = driver.capabilities;
  assert(Array.isArray(available) && available.every(s => typeof s === 'string'));
  for (const need of request.required) assert(available.includes(need));
  let text;
  if (request.kind === 'probe') {
    text = JSON.stringify({protocol:1,capabilities:available});
    assert.equal(typeof driver.run, 'function');
  } else {
    assert(['role','wiki','review','health'].includes(request.kind));
    if(request.kind !== 'role') assert(!request.session && !request.servers.length);
    if(request.kind === 'review') assert(request.readOnly);
    if(request.kind === 'wiki') assert(!request.directories.length);
    const result = await driver.run(Object.freeze(request));
    assert(result && result.id === request.id && result.status === 'completed');
    text = result.text;
  }
  assert(typeof text === 'string' && text.trim() && Buffer.byteLength(text) <= 8388608);
  process.stdout.write(JSON.stringify({type:'ecosystem.completed',id:request.id,text})+'\n');
}
run().catch(()=>{process.stderr.write('Local agent adapter failed verification or execution.\n');process.exitCode=1;});
