const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const flush = () => new Promise(resolve => setImmediate(resolve));

function fixture({ honorAbort = true } = {}) {
  const nodes = new Map();
  function node(selector) {
    if (!nodes.has(selector)) nodes.set(selector, { value: selector === '#skillSort' ? 'selected' : '', content: '', innerHTML: '', textContent: '', hidden: false, attributes: {}, setAttribute(key, value) { this.attributes[key] = value; } });
    return nodes.get(selector);
  }
  const calls = [];
  let active = 0, peak = 0;
  const api = (url, options) => new Promise((resolve, reject) => {
    const query = new URL(url, 'http://localhost').searchParams;
    const call = { section: query.get('section'), projectId: query.get('projectId') || '', signal: options.signal, settled: false };
    const finish = callback => value => {
      if (call.settled) return;
      call.settled = true; active--;
      call.signal.removeEventListener('abort', onAbort);
      callback(value);
    };
    const onAbort = () => { if (honorAbort) call.reject(new DOMException('Aborted', 'AbortError')); };
    call.resolve = finish(resolve); call.reject = finish(reject);
    call.signal.addEventListener('abort', onAbort, { once: true });
    calls.push(call); active++; peak = Math.max(peak, active);
  });
  const context = vm.createContext({ document: { querySelector: node, querySelectorAll: selector => [node(selector)] }, createDashboardApi: () => api, AbortController, DOMException, URLSearchParams });
  const source = fs.readFileSync(path.join(__dirname, '../dashboard/analytics.js'), 'utf8');
  vm.runInContext(source.slice(0, source.indexOf('async function init()')), context);
  const project = value => { node('#project').value = value; };
  function respond(call, overrides = {}) {
    const analytics = {
      overview: { summary: { taskCount: call.projectId === 'lss' ? 2 : 12345, activeTaskCount: 1, completedTaskCount: 1 } },
      tokens: { summary: { totalTokens: 77, unavailableTokenRecordCount: 0, attemptCount: 3, failedAttemptCount: 0 }, attemptsByAgent: [], tokensByAgent: [], tokensByDay: [] },
      skills: { knowledgeBySource: [{ sourceKind: 'skill', sourceId: 'Example skill', selected: 2, read: 1 }] },
      mcp: { mcp: {}, mcpByTool: [] }, errors: { summary: { errorCount: 0 }, recentErrors: [] },
      outcomes: { summary: { knowledgeOutcomeCount: 1 } }, knowledge: { knowledgeUsage: {}, knowledgeBySource: [], knowledgeByAgent: [] }
    }[call.section];
    call.resolve({ section: call.section, projectId: call.projectId || null, generatedAtUtc: '2026-11-19T00:00:00Z', analytics, ...overrides });
  }
  async function settle(exclude = []) {
    for (let i = 0; i < 25; i++) {
      for (const call of calls.filter(item => !item.settled && !exclude.includes(item.section))) respond(call);
      await flush();
      if (!calls.some(item => !item.settled && !exclude.includes(item.section))) { await flush(); if (!calls.some(item => !item.settled && !exclude.includes(item.section))) return; }
    }
    throw new Error('Section queue did not settle.');
  }
  return { context, node, calls, project, respond, settle, peak: () => peak };
}

test('overview and skills render while slow knowledge remains pending; at most three requests run', async () => {
  const f = fixture(), loading = f.context.load();
  assert.equal(f.calls.length, 3);
  await f.settle(['knowledge']);
  assert.match(f.node('#summary').innerHTML, /12,345/);
  assert.match(f.node('#skillsByUsage').innerHTML, /Example skill/);
  assert.match(f.node('[data-section-status="knowledge"]').innerHTML, /loading/);
  assert.match(f.node('#scope').textContent, /6 of 7 sections ready/);
  assert.equal(f.peak(), 3);
  f.respond(f.calls.find(call => call.section === 'knowledge'));
  await loading;
  assert.match(f.node('#scope').textContent, /7 of 7 sections ready/);
  assert.equal(f.node('#refresh').disabled, false);
});

test('a section failure preserves loaded data and retries only that section', async () => {
  const f = fixture(), loading = f.context.load();
  f.calls.find(call => call.section === 'tokens').reject(new Error('<failed>'));
  await f.settle(); await loading;
  const skills = f.node('#skillsByUsage').innerHTML;
  assert.match(f.node('#summary').innerHTML, /12,345/);
  assert.match(f.node('[data-section-status="tokens"]').innerHTML, /&lt;failed&gt;/);
  assert.match(f.node('[data-section-status="tokens"]').innerHTML, /data-retry-section="tokens"/);
  assert.match(f.node('#summary').innerHTML, /Unavailable/);
  assert.doesNotMatch(f.node('#tokensByDay').innerHTML, /Loading/);
  const before = f.calls.length, retry = f.context.retrySection('tokens');
  assert.equal(f.calls.length, before + 1);
  f.respond(f.calls.at(-1)); await retry;
  assert.equal(f.node('#skillsByUsage').innerHTML, skills);
  assert.match(f.node('#summary').innerHTML, />77</);
  assert.match(f.node('#scope').textContent, /7 of 7 sections ready/);
});

test('project switches abort running and queued requests; stale responses cannot appear in the new project', async () => {
  const f = fixture({ honorAbort: false }), first = f.context.load();
  const original = [...f.calls];
  f.project('lss'); const latest = f.context.load();
  assert.ok(original.every(call => call.signal.aborted));
  assert.doesNotMatch(f.node('#summary').innerHTML, /12,345/);
  original.forEach(call => f.respond(call)); await flush();
  await f.settle(); await Promise.all([first, latest]);
  assert.doesNotMatch(f.node('#summary').innerHTML, /12,345/);
  assert.ok(f.calls.filter(call => call.projectId === '').length === 3, 'Old queued sections must not start');
  assert.match(f.node('#scope').textContent, /lss · 7 of 7/);
  assert.ok(f.peak() <= 3);
});

test('refresh retains existing data and failed refresh does not replace it with zeroes', async () => {
  const f = fixture(), first = f.context.load(); await f.settle(); await first;
  const count = f.calls.length, refresh = f.context.load();
  assert.match(f.node('#summary').innerHTML, />77</);
  assert.match(f.node('[data-section-status="tokens"]').innerHTML, /previous data remains visible/);
  f.calls.slice(count).find(call => call.section === 'tokens').reject(new Error('Refresh unavailable'));
  await f.settle(); await refresh;
  assert.match(f.node('#summary').innerHTML, />77</);
  assert.match(f.node('[data-section-status="tokens"]').innerHTML, /Previous data remains visible/);
});

test('a response with a mismatched project is rejected before rendering', async () => {
  const f = fixture(); f.project('lss'); const loading = f.context.load();
  f.respond(f.calls[0], { projectId: 'planning-space' });
  await f.settle(); await loading;
  assert.match(f.node('[data-section-status="overview"]').innerHTML, /different selection/);
  assert.doesNotMatch(f.node('#summary').innerHTML, /12,345/);
});
