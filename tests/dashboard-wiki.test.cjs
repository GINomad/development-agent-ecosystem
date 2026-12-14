const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
class Element {
  constructor(tag) { this.tagName = tag; this.children = []; this.attributes = {}; this.text = ''; }
  set textContent(value) { this.text = String(value ?? ''); this.children = []; }
  get textContent() { return this.text + this.children.map(item => item.textContent).join(' '); }
  append(...items) { this.children.push(...items); }
  setAttribute(key, value) { this.attributes[key] = value; }
}
function reader() {
  const context = vm.createContext({ URL, document: { createElement: tag => new Element(tag), createElementNS: (_, tag) => new Element(tag) } });
  vm.runInContext(fs.readFileSync(path.join(__dirname, '../dashboard/wiki-markdown.js'), 'utf8'), context);
  return context.WikiMarkdown;
}
const descendants = node => [node, ...node.children.flatMap(descendants)];
test('Wiki uses semantic headings, lists and tables for reading', () => {
  const root = new Element('div');
  const headings = reader().render(root, '## Overview\n\nA **business** rule.\n\n- First\n  - Nested\n\n| Role | Responsibility |\n| --- | --- |\n| User | Read |');
  assert.equal(headings[0].title, 'Overview');
  for (const tag of ['h2', 'strong', 'ul', 'li', 'table', 'thead', 'th', 'tbody', 'td']) assert.ok(descendants(root).some(item => item.tagName === tag), tag);
  assert.equal(descendants(root).find(item => item.tagName === 'th').attributes.scope, 'col');
});
test('HTML and executable or relative external links stay inert', () => {
  const root = new Element('div'); reader().render(root, '<img src=x onerror=alert(1)>\n\n[bad](javascript:alert) [data](data:text/html,bad) [file](file:///secret) [relative](//evil.example) [safe](https://example.com/doc)');
  assert.ok(root.textContent.includes('<img src=x'));
  const anchors = descendants(root).filter(item => item.tagName === 'a'); assert.equal(anchors.length, 1); assert.equal(anchors[0].href, 'https://example.com/doc'); assert.equal(anchors[0].rel, 'noreferrer noopener');
});
test('Numeric and Knowledge Keeper citations link to exact source cards', () => {
  const root = new Element('div'); reader().render(root, 'Rule [1], rationale [kn-entry-42], unknown [4].', [{ id: 'kn-entry-42' }]);
  const anchors = descendants(root).filter(item => item.tagName === 'a'); assert.equal(anchors.length, 2); assert.ok(anchors.every(item => item.href === '#source-1')); assert.ok(root.textContent.includes('[4]'));
});
test('Simple evidenced flowcharts render accessible SVG with text equivalent', () => {
  const root = new Element('div'); reader().render(root, '```mermaid\nflowchart TD\nA[Request] --> B[Decision]\n```');
  const elements = descendants(root), svg = elements.find(item => item.tagName === 'svg'); assert.equal(svg.attributes.role, 'img'); assert.equal(elements.filter(item => item.tagName === 'rect').length, 2); assert.ok(elements.find(item => item.tagName === 'figcaption').textContent.includes('Request → Decision'));
});
test('Version-bound inline citations match the cited Knowledge Keeper version', () => {
  const root = new Element('div'); reader().render(root, 'Current [kn-entry v2], missing [kn-entry v3].', [{ id: 'kn-entry', version: 2 }]);
  const anchors = descendants(root).filter(item => item.tagName === 'a'); assert.equal(anchors.length, 1); assert.equal(anchors[0].href, '#source-1'); assert.equal(anchors[0].textContent, '[1]'); assert.match(anchors[0].attributes['aria-label'], /kn-entry, version 2/); assert.ok(root.textContent.includes('[kn-entry v3]'));
});

