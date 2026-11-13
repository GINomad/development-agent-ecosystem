'use strict';
const api = createDashboardApi(document.documentElement.dataset.sessionToken);
const $ = selector => document.querySelector(selector);
const state = { projects: [], tags: new Set(), view: 'catalog', items: [], updates: [], next: null, sequence: 0, controller: null };
const date = value => value ? new Date(value).toLocaleString() : 'Date unavailable';
const projectName = id => id === 'global' ? 'Shared engineering' : state.projects.find(project => project.id === id)?.name || id;
function el(tag, text, className) { const node = document.createElement(tag); if (text !== undefined) node.textContent = text; if (className) node.className = className; return node; }
function onClick(node, callback) { node.addEventListener('click', callback); return node; }
function report(error) { if (error.name !== 'AbortError') $('#notice').textContent = `Knowledge unavailable: ${error.message}`; }
function params() {
  const result = new URLSearchParams();
  for (const name of ['project', 'query', 'category', 'status', 'freshness']) { const value = $(`#${name}`).value; if (value) result.set(name === 'project' ? 'projectId' : name, value); }
  for (const tag of state.tags) result.append('tag', tag);
  if (state.view === 'maps') result.set('kind', 'project-map');
  if (state.view === 'history') result.set('view', 'history');
  return result;
}
function tagList(tags) { const group = el('div', undefined, 'tags'); for (const tag of tags || []) group.append(el('span', tag, 'tag')); return group; }
function renderFacets(result) {
  const tree = $('#tree'); tree.replaceChildren();
  const groups = new Map();
  for (const item of result.tree || []) { if (!groups.has(item.projectId)) groups.set(item.projectId, []); groups.get(item.projectId).push(item); }
  for (const [projectId, categories] of groups) {
    const branch = el('details'); branch.open = true;
    branch.append(el('summary', projectName(projectId)));
    for (const item of categories) {
      const button = el('button', `${item.category} · ${item.count}`); button.type = 'button';
      if ($('#project').value === projectId && $('#category').value === item.category) button.classList.add('active');
      onClick(button, () => { $('#project').value = projectId; $('#category').value = item.category; void load().catch(report); });
      branch.append(button);
    }
    tree.append(branch);
  }
  const tags = $('#tags'); tags.replaceChildren();
  for (const tag of result.tags || []) {
    const button = el('button', `${tag.id} (${tag.count})`, state.tags.has(tag.id) ? 'tag active' : 'tag'); button.type = 'button'; button.setAttribute('aria-pressed', String(state.tags.has(tag.id)));
    onClick(button, () => { if (state.tags.has(tag.id)) state.tags.delete(tag.id); else state.tags.add(tag.id); void load().catch(report); });
    tags.append(button);
  }
}
function renderCards() {
  const cards = $('#cards'); cards.replaceChildren();
  const updates = state.view === 'history'
    ? state.updates.map(update => ({ entry: state.items.find(entry => entry.id === update.entryId), version: update.version }))
    : state.items.map(entry => ({ entry, version: null }));
  if (!updates.length) { cards.append(el('p', state.view === 'maps' ? 'No repository maps have been published for this selection yet.' : 'No knowledge matches these filters.', 'empty')); return; }
  for (const { entry, version } of updates) {
    if (!entry) continue;
    const item = version || entry;
    const card = el('article', undefined, 'knowledge-card');
    const meta = el('div', undefined, 'card-meta'); meta.append(el('span', `${projectName(entry.projectId)} / ${item.category}`, 'category'), el('time', date(item.updatedAtUtc))); card.append(meta);
    const title = el('h3'); const button = el('button', item.title, 'entry-button'); button.type = 'button';
    onClick(button, () => { void showDetail(entry.id, version?.version).catch(report); }); title.append(button); card.append(title);
    card.append(el('p', item.description || entry.description), tagList(item.tags));
    const footer = el('div', undefined, 'card-footer');
    const status = el('span', item.status, `state ${item.status}`);
    const sources = [...new Set((entry.provenance || []).map(source => source.taskId).filter(Boolean))];
    footer.append(status, el('span', `Version ${item.version} · ${entry.history.length} revision${entry.history.length === 1 ? '' : 's'}`), el('span', sources.length ? `Tasks: ${sources.join(', ')}` : 'Project document'), el('span', entry.freshness.replaceAll('-', ' ')));
    if (entry.classificationSource === 'inferred') footer.append(el('span', 'Inferred classification'));
    const open = el('button', 'Read entry →', 'entry-open'); open.type = 'button';
    onClick(open, () => { void showDetail(entry.id, version?.version).catch(report); }); footer.append(open);
    card.append(footer); cards.append(card);
  }
}
async function load(append = false) {
  const sequence = ++state.sequence;
  state.controller?.abort(); state.controller = new AbortController();
  const query = params(); query.set('offset', String(append ? state.next || 0 : 0)); query.set('limit', '30');
  $('#notice').textContent = 'Loading knowledge…';
  $('#cards').setAttribute('aria-busy', 'true'); $('#refresh').disabled = true; $('#more').disabled = true;
  try {
  const result = await api(`/api/knowledge?${query}`, { signal: state.controller.signal });
  if (sequence !== state.sequence) return;
  state.items = append ? [...new Map(state.items.concat(result.items).map(entry => [entry.id, entry])).values()] : result.items;
  state.updates = append ? state.updates.concat(result.updates || []) : result.updates || [];
  state.next = result.nextOffset;
  $('#count').textContent = state.view === 'history' ? `${result.total} knowledge updates` : `${result.total} knowledge entr${result.total === 1 ? 'y' : 'ies'}`;
  $('#notice').textContent = result.indexed ? `Library updated ${date(result.generatedAtUtc)} · ${result.coverage.issueCount || 0} indexing issue(s)` : 'The library has not been indexed yet.';
  $('#more').hidden = state.next === null || state.next === undefined;
  if (!$('#category').options.length || $('#category').options.length === 1) for (const category of result.categories) { const option = el('option', category); option.value = category; $('#category').append(option); }
  renderFacets(result); renderCards();
  } finally { if (sequence === state.sequence) { $('#cards').setAttribute('aria-busy', 'false'); $('#refresh').disabled = false; $('#more').disabled = false; } }
}
// Render source text with native elements; imported HTML never executes.
function renderContent(container, text) {
  if (text && typeof text === 'object') { renderStructured(container, text); return; }
  if (/^\s*[\[{]/.test(String(text || ''))) {
    try { const value = JSON.parse(text); renderStructured(container, value); return; } catch { /* Non-JSON source text is still readable below. */ }
  }
  let code = null; let list = null;
  for (const line of String(text || '').split(/\r?\n/)) {
    if (/^\s*```/.test(line)) { if (code) code = null; else { code = el('pre', ''); container.append(code); } list = null; continue; }
    if (code) { code.textContent += `${line}\n`; continue; }
    const heading = /^(#{1,6})\s+(.+)$/.exec(line);
    const bullet = /^\s*[-*]\s+(.+)$/.exec(line);
    if (heading) { container.append(el(`h${Math.min(3, heading[1].length)}`, heading[2])); list = null; }
    else if (bullet) { if (!list) { list = el('ul'); container.append(list); } list.append(el('li', bullet[1])); }
    else { list = null; if (line.trim()) container.append(el('p', line)); }
  }
}
function fieldLabel(key) {
  return String(key).replace(/([a-z0-9])([A-Z])/g, '$1 $2').replace(/[_-]+/g, ' ').replace(/^./, value => value.toUpperCase());
}
function renderStructured(container, value, depth = 0) {
  if (value === null || value === undefined) { container.append(el('span', 'Not specified', 'reading-meta')); return; }
  if (typeof value !== 'object') {
    renderContent(container, typeof value === 'boolean' ? (value ? 'Yes' : 'No') : String(value)); return;
  }
  if (depth > 16) { container.append(el('p', JSON.stringify(value))); return; }
  if (Array.isArray(value)) {
    if (!value.length) { container.append(el('p', 'None recorded.', 'reading-meta')); return; }
    const list = el('ol', undefined, 'reading-list'); container.append(list);
    let offset = 0;
    const more = el('button', 'Show more items'); more.type = 'button';
    const append = () => {
      const end = Math.min(offset + 100, value.length);
      for (; offset < end; offset++) { const item = el('li'); renderStructured(item, value[offset], depth + 1); list.append(item); }
      more.textContent = `Show more (${value.length - offset} remaining)`;
      if (offset === value.length) more.remove();
    };
    onClick(more, append); container.append(more); append(); return;
  }
  if (value.humanReadable && typeof value.humanReadable === 'object') {
    renderStructured(container, value.humanReadable, depth + 1);
    const rest = Object.fromEntries(Object.entries(value).filter(([key]) => key !== 'humanReadable'));
    if (Object.keys(rest).length) { const supporting = el('details', undefined, 'reading-support'); supporting.append(el('summary', 'Supporting details and evidence')); renderStructured(supporting, rest, depth + 1); container.append(supporting); }
    return;
  }
  const hasTitle = typeof value.title === 'string';
  const hasSimpleId = value.id !== undefined && value.id !== null && typeof value.id !== 'object';
  if (hasTitle) container.append(el('h3', value.title));
  if (hasSimpleId) container.append(el('p', String(value.id), 'reading-meta'));
  for (const [key, content] of Object.entries(value)) {
    if ((key === 'title' && hasTitle) || (key === 'id' && hasSimpleId) || (key === 'description' && hasTitle && content === value.title)) continue;
    const section = el('section', undefined, 'reading-section');
    section.append(el('h4', fieldLabel(key))); renderStructured(section, content, depth + 1); container.append(section);
  }
}
let detailSequence = 0;
let detailController = null;
async function showDetail(id, version) {
  const sequence = ++detailSequence;
  detailController?.abort(); detailController = new AbortController();
  const detail = $('#detailContent');
  detail.replaceChildren(el('p', 'Loading entry…', 'detail-loading'));
  detail.setAttribute('aria-busy', 'true');
  if (!$('#detail').open) $('#detail').showModal();
  try {
  const query = new URLSearchParams({ id }); if ($('#project').value) query.set('projectId', $('#project').value); if (version) query.set('version', String(version));
  const result = await api(`/api/knowledge?${query}`, { signal: detailController.signal });
  if (sequence !== detailSequence) return;
  const { entry, record } = result;
  detail.replaceChildren(el('p', `${projectName(entry.projectId)} / ${record.category}`, 'eyebrow'), el('h2', record.title), tagList(record.tags), el('p', `Version ${record.version} · ${date(record.updatedAtUtc)} · ${record.status} · ${entry.freshness}`, 'muted'), el('p', record.applicability));
  const content = el('div', undefined, 'content'); renderContent(content, record.content); detail.append(content);
  if (record.map) {
    const related = el('button', 'Browse knowledge linked to this repository'); related.type = 'button';
    onClick(related, () => { $('#detail').close(); $('#query').value = record.map.repositoryId; state.view = 'catalog'; for (const item of document.querySelectorAll('[data-view]')) item.classList.toggle('active', item.dataset.view === 'catalog'); void load().catch(report); }); detail.append(related);
    detail.append(el('h3', 'Repository components'));
    const components = el('div', undefined, 'map-components');
    for (const component of record.map.components || []) { const box = el('div', undefined, 'map-component'); box.append(el('strong', component.name), el('p', component.manifest)); components.append(box); }
    detail.append(components, el('h3', 'Dependencies'));
    for (const edge of record.map.edges || []) detail.append(el('div', `${edge.from} → ${edge.to}`, 'map-edge'));
    if (record.map.truncated) detail.append(el('p', 'The dependency preview is truncated. The original map retains the full graph.', 'muted'));
  }
  detail.append(el('h3', 'Sources and discussions'));
  const displayedHistory = entry.history.find(item => item.version === record.version);
  const sources = version && displayedHistory ? [displayedHistory.source] : entry.provenance;
  for (const source of sources || []) {
    const box = el('div', undefined, 'source'); box.append(el('div', source.relativePath), el('div', `Source revision: ${source.revision || source.sha256}`));
    if (source.taskId) { const link = el('a', `Task ${source.taskId}`); link.href = `/?taskId=${encodeURIComponent(source.taskId)}`; box.append(link); }
    for (const discussion of source.discussionIds || []) { const item = el('p', `Discussion: ${discussion}`); if (/^https?:\/\//i.test(discussion)) { const link = el('a', discussion); link.href = discussion; link.rel = 'noreferrer'; link.target = '_blank'; item.replaceChildren(link); } box.append(item); }
    detail.append(box);
  }
  detail.append(el('h3', 'Revision history'));
  for (const history of [...entry.history].reverse()) {
    const button = el('button', `Version ${history.version} · ${date(history.updatedAtUtc)} · ${history.title}`, 'revision'); button.type = 'button';
    onClick(button, () => { void showDetail(id, history.version).catch(report); }); detail.append(button, tagList(history.tags));
  }
  } catch (error) {
    if (sequence !== detailSequence || error.name === 'AbortError') return;
    const failure = el('div', undefined, 'detail-error');
    failure.append(el('h2', 'Unable to open this entry'), el('p', error.message));
    const retry = el('button', 'Try again'); retry.type = 'button';
    onClick(retry, () => { void showDetail(id, version).catch(report); }); failure.append(retry); detail.replaceChildren(failure);
  } finally { if (sequence === detailSequence) detail.setAttribute('aria-busy', 'false'); }
}
for (const id of ['project', 'category', 'status', 'freshness']) $(`#${id}`).addEventListener('change', () => { if (id === 'project') state.tags.clear(); void load().catch(report); });
let debounce; $('#query').addEventListener('input', () => { clearTimeout(debounce); debounce = setTimeout(() => { void load().catch(report); }, 250); });
$('#refresh').addEventListener('click', () => { void load().catch(report); });
$('#more').addEventListener('click', () => { void load(true).catch(report); });
$('#clear').addEventListener('click', () => { for (const id of ['query','category','status','freshness']) $(`#${id}`).value = ''; state.tags.clear(); void load().catch(report); });
for (const button of document.querySelectorAll('[data-view]')) button.addEventListener('click', () => { state.view = button.dataset.view; for (const item of document.querySelectorAll('[data-view]')) item.classList.toggle('active', item === button); void load().catch(report); });
$('#closeDetail').addEventListener('click', () => { detailSequence++; detailController?.abort(); $('#detail').close(); });
$('#detail').addEventListener('cancel', () => { detailSequence++; detailController?.abort(); });
async function init() {
  const config = await api('/api/config'); state.projects = config.projects;
  for (const project of state.projects) { const option = el('option', project.name); option.value = project.id; $('#project').append(option); }
  const initialParams = new URLSearchParams(location.search);
  const initialProject = initialParams.get('projectId'); if (initialProject && (initialProject === 'global' || state.projects.some(item => item.id === initialProject))) $('#project').value = initialProject;
  const updateWikiLink = () => { $('#wikiLink').href = `/wiki${$('#project').value ? `?${new URLSearchParams({ projectId: $('#project').value })}` : ''}`; };
  updateWikiLink(); $('#project').addEventListener('change', updateWikiLink);
  await load();
  const initialId = initialParams.get('id'), initialVersion = initialParams.get('version');
  if (initialId) await showDetail(initialId, /^\d+$/.test(initialVersion || '') ? Number(initialVersion) : undefined);
}
void init().catch(report);
