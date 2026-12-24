const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname,
  '../plugins/development-agent-ecosystem/skills/azure-pr-review-monitor/scripts/review_report_ui.ps1'), 'utf8');
const script = source.match(/<script>([\s\S]*?)<\/script>/)[1];

function fixture() {
  const elements = new Map(), timers = new Map(), posts = [];
  function element(id) {
    if (!elements.has(id)) elements.set(id, {
      dataset: {}, disabled: false, value: '', children: [], classList: { add() {}, remove() {} },
      setAttribute() {}, removeAttribute() {}, insertAdjacentHTML() {}, focus() {},
      addEventListener(type, fn) { this[type] = fn; },
      append(child) { this.children.push(child); },
      prepend(child) { this.children.unshift(child); },
      querySelector(selector) { return selector === '.publication-status' ? this.children[0] : element(selector); }
    });
    return elements.get(id);
  }
  const box = element('finding'), button = element('.publish'), apply = element('apply-action');
  box.dataset.findingId = 'RVW-100';
  button.dataset.action = 'publish';
  button.closest = selector => selector === '.comment-box' ? box : button;
  const document = Object.assign(element('document'), {
    body: { dataset: { review: 'fixture.md', csrf: 'session' } },
    documentElement: { style: { setProperty() {} } },
    getElementById: element, querySelector: element,
    querySelectorAll: selector => selector.startsWith('.comment-box') ? [box] : [],
    createElement: id => element(id + elements.size)
  });
  const window = element('window');
  const api = {
    states: async () => ({ ok: true, publications: {} }),
    submit: async () => ({ ok: true, publication: { state: 'queued' } })
  };
  const context = {
    document, window, AbortSignal,
    location: { protocol: 'http:', hostname: '127.0.0.1', pathname: '/review/fixture.html' },
    setTimeout(fn, delay) { timers.set(fn, delay); return fn; }, clearTimeout(fn) { timers.delete(fn); },
    async fetch(url, options) {
      if (url.startsWith('/api/findings?')) return { json: async () => ({ findings: [] }) };
      assert.equal(options.headers['X-Codex-Review-Token'], 'session');
      let data;
      if (url === '/api/action') {
        posts.push(JSON.parse(options.body));
        data = await api.submit();
      } else {
        assert.equal(url, '/api/publications?review=fixture.md');
        data = await api.states();
      }
      return { status: data.status || 200, ok: data.ok, json: async () => data };
    }
  };
  vm.runInNewContext(script, context);
  return {
    button, posts, api, status: box.children[0], refresh: window.focus, timers,
    confirm: async (id = 'RVW-100') => {
      await document.click({ target: button });
      element('confirmation').value = id;
      await apply.click();
    }
  };
}
const settle = () => new Promise(resolve => setImmediate(resolve));
const state = value => ({ ok: true, publications: { 'RVW-100': value } });

test('confirmation locks the card immediately, ignores a stale read and keeps progress until published', async () => {
  const f = fixture();
  await settle();
  await f.confirm('wrong');
  assert.equal(f.posts.length, 0);
  const stale = Promise.withResolvers(), response = Promise.withResolvers();
  f.api.states = () => stale.promise;
  const reading = f.refresh();
  f.api.submit = () => response.promise;
  const sending = f.confirm();
  await settle();
  assert.equal(f.button.disabled, true);
  stale.resolve({ ok: true, publications: {} });
  await reading;
  await f.confirm();
  assert.equal(f.posts.length, 1);
  f.api.states = async () => state({ state: 'running', submittedAt: new Date(Date.now() - 65000).toISOString() });
  response.resolve({ ok: true, publication: { state: 'queued' } });
  await sending;
  await settle();
  assert.equal(f.button.disabled, true);
  assert.match(f.status.textContent, /Publishing/);
  assert.ok([...f.timers.values()].includes(1500));
  f.api.states = async () => state({ state: 'published', externalId: '123' });
  await f.refresh();
  assert.equal(f.button.disabled, true);
  assert.match(f.status.textContent, /Published to PR #123/);
  assert.ok(![...f.timers.values()].includes(1500));
  await f.confirm();
  assert.equal(f.posts.length, 1);
});

test('lost response only retries status reads, failure allows a fresh confirmation and expiry locks the card', async () => {
  const f = fixture();
  await settle();
  f.api.submit = async () => { throw new Error('lost response'); };
  f.api.states = async () => { throw new Error('offline'); };
  await f.confirm();
  await settle();
  assert.equal(f.button.disabled, true);
  assert.ok([...f.timers.values()].includes(5000));
  f.api.states = async () => state({ state: 'queued' });
  await f.refresh();
  assert.match(f.status.textContent, /Queued/);
  assert.equal(f.posts.length, 1);
  f.api.states = async () => state({ state: 'failed' });
  await f.refresh();
  assert.equal(f.button.disabled, false);
  assert.match(f.status.textContent, /Check the PR/);
  f.api.submit = async () => ({ status: 403, ok: false });
  await f.confirm();
  assert.equal(f.button.disabled, true);
  await f.confirm();
  assert.equal(f.posts.length, 2);
});