test('Chat artifact citations bind both identity and immutable content hash', () => {
  const root = new Element('div');
  reader().render(root, 'Evidence [chat-abcdef123456 sha256:123456789abc], changed [chat-abcdef123456 sha256:ffffffffffff].', [{ artifactId: 'chat-abcdef123456', sha256: '123456789abc' + '0'.repeat(52), title: 'Business requirements' }]);
  const links = descendants(root).filter(item => item.tagName === 'a');
  assert.equal(links.length, 1); assert.equal(links[0].href, '#source-1'); assert.match(links[0].attributes['aria-label'], /Business requirements/);
  assert.ok(root.textContent.includes('sha256:ffffffffffff'));
});
test('Unsupported diagram commands never execute and retain readable source', () => {
  const root = new Element('div'); reader().render(root, '```mermaid\nflowchart TD\nA[Request]\nclick A "javascript:alert(1)"\n```');
  assert.equal(descendants(root).some(item => item.tagName === 'svg'), false); assert.ok(root.textContent.includes('javascript:alert(1)'));
});
test('Cyclic flowcharts terminate and oversized graphs use readable fallback', () => {
  const renderer = reader(); assert.ok(renderer.parseFlowchart('graph TD\nA --> B\nB --> A'));
  const root = new Element('div'); renderer.render(root, '```mermaid\ngraph TD\nA --> B\nB --> A\n```'); assert.ok(descendants(root).some(item => item.tagName === 'svg'));
  assert.equal(renderer.parseFlowchart('graph TD\n' + Array.from({ length: 61 }, (_, i) => `N${i}[Node ${i}]`).join('\n')), null);
});
test('Wiki paths are not mutated when rendering navigation repeatedly', () => {
  const source = fs.readFileSync(path.join(__dirname, '../dashboard/wiki.js'), 'utf8');
  const functionText = source.slice(source.indexOf('function pagePath('), source.indexOf('function navigateUrl(')); const context = vm.createContext({}); vm.runInContext(functionText, context);
  const page = { path: ['Business', 'ReportDesigner'] }; context.pagePath(page).pop(); assert.deepEqual(page.path, ['Business', 'ReportDesigner']);
});

class UiElement extends Element {
  constructor(tag) { super(tag); this.hidden = false; this.value = ''; this.listeners = {}; this.classList = { toggle() {} }; }
  replaceChildren(...items) { this.text = ''; this.children = [...items]; }
  get firstChild() { return this.children[0]; }
  hasChildNodes() { return this.children.length > 0; }
  addEventListener(type, listener) { this.listeners[type] = listener; }
  focus() { this.focused = true; }
  scrollIntoView() { this.scrolledIntoView = true; }
}
function ui(handler) {
  const elements = Object.fromEntries(['pageCount', 'tree', 'page', 'welcome', 'outline', 'toc', 'notice', 'schedule', 'refresh', 'article', 'project'].map(id => [`#${id}`, new UiElement('div')]));
  const context = vm.createContext({ URLSearchParams, AbortController, setTimeout, clearTimeout, document: { documentElement: { dataset: {} }, querySelector: selector => elements[selector], createElement: tag => new UiElement(tag) }, history: { replaceState() {} }, createDashboardApi: () => handler, WikiMarkdown: { render: target => { target.append(new UiElement('p')); return []; } } });
  const source = fs.readFileSync(path.join(__dirname, '../dashboard/wiki.js'), 'utf8'); vm.runInContext(source.slice(0, source.indexOf('const initial =')), context);
  context.fixture = { generatedAtUtc: '2026-11-13T16:00:00Z', projects: [{ id: 'planning-space', name: 'PlanningSpace' }], pages: [{ id: 'reports', title: 'ReportDesigner', projectId: 'planning-space', path: 'Business/ReportDesigner' }, { id: 'architecture', title: 'Architecture', projectId: 'planning-space', path: 'Tech/Architecture' }] };
  vm.runInContext('wiki.index = fixture', context);
  return { context, elements };
}
const fixturePage = id => ({ page: { id, title: id === 'reports' ? 'ReportDesigner' : 'Architecture', projectId: 'planning-space', path: 'Business', markdown: 'Readable', sources: [{ id: 'kn-fixture', version: 2, fingerprint: 'abc', status: 'verified', projectId: 'planning-space' }] } });
test('Wiki ignores a slow obsolete page response and releases the busy state', async () => {
  const requests = []; const { context, elements } = ui(() => new Promise(resolve => requests.push(resolve)));
  const first = context.openPage('reports'), second = context.openPage('architecture'); requests[1](fixturePage('architecture')); await second; requests[0](fixturePage('reports')); await first;
  assert.ok(elements['#page'].textContent.includes('Architecture')); assert.ok(!elements['#page'].textContent.includes('ReportDesigner')); assert.equal(elements['#article'].attributes['aria-busy'], 'false');
});
test('Returning to Wiki overview during a fetch prevents late document replacement', async () => {
  let finish; const { context, elements } = ui(() => new Promise(resolve => { finish = resolve; })); const request = context.openPage('reports'); context.renderOverview(); finish(fixturePage('reports')); await request;
  assert.equal(elements['#page'].hidden, true); assert.equal(elements['#welcome'].hidden, false); assert.equal(elements['#article'].attributes['aria-busy'], 'false');
});
test('A detail error exposes retry and a subsequent successful read replaces the error', async () => {
  let fail = true; const { context, elements } = ui(async () => { if (fail) throw new Error('Temporary read failure'); return fixturePage('reports'); });
  await context.openPage('reports'); assert.ok(elements['#page'].textContent.includes('Temporary read failure')); assert.ok(descendants(elements['#page']).some(item => item.textContent === 'Try again')); assert.equal(elements['#article'].attributes['aria-busy'], 'false');
  fail = false; await context.openPage('reports', true); assert.ok(elements['#page'].textContent.includes('ReportDesigner')); assert.ok(!elements['#page'].textContent.includes('Temporary read failure')); assert.equal(elements['#article'].focused, true); assert.equal(elements['#article'].scrolledIntoView, true);
});

