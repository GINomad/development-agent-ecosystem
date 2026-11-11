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
    card.append(footer); cards.append(card);
  }
}
async function load(append = false) {
  const sequence = ++state.sequence;
  state.controller?.abort(); state.controller = new AbortController();
  const query = params(); query.set('offset', String(append ? state.next || 0 : 0)); query.set('limit', '30');
  $('#notice').textContent = 'Loading knowledge…';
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
}
// Render source text with native elements; imported HTML never executes.
function renderContent(container, text) {
  if (/^\s*[\[{]/.test(String(text || ''))) { container.append(el('pre', text)); return; }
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
let detailSequence = 0;
async function showDetail(id, version) {
  const sequence = ++detailSequence;
  const query = new URLSearchParams({ id }); if ($('#project').value) query.set('projectId', $('#project').value); if (version) query.set('version', String(version));
  const result = await api(`/api/knowledge?${query}`);
  if (sequence !== detailSequence) return;
  const { entry, record } = result;
  const detail = $('#detailContent'); detail.replaceChildren(el('p', `${projectName(entry.projectId)} / ${record.category}`, 'eyebrow'), el('h2', record.title), tagList(record.tags), el('p', `Version ${record.version} · ${date(record.updatedAtUtc)} · ${record.status} · ${entry.freshness}`, 'muted'), el('p', record.applicability));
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
  if (!$('#detail').open) $('#detail').showModal();
}
for (const id of ['project', 'category', 'status', 'freshness']) $(`#${id}`).addEventListener('change', () => { if (id === 'project') state.tags.clear(); void load().catch(report); });
let debounce; $('#query').addEventListener('input', () => { clearTimeout(debounce); debounce = setTimeout(() => { void load().catch(report); }, 250); });
$('#refresh').addEventListener('click', () => { void load().catch(report); });
$('#more').addEventListener('click', () => { void load(true).catch(report); });
$('#clear').addEventListener('click', () => { for (const id of ['query','category','status','freshness']) $(`#${id}`).value = ''; state.tags.clear(); void load().catch(report); });
for (const button of document.querySelectorAll('[data-view]')) button.addEventListener('click', () => { state.view = button.dataset.view; for (const item of document.querySelectorAll('[data-view]')) item.classList.toggle('active', item === button); void load().catch(report); });
$('#closeDetail').addEventListener('click', () => { detailSequence++; $('#detail').close(); });
async function init() {
  const config = await api('/api/config'); state.projects = config.projects;
  for (const project of state.projects) { const option = el('option', project.name); option.value = project.id; $('#project').append(option); }
  const initialProject = new URLSearchParams(location.search).get('projectId'); if (initialProject && state.projects.some(item => item.id === initialProject)) $('#project').value = initialProject;
  await load();
}
void init().catch(report);