test('Published artifact text remains readable and screenshot requests retain session authentication', async () => {
  const page = fixturePage('reports'); const hash = 'a'.repeat(64);
  page.page.artifacts = [{ artifactId: 'chat-abc', threadId: 'thread', sha256: hash, title: 'Original requirements', text: '<script>inert evidence</script>' }];
  page.page.media = [{ relativePath: `media/${hash}.png`, mimeType: 'image/png', caption: 'Insurance screen' }, { relativePath: 'https://evil/image.png', mimeType: 'image/png' }];
  let request; const revoked = [];
  const { context, elements } = ui(async (url, options) => { if (url.startsWith('/api/wiki-media')) { request = { url, options }; return { type: 'image/png', size: 10 }; } return page; });
  context.document.documentElement.dataset.sessionToken = 'fixture-only';
  context.URL = { createObjectURL: () => 'blob:screenshot', revokeObjectURL: value => revoked.push(value) };
  await context.openPage('reports'); await new Promise(resolve => setImmediate(resolve));
  assert.equal(request.options.responseType, 'blob'); assert.ok(!request.url.includes('fixture-only'));
  const nodes = descendants(elements['#page']); assert.equal(nodes.filter(node => node.tagName === 'img').length, 1);
  assert.ok(nodes.some(node => node.tagName === 'pre' && node.textContent.includes('<script>'))); assert.equal(nodes.some(node => node.tagName === 'script'), false);
  context.renderOverview(); assert.deepEqual(revoked, ['blob:screenshot']);
});

test('Artifact-only documentation shows captured-chat provenance without a verified Knowledge state', async () => {
  const page = fixturePage('reports');
  page.page.sources = [];
  page.page.artifacts = [{ artifactId: 'chat-abcdef123456', threadId: 'thread', sha256: 'a'.repeat(64), title: 'Published decision', capturedAt: '2026-11-14T10:00:00Z', text: 'Evidence' }];
  const { context, elements } = ui(async () => page);
  await context.openPage('reports');
  const visible = elements['#page'].textContent;
  assert.ok(visible.includes('1 captured chat artifact'));
  assert.ok(visible.includes('not verified Knowledge Keeper entries'));
  assert.ok(!visible.includes('state verified'));
});

test('A screenshot finishing after navigation never attaches or creates a blob URL', async () => {
  const page = fixturePage('reports'); page.page.media = [{ relativePath: `media/${'b'.repeat(64)}.jpg`, mimeType: 'image/jpeg' }];
  let finish; let created = false;
  const { context } = ui(async url => url.startsWith('/api/wiki-media') ? new Promise(resolve => { finish = resolve; }) : page);
  context.URL = { createObjectURL: () => { created = true; }, revokeObjectURL() {} };
  await context.openPage('reports'); context.renderOverview();
  finish({ type: 'image/jpeg', size: 4 }); await new Promise(resolve => setImmediate(resolve));
  assert.equal(created, false);
});

test('Authenticated screenshot reads refresh an expired dashboard session and return binary content', async () => {
  const requests = [], blob = { type: 'image/png', size: 20 };
  const context = vm.createContext({ document: {}, DOMParser: class { parseFromString() { return { documentElement: { dataset: { sessionToken: 'new-fixture' } } }; } }, fetch: async (url, options) => {
    requests.push({ url, options });
    if (url === '/') return { ok: true, text: async () => 'session page' };
    if (options.headers['X-Ecosystem-Token'] === 'old-fixture') return { status: 403, ok: false, json: async () => ({ error: 'Invalid dashboard session token.' }) };
    return { status: 200, ok: true, blob: async () => blob };
  } });
  vm.runInContext(fs.readFileSync(path.join(__dirname, '../dashboard/api-client.js'), 'utf8'), context);
  const api = context.createDashboardApi('old-fixture');
  assert.equal(await api('/api/wiki-media?id=fixture', { responseType: 'blob' }), blob);
  assert.equal(requests.length, 3); assert.equal(requests[2].options.headers['X-Ecosystem-Token'], 'new-fixture');
  assert.equal('responseType' in requests[2].options, false);
});
test('Index refresh opens an initial deep link and retains a selected unchanged page', async () => {
  let reads = 0, instance; instance = ui(async url => { if (url === '/api/wiki') return instance.context.fixture; reads++; return fixturePage('reports'); });
  vm.runInContext("wiki.selected = 'reports'; wiki.index = null", instance.context); await instance.context.refresh(); assert.equal(reads, 1); await instance.context.refresh(); assert.equal(reads, 1); assert.ok(instance.elements['#page'].textContent.includes('ReportDesigner')); assert.equal(instance.elements['#refresh'].disabled, false);
});
test('Component search matches readable words and category slugs', () => {
  const { context } = ui(async () => ({}));
  context.fixture.pages[0].title = 'Report Designer'; context.fixture.pages[0].path = 'Business/Report-designer';
  vm.runInContext("wiki.query = 'ReportDesigner'", context);
  assert.equal(context.filteredPages().length, 1); assert.equal(context.filteredPages()[0].id, 'reports');
  vm.runInContext("wiki.query = 'REPORT_DESIGNER'", context); assert.equal(context.filteredPages().length, 1);
});

test('Equivalent taxonomy labels share a branch while projects and original paths stay distinct', () => {
  const { context, elements } = ui(async () => ({}));
  context.fixture.projects.push({ id: 'other', name: 'Planning Space' });
  context.fixture.pages = [
    { id: 'one', projectId: 'planning-space', title: 'Link lifecycle', path: 'Business/Report Designer' },
    { id: 'two', projectId: 'planning-space', title: 'Export', path: 'business/Report-designer' },
    { id: 'three', projectId: 'planning-space', title: 'Formatting', path: ['Business', 'REPORT_DESIGNER'] },
    { id: 'four', projectId: 'other', title: 'Other project', path: 'Business/Report Designer' }
  ];
  const before = JSON.stringify(context.fixture.pages);
  context.renderDirectory(); context.renderDirectory();
  const projects = elements['#tree'].children;
  assert.equal(projects.length, 2);
  const planning = projects.find(folder => folder.children[0].textContent.startsWith('PlanningSpace'));
  const categories = planning.children.filter(node => node.tagName === 'details');
  assert.equal(categories.length, 1);
  const areas = categories[0].children.filter(node => node.tagName === 'details');
  assert.equal(areas.length, 1);
  assert.equal(areas[0].children.filter(node => node.tagName === 'button').length, 3);
  assert.equal(JSON.stringify(context.fixture.pages), before);
});

test('Only current mirrored Wiki pages link to a fixed Obsidian topic', () => {
  const source = fs.readFileSync(path.join(__dirname, '../dashboard/wiki.js'), 'utf8');
  const link = vm.runInNewContext(source.slice(source.indexOf('function topicLink('), source.indexOf('function renderPage(')) + '\ntopicLink');
  assert.equal(link('topic-42', true), 'obsidian://open?vault=Agent%20Knowledge&file=Published%2FTopics%2Ftopic-42.md');
  for (const id of ['../Personal', 'a&vault=b', null, '']) assert.equal(link(id, true), null);
  assert.equal(link('topic-42', false), null);
  assert.equal(link('topic-42', undefined), null);
});
